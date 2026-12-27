-- SPDX-License-Identifier: GPL-3.0-or-later
-- Shared helpers for the KVM1500 bridge (VHDL-2008).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package kvm_pkg is
    -- CRC-16/CCITT-FALSE byte update: poly 0x1021, init 0xFFFF, no reflection, no xorout.
    function crc16_upd(c : std_logic_vector(15 downto 0);
                       d : std_logic_vector(7 downto 0)) return std_logic_vector;
    function to_sl(b : boolean) return std_logic;
end package;

package body kvm_pkg is
    function crc16_upd(c : std_logic_vector(15 downto 0);
                       d : std_logic_vector(7 downto 0)) return std_logic_vector is
        variable x : std_logic_vector(15 downto 0);
    begin
        x := c xor (d & x"00");
        for i in 0 to 7 loop
            if x(15) = '1' then
                x := (x(14 downto 0) & '0') xor x"1021";
            else
                x := x(14 downto 0) & '0';
            end if;
        end loop;
        return x;
    end function;

    function to_sl(b : boolean) return std_logic is
    begin
        if b then return '1'; else return '0'; end if;
    end function;
end package body;
