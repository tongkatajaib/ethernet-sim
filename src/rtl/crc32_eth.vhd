


-- Ethernet CRC-32 (Frame Check Sequence) checker, one byte per clock.
--

--
--
-- Usage
--   Input the ENTIRE frame, including the 4-byte FCS, one byte per clock with
--   in_valid='1' (bytes may be interspersed with idle cycles). Assert in_last='1'
--   on the last byte (the final FCS byte). One clock after the last byte:
--     crc_done = '1' for one clock cycle
--     crc_ok   = '1' if the frame FCS is valid
--     crc_fcs  = resulting CRC (already XORed with 0xFFFFFFFF)
--   crc_ok and crc_fcs retain their values until the next frame finishes.
--
--   The CRC register automatically resets to its initial value after the last
--   byte, so the next frame may follow immediately (back-to-back, without idle).
--
-- Algorithm (reflected convention, LSB-first per byte)
--   init       = 0xFFFFFFFF
--   polynomial = 0xEDB88320 (reflected from 0x04C11DB7)
--   final XOR  = 0xFFFFFFFF
--   When the entire frame (including FCS) is processed and valid, the CRC
--   register before the final XOR equals the constant CRC32_RESIDUE = 0xDEBB20E3.
--   This is what is checked here; there is no need to compare the 4 FCS bytes
--   separately.
--
-- Notes
--   * When only calculating the CRC (without FCS), crc_fcs is the FCS value
--     that should be appended (lowest byte transmitted first). crc_ok is
--     meaningless in that case.
--   * clear aborts the frame currently in progress (e.g., if a frame is dropped
--     for being too long). Any byte arriving on the same clock as clear is
--     ignored.
--------------------------------------------------------------------------------
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;

entity crc32_eth is
  port (
    clk      : in  std_logic;
    rst      : in  std_logic;                      -- Sync reset , active  '1''s
    clear    : in  std_logic;                      -- clear processing frame

    in_valid : in  std_logic;
    in_data  : in  byte_t;
    in_last  : in  std_logic;

    crc_done : out std_logic;                      -- 1 clock per frame
    crc_ok   : out std_logic;                      -- '1' if FCS is conrect
    crc_fcs  : out std_logic_vector(31 downto 0)   -- CRC hasil after XOR
  );
end entity crc32_eth;

architecture rtl of crc32_eth is

  signal crc_reg : std_logic_vector(31 downto 0) := CRC32_INIT;

  -- Proses satu byte pada register CRC (reflected, LSB-first).
  function crc32_byte(crc  : std_logic_vector(31 downto 0);
                      data : byte_t) return std_logic_vector is
    variable c : std_logic_vector(31 downto 0) := crc;
  begin
    c(7 downto 0) := c(7 downto 0) xor data;
    for i in 0 to 7 loop
      if c(0) = '1' then
        c := ('0' & c(31 downto 1)) xor CRC32_POLY_REV;
      else
        c := '0' & c(31 downto 1);
      end if;
    end loop;
    return c;
  end function;

begin

  process (clk)
    variable nxt : std_logic_vector(31 downto 0);
  begin
    if rising_edge(clk) then
      crc_done <= '0';

      if rst = '1' then
        crc_reg <= CRC32_INIT;
        crc_ok  <= '0';
        crc_fcs <= (others => '0');

      elsif clear = '1' then
        crc_reg <= CRC32_INIT;

      elsif in_valid = '1' then
        nxt := crc32_byte(crc_reg, in_data);

        if in_last = '1' then
          crc_fcs  <= nxt xor CRC32_XOR_OUT;
          if nxt = CRC32_RESIDUE then
            crc_ok <= '1';
          else
            crc_ok <= '0';
          end if;
          crc_done <= '1';
          crc_reg  <= CRC32_INIT;     -- Ffor next frame
        else
          crc_reg  <= nxt;
        end if;
      end if;
    end if;
  end process;

end architecture rtl;
