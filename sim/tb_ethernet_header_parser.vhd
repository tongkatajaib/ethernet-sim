library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tb_ethernet_header_parser is
end entity tb_ethernet_header_parser;

architecture sim of tb_ethernet_header_parser is
    constant CLK_PERIOD : time := 8 ns;

    type byte_array_t is array (natural range <>) of std_logic_vector(7 downto 0);

    signal clk          : std_logic := '0';
    signal rst          : std_logic := '1';
    signal start_frame  : std_logic := '0';
    signal in_valid     : std_logic := '0';
    signal in_data      : std_logic_vector(7 downto 0) := (others => '0');
    signal in_last      : std_logic := '0';
    signal dst_mac      : std_logic_vector(47 downto 0);
    signal src_mac      : std_logic_vector(47 downto 0);
    signal ethertype    : std_logic_vector(15 downto 0);
    signal is_broadcast : std_logic;
    signal is_multicast : std_logic;
    signal header_valid : std_logic;
    signal frame_short  : std_logic;
begin

    clk <= not clk after CLK_PERIOD / 2;

    dut : entity work.ethernet_header_parser
        port map (
            clk          => clk,
            rst          => rst,
            start_frame  => start_frame,
            in_valid     => in_valid,
            in_data      => in_data,
            in_last      => in_last,
            dst_mac      => dst_mac,
            src_mac      => src_mac,
            ethertype    => ethertype,
            is_broadcast => is_broadcast,
            is_multicast => is_multicast,
            header_valid => header_valid,
            frame_short  => frame_short
        );

    stim_proc : process
        procedure send_frame(constant frame : in byte_array_t) is
        begin
            for i in frame'range loop
                wait until rising_edge(clk);
                in_valid <= '1';
                in_data  <= frame(i);
                if i = frame'low then
                    start_frame <= '1';
                else
                    start_frame <= '0';
                end if;
                if i = frame'high then
                    in_last <= '1';
                else
                    in_last <= '0';
                end if;
            end loop;

            wait until rising_edge(clk);
            in_valid    <= '0';
            start_frame <= '0';
            in_last     <= '0';
            in_data     <= (others => '0');
            wait until rising_edge(clk);
        end procedure send_frame;

        constant UNICAST_FRAME : byte_array_t(0 to 17) := (
            x"AA", x"BB", x"CC", x"DD", x"EE", x"02",
            x"11", x"22", x"33", x"44", x"55", x"66",
            x"08", x"00",
            x"45", x"00", x"00", x"2E"
        );

        constant BROADCAST_FRAME : byte_array_t(0 to 15) := (
            x"FF", x"FF", x"FF", x"FF", x"FF", x"FF",
            x"00", x"1A", x"2B", x"3C", x"4D", x"5E",
            x"08", x"06",
            x"00", x"01"
        );

        constant MULTICAST_FRAME : byte_array_t(0 to 14) := (
            x"01", x"00", x"5E", x"00", x"00", x"01",
            x"DE", x"AD", x"BE", x"EF", x"00", x"01",
            x"86", x"DD",
            x"60"
        );

        constant SHORT_FRAME : byte_array_t(0 to 7) := (
            x"12", x"34", x"56", x"78", x"9A", x"BC",
            x"FE", x"DC"
        );
    begin
        rst <= '1';
        wait for CLK_PERIOD * 3;
        wait until rising_edge(clk);
        rst <= '0';
        wait until rising_edge(clk);

        send_frame(UNICAST_FRAME);
        assert header_valid = '1'
            report "Test 1 Failed: header_valid should be 1 for unicast frame"
            severity failure;
        assert dst_mac = x"AABBCCDDEE02"
            report "Test 1 Failed: dst_mac mismatch"
            severity failure;
        assert src_mac = x"112233445566"
            report "Test 1 Failed: src_mac mismatch"
            severity failure;
        assert ethertype = x"0800"
            report "Test 1 Failed: ethertype mismatch"
            severity failure;
        assert is_broadcast = '0' and is_multicast = '0'
            report "Test 1 Failed: unicast flags incorrect"
            severity failure;
        assert frame_short = '0'
            report "Test 1 Failed: frame_short should be 0"
            severity failure;

        send_frame(BROADCAST_FRAME);
        assert header_valid = '1'
            report "Test 2 Failed: header_valid should be 1 for broadcast frame"
            severity failure;
        assert dst_mac = x"FFFFFFFFFFFF"
            report "Test 2 Failed: broadcast dst_mac mismatch"
            severity failure;
        assert src_mac = x"001A2B3C4D5E"
            report "Test 2 Failed: broadcast src_mac mismatch"
            severity failure;
        assert ethertype = x"0806"
            report "Test 2 Failed: broadcast ethertype mismatch"
            severity failure;
        assert is_broadcast = '1' and is_multicast = '1'
            report "Test 2 Failed: broadcast/multicast flags should both be 1"
            severity failure;

        send_frame(MULTICAST_FRAME);
        assert header_valid = '1'
            report "Test 3 Failed: header_valid should be 1 for multicast frame"
            severity failure;
        assert dst_mac = x"01005E000001"
            report "Test 3 Failed: multicast dst_mac mismatch"
            severity failure;
        assert ethertype = x"86DD"
            report "Test 3 Failed: multicast ethertype mismatch"
            severity failure;
        assert is_broadcast = '0' and is_multicast = '1'
            report "Test 3 Failed: multicast flag should be 1 and broadcast 0"
            severity failure;

        send_frame(SHORT_FRAME);
        assert header_valid = '0'
            report "Test 4 Failed: header_valid should be 0 for truncated frame"
            severity failure;
        assert frame_short = '1'
            report "Test 4 Failed: frame_short should be 1 for <14-byte frame"
            severity failure;

        report "ALL TESTS PASSED: tb_ethernet_header_parser completed successfully."
            severity note;
        wait;
    end process stim_proc;

end architecture sim;