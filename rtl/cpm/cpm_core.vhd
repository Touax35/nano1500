-- SPDX-License-Identifier: GPL-3.0-or-later
-- cpm_core: the CP/M-5801 machine of the Tang Nano 20K. Description: nano1500/doc/cpm.md.
-- It starts from cpm5801/machine/rtl/cpm5801_core.vhd, with 64 KB of RAM, the disk hardware of
-- microsd1500 and console registers in place of the serial lines.
--
--   ME0  0000-FFFF  RAM
--        F800-FFFF  boot ROM for reads while PV = 0 (the reset value). Writes go to the RAM.
--   ME1  9000-97FF  LH5810 + sd_spi_port (the disk, microsd1500 without its ROM)
--        9800-9FFF  2 KB of RAM of the disk interface
--        F000       read CON_STAT: bit 0 a byte is ready, bit 1 the console can print
--        F001       read CON_DATA: the byte, which is then gone. Write: print the byte.
--        F002       written bytes are lost (LST)
--        F003       reads 1A (RDR), written bytes are lost (PUN)
--        F004-F00F  LH5810 of the PC-1500 keyboard: PA drives the columns, ON on PB7
--   With IWS, the IWS Video Interface (pc1500/devices/iws) without its ROM:
--        5000-7FFF  character, color, graphics and video RAM, CRT controller
--        D400-D4FF  mode register
--        Its display side goes outside, through the v_* ports.
--
-- The keyboard matrix drives the CPU IN port, as in rtl/pc1500_emu.vhd.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity cpm_core is
    generic (
        CLK_PER_POS : positive := 8;                  -- clk periods per pOS period (LH5801)
        IMAGES      : boolean  := true;               -- the disks are files of a FAT32 card (sd_image_port)
        IWS         : boolean  := true;               -- the IWS Video Interface is on the bus
        IWS_H_BACK  : positive := 250;                -- HDMI timing, for the PLL of iws_hdmi
        IWS_BLINK   : natural range 0 to 3 := 2       -- see MC6845
    );
    port (
        clk          : in  std_logic;
        rst          : in  std_logic;                 -- '1' = reset
        -- PC-1500 keyboard: the key bits of kvm_bridge
        keys         : in  std_logic_vector(87 downto 0);
        -- console
        con_rx_data  : in  std_logic_vector(7 downto 0);
        con_rx_valid : in  std_logic;
        con_rx_ready : out std_logic;                 -- one clk: the byte is taken
        con_tx_data  : out std_logic_vector(7 downto 0);
        con_tx_wr    : out std_logic;                 -- one clk
        con_tx_ready : in  std_logic;
        -- microSD card in SPI mode
        sd_clk       : out std_logic;
        sd_cs_n      : out std_logic;
        sd_mosi      : out std_logic;
        sd_miso      : in  std_logic;
        -- display side of the IWS card (see iws_video)
        vclk         : in  std_logic := '0';
        vrst         : in  std_logic := '0';
        v_cell       : in  std_logic_vector(10 downto 0) := (others => '0');
        v_text       : out std_logic_vector(7 downto 0);
        v_color      : out std_logic_vector(7 downto 0);
        v_graph      : out std_logic_vector(7 downto 0);
        v_font_a     : in  std_logic_vector(12 downto 0) := (others => '0');
        v_font_d     : out std_logic_vector(7 downto 0);
        v_user_a     : in  std_logic_vector(11 downto 0) := (others => '0');
        v_user_d     : out std_logic_vector(7 downto 0);
        v_mode       : out std_logic_vector(2 downto 0);
        v_ma         : out std_logic_vector(13 downto 0);
        v_ra         : out std_logic_vector(4 downto 0);
        v_dot        : out std_logic_vector(2 downto 0);
        v_de         : out std_logic;
        v_cursor     : out std_logic;
        v_hs         : out std_logic;
        v_vs         : out std_logic;
        v_hde        : out std_logic;
        v_frame      : out std_logic;
        -- for the testbench and the LEDs
        dbg_pv       : out std_logic;
        dbg_ad       : out std_logic_vector(15 downto 0)
    );
end entity;

