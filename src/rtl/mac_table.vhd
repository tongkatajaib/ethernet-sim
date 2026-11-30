--------------------------------------------------------------------------------
-- 
-- Learning (source MAC)
--   Pulse learn_req = '1' for one clock with learn_mac / learn_port. The caller
--   (switch_core) must only learn from frames that were declared VALID (CRC ok,
--   length ok); this module does not know about frame validity.
--     * MAC not in table  -> stored in the first free entry.
--     * MAC already known -> port is updated (station move).
--     * Group address (multicast / broadcast, mac(40) = '1') as a source is
--       NEVER learned.
--     * Table full and MAC unknown -> not learned, existing entries are kept.
--   One clock later learn_done = '1' for one clock, together with
--     learn_ok   = '1' if the MAC is now in the table with learn_port,
--     learn_full = '1' if it was rejected because the table is full.
--   (learn_ok = '0' and learn_full = '0' means a group address was ignored.)
--
-- Lookup (destination MAC)
--   Pulse lookup_req = '1' for one clock with lookup_mac. One clock later
--   lookup_valid = '1' for one clock, with lookup_hit and lookup_port.
--   lookup_port is only meaningful when lookup_hit = '1'.
--   Lookup does not modify the table (no aging in this version).
--
-- Same-clock learn and lookup
--   The lookup sees the table as it was BEFORE the learn of the same clock.
--   The policy "learn the source before looking up the destination" (see
--   gen_frames.py) is therefore met by issuing learn_req first and lookup_req
--   at least one clock later.
--
-- clear / rst
--   Both empty the table (sync, active '1'); they have priority over requests
--   arriving on the same clock (those are ignored, no *_valid / learn_done).
--
-- Notes
--   * entry_count = number of valid entries (for debug / display).
--   * Timing / area: all entries are compared in parallel in one clock, which
--     is fine for 16-32 entries. Aging can be added later (extra age counter
--     per entry) without changing this interface much.
--------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use work.switch_pkg.all;

entity mac_table is
  generic (
    ENTRIES : positive := MAC_TABLE_ENTRIES
  );
  port (
    clk          : in  std_logic;
    rst          : in  std_logic;                   -- sync reset, active '1'
    clear        : in  std_logic;                   -- empty Clr table

    -- Learn
    learn_req    : in  std_logic;
    learn_mac    : in  mac_addr_t;
    learn_port   : in  port_idx_t;
    learn_done   : out std_logic;                   -- 1 clock
    learn_ok     : out std_logic;
    learn_full   : out std_logic;

    -- Lookup
    lookup_req   : in  std_logic;
    lookup_mac   : in  mac_addr_t;
    lookup_valid : out std_logic;                   -- 1 clock
    lookup_hit   : out std_logic;
    lookup_port  : out port_idx_t;

    -- Status
    entry_count  : out natural range 0 to ENTRIES
  );
end entity mac_table;

architecture rtl of mac_table is

  type mac_arr_t  is array (0 to ENTRIES - 1) of mac_addr_t;
  type port_arr_t is array (0 to ENTRIES - 1) of port_idx_t;

  signal valid    : std_logic_vector(0 to ENTRIES - 1) := (others => '0');
  signal mac_tab  : mac_arr_t  := (others => (others => '0'));
  signal port_tab : port_arr_t := (others => 0);
  signal count    : natural range 0 to ENTRIES := 0;

begin

  entry_count <= count;

  process (clk)
    variable hit_found  : boolean;
    variable free_found : boolean;
    variable hit_idx    : natural range 0 to ENTRIES - 1;
    variable free_idx   : natural range 0 to ENTRIES - 1;
  begin
    if rising_edge(clk) then
      -- Pulses default to '0'
      lookup_valid <= '0';
      learn_done   <= '0';
      learn_ok     <= '0';
      learn_full   <= '0';

      if rst = '1' or clear = '1' then
        valid       <= (others => '0');
        count       <= 0;
        lookup_hit  <= '0';
        lookup_port <= 0;

      else
        ------------------------------------------------------------------------
        -- Lookup: compare all entries (uses the table state before this clock)
        ------------------------------------------------------------------------
        if lookup_req = '1' then
          lookup_valid <= '1';
          lookup_hit   <= '0';
          lookup_port  <= 0;
          for i in 0 to ENTRIES - 1 loop
            if valid(i) = '1' and mac_tab(i) = lookup_mac then
              lookup_hit  <= '1';
              lookup_port <= port_tab(i);
            end if;
          end loop;
        end if;

        ------------------------------------------------------------------------
        -- Learn
        ------------------------------------------------------------------------
        if learn_req = '1' then
          learn_done <= '1';

          if is_multicast(learn_mac) then
            null;                       -- group source address: never learned
          else
            hit_found  := false;
            free_found := false;
            hit_idx    := 0;
            free_idx   := 0;
            for i in 0 to ENTRIES - 1 loop
              if valid(i) = '1' and mac_tab(i) = learn_mac then
                hit_found := true;
                hit_idx   := i;
              elsif valid(i) = '0' and not free_found then
                free_found := true;
                free_idx   := i;
              end if;
            end loop;

            if hit_found then                         -- station move / refresh
              port_tab(hit_idx) <= learn_port;
              learn_ok <= '1';
            elsif free_found then                     -- new station
              valid(free_idx)    <= '1';
              mac_tab(free_idx)  <= learn_mac;
              port_tab(free_idx) <= learn_port;
              count              <= count + 1;
              learn_ok           <= '1';
            else                                      -- table full
              learn_full <= '1';
            end if;
          end if;
        end if;
      end if;
    end if;
  end process;

end architecture rtl;