--------------------------------------------------------------------------------
-- tb_forwarding_engine.vhd
-- Self-checking testbench for forwarding_engine (N_PORTS = 4). Result is PASS
-- or FAIL (assert severity failure) on the console; no waveform needed.
--


-- Simulation only (not synthesized).
--
-- Scenarios
--   1. Known unicast to another port -> FORWARD, only that port
--      (every learned port 0..3 is tried)
--   2. Unknown unicast -> FLOOD to all ports except ingress (every ingress 0..3)
--   3. Broadcast -> FLOOD, even when lookup says "hit"
--   4. Multicast -> FLOOD (policy: multicast is treated like broadcast)
--   5. Destination on the ingress port -> FILTER, empty mask
--   6. Invalid frame (CRC error / runt / oversize) -> DROP, empty mask,
--      also when the destination is known, broadcast or multicast
--   7. Defensive: learned port >= N_PORTS -> FLOOD
--   8. Same cases as frames 0..8 of gen_frames.py (masks are the expected
--      values of the project document)
--   9. fwd_valid lasts exactly one clock; no output without fwd_req
--
-- Run
--   GHDL (from the repo root):
--     ghdl -a --std=93c src/rtl/switch_pkg.vhd src/rtl/forwarding_engine.vhd sim/tb_forwarding_engine.vhd
--     ghdl -r --std=93c tb_forwarding_engine
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.switch_pkg.all;

entity tb_forwarding_engine is
end entity tb_forwarding_engine;

architecture sim of tb_forwarding_engine is

  constant CLK_PERIOD : time     := 8 ns;      -- 125 MHz
  constant N          : positive := 4;

  constant MAC_UNI   : mac_addr_t := x"02000000000B";  -- ordinary unicast
  constant MAC_MCAST : mac_addr_t := x"01005E000001";  -- multicast

  signal clk         : std_logic := '0';
  signal rst         : std_logic := '1';
  signal fwd_req     : std_logic := '0';
  signal status      : frame_status_t := ST_OK;
  signal dst_mac     : mac_addr_t := (others => '0');
  signal ingress     : port_idx_t := 0;
  signal lookup_hit  : std_logic := '0';
  signal lookup_port : port_idx_t := 0;
  signal fwd_valid   : std_logic;
  signal fwd_mask    : port_mask_t;
  signal fwd_action  : fwd_action_t;

  signal sim_done : boolean := false;

