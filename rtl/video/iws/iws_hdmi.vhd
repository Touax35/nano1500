-- SPDX-License-Identifier: GPL-3.0-or-later
-- iws_hdmi: the picture of the IWS Video Interface on the HDMI connector,
-- 1280 x 720 at 30 Hz (pixel clock 37.8 MHz). iws_display (pc1500/devices/iws/rtl) and ../common/hdmi_out. The CRT
-- controller of the card makes the sync, on the pixel clock of this unit.
-- The PLL multiplies the 27 MHz clock by 7 and does not divide it first. Its phase
-- comparator then runs at 27 MHz. The exact 37.125 MHz of the standard mode needs a
-- division by 8 (3.375 MHz, close to the 3 MHz minimum). With 1680 dots a line, not
-- 1650, the line rate stays 22.5 kHz and the frame rate 30 Hz. nano_iws_top sets these
-- 1680 dots (IWS_H_BACK): change the two together.
-- At 60 Hz (serial clock 371.25 MHz) the monitor of the test board lost its
-- synchronization again and again.
library ieee;
use ieee.std_logic_1164.all;

entity iws_hdmi is
    port (
        clk_27m    : in  std_logic;
        reset      : in  std_logic;                     -- asynchronous, active at 1
        -- memories, mode register and CRT controller of iws_video
        pix_clk    : out std_logic;
        v_cell     : out std_logic_vector(10 downto 0);
        v_text     : in  std_logic_vector(7 downto 0);
        v_color    : in  std_logic_vector(7 downto 0);
        v_graph    : in  std_logic_vector(7 downto 0);
        v_font_a   : out std_logic_vector(12 downto 0);
        v_font_d   : in  std_logic_vector(7 downto 0);
        v_user_a   : out std_logic_vector(11 downto 0);
        v_user_d   : in  std_logic_vector(7 downto 0);
        mode       : in  std_logic_vector(2 downto 0);
        v_ma       : in  std_logic_vector(13 downto 0);
        v_ra       : in  std_logic_vector(4 downto 0);
        v_dot      : in  std_logic_vector(2 downto 0);
        v_de       : in  std_logic;
        v_cursor   : in  std_logic;
        v_hs       : in  std_logic;
        v_vs       : in  std_logic;
        v_hde      : in  std_logic;
        v_frame    : in  std_logic;
        vid_rst    : out std_logic;                     -- the video side is in reset
        -- HDMI connector
        tmds_clk_p : out std_logic;
        tmds_clk_n : out std_logic;
        tmds_d_p   : out std_logic_vector(2 downto 0);
        tmds_d_n   : out std_logic_vector(2 downto 0)
    );
end entity;

architecture rtl of iws_hdmi is
    signal pclk, prst : std_logic;
    signal rgb : std_logic_vector(23 downto 0);
    signal hs, vs, de : std_logic;
begin
    pix_clk <= pclk;
    vid_rst <= prst;

    display : entity work.iws_display
        port map (
            clk => pclk,
            v_cell => v_cell, v_text => v_text, v_color => v_color, v_graph => v_graph,
            v_font_a => v_font_a, v_font_d => v_font_d, v_user_a => v_user_a, v_user_d => v_user_d,
            mode => mode, v_ma => v_ma, v_ra => v_ra, v_dot => v_dot, v_de => v_de, v_cursor => v_cursor,
            v_hs => v_hs, v_vs => v_vs, v_hde => v_hde, v_frame => v_frame,
            rgb => rgb, hs => hs, vs => vs, de => de);

    tx : entity work.hdmi_out
        generic map (IDIV_SEL => 0, FBDIV_SEL => 6, ODIV_SEL => 4)     -- 189 MHz
        port map (
            clk_27m => clk_27m, reset => reset, pix_clk => pclk, pix_rst => prst,
            rgb => rgb, hs => hs, vs => vs, de => de,
            tmds_clk_p => tmds_clk_p, tmds_clk_n => tmds_clk_n, tmds_d_p => tmds_d_p, tmds_d_n => tmds_d_n);
end architecture;
