--------------------------------------------------------------------------------
-- frame_sender.vhd
-- Sends ONE frame from frame_rom to switch_core, one byte per clock, with the
-- same in_valid / in_ready handshake the testbench uses (board demo only).
--
-- Usage
--   Pulse start = '1' for one clock (the debounced BTN0) while busy = '0'.
--   The slot given on slot_sel at that moment is latched; later changes of the
--   switches do not disturb a frame that is being sent. start is ignored while
--   busy = '1'.
--
--   The frame is sent with in_valid = '1' until every byte has been accepted
--   (in_valid = '1' and in_ready = '1' on the same clock). in_data / in_last /
--   in_port are stable while in_valid = '1' and in_ready = '0', so the core can
--   make us wait as long as it needs.
--
--   done    : one-clock pulse after the last byte was accepted by the core
--             (the decision of switch_core comes a few clocks later).
--   skipped : one-clock pulse if the selected slot is empty (length 0); then
--             nothing is sent.
--   busy    : '1' from start until done / skipped.
--
-- ROM timing
--   frame_rom has a registered read (1 clock latency). To send one byte per
--   clock without bubbles, the ROM address is looked ahead: on the clock where
--   a byte is accepted the address of the NEXT byte is presented, so it is
--   available on in_data in the next clock. While nothing is accepted the same
--   address is presented again, which keeps in_data stable.
--
-- States
--   S_IDLE : wait for start, latch the slot
--   S_PREP : slot is now stable -> read length / ingress, present address 0
--   S_SEND : in_valid = '1', stream the bytes
--
-- Synthesizable: no wait statements, no simulation-only constructs.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;
use work.frame_rom_data_pkg.all;

entity frame_sender is
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;                    -- sync reset, active '1'

    -- Control
    start       : in  std_logic;                    -- 1-clock pulse
    slot_sel    : in  std_logic_vector(3 downto 0); -- SW[3:0]
    busy        : out std_logic;
    done        : out std_logic;                    -- 1 clock
    skipped     : out std_logic;                    -- 1 clock (empty slot)

    -- frame_rom
    rom_slot    : out std_logic_vector(3 downto 0);
    rom_addr    : out natural range 0 to ROM_SLOT_BYTES - 1;
    rom_data    : in  byte_t;
    rom_len     : in  natural range 0 to ROM_SLOT_BYTES;
    rom_ingress : in  port_idx_t;

    -- switch_core
    in_valid    : out std_logic;
    in_ready    : in  std_logic;
    in_data     : out byte_t;
    in_last     : out std_logic;
    in_port     : out port_idx_t
  );
end entity frame_sender;

architecture rtl of frame_sender is

  type state_t is (S_IDLE, S_PREP, S_SEND);
  signal state : state_t := S_IDLE;

  signal slot_r    : std_logic_vector(3 downto 0) := (others => '0');
  signal idx       : natural range 0 to ROM_SLOT_BYTES - 1 := 0;  -- byte being sent
  signal len_r     : natural range 0 to ROM_SLOT_BYTES     := 0;
  signal ingress_r : port_idx_t := 0;

  signal accept : std_logic;      -- the core takes the current byte this clock
  signal last_b : std_logic;      -- the current byte is the last of the frame
  signal addr_i : natural range 0 to ROM_SLOT_BYTES - 1;

begin

  accept <= '1' when (state = S_SEND and in_ready = '1') else '0';
  last_b <= '1' when (state = S_SEND and idx = len_r - 1) else '0';

  -- Look-ahead address: next byte when this one is accepted (and it is not the
  -- last one), otherwise keep the current address.
  addr_i <= idx + 1 when (accept = '1' and last_b = '0') else idx;

  -- ROM side
  rom_slot <= slot_r;
  rom_addr <= addr_i;

  -- Core side
  in_valid <= '1' when state = S_SEND else '0';
  in_data  <= rom_data;
  in_last  <= last_b;
  in_port  <= ingress_r;

  busy <= '0' when state = S_IDLE else '1';

  process (clk)
  begin
    if rising_edge(clk) then
      done    <= '0';
      skipped <= '0';

      if rst = '1' then
        state     <= S_IDLE;
        slot_r    <= (others => '0');
        idx       <= 0;
        len_r     <= 0;
        ingress_r <= 0;

      else
        case state is

          when S_IDLE =>
            if start = '1' then
              slot_r <= slot_sel;
              idx    <= 0;
              state  <= S_PREP;
            end if;

          when S_PREP =>
            -- slot_r is stable: metadata is valid and ROM address 0 is being read
            len_r     <= rom_len;
            ingress_r <= rom_ingress;
            if rom_len = 0 then
              skipped <= '1';              -- empty slot: nothing to send
              state   <= S_IDLE;
            else
              state   <= S_SEND;
            end if;

          when S_SEND =>
            if accept = '1' then
              if last_b = '1' then
                done  <= '1';
                idx   <= 0;
                state <= S_IDLE;
              else
                idx   <= idx + 1;
              end if;
            end if;

        end case;
      end if;
    end if;
  end process;

end architecture rtl;