library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity frame_buffer is
    generic (
        ADDR_WIDTH     : positive := 11;
        MIN_FRAME_SIZE : positive := 64;
        MAX_FRAME_SIZE : positive := 1518
    );
    port (
        clk          : in  std_logic;
        rst          : in  std_logic;
        wr_valid     : in  std_logic;
        wr_data      : in  std_logic_vector(7 downto 0);
        wr_last      : in  std_logic;
        wr_ready     : out std_logic;
        frame_stored : out std_logic;
        frame_len    : out unsigned(ADDR_WIDTH downto 0);
        len_error    : out std_logic;
        drop_frame   : in  std_logic;
        rd_start     : in  std_logic;
        rd_ready     : in  std_logic;
        rd_valid     : out std_logic;
        rd_data      : out std_logic_vector(7 downto 0);
        rd_last      : out std_logic;
        rd_done      : out std_logic
    );
end entity frame_buffer;

architecture rtl of frame_buffer is
    constant DEPTH : positive := 2 ** ADDR_WIDTH;

    type ram_t is array (0 to DEPTH - 1) of std_logic_vector(7 downto 0);
    signal bram : ram_t := (others => (others => '0'));

    attribute ram_style : string;
    attribute ram_style of bram : signal is "block";

    type state_t is (S_IDLE, S_WRITE, S_WAIT_DECISION, S_READ_PRE, S_READ);
    signal state : state_t := S_IDLE;

    signal wr_ptr       : unsigned(ADDR_WIDTH - 1 downto 0) := (others => '0');
    signal rd_ptr       : unsigned(ADDR_WIDTH - 1 downto 0) := (others => '0');
    signal stored_len   : unsigned(ADDR_WIDTH downto 0) := (others => '0');
    signal len_err_reg  : std_logic := '0';
    signal overflow_reg : std_logic := '0';

    signal ram_rd_addr  : unsigned(ADDR_WIDTH - 1 downto 0) := (others => '0');
    signal ram_rd_data  : std_logic_vector(7 downto 0) := (others => '0');
    signal rd_valid_reg : std_logic := '0';
    signal rd_last_reg  : std_logic := '0';
    signal rd_done_reg  : std_logic := '0';
begin

    process(clk)
        variable next_len : unsigned(ADDR_WIDTH downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state        <= S_IDLE;
                wr_ptr       <= (others => '0');
                rd_ptr       <= (others => '0');
                stored_len   <= (others => '0');
                len_err_reg  <= '0';
                overflow_reg <= '0';
                ram_rd_addr  <= (others => '0');
                ram_rd_data  <= (others => '0');
                rd_valid_reg <= '0';
                rd_last_reg  <= '0';
                rd_done_reg  <= '0';
            else
                rd_done_reg <= '0';
                ram_rd_data <= bram(to_integer(ram_rd_addr));

                case state is
                    when S_IDLE =>
                        wr_ptr       <= (others => '0');
                        rd_ptr       <= (others => '0');
                        stored_len   <= (others => '0');
                        len_err_reg  <= '0';
                        overflow_reg <= '0';
                        rd_valid_reg <= '0';
                        rd_last_reg  <= '0';

                        if wr_valid = '1' then
                            bram(0)    <= wr_data;
                            stored_len <= to_unsigned(1, stored_len'length);

                            if wr_last = '1' then
                                len_err_reg <= '1';
                                state       <= S_WAIT_DECISION;
                            else
                                wr_ptr <= to_unsigned(1, wr_ptr'length);
                                state  <= S_WRITE;
                            end if;
                        end if;

                    when S_WRITE =>
                        if wr_valid = '1' then
                            next_len := stored_len + 1;

                            if stored_len < DEPTH then
                                bram(to_integer(wr_ptr)) <= wr_data;
                                if wr_ptr < DEPTH - 1 then
                                    wr_ptr <= wr_ptr + 1;
                                end if;
                            else
                                overflow_reg <= '1';
                            end if;

                            stored_len <= next_len;

                            if wr_last = '1' then
                                if (overflow_reg = '1') or
                                   (next_len < MIN_FRAME_SIZE) or
                                   (next_len > MAX_FRAME_SIZE) then
                                    len_err_reg <= '1';
                                else
                                    len_err_reg <= '0';
                                end if;
                                state <= S_WAIT_DECISION;
                            end if;
                        end if;

                    when S_WAIT_DECISION =>
                        if drop_frame = '1' then
                            state <= S_IDLE;
                        elsif rd_start = '1' then
                            if stored_len = 0 then
                                rd_done_reg <= '1';
                                state       <= S_IDLE;
                            else
                                ram_rd_addr <= (others => '0');
                                rd_ptr      <= (others => '0');
                                state       <= S_READ_PRE;
                            end if;
                        end if;

                    when S_READ_PRE =>
                        rd_valid_reg <= '1';
                        if stored_len = 1 then
                            rd_last_reg <= '1';
                        else
                            rd_last_reg <= '0';
                            ram_rd_addr <= to_unsigned(1, ram_rd_addr'length);
                        end if;
                        state <= S_READ;

                    when S_READ =>
                        if rd_ready = '1' then
                            if rd_last_reg = '1' then
                                rd_valid_reg <= '0';
                                rd_last_reg  <= '0';
                                rd_done_reg  <= '1';
                                state        <= S_IDLE;
                            else
                                rd_ptr <= rd_ptr + 1;
                                if (rd_ptr + 1) = (stored_len - 1)(ADDR_WIDTH - 1 downto 0) then
                                    rd_last_reg <= '1';
                                else
                                    ram_rd_addr <= ram_rd_addr + 1;
                                end if;
                            end if;
                        end if;
                end case;
            end if;
        end if;
    end process;

    wr_ready     <= '1' when (state = S_IDLE or state = S_WRITE) else '0';
    frame_stored <= '1' when (state = S_WAIT_DECISION) else '0';
    frame_len    <= stored_len;
    len_error    <= len_err_reg;
    rd_valid     <= rd_valid_reg;
    rd_data      <= ram_rd_data;
    rd_last      <= rd_last_reg;
    rd_done      <= rd_done_reg;

end architecture rtl;