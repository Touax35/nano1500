-- SPDX-License-Identifier: GPL-3.0-or-later
-- The emulated computer of the KVM1500 bridge: a real PC-1500 board (PC1500_core of the
-- pc1500 repository). nano_top connects it to kvm_bridge.
--
--   keys        key bits of the bridge (col*11 + row). kvm_keymatrix turns them into the IN port
--               from the PA strobes of the LH5810. Column 0, row 8 is ON/BREAK (LH5810 PB7).
--   rst         ALL RESET (CTRL bit 0, power-on reset, button). BFI is held high during it, as
--               the power-on pulse of sdl/tb_pc1500_sdl.vhd.
--   disp_addr   offset in the display RAM of the Sail layout (00-4F: 7600H, 50-9F: 7700H)
--   disp_data   the byte. It is read from the RAM of the four SC882G drivers, one clock later.
--   console     the RS-232 port of a CE-158 (pc1500/devices/ce158) on the 60-pin connector.
--               RS232_STREAM is the far end of the cable: it follows the baud rate and the format
--               of SETCOM. CTS, DSR and CD are on. With CE158_ON = false: echo, no CE-158.
--   CE-155      (pc1500/devices/ce155) with CE155_ON: 8 KB of RAM at 3800H-3FFFH and 4800H-5FFFH.
--   CE-150      (pc1500/devices/ce150) with CE150_ON: ROM at A000H-BFFFH, LH5811 at B000H. Its INT output
--               joins the one of the CE-158 on the INT line.
--   microSD     (pc1500/devices/microsd1500) with MICROSD_ON: ROM at 8000H-9FFFH (PV = 0), LH5811 and
--               2 KB of RAM at 9000H-9FFFH in ME1, the card on the sd_* pins.
--   IWS video   (pc1500/devices/iws) with IWS_ON: ROM at 8000H-9FFFH (PV = 0), video, color, graphics
--               and character RAM, CRT controller and mode register in ME1. The picture is made
--               outside, through the iws_* ports. Without the CE-158 and the microSD interface.
--   por         power-on reset. It is the reset of the CE-158: ALL RESET does not reset it.
--   aux         with CE150_ON: the plotter packets of the CE-150 (CE150_link) and the host keys. Else loopback
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity pc1500_emu is
    generic (
        CLK_HZ      : positive := 27000000;
        POS_HZ      : positive := 1300000;     -- pOS rate of the real PC-1500: about 1.3 MHz
        CE158_ON    : boolean  := true;
        CE155_ON    : boolean  := true;        -- the 8 KB RAM module
        PLTLOG      : boolean  := false;       -- simulation: print the plotter as "PLT: us x y home pen color" on each change
        CE150_ON    : boolean  := true;        -- the printer and cassette interface
        MICROSD_ON  : boolean  := true;        -- the microSD interface
        IMAGES      : boolean  := true;        -- with sd_image_port, the same hardware as the CP/M machine. The ROM bypasses it (PC4)
        IWS_H_BACK  : positive := 220;         -- HDMI timing of the IWS card, see MC6845
        IWS_BLINK   : natural range 0 to 3 := 3;
        IWS_ON      : boolean  := false        -- the IWS video interface (not with CE-158 or microSD)
    );
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;
        por         : in  std_logic;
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
        c2_tx_ready : in  std_logic;
        -- debug taps of the board (to nano_dbg)
        dbg_pos     : out std_logic;
        dbg_ad      : out std_logic_vector(15 downto 0);
        dbg_rw      : out std_logic;
        dbg_do      : out std_logic_vector(7 downto 0);
        dbg_fl      : out std_logic_vector(2 downto 0);   -- DISP, PU, PV
        -- microSD card in SPI mode
        sd_clk      : out std_logic;
        sd_cs_n     : out std_logic;
        sd_mosi     : out std_logic;
        sd_miso     : in  std_logic := '1';
        -- display side of the IWS video interface (see iws_video.vhd)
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
        iws_frame   : out std_logic;
        -- registers of the CRT controller, for testbenches
        iws_r1      : out std_logic_vector(7 downto 0);
        iws_r10     : out std_logic_vector(6 downto 0);
        iws_cur_a   : out std_logic_vector(13 downto 0)
    );
