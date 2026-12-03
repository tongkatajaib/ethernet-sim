-- CORE MODULE 
-- NOTICE ME! FREEze THIS MODULE!
--
-- part 1 : the switch_core Entity is an interface that will be used later on.

--
--(READ THIS for STUB)
-- part 2 : use `stub` as placeholder so that member 4 (whos responsible for demo) can
-- compile and start without waiting for other module
-- 
-- 
-- in stub: Every frame will be forwarded to every port except for ingress. 
-- Theres still no CRC, parsing, or leaning.
--
-- part 3 : architecture `rtl` is the real implementation. It uses crc32_eth,
-- ethernet_header_parser, frame_buffer, mac_table and forwarding_engine.
-- The entity is UNCHANGED, so switching is only a matter of the instantiation:
--
--     u_core : entity work.switch_core(stub) ...   -- placeholder
--     u_core : entity work.switch_core(rtl)  ...   -- real core
--
-- IMPORTANT: always select the architecture explicitly. If it is left out,
-- the tool picks the architecture that was compiled LAST (rtl in this file).
--
-- Compile order for rtl:
--   switch_pkg, crc32_eth, ethernet_header_parser, frame_buffer, mac_table,
--   forwarding_engine, switch_core


library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.switch_pkg.all;

entity switch_core is
  generic (
    N_PORTS       : positive := DEFAULT_N_PORTS;
    TABLE_ENTRIES : positive := MAC_TABLE_ENTRIES
  );
  port (
    clk            : in  std_logic;
    rst            : in  std_logic;                 -- sync reset, active '1'

    -- Control
    table_clear    : in  std_logic;                 -- '1' will clear MAC TABle.

    -- Input frame: one byte per clock when in_valid = '1' && in_ready ='1' 
    -- Frame including FCS (the alst 4 byte ). in_last='1' on last byte .
    -- in_port must be stable while in one frame (got from first byte) 
    in_valid       : in  std_logic;
    in_ready       : out std_logic; -- Rreadiness of the switch
    in_data        : in  byte_t; -- 8 byte
    in_last        : in  std_logic;
    in_port        : in  port_idx_t; -- POrt the frame came from

    -- Keputusan: satu pulsa out_valid='1' per frame (setelah frame selesai).
    --
    -- DECISION : one pulse out_valid='1' perframe (After frame done)

    -- out mask: dest. port (bit i = port i). Zero if filter or drop.
    out_valid      : out std_logic;
    out_mask       : out port_mask_t;
    out_status     : out frame_status_t;
    out_action     : out fwd_action_t;

    -- DEBUGGING SIGNAL 
    dbg_crc_ok     : out std_logic;
    dbg_lookup_hit : out std_logic;
    dbg_state      : out std_logic_vector(3 downto 0)
  );
end entity switch_core;




-- STUB arch

architecture stub of switch_core is

  type state_t is (S_RECEIVE, S_RESPOND);
  signal state      : state_t := S_RECEIVE;

  signal byte_count : natural range 0 to MAX_FRAME_BYTES + 1 := 0;
  signal len_final  : natural range 0 to MAX_FRAME_BYTES + 1 := 0;
  signal ingress_r  : port_idx_t := 0;

