--------------------------------------------------------------------------------
-- tb_mac_table.vhd
-- Self-checking testbench for mac_table. Result is PASS or FAIL
-- (assert severity failure) on the console; no waveform needed.

-- Simulation only (not synthesized).
--
-- The DUT is instantiated with a 4-entry table so that "table full" is easy to
-- reach.
--
-- Scenarios
--   1. Empty table: lookup miss
--   2. Learning: new entries, lookup hit / miss, other entries unchanged
--   3. Station move: same MAC from another port -> port updated, count same
--   4. Group source addresses (multicast, broadcast) are never learned
--   5. Table full: new MAC rejected (learn_full), existing MAC still updated
--   6. clear: all entries gone, count = 0, entries can be learned again
--   7. learn and lookup on the same clock: lookup sees the OLD state
--   8. rst: empties the table
--   9. Every pulse output lasts exactly one clock
--
-- Running:::
--   GHDL (from the repo root):
--     ghdl -a --std=93c src/rtl/switch_pkg.vhd src/rtl/mac_table.vhd sim/tb_mac_table.vhd
--     ghdl -r --std=93c tb_mac_table
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;

entity tb_mac_table is
end entity tb_mac_table;

architecture sim of tb_mac_table is

  constant CLK_PERIOD : time     := 8 ns;      -- 125 MHz
  constant ENTRIES    : positive := 4;

  constant MAC_A     : mac_addr_t := x"02000000000A";
  constant MAC_B     : mac_addr_t := x"02000000000B";
  constant MAC_C     : mac_addr_t := x"02000000000C";
  constant MAC_D     : mac_addr_t := x"02000000000D";
  constant MAC_E     : mac_addr_t := x"02000000000E";
  constant MAC_F     : mac_addr_t := x"02000000000F";
  constant MAC_MCAST : mac_addr_t := x"01005E000001";

  signal clk          : std_logic := '0';
  signal rst          : std_logic := '1';
  signal clear        : std_logic := '0';

  signal learn_req    : std_logic := '0';
  signal learn_mac    : mac_addr_t := (others => '0');
  signal learn_port   : port_idx_t := 0;
  signal learn_done   : std_logic;
  signal learn_ok     : std_logic;
  signal learn_full   : std_logic;

  signal lookup_req   : std_logic := '0';
  signal lookup_mac   : mac_addr_t := (others => '0');
  signal lookup_valid : std_logic;
  signal lookup_hit   : std_logic;
  signal lookup_port  : port_idx_t;

  signal entry_count  : natural range 0 to ENTRIES;

  signal sim_done : boolean := false;

