--------------------------------------------------------------------------------
-- demo_top.vhd
-- Top-level of the Zybo Z7-10 board demo (synthesis top module).
--
-- Idea
--   No real Ethernet cable is involved: the test frames are stored in a ROM
--   (made by tools/gen_frames.py). You choose a frame with the slide switches,
--   press a button to "send" it into switch_core, and the decision of the
--   switch is shown on the LEDs.
--
-- Controls
--   SW[3:0]  : frame slot in the ROM (0..15)
--   BTN0     : send the selected frame
--   BTN1     : clear the MAC table
--   BTN2     : not used
--   BTN3     : reset the whole system
--
-- Indicators
--   LD0..LD3 : egress mask (LD0 = port 0, ...)
--   RGB LED  : green = frame valid and processed, red = frame dropped
--              (CRC error / runt / oversize), blue = heartbeat (shows that
--              the 125 MHz clock is running)
--
-- Block diagram
--
--   SW  ---- 2-FF sync ----------------------+
--   BTN0 -- debouncer -- pulse --> frame_sender <-- frame_rom
--   BTN1 -- debouncer -- pulse -->(table_clear)       |
--   BTN3 -- debouncer -- level --> reset              v
--                                  switch_core(rtl) --> result_display --> LEDs
--
-- Notes
--   * A short power-on reset (POR_CYCLES clocks) is generated internally, so
--     the demo works without pressing BTN3 after programming.
--   * The 125 MHz clock comes from the Ethernet PHY clock output (pin K17).
--     The PHY reset pin PHYRSTB (E17) must NOT be driven low in this design,
--     otherwise the clock stops. Do not constrain or drive that pin.
--   * The generics of the top are only changed by tb_demo_top (short debounce,
--     no heartbeat) to keep the simulation fast; the defaults are for the board.
--   * Some internal signals are marked MARK_DEBUG so they can be added to an
--     ILA (Vivado: Set Up Debug) without changing this file.
--
-- Synthesizable: no wait statements, no simulation-only constructs.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;
use work.frame_rom_data_pkg.all;

entity demo_top is
  generic (
    N_PORTS             : positive := DEFAULT_N_PORTS;
    TABLE_ENTRIES       : positive := MAC_TABLE_ENTRIES;
    DEBOUNCE_CYCLES     : positive := 1_250_000;     -- 10 ms @ 125 MHz
    DISPLAY_HOLD_CYCLES : natural  := 0;             -- 0 = hold until next frame
    HEARTBEAT_PERIOD    : natural  := 125_000_000;   -- 1 s; 0 = no heartbeat
    POR_CYCLES          : positive := 16             -- power-on reset length
  );
  port (
    clk    : in  std_logic;                          -- 125 MHz (K17)
    sw     : in  std_logic_vector(3 downto 0);
    btn    : in  std_logic_vector(3 downto 0);
    led    : out std_logic_vector(3 downto 0);
    led6_r : out std_logic;
    led6_g : out std_logic;
    led6_b : out std_logic
  );
end entity demo_top;

architecture rtl of demo_top is

  -- Reset
  signal por_cnt    : natural range 0 to POR_CYCLES := 0;
  signal por_active : std_logic;
  signal rst_btn    : std_logic;
  signal sys_rst    : std_logic;

  -- Button pulses
  signal send_pulse : std_logic;
  signal clr_pulse  : std_logic;

  -- Slide switches, synchronized
  signal sw_s0, sw_s1 : std_logic_vector(3 downto 0) := (others => '0');
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of sw_s0 : signal is "TRUE";
  attribute ASYNC_REG of sw_s1 : signal is "TRUE";

  -- frame_rom <-> frame_sender
  signal rom_slot    : std_logic_vector(3 downto 0);
  signal rom_addr    : natural range 0 to ROM_SLOT_BYTES - 1;
  signal rom_data    : byte_t;
  signal rom_len     : natural range 0 to ROM_SLOT_BYTES;
  signal rom_ingress : port_idx_t;
  signal rom_exp     : port_mask_t;              -- not used on the board

  -- frame_sender <-> switch_core
  signal snd_busy    : std_logic;
  signal snd_done    : std_logic;
  signal snd_skipped : std_logic;
  signal core_valid  : std_logic;
  signal core_ready  : std_logic;
  signal core_data   : byte_t;
  signal core_last   : std_logic;
  signal core_port   : port_idx_t;
  signal start_ok    : std_logic;                -- a press that really starts a frame

  -- switch_core outputs
  signal out_valid      : std_logic;
  signal out_mask       : port_mask_t;
  signal out_status     : frame_status_t;
  signal out_action     : fwd_action_t;
  signal dbg_crc_ok     : std_logic;
  signal dbg_lookup_hit : std_logic;
  signal dbg_state      : std_logic_vector(3 downto 0);

  -- ILA candidates
  attribute MARK_DEBUG : string;
  attribute MARK_DEBUG of dbg_state      : signal is "TRUE";
  attribute MARK_DEBUG of dbg_crc_ok     : signal is "TRUE";
  attribute MARK_DEBUG of dbg_lookup_hit : signal is "TRUE";
  attribute MARK_DEBUG of out_valid      : signal is "TRUE";
  attribute MARK_DEBUG of out_mask       : signal is "TRUE";
  attribute MARK_DEBUG of core_valid     : signal is "TRUE";
  attribute MARK_DEBUG of core_ready     : signal is "TRUE";

  -- Heartbeat on the blue channel (dim, short flash once per period)
  signal hb_cnt  : natural range 0 to HEARTBEAT_PERIOD := 0;
  signal hb_on   : std_logic := '0';
  signal pwm_cnt : natural range 0 to 255 := 0;

