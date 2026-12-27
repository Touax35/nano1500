-- SPDX-License-Identifier: GPL-3.0-or-later
-- 8N1 UART transmitter with fractional baud accumulator.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity uart_tx is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200
    );
    port (
        clk   : in  std_logic;
        rst   : in  std_logic;
        data  : in  std_logic_vector(7 downto 0);
        start : in  std_logic;     -- accepted only when not busy
        tx    : out std_logic;
        busy  : out std_logic
    );
end entity;

architecture rtl of uart_tx is
    constant INC : natural := BAUD;
    constant LIM : natural := CLK_HZ;

    signal acc : natural := 0;
    signal sh  : std_logic_vector(8 downto 0) := (others => '1');
    signal n   : unsigned(3 downto 0) := (others => '0');
begin
    assert CLK_HZ >= BAUD report "uart_tx: CLK_HZ is below BAUD" severity failure;
    busy <= '1' when n /= 0 else '0';

    process (clk) begin
        if rising_edge(clk) then
            if rst = '1' then
                tx <= '1'; n <= (others => '0'); acc <= 0; sh <= (others => '1');
            elsif n = 0 then
                if start = '1' then
                    tx <= '0'; sh <= '1' & data; n <= to_unsigned(10, 4); acc <= 0;
                end if;
            elsif acc + INC >= LIM then
                acc <= acc + INC - LIM;
                tx  <= sh(0);
                sh  <= '1' & sh(8 downto 1);
                n   <= n - 1;
            else
                acc <= acc + INC;
            end if;
        end if;
    end process;
end architecture;
