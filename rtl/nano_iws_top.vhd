-- SPDX-License-Identifier: GPL-3.0-or-later
-- Tang Nano 20K top level with the IWS Video Interface: the PC-1500 board and the bridge of
-- nano_top, plus the card (in pc1500_emu) and its picture on the HDMI connector (video/iws).
-- The card takes the addresses of the CE-158 and of the microSD interface, so both are out.
-- LED 5 is not the heartbeat here. It comes on, and stays on until S1, when the video side
-- goes into reset after its start: the video PLL has lost its lock.
library ieee;
use ieee.std_logic_1164.all;

entity nano_iws_top is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        CE155  : boolean  := true;     -- the CE-155 on the board
        CE150  : boolean  := true;     -- the CE-150 on the board
        DBG    : boolean  := false     -- nano_dbg, see nano_sys. Out: this build needs the space
    );
    port (
        clk     : in  std_logic;                       -- 27 MHz, pin 4
        btn_rst : in  std_logic;                       -- S1, pin 88
        uart_rx : in  std_logic;                       -- from BL616, pin 70
        uart_tx : out std_logic;                       -- to BL616, pin 69
        led     : out std_logic_vector(5 downto 0);    -- active low, pins 15..20
        -- HDMI connector, pins 33 to 40
        tmds_clk_p : out std_logic;
        tmds_clk_n : out std_logic;
        tmds_d_p   : out std_logic_vector(2 downto 0);
        tmds_d_n   : out std_logic_vector(2 downto 0)
    );
end entity;

architecture rtl of nano_iws_top is
    signal pix_clk : std_logic;
    signal sys_led : std_logic_vector(5 downto 0);
    signal vid_rst : std_logic;
    signal vsync, bsync : std_logic_vector(1 downto 0) := "00";
    signal settle : natural range 0 to CLK_HZ := 0;        -- 1 s without a video reset
    signal vid_lost : std_logic := '0';
    signal v_cell : std_logic_vector(10 downto 0);
    signal v_text : std_logic_vector(7 downto 0);
    signal v_color : std_logic_vector(7 downto 0);
    signal v_graph : std_logic_vector(7 downto 0);
    signal v_font_a : std_logic_vector(12 downto 0);
    signal v_font_d : std_logic_vector(7 downto 0);
    signal v_user_a : std_logic_vector(11 downto 0);
    signal v_user_d : std_logic_vector(7 downto 0);
    signal mode : std_logic_vector(2 downto 0);
    signal v_ma : std_logic_vector(13 downto 0);
    signal v_ra : std_logic_vector(4 downto 0);
    signal v_dot : std_logic_vector(2 downto 0);
    signal v_de : std_logic;
    signal v_cursor : std_logic;
    signal v_hs : std_logic;
    signal v_vs : std_logic;
    signal v_hde : std_logic;
    signal v_frame : std_logic;
begin
    -- a loss of lock of the video PLL, kept for the LED
    process (clk) begin
        if rising_edge(clk) then
            vsync <= vsync(0) & vid_rst;
            bsync <= bsync(0) & btn_rst;
            if bsync(1) = '1' then
                settle <= 0; vid_lost <= '0';
            elsif settle /= CLK_HZ then
                if vsync(1) = '1' then settle <= 0; else settle <= settle + 1; end if;
            elsif vsync(1) = '1' then
                vid_lost <= '1';
            end if;
        end if;
    end process;
    led <= (not vid_lost) & sys_led(4 downto 0);           -- active low

    sys : entity work.nano_sys
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD, CE155 => CE155, CE150 => CE150, IWS => true, DBG => DBG,
                     IWS_H_BACK => 250,        -- 1680 dots a line, for the PLL setting of iws_hdmi
                     IWS_BLINK => 2)           -- at 30 Hz, the same blink times as at 60 Hz
        port map (
            clk => clk, btn_rst => btn_rst, uart_rx => uart_rx, uart_tx => uart_tx, led => sys_led,
            sd_clk => open, sd_cs_n => open, sd_mosi => open, sd_miso => '1',
            iws_vclk => pix_clk, iws_vrst => vid_rst, iws_cell => v_cell, iws_text => v_text, iws_color => v_color,
            iws_graph => v_graph, iws_font_a => v_font_a, iws_font_d => v_font_d,
            iws_user_a => v_user_a, iws_user_d => v_user_d, iws_mode => mode,
            iws_ma => v_ma, iws_ra => v_ra, iws_dot => v_dot, iws_de => v_de, iws_cursor => v_cursor,
            iws_hs => v_hs, iws_vs => v_vs, iws_hde => v_hde, iws_frame => v_frame);

    hdmi : entity work.iws_hdmi
        port map (
            clk_27m => clk, reset => btn_rst, pix_clk => pix_clk, vid_rst => vid_rst,
            v_cell => v_cell, v_text => v_text, v_color => v_color, v_graph => v_graph,
            v_font_a => v_font_a, v_font_d => v_font_d, v_user_a => v_user_a, v_user_d => v_user_d,
            mode => mode, v_ma => v_ma, v_ra => v_ra, v_dot => v_dot, v_de => v_de, v_cursor => v_cursor,
            v_hs => v_hs, v_vs => v_vs, v_hde => v_hde, v_frame => v_frame,
            tmds_clk_p => tmds_clk_p, tmds_clk_n => tmds_clk_n, tmds_d_p => tmds_d_p, tmds_d_n => tmds_d_n);
end architecture;
