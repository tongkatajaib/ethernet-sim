--------------------------------------------------------------------------------
-- frame_buffer.vhd
-- Single-frame store-and-forward buffer (one byte per clock in, one byte per
-- clock out).
--
-- Owner : Member 2
--
-- Why it exists
--   The forwarding decision (CRC ok? length ok? which port?) is only known
--   AFTER the last byte of the frame has arrived. The frame bytes are therefore
--   stored here while the decision is being made, and read out afterwards
--   (or thrown away with discard).
--
-- Write side
--   Send bytes with wr_valid = '1' only while wr_ready = '1'. Assert wr_last = '1'
--   on the final byte. Bytes presented while wr_ready = '0' are ignored.
--   After the last byte the buffer holds the complete frame:
--     frame_ready    = '1'  (stays '1' until the frame is read out or discarded)
--     frame_len      = number of bytes stored
--     frame_overflow = '1'  if the frame was longer than DEPTH. The extra bytes
--                           were dropped and only the first DEPTH bytes are
--                           stored. The user should treat such a frame as
--                           invalid and use discard.
--
-- Read side
--   Pulse rd_start = '1' (one clock) while frame_ready = '1'. Starting on the
--   second clock after rd_start the frame is streamed out one byte per clock:
--     rd_valid = '1', rd_data = byte, rd_last = '1' on the final byte.
--   rd_busy = '1' while the read-out is being issued. When the last byte has
--   been issued the buffer is free again (wr_ready returns to '1'); the last
--   byte itself is still visible on rd_data for exactly one more clock.
--   rd_start while frame_ready = '0' is ignored.
--
-- discard
--   Drops the frame in the buffer (or the frame currently being written, or an
--   ongoing read-out) and makes the buffer ready for a new frame. Has priority
--   over wr_valid on the same clock. Use it for CRC-error, runt and oversize
--   frames, and for frames that do not need to be forwarded.
--
-- Implementation notes
--   * Plain array with one write port and one synchronous read port, without
--     reset on the read data, so synthesis tools infer block RAM.
--   * Only one frame at a time. A new frame cannot be accepted until the
--     previous one is read out or discarded (wr_ready = '0' in the meantime).
--     This is enough for the demo because switch_core reports one decision per
--     frame; a deeper design would need several frame slots.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;

entity frame_buffer is
  generic (
    DEPTH : positive := FRAME_BUF_BYTES
  );
  port (
    clk            : in  std_logic;
    rst            : in  std_logic;                 -- sync reset, active '1'
    discard        : in  std_logic;                 -- drop the stored frame

    -- Write side
    wr_valid       : in  std_logic;
    wr_data        : in  byte_t;
    wr_last        : in  std_logic;
    wr_ready       : out std_logic;

    -- Status of the stored frame
    frame_ready    : out std_logic;                 -- complete frame is stored
    frame_len      : out natural range 0 to DEPTH;
    frame_overflow : out std_logic;

    -- Read side
    rd_start       : in  std_logic;                 -- 1-clock pulse
    rd_busy        : out std_logic;
    rd_valid       : out std_logic;
    rd_data        : out byte_t;
    rd_last        : out std_logic
  );
end entity frame_buffer;

architecture rtl of frame_buffer is

  type state_t is (ST_WRITE, ST_FULL, ST_READ);
  signal state : state_t := ST_WRITE;

  type ram_t is array (0 to DEPTH - 1) of byte_t;
  signal mem : ram_t;

  signal wr_ptr  : natural range 0 to DEPTH     := 0;  -- bytes written so far
  signal rd_ptr  : natural range 0 to DEPTH - 1 := 0;  -- next address to read
  signal len_r   : natural range 0 to DEPTH     := 0;  -- length of stored frame
  signal ovf_w   : std_logic := '0';                   -- overflow, frame being written
  signal ovf_r   : std_logic := '0';                   -- overflow, stored frame
  signal rd_q    : byte_t;                             -- RAM read data register

begin

  wr_ready       <= '1' when state = ST_WRITE else '0';
  frame_ready    <= '1' when state = ST_FULL  else '0';
  rd_busy        <= '1' when state = ST_READ  else '0';
  frame_len      <= len_r;
  frame_overflow <= ovf_r;
  rd_data        <= rd_q;

  process (clk)
    variable wr_next  : natural range 0 to DEPTH;
    variable ovf_next : std_logic;
  begin
    if rising_edge(clk) then

      -- Synchronous RAM read, every clock, no reset (block RAM friendly).
      -- Together with rd_valid/rd_last below, rd_q is aligned with them.
      rd_q <= mem(rd_ptr);

      rd_valid <= '0';
      rd_last  <= '0';

      if rst = '1' then
        state <= ST_WRITE;
        wr_ptr <= 0;
        rd_ptr <= 0;
        len_r  <= 0;
        ovf_w  <= '0';
        ovf_r  <= '0';

      elsif discard = '1' then
        state  <= ST_WRITE;
        wr_ptr <= 0;
        rd_ptr <= 0;
        len_r  <= 0;
        ovf_w  <= '0';
        ovf_r  <= '0';

      else
        case state is

          -- Collect a frame ---------------------------------------------------
          when ST_WRITE =>
            if wr_valid = '1' then
              ovf_next := ovf_w;
              if wr_ptr < DEPTH then
                mem(wr_ptr) <= wr_data;
                wr_next := wr_ptr + 1;
              else
                wr_next  := wr_ptr;       -- buffer full: drop this byte
                ovf_next := '1';
              end if;

              if wr_last = '1' then
                len_r  <= wr_next;
                ovf_r  <= ovf_next;
                ovf_w  <= '0';
                wr_ptr <= 0;
                state  <= ST_FULL;
              else
                wr_ptr <= wr_next;
                ovf_w  <= ovf_next;
              end if;
            end if;

          -- Complete frame stored, waiting for read-out or discard ------------
          when ST_FULL =>
            if rd_start = '1' then
              state <= ST_READ;           -- rd_ptr is already 0
            end if;

          -- Stream the frame out ---------------------------------------------
          when ST_READ =>
            -- The RAM read at this clock edge fetches mem(rd_ptr), so rd_q is
            -- valid together with rd_valid / rd_last below.
            rd_valid <= '1';
            if rd_ptr = len_r - 1 then    -- last byte issued
              rd_last <= '1';
              rd_ptr  <= 0;
              state   <= ST_WRITE;        -- buffer free again
            else
              rd_ptr  <= rd_ptr + 1;
            end if;

        end case;
      end if;
    end if;
  end process;

end architecture rtl;