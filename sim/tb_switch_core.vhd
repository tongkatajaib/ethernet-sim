--------------------------------------------------------------------------------
-- tb_switch_core.vhd
-- Self-checking testbench for switch_core (architecture rtl). Result is PASS
-- or FAIL (assert severity failure) on the console; no waveform needed.
--
-- Owner : Member 4 / integration
-- Simulation only (not synthesized).
--
-- What is checked for every frame
--   * out_valid pulses exactly once per frame (no missing / double pulse)
--   * out_mask, out_status, out_action equal the expected values
--   * dbg_crc_ok equals the FCS validity of the frame
--   * in_ready handshake: bytes are only counted as sent when in_ready = '1'
--
-- Test vectors
--   1. Built-in sequence (independent of any file), run after table_clear:
--        1  A->B ingress 0, idle gaps in the byte stream -> FLOOD  (learn A@0)
--        2  B->A ingress 2                                -> FORWARD to P0
--        3  A->B ingress 3 with a bad FCS                 -> CRC_ERROR / DROP
--           (a frame with a bad FCS must NOT be learned)
--        4  B->A ingress 2 again -> still FORWARD to P0   (A was not moved to P3)
--        5  A->B ingress 0 -> FORWARD to P2               (B learned in step 2)
--        6  40-byte frame -> RUNT / DROP
--        7  table_clear, then B->A -> FLOOD (A forgotten)
--   2. File sim/vectors/ethernet_frames.txt (made by tools/gen_frames.py).
--      The frames are run in order from an EMPTY MAC table (the table is
--      cleared before this part) and the columns exp_mask, exp_status,
--      exp_action and fcs_ok of every line are compared with the DUT.
--      If the file is not found this part is skipped with a NOTE.
--
-- Run
--   GHDL (from the repo root):
--     ghdl -a --std=93c src/rtl/switch_pkg.vhd src/rtl/crc32_eth.vhd \
--             src/rtl/ethernet_header_parser.vhd src/rtl/frame_buffer.vhd \
--             src/rtl/mac_table.vhd src/rtl/forwarding_engine.vhd \
--             src/rtl/switch_core.vhd sim/tb_switch_core.vhd
--     ghdl -r --std=93c tb_switch_core
--   Vivado: set generic VECTOR_FILE to the absolute path of the vector file
--           (a relative path is resolved from the simulator working directory).
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.switch_pkg.all;

entity tb_switch_core is
  generic (
    VECTOR_FILE : string := "sim/vectors/ethernet_frames.txt"
  );
end entity tb_switch_core;

