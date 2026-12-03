--------------------------------------------------------------------------------
-- tb_demo_top.vhd
-- Self-checking testbench for demo_top: it "presses the buttons" like a person
-- at the board and checks the LEDs. Result is PASS or FAIL
-- (assert severity failure) on the console; no waveform needed.
--
-- Owner : Member 4 (demo)
-- Simulation only (not synthesized).
--
-- demo_top is instantiated with short generics (debounce = 4 clocks, no
-- heartbeat, display held until the next frame) so the simulation is fast.
--
-- Scenario (same as the table in the project document, section 8.2)
--   1. BTN1: clear the MAC table
--   2. For slot 0..8: set SW, press BTN0, check LD0..LD3 and the RGB LED
--        slot  ingress  expected LD3..LD0   RGB
--         0      P0        1110             green   flood, A learned on P0
--         1      P2        0001             green   B -> A
--         2      P1        1101             green   broadcast
--         3      P0        0100             green   known unicast
--         4      P0        0000             green   filter
--         5      P1        0000             red     bad FCS, drop
--         6      P3        0111             green   E not learned -> flood
--         7      P3        0100             green   A moved to P3
--         8      P1        1000             green   C -> A
--      The expected mask is ALSO compared with ROM_EXP_MASK of the generated
--      package, so the ROM content and this table must agree.
--   3. BTN3 (reset): display blank, MAC table empty again (slot 1 floods)
--   4. Empty slot (SW = 1111): nothing is sent, display blank
--
-- The RGB LED is PWM-dimmed, so it is observed over a window of clocks.
--
-- Run
--   GHDL (from the repo root, frame_rom_data_pkg.vhd must have been generated):
--     ghdl -a --std=93c src/rtl/switch_pkg.vhd src/rtl/crc32_eth.vhd \
--             src/rtl/ethernet_header_parser.vhd src/rtl/frame_buffer.vhd \
--             src/rtl/mac_table.vhd src/rtl/forwarding_engine.vhd \
--             src/rtl/switch_core.vhd src/rtl/demo/frame_rom_data_pkg.vhd \
--             src/rtl/demo/frame_rom.vhd src/rtl/demo/frame_sender.vhd \
--             src/rtl/demo/debouncer.vhd src/rtl/demo/result_display.vhd \
--             src/rtl/demo/demo_top.vhd sim/tb_demo_top.vhd
--     ghdl -r --std=93c tb_demo_top
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.switch_pkg.all;
use work.frame_rom_data_pkg.all;

entity tb_demo_top is
end entity tb_demo_top;

architecture sim of tb_demo_top is

  constant CLK_PERIOD : time := 8 ns;      -- 125 MHz

  type led_array is array (natural range <>) of std_logic_vector(3 downto 0);

  -- Expected LED pattern (LD3..LD0) of slots 0..8, from the project document
  constant EXP_LED : led_array(0 to 8) := (
    "1110",   -- 0 flood to P1,P2,P3
    "0001",   -- 1 only P0
    "1101",   -- 2 broadcast to P0,P2,P3
    "0100",   -- 3 only P2
    "0000",   -- 4 filter
    "0000",   -- 5 drop (bad FCS)
    "0111",   -- 6 flood to P0,P1,P2
    "0100",   -- 7 only P2
    "1000"    -- 8 only P3
  );

  signal clk    : std_logic := '0';
  signal sw     : std_logic_vector(3 downto 0) := (others => '0');
  signal btn    : std_logic_vector(3 downto 0) := (others => '0');
  signal led    : std_logic_vector(3 downto 0);
  signal led6_r : std_logic;
  signal led6_g : std_logic;
  signal led6_b : std_logic;

  signal sim_done : boolean := false;