end entity;

architecture rtl of pc1500_emu is
    -- clk cycles per pOS period: an even number, at least 4
    function cpp return positive is
        variable n : natural := (CLK_HZ + POS_HZ / 2) / POS_HZ;
    begin
        n := (n / 2) * 2;
        if n < 4 then n := 4; end if;
        return n;
    end function;

    -- The IWS ROM and RAM take the addresses of the CE-158 and of the microSD interface.
    constant HAS_CE158   : boolean := CE158_ON and not IWS_ON;
    constant HAS_MICROSD : boolean := MICROSD_ON and not IWS_ON;

    -- 32.768 kHz for the uPD4990AC: its TP output (64 Hz) times the ROM delays
    constant XT_HALF : positive := positive'(maximum(1, CLK_HZ / 65536));
    signal xt_cnt  : natural range 0 to XT_HALF - 1 := 0;
    signal xtal    : std_logic := '0';

    signal resetn  : std_logic;
    signal pa_i, pa_o, pa_oe, pb_i, pb_o, pb_oe, pc : std_logic_vector(7 downto 0);
    signal pa_drive : std_logic_vector(7 downto 0);
    signal key_in  : std_logic_vector(7 downto 0);
    signal on_key  : std_logic;
    signal ddata   : std_logic_vector(7 downto 0);

    -- 60-pin connector
    signal mod_pos, mod_rw, mod_me1, mod_dme0, mod_pu, mod_pv, mod_die : std_logic;
    signal mod_ad  : std_logic_vector(15 downto 0);
    signal mod_do, mod_di : std_logic_vector(7 downto 0);
    signal ce_int, int158, int150 : std_logic;
    signal print_sw : std_logic := '1';
    signal mod_y0, mod_od, disp_on : std_logic;
    signal mod_s   : std_logic_vector(3 downto 1);
    -- the modules on the connector: data and enable of each
    signal d158, d155, d150, dsd, diws : std_logic_vector(7 downto 0);
    signal oe158, oe155, oe150, oesd, oeiws : std_logic;
    signal px_step, px_dir, py_step, py_dir, pen, feed_key, lowbat : std_logic;
    signal pcolor : std_logic_vector(1 downto 0);
    signal cmt_out : std_logic;
    signal cmt_in_s : std_logic := '1';
    signal tape_txd, tape_rxd : std_logic_vector(7 downto 0);
    signal tape_txv, tape_rxv : std_logic;
    signal relay : std_logic_vector(1 downto 0);
    signal fill : unsigned(4 downto 0);
    signal pa150 : std_logic_vector(7 downto 0);