architecture rtl of cpm_core is
    signal resetn   : std_logic;
    signal ad       : std_logic_vector(15 downto 0);
    signal me0, me1, rwn, pos, ha, pv : std_logic;
    signal dbus, ext_bus, ext_bus_q, cpu_do, key_in : std_logic_vector(7 downto 0);
    signal cpu_oe, on_key : std_logic;

    type ram_t is array (0 to 65535) of std_logic_vector(7 downto 0);
    signal ram : ram_t
        -- synthesis translate_off
        := (others => (others => '0'))
        -- synthesis translate_on
        ;
    signal ram_do, rom_do, disk_do, kb_do, con_do, iws_do : std_logic_vector(7 downto 0);
    signal rom_sel, ram_oe, ram_we, rom_oe, disk_oe, kb_oe, con_oe, iws_oe : std_logic;

    signal kb_ncs2 : std_logic;
    signal pa_i, pa_o, pa_oe, pb_i, pb_o, pb_oe : std_logic_vector(7 downto 0);

    signal con_sel, rd_data, wr_data : std_logic;
    signal rd_data_q, wr_data_q, had_byte : std_logic := '0';
    signal rx_q, tx_q : std_logic_vector(7 downto 0) := (others => '0');
begin
    resetn <= not rst;

    u_cpu : entity work.LH5801
        generic map (CLK_PER_POS => CLK_PER_POS)
        port map (
            clk => clk, RESETn => resetn, XL => "00",
            pOS => pos, wWAIT => '0', HA => ha,
            AD => ad, ME0 => me0, ME1 => me1,
            D_in => ext_bus_q, D_out => cpu_do, D_oe => cpu_oe,
            INN => key_in, RWn => rwn,
            NMI => '0', MI => '0',
            HINn => ha, H => open,
            VA => '0', VB => '0', VM => '0', VDIS => '0',
            PU => open, PV => pv, DISP => open,
            OPF => open, BAK => open, BRQ => '0', OD => open,
            Pphi => open, BFO => open, BFI => rst);

    dbus <= ext_bus or cpu_do when cpu_oe = '1' else ext_bus;

    -- One register on the data bus to the CPU. It breaks the logic loop of the cpu5801 M1 cycle,
    -- as REG_DIN of PC1500_core: without it the RAM can get a stray write in an FPGA.
    process (clk) begin
        if rising_edge(clk) then ext_bus_q <= ext_bus; end if;
    end process;

    -- Boot ROM and RAM
    rom_sel <= '1' when me0 = '1' and pv = '0' and ad(15 downto 11) = "11111" and rwn = '1' else '0';
    u_rom : entity work.bootrom
        port map (clk => clk, A => ad(10 downto 0), D => rom_do, DOE => rom_oe,
                  nCE => not rom_sel, nOE => not rom_sel);

    ram_we <= me0 and not rwn;
    ram_oe <= me0 and rwn and not rom_sel;
    process (clk) begin
        if rising_edge(clk) then
            if ram_we = '1' then ram(to_integer(unsigned(ad))) <= dbus; end if;
            ram_do <= ram(to_integer(unsigned(ad)));
        end if;
    end process;

    -- Disk
    u_disk : entity work.microsd1500
        generic map (ROM_ON => false, IMAGES => IMAGES)
        port map (
            clk => clk, RESET => rst, PHI_OS => pos,
            AD => ad, DI => dbus, DO => disk_do, DOE => disk_oe,
            ME1 => me1, RW => rwn, DME0 => '0', PV => '0', PU => '0', INT_O => open,
            sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso);

    -- Keyboard: LH5810 at F004-F00F of ME1, and the matrix
    kb_ncs2 <= '0' when ad(15 downto 4) = x"F00" and ad(3 downto 2) /= "00" else '1';
    pa_i <= (pa_o and pa_oe) or not pa_oe;                    -- driven level, else the pull-up
    pb_i <= (pb_o and pb_oe) or ((on_key & "0000000") and not pb_oe);
    u_kb : entity work.LH5810_core
        port map (PHI_OS => pos, RESET => rst,
                  PA_I => pa_i, PA_O => pa_o, PA_OE => pa_oe,
                  PB_I => pb_i, PB_O => pb_o, PB_OE => pb_oe, PC => open,
                  P_PHI => '0', CS0 => '1', CS1 => '1', nCS2 => kb_ncs2,
                  RS => ad(3 downto 0), D_I => dbus, D_O => kb_do, D_OE => kb_oe,
                  RW => rwn, ME0 => me0, ME1 => me1,
                  DME0 => open, DME1 => open, W0 => '0', W1 => '0', WAIT_OUT => open,
                  INT_OUT => open, IRQ => '0',
                  CL0_I => '0', CL0_O => open, CL0_OE => open, SD0 => open,
                  CL1 => '0', SD1 => '1', LC => '0');
    u_matrix : entity work.kvm_keymatrix
        port map (keys => keys, pa_drive => pa_oe, key_in => key_in, on_key => on_key);

    -- Console at F000-F003 of ME1. A read of CON_DATA takes the byte at the end of the bus cycle, a
    -- write is sent at the end of the cycle.
    con_sel <= '1' when me1 = '1' and ad(15 downto 2) = "11110000000000" else '0';
    con_oe  <= con_sel and rwn;
    rd_data <= con_sel and rwn when ad(1 downto 0) = "01" else '0';
    wr_data <= con_sel and not rwn when ad(1 downto 0) = "01" else '0';

    process (clk) begin
        if rising_edge(clk) then
            con_rx_ready <= '0';
            con_tx_wr <= '0';
            rd_data_q <= rd_data;
            wr_data_q <= wr_data;
            -- the byte must not change while the CPU reads it
            if rd_data = '1' and rd_data_q = '0' then
                rx_q <= con_rx_data;
                had_byte <= con_rx_valid;
            end if;
            if rd_data = '0' and rd_data_q = '1' then con_rx_ready <= had_byte; end if;
            if wr_data = '1' then tx_q <= dbus; end if;
            if wr_data = '0' and wr_data_q = '1' then con_tx_wr <= '1'; end if;
        end if;
    end process;
    con_tx_data <= tx_q;

    with ad(1 downto 0) select con_do <=
        "000000" & con_tx_ready & con_rx_valid when "00",
        rx_q                                   when "01",
        x"1A"                                  when "11",
        x"00"                                  when others;

    -- IWS Video Interface. PV and DME0 only select its ROM, which is not there.
    g_iws : if IWS generate
        card : entity work.iws_video
            generic map (H_BACK => IWS_H_BACK, BLINK_BIT => IWS_BLINK, ROM_ON => false, ASCII => true)
            port map (
                clk => clk, RESET => rst, PHI_OS => pos,
                AD => ad, DI => dbus, DO => iws_do, DOE => iws_oe,
                ME1 => me1, RW => rwn, DME0 => '0', PV => '1',
                vclk => vclk, vrst => vrst, v_cell => v_cell, v_text => v_text, v_color => v_color,
                v_graph => v_graph, v_font_a => v_font_a, v_font_d => v_font_d,
                v_user_a => v_user_a, v_user_d => v_user_d,
                v_ma => v_ma, v_ra => v_ra, v_dot => v_dot, v_de => v_de, v_cursor => v_cursor,
                v_hs => v_hs, v_vs => v_vs, v_hde => v_hde, v_frame => v_frame,
                mode => v_mode, crtc_r1 => open, crtc_r10 => open, crtc_cursor => open);
    end generate g_iws;
    g_no_iws : if not IWS generate
        iws_do <= (others => '0'); iws_oe <= '0';
        v_text <= (others => '0'); v_color <= (others => '0'); v_graph <= (others => '0');
        v_font_d <= (others => '0'); v_user_d <= (others => '0'); v_mode <= (others => '0');
        v_ma <= (others => '0'); v_ra <= (others => '0'); v_dot <= (others => '0');
        v_de <= '0'; v_cursor <= '0'; v_hs <= '0'; v_vs <= '0'; v_hde <= '0'; v_frame <= '0';
    end generate g_no_iws;

    bus_mux : process (all)
        function gate(d : std_logic_vector; en : std_logic) return std_logic_vector is
        begin
            if en = '1' then return d; else return (d'range => '0'); end if;
        end function;
    begin
        ext_bus <= gate(rom_do, rom_oe) or gate(ram_do, ram_oe) or gate(disk_do, disk_oe)
                   or gate(kb_do, kb_oe) or gate(con_do, con_oe)
                   or gate(iws_do, iws_oe);
    end process;

    dbg_pv <= pv;
    dbg_ad <= ad;
end architecture;
