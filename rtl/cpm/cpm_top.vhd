-- SPDX-License-Identifier: GPL-3.0-or-later
-- Tang Nano 20K top level of CP/M-5801: the KVM1500 bridge (keys and console over the USB serial
-- link), the machine (cpm_core) and the screen on HDMI: the IWS Video Interface, or with
-- IWS => false a terminal. Description: nano1500/doc/cpm.md.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity cpm_top is
    generic (
        IWS         : boolean  := true;     -- the IWS Video Interface, else the terminal
        VIDEO_MODE  : natural  := 0;        -- of the terminal. 0: 800x480, 1: 1280x720
        CLK_PER_POS : positive := 8;
        CLK_HZ      : positive := 27000000;
        BAUD        : positive := 115200
    );
    port (
        clk        : in  std_logic;                       -- 27 MHz, pin 4
        btn_rst    : in  std_logic;                       -- S1, pin 88
        uart_rx    : in  std_logic;                       -- from BL616, pin 70
        uart_tx    : out std_logic;                       -- to BL616, pin 69
        led        : out std_logic_vector(5 downto 0);    -- active low
        sd_clk     : out std_logic;
        sd_cs_n    : out std_logic;
        sd_mosi    : out std_logic;
        sd_miso    : in  std_logic;
        tmds_clk_p : out std_logic;
        tmds_clk_n : out std_logic;
        tmds_d_p   : out std_logic_vector(2 downto 0);
        tmds_d_n   : out std_logic_vector(2 downto 0)
    );
end entity;

architecture rtl of cpm_top is
    constant POR_CYC : positive := CLK_HZ / 1000000 + 16;
    signal por   : natural range 0 to POR_CYC := POR_CYC;
    signal bsync : std_logic_vector(1 downto 0) := "00";
    signal rst, mach_rst, emu_reset, link_up : std_logic;

    signal keys : std_logic_vector(87 downto 0);
    signal c1o_d, c1i_d, c2_d : std_logic_vector(7 downto 0);
    signal c1o_v, c1o_r, c1i_v, c1i_r, c2_v, c2_r : std_logic;

    signal tx_wr, tx_ready, term_ready, pv : std_logic;
    signal tx_data : std_logic_vector(7 downto 0);

    signal pix_clk, vid_rst : std_logic;
    signal v_cell   : std_logic_vector(10 downto 0);
    signal v_text, v_color, v_graph, v_font_d, v_user_d : std_logic_vector(7 downto 0);
    signal v_font_a : std_logic_vector(12 downto 0);
    signal v_user_a : std_logic_vector(11 downto 0);
    signal v_mode, v_dot : std_logic_vector(2 downto 0);
    signal v_ma     : std_logic_vector(13 downto 0);
    signal v_ra     : std_logic_vector(4 downto 0);
    signal v_de, v_cursor, v_hs, v_vs, v_hde, v_frame : std_logic;
