-- SPDX-License-Identifier: GPL-3.0-or-later
-- Tang Nano 20K top level: KVM1500 bridge + a PC-1500 board (pc1500_emu, or pc1500_xram_emu when XRAM).
library ieee;
use ieee.std_logic_1164.all;

entity nano_top is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        XRAM   : boolean  := false;    -- true: pc1500_xram_emu (42 KB of extended RAM, as XRAM=1 of Sail)
        CE158  : boolean  := true;     -- the CE-158 on the board (not with XRAM: both use 8000H-9FFFH)
        CE155  : boolean  := true;     -- the CE-155 on the board (not with XRAM: it has that RAM already)
        CE150  : boolean  := true;     -- the CE-150 on the board (not with XRAM: it uses A000H-BFFFH)
        MICROSD : boolean  := true;     -- the microSD interface (not with XRAM: both use 8000H-9FFFH)
        DBG     : boolean  := true;     -- nano_dbg, see nano_sys
        XRAM_INIT : string := ""        -- preload file of the extended RAM (hex, one byte a line)
    );
    port (
        clk     : in  std_logic;                       -- 27 MHz, pin 4
        btn_rst : in  std_logic;                       -- S1, pin 88
        uart_rx : in  std_logic;                       -- from BL616, pin 70
        uart_tx : out std_logic;                       -- to BL616, pin 69
        led     : out std_logic_vector(5 downto 0);    -- active low, pins 15..20
        -- microSD card in SPI mode, pins 81 to 85
        sd_clk  : out std_logic;
        sd_cs_n : out std_logic;                       -- DAT3
        sd_mosi : out std_logic;                       -- CMD
        sd_miso : in  std_logic                        -- DAT0
    );
end entity;

architecture rtl of nano_top is
begin
    sys : entity work.nano_sys
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD, XRAM => XRAM, CE158 => CE158, CE155 => CE155, CE150 => CE150, MICROSD => MICROSD, DBG => DBG, XRAM_INIT => XRAM_INIT)
        port map (clk => clk, btn_rst => btn_rst, uart_rx => uart_rx, uart_tx => uart_tx, led => led, sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso);
end architecture;