begin

  in_ready       <= '1' when state = S_RECEIVE else '0';

  dbg_crc_ok     <= '0';   -- REMEMBER NO CRC YET!
  dbg_lookup_hit <= '0';   --  REMEMBER NO  LOOKUP YET!
  dbg_state      <= "0000" when state = S_RECEIVE else "0001";

  process (clk)
    variable count_next : natural range 0 to MAX_FRAME_BYTES + 1;
  begin
    if rising_edge(clk) then
      if rst = '1' then
        state      <= S_RECEIVE;
        byte_count <= 0;
        len_final  <= 0;
        ingress_r  <= 0;
        out_valid  <= '0';
        out_mask   <= MASK_NONE;
        out_status <= ST_OK;
        out_action <= ACT_DROP;
      else
        out_valid <= '0';

        case state is

          when S_RECEIVE =>
          
            if in_valid = '1' then
              if byte_count = 0 then
                ingress_r <= in_port;
              end if;
              
              -- Length counting, a little bit saturated above MAX_FRAMEBTES
              if byte_count < MAX_FRAME_BYTES + 1 then
                count_next := byte_count + 1;
              else
                count_next := byte_count;
              end if;

              if in_last = '1' then
                len_final  <= count_next;
                byte_count <= 0;
                state      <= S_RESPOND;
              else
                byte_count <= count_next;
              end if;
            end if;

          when S_RESPOND =>
            out_valid <= '1';

            if len_final < MIN_FRAME_BYTES then
              out_mask   <= MASK_NONE;
              out_status <= ST_RUNT;
              out_action <= ACT_DROP;
            elsif len_final > MAX_FRAME_BYTES then
              out_mask   <= MASK_NONE;
              out_status <= ST_OVERSIZE;
              out_action <= ACT_DROP;
            else
              out_mask   <= flood_mask(ingress_r, N_PORTS);
              out_status <= ST_OK;
              out_action <= ACT_FLOOD;
            end if;

            state <= S_RECEIVE;

        end case;
      end if;
    end if;
  end process;

end architecture stub;

-- END STUB




--------------------------------------------------------------------------------
-- RTL arch : the real switch core
--
-- Block diagram
--
--   in_valid & in_ready ("accepted")
--   in_data, in_last
--        |
--        +--> crc32_eth ----------------------+--> crc_ok
--        +--> ethernet_header_parser ---------+--> dst_mac, src_mac, frame_len
--        +--> frame_buffer (stores the frame)  |
--                                              v
--                                     control FSM (this file)
--                                              |
--           learn(src, ingress) ---> mac_table <--- lookup(dst)
--                                              |
--                                     forwarding_engine
--                                              |
--                                  out_valid / out_mask / out_status / out_action
--
-- Frame flow (FSM states)
--   S_RECEIVE  : in_ready = '1'. Bytes are accepted and fed to the CRC checker,
--                the parser and the frame buffer. The ingress port is taken
--                from the FIRST byte of the frame. The last byte (in_last)
--                moves the FSM on.
--   S_WAIT_END : one clock after the last byte, crc32_eth and the parser both
--                report their result (crc_done / frame_end are aligned, they
--                have the same latency). The frame status is decided here:
--                    length < MIN_FRAME_BYTES -> ST_RUNT
--                    length > MAX_FRAME_BYTES -> ST_OVERSIZE
--                    CRC not ok               -> ST_CRC_ERROR
--                    otherwise                -> ST_OK
--                (length first, then CRC: the same order as gen_frames.py).
--                Valid frame   -> S_LEARN
--                Invalid frame -> S_FWD directly (never learned, no lookup;
--                                 the forwarding engine will answer DROP)
--   S_LEARN    : learn_req for one clock: source MAC -> ingress port.
--                Learning happens BEFORE the destination lookup. The table
--                itself ignores group (multicast / broadcast) source addresses.
--   S_LOOKUP   : lookup_req for one clock with the destination MAC.
--   S_LKWAIT   : wait for lookup_valid, keep hit / port.
--   S_FWD      : fwd_req for one clock to the forwarding engine.
--   S_FWDWAIT  : wait for fwd_valid, then register the decision on the
--                out_* ports; out_valid = '1' for ONE clock.
--   S_DONE     : discard the frame buffer (there is no data output in this
--                interface, see notes) and go back to S_RECEIVE.
--
-- Timing
--   Decision (out_valid) comes 6 clocks after the last accepted byte for a
--   valid frame (3 clocks for an invalid frame). in_ready goes back to '1' one
--   clock after out_valid. in_ready = '0' in between, so a new frame cannot
--   start before the previous decision has been made.
--
-- Notes
--   * The entity has no frame-data output, so the frame buffer is only filled
--     and then discarded after the decision. It is already connected, so a
--     later egress data path only has to use rd_start / rd_data (frame_buffer
--     provides them) instead of discarding. Synthesis will remove the unused
--     RAM until then.
--   * table_clear empties the MAC table at any time, also in the middle of a
--     frame (the demo button).
--   * Policy summary (identical to tools/gen_frames.py): invalid frames are
--     not learned; group source addresses are not learned; the source is
--     learned before the destination lookup; multicast / broadcast
--     destinations are flooded; a full table does not learn new sources.
--------------------------------------------------------------------------------
architecture rtl of switch_core is

  type state_t is (
    S_RECEIVE,    -- 0
    S_WAIT_END,   -- 1
    S_LEARN,      -- 2
    S_LOOKUP,     -- 3
    S_LKWAIT,     -- 4
    S_FWD,        -- 5
    S_FWDWAIT,    -- 6
    S_DONE        -- 7
  );
  signal state : state_t := S_RECEIVE;

  -- Handshake with the outside world
  signal ready_i : std_logic;                 -- internal copy of in_ready
  signal accept  : std_logic;                 -- a byte is transferred this clock

  -- Frame bookkeeping
  signal first_byte : std_logic := '1';       -- next accepted byte starts a frame
  signal ingress_r  : port_idx_t := 0;
  signal status_r   : frame_status_t := ST_OK;
  signal crc_ok_r   : std_logic := '0';
  signal dst_r      : mac_addr_t := (others => '0');
  signal src_r      : mac_addr_t := (others => '0');
  signal hit_r      : std_logic := '0';
  signal port_r     : port_idx_t := 0;

  -- crc32_eth
  signal crc_done : std_logic;
  signal crc_ok   : std_logic;
  signal crc_fcs  : std_logic_vector(31 downto 0);

  -- ethernet_header_parser
  signal dst_p     : mac_addr_t;
  signal src_p     : mac_addr_t;
  signal frame_end : std_logic;
  signal len_p     : natural range 0 to MAX_FRAME_BYTES + 1;

  -- frame_buffer
  signal fb_discard : std_logic;

  -- mac_table
  signal learn_req    : std_logic;
  signal lookup_req   : std_logic;
  signal lookup_valid : std_logic;
  signal lookup_hit   : std_logic;
  signal lookup_port  : port_idx_t;

  -- forwarding_engine
  signal fwd_req    : std_logic;
  signal fwd_valid  : std_logic;
  signal fwd_mask   : port_mask_t;
  signal fwd_action : fwd_action_t;

