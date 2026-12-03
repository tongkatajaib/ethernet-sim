--------------------------------------------------------------------------------
-- tb_ethernet_header_parser.vhd
-- Self-checking testbench for ethernet_header_parser. No waveform needed: the
-- result is PASS or FAIL (assert severity failure) on the console.
--
-- Owner : Member 2
-- Simulation only (not synthesized).
--
-- How the expected values are obtained
--   For every frame that is sent, the expected dst/src/ethertype/length are
--   extracted from the frame bytes by this testbench itself (procedures
--   exp_hdr / exp_end), so any frame can be added without hand-computing
--   anything. In addition, the first frame is checked against hard-coded
--   values as an independent cross-check.
--
-- Test vectors
--   1. Built-in:
--        * golden 64-byte frame (same as frame #0 of gen_frames.py)
--        * valid bytes interspersed with idle cycles (gap every 3 bytes and
--          gap after every byte)
--        * frames of 1, 13 and 14 bytes (header boundary; 14 bytes means
--          hdr_valid and frame_end in the same clock)
--        * back-to-back frames with different headers
--        * 1518 / 1519 / 1600 byte frames (length saturates at 1519)
--        * clear in the middle of a frame (before and after the header),
--          clear on the same clock as a byte with in_last, reset in the
--          middle of a frame
--   2. From sim/vectors/ethernet_frames.txt (made by gen_frames.py). The last
--      column of every line is the frame in hex. If the file is not found,
--      this part is skipped with a NOTE.
--
-- Run
--   GHDL (from the repo root):
--     ghdl -a --std=93c src/rtl/switch_pkg.vhd src/rtl/ethernet_header_parser.vhd sim/tb_ethernet_header_parser.vhd
--     ghdl -r --std=93c tb_ethernet_header_parser
--   Vivado: set generic VECTOR_FILE to the absolute path of the vector file
--           (a relative path is resolved from the simulator working directory).
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.switch_pkg.all;

entity tb_ethernet_header_parser is
  generic (
    VECTOR_FILE : string := "sim/vectors/ethernet_frames.txt"
  );
end entity tb_ethernet_header_parser;

architecture sim of tb_ethernet_header_parser is

  constant CLK_PERIOD  : time    := 8 ns;      -- 125 MHz
  constant MAX_EVENTS  : natural := 128;
  constant MAX_LEN_OUT : natural := MAX_FRAME_BYTES + 1;   -- saturation value

  type byte_vec    is array (natural range <>) of byte_t;
  type mac_array   is array (0 to MAX_EVENTS - 1) of mac_addr_t;
  type etype_array is array (0 to MAX_EVENTS - 1) of std_logic_vector(15 downto 0);
  type len_array   is array (0 to MAX_EVENTS - 1) of natural;

  -- Frame #0 of gen_frames.py (64 bytes, correct FCS)
  constant GOLDEN_HEX : string :=
    "02000000000B02000000000A88B5000102030405060708090A0B0C0D0E0F1011" &
    "12131415161718191A1B1C1D1E1F202122232425262728292A2B2C2D397D9EB6";

  signal clk           : std_logic := '0';
  signal rst           : std_logic := '1';
  signal clear         : std_logic := '0';
  signal in_valid      : std_logic := '0';
  signal in_data       : byte_t    := (others => '0');
  signal in_last       : std_logic := '0';

  signal hdr_valid     : std_logic;
  signal dst_mac       : mac_addr_t;
  signal src_mac       : mac_addr_t;
  signal ethertype     : std_logic_vector(15 downto 0);
  signal frame_end     : std_logic;
  signal frame_len     : natural range 0 to MAX_FRAME_BYTES + 1;
  signal frame_has_hdr : std_logic;

  signal sim_done : boolean := false;

  -- Results captured by the monitor
  signal hdr_n   : natural := 0;
  signal h_dst   : mac_array   := (others => (others => 'U'));
  signal h_src   : mac_array   := (others => (others => 'U'));
  signal h_type  : etype_array := (others => (others => 'U'));

  signal end_n   : natural := 0;
  signal e_len   : len_array := (others => 0);
  signal e_has   : std_logic_vector(0 to MAX_EVENTS - 1) := (others => 'U');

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

  -- Copy of 'a' with byte idx XORed with m (used to make a different header)
  function flip(a : byte_vec; idx : natural; m : byte_t) return byte_vec is
    variable r : byte_vec(0 to a'length - 1);
  begin
    for i in 0 to a'length - 1 loop
      r(i) := a(a'low + i);
    end loop;
    r(idx) := r(idx) xor m;
    return r;
  end function;

  -- Frame of n bytes: 0,1,2,...,255,0,1,... (header = 00 01 02 ... 0D)
  function ramp(n : natural) return byte_vec is
    variable r : byte_vec(0 to n - 1);
  begin
    for i in 0 to n - 1 loop
      r(i) := std_logic_vector(to_unsigned(i mod 256, 8));
    end loop;
    return r;
  end function;

  function is_sep(c : character) return boolean is
  begin
    return character'pos(c) <= 32;   -- space, tab, CR, LF
  end function;

  -- Index of the first non-separator character (s'right + 1 if none)
  function first_nonsep(s : string) return integer is
    variable p : integer := s'left;
  begin
    while p <= s'right and is_sep(s(p)) loop
      p := p + 1;
    end loop;
    return p;
  end function;

begin

  -- DUT
  dut : entity work.ethernet_header_parser
    port map (
      clk           => clk,
      rst           => rst,
      clear         => clear,
      in_valid      => in_valid,
      in_data       => in_data,
      in_last       => in_last,
      hdr_valid     => hdr_valid,
      dst_mac       => dst_mac,
      src_mac       => src_mac,
      ethertype     => ethertype,
      frame_end     => frame_end,
      frame_len     => frame_len,
      frame_has_hdr => frame_has_hdr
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

  -- Monitor: capture the outputs on every hdr_valid / frame_end pulse.
  -- A pulse longer than one clock is counted twice -> detected by the counters.
  monitor : process (clk)
  begin
    if rising_edge(clk) then
      if hdr_valid = '1' and hdr_n < MAX_EVENTS then
        h_dst(hdr_n)  <= dst_mac;
        h_src(hdr_n)  <= src_mac;
        h_type(hdr_n) <= ethertype;
        hdr_n         <= hdr_n + 1;
      end if;
      if frame_end = '1' and end_n < MAX_EVENTS then
        e_len(end_n) <= frame_len;
        e_has(end_n) <= frame_has_hdr;
        end_n        <= end_n + 1;
      end if;
    end if;
  end process;

  ------------------------------------------------------------------------------
  -- Stimulus & check
  ------------------------------------------------------------------------------
  stim : process

    variable errors : natural := 0;

    -- Expected hdr_valid events (one per frame that reaches 14 bytes)
    variable exp_h_n    : natural := 0;
    variable exp_h_dst  : mac_array   := (others => (others => '0'));
    variable exp_h_src  : mac_array   := (others => (others => '0'));
    variable exp_h_type : etype_array := (others => (others => '0'));

    -- Expected frame_end events (one per frame terminated by in_last)
    variable exp_e_n    : natural := 0;
    variable exp_e_len  : len_array := (others => 0);
    variable exp_e_has  : std_logic_vector(0 to MAX_EVENTS - 1) := (others => '0');

    -- Vector file
    file     vf     : text;
    variable fstat  : file_open_status;
    variable L      : line;
    variable n_file : natural := 0;
    variable p      : integer;
    variable tf, tl : integer;

    variable golden : byte_vec(0 to 63);

    procedure fail(constant msg : in string) is
    begin
      errors := errors + 1;
      report msg severity error;
    end procedure;

    procedure idle(constant cycles : in natural) is
    begin
      for i in 1 to cycles loop
        wait until rising_edge(clk);
        in_valid <= '0';
        in_last  <= '0';
      end loop;
    end procedure;

    -- Send one frame, one byte per clock. If gap_every > 0, insert one idle
    -- clock after every gap_every bytes. with_last = false -> no in_last (used
    -- for clear / reset in the middle of a frame). After this procedure
    -- in_valid is still '1' until the next clock, so consecutive calls give
    -- back-to-back frames.
    procedure drive_frame(constant data      : in byte_vec;
                          constant gap_every : in natural;
                          constant with_last : in boolean) is
      constant n : natural := data'length;
    begin
      for i in 0 to n - 1 loop
        wait until rising_edge(clk);
        in_valid <= '1';
        in_data  <= data(data'low + i);
        if i = n - 1 and with_last then
          in_last <= '1';
        else
          in_last <= '0';
        end if;
        if gap_every > 0 and (i mod gap_every) = gap_every - 1 and i < n - 1 then
          wait until rising_edge(clk);
          in_valid <= '0';
          in_last  <= '0';
        end if;
      end loop;
    end procedure;

    -- Record the hdr_valid event expected for this frame (needs >= 14 bytes)
    procedure exp_hdr(constant data : in byte_vec) is
      variable d : mac_addr_t;
      variable s : mac_addr_t;
    begin
      for k in 0 to 5 loop
        d(47 - 8 * k downto 40 - 8 * k) := data(data'low + k);
        s(47 - 8 * k downto 40 - 8 * k) := data(data'low + 6 + k);
      end loop;
      if exp_h_n >= MAX_EVENTS then
        fail("testbench: too many expected header events");
      else
        exp_h_dst(exp_h_n)  := d;
        exp_h_src(exp_h_n)  := s;
        exp_h_type(exp_h_n) := data(data'low + 12) & data(data'low + 13);
        exp_h_n := exp_h_n + 1;
      end if;
    end procedure;

    -- Record the frame_end event expected for this frame
    procedure exp_end(constant data : in byte_vec) is
      variable len : natural := data'length;
    begin
      if len > MAX_LEN_OUT then
        len := MAX_LEN_OUT;                 -- DUT counter saturates
      end if;
      if exp_e_n >= MAX_EVENTS then
        fail("testbench: too many expected end events");
      else
        exp_e_len(exp_e_n) := len;
        if data'length >= ETH_HEADER_BYTES then
          exp_e_has(exp_e_n) := '1';
        else
          exp_e_has(exp_e_n) := '0';
        end if;
        exp_e_n := exp_e_n + 1;
      end if;
    end procedure;

    -- Send a complete frame and register all expectations for it
    procedure send(constant data      : in byte_vec;
                   constant gap_every : in natural) is
    begin
      if data'length >= ETH_HEADER_BYTES then
        exp_hdr(data);
      end if;
      exp_end(data);
      drive_frame(data, gap_every, true);
    end procedure;

    -- Find the last whitespace-separated token of a line
    procedure last_tok(constant s : in string;
                       variable tfirst : out integer;
                       variable tlast  : out integer) is
      variable q : integer := s'right;
    begin
      while q >= s'left and is_sep(s(q)) loop
        q := q - 1;
      end loop;
      tlast := q;
      while q >= s'left and not is_sep(s(q)) loop
        q := q - 1;
      end loop;
      tfirst := q + 1;
    end procedure;

  begin
    golden := from_hex(GOLDEN_HEX);

    -- Reset
    rst <= '1';
    idle(4);
    rst <= '0';
    idle(2);

    ----------------------------------------------------------------------------
    -- 1. Golden 64-byte frame (also cross-checked with hard-coded values below)
    ----------------------------------------------------------------------------
    send(golden, 0);
    idle(3);

    ----------------------------------------------------------------------------
    -- 2. Golden frame with an idle clock after every 3 bytes
    ----------------------------------------------------------------------------
    send(golden, 3);
    idle(3);

    ----------------------------------------------------------------------------
    -- 3. Golden frame with an idle clock after every byte
    ----------------------------------------------------------------------------
    send(golden, 1);
    idle(3);

    ----------------------------------------------------------------------------
    -- 4. Header boundary: 1, 13 (no header) and 14 bytes (header + end together)
    ----------------------------------------------------------------------------
    send(ramp(1), 0);
    idle(3);
    send(ramp(13), 0);
    idle(3);
    send(ramp(14), 0);
    idle(3);

    ----------------------------------------------------------------------------
    -- 5. Back-to-back frames with different headers, no idle in between
    ----------------------------------------------------------------------------
    send(golden, 0);
    send(flip(golden, 0, x"01"), 0);     -- different dst
    send(flip(golden, 6, x"FF"), 0);     -- different src
    send(flip(golden, 13, x"0F"), 0);    -- different ethertype
    send(ramp(13), 0);                   -- short frame right after a long one
    send(golden, 0);
    idle(3);

    ----------------------------------------------------------------------------
    -- 6. Length limits: 1518 (max), 1519 and 1600 (both reported as 1519)
    ----------------------------------------------------------------------------
    send(ramp(MAX_FRAME_BYTES), 0);
    idle(3);
    send(ramp(MAX_FRAME_BYTES + 1), 0);
    idle(3);
    send(ramp(1600), 0);
    idle(3);

    ----------------------------------------------------------------------------
    -- 7. clear in the middle of the header: no hdr_valid, no frame_end
    ----------------------------------------------------------------------------
    drive_frame(golden(0 to 9), 0, false);
    idle(1);
    clear <= '1';
    wait until rising_edge(clk);
    clear <= '0';
    send(golden, 0);                     -- next frame must be parsed normally
    idle(3);

    ----------------------------------------------------------------------------
    -- 8. clear after the header: hdr_valid already happened, no frame_end
    ----------------------------------------------------------------------------
    drive_frame(golden(0 to 19), 0, false);
    exp_hdr(golden);                     -- header event of the aborted frame
    idle(1);
    clear <= '1';
    wait until rising_edge(clk);
    clear <= '0';
    send(flip(golden, 3, x"55"), 0);
    idle(3);

    ----------------------------------------------------------------------------
    -- 9. clear on the same clock as a byte with in_last: byte is ignored,
    --    so there must be no frame_end
    ----------------------------------------------------------------------------
    drive_frame(golden(0 to 4), 0, false);
    wait until rising_edge(clk);
    in_valid <= '1';
    in_data  <= x"AA";
    in_last  <= '1';
    clear    <= '1';
    wait until rising_edge(clk);
    clear    <= '0';
    in_valid <= '0';
    in_last  <= '0';
    send(golden, 0);
    idle(3);

    ----------------------------------------------------------------------------
    -- 10. rst in the middle of a frame (after the header), then a full frame
    ----------------------------------------------------------------------------
    drive_frame(golden(0 to 19), 0, false);
    exp_hdr(golden);
    idle(1);
    rst <= '1';
    idle(2);
    rst <= '0';
    idle(1);
    send(golden, 0);
    idle(3);

    ----------------------------------------------------------------------------
    -- 11. Vectors from file (made by tools/gen_frames.py): last column = frame
    ----------------------------------------------------------------------------
    file_open(fstat, vf, VECTOR_FILE, read_mode);
    if fstat = open_ok then
      while not endfile(vf) loop
        readline(vf, L);
        if L /= null and L.all'length > 0 then
          p := first_nonsep(L.all);
          -- skip empty lines and comments
          if p <= L.all'right and L.all(p) /= '#' then
            last_tok(L.all, tf, tl);
            if tl >= tf then
              send(from_hex(L.all(tf to tl)), 0);
              idle(2);
              n_file := n_file + 1;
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

    -- Wait for the last results, then compare
    idle(8);

    if hdr_n /= exp_h_n then
      fail("number of hdr_valid pulses = " & integer'image(hdr_n) &
           ", expected " & integer'image(exp_h_n) &
           " (double or missing pulse)");
    end if;
    if end_n /= exp_e_n then
      fail("number of frame_end pulses = " & integer'image(end_n) &
           ", expected " & integer'image(exp_e_n) &
           " (double or missing pulse)");
    end if;

    for i in 0 to exp_h_n - 1 loop
      if i < hdr_n then
        if h_dst(i) /= exp_h_dst(i) then
          fail("header #" & integer'image(i) & ": dst_mac wrong");
        end if;
        if h_src(i) /= exp_h_src(i) then
          fail("header #" & integer'image(i) & ": src_mac wrong");
        end if;
        if h_type(i) /= exp_h_type(i) then
          fail("header #" & integer'image(i) & ": ethertype wrong");
        end if;
      end if;
    end loop;

    for i in 0 to exp_e_n - 1 loop
      if i < end_n then
        if e_len(i) /= exp_e_len(i) then
          fail("frame #" & integer'image(i) & ": frame_len = " &
               integer'image(e_len(i)) & ", expected " &
               integer'image(exp_e_len(i)));
        end if;
        if e_has(i) /= exp_e_has(i) then
          fail("frame #" & integer'image(i) & ": frame_has_hdr wrong");
        end if;
      end if;
    end loop;

    -- Independent cross-check of the first frame with hard-coded values
    if hdr_n > 0 then
      if h_dst(0) /= x"02000000000B" then
        fail("golden: dst_mac /= 02:00:00:00:00:0B");
      end if;
      if h_src(0) /= x"02000000000A" then
        fail("golden: src_mac /= 02:00:00:00:00:0A");
      end if;
      if h_type(0) /= x"88B5" then
        fail("golden: ethertype /= 0x88B5");
      end if;
    end if;

    if errors = 0 then
      report "tb_ethernet_header_parser: PASS (" & integer'image(exp_e_n) &
             " frames, " & integer'image(exp_h_n) & " headers checked)"
        severity note;
    else
      report "tb_ethernet_header_parser: FAIL (" & integer'image(errors) &
             " errors)" severity note;
    end if;

    sim_done <= true;
    wait for 4 * CLK_PERIOD;
    assert errors = 0 report "tb_ethernet_header_parser failed" severity failure;
    wait;
  end process;

end architecture sim;