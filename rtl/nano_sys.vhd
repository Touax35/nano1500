-- SPDX-License-Identifier: GPL-3.0-or-later
-- The machine of the Tang Nano 20K: KVM1500 bridge + a PC-1500 board (pc1500_emu, or pc1500_xram_emu
-- when XRAM). The top levels are nano_top (PC-1500 alone) and nano_iws_top (with the IWS video
-- interface on HDMI).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity nano_sys is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        XRAM   : boolean  := false;    -- true: pc1500_xram_emu (42 KB of extended RAM, as XRAM=1 of Sail)
        CE158  : boolean  := true;     -- the CE-158 on the board (not with XRAM: both use 8000H-9FFFH)
        CE155  : boolean  := true;     -- the CE-155 on the board (not with XRAM: it has that RAM already)
        CE150  : boolean  := true;     -- the CE-150 on the board (not with XRAM: it uses A000H-BFFFH)
        MICROSD : boolean  := true;     -- the microSD interface (not with XRAM: both use 8000H-9FFFH)
        IWS     : boolean  := false;    -- the IWS video interface (not with XRAM, CE-158 or microSD)
        DBG     : boolean  := true;     -- nano_dbg (6 block RAMs). false: the bridge has its buffers in that block RAM
        IWS_H_BACK : positive := 220;  -- HDMI timing of the IWS card, see MC6845
        IWS_BLINK : natural range 0 to 3 := 3;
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
        sd_miso : in  std_logic;                       -- DAT0
        -- display side of the IWS video interface (see iws_video.vhd), used with IWS
        iws_vclk    : in  std_logic := '0';
        iws_vrst    : in  std_logic := '0';
        iws_cell    : in  std_logic_vector(10 downto 0) := (others => '0');
        iws_text    : out std_logic_vector(7 downto 0);
        iws_color   : out std_logic_vector(7 downto 0);
        iws_graph   : out std_logic_vector(7 downto 0);
        iws_font_a  : in  std_logic_vector(12 downto 0) := (others => '0');
        iws_font_d  : out std_logic_vector(7 downto 0);
        iws_user_a  : in  std_logic_vector(11 downto 0) := (others => '0');
        iws_user_d  : out std_logic_vector(7 downto 0);
        iws_mode    : out std_logic_vector(2 downto 0);
        iws_ma      : out std_logic_vector(13 downto 0);
        iws_ra      : out std_logic_vector(4 downto 0);
        iws_dot     : out std_logic_vector(2 downto 0);
        iws_de      : out std_logic;
        iws_cursor  : out std_logic;
        iws_hs      : out std_logic;
        iws_vs      : out std_logic;
        iws_hde     : out std_logic;
        iws_frame   : out std_logic
    );
end entity;

