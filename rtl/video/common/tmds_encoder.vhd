-- SPDX-License-Identifier: GPL-3.0-or-later
-- TMDS encoder of one DVI channel (DVI 1.0, section 3.2). q is registered: one clk after d.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity tmds_encoder is
    port (
        clk  : in  std_logic;
        de   : in  std_logic;                       -- '1' = video data, '0' = control period
        ctrl : in  std_logic_vector(1 downto 0);
        d    : in  std_logic_vector(7 downto 0);
        q    : out std_logic_vector(9 downto 0)
    );
end entity;

architecture rtl of tmds_encoder is
    function ones(v : std_logic_vector) return natural is
        variable n : natural := 0;
    begin
        for i in v'range loop
            if v(i) = '1' then n := n + 1; end if;
        end loop;
        return n;
    end function;
    signal disparity : signed(4 downto 0) := (others => '0');
begin
    process (clk)
        variable m    : std_logic_vector(8 downto 0);
        variable diff : signed(4 downto 0);         -- ones - zeros of m(7:0)
        variable inv  : boolean;
    begin
        if rising_edge(clk) then
            m(0) := d(0);
            if ones(d) > 4 or (ones(d) = 4 and d(0) = '0') then
                for i in 1 to 7 loop m(i) := m(i - 1) xnor d(i); end loop;
                m(8) := '0';
            else
                for i in 1 to 7 loop m(i) := m(i - 1) xor d(i); end loop;
                m(8) := '1';
            end if;
            diff := to_signed(2 * ones(m(7 downto 0)) - 8, 5);

            if de = '0' then
                disparity <= (others => '0');
                case ctrl is
                    when "00"   => q <= "1101010100";
                    when "01"   => q <= "0010101011";
                    when "10"   => q <= "0101010100";
                    when others => q <= "1010101011";
                end case;
            else
                if disparity = 0 or diff = 0 then
                    inv := m(8) = '0';
                else
                    inv := (disparity > 0 and diff > 0) or (disparity < 0 and diff < 0);
                end if;
                if inv then
                    q <= '1' & m(8) & not m(7 downto 0);
                    if (disparity = 0 or diff = 0) or m(8) = '0' then
                        disparity <= disparity - diff;
                    else
                        disparity <= disparity - diff + 2;
                    end if;
                else
                    q <= '0' & m(8) & m(7 downto 0);
                    if (disparity = 0 or diff = 0) or m(8) = '1' then
                        disparity <= disparity + diff;
                    else
                        disparity <= disparity + diff - 2;
                    end if;
                end if;
            end if;
        end if;
    end process;
end architecture;
