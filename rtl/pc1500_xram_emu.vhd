-- SPDX-License-Identifier: GPL-3.0-or-later
-- pc1500_emu with the extended RAM of the Sail emulator (XRAM=1, "make run XRAM=1"): the same
-- PC-1500 board plus pc1500_xram (pc1500/devices/pc1500_xram) on the module connector. The RAM is
-- in ME0 at 0000H-3FFFH, 4800H-6FFFH and 8000H-BFFFH, 42 KB. forthsh needs it (make sail).
-- Same ports as pc1500_emu, so nano_top can use either one. This is a development device and not
-- a real module.
--
-- The rest is the text of pc1500_emu.vhd:
--
--   keys        key bits of the bridge (col*11 + row). kvm_keymatrix turns them into the IN port
--               from the PA strobes of the LH5810. Column 0, row 8 is ON/BREAK (LH5810 PB7).
--   rst         ALL RESET (CTRL bit 0, power-on reset, button). BFI is held high during it, as
--               the power-on pulse of sdl/tb_pc1500_sdl.vhd.
--   disp_addr   offset in the display RAM of the Sail layout (00-4F: 7600H, 50-9F: 7700H)
--   disp_data   the byte. It is read from the RAM of the four SC882G drivers, one clock later.
--   console     echo. There is no CE-158 here: its ROM is at 8000H-9FFFH, where the extended RAM is
--   aux         loopback
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity pc1500_xram_emu is
    generic (
        CLK_HZ      : positive := 27000000;
        POS_HZ      : positive := 1300000;     -- pOS rate of the real PC-1500: about 1.3 MHz
        XRAM_INIT   : string   := ""            -- preload file of the extended RAM (see pc1500_xram.vhd)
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
        c2_tx_ready : in  std_logic;
        -- debug taps of the board (to nano_dbg)
        dbg_pos     : out std_logic;
        dbg_ad      : out std_logic_vector(15 downto 0);
        dbg_rw      : out std_logic;
        dbg_do      : out std_logic_vector(7 downto 0);
        dbg_fl      : out std_logic_vector(2 downto 0)    -- DISP, PU, PV
    );
end entity;

architecture rtl of pc1500_xram_emu is
    -- clk cycles per pOS period: an even number, at least 4
    function cpp return positive is
        variable n : natural := (CLK_HZ + POS_HZ / 2) / POS_HZ;
    begin
        n := (n / 2) * 2;
        if n < 4 then n := 4; end if;
        return n;
    end function;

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

    -- module connector
    signal mod_y0, mod_y2, mod_od, mod_dme0, mod_rw : std_logic;
    signal mod_ad  : std_logic_vector(15 downto 0);
    signal mod_do, mod_di : std_logic_vector(7 downto 0);
    signal mod_die : std_logic;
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
    -- PB3 is 1 (export model). PB4 is tied to GND on the PC-1500 (service manual).
    pb_i <= (pb_o and pb_oe) or ((on_key & "1101111") and not pb_oe);

    board : entity work.PC1500_core
        generic map (CLK_PER_POS => cpp, REG_READ => true, REG_DIN => true)
        port map (
            RESETn => resetn, SYSCLK => clk, XTAL32K => xtal,
            VA => '0', VB => '0', VM => '0', VDIS => '0',
            BFI => rst, BRQ => '0', MI => '0', HINn => '0', IRQ => '0',
            W0 => '0', W1 => '0', CMT_IN => '1',
            KEY_IN => key_in,
            PA_I => pa_i, PA_O => pa_o, PA_OE => pa_oe,
            PB_I => pb_i, PB_O => pb_o, PB_OE => pb_oe,
            PC => pc, CMT_OUT => open, BUZZER => open,
            MOD_Y0 => mod_y0, MOD_Y2 => mod_y2, MOD_OD => mod_od, MOD_ME1 => open,
            MOD_DME0 => mod_dme0, MOD_DME1 => open, MOD_PU => dbg_fl(1), MOD_PV => dbg_fl(0), DISP_ON => dbg_fl(2),
            MOD_POS => dbg_pos, MOD_AD => mod_ad, MOD_RW => mod_rw, MOD_DO => mod_do,
            MOD_DI => mod_di, MOD_DIE => mod_die,
            DISP_A => disp_addr, DISP_D => ddata);

    -- Extended RAM. REG_READ matches the board RAM: the read is registered and the arrays map to
    -- block RAM. The write data is the board data bus (MOD_DO), as for any module.
    dbg_ad <= mod_ad;
    dbg_rw <= mod_rw;
    dbg_do <= mod_do;

    xram : entity work.pc1500_xram
        generic map (REG_READ => true, INIT_FILE => XRAM_INIT, S0_SHADOW => XRAM_INIT'length > 0)
        port map (clk => clk, Y0 => mod_y0, Y2 => mod_y2, DME0 => mod_dme0, ODn => mod_od,
                  RWn => mod_rw, AD => mod_ad, DI => mod_do, DO => mod_di, DOE => mod_die);

    process (clk) begin
        if rising_edge(clk) then disp_data <= ddata; end if;
    end process;

    -- loopbacks
    c1_tx_data <= c1_rx_data; c1_tx_valid <= c1_rx_valid; c1_rx_ready <= c1_tx_ready;
    c2_tx_data <= c2_rx_data; c2_tx_valid <= c2_rx_valid; c2_rx_ready <= c2_tx_ready;
end architecture;