begin
    process (clk) begin
        if rising_edge(clk) then
            if xt_cnt = XT_HALF - 1 then xt_cnt <= 0; xtal <= not xtal; else xt_cnt <= xt_cnt + 1; end if;
        end if;
    end process;

    resetn <= not rst;

    -- Keyboard. A PA line that the LH5810 drives selects its column. The LH5810 drives PA
    -- when PA_OE is set. Its level does not matter for the matrix: a strobe is a driven column.
    pa_drive <= pa_oe;
    pa_i     <= (pa_o and pa_oe) or not pa_oe;   -- pin value: the driven level, else the pull-up
    km : entity work.kvm_keymatrix
        port map (keys => keys, pa_drive => pa_drive, key_in => key_in, on_key => on_key);

    -- Pin values of PB: the driven level, else the ON key level (PB7) or a pull-up. The clock chip
    -- uPD4990AC drives PB5 (TP, 64 Hz) and PB6 (DATA OUT) through PB_O and PB_OE of the core. The ROM
    -- times its delays with TP: without it, TERMINAL of the CE-158 waits for ever.
    -- PB2 is CMT IN: the tape player of the CE-150 (CE150_cmt) drives it, else it is 1.
    -- PB3 is 1 (export model). PB4 is tied to GND on the PC-1500 (service manual). The CE-150 ROM
    -- reads PB4 to select the first byte of the tape header: 10H when it is 0, 18H when it is 1.
    pb_i <= (pb_o and pb_oe) or ((on_key & "1101" & cmt_in_s & "11") and not pb_oe);

    board : entity work.PC1500_core
        generic map (CLK_PER_POS => cpp, REG_READ => true, REG_DIN => true,
                     LCD_SEG => false)       -- the picture goes out through DISP_A and DISP_D
        port map (
            RESETn => resetn, SYSCLK => clk, XTAL32K => xtal,
            VA => '0', VB => '0', VM => '0', VDIS => '0',
            BFI => rst, BRQ => '0', MI => int158, HINn => '0', IRQ => int150,
            W0 => '0', W1 => '0', CMT_IN => '1',
            KEY_IN => key_in,
            PA_I => pa_i, PA_O => pa_o, PA_OE => pa_oe,
            PB_I => pb_i, PB_O => pb_o, PB_OE => pb_oe,
            PC => pc, CMT_OUT => cmt_out, BUZZER => open,
            MOD_Y0 => mod_y0, MOD_Y2 => open, MOD_OD => mod_od, MOD_S => mod_s, DISP_ON => disp_on, MOD_ME1 => mod_me1,
            MOD_DME0 => mod_dme0, MOD_DME1 => open, MOD_PU => mod_pu, MOD_PV => mod_pv,
            MOD_POS => mod_pos, MOD_AD => mod_ad, MOD_RW => mod_rw, MOD_DO => mod_do,
            MOD_DI => mod_di, MOD_DIE => mod_die,
            DISP_A => disp_addr, DISP_D => ddata);

    process (clk) begin
        if rising_edge(clk) then disp_data <= ddata; end if;
    end process;

    dbg_pos <= mod_pos;
    dbg_ad  <= mod_ad;
    dbg_rw  <= mod_rw;
    dbg_do  <= mod_do;
    dbg_fl  <= disp_on & mod_pu & mod_pv;

    -- Data of the modules to the board. Their addresses do not overlap.
    mod_di  <= (d158 and (7 downto 0 => oe158)) or (d155 and (7 downto 0 => oe155))
               or (d150 and (7 downto 0 => oe150)) or (dsd and (7 downto 0 => oesd))
               or (diws and (7 downto 0 => oeiws));
    mod_die <= oe158 or oe155 or oe150 or oesd or oeiws;
    -- The INT line is wired-OR: each LH5811 pulls it up.
    ce_int  <= int158 or int150;

    -- CE-155. REG_READ as for the RAM of the board: the arrays map to block RAM.
    g_ce155 : if CE155_ON generate
        ram : entity work.CE155_core
            generic map (REG_READ => true)
            port map (clk => clk, Y0 => mod_y0, DME0 => mod_dme0, S => '1' & mod_s, ODn => mod_od,
                      RWn => mod_rw, AD => mod_ad, DI => mod_do, DO => d155, DOE => oe155);
    end generate g_ce155;
    g_no_ce155 : if not CE155_ON generate
        d155 <= (others => '0'); oe155 <= '0';
    end generate g_no_ce155;

    -- CE-158 on the connector. Its INT output pulls the INT line up, which is the CPU MI input.
    g_ce158 : if HAS_CE158 generate
        signal txd, rxd, uartclk : std_logic;
        signal uart_cr : std_logic_vector(7 downto 0);
    begin
        ce : entity work.CE158
            generic map (CLK_HZ => CLK_HZ)
            port map (
                clk => clk, RESET => por, PHI_OS => mod_pos,
                AD => mod_ad, DI => mod_do, DO => d158, DOE => oe158,
                ME1 => mod_me1, RW => mod_rw, DME0 => mod_dme0, PV => mod_pv, PU => mod_pu,
                INT_I => ce_int, INT_O => int158,
                TXD => txd, RXD => rxd, RTS_O => open, CTS_I => '1', DSR_I => '1', DCD_I => '1', DTR_O => open,
                DATA => open, STROBE_n => open, BUSY => '1', INIT_n => open,   -- no printer
                MON_UARTCLK => uartclk, MON_UART_CR => uart_cr);
        -- c1_tx_ready is not used: a serial line cannot wait. A byte that finds the FIFO of the
        -- bridge full is lost, and the bridge sets the console overrun bit of STATUS.
        cable : entity work.RS232_STREAM
            port map (
                clk => clk, RESET => por, UARTCLK => uartclk, CR => uart_cr, TXD => txd, RXD => rxd,
                C2H_DATA => c1_tx_data, C2H_VALID => c1_tx_valid,
                H2C_DATA => c1_rx_data, H2C_VALID => c1_rx_valid, H2C_READY => c1_rx_ready);
    end generate g_ce158;
    g_echo : if not HAS_CE158 generate
        d158 <= (others => '0'); oe158 <= '0'; int158 <= '0';
        c1_tx_data <= c1_rx_data; c1_tx_valid <= c1_rx_valid; c1_rx_ready <= c1_tx_ready;
    end generate g_echo;

    -- The microSD interface on the connector.
    g_microsd : if HAS_MICROSD generate
        card : entity work.microsd1500
            generic map (IMAGES => IMAGES)
            port map (
                clk => clk, RESET => por, PHI_OS => mod_pos,
                AD => mod_ad, DI => mod_do, DO => dsd, DOE => oesd,
                ME1 => mod_me1, RW => mod_rw, DME0 => mod_dme0, PV => mod_pv, PU => mod_pu,
                INT_O => open,
                sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso);
    end generate g_microsd;
    g_no_microsd : if not HAS_MICROSD generate
        dsd <= (others => '0'); oesd <= '0';
        sd_clk <= '0'; sd_cs_n <= '1'; sd_mosi <= '1';
    end generate g_no_microsd;

    -- The IWS video interface on the connector.
    g_iws : if IWS_ON generate
        card : entity work.iws_video
            generic map (H_BACK => IWS_H_BACK, BLINK_BIT => IWS_BLINK)
            port map (
                clk => clk, RESET => por, PHI_OS => mod_pos,
                AD => mod_ad, DI => mod_do, DO => diws, DOE => oeiws,
                ME1 => mod_me1, RW => mod_rw, DME0 => mod_dme0, PV => mod_pv,
                vclk => iws_vclk, vrst => iws_vrst, v_cell => iws_cell, v_text => iws_text, v_color => iws_color,
                v_graph => iws_graph, v_font_a => iws_font_a, v_font_d => iws_font_d,
                v_user_a => iws_user_a, v_user_d => iws_user_d,
                mode => iws_mode, v_ma => iws_ma, v_ra => iws_ra, v_dot => iws_dot, v_de => iws_de,
                v_cursor => iws_cursor, v_hs => iws_hs, v_vs => iws_vs, v_hde => iws_hde, v_frame => iws_frame,
                crtc_r1 => iws_r1, crtc_r10 => iws_r10, crtc_cursor => iws_cur_a);
    end generate g_iws;
    g_no_iws : if not IWS_ON generate
        diws <= (others => '0'); oeiws <= '0';
        iws_text <= (others => '0'); iws_color <= (others => '0'); iws_graph <= (others => '0');
        iws_font_d <= (others => '0'); iws_user_d <= (others => '0');
        iws_mode <= (others => '0'); iws_ma <= (others => '0'); iws_ra <= (others => '0'); iws_dot <= (others => '0');
        iws_de <= '0'; iws_cursor <= '0'; iws_hs <= '0'; iws_vs <= '0'; iws_hde <= '0'; iws_frame <= '0';
        iws_r1 <= (others => '0'); iws_r10 <= (others => '0'); iws_cur_a <= (others => '0');
    end generate g_no_iws;

    -- CE-150 on the connector.
    g_ce150 : if CE150_ON generate
        signal xp, yp : signed(15 downto 0);
        signal home_s : std_logic;
    begin
        pr : entity work.CE150
            port map (
                clk => clk, RESET => por, PHI_OS => mod_pos,
                AD => mod_ad, DI => mod_do, DO => d150, DOE => oe150,
                ME1 => mod_me1, RW => mod_rw, DME0 => mod_dme0, PV => mod_pv,
                INT_I => ce_int, INT_O => int150,
                FEED_KEY => feed_key, PRINT_SW => print_sw, LOWBAT => lowbat,
                PA_PIN => pa150, PB_PIN => open, PC_PIN => open,
                X_POS => xp, Y_POS => yp, X_STEP => px_step, X_DIR => px_dir,
                Y_STEP => py_step, Y_DIR => py_dir, PEN => pen, COLOR => pcolor, HOME => home_s);
        plt : if PLTLOG generate
        begin
            process
                variable l : line;
            begin
                loop
                    wait on cmt_out, pa150;
                    write(l, string'("CMT: ")); write(l, now / 1 us); write(l, string'(" ")); write(l, cmt_out);
                    write(l, string'(" ")); write(l, to_integer(unsigned(pa150)));
                    writeline(output, l);
                end loop;
            end process;
            process
                variable l : line;
            begin
                loop
                    wait on xp, yp, pen, pcolor, home_s;
                    write(l, string'("PLT: ")); write(l, now / 1 us);
                    write(l, string'(" ")); write(l, to_integer(xp)); write(l, string'(" ")); write(l, to_integer(yp));
                    write(l, string'(" ")); write(l, home_s); write(l, string'(" ")); write(l, pen);
                    write(l, string'(" ")); write(l, to_integer(unsigned(pcolor)));
                    writeline(output, l);
                end loop;
            end process;
        end generate;
        tp : entity work.CE150_cmt
            port map (clk => clk, RESET => por, PHI_OS => mod_pos, CMT_OUT => cmt_out, CMT_IN => cmt_in_s,
                      PA => pa150, TXB_DATA => tape_txd, TXB_VALID => tape_txv,
                      RXB_DATA => tape_rxd, RXB_VALID => tape_rxv, RELAY => relay, FILL => fill);
        lk : entity work.CE150_link
            generic map (FLUSH_CLKS => CLK_HZ / 100)
            port map (
                clk => clk, RESET => por, X_STEP => px_step, X_DIR => px_dir,
                Y_STEP => py_step, Y_DIR => py_dir, PEN => pen, COLOR => pcolor,
                TX_DATA => c2_tx_data, TX_VALID => c2_tx_valid, TX_READY => c2_tx_ready,
                RX_DATA => c2_rx_data, RX_VALID => c2_rx_valid, RX_READY => c2_rx_ready,
                FEED_KEY => feed_key, PRINT_SW => print_sw, LOWBAT => lowbat,
                TAPE_TX_DATA => tape_txd, TAPE_TX_VALID => tape_txv,
                TAPE_RX_DATA => tape_rxd, TAPE_RX_VALID => tape_rxv, RELAY => relay, FILL => fill);
    end generate g_ce150;
    g_no_ce150 : if not CE150_ON generate
        d150 <= (others => '0'); oe150 <= '0'; int150 <= '0'; cmt_in_s <= '1';
        c2_tx_data <= c2_rx_data; c2_tx_valid <= c2_rx_valid; c2_rx_ready <= c2_tx_ready;
    end generate g_no_ce150;
end architecture;
