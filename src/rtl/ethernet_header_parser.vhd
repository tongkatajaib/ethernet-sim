library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity ethernet_header_parser is
    port (
        clk          : in  std_logic;
        rst          : in  std_logic;
        start_frame  : in  std_logic;
        in_valid     : in  std_logic;
        in_data      : in  std_logic_vector(7 downto 0);
        in_last      : in  std_logic;
        dst_mac      : out std_logic_vector(47 downto 0);
        src_mac      : out std_logic_vector(47 downto 0);
        ethertype    : out std_logic_vector(15 downto 0);
        is_broadcast : out std_logic;
        is_multicast : out std_logic;
        header_valid : out std_logic;
        frame_short  : out std_logic
    );
end entity ethernet_header_parser;

architecture rtl of ethernet_header_parser is
    constant BROADCAST_MAC : std_logic_vector(47 downto 0) := x"FFFFFFFFFFFF";

    signal byte_cnt       : unsigned(4 downto 0) := (others => '0');
    signal dst_mac_reg    : std_logic_vector(47 downto 0) := (others => '0');
    signal src_mac_reg    : std_logic_vector(47 downto 0) := (others => '0');
    signal ethertype_reg  : std_logic_vector(15 downto 0) := (others => '0');
    signal hdr_done_reg   : std_logic := '0';
    signal short_err_reg  : std_logic := '0';
begin

    process(clk)
        variable next_dst : std_logic_vector(47 downto 0);
        variable next_src : std_logic_vector(47 downto 0);
        variable next_eth : std_logic_vector(15 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                byte_cnt      <= (others => '0');
                dst_mac_reg   <= (others => '0');
                src_mac_reg   <= (others => '0');
                ethertype_reg <= (others => '0');
                hdr_done_reg  <= '0';
                short_err_reg <= '0';
            else
                if start_frame = '1' then
                    byte_cnt      <= (others => '0');
                    dst_mac_reg   <= (others => '0');
                    src_mac_reg   <= (others => '0');
                    ethertype_reg <= (others => '0');
                    hdr_done_reg  <= '0';
                    short_err_reg <= '0';
                end if;

                if in_valid = '1' then
                    next_dst := dst_mac_reg;
                    next_src := src_mac_reg;
                    next_eth := ethertype_reg;

                    if start_frame = '1' then
                        next_dst := (others => '0');
                        next_src := (others => '0');
                        next_eth := (others => '0');

                        next_dst(47 downto 40) := in_data;
                        dst_mac_reg <= next_dst;

                        if in_last = '1' then
                            short_err_reg <= '1';
                            byte_cnt      <= (others => '0');
                        else
                            byte_cnt <= to_unsigned(1, byte_cnt'length);
                        end if;
                    else
                        case to_integer(byte_cnt) is
                            when 0 =>
                                next_dst(47 downto 40) := in_data;
                            when 1 =>
                                next_dst(39 downto 32) := in_data;
                            when 2 =>
                                next_dst(31 downto 24) := in_data;
                            when 3 =>
                                next_dst(23 downto 16) := in_data;
                            when 4 =>
                                next_dst(15 downto 8)  := in_data;
                            when 5 =>
                                next_dst(7 downto 0)   := in_data;
                            when 6 =>
                                next_src(47 downto 40) := in_data;
                            when 7 =>
                                next_src(39 downto 32) := in_data;
                            when 8 =>
                                next_src(31 downto 24) := in_data;
                            when 9 =>
                                next_src(23 downto 16) := in_data;
                            when 10 =>
                                next_src(15 downto 8)  := in_data;
                            when 11 =>
                                next_src(7 downto 0)   := in_data;
                            when 12 =>
                                next_eth(15 downto 8)  := in_data;
                            when 13 =>
                                next_eth(7 downto 0)   := in_data;
                                hdr_done_reg           <= '1';
                            when others =>
                                null;
                        end case;

                        dst_mac_reg   <= next_dst;
                        src_mac_reg   <= next_src;
                        ethertype_reg <= next_eth;

                        if in_last = '1' then
                            if byte_cnt < 13 then
                                short_err_reg <= '1';
                            end if;
                            byte_cnt <= (others => '0');
                        elsif byte_cnt < 14 then
                            byte_cnt <= byte_cnt + 1;
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    dst_mac      <= dst_mac_reg;
    src_mac      <= src_mac_reg;
    ethertype    <= ethertype_reg;
    is_broadcast <= '1' when (hdr_done_reg = '1' and dst_mac_reg = BROADCAST_MAC) else '0';
    is_multicast <= '1' when (hdr_done_reg = '1' and dst_mac_reg(40) = '1') else '0';
    header_valid <= hdr_done_reg;
    frame_short  <= short_err_reg;

end architecture rtl;