begin

  ------------------------------------------------------------------------------
  -- Reset: short power-on reset OR BTN3
  ------------------------------------------------------------------------------
  por_active <= '1' when por_cnt < POR_CYCLES else '0';
  sys_rst    <= por_active or rst_btn;

  process (clk)
  begin
    if rising_edge(clk) then
      if por_cnt < POR_CYCLES then
        por_cnt <= por_cnt + 1;
      end if;
      -- 2-FF synchronizer for the slide switches
      sw_s0 <= sw;
      sw_s1 <= sw_s0;
    end if;
  end process;

  ------------------------------------------------------------------------------
  -- Buttons
  ------------------------------------------------------------------------------
  u_deb_send : entity work.debouncer
    generic map (STABLE_CYCLES => DEBOUNCE_CYCLES)
    port map (clk => clk, btn_in => btn(0), level => open, pulse => send_pulse);

  u_deb_clear : entity work.debouncer
    generic map (STABLE_CYCLES => DEBOUNCE_CYCLES)
    port map (clk => clk, btn_in => btn(1), level => open, pulse => clr_pulse);

  u_deb_rst : entity work.debouncer
    generic map (STABLE_CYCLES => DEBOUNCE_CYCLES)
    port map (clk => clk, btn_in => btn(3), level => rst_btn, pulse => open);

  -- Only a press while the sender is idle starts a frame (and blanks the display)
  start_ok <= send_pulse and not snd_busy;

  ------------------------------------------------------------------------------
  -- ROM and sender
  ------------------------------------------------------------------------------
  u_rom : entity work.frame_rom
    port map (
      clk            => clk,
      slot           => rom_slot,
      byte_addr      => rom_addr,
      rd_data        => rom_data,
      frame_len      => rom_len,
      frame_ingress  => rom_ingress,
      frame_exp_mask => rom_exp
    );

  u_sender : entity work.frame_sender
    port map (
      clk         => clk,
      rst         => sys_rst,
      start       => send_pulse,
      slot_sel    => sw_s1,
      busy        => snd_busy,
      done        => snd_done,
      skipped     => snd_skipped,
      rom_slot    => rom_slot,
      rom_addr    => rom_addr,
      rom_data    => rom_data,
      rom_len     => rom_len,
      rom_ingress => rom_ingress,
      in_valid    => core_valid,
      in_ready    => core_ready,
      in_data     => core_data,
      in_last     => core_last,
      in_port     => core_port
    );

  ------------------------------------------------------------------------------
  -- The switch (real implementation, not the stub)
  ------------------------------------------------------------------------------
  u_core : entity work.switch_core(rtl)
    generic map (
      N_PORTS       => N_PORTS,
      TABLE_ENTRIES => TABLE_ENTRIES
    )
    port map (
      clk            => clk,
      rst            => sys_rst,
      table_clear    => clr_pulse,
      in_valid       => core_valid,
      in_ready       => core_ready,
      in_data        => core_data,
      in_last        => core_last,
      in_port        => core_port,
      out_valid      => out_valid,
      out_mask       => out_mask,
      out_status     => out_status,
      out_action     => out_action,
      dbg_crc_ok     => dbg_crc_ok,
      dbg_lookup_hit => dbg_lookup_hit,
      dbg_state      => dbg_state
    );

  ------------------------------------------------------------------------------
  -- Display
  ------------------------------------------------------------------------------
  u_display : entity work.result_display
    generic map (HOLD_CYCLES => DISPLAY_HOLD_CYCLES)
    port map (
      clk        => clk,
      rst        => sys_rst,
      clear      => start_ok,
      out_valid  => out_valid,
      out_mask   => out_mask,
      out_status => out_status,
      led        => led,
      rgb_r      => led6_r,
      rgb_g      => led6_g
    );

  ------------------------------------------------------------------------------
  -- Heartbeat: a dim blue flash (1/8 of the period) proves the clock runs
  ------------------------------------------------------------------------------
  process (clk)
  begin
    if rising_edge(clk) then
      if pwm_cnt = 255 then
        pwm_cnt <= 0;
      else
        pwm_cnt <= pwm_cnt + 1;
      end if;

      if HEARTBEAT_PERIOD > 0 then
        if hb_cnt = HEARTBEAT_PERIOD - 1 then
          hb_cnt <= 0;
        else
          hb_cnt <= hb_cnt + 1;
        end if;
        if hb_cnt < HEARTBEAT_PERIOD / 8 then
          hb_on <= '1';
        else
          hb_on <= '0';
        end if;
      end if;
    end if;
  end process;

  led6_b <= '1' when (hb_on = '1' and pwm_cnt < 32) else '0';   -- 12.5% duty

end architecture rtl;