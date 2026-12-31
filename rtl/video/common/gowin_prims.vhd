-- SPDX-License-Identifier: GPL-3.0-or-later
-- Declarations of the Gowin primitives that hdmi_out uses. They are black boxes for GHDL and
-- Yosys: synth_gowin and nextpnr know them by name. There is no simulation model.
library ieee;
use ieee.std_logic_1164.all;

package gowin_prims is
    component rPLL is
        generic (
            FCLKIN    : string  := "100.0";
            DEVICE    : string  := "GW2AR-18C";
            IDIV_SEL  : integer := 0;
            FBDIV_SEL : integer := 0;
            ODIV_SEL  : integer := 8
        );
        port (
            CLKOUT   : out std_logic;
            LOCK     : out std_logic;
            CLKOUTP  : out std_logic;
            CLKOUTD  : out std_logic;
            CLKOUTD3 : out std_logic;
            RESET    : in  std_logic;
            RESET_P  : in  std_logic;
            CLKIN    : in  std_logic;
            CLKFB    : in  std_logic;
            FBDSEL   : in  std_logic_vector(5 downto 0);
            IDSEL    : in  std_logic_vector(5 downto 0);
            ODSEL    : in  std_logic_vector(5 downto 0);
            PSDA     : in  std_logic_vector(3 downto 0);
            DUTYDA   : in  std_logic_vector(3 downto 0);
            FDLY     : in  std_logic_vector(3 downto 0)
        );
    end component;

    component CLKDIV is
        generic (
            DIV_MODE : string := "2";
            GSREN    : string := "false"
        );
        port (
            HCLKIN : in  std_logic;
            RESETN : in  std_logic;
            CALIB  : in  std_logic;
            CLKOUT : out std_logic
        );
    end component;

    component OSER10 is
        port (
            Q     : out std_logic;
            D0, D1, D2, D3, D4, D5, D6, D7, D8, D9 : in std_logic;
            FCLK  : in  std_logic;
            PCLK  : in  std_logic;
            RESET : in  std_logic
        );
    end component;

    component TLVDS_OBUF is
        port (
            I  : in  std_logic;
            O  : out std_logic;
            OB : out std_logic
        );
    end component;
end package;
