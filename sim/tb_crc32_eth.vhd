--------------------------------------------------------------------------------
-- tb_crc32_eth.vhd
-- Testbench self-checking untuk crc32_eth. Tidak perlu melihat waveform:
-- hasilnya PASS atau FAIL (assert severity failure) di console.
--
-- Pemilik : Member 1
-- Hanya untuk simulasi (tidak disintesis).
--
-- Vektor uji
--   1. Built-in (hard-coded, independen dari generator):
--        * "123456789" -> CRC 0xCBF43926 (nilai baku CRC-32)
--        * "123456789" + FCS yang benar -> ok
--        * bit di data / di FCS di-flip -> tidak ok
--        * frame 1 byte (0x00) -> CRC 0xD202EF8D
--        * frame golden 64 byte dari gen_frames.py -> ok; varian rusak -> tidak ok
--        * byte diselingi idle (gap), frame back-to-back, clear dan reset
--          di tengah frame
--   2. Dari file sim/vectors/ethernet_frames.txt (dibuat gen_frames.py).
--      Jika file tidak ditemukan, bagian ini dilewati dengan NOTE.
--
-- Menjalankan
--   GHDL (dari root repo):
--     ghdl -a --std=93c src/rtl/switch_pkg.vhd src/rtl/crc32_eth.vhd sim/tb_crc32_eth.vhd
--     ghdl -r --std=93c tb_crc32_eth
--   Vivado: set generic VECTOR_FILE ke path absolut file vektor
--           (path relatif dihitung dari direktori kerja simulator).
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.switch_pkg.all;

entity tb_crc32_eth is
  generic (
    VECTOR_FILE : string := "sim/vectors/ethernet_frames.txt"
  );
end entity tb_crc32_eth;

