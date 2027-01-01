-- SPDX-License-Identifier: GPL-3.0-or-later
-- Sends control codes to the terminal and checks the screen RAM. tools/test_cpm.sh runs it.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_terminal is
end entity;

architecture sim of tb_terminal is
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal wr, ready : std_logic := '0';
    signal data, vdata : std_logic_vector(7 downto 0) := (others => '0');
    signal first_row, cursor_row : std_logic_vector(4 downto 0);
    signal cursor_col : std_logic_vector(6 downto 0);
    signal vaddr : std_logic_vector(10 downto 0) := (others => '0');
begin
    clk <= not clk after 5 ns;
    dut : entity work.terminal
        port map (clk => clk, rst => rst, wr => wr, data => data, ready => ready,
                  first_row => first_row, cursor_col => cursor_col, cursor_row => cursor_row,
                  vclk => clk, vaddr => vaddr, vdata => vdata);

    test : process
        procedure put(n : natural) is
        begin
            while ready /= '1' loop wait until rising_edge(clk); end loop;
            data <= std_logic_vector(to_unsigned(n, 8));
            wr <= '1';
            wait until rising_edge(clk);
            wr <= '0';
            wait until rising_edge(clk);
        end procedure;
        procedure say(s : string) is
        begin
            for i in s'range loop put(character'pos(s(i))); end loop;
        end procedure;
        -- the character at a screen position
        procedure check(row, col : natural; c : character; what : string) is
            variable line : natural;
        begin
            line := (row + to_integer(unsigned(first_row))) mod 24;
            vaddr <= std_logic_vector(to_unsigned(line * 80 + col, 11));
            wait until rising_edge(clk);
            wait until rising_edge(clk);
            assert vdata = std_logic_vector(to_unsigned(character'pos(c), 8))
                report "FAILED: " & what & ": code " & integer'image(to_integer(unsigned(vdata))) severity error;
        end procedure;
        procedure cursor(row, col : natural; what : string) is
        begin
            wait until rising_edge(clk);
            assert to_integer(unsigned(cursor_row)) = row and to_integer(unsigned(cursor_col)) = col
                report "FAILED: " & what & ": cursor " & integer'image(to_integer(unsigned(cursor_row))) & "," &
                       integer'image(to_integer(unsigned(cursor_col))) severity error;
        end procedure;
    begin
        wait for 20 ns;
        rst <= '0';
        say("AB" & CR & LF & "C");
        check(0, 0, 'A', "first character"); check(0, 1, 'B', "second"); check(1, 0, 'C', "after CR LF");
        put(8); say("D"); check(1, 0, 'D', "BS");
        put(9); cursor(1, 8, "TAB");
        put(27); say("=" & character'val(32 + 5) & character'val(32 + 10) & "E");
        check(5, 10, 'E', "ESC ="); cursor(5, 11, "after ESC =");
        put(30); cursor(0, 0, "home");
        put(11); cursor(0, 0, "up at the top");
        put(12); cursor(0, 1, "right");
        -- autowrap
        put(26); check(0, 0, ' ', "clear"); cursor(0, 0, "clear homes");
        for i in 1 to 80 loop say("x"); end loop;
        cursor(1, 0, "wrap");
        -- scroll: 24 LF from line 1 move the screen up by 2
        put(27); say("=" & character'val(32 + 2) & " " & "K");
        put(13);
        for i in 1 to 22 loop put(10); end loop;
        check(1, 0, 'K', "scrolled once"); cursor(23, 0, "last line");
        say("Z"); put(13); put(10);
        check(22, 0, 'Z', "last line moves up"); check(23, 0, ' ', "new line is empty");
        check(0, 0, 'K', "scrolled twice");
        report "done";
        finish;
    end process;
end architecture;
