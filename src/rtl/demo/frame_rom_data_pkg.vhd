--------------------------------------------------------------------------------
-- frame_rom_data_pkg.vhd
-- GENERATED FILE - FREEZE.
--
-- Data frame untuk ROM demo. Alamat byte = slot * ROM_SLOT_BYTES + offset.
-- Slot di luar ROM_FRAMES berisi nol (panjang 0). Jalankan slot 0..8 berurutan
-- setelah MAC table dikosongkan.
--
--   slot  0: ingress P0, mask 1110, OK/FLOOD - A->B, B belum dikenal
--   slot  1: ingress P2, mask 0001, OK/FORWARD - B->A
--   slot  2: ingress P1, mask 1101, OK/FLOOD - C->broadcast
--   slot  3: ingress P0, mask 0100, OK/FORWARD - A->B, known unicast
--   slot  4: ingress P0, mask 0000, OK/FILTER - D->A, A di port yang sama
--   slot  5: ingress P1, mask 0000, CRC_ERROR/DROP - E->B, FCS salah
--   slot  6: ingress P3, mask 0111, OK/FLOOD - F->E, E tidak dipelajari
--   slot  7: ingress P3, mask 0100, OK/FORWARD - A->B, A pindah ke port 3
--   slot  8: ingress P1, mask 1000, OK/FORWARD - C->A, A sekarang di port 3
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