begin

  -- DUT
  dut : entity work.forwarding_engine
    generic map (N_PORTS => N)
    port map (
      clk         => clk,
      rst         => rst,
      fwd_req     => fwd_req,
      status      => status,
      dst_mac     => dst_mac,
      ingress     => ingress,
      lookup_hit  => lookup_hit,
      lookup_port => lookup_port,
      fwd_valid   => fwd_valid,
      fwd_mask    => fwd_mask,
      fwd_action  => fwd_action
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

    -- Present one request and check the result. The request is sampled at the
    -- 2nd edge; the outputs are valid just after it, so they are read 1 ns
    -- later. One clock after that fwd_valid must be gone.
    procedure fwd(constant name       : in string;
                  constant st         : in frame_status_t;
                  constant dst        : in mac_addr_t;
                  constant ingr       : in port_idx_t;
                  constant hit        : in std_logic;
                  constant hit_port   : in port_idx_t;
                  constant exp_mask   : in port_mask_t;
                  constant exp_action : in fwd_action_t) is
    begin
      wait until rising_edge(clk);
      fwd_req     <= '1';
      status      <= st;
      dst_mac     <= dst;
      ingress     <= ingr;
      lookup_hit  <= hit;
      lookup_port <= hit_port;
      wait until rising_edge(clk);
      fwd_req     <= '0';
      wait for 1 ns;
      checks := checks + 1;
      if fwd_valid /= '1' then
        fail(name & ": fwd_valid not asserted");
      end if;
      if fwd_mask /= exp_mask then
        fail(name & ": fwd_mask wrong");
      end if;
      if fwd_action /= exp_action then
        fail(name & ": fwd_action wrong");
      end if;
      wait until rising_edge(clk);
      wait for 1 ns;
      if fwd_valid /= '0' then
        fail(name & ": fwd_valid longer than 1 clock");
      end if;
    end procedure;

    -- 8-bit mask with only bit i set
    function one_hot(i : natural) return port_mask_t is
    begin
      return std_logic_vector(to_unsigned(2 ** i, MAX_PORTS));
    end function;

    -- Mask of all 4 ports except port i
    function all_but(i : natural) return port_mask_t is
    begin
      return std_logic_vector(to_unsigned(15 - 2 ** i, MAX_PORTS));
    end function;

  begin
    -- Reset
    rst <= '1';
    idle(4);
    rst <= '0';
    idle(2);

    -- After reset: outputs idle
    wait for 1 ns;
    checks := checks + 1;
    if fwd_valid /= '0' then
      fail("fwd_valid active without request");
    end if;

    ----------------------------------------------------------------------------
    -- 1. Known unicast: forward to the learned port only (ingress /= learned)
    ----------------------------------------------------------------------------
    for pt in 0 to N - 1 loop
      for ig in 0 to N - 1 loop
        if pt /= ig then
          fwd("known unicast learned p" & integer'image(pt) &
              " ingress p" & integer'image(ig),
              ST_OK, MAC_UNI, ig, '1', pt, one_hot(pt), ACT_FORWARD);
        end if;
      end loop;
    end loop;

    ----------------------------------------------------------------------------
    -- 2. Unknown unicast: flood to all but ingress
    ----------------------------------------------------------------------------
    for ig in 0 to N - 1 loop
      fwd("unknown unicast ingress p" & integer'image(ig),
          ST_OK, MAC_UNI, ig, '0', 0, all_but(ig), ACT_FLOOD);
    end loop;

    ----------------------------------------------------------------------------
    -- 3. Broadcast: flood (also when lookup says hit)
    ----------------------------------------------------------------------------
    for ig in 0 to N - 1 loop
      fwd("broadcast ingress p" & integer'image(ig),
          ST_OK, MAC_BROADCAST, ig, '0', 0, all_but(ig), ACT_FLOOD);
    end loop;
    fwd("broadcast with spurious hit",
        ST_OK, MAC_BROADCAST, 1, '1', 3, all_but(1), ACT_FLOOD);

    ----------------------------------------------------------------------------
    -- 4. Multicast: flood
    ----------------------------------------------------------------------------
    fwd("multicast miss", ST_OK, MAC_MCAST, 2, '0', 0, all_but(2), ACT_FLOOD);
    fwd("multicast hit",  ST_OK, MAC_MCAST, 0, '1', 3, all_but(0), ACT_FLOOD);

    ----------------------------------------------------------------------------
    -- 5. Destination on the ingress port: filter
    ----------------------------------------------------------------------------
    for pt in 0 to N - 1 loop
      fwd("filter p" & integer'image(pt),
          ST_OK, MAC_UNI, pt, '1', pt, MASK_NONE, ACT_FILTER);
    end loop;

    ----------------------------------------------------------------------------
    -- 6. Invalid frames: drop, whatever the destination is
    ----------------------------------------------------------------------------
    fwd("crc error, known dst",     ST_CRC_ERROR, MAC_UNI,       0, '1', 2, MASK_NONE, ACT_DROP);
    fwd("crc error, unknown dst",   ST_CRC_ERROR, MAC_UNI,       1, '0', 0, MASK_NONE, ACT_DROP);
    fwd("crc error, broadcast",     ST_CRC_ERROR, MAC_BROADCAST, 1, '0', 0, MASK_NONE, ACT_DROP);
    fwd("crc error, multicast",     ST_CRC_ERROR, MAC_MCAST,     2, '0', 0, MASK_NONE, ACT_DROP);
    fwd("runt, known dst",          ST_RUNT,      MAC_UNI,       0, '1', 2, MASK_NONE, ACT_DROP);
    fwd("runt, broadcast",          ST_RUNT,      MAC_BROADCAST, 3, '0', 0, MASK_NONE, ACT_DROP);
    fwd("oversize, known dst",      ST_OVERSIZE,  MAC_UNI,       1, '1', 3, MASK_NONE, ACT_DROP);
    fwd("oversize, unknown dst",    ST_OVERSIZE,  MAC_UNI,       1, '0', 0, MASK_NONE, ACT_DROP);

    ----------------------------------------------------------------------------
    -- 7. Defensive: learned port outside N_PORTS -> flood
    ----------------------------------------------------------------------------
    fwd("learned port >= N_PORTS", ST_OK, MAC_UNI, 0, '1', 5, all_but(0), ACT_FLOOD);

    ----------------------------------------------------------------------------
    -- 8. Scenario of gen_frames.py frames 0..8 (N_PORTS = 4)
    ----------------------------------------------------------------------------
    fwd("frame 0: A->B, B unknown",    ST_OK,        MAC_UNI,       0, '0', 0, "00001110", ACT_FLOOD);
    fwd("frame 1: B->A",               ST_OK,        MAC_UNI,       2, '1', 0, "00000001", ACT_FORWARD);
    fwd("frame 2: C->broadcast",       ST_OK,        MAC_BROADCAST, 1, '0', 0, "00001101", ACT_FLOOD);
    fwd("frame 3: A->B known",         ST_OK,        MAC_UNI,       0, '1', 2, "00000100", ACT_FORWARD);
    fwd("frame 4: D->A, same port",    ST_OK,        MAC_UNI,       0, '1', 0, "00000000", ACT_FILTER);
    fwd("frame 5: E->B, bad FCS",      ST_CRC_ERROR, MAC_UNI,       1, '1', 2, "00000000", ACT_DROP);
    fwd("frame 6: F->E, E unknown",    ST_OK,        MAC_UNI,       3, '0', 0, "00000111", ACT_FLOOD);
    fwd("frame 7: A->B, A moved",      ST_OK,        MAC_UNI,       3, '1', 2, "00000100", ACT_FORWARD);
    fwd("frame 8: C->A, A on port 3",  ST_OK,        MAC_UNI,       1, '1', 3, "00001000", ACT_FORWARD);

    ----------------------------------------------------------------------------
    -- 9. No request -> no output, even if the inputs change
    ----------------------------------------------------------------------------
    wait until rising_edge(clk);
    status      <= ST_OK;
    dst_mac     <= MAC_BROADCAST;
    ingress     <= 2;
    lookup_hit  <= '1';
    lookup_port <= 1;
    idle(3);
    wait for 1 ns;
    checks := checks + 1;
    if fwd_valid /= '0' then
      fail("fwd_valid asserted without fwd_req");
    end if;

    -- rst clears the stored decision
    rst <= '1';
    idle(2);
    rst <= '0';
    wait for 1 ns;
    checks := checks + 1;
    if fwd_mask /= MASK_NONE or fwd_action /= ACT_DROP then
      fail("rst did not clear mask / action");
    end if;

    idle(4);

    if errors = 0 then
      report "tb_forwarding_engine: PASS (" & integer'image(checks) & " checks)"
        severity note;
    else
      report "tb_forwarding_engine: FAIL (" & integer'image(errors) & " errors)"
        severity note;
    end if;

    sim_done <= true;
    wait for 4 * CLK_PERIOD;
    assert errors = 0 report "tb_forwarding_engine failed" severity failure;
    wait;
  end process;

end architecture sim;