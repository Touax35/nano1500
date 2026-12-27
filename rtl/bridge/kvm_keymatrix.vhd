-- SPDX-License-Identifier: GPL-3.0-or-later
-- PC-1500 keyboard matrix seen from the CPU, from the key bits of kvm_bridge.
--   keys(col*11 + row)  1 = pressed. col = PA strobe 0..7, row 0..7 = IN line 0..7.
--   pa_drive(c)         1 = the LH5810 drives key column c (DDA bit set)
--   key_in(i)           IN line i as the CPU reads it: 0 if a key is pressed in a driven
--                       column, else 1. Several driven columns are ORed together.
--   on_key              ON/BREAK level (column 0, row 8) for LH5810 PB7, outside the matrix.
-- Same behavior as keys_matrix_value() in sail5801/src/c/pc1500_keys.c.
-- ALL RESET is not a key: use emu_reset of kvm_bridge.
library ieee;
use ieee.std_logic_1164.all;

entity kvm_keymatrix is
    port (
        keys     : in  std_logic_vector(87 downto 0);
        pa_drive : in  std_logic_vector(7 downto 0);
        key_in   : out std_logic_vector(7 downto 0);
        on_key   : out std_logic
    );
end entity;

architecture rtl of kvm_keymatrix is
begin
    process (keys, pa_drive)
        variable low : std_logic_vector(7 downto 0);
    begin
        low := (others => '0');
        for c in 0 to 7 loop
            if pa_drive(c) = '1' then low := low or keys(c*11 + 7 downto c*11); end if;
        end loop;
        key_in <= not low;
    end process;
    on_key <= keys(8);
end architecture;
