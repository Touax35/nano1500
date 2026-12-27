-- SPDX-License-Identifier: GPL-3.0-or-later
-- 8N1 UART receiver, 16x oversampling from a fractional baud accumulator.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uart_rx is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200
    );
    port (
        clk   : in  std_logic;
        rst   : in  std_logic;
        rx    : in  std_logic;
        data  : out std_logic_vector(7 downto 0);
        valid : out std_logic;     -- 1-cycle pulse
        ferr  : out std_logic      -- stop bit was low (valid with 'valid')
    );
end entity;

architecture rtl of uart_rx is
    constant INC : natural := BAUD * 16;
    constant LIM : natural := CLK_HZ;

    signal acc  : natural := 0;
    signal tick : std_logic := '0';
    signal sync : std_logic_vector(2 downto 0) := "111";
    signal rxs  : std_logic;

    type state_t is (S_IDLE, S_START, S_DATA, S_STOP);
    signal st   : state_t := S_IDLE;
    signal cnt  : unsigned(3 downto 0) := (others => '0');
    signal bitn : unsigned(2 downto 0) := (others => '0');
    signal sh   : std_logic_vector(7 downto 0) := (others => '0');
begin
    assert CLK_HZ >= 16 * BAUD report "uart_rx: CLK_HZ is below 16 x BAUD" severity failure;

    process (clk) begin
        if rising_edge(clk) then
            if rst = '1' then
                acc <= 0; tick <= '0';
            elsif acc + INC >= LIM then
                acc <= acc + INC - LIM; tick <= '1';
            else
                acc <= acc + INC; tick <= '0';
            end if;
        end if;
    end process;

    process (clk) begin
        if rising_edge(clk) then
            if rst = '1' then sync <= "111";
            else sync <= sync(1 downto 0) & rx;
            end if;
        end if;
    end process;
    rxs <= sync(2);

    process (clk) begin
        if rising_edge(clk) then
            valid <= '0';
            if rst = '1' then
                st <= S_IDLE; cnt <= (others => '0'); bitn <= (others => '0');
                ferr <= '0'; data <= (others => '0');
            else
                case st is
                    when S_IDLE =>
                        if rxs = '0' then st <= S_START; cnt <= (others => '0'); end if;
                    when S_START =>
                        if tick = '1' then
                            cnt <= cnt + 1;
                            if cnt = 7 then
                                if rxs = '0' then
                                    st <= S_DATA; cnt <= (others => '0'); bitn <= (others => '0');
                                else
                                    st <= S_IDLE;           -- glitch
                                end if;
                            end if;
                        end if;
                    when S_DATA =>
                        if tick = '1' then
                            cnt <= cnt + 1;
                            if cnt = 15 then
                                sh   <= rxs & sh(7 downto 1);
                                bitn <= bitn + 1;
                                if bitn = 7 then st <= S_STOP; end if;
                            end if;
                        end if;
                    when S_STOP =>
                        if tick = '1' then
                            cnt <= cnt + 1;
                            if cnt = 15 then
                                data  <= sh;
                                valid <= '1';
                                ferr  <= not rxs;
                                st    <= S_IDLE;
                            end if;
                        end if;
                end case;
            end if;
        end if;
    end process;
end architecture;