architecture sim of tb_switch_core is

  constant CLK_PERIOD  : time    := 8 ns;      -- 125 MHz
  constant MAX_RESULTS : natural := 128;
  constant TIMEOUT     : natural := 200;       -- clocks to wait for a decision

  type byte_vec is array (natural range <>) of byte_t;
  type mask_array   is array (0 to MAX_RESULTS - 1) of port_mask_t;
  type status_array is array (0 to MAX_RESULTS - 1) of frame_status_t;
  type action_array is array (0 to MAX_RESULTS - 1) of fwd_action_t;

  -- Frame 0 and 1 of gen_frames.py (64 bytes, correct FCS)
  --   frame 0: dst 02:..:0B  src 02:..:0A   (A -> B)
  --   frame 1: dst 02:..:0A  src 02:..:0B   (B -> A)
  constant F0_HEX : string :=
    "02000000000B02000000000A88B5000102030405060708090A0B0C0D0E0F1011" &
    "12131415161718191A1B1C1D1E1F202122232425262728292A2B2C2D397D9EB6";
  constant F1_HEX : string :=
    "02000000000A02000000000B88B5101112131415161718191A1B1C1D1E1F2021" &
    "22232425262728292A2B2C2D2E2F303132333435363738393A3B3C3D2E066DB2";

  signal clk         : std_logic := '0';
  signal rst         : std_logic := '1';
  signal table_clear : std_logic := '0';
  signal in_valid    : std_logic := '0';
  signal in_ready    : std_logic;
  signal in_data     : byte_t    := (others => '0');
  signal in_last     : std_logic := '0';
  signal in_port     : port_idx_t := 0;

  signal out_valid      : std_logic;
  signal out_mask       : port_mask_t;
  signal out_status     : frame_status_t;
  signal out_action     : fwd_action_t;
  signal dbg_crc_ok     : std_logic;
  signal dbg_lookup_hit : std_logic;
  signal dbg_state      : std_logic_vector(3 downto 0);

  signal sim_done : boolean := false;

  -- Decisions captured by the monitor
  signal res_count  : natural := 0;
  signal res_mask   : mask_array   := (others => (others => 'U'));
  signal res_status : status_array := (others => ST_OK);
  signal res_action : action_array := (others => ACT_DROP);

  ------------------------------------------------------------------------------
  -- Helper functions
  ------------------------------------------------------------------------------
  function hex_nibble(c : character) return natural is
  begin
    case c is
      when '0' to '9' => return character'pos(c) - character'pos('0');
      when 'A' to 'F' => return character'pos(c) - character'pos('A') + 10;
      when 'a' to 'f' => return character'pos(c) - character'pos('a') + 10;
      when others =>
        assert false report "invalid hex character" severity failure;
        return 0;
    end case;
  end function;

  function from_hex(s : string) return byte_vec is
    variable r : byte_vec(0 to s'length / 2 - 1);
    variable p : integer := s'left;
  begin
    for i in r'range loop
      r(i) := std_logic_vector(to_unsigned(
                hex_nibble(s(p)) * 16 + hex_nibble(s(p + 1)), 8));
      p := p + 2;
    end loop;
    return r;
  end function;

  -- Copy of 'a' with byte idx XORed with m (corrupts the frame)
  function flip(a : byte_vec; idx : natural; m : byte_t) return byte_vec is
    variable r : byte_vec(0 to a'length - 1);
  begin
    for i in 0 to a'length - 1 loop
      r(i) := a(a'low + i);
    end loop;
    r(idx) := r(idx) xor m;
    return r;
  end function;

  function to_mask(s : string) return port_mask_t is
  begin
    return std_logic_vector(to_unsigned(
             hex_nibble(s(s'left)) * 16 + hex_nibble(s(s'left + 1)), MAX_PORTS));
  end function;

  function to_status(s : string) return frame_status_t is
  begin
    if    s = "OK"        then return ST_OK;
    elsif s = "CRC_ERROR" then return ST_CRC_ERROR;
    elsif s = "RUNT"      then return ST_RUNT;
    elsif s = "OVERSIZE"  then return ST_OVERSIZE;
    end if;
    assert false report "unknown status '" & s & "' in vector file" severity failure;
    return ST_OK;
  end function;

  function to_action(s : string) return fwd_action_t is
  begin
    if    s = "FORWARD" then return ACT_FORWARD;
    elsif s = "FLOOD"   then return ACT_FLOOD;
    elsif s = "FILTER"  then return ACT_FILTER;
    elsif s = "DROP"    then return ACT_DROP;
    end if;
    assert false report "unknown action '" & s & "' in vector file" severity failure;
    return ACT_DROP;
  end function;

  function to_int(s : string) return natural is
    variable v : natural := 0;
  begin
    for i in s'range loop
      v := v * 10 + (character'pos(s(i)) - character'pos('0'));
    end loop;
    return v;
  end function;

  function is_sep(c : character) return boolean is
  begin
    return character'pos(c) <= 32;   -- space, tab, CR, LF
  end function;

begin

  -- DUT: the real core (not the stub)
  dut : entity work.switch_core(rtl)
    generic map (
      N_PORTS       => DEFAULT_N_PORTS,
      TABLE_ENTRIES => MAC_TABLE_ENTRIES
    )
    port map (
      clk            => clk,
      rst            => rst,
      table_clear    => table_clear,
      in_valid       => in_valid,
      in_ready       => in_ready,
      in_data        => in_data,
      in_last        => in_last,
      in_port        => in_port,
      out_valid      => out_valid,
      out_mask       => out_mask,
      out_status     => out_status,
      out_action     => out_action,
      dbg_crc_ok     => dbg_crc_ok,
      dbg_lookup_hit => dbg_lookup_hit,
      dbg_state      => dbg_state
    );

  -- Clock
  clk_gen : process
  begin
    while not sim_done loop
      clk <= '0';
      wait for CLK_PERIOD / 2;
      clk <= '1';
      wait for CLK_PERIOD / 2;
    end loop;
    wait;
  end process;

  -- Monitor: capture every decision pulse. A pulse longer than one clock is
  -- counted twice, which the final count check detects.
  monitor : process (clk)
  begin
    if rising_edge(clk) then
      if out_valid = '1' and res_count < MAX_RESULTS then
        res_mask(res_count)   <= out_mask;
        res_status(res_count) <= out_status;
        res_action(res_count) <= out_action;
        res_count             <= res_count + 1;
      end if;
    end if;
  end process;

  ------------------------------------------------------------------------------
  -- Stimulus & check
  ------------------------------------------------------------------------------
  stim : process

    variable errors : natural := 0;
    variable n_sent : natural := 0;       -- frames fully sent
    variable n_file : natural := 0;

    -- Vector file
    file     vf    : text;
    variable fstat : file_open_status;
    variable L     : line;

    variable f0, f1 : byte_vec(0 to 63);

    -- Line parsing
    variable pos, t1f, t1l, t2f, t2l, t3f, t3l, t4f, t4l,
             t5f, t5l, t6f, t6l, t7f, t7l : integer;
    variable file_crc : std_logic;

    procedure fail(constant msg : in string) is
    begin
      errors := errors + 1;
      report msg severity error;
    end procedure;

    procedure idle(constant cycles : in natural) is
    begin
      for i in 1 to cycles loop
        wait until rising_edge(clk);
      end loop;
    end procedure;

    procedure pulse_table_clear is
    begin
      wait until rising_edge(clk);
      table_clear <= '1';
      wait until rising_edge(clk);
      table_clear <= '0';
      idle(2);
    end procedure;

    -- Send one frame with the in_valid / in_ready handshake, wait for the
    -- decision and compare it. exp_crc = '-' means: do not check dbg_crc_ok.
    procedure run_frame(constant name       : in string;
                        constant data       : in byte_vec;
                        constant ingress    : in port_idx_t;
                        constant gap_every  : in natural;
                        constant exp_mask   : in port_mask_t;
                        constant exp_status : in frame_status_t;
                        constant exp_action : in fwd_action_t;
                        constant exp_crc    : in std_logic) is
      constant n  : natural := data'length;
      variable before : natural;
      variable waited : natural;
    begin
      -- The core only takes a new frame when in_ready = '1'
      waited := 0;
      while in_ready /= '1' and waited < TIMEOUT loop
        wait until rising_edge(clk);
        waited := waited + 1;
      end loop;
      if in_ready /= '1' then
        fail(name & ": in_ready never returned to '1'");
        return;
      end if;

      before := res_count;

      for i in 0 to n - 1 loop
        in_valid <= '1';
        in_data  <= data(data'low + i);
        in_port  <= ingress;
        if i = n - 1 then
          in_last <= '1';
        else
          in_last <= '0';
        end if;
        -- The byte is transferred at the edge where in_ready = '1'
        waited := 0;
        loop
          wait until rising_edge(clk);
          exit when in_ready = '1';
          waited := waited + 1;
          if waited >= TIMEOUT then
            fail(name & ": in_ready dropped in the middle of the frame");
            in_valid <= '0';
            in_last  <= '0';
            return;
          end if;
        end loop;
        if gap_every > 0 and (i mod gap_every) = gap_every - 1 and i < n - 1 then
          in_valid <= '0';
          in_last  <= '0';
          wait until rising_edge(clk);
        end if;
      end loop;
      in_valid <= '0';
      in_last  <= '0';
      n_sent := n_sent + 1;

      -- Wait for the decision pulse
      waited := 0;
      while res_count = before and waited < TIMEOUT loop
        wait until rising_edge(clk);
        waited := waited + 1;
      end loop;
      if res_count = before then
        fail(name & ": no decision (out_valid) within " &
             integer'image(TIMEOUT) & " clocks");
        return;
      end if;

      -- Compare (the decision of this frame has index 'before')
      if res_mask(before) /= exp_mask then
        fail(name & ": out_mask wrong");
      end if;
      if res_status(before) /= exp_status then
        fail(name & ": out_status = " &
             frame_status_t'image(res_status(before)) & ", expected " &
             frame_status_t'image(exp_status));
      end if;
      if res_action(before) /= exp_action then
        fail(name & ": out_action = " &
             fwd_action_t'image(res_action(before)) & ", expected " &
             fwd_action_t'image(exp_action));
      end if;
      if exp_crc /= '-' and dbg_crc_ok /= exp_crc then
        fail(name & ": dbg_crc_ok wrong");
      end if;
      idle(2);
    end procedure;

    -- Tokenizer for the vector file lines
    procedure next_tok(constant s : in string;
                       variable p : inout integer;
                       variable tfirst : out integer;
                       variable tlast  : out integer) is
      variable q : integer := p;
    begin
      while q <= s'right loop
        exit when not is_sep(s(q));
        q := q + 1;
      end loop;
      tfirst := q;
      while q <= s'right loop
        exit when is_sep(s(q));
        q := q + 1;
      end loop;
      tlast := q - 1;
      p     := q;
    end procedure;

  begin
    f0 := from_hex(F0_HEX);
    f1 := from_hex(F1_HEX);

    -- Reset
    rst <= '1';
    idle(4);
    rst <= '0';
    idle(2);

    ----------------------------------------------------------------------------
    -- 1. Built-in sequence
    ----------------------------------------------------------------------------
    pulse_table_clear;

    run_frame("builtin 1: A->B ingress 0 (gaps), B unknown",
              f0, 0, 5, "00001110", ST_OK, ACT_FLOOD, '1');

    run_frame("builtin 2: B->A ingress 2, A known on P0",
              f1, 2, 0, "00000001", ST_OK, ACT_FORWARD, '1');

    run_frame("builtin 3: A->B ingress 3, bad FCS",
              flip(f0, 18, x"01"), 3, 0, "00000000", ST_CRC_ERROR, ACT_DROP, '0');

    run_frame("builtin 4: B->A again, A must still be on P0",
              f1, 2, 0, "00000001", ST_OK, ACT_FORWARD, '1');

    run_frame("builtin 5: A->B ingress 0, B known on P2",
              f0, 0, 0, "00000100", ST_OK, ACT_FORWARD, '1');

    run_frame("builtin 6: 40-byte runt",
              f0(0 to 39), 1, 0, "00000000", ST_RUNT, ACT_DROP, '-');

    pulse_table_clear;
    run_frame("builtin 7: B->A after table_clear, A unknown",
              f1, 2, 0, "00001011", ST_OK, ACT_FLOOD, '1');

    ----------------------------------------------------------------------------
    -- 2. Vectors from file (frames run in order from an empty MAC table)
    ----------------------------------------------------------------------------
    pulse_table_clear;

    file_open(fstat, vf, VECTOR_FILE, read_mode);
    if fstat = open_ok then
      while not endfile(vf) loop
        readline(vf, L);
        if L /= null then
          if L.all'length > 0 then
            pos := L.all'left;
            next_tok(L.all, pos, t1f, t1l);
            -- skip empty lines and comments
            if t1f <= L.all'right and L.all(t1f) /= '#' then
              next_tok(L.all, pos, t2f, t2l);
              next_tok(L.all, pos, t3f, t3l);
              next_tok(L.all, pos, t4f, t4l);
              next_tok(L.all, pos, t5f, t5l);
              next_tok(L.all, pos, t6f, t6l);
              next_tok(L.all, pos, t7f, t7l);
              if t7f > L.all'right or t7l < t7f then
                fail("incomplete line in vector file");
              else
                if L.all(t6f) = '1' then
                  file_crc := '1';
                else
                  file_crc := '0';
                end if;
                run_frame("file idx " & L.all(t1f to t1l),
                          from_hex(L.all(t7f to t7l)),
                          to_int(L.all(t2f to t2l)),
                          0,
                          to_mask(L.all(t3f to t3l)),
                          to_status(L.all(t4f to t4l)),
                          to_action(L.all(t5f to t5l)),
                          file_crc);
                n_file := n_file + 1;
              end if;
            end if;
          end if;
        end if;
      end loop;
      file_close(vf);
      report "vectors from file: " & integer'image(n_file) & " frames"
        severity note;
    else
      report "NOTE: vector file '" & VECTOR_FILE &
             "' not found; file part skipped" severity note;
    end if;

    idle(10);

    -- One decision per frame: detects missing and double pulses
    if res_count /= n_sent then
      fail("number of decisions = " & integer'image(res_count) &
           ", frames sent = " & integer'image(n_sent) &
           " (double or missing out_valid)");
    end if;

    if errors = 0 then
      report "tb_switch_core: PASS (" & integer'image(n_sent) &
             " frames checked)" severity note;
    else
      report "tb_switch_core: FAIL (" & integer'image(errors) & " errors)"
        severity note;
    end if;

    sim_done <= true;
    wait for 4 * CLK_PERIOD;
    assert errors = 0 report "tb_switch_core failed" severity failure;
    wait;
  end process;

end architecture sim;