begin
    process (clk) begin
        if rising_edge(clk) then
            bsync <= bsync(0) & btn_rst;
            if bsync(1) = '1' then por <= POR_CYC;
            elsif por /= 0 then por <= por - 1;
            end if;
        end if;
    end process;
    rst <= '1' when por /= 0 else '0';

    -- ALL RESET of the host window (CTRL bit 0) resets the machine and clears the screen. It is a
    -- pulse: stretch it, so that the CPU sees it.
    process (clk)
        variable n : natural range 0 to 1023 := 0;
    begin
        if rising_edge(clk) then
            if rst = '1' or emu_reset = '1' then n := 1023; elsif n /= 0 then n := n - 1; end if;
            if n /= 0 then mach_rst <= '1'; else mach_rst <= '0'; end if;
        end if;
    end process;

    u_bridge : entity work.kvm_bridge
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD, C1_BAUD_DEF => 19200, C1_BAUD_MAX => 19200)
        port map (
            clk => clk, rst => rst, uart_rx => uart_rx, uart_tx => uart_tx,
            keys => keys, disp_addr => open, disp_data => x"00",
            c1_out_data => c1o_d, c1_out_valid => c1o_v, c1_out_ready => c1o_r,
            c1_in_data  => c1i_d, c1_in_valid  => c1i_v, c1_in_ready  => c1i_r,
            c2_out_data => c2_d, c2_out_valid => c2_v, c2_out_ready => c2_r,     -- aux: a loopback
            c2_in_data  => c2_d, c2_in_valid  => c2_v, c2_in_ready  => c2_r,
            sb_addr => open, sb_wdata => open, sb_we => open, sb_re => open,
            sb_rdata => x"00", sb_ok_w => '1', sb_ok_r => '1',
            emu_reset => emu_reset, c1_baud => open, link_up => link_up);

    u_core : entity work.cpm_core
        generic map (CLK_PER_POS => CLK_PER_POS, IWS => IWS)
        port map (
            clk => clk, rst => mach_rst, keys => keys,
            con_rx_data => c1o_d, con_rx_valid => c1o_v, con_rx_ready => c1o_r,
            con_tx_data => tx_data, con_tx_wr => tx_wr, con_tx_ready => tx_ready,
            sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso,
            vclk => pix_clk, vrst => vid_rst, v_cell => v_cell, v_text => v_text, v_color => v_color,
            v_graph => v_graph, v_font_a => v_font_a, v_font_d => v_font_d, v_user_a => v_user_a, v_user_d => v_user_d,
            v_mode => v_mode, v_ma => v_ma, v_ra => v_ra, v_dot => v_dot, v_de => v_de, v_cursor => v_cursor,
            v_hs => v_hs, v_vs => v_vs, v_hde => v_hde, v_frame => v_frame,
            dbg_pv => pv, dbg_ad => open);

    -- Output goes to the host, and to the terminal when it is there. Wait for the host only while
    -- one is there.
    tx_ready <= term_ready and (c1i_r or not link_up);
    c1i_d <= tx_data;
    c1i_v <= tx_wr;

    -- The IWS card is on the bus of the machine: the BIOS writes the screen.
    g_iws : if IWS generate
        term_ready <= '1';
        hdmi : entity work.iws_hdmi
            port map (
                clk_27m => clk, reset => rst, pix_clk => pix_clk, vid_rst => vid_rst,
                v_cell => v_cell, v_text => v_text, v_color => v_color, v_graph => v_graph,
                v_font_a => v_font_a, v_font_d => v_font_d, v_user_a => v_user_a, v_user_d => v_user_d,
                mode => v_mode, v_ma => v_ma, v_ra => v_ra, v_dot => v_dot, v_de => v_de, v_cursor => v_cursor,
                v_hs => v_hs, v_vs => v_vs, v_hde => v_hde, v_frame => v_frame,
                tmds_clk_p => tmds_clk_p, tmds_clk_n => tmds_clk_n, tmds_d_p => tmds_d_p, tmds_d_n => tmds_d_n);
    end generate g_iws;

    -- The terminal shows the console bytes. The machine has no access to this screen.
    g_term : if not IWS generate
        signal vaddr : std_logic_vector(10 downto 0);
        signal vdata : std_logic_vector(7 downto 0);
        signal first_row, cursor_row : std_logic_vector(4 downto 0);
        signal cursor_col : std_logic_vector(6 downto 0);
    begin
        vid_rst <= '0';
        v_cell <= (others => '0'); v_font_a <= (others => '0'); v_user_a <= (others => '0');
        u_term : entity work.terminal
            port map (clk => clk, rst => mach_rst, wr => tx_wr, data => tx_data, ready => term_ready,
                      first_row => first_row, cursor_col => cursor_col, cursor_row => cursor_row,
                      vclk => pix_clk, vaddr => vaddr, vdata => vdata);

        u_hdmi : entity work.text_hdmi
            generic map (VIDEO_MODE => VIDEO_MODE)
            port map (clk_27m => clk, reset => rst, pix_clk => pix_clk, pix_rst => open,
                      vram_addr => vaddr, vram_data => vdata, first_row => first_row,
                      cursor_col => cursor_col, cursor_row => cursor_row, cursor_on => '1', frame_tick => open,
                      tmds_clk_p => tmds_clk_p, tmds_clk_n => tmds_clk_n, tmds_d_p => tmds_d_p, tmds_d_n => tmds_d_n);
    end generate g_term;

    -- LEDs (on = 0): 0 host link, 1 a key is down, 2 ON/BREAK, 3 CP/M runs (PV = 1)
    led(0) <= not link_up;
    led(1) <= '0' when keys /= (keys'range => '0') else '1';
    led(2) <= '0' when keys(8) = '1' else '1';
    led(3) <= not pv;
    led(5 downto 4) <= "11";
end architecture;
