-- SPDX-License-Identifier: GPL-3.0-or-later
-- Runs pc1500_emu (the PC-1500 board behind the KVM1500 bridge ports). It resets the board,
-- runs the ROM for RUN_MS of simulated time, optionally taps keys, and prints the display RAM
-- as "DISP: <160 hex bytes>" after each step. tools/test.sh decodes the lines.
--   -gRUN_MS=N    simulated milliseconds before the first picture
--   -gTAPS=...    keys to tap, as "col row" pairs of one digit each, e.g. "04" = column 0, row 4.
--                 After each tap the testbench runs TAP_MS and prints a picture.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_pc1500_emu is
    generic (
        CLK_HZ  : positive := 27000000;
        RUN_MS  : natural  := 100;
        TAP_MS  : natural  := 40;
        TAPS    : string   := ""
    );
end entity;

architecture sim of tb_pc1500_emu is
    constant PER : time := 1 sec / CLK_HZ;
    signal clk  : std_logic := '0';
    signal rst  : std_logic := '1';
    signal keys : std_logic_vector(87 downto 0) := (others => '0');
    signal daddr, ddata : std_logic_vector(7 downto 0) := (others => '0');
    signal c1rv, c1rr, c1tv, c1tr, c2rv, c2rr, c2tv, c2tr : std_logic := '0';
    signal c1rd, c1td, c2rd, c2td : std_logic_vector(7 downto 0) := (others => '0');
    signal done : boolean := false;
begin
    clk <= not clk after PER / 2 when not done;

    dut : entity work.pc1500_emu
        generic map (CLK_HZ => CLK_HZ)
        port map (clk => clk, rst => rst, keys => keys, disp_addr => daddr, disp_data => ddata,
                  c1_rx_data => c1rd, c1_rx_valid => c1rv, c1_rx_ready => c1rr,
                  c1_tx_data => c1td, c1_tx_valid => c1tv, c1_tx_ready => c1tr,
                  c2_rx_data => c2rd, c2_rx_valid => c2rv, c2_rx_ready => c2rr,
                  c2_tx_data => c2td, c2_tx_valid => c2tv, c2_tx_ready => c2tr);
    c1tr <= '1'; c2tr <= '1';

    process
        procedure dump is
            variable l : line;
        begin
            write(l, string'("DISP:"));
            for i in 0 to 159 loop
                daddr <= std_logic_vector(to_unsigned(i, 8));
                wait until rising_edge(clk); wait until rising_edge(clk); wait until rising_edge(clk);
                write(l, string'(" "));
                hwrite(l, ddata);
            end loop;
            writeline(output, l);
        end procedure;
        variable col, row : natural;
    begin
        wait for 20 * PER;
        rst <= '0';
        wait for RUN_MS * 1 ms;
        dump;
        for k in 0 to TAPS'length / 2 - 1 loop
            col := character'pos(TAPS(TAPS'left + 2 * k)) - 48;
            row := character'pos(TAPS(TAPS'left + 2 * k + 1)) - 48;
            report "TAP col " & integer'image(col) & " row " & integer'image(row);
            keys(col * 11 + row) <= '1';
            wait for TAP_MS * 1 ms;
            keys(col * 11 + row) <= '0';
            wait for TAP_MS * 1 ms;
            wait for 100 ms * 0;
            dump;
        end loop;
        report "PASS";
        done <= true;
        wait;
    end process;
end architecture;