architecture sim of tb_crc32_eth is

  constant CLK_PERIOD  : time    := 8 ns;      -- 125 MHz
  constant MAX_RESULTS : natural := 128;

  type byte_vec  is array (natural range <>) of byte_t;
  type fcs_array is array (0 to MAX_RESULTS - 1) of std_logic_vector(31 downto 0);

  -- Nilai referensi (dari Python/zlib, bukan dihitung ulang di sini)
  constant CRC_123456789   : std_logic_vector(31 downto 0) := x"CBF43926";
  constant CRC_ZERO_BYTE   : std_logic_vector(31 downto 0) := x"D202EF8D";
  -- crc_fcs untuk frame yang FCS-nya benar = not(residue 0xDEBB20E3)
  constant FCS_OUT_VALID   : std_logic_vector(31 downto 0) := x"2144DF1C";

  -- Frame 0 dari gen_frames.py (64 byte, FCS benar)
  constant GOLDEN_HEX : string :=
    "02000000000B02000000000A88B5000102030405060708090A0B0C0D0E0F1011" &
    "12131415161718191A1B1C1D1E1F202122232425262728292A2B2C2D397D9EB6";

  signal clk      : std_logic := '0';
  signal rst      : std_logic := '1';
  signal clear    : std_logic := '0';
  signal in_valid : std_logic := '0';
  signal in_data  : byte_t    := (others => '0');
  signal in_last  : std_logic := '0';
  signal crc_done : std_logic;
  signal crc_ok   : std_logic;
  signal crc_fcs  : std_logic_vector(31 downto 0);

  signal sim_done : boolean := false;

  -- Hasil yang ditangkap monitor setiap crc_done
  signal res_count : natural := 0;
  signal res_ok    : std_logic_vector(0 to MAX_RESULTS - 1) := (others => 'U');
  signal res_fcs   : fcs_array := (others => (others => 'U'));

  ------------------------------------------------------------------------------
  -- Fungsi bantu
  ------------------------------------------------------------------------------
  function hex_nibble(c : character) return natural is
  begin
    case c is
      when '0' to '9' => return character'pos(c) - character'pos('0');
      when 'A' to 'F' => return character'pos(c) - character'pos('A') + 10;
      when 'a' to 'f' => return character'pos(c) - character'pos('a') + 10;
      when others =>
        assert false report "karakter hex tidak valid" severity failure;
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

  function from_str(s : string) return byte_vec is
    variable r : byte_vec(0 to s'length - 1);
  begin
    for i in r'range loop
      r(i) := std_logic_vector(to_unsigned(character'pos(s(s'left + i)), 8));
    end loop;
    return r;
  end function;

  function cat(a, b : byte_vec) return byte_vec is
    variable r : byte_vec(0 to a'length + b'length - 1);
  begin
    for i in 0 to a'length - 1 loop
      r(i) := a(a'low + i);
    end loop;
    for i in 0 to b'length - 1 loop
      r(a'length + i) := b(b'low + i);
    end loop;
    return r;
  end function;

  -- Salinan 'a' dengan byte ke-idx di-XOR 'm' (untuk merusak satu bit)
  function flip(a : byte_vec; idx : natural; m : byte_t) return byte_vec is
    variable r : byte_vec(0 to a'length - 1);
  begin
    for i in 0 to a'length - 1 loop
      r(i) := a(a'low + i);
    end loop;
    r(idx) := r(idx) xor m;
    return r;
  end function;

  function is_sep(c : character) return boolean is
  begin
    return character'pos(c) <= 32;   -- spasi, tab, CR, LF
  end function;

begin



  -- DUT
  dut : entity work.crc32_eth
    port map (
      clk      => clk,
      rst      => rst,
      clear    => clear,
      in_valid => in_valid,
      in_data  => in_data,
      in_last  => in_last,
      crc_done => crc_done,
      crc_ok   => crc_ok,
      crc_fcs  => crc_fcs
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

  
  -- Monitor: tangkap hasil setiap kali crc_done = '1'.
  -- Pulsa yang lebih panjang dari 1 clock akan terhitung ganda -> terdeteksi.

  monitor : process (clk)
  begin
    if rising_edge(clk) then
      if crc_done = '1' and res_count < MAX_RESULTS then
        res_ok(res_count)  <= crc_ok;
        res_fcs(res_count) <= crc_fcs;
        res_count          <= res_count + 1;
      end if;
    end if;
  end process;

  ------------------------------------------------------------------------------
  -- Stimulus & Check
  ------------------------------------------------------------------------------
  stim : process

    variable errors : natural := 0;
    variable exp_n  : natural := 0;
    variable exp_ok  : std_logic_vector(0 to MAX_RESULTS - 1) := (others => '0');
    variable exp_chk : std_logic_vector(0 to MAX_RESULTS - 1) := (others => '0');
    variable exp_fcs : fcs_array := (others => (others => '0'));

    -- file vektor
    file     vf    : text;
    variable fstat : file_open_status;
    variable L     : line;
    variable n_file : natural := 0;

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

    -- Kirim satu frame, satu byte per clock. Jika gap_every > 0, sisipkan satu
    -- clock idle setelah setiap gap_every byte. with_last = false -> frame
    -- tidak diakhiri (untuk menguji clear/reset di tengah frame).
    -- Setelah prosedur ini in_valid masih '1' sampai clock berikutnya sehingga
    -- pemanggilan berurutan menghasilkan frame back-to-back.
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

    -- Catat hasil yang diharapkan untuk frame berikutnya yang diakhiri.
    procedure expect(constant name  : in string;
                     constant ok    : in std_logic;
                     constant chk   : in boolean;
                     constant fcs   : in std_logic_vector(31 downto 0)) is
    begin
      report "frame #" & integer'image(exp_n) & ": " & name severity note;
      exp_ok(exp_n) := ok;
      if chk then
        exp_chk(exp_n) := '1';
      else
        exp_chk(exp_n) := '0';
      end if;
      exp_fcs(exp_n) := fcs;
      exp_n := exp_n + 1;
    end procedure;

    -- Tokenizer sederhana untuk baris file vektor
    procedure next_tok(constant s : in string;
                       variable pos : inout integer;
                       variable tfirst : out integer;
                       variable tlast  : out integer) is
      variable p : integer := pos;
    begin
      while p <= s'right loop
        exit when not is_sep(s(p));
        p := p + 1;
      end loop;
      tfirst := p;
      while p <= s'right loop
        exit when is_sep(s(p));
        p := p + 1;
      end loop;
      tlast := p - 1;
      pos   := p;
    end procedure;

    variable msg_digits : byte_vec(0 to 8);
    variable fcs_bytes  : byte_vec(0 to 3);
    variable golden     : byte_vec(0 to 63);

    -- variabel parsing
    variable pos, t1f, t1l, t2f, t2l, t3f, t3l, t4f, t4l, t5f, t5l, t6f, t6l, t7f, t7l
      : integer;
    variable file_ok : std_logic;

  begin
    msg_digits := from_str("123456789");
    fcs_bytes  := from_hex("26" & "39" & "F4" & "CB");  -- 0xCBF43926 little-endian
    golden     := from_hex(GOLDEN_HEX);

    -- Reset
    rst <= '1';
    idle(4);
    rst <= '0';
    idle(2);

    ----------------------------------------------------------------------------
    -- 1. "123456789" tanpa FCS: CRC baku 0xCBF43926 (crc_ok tidak bermakna)
    ----------------------------------------------------------------------------
    expect("123456789 tanpa FCS -> CRC 0xCBF43926", '0', true, CRC_123456789);
    drive_frame(msg_digits, 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 2. "123456789" + FCS benar
    ----------------------------------------------------------------------------
    expect("123456789 + FCS benar -> ok", '1', true, FCS_OUT_VALID);
    drive_frame(cat(msg_digits, fcs_bytes), 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 3. Satu bit data di-flip
    ----------------------------------------------------------------------------
    expect("bit data di-flip -> tidak ok", '0', false, x"00000000");
    drive_frame(flip(cat(msg_digits, fcs_bytes), 4, x"01"), 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 4. Satu bit FCS di-flip (byte FCS terakhir, MSB)
    ----------------------------------------------------------------------------
    expect("bit FCS di-flip -> tidak ok", '0', false, x"00000000");
    drive_frame(flip(cat(msg_digits, fcs_bytes), 12, x"80"), 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 5. Frame 1 byte (0x00): CRC 0xD202EF8D; sekaligus menguji in_last
    --    pada byte pertama
    ----------------------------------------------------------------------------
    expect("frame 1 byte 0x00 -> CRC 0xD202EF8D", '0', true, CRC_ZERO_BYTE);
    drive_frame(from_hex("00"), 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 6. Frame golden 64 byte dari gen_frames.py
    ----------------------------------------------------------------------------
    expect("golden 64 byte -> ok", '1', true, FCS_OUT_VALID);
    drive_frame(golden, 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 7. Golden dengan satu bit payload di-flip (FCS tidak berubah)
    ----------------------------------------------------------------------------
    expect("golden payload di-flip -> tidak ok", '0', false, x"00000000");
    drive_frame(flip(golden, 18, x"01"), 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 8. Golden dengan idle disisipkan setiap 3 byte (in_valid putus-putus)
    ----------------------------------------------------------------------------
    expect("golden dengan gap tiap 3 byte -> ok", '1', true, FCS_OUT_VALID);
    drive_frame(golden, 3, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 9. Back-to-back tanpa idle: benar, rusak, benar
    ----------------------------------------------------------------------------
    expect("back-to-back #1 benar -> ok",     '1', true,  FCS_OUT_VALID);
    expect("back-to-back #2 rusak -> tidak ok", '0', false, x"00000000");
    expect("back-to-back #3 benar -> ok",     '1', true,  FCS_OUT_VALID);
    drive_frame(golden, 0, true);
    drive_frame(flip(golden, 30, x"10"), 0, true);
    drive_frame(golden, 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 10. clear di tengah frame: 10 byte tanpa akhir, clear, lalu frame penuh.
    --     Frame parsial tidak boleh menghasilkan crc_done, dan frame penuh
    --     berikutnya harus tetap ok.
    ----------------------------------------------------------------------------
    drive_frame(golden(0 to 9), 0, false);
    idle(1);
    clear <= '1';
    wait until rising_edge(clk);
    clear <= '0';
    expect("setelah clear di tengah frame -> ok", '1', true, FCS_OUT_VALID);
    drive_frame(golden, 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 11. rst di tengah frame, lalu frame penuh
    ----------------------------------------------------------------------------
    drive_frame(golden(0 to 19), 0, false);
    idle(1);
    rst <= '1';
    idle(2);
    rst <= '0';
    idle(1);
    expect("setelah reset di tengah frame -> ok", '1', true, FCS_OUT_VALID);
    drive_frame(golden, 0, true);
    idle(3);

    ----------------------------------------------------------------------------
    -- 12. Vektor dari file (dibuat oleh tools/gen_frames.py)
    ----------------------------------------------------------------------------
    file_open(fstat, vf, VECTOR_FILE, read_mode);
    if fstat = open_ok then
      while not endfile(vf) loop
        readline(vf, L);
        if L /= null then
          if L.all'length > 0 then
            pos := L.all'left;
            next_tok(L.all, pos, t1f, t1l);
            -- lewati baris kosong dan komentar
            if t1f <= L.all'right and L.all(t1f) /= '#' then
              next_tok(L.all, pos, t2f, t2l);
              next_tok(L.all, pos, t3f, t3l);
              next_tok(L.all, pos, t4f, t4l);
              next_tok(L.all, pos, t5f, t5l);
              next_tok(L.all, pos, t6f, t6l);
              next_tok(L.all, pos, t7f, t7l);
              if t7f > L.all'right or t7l < t7f then
                fail("baris file vektor tidak lengkap");
              else
                if L.all(t6f) = '1' then
                  file_ok := '1';
                else
                  file_ok := '0';
                end if;
                if file_ok = '1' then
                  expect("file idx " & L.all(t1f to t1l) & " (fcs ok)",
                         '1', true, FCS_OUT_VALID);
                else
                  expect("file idx " & L.all(t1f to t1l) & " (fcs salah)",
                         '0', false, x"00000000");
                end if;
                drive_frame(from_hex(L.all(t7f to t7l)), 0, true);
                idle(2);
                n_file := n_file + 1;
              end if;
            end if;
          end if;
        end if;
      end loop;
      file_close(vf);
      report "vektor dari file: " & integer'image(n_file) & " frame" severity note;
    else
      report "NOTE: file vektor '" & VECTOR_FILE &
             "' tidak ditemukan; bagian file dilewati" severity note;
    end if;

    -- Tunggu hasil terakhir, then compare
    idle(8);

    if res_count /= exp_n then
      fail("jumlah crc_done = " & integer'image(res_count) &
           ", diharapkan " & integer'image(exp_n) &
           " (pulsa ganda atau hilang)");
    end if;

    for i in 0 to exp_n - 1 loop
      if i < res_count then
        if res_ok(i) /= exp_ok(i) then
          fail("frame #" & integer'image(i) & ": crc_ok salah");
        end if;
        if exp_chk(i) = '1' and res_fcs(i) /= exp_fcs(i) then
          fail("frame #" & integer'image(i) & ": crc_fcs salah");
        end if;
      end if;
    end loop;

    if errors = 0 then
      report "tb_crc32_eth: PASS (" & integer'image(exp_n) & " frame diperiksa)"
        severity note;
    else
      report "tb_crc32_eth: FAIL (" & integer'image(errors) & " error)"
        severity note;
    end if;

    sim_done <= true;
    wait for 4 * CLK_PERIOD;
    assert errors = 0 report "tb_crc32_eth gagal" severity failure;
    wait;
  end process;

end architecture sim;
