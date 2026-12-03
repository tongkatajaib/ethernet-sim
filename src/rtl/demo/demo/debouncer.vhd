--------------------------------------------------------------------------------
-- debouncer.vhd
-- Debounce + synchronizer + one-pulse for a push button (board demo only).
--
-- Why
--   A mechanical button bounces for a few milliseconds, and without this module
--   one press could be read as many presses (= many frames sent). The button is
--   also asynchronous to the clock, so it passes a 2-flip-flop synchronizer
--   first.
--
-- Behaviour
--   * btn_in must be different from the current stable value for
--     STABLE_CYCLES consecutive clocks before the output changes.
--   * level : the debounced button state (use it for reset-type buttons).
--   * pulse : one-clock pulse when level goes from '0' to '1' (a "press").
--             Releasing the button gives no pulse.
--
-- Generic
--   STABLE_CYCLES : clocks the input must be stable. The default is 10 ms at
--   125 MHz. tb_demo_top uses a tiny value to keep the simulation short.
--
-- Synthesizable: no wait statements, no simulation-only constructs.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;

entity debouncer is
  generic (
    STABLE_CYCLES : positive := 1_250_000      -- 10 ms @ 125 MHz
  );
  port (
    clk    : in  std_logic;
    btn_in : in  std_logic;                    -- raw button (asynchronous)
    level  : out std_logic;                    -- debounced level
    pulse  : out std_logic                     -- 1 clock on a press
  );
end entity debouncer;

architecture rtl of debouncer is

  signal sync0, sync1 : std_logic := '0';      -- synchronizer
  signal stable       : std_logic := '0';      -- debounced value
  signal stable_prev  : std_logic := '0';
  signal cnt          : natural range 0 to STABLE_CYCLES := 0;

  -- Tell Vivado these two flip-flops form a synchronizer chain
  attribute ASYNC_REG : string;
  attribute ASYNC_REG of sync0 : signal is "TRUE";
  attribute ASYNC_REG of sync1 : signal is "TRUE";

begin

  level <= stable;
  pulse <= stable and not stable_prev;

  process (clk)
  begin
    if rising_edge(clk) then
      sync0       <= btn_in;
      sync1       <= sync0;
      stable_prev <= stable;

      if sync1 /= stable then
        -- input differs from the stable value: count how long it stays so
        if cnt = STABLE_CYCLES - 1 then
          stable <= sync1;
          cnt    <= 0;
        else
          cnt <= cnt + 1;
        end if;
      else
        cnt <= 0;                              -- bounce back: start over
      end if;
    end if;
  end process;

end architecture rtl;