begin

  -- DUT
  dut : entity work.mac_table
    generic map (ENTRIES => ENTRIES)
    port map (
      clk          => clk,
      rst          => rst,
      clear        => clear,
      learn_req    => learn_req,
      learn_mac    => learn_mac,
      learn_port   => learn_port,
      learn_done   => learn_done,
      learn_ok     => learn_ok,
      learn_full   => learn_full,
      lookup_req   => lookup_req,
      lookup_mac   => lookup_mac,
      lookup_valid => lookup_valid,
      lookup_hit   => lookup_hit,
      lookup_port  => lookup_port,
      entry_count  => entry_count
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

    procedure check_count(constant name : in string;
                          constant exp  : in natural) is
    begin
      checks := checks + 1;
      if entry_count /= exp then
        fail(name & ": entry_count = " & integer'image(entry_count) &
             ", expected " & integer'image(exp));
      end if;
    end procedure;

    -- Learn one MAC and check the result. Timing: the request is sampled at
    -- the 2nd edge; the outputs are valid just after it, so they are read
    -- 1 ns later. One clock after that the pulse must be gone.
    procedure learn(constant name      : in string;
                    constant mac       : in mac_addr_t;
                    constant pt        : in port_idx_t; --port
                    constant exp_ok    : in std_logic;
                    constant exp_full  : in std_logic;
                    constant exp_count : in natural) is
    begin
      wait until rising_edge(clk);
      learn_req  <= '1';
      learn_mac  <= mac;
      learn_port <= pt;
      wait until rising_edge(clk);
      learn_req  <= '0';
      wait for 1 ns;
      checks := checks + 1;
      if learn_done /= '1' then
        fail(name & ": learn_done not asserted");
      end if;
      if learn_ok /= exp_ok then
        fail(name & ": learn_ok wrong");
      end if;
      if learn_full /= exp_full then
        fail(name & ": learn_full wrong");
      end if;
      check_count(name, exp_count);
      wait until rising_edge(clk);
      wait for 1 ns;
      if learn_done /= '0' or learn_ok /= '0' or learn_full /= '0' then
        fail(name & ": learn pulse longer than 1 clock");
      end if;
    end procedure;

    procedure lookup(constant name     : in string;
                     constant mac      : in mac_addr_t;
                     constant exp_hit  : in std_logic;
                     constant exp_port : in port_idx_t) is
    begin
      wait until rising_edge(clk);
      lookup_req <= '1';
      lookup_mac <= mac;
      wait until rising_edge(clk);
      lookup_req <= '0';
      wait for 1 ns;
      checks := checks + 1;
      if lookup_valid /= '1' then
        fail(name & ": lookup_valid not asserted");
      end if;
      if lookup_hit /= exp_hit then
        fail(name & ": lookup_hit wrong");
      elsif exp_hit = '1' and lookup_port /= exp_port then
        fail(name & ": lookup_port = " & integer'image(lookup_port) &
             ", expected " & integer'image(exp_port));
      end if;
      wait until rising_edge(clk);
      wait for 1 ns;
      if lookup_valid /= '0' then
        fail(name & ": lookup_valid longer than 1 clock");
      end if;
    end procedure;

  begin
    -- Reset
    rst <= '1';
    idle(4);
    rst <= '0';
    idle(2);

    ----------------------------------------------------------------------------
    -- 1. Empty table
    ----------------------------------------------------------------------------
    check_count("empty", 0);
    lookup("empty: A", MAC_A, '0', 0);

    ----------------------------------------------------------------------------
    -- 2. Learning and lookup
    ----------------------------------------------------------------------------
    learn("learn A p0", MAC_A, 0, '1', '0', 1);
    lookup("A hit p0",  MAC_A, '1', 0);
    lookup("B miss",    MAC_B, '0', 0);
    learn("learn B p2", MAC_B, 2, '1', '0', 2);
    lookup("B hit p2",  MAC_B, '1', 2);
    lookup("A still p0", MAC_A, '1', 0);

    ----------------------------------------------------------------------------
    -- 3. Station move: A appears on port 3
    ----------------------------------------------------------------------------
    learn("A moves to p3", MAC_A, 3, '1', '0', 2);   -- count unchanged
    lookup("A hit p3",     MAC_A, '1', 3);
    lookup("B unchanged",  MAC_B, '1', 2);

    ----------------------------------------------------------------------------
    -- 4. Group source addresses are not learned
    ----------------------------------------------------------------------------
    learn("multicast src", MAC_MCAST,     1, '0', '0', 2);
    learn("broadcast src", MAC_BROADCAST, 1, '0', '0', 2);
    lookup("multicast miss", MAC_MCAST,     '0', 0);
    lookup("broadcast miss", MAC_BROADCAST, '0', 0);

    ----------------------------------------------------------------------------
    -- 5. Table full (4 entries)
    ----------------------------------------------------------------------------
    learn("learn C p1", MAC_C, 1, '1', '0', 3);
    learn("learn D p0", MAC_D, 0, '1', '0', 4);
    learn("E rejected (full)", MAC_E, 2, '0', '1', 4);
    lookup("E miss",     MAC_E, '0', 0);
    lookup("D hit p0",   MAC_D, '1', 0);
    lookup("C hit p1",   MAC_C, '1', 1);
    learn("A update while full", MAC_A, 1, '1', '0', 4);
    lookup("A hit p1",   MAC_A, '1', 1);

    ----------------------------------------------------------------------------
    -- 6. clear
    ----------------------------------------------------------------------------
    wait until rising_edge(clk);
    clear <= '1';
    wait until rising_edge(clk);
    clear <= '0';
    wait for 1 ns;
    check_count("after clear", 0);
    lookup("clear: A", MAC_A, '0', 0);
    lookup("clear: B", MAC_B, '0', 0);
    lookup("clear: C", MAC_C, '0', 0);
    lookup("clear: D", MAC_D, '0', 0);
    learn("learn E after clear", MAC_E, 2, '1', '0', 1);
    lookup("E hit p2 after clear", MAC_E, '1', 2);
    lookup("D still miss",         MAC_D, '0', 0);

    ----------------------------------------------------------------------------
    -- 7. learn and lookup on the same clock: lookup sees the OLD state
    ----------------------------------------------------------------------------
    wait until rising_edge(clk);
    learn_req  <= '1';
    learn_mac  <= MAC_F;
    learn_port <= 1;
    lookup_req <= '1';
    lookup_mac <= MAC_F;
    wait until rising_edge(clk);
    learn_req  <= '0';
    lookup_req <= '0';
    wait for 1 ns;
    checks := checks + 1;
    if lookup_valid /= '1' or lookup_hit /= '0' then
      fail("same-clock lookup must see the old state (miss)");
    end if;
    if learn_done /= '1' or learn_ok /= '1' then
      fail("same-clock learn not done");
    end if;
    check_count("same clock", 2);
    idle(1);
    lookup("F hit afterwards", MAC_F, '1', 1);

    ----------------------------------------------------------------------------
    -- 8. rst empties the table
    ----------------------------------------------------------------------------
    rst <= '1';
    idle(2);
    rst <= '0';
    wait for 1 ns;
    check_count("after rst", 0);
    lookup("rst: E", MAC_E, '0', 0);
    lookup("rst: F", MAC_F, '0', 0);
    learn("learn A after rst", MAC_A, 0, '1', '0', 1);
    lookup("A hit after rst",  MAC_A, '1', 0);

    idle(4);

    if errors = 0 then
      report "tb_mac_table: PASS (" & integer'image(checks) & " checks)"
        severity note;
    else
      report "tb_mac_table: FAIL (" & integer'image(errors) & " errors)"
        severity note;
    end if;

    sim_done <= true;
    wait for 4 * CLK_PERIOD;
    assert errors = 0 report "tb_mac_table failed" severity failure;
    wait;
  end process;

end architecture sim;