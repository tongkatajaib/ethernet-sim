--------------------------------------------------------------------------------
-- result_display.vhd
-- Shows the decision of switch_core on the board LEDs (board demo only).
--
-- What is shown
--   led[3:0]  : egress mask, one LED per port (LD0 = port 0 ... LD3 = port 3).
--               All off for FILTER and DROP (the mask is empty).
--   rgb_g     : green = frame was valid (status = ST_OK; this includes FILTER).
--   rgb_r     : red   = frame was dropped (CRC error, runt or oversize).
--   (the blue channel is not used here, demo_top uses it as a heartbeat)
--
-- Hold behaviour
--   The result is LATCHED when out_valid pulses, so it is visible after the
--   one-clock pulse is gone. It is cleared:
--     * by 'clear' (the start of the next frame), or
--     * after HOLD_CYCLES clocks if HOLD_CYCLES > 0 (e.g. 125_000_000 = 1 s).
--       HOLD_CYCLES = 0 means: hold until the next frame is started.
--
-- RGB brightness
--   The Zybo Z7 manual advises PWM with a duty cycle of at most 50% for the
--   RGB LED (a steady '1' is far too bright). A free-running 8-bit counter
--   gives PWM_ON/256 duty (default 64/256 = 25%).
--
-- Synthesizable: no wait statements, no simulation-only constructs.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.switch_pkg.all;

entity result_display is
  generic (
    HOLD_CYCLES : natural := 0;                  -- 0 = hold until next frame
    PWM_ON      : natural range 1 to 128 := 64   -- duty = PWM_ON / 256 (<= 50%)
  );
  port (
    clk        : in  std_logic;
    rst        : in  std_logic;                  -- sync reset, active '1'
    clear      : in  std_logic;                  -- new frame started: blank the display

    out_valid  : in  std_logic;                  -- decision pulse from switch_core
    out_mask   : in  port_mask_t;
    out_status : in  frame_status_t;

    led        : out std_logic_vector(3 downto 0);
    rgb_r      : out std_logic;
    rgb_g      : out std_logic
  );
end entity result_display;

architecture rtl of result_display is

  signal shown    : std_logic := '0';
  signal mask_r   : std_logic_vector(3 downto 0) := (others => '0');
  signal drop_r   : std_logic := '0';
  signal hold_cnt : natural range 0 to HOLD_CYCLES := 0;

  signal pwm_cnt  : unsigned(7 downto 0) := (others => '0');
  signal pwm_on_s : std_logic;

begin

  pwm_on_s <= '1' when pwm_cnt < PWM_ON else '0';

  led   <= mask_r when shown = '1' else "0000";
  rgb_g <= pwm_on_s when (shown = '1' and drop_r = '0') else '0';
  rgb_r <= pwm_on_s when (shown = '1' and drop_r = '1') else '0';

  process (clk)
  begin
    if rising_edge(clk) then
      pwm_cnt <= pwm_cnt + 1;

      if rst = '1' or clear = '1' then
        shown    <= '0';
        hold_cnt <= 0;

      elsif out_valid = '1' then
        shown    <= '1';
        hold_cnt <= 0;
        mask_r   <= out_mask(3 downto 0);
        if out_status = ST_OK then
          drop_r <= '0';
        else
          drop_r <= '1';
        end if;

      elsif shown = '1' and HOLD_CYCLES > 0 then
        if hold_cnt = HOLD_CYCLES - 1 then
          shown    <= '0';
          hold_cnt <= 0;
        else
          hold_cnt <= hold_cnt + 1;
        end if;
      end if;
    end if;
  end process;

end architecture rtl;