begin

  ------------------------------------------------------------------------------
  -- Handshake: bytes are only accepted in S_RECEIVE
  ------------------------------------------------------------------------------
  ready_i  <= '1' when state = S_RECEIVE else '0';
  in_ready <= ready_i;
  accept   <= in_valid and ready_i;

  -- One-clock request pulses, decoded from the state
  learn_req  <= '1' when state = S_LEARN  else '0';
  lookup_req <= '1' when state = S_LOOKUP else '0';
  fwd_req    <= '1' when state = S_FWD    else '0';
  fb_discard <= '1' when state = S_DONE   else '0';

  -- Debug
  dbg_crc_ok     <= crc_ok_r;
  dbg_lookup_hit <= hit_r;
  dbg_state      <= std_logic_vector(to_unsigned(state_t'pos(state), 4));

  ------------------------------------------------------------------------------
  -- Sub-modules
  ------------------------------------------------------------------------------
  u_crc : entity work.crc32_eth
    port map (
      clk      => clk,
      rst      => rst,
      clear    => '0',
      in_valid => accept,
      in_data  => in_data,
      in_last  => in_last,
      crc_done => crc_done,
      crc_ok   => crc_ok,
      crc_fcs  => crc_fcs
    );

  u_parser : entity work.ethernet_header_parser
    port map (
      clk           => clk,
      rst           => rst,
      clear         => '0',
      in_valid      => accept,
      in_data       => in_data,
      in_last       => in_last,
      hdr_valid     => open,
      dst_mac       => dst_p,
      src_mac       => src_p,
      ethertype     => open,
      frame_end     => frame_end,
      frame_len     => len_p,
      frame_has_hdr => open
    );

  u_buffer : entity work.frame_buffer
    port map (
      clk            => clk,
      rst            => rst,
      discard        => fb_discard,
      wr_valid       => accept,
      wr_data        => in_data,
      wr_last        => in_last,
      wr_ready       => open,
      frame_ready    => open,
      frame_len      => open,
      frame_overflow => open,
      rd_start       => '0',
      rd_busy        => open,
      rd_valid       => open,
      rd_data        => open,
      rd_last        => open
    );

  u_table : entity work.mac_table
    generic map (ENTRIES => TABLE_ENTRIES)
    port map (
      clk          => clk,
      rst          => rst,
      clear        => table_clear,
      learn_req    => learn_req,
      learn_mac    => src_r,
      learn_port   => ingress_r,
      learn_done   => open,
      learn_ok     => open,
      learn_full   => open,
      lookup_req   => lookup_req,
      lookup_mac   => dst_r,
      lookup_valid => lookup_valid,
      lookup_hit   => lookup_hit,
      lookup_port  => lookup_port,
      entry_count  => open
    );

  u_fwd : entity work.forwarding_engine
    generic map (N_PORTS => N_PORTS)
    port map (
      clk         => clk,
      rst         => rst,
      fwd_req     => fwd_req,
      status      => status_r,
      dst_mac     => dst_r,
      ingress     => ingress_r,
      lookup_hit  => hit_r,
      lookup_port => port_r,
      fwd_valid   => fwd_valid,
      fwd_mask    => fwd_mask,
      fwd_action  => fwd_action
    );

  ------------------------------------------------------------------------------
  -- Control FSM
  ------------------------------------------------------------------------------
  process (clk)
    variable st : frame_status_t;
  begin
    if rising_edge(clk) then
      out_valid <= '0';

      if rst = '1' then
        state      <= S_RECEIVE;
        first_byte <= '1';
        ingress_r  <= 0;
        status_r   <= ST_OK;
        crc_ok_r   <= '0';
        dst_r      <= (others => '0');
        src_r      <= (others => '0');
        hit_r      <= '0';
        port_r     <= 0;
        out_mask   <= MASK_NONE;
        out_status <= ST_OK;
        out_action <= ACT_DROP;

      else
        case state is

          ----------------------------------------------------------------------
          when S_RECEIVE =>
            if accept = '1' then
              if first_byte = '1' then
                ingress_r <= in_port;          -- port of the first byte
              end if;
              first_byte <= in_last;           -- next frame starts after the last byte
              if in_last = '1' then
                state <= S_WAIT_END;
              end if;
            end if;

          ----------------------------------------------------------------------
          -- CRC result and parser result arrive in the same clock
          when S_WAIT_END =>
            if frame_end = '1' then
              crc_ok_r <= crc_ok;
              dst_r    <= dst_p;
              src_r    <= src_p;
              hit_r    <= '0';
              port_r   <= 0;

              -- Length first, then CRC
              if len_p < MIN_FRAME_BYTES then
                st := ST_RUNT;
              elsif len_p > MAX_FRAME_BYTES then
                st := ST_OVERSIZE;
              elsif crc_ok = '0' then
                st := ST_CRC_ERROR;
              else
                st := ST_OK;
              end if;
              status_r <= st;

              if st = ST_OK then
                state <= S_LEARN;
              else
                state <= S_FWD;                -- invalid: no learning, no lookup
              end if;
            end if;

          ----------------------------------------------------------------------
          when S_LEARN =>                      -- learn_req is '1' in this state
            state <= S_LOOKUP;

          when S_LOOKUP =>                     -- lookup_req is '1' in this state
            state <= S_LKWAIT;

          when S_LKWAIT =>
            if lookup_valid = '1' then
              hit_r  <= lookup_hit;
              port_r <= lookup_port;
              state  <= S_FWD;
            end if;

          ----------------------------------------------------------------------
          when S_FWD =>                        -- fwd_req is '1' in this state
            state <= S_FWDWAIT;

          when S_FWDWAIT =>
            if fwd_valid = '1' then
              out_valid  <= '1';               -- one-clock decision pulse
              out_mask   <= fwd_mask;
              out_status <= status_r;
              out_action <= fwd_action;
              state      <= S_DONE;
            end if;

          ----------------------------------------------------------------------
          when S_DONE =>                       -- fb_discard is '1' in this state
            state <= S_RECEIVE;

        end case;
      end if;
    end if;
  end process;

end architecture rtl;

-- ENDs