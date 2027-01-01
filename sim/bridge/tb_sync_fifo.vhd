-- SPDX-License-Identifier: GPL-3.0-or-later
-- sync_fifo with and without BLOCK_RAM side by side: random pushes and pops, and resets. All the
-- outputs must agree at each clock, and the bytes must come out in order.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use ieee.math_real.all;
use std.env.all;

entity tb_sync_fifo is end entity;

architecture sim of tb_sync_fifo is
    constant AW : positive := 4;
    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal din, d0, d1 : std_logic_vector(7 downto 0) := x"00";
    signal push, pop, f0, f1, e0, e1 : std_logic := '0';
    signal c0, c1 : unsigned(AW downto 0);
begin
    clk <= not clk after 5 ns;
    lut : entity work.sync_fifo generic map (W => 8, AW => AW)
        port map (clk => clk, rst => rst, din => din, push => push, full => f0, dout => d0, pop => pop, empty => e0, count => c0);
    blk : entity work.sync_fifo generic map (W => 8, AW => AW, BLOCK_RAM => true)
        port map (clk => clk, rst => rst, din => din, push => push, full => f1, dout => d1, pop => pop, empty => e1, count => c1);

    process
        variable s1, s2 : positive := 7;
        variable r : real;
        variable p_push, p_pop : real := 0.5;
        type q_t is array (0 to 2**AW - 1) of std_logic_vector(7 downto 0);
        variable q : q_t;
        variable n, nfull, nempty, nboth : natural := 0;
        variable do_push, do_pop : boolean;
    begin
        wait until falling_edge(clk); wait until falling_edge(clk);
        for i in 1 to 200000 loop
            -- phases that fill, empty and balance the FIFO
            if i mod 100 = 1 then
                uniform(s1, s2, r); p_push := r; uniform(s1, s2, r); p_pop := r;
                if i mod 500 = 1 then p_push := 1.0; end if;
                if i mod 700 = 1 then p_pop := 1.0; end if;
            end if;
            uniform(s1, s2, r); if r < p_push then push <= '1'; else push <= '0'; end if;
            uniform(s1, s2, r); if r < p_pop then pop <= '1'; else pop <= '0'; end if;
            uniform(s1, s2, r); din <= std_logic_vector(to_unsigned(integer(floor(r * 256.0)), 8));
            uniform(s1, s2, r); if r < 0.0005 then rst <= '1'; else rst <= '0'; end if;
            wait for 1 ns;
            assert f0 = f1 and e0 = e1 and c0 = c1 and to_integer(c1) = n
                report "FAIL: flags or count at step " & integer'image(i) severity failure;
            if n > 0 then
                assert d0 = d1 and d1 = q(0) report "FAIL: data at step " & integer'image(i) severity failure;
            end if;
            do_push := push = '1' and n < 2**AW; do_pop := pop = '1' and n > 0;
            if n = 2**AW then nfull := nfull + 1; end if;
            if n = 0 then nempty := nempty + 1; end if;
            if do_push and do_pop then nboth := nboth + 1; end if;
            if do_pop then q(0 to q'high - 1) := q(1 to q'high); n := n - 1; end if;
            if do_push then q(n) := din; n := n + 1; end if;
            if rst = '1' then n := 0; end if;
            wait until falling_edge(clk);
        end loop;
        assert nfull > 1000 and nempty > 1000 and nboth > 1000 report "FAIL: a case is not covered" severity failure;
        report "PASS: 200000 steps, " & integer'image(nfull) & " full, " & integer'image(nempty) & " empty, "
               & integer'image(nboth) & " with push and pop";
        finish;
    end process;
end architecture;
