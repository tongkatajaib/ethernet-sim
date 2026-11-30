
-- forwarding_engine.vhd
-- Decides the egress port mask and action of ONE frame.




-- Usage
--   Pulse fwd_req = '1' for one clock with the inputs below. One clock later
--   fwd_valid = '1' for one clock together with fwd_mask and fwd_action
--   (they keep their value until the next request).
--
-- Inputs
--   status      : result of frame validation (ST_OK, ST_CRC_ERROR, ST_RUNT,
--                 ST_OVERSIZE) from switch_core.
--   dst_mac     : destination MAC of the frame.
--   ingress     : port the frame came in on.
--   lookup_hit  : '1' if dst_mac was found in the MAC table.
--   lookup_port : learned port of dst_mac (only used when lookup_hit = '1').
--
-- Decision table (evaluated top to bottom, first match wins; this is exactly
-- the policy of the reference model in tools/gen_frames.py)
--
--   condition                              action        mask
--   -------------------------------------  ------------  ------------------
--   status /= ST_OK                        ACT_DROP      none
--   dst is multicast or broadcast          ACT_FLOOD     all ports but ingress
--   hit, learned port = ingress            ACT_FILTER    none
--   hit, learned port /= ingress           ACT_FORWARD   only the learned port
--   miss (unknown unicast)                 ACT_FLOOD     all ports but ingress
--
-- Design decisions
--   * Multicast is treated like broadcast (flooded). There is no IGMP
--     snooping, so this is the safe behaviour.
--   * The status check comes first, so an invalid frame is dropped even if its
--     destination is known.
--   * Defensive: if the table reports a learned port >= N_PORTS (cannot happen
--     when the table is only filled from ports < N_PORTS) the frame is
--     flooded instead of being sent to a non-existing port.
--   * Mask bits above N_PORTS are always '0'.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;

entity forwarding_engine is
  generic (
    N_PORTS : positive := DEFAULT_N_PORTS
  );
  port (
    clk         : in  std_logic;
    rst         : in  std_logic;                    -- sync reset, active '1'

    fwd_req     : in  std_logic;                    -- 1-clock request
    status      : in  frame_status_t;
    dst_mac     : in  mac_addr_t;
    ingress     : in  port_idx_t;
    lookup_hit  : in  std_logic;
    lookup_port : in  port_idx_t;

    fwd_valid   : out std_logic;                    -- 1 clock
    fwd_mask    : out port_mask_t;
    fwd_action  : out fwd_action_t
  );
end entity forwarding_engine;

architecture rtl of forwarding_engine is
begin

  assert N_PORTS <= MAX_PORTS
    report "forwarding_engine: N_PORTS must be <= MAX_PORTS"
    severity failure;

  process (clk)
  begin
    if rising_edge(clk) then
      fwd_valid <= '0';

      if rst = '1' then
        fwd_mask   <= MASK_NONE;
        fwd_action <= ACT_DROP;

      elsif fwd_req = '1' then
        fwd_valid <= '1';

        if status /= ST_OK then
          -- Invalid frame (CRC error / runt / oversize)
          fwd_mask   <= MASK_NONE;
          fwd_action <= ACT_DROP;

        elsif is_multicast(dst_mac) then
          -- Broadcast and multicast: flood
          fwd_mask   <= flood_mask(ingress, N_PORTS);
          fwd_action <= ACT_FLOOD;

        elsif lookup_hit = '1' and lookup_port < N_PORTS then
          if lookup_port = ingress then
            -- Destination is on the ingress port: nothing to forward
            fwd_mask   <= MASK_NONE;
            fwd_action <= ACT_FILTER;
          else
            fwd_mask   <= port_to_mask(lookup_port);
            fwd_action <= ACT_FORWARD;
          end if;

        else
          -- Unknown unicast (or invalid learned port): flood
          fwd_mask   <= flood_mask(ingress, N_PORTS);
          fwd_action <= ACT_FLOOD;
        end if;
      end if;
    end if;
  end process;

end architecture rtl;