package frame_rom_data_pkg is

  constant ROM_SLOTS      : natural := 16;   -- sesuai SW[3:0]
  constant ROM_FRAMES     : natural := 9;    -- jumlah frame yang terisi
  constant ROM_SLOT_BYTES : natural := 64;  -- ukuran tiap slot (pangkat 2)

  type rom_nat_array  is array (0 to ROM_SLOTS - 1) of natural;
  type rom_mask_array is array (0 to ROM_SLOTS - 1) of std_logic_vector(7 downto 0);
  type rom_byte_array is array (0 to ROM_SLOTS * ROM_SLOT_BYTES - 1)
                           of std_logic_vector(7 downto 0);

  -- Panjang frame (byte, termasuk FCS) per slot; 0 = slot kosong
  constant ROM_LEN : rom_nat_array := (64, 64, 64, 64, 64, 64, 64, 64, 64, 0, 0, 0, 0, 0, 0, 0);

  -- Port ingress yang dipakai saat frame slot ini dikirim
  constant ROM_INGRESS : rom_nat_array := (0, 2, 1, 0, 0, 1, 3, 3, 1, 0, 0, 0, 0, 0, 0, 0);

  -- Egress mask yang diharapkan (untuk assert di tb_demo_top)
  constant ROM_EXP_MASK : rom_mask_array := (x"0E", x"01", x"0D", x"04", x"00", x"00", x"07", x"04", x"08", x"00", x"00", x"00", x"00", x"00", x"00", x"00");

  constant ROM_DATA : rom_byte_array := (
    x"02", x"00", x"00", x"00", x"00", x"0B", x"02", x"00", x"00", x"00", x"00", x"0A", x"88", x"B5", x"00", x"01",
    x"02", x"03", x"04", x"05", x"06", x"07", x"08", x"09", x"0A", x"0B", x"0C", x"0D", x"0E", x"0F", x"10", x"11",
    x"12", x"13", x"14", x"15", x"16", x"17", x"18", x"19", x"1A", x"1B", x"1C", x"1D", x"1E", x"1F", x"20", x"21",
    x"22", x"23", x"24", x"25", x"26", x"27", x"28", x"29", x"2A", x"2B", x"2C", x"2D", x"39", x"7D", x"9E", x"B6",
    x"02", x"00", x"00", x"00", x"00", x"0A", x"02", x"00", x"00", x"00", x"00", x"0B", x"88", x"B5", x"10", x"11",
    x"12", x"13", x"14", x"15", x"16", x"17", x"18", x"19", x"1A", x"1B", x"1C", x"1D", x"1E", x"1F", x"20", x"21",
    x"22", x"23", x"24", x"25", x"26", x"27", x"28", x"29", x"2A", x"2B", x"2C", x"2D", x"2E", x"2F", x"30", x"31",
    x"32", x"33", x"34", x"35", x"36", x"37", x"38", x"39", x"3A", x"3B", x"3C", x"3D", x"2E", x"06", x"6D", x"B2",
    x"FF", x"FF", x"FF", x"FF", x"FF", x"FF", x"02", x"00", x"00", x"00", x"00", x"0C", x"88", x"B5", x"20", x"21",
    x"22", x"23", x"24", x"25", x"26", x"27", x"28", x"29", x"2A", x"2B", x"2C", x"2D", x"2E", x"2F", x"30", x"31",
    x"32", x"33", x"34", x"35", x"36", x"37", x"38", x"39", x"3A", x"3B", x"3C", x"3D", x"3E", x"3F", x"40", x"41",
    x"42", x"43", x"44", x"45", x"46", x"47", x"48", x"49", x"4A", x"4B", x"4C", x"4D", x"B5", x"65", x"9D", x"BB",
    x"02", x"00", x"00", x"00", x"00", x"0B", x"02", x"00", x"00", x"00", x"00", x"0A", x"88", x"B5", x"30", x"31",
    x"32", x"33", x"34", x"35", x"36", x"37", x"38", x"39", x"3A", x"3B", x"3C", x"3D", x"3E", x"3F", x"40", x"41",
    x"42", x"43", x"44", x"45", x"46", x"47", x"48", x"49", x"4A", x"4B", x"4C", x"4D", x"4E", x"4F", x"50", x"51",
    x"52", x"53", x"54", x"55", x"56", x"57", x"58", x"59", x"5A", x"5B", x"5C", x"5D", x"7F", x"A0", x"37", x"9A",
    x"02", x"00", x"00", x"00", x"00", x"0A", x"02", x"00", x"00", x"00", x"00", x"0D", x"88", x"B5", x"40", x"41",
    x"42", x"43", x"44", x"45", x"46", x"47", x"48", x"49", x"4A", x"4B", x"4C", x"4D", x"4E", x"4F", x"50", x"51",
    x"52", x"53", x"54", x"55", x"56", x"57", x"58", x"59", x"5A", x"5B", x"5C", x"5D", x"5E", x"5F", x"60", x"61",
    x"62", x"63", x"64", x"65", x"66", x"67", x"68", x"69", x"6A", x"6B", x"6C", x"6D", x"1E", x"9C", x"0F", x"EE",
    x"02", x"00", x"00", x"00", x"00", x"0B", x"02", x"00", x"00", x"00", x"00", x"0E", x"88", x"B5", x"50", x"51",
    x"52", x"53", x"55", x"55", x"56", x"57", x"58", x"59", x"5A", x"5B", x"5C", x"5D", x"5E", x"5F", x"60", x"61",
    x"62", x"63", x"64", x"65", x"66", x"67", x"68", x"69", x"6A", x"6B", x"6C", x"6D", x"6E", x"6F", x"70", x"71",
    x"72", x"73", x"74", x"75", x"76", x"77", x"78", x"79", x"7A", x"7B", x"7C", x"7D", x"6E", x"BF", x"3D", x"2F",
    x"02", x"00", x"00", x"00", x"00", x"0E", x"02", x"00", x"00", x"00", x"00", x"0F", x"88", x"B5", x"60", x"61",
    x"62", x"63", x"64", x"65", x"66", x"67", x"68", x"69", x"6A", x"6B", x"6C", x"6D", x"6E", x"6F", x"70", x"71",
    x"72", x"73", x"74", x"75", x"76", x"77", x"78", x"79", x"7A", x"7B", x"7C", x"7D", x"7E", x"7F", x"80", x"81",
    x"82", x"83", x"84", x"85", x"86", x"87", x"88", x"89", x"8A", x"8B", x"8C", x"8D", x"92", x"57", x"DE", x"84",
    x"02", x"00", x"00", x"00", x"00", x"0B", x"02", x"00", x"00", x"00", x"00", x"0A", x"88", x"B5", x"70", x"71",
    x"72", x"73", x"74", x"75", x"76", x"77", x"78", x"79", x"7A", x"7B", x"7C", x"7D", x"7E", x"7F", x"80", x"81",
    x"82", x"83", x"84", x"85", x"86", x"87", x"88", x"89", x"8A", x"8B", x"8C", x"8D", x"8E", x"8F", x"90", x"91",
    x"92", x"93", x"94", x"95", x"96", x"97", x"98", x"99", x"9A", x"9B", x"9C", x"9D", x"9A", x"D2", x"44", x"4B",
    x"02", x"00", x"00", x"00", x"00", x"0A", x"02", x"00", x"00", x"00", x"00", x"0C", x"88", x"B5", x"80", x"81",
    x"82", x"83", x"84", x"85", x"86", x"87", x"88", x"89", x"8A", x"8B", x"8C", x"8D", x"8E", x"8F", x"90", x"91",
    x"92", x"93", x"94", x"95", x"96", x"97", x"98", x"99", x"9A", x"9B", x"9C", x"9D", x"9E", x"9F", x"A0", x"A1",
    x"A2", x"A3", x"A4", x"A5", x"A6", x"A7", x"A8", x"A9", x"AA", x"AB", x"AC", x"AD", x"59", x"07", x"5E", x"C0",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00",
    x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00", x"00"
  );

end package frame_rom_data_pkg;
