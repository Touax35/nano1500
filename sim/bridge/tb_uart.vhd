-- SPDX-License-Identifier: GPL-3.0-or-later
-- UART loopback at the real rate: 27 MHz clock, 115200 baud (234.375 clocks/bit).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_uart is
end entity;

architecture sim of tb_uart is
    signal clk  : std_logic := '0';
    signal rst  : std_logic := '1';
    signal d    : std_logic_vector(7 downto 0) := (others => '0');
    signal s    : std_logic := '0';
    signal line_w, busy, v, fe : std_logic;
    signal q    : std_logic_vector(7 downto 0);
    type pat_t is array (0 to 5) of std_logic_vector(7 downto 0);
    constant pat : pat_t := (x"7E", x"00", x"FF", x"A5", x"5A", x"81");
    signal n, errors : natural := 0;
begin
    clk <= not clk after 18.5 ns;

    tx : entity work.uart_tx generic map (CLK_HZ => 27000000, BAUD => 115200)
        port map (clk => clk, rst => rst, data => d, start => s, tx => line_w, busy => busy);
    rx : entity work.uart_rx generic map (CLK_HZ => 27000000, BAUD => 115200)
        port map (clk => clk, rst => rst, rx => line_w, data => q, valid => v, ferr => fe);

    monitor : process (clk) begin
        if rising_edge(clk) and v = '1' then
            if n > 5 then
                errors <= errors + 1; report "FAIL extra byte";
            elsif q /= pat(n) or fe = '1' then
                errors <= errors + 1; report "FAIL byte " & integer'image(n);
            end if;
            n <= n + 1;
        end if;
    end process;

    stim : process
        variable t0, t1 : time;
    begin
        wait for 10 * 37 ns; rst <= '0'; wait for 10 * 37 ns;
        t0 := now;
        for i in 0 to 5 loop
            wait until falling_edge(clk); d <= pat(i); s <= '1';
            wait until falling_edge(clk); s <= '0';
            wait until falling_edge(clk); wait until falling_edge(clk);
            while busy = '1' loop wait until falling_edge(clk); end loop;
        end loop;
        t1 := now;
        wait for 3000 * 37 ns;
        report "6 bytes in " & time'image(t1 - t0) & " (ideal 520833 ns)";
        if n = 6 and errors = 0 then report "PASS"; finish;
        else report "FAIL n=" & integer'image(n) & " errors=" & integer'image(errors); finish(1);
        end if;
    end process;
end architecture;