begin

  -- DUT with short generics
  dut : entity work.demo_top
    generic map (
      N_PORTS             => DEFAULT_N_PORTS,
      TABLE_ENTRIES       => MAC_TABLE_ENTRIES,
      DEBOUNCE_CYCLES     => 4,
      DISPLAY_HOLD_CYCLES => 0,
      HEARTBEAT_PERIOD    => 0,
      POR_CYCLES          => 16
    )
    port map (
      clk    => clk,
      sw     => sw,
      btn    => btn,
      led    => led,
      led6_r => led6_r,
      led6_g => led6_g,
      led6_b => led6_b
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

  ------------------------------------------------------------------------------
  -- Stimulus & check
  ------------------------------------------------------------------------------
  stim : process

    variable errors : natural := 0;
    variable checks : natural := 0;
    variable saw_r  : boolean;
    variable saw_g  : boolean;

    procedure fail(constant msg : in string) is
    begin
      errors := errors + 1;
      report msg severity error;
    end procedure;

    procedure idle(constant cycles : in natural) is
    begin
      for i in 1 to cycles loop
        wait until rising_edge(clk);
      end loop;
    end procedure;

    -- Press and release one button (held long enough to pass the debouncer)
    procedure press(constant i : in natural) is
    begin
      btn(i) <= '1';
      idle(20);
      btn(i) <= '0';
      idle(10);
    end procedure;

    -- Watch the PWM-dimmed RGB LED for n clocks
    procedure observe_rgb(constant n : in natural) is
    begin
      saw_r := false;
      saw_g := false;
      for i in 1 to n loop
        wait until rising_edge(clk);
        if led6_r = '1' then
          saw_r := true;
        end if;
        if led6_g = '1' then
          saw_g := true;
        end if;
      end loop;
    end procedure;

    -- Select a slot, press BTN0, wait for the result, then check the LEDs
    procedure send_and_check(constant slot    : in natural;
                             constant exp_led : in std_logic_vector(3 downto 0);
                             constant exp_red : in boolean;
                             constant name    : in string) is
    begin
      sw <= std_logic_vector(to_unsigned(slot, 4));
      idle(4);                                   -- switches pass the synchronizer
      press(0);
      idle(300);                                 -- frame sent + decision latched
      observe_rgb(600);
      checks := checks + 1;
      if led /= exp_led then
        fail(name & ": LED mask wrong");
      end if;
      if exp_red then
        if not saw_r or saw_g then
          fail(name & ": expected RED (drop)");
        end if;
      else
        if not saw_g or saw_r then
          fail(name & ": expected GREEN (valid)");
        end if;
      end if;
    end procedure;

  begin
    idle(50);                                    -- power-on reset finishes

    ----------------------------------------------------------------------------
    -- 1. Clear the MAC table
    ----------------------------------------------------------------------------
    press(1);
    idle(10);

    ----------------------------------------------------------------------------
    -- 2. Frames 0..8
    ----------------------------------------------------------------------------
    for s in 0 to 8 loop
      send_and_check(s, EXP_LED(s), s = 5, "slot " & integer'image(s));
      -- The ROM expectation (generated from the Python model) must match too
      checks := checks + 1;
      if ROM_EXP_MASK(s)(3 downto 0) /= EXP_LED(s) then
        fail("slot " & integer'image(s) &
             ": ROM_EXP_MASK differs from the document table");
      end if;
    end loop;

    ----------------------------------------------------------------------------
    -- 3. BTN3 (reset): display blank, MAC table empty again
    ----------------------------------------------------------------------------
    press(3);
    idle(20);
    observe_rgb(300);
    checks := checks + 1;
    if led /= "0000" or saw_r or saw_g then
      fail("after reset: display not blank");
    end if;
    -- B -> A (slot 1, ingress P2): A is unknown after reset -> flood P0,P1,P3
    send_and_check(1, "1011", false, "after reset, slot 1 floods");

    ----------------------------------------------------------------------------
    -- 4. Empty slot: nothing is sent, display blank
    ----------------------------------------------------------------------------
    sw <= "1111";
    idle(4);
    press(0);
    idle(100);
    observe_rgb(300);
    checks := checks + 1;
    if led /= "0000" or saw_r or saw_g then
      fail("empty slot: display not blank");
    end if;

    idle(20);

    if errors = 0 then
      report "tb_demo_top: PASS (" & integer'image(checks) & " checks)"
        severity note;
    else
      report "tb_demo_top: FAIL (" & integer'image(errors) & " errors)"
        severity note;
    end if;

    sim_done <= true;
    wait for 4 * CLK_PERIOD;
    assert errors = 0 report "tb_demo_top failed" severity failure;
    wait;
  end process;

end architecture sim;