architecture rtl of nano_sys is
    constant HAS_CE158 : boolean := CE158 and not XRAM and not IWS;
    constant HAS_CE150 : boolean := CE150 and not XRAM;
    constant HAS_MICROSD : boolean := MICROSD and not XRAM and not IWS;
    -- Limit of the console pacer of the bridge. The CE-158 takes bytes at the speed of its own
    -- line (up to 4800 baud), so the pacer must be faster than that. The echo keeps the default.
    function pace(slow, fast : natural) return natural is
    begin
        if HAS_CE158 then return fast; else return slow; end if;
    end function;
    -- power-on reset + synchronised button
    constant POR_CYC : positive := CLK_HZ / 1000000 + 16;   -- at least 16 clocks and 1 us
    signal por   : natural range 0 to POR_CYC := POR_CYC;
    signal bsync : std_logic_vector(1 downto 0) := "00";
    signal rst   : std_logic;

    signal keys      : std_logic_vector(87 downto 0);
    signal disp_addr, disp_data : std_logic_vector(7 downto 0);
    signal c1o_d, c1i_d, c2o_d, c2i_d : std_logic_vector(7 downto 0);
    signal c1o_v, c1o_r, c1i_v, c1i_r, c2o_v, c2o_r, c2i_v, c2i_r : std_logic;
    signal emu_reset, link_up : std_logic;
    signal c1_baud   : std_logic_vector(15 downto 0);
    signal sb_addr   : std_logic_vector(14 downto 0);
    signal sb_wdata  : std_logic_vector(7 downto 0);
    signal sb_we, sb_re : std_logic;
    signal sb_rdata  : std_logic_vector(7 downto 0);
    signal scratch_q : std_logic_vector(7 downto 0) := (others => '0');
    signal dbg_rdata : std_logic_vector(7 downto 0);
    signal dbg_sel, dbg_pos, dbg_rw : std_logic;
    signal dbg_ad    : std_logic_vector(15 downto 0);
    signal dbg_do    : std_logic_vector(7 downto 0);
    signal dbg_fl    : std_logic_vector(2 downto 0);

    -- Sideband example: 256-byte scratch RAM at host address 0x8000-0x80FF.
    -- Add your own registers/memories here, decoding sb_addr.
    type scratch_t is array (0 to 255) of std_logic_vector(7 downto 0);
    signal scratch : scratch_t := (others => (others => '0'));

    signal emu_rst : std_logic;
    -- activity LEDs stay on for 150 ms, the heartbeat toggles every 625 ms
    constant ACT_CYC : positive := positive'(maximum(1, CLK_HZ / 6));
    constant HB_CYC  : positive := positive'(maximum(1, CLK_HZ / 8 * 5));
    signal act1, act2, act3 : natural range 0 to ACT_CYC := 0;
    signal hb     : natural range 0 to HB_CYC - 1 := 0;
    signal hb_led : std_logic := '0';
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

    process (clk) begin
        if rising_edge(clk) then
            if sb_we = '1' and sb_addr(14 downto 8) = "0000000" then
                scratch(to_integer(unsigned(sb_addr(7 downto 0)))) <= sb_wdata;
            end if;
            if sb_re = '1' then
                if sb_addr(14 downto 8) = "0000000" then
                    scratch_q <= scratch(to_integer(unsigned(sb_addr(7 downto 0))));
                else
                    scratch_q <= x"00";
                end if;
            end if;
        end if;
    end process;

    u_bridge : entity work.kvm_bridge
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD,
                     C1_BAUD_DEF => pace(2400, 19200), C1_BAUD_MAX => pace(4000, 19200),
                     BLOCK_RAM => not DBG)
        port map (
            clk => clk, rst => rst, uart_rx => uart_rx, uart_tx => uart_tx,
            keys => keys, disp_addr => disp_addr, disp_data => disp_data,
            c1_out_data => c1o_d, c1_out_valid => c1o_v, c1_out_ready => c1o_r,
            c1_in_data  => c1i_d, c1_in_valid  => c1i_v, c1_in_ready  => c1i_r,
            c2_out_data => c2o_d, c2_out_valid => c2o_v, c2_out_ready => c2o_r,
            c2_in_data  => c2i_d, c2_in_valid  => c2i_v, c2_in_ready  => c2i_r,
            sb_addr => sb_addr, sb_wdata => sb_wdata, sb_we => sb_we, sb_re => sb_re,
            sb_rdata => sb_rdata, sb_ok_w => '1', sb_ok_r => '1',
            emu_reset => emu_reset, c1_baud => c1_baud, link_up => link_up);

    emu_rst <= rst or emu_reset;
    -- Debug registers and bus trace of the board on the sideband (see nano_dbg.vhd)
    sb_rdata <= dbg_rdata when dbg_sel = '1' else scratch_q;
    g_dbg : if DBG generate
    u_dbg : entity work.nano_dbg
        port map (clk => clk, rst => emu_rst, pos => dbg_pos, ad => dbg_ad, rw => dbg_rw, dq => dbg_do, fl => dbg_fl,
                  sb_addr => sb_addr, sb_we => sb_we, sb_wdata => sb_wdata, sb_re => sb_re, sb_rdata => dbg_rdata, sb_sel => dbg_sel);
    end generate g_dbg;
    g_no_dbg : if not DBG generate
        dbg_rdata <= (others => '0'); dbg_sel <= '0';    -- all its registers read 0
    end generate g_no_dbg;

    g_std : if not XRAM generate
    u_emu : entity work.pc1500_emu
        generic map (CLK_HZ => CLK_HZ, CE158_ON => HAS_CE158, CE155_ON => CE155, CE150_ON => HAS_CE150,
                     MICROSD_ON => HAS_MICROSD, IWS_ON => IWS,
                     IWS_H_BACK => IWS_H_BACK, IWS_BLINK => IWS_BLINK)
        port map (
            clk => clk, rst => emu_rst, por => rst, keys => keys,
            disp_addr => disp_addr, disp_data => disp_data,
            c1_rx_data => c1o_d, c1_rx_valid => c1o_v, c1_rx_ready => c1o_r,
            c1_tx_data => c1i_d, c1_tx_valid => c1i_v, c1_tx_ready => c1i_r,
            c2_rx_data => c2o_d, c2_rx_valid => c2o_v, c2_rx_ready => c2o_r,
            c2_tx_data => c2i_d, c2_tx_valid => c2i_v, c2_tx_ready => c2i_r,
            dbg_pos => dbg_pos, dbg_ad => dbg_ad, dbg_rw => dbg_rw, dbg_do => dbg_do, dbg_fl => dbg_fl,
            sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso,
            iws_vclk => iws_vclk,
            iws_vrst => iws_vrst,
            iws_cell => iws_cell,
            iws_text => iws_text,
            iws_color => iws_color,
            iws_graph => iws_graph,
            iws_font_a => iws_font_a,
            iws_font_d => iws_font_d,
            iws_user_a => iws_user_a,
            iws_user_d => iws_user_d,
            iws_mode => iws_mode,
            iws_ma => iws_ma,
            iws_ra => iws_ra,
            iws_dot => iws_dot,
            iws_de => iws_de,
            iws_cursor => iws_cursor,
            iws_hs => iws_hs,
            iws_vs => iws_vs,
            iws_hde => iws_hde,
            iws_frame => iws_frame,
            iws_r1 => open, iws_r10 => open, iws_cur_a => open);

    end generate g_std;

    g_xram : if XRAM generate
    sd_clk <= '0'; sd_cs_n <= '1'; sd_mosi <= '1';    -- no card with XRAM
    iws_text <= (others => '0');
    iws_color <= (others => '0');
    iws_graph <= (others => '0');
    iws_font_d <= (others => '0');
    iws_user_d <= (others => '0');
    iws_mode <= (others => '0');
    iws_ma <= (others => '0');
    iws_ra <= (others => '0');
    iws_dot <= (others => '0');
    iws_de <= '0';
    iws_cursor <= '0';
    iws_hs <= '0';
    iws_vs <= '0';
    iws_hde <= '0';
    iws_frame <= '0';
    u_emu : entity work.pc1500_xram_emu
        generic map (CLK_HZ => CLK_HZ, XRAM_INIT => XRAM_INIT)
        port map (
            clk => clk, rst => emu_rst, keys => keys,
            disp_addr => disp_addr, disp_data => disp_data,
            c1_rx_data => c1o_d, c1_rx_valid => c1o_v, c1_rx_ready => c1o_r,
            c1_tx_data => c1i_d, c1_tx_valid => c1i_v, c1_tx_ready => c1i_r,
            c2_rx_data => c2o_d, c2_rx_valid => c2o_v, c2_rx_ready => c2o_r,
            c2_tx_data => c2i_d, c2_tx_valid => c2i_v, c2_tx_ready => c2i_r,
            dbg_pos => dbg_pos, dbg_ad => dbg_ad, dbg_rw => dbg_rw, dbg_do => dbg_do, dbg_fl => dbg_fl);

    end generate g_xram;

    -- LEDs (on = 0): 0 link up, 1 any key held, 2 host->console activity,
    -- 3 console->host activity, 4 aux activity, 5 heartbeat
    process (clk) begin
        if rising_edge(clk) then
            if hb = HB_CYC - 1 then hb <= 0; hb_led <= not hb_led; else hb <= hb + 1; end if;
            if c1o_v = '1' and c1o_r = '1' then act1 <= ACT_CYC;
            elsif act1 /= 0 then act1 <= act1 - 1; end if;
            if c1i_v = '1' and c1i_r = '1' then act2 <= ACT_CYC;
            elsif act2 /= 0 then act2 <= act2 - 1; end if;
            if (c2o_v = '1' and c2o_r = '1') or (c2i_v = '1' and c2i_r = '1') then act3 <= ACT_CYC;
            elsif act3 /= 0 then act3 <= act3 - 1; end if;
        end if;
    end process;
    led(0) <= not link_up;
    led(1) <= '0' when keys /= (keys'range => '0') else '1';
    led(2) <= '0' when act1 /= 0 else '1';
    led(3) <= '0' when act2 /= 0 else '1';
    led(4) <= '0' when act3 /= 0 else '1';
    led(5) <= not hb_led;
end architecture;
