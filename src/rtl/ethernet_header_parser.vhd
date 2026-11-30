--------------------------------------------------------------------------------
-- ethernet_header_parser.vhd
-- Ethernet II header parser, one byte per clock.
--
-- Owner : Member 2
--
-- Purpose
--   Watches the byte stream of ONE frame (same stream that feeds crc32_eth)
--   and extracts the fields needed by the MAC table / forwarding engine, plus
--   the total frame length (needed for RUNT / OVERSIZE checks).
--
-- Usage
--   Feed the whole frame (including the 4-byte FCS) one byte per clock with
--   in_valid = '1' (idle cycles between bytes are allowed). Assert in_last = '1'
--   on the final byte.
--
--   hdr_valid : one-clock pulse, one clock after the 14th byte was accepted.
--               dst_mac / src_mac / ethertype are valid in that cycle and
--               HOLD their value until the next hdr_valid pulse.
--               Never pulses for a frame shorter than 14 bytes.
--
--   frame_end : one-clock pulse, one clock after the byte with in_last = '1'.
--               frame_len     = number of bytes in the frame (including FCS),
--                               saturated at MAX_FRAME_BYTES + 1 so that an
--                               oversize frame is detectable without a wide
--                               counter.
--               frame_has_hdr = '1' if the frame had at least 14 bytes (i.e.
--                               hdr_valid pulsed during this frame, and
--                               dst_mac/src_mac/ethertype belong to it).
--               If the frame is exactly 14 bytes long, hdr_valid and
--               frame_end pulse in the same clock.
--
--   The byte counter restarts automatically after the last byte, so frames
--   can follow back-to-back without idle cycles.
--
-- Notes
--   * clear aborts the frame in progress (no frame_end pulse). A byte arriving
--     on the same clock as clear is ignored (same behaviour as crc32_eth).
--   * This module does NOT validate anything (length policy, CRC). It only
--     reports; the decision is made by switch_core.
--   * MAC byte order follows switch_pkg: the first byte received is the MSB,
--     dst_mac(47 downto 40) = byte 0.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;

entity ethernet_header_parser is
  port (
    clk           : in  std_logic;
    rst           : in  std_logic;                  -- sync reset, active '1'
    clear         : in  std_logic;                  -- abort frame in progress

    in_valid      : in  std_logic;
    in_data       : in  byte_t;
    in_last       : in  std_logic;

    -- Header fields
    hdr_valid     : out std_logic;                  -- 1 clock per frame (if >= 14 bytes)
    dst_mac       : out mac_addr_t;
    src_mac       : out mac_addr_t;
    ethertype     : out std_logic_vector(15 downto 0);

    -- End-of-frame information
    frame_end     : out std_logic;                  -- 1 clock per frame
    frame_len     : out natural range 0 to MAX_FRAME_BYTES + 1;
    frame_has_hdr : out std_logic
  );
end entity ethernet_header_parser;

architecture rtl of ethernet_header_parser is

  -- Number of bytes accepted so far in the current frame (saturating).
  signal byte_cnt : natural range 0 to MAX_FRAME_BYTES + 1 := 0;

  -- Shift register holding the first 14 bytes (dst 6 + src 6 + type 2 = 112 bits).
  -- After 14 shifts: [111:64] = dst, [63:16] = src, [15:0] = ethertype.
  signal hdr_sh : std_logic_vector(8 * ETH_HEADER_BYTES - 1 downto 0)
                  := (others => '0');

begin

  process (clk)
    variable cnt_next : natural range 0 to MAX_FRAME_BYTES + 1;
    variable sh_next  : std_logic_vector(8 * ETH_HEADER_BYTES - 1 downto 0);
  begin
    if rising_edge(clk) then
      -- Pulses default to '0'
      hdr_valid <= '0';
      frame_end <= '0';

      if rst = '1' then
        byte_cnt      <= 0;
        hdr_sh        <= (others => '0');
        dst_mac       <= (others => '0');
        src_mac       <= (others => '0');
        ethertype     <= (others => '0');
        frame_len     <= 0;
        frame_has_hdr <= '0';

      elsif clear = '1' then
        byte_cnt <= 0;                 -- abort: forget everything about this frame

      elsif in_valid = '1' then

        -- Saturating byte counter
        if byte_cnt < MAX_FRAME_BYTES + 1 then
          cnt_next := byte_cnt + 1;
        else
          cnt_next := byte_cnt;
        end if;

        -- Capture the header: shift in the first 14 bytes
        if byte_cnt < ETH_HEADER_BYTES then
          sh_next := hdr_sh(8 * ETH_HEADER_BYTES - 9 downto 0) & in_data;
          hdr_sh  <= sh_next;

          -- 14th byte: publish the header fields
          if byte_cnt = ETH_HEADER_BYTES - 1 then
            dst_mac   <= sh_next(111 downto 64);
            src_mac   <= sh_next(63 downto 16);
            ethertype <= sh_next(15 downto 0);
            hdr_valid <= '1';
          end if;
        end if;

        -- End of frame
        if in_last = '1' then
          frame_end <= '1';
          frame_len <= cnt_next;
          if cnt_next >= ETH_HEADER_BYTES then
            frame_has_hdr <= '1';
          else
            frame_has_hdr <= '0';
          end if;
          byte_cnt <= 0;               -- ready for the next frame
        else
          byte_cnt <= cnt_next;
        end if;

      end if;
    end if;
  end process;

end architecture rtl;