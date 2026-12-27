-- SPDX-License-Identifier: GPL-3.0-or-later
-- Stand-in for the emulated computer in tb_bridge_uart, with the same ports as pc1500_emu.
--  - display: the 160-byte display RAM of the PC-1500, in the layout of the Sail emulator
--    (host/pc1500display.py): offsets 0x00-0x4F page 7600H, 0x50-0x9F page 7700H, 156 columns
--    x 7 rows, column j and j+78 share the byte pair (2j, 2j+1) or (2(j-39)+80, +1).
--    Shows a moving bar, lights column (col*11 + row), rows 1..6, for each pressed key,
--    and the SHIFT annunciator (offset 0x4E, bit 1) while the SHIFT key (column 0, row 4) is down.
--  - console: echoes each byte back (the bridge already paces it).
--  - aux: loops bytes back.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity emu_stub is
    generic (
        CLK_HZ : positive := 27000000
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        keys        : in  std_logic_vector(87 downto 0);
        disp_addr   : in  std_logic_vector(7 downto 0);
        disp_data   : out std_logic_vector(7 downto 0);
        c1_rx_data  : in  std_logic_vector(7 downto 0);
        c1_rx_valid : in  std_logic;
        c1_rx_ready : out std_logic;
        c1_tx_data  : out std_logic_vector(7 downto 0);
        c1_tx_valid : out std_logic;
        c1_tx_ready : in  std_logic;
        c2_rx_data  : in  std_logic_vector(7 downto 0);
        c2_rx_valid : in  std_logic;
        c2_rx_ready : out std_logic;
        c2_tx_data  : out std_logic_vector(7 downto 0);
        c2_tx_valid : out std_logic;
        c2_tx_ready : in  std_logic
    );
end entity;

architecture rtl of emu_stub is
    constant BAR_CYC : positive := positive'(maximum(1, CLK_HZ / 10));   -- the bar steps every 100 ms
    signal div      : natural range 0 to BAR_CYC - 1 := 0;
    signal bar      : unsigned(7 downto 0)  := (others => '0');
begin
    -- moving bar position, steps every 100 ms
    process (clk) begin
        if rising_edge(clk) then
            if rst = '1' then
                div <= 0; bar <= (others => '0');
            else
                if div = BAR_CYC - 1 then
                    div <= 0;
                    if bar = 155 then bar <= (others => '0'); else bar <= bar + 1; end if;
                else
                    div <= div + 1;
                end if;
            end if;
        end if;
    end process;

    -- display RAM read (computed on the fly, as a RAM would return it)
    process (clk)
        variable v   : std_logic_vector(7 downto 0);
        variable ad  : natural range 0 to 255;
        variable j, b, col, row : natural;
        variable dot : std_logic;
    begin
        if rising_edge(clk) then
            ad := to_integer(unsigned(disp_addr));
            v := x"00";
            if ad < 78 or (ad >= 80 and ad < 158) then
                if ad < 78 then j := ad / 2; b := ad mod 2;
                else j := 39 + (ad - 80) / 2; b := (ad - 80) mod 2; end if;
                for bit_i in 0 to 7 loop
                    if bit_i < 4 then col := j; else col := j + 78; end if;
                    row := (bit_i mod 4) + 4 * b;
                    if row < 7 then
                        dot := '0';
                        if col = to_integer(bar) then dot := '1'; end if;
                        if row >= 1 and col < 88 and keys(col) = '1' then dot := not dot; end if;
                        v(bit_i) := dot;
                    end if;
                end loop;
            elsif ad = 16#4E# then
                v(1) := keys(4);
            end if;
            disp_data <= v;
        end if;
    end process;

    -- loopbacks
    c1_tx_data <= c1_rx_data; c1_tx_valid <= c1_rx_valid; c1_rx_ready <= c1_tx_ready;
    c2_tx_data <= c2_rx_data; c2_tx_valid <= c2_rx_valid; c2_rx_ready <= c2_tx_ready;
end architecture;
