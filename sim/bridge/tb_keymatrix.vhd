-- SPDX-License-Identifier: GPL-3.0-or-later
-- kvm_keymatrix against the model of sail5801 keys_matrix_value(): exhaustive
-- over one pressed key and all strobe patterns, plus pseudo-random multi-key cases.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;

entity tb_keymatrix is
end entity;

architecture sim of tb_keymatrix is
    signal keys   : std_logic_vector(87 downto 0) := (others => '0');
    signal pa     : std_logic_vector(7 downto 0) := (others => '0');
    signal key_in : std_logic_vector(7 downto 0);
    signal on_key : std_logic;

    function model(k : std_logic_vector(87 downto 0); s : std_logic_vector(7 downto 0))
        return std_logic_vector is
        variable low : std_logic_vector(7 downto 0) := (others => '0');
    begin
        for c in 0 to 7 loop
            if s(c) = '1' then low := low or k(c*11 + 7 downto c*11); end if;
        end loop;
        return not low;
    end function;
begin
    dut : entity work.kvm_keymatrix port map (keys => keys, pa_drive => pa, key_in => key_in, on_key => on_key);

    process
        variable errors : natural := 0;
        variable expect : std_logic_vector(7 downto 0);
        variable seed   : unsigned(31 downto 0) := x"1234ABCD";
        variable k      : std_logic_vector(87 downto 0);

        procedure next_rand is   -- xorshift32
        begin
            seed := seed xor shift_left(seed, 13);
            seed := seed xor shift_right(seed, 17);
            seed := seed xor shift_left(seed, 5);
        end procedure;
    begin
        for col in 0 to 7 loop
            for row in 0 to 7 loop
                for s in 0 to 255 loop
                    keys <= (others => '0'); keys(col*11 + row) <= '1';
                    pa <= std_logic_vector(to_unsigned(s, 8));
                    wait for 1 ns;
                    if (to_unsigned(s, 8)(col)) = '1' then
                        expect := (others => '1'); expect(row) := '0';
                    else
                        expect := (others => '1');
                    end if;
                    if key_in /= expect then
                        errors := errors + 1;
                        report "FAIL col " & integer'image(col) & " row " & integer'image(row) &
                               " pa " & integer'image(s);
                    end if;
                end loop;
            end loop;
        end loop;
        for n in 0 to 1999 loop
            next_rand; k(31 downto 0)  := std_logic_vector(seed);
            next_rand; k(63 downto 32) := std_logic_vector(seed);
            next_rand; k(87 downto 64) := std_logic_vector(seed(23 downto 0));
            keys <= k; next_rand; pa <= std_logic_vector(seed(7 downto 0)); wait for 1 ns;
            if key_in /= model(k, std_logic_vector(seed(7 downto 0))) then
                errors := errors + 1; report "FAIL random " & integer'image(n);
            end if;
        end loop;
        keys <= (others => '0'); keys(8) <= '1'; pa <= x"FF"; wait for 1 ns;
        if on_key /= '1' or key_in /= x"FF" then errors := errors + 1; report "FAIL on_key must not reach IN"; end if;
        keys <= (others => '0'); keys(19) <= '1'; wait for 1 ns;
        if on_key /= '0' then errors := errors + 1; report "FAIL on_key is column 0 row 8 only"; end if;
        if errors = 0 then report "PASS"; finish; else report "FAIL " & integer'image(errors); finish(1); end if;
    end process;
end architecture;
