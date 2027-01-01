-- SPDX-License-Identifier: GPL-3.0-or-later
-- The bridge and emu_stub at the real rate: 27 MHz clock, 115200 baud. Reads the ID, lights a key
-- on the stub display, and checks the console echo of the stub. sim/tb_nano_top.vhd checks the
-- top level of the board.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.uart_host_pkg.all;

entity tb_bridge_uart is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        BLOCK_RAM : boolean := false
    );
end entity;

architecture sim of tb_bridge_uart is
    constant BIT_T : time := integer(1.0e12 / real(BAUD)) * 1 ps;
    constant TCLK  : time := integer(1.0e12 / real(CLK_HZ)) * 1 ps;
    signal clk     : std_logic := '0';
    signal rst     : std_logic := '1';
    signal host_tx : std_logic := '1';
    signal fpga_tx : std_logic;
    -- bridge <-> stub
    signal keys      : std_logic_vector(87 downto 0);
    signal disp_addr, disp_data : byte_t;
    signal c1o_d, c1i_d, c2o_d, c2i_d : byte_t;
    signal c1o_v, c1o_r, c1i_v, c1i_r, c2o_v, c2o_r, c2i_v, c2i_r : std_logic;
    signal emu_reset, emu_rst : std_logic;
    signal sb_re     : std_logic;
    signal sb_rdata  : byte_t := x"00";
    signal cap_d   : byte_t;
    signal cap_v, cap_fe, cap_rst : std_logic;
    shared variable rx_log : rx_log_t;
begin
    clk <= not clk after TCLK / 2;
    cap_rst <= '0';

    rst <= '0' after 20 * TCLK;
    emu_rst <= rst or emu_reset;
    dut : entity work.kvm_bridge
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD, BLOCK_RAM => BLOCK_RAM)
        port map (
            clk => clk, rst => rst, uart_rx => host_tx, uart_tx => fpga_tx,
            keys => keys, disp_addr => disp_addr, disp_data => disp_data,
            c1_out_data => c1o_d, c1_out_valid => c1o_v, c1_out_ready => c1o_r,
            c1_in_data  => c1i_d, c1_in_valid  => c1i_v, c1_in_ready  => c1i_r,
            c2_out_data => c2o_d, c2_out_valid => c2o_v, c2_out_ready => c2o_r,
            c2_in_data  => c2i_d, c2_in_valid  => c2i_v, c2_in_ready  => c2i_r,
            sb_addr => open, sb_wdata => open, sb_we => open, sb_re => sb_re,
            sb_rdata => sb_rdata, sb_ok_w => '1', sb_ok_r => '1',
            emu_reset => emu_reset, c1_baud => open, link_up => open);
    stub : entity work.emu_stub
        generic map (CLK_HZ => CLK_HZ)
        port map (
            clk => clk, rst => emu_rst, keys => keys,
            disp_addr => disp_addr, disp_data => disp_data,
            c1_rx_data => c1o_d, c1_rx_valid => c1o_v, c1_rx_ready => c1o_r,
            c1_tx_data => c1i_d, c1_tx_valid => c1i_v, c1_tx_ready => c1i_r,
            c2_rx_data => c2o_d, c2_rx_valid => c2o_v, c2_rx_ready => c2o_r,
            c2_tx_data => c2i_d, c2_tx_valid => c2i_v, c2_tx_ready => c2i_r);

    cap : entity work.uart_rx generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
        port map (clk => clk, rst => '0', rx => fpga_tx, data => cap_d, valid => cap_v, ferr => cap_fe);
    process (clk) begin
        if rising_edge(clk) and cap_v = '1' then rx_log.put(cap_d); end if;
    end process;

    test : process
        variable errors, qr : natural := 0;
        variable hp, rp : buf_t;
        variable hl, rl : natural;
        variable rcrc_ok : boolean;

        procedure check(cond : boolean; msg : string) is
        begin
            if not cond then errors := errors + 1; report "FAIL: " & msg;
            else report "ok:   " & msg; end if;
        end procedure;
    begin
        wait for 100 us;

        -- ID
        req_begin(1, hp, hl); op_hdr(RD, x"0000", 4, hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rcrc_ok and rl = 6, "top: ID reply type/len/CRC");
        check(rp(2) = x"4B" and rp(3) = x"56" and rp(4) = x"15" and rp(5) = x"02", "top: ID reads KV 15 02");

        -- KEY_GAP_MS default: a tap must last longer than 24 ROM key scans
        req_begin(6, hp, hl); op_hdr(RD, x"000C", 1, hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rp(2) = x"19", "top: KEY_GAP_MS defaults to 25 ms");

        -- keys col0 row5 and col0 row4 (SHIFT) pressed. The stub display, in the display RAM
        -- layout of the Sail emulator: the bar is column 0 (rows 0..6: byte 0 = 0x0F, byte 1 = 0x07),
        -- the keys are columns 4 (SHIFT) and 5, rows 1..6 (bytes 8, 10 = 0x0E, bytes 9, 11 = 0x07),
        -- and offset 0x4E has the SHIFT annunciator (bit 1).
        req_begin(2, hp, hl); op_hdr(WR, x"0100", 1, hp, hl); op_byte(x"30", hp, hl); op_hdr(RD, x"1000", 12, hp, hl); op_hdr(RD, x"104E", 2, hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rcrc_ok and rl = 16 and rp(1) = x"00", "top: key write + display read reply");
        check(rp(2) = x"0F" and rp(3) = x"07" and rp(4) = x"00" and rp(9) = x"00" and
              rp(10) = x"0E" and rp(11) = x"07" and rp(12) = x"0E" and rp(13) = x"07",
              "top: display shows the bar at column 0 and the lit keys at columns 4 and 5");
        check(rp(14) = x"02" and rp(15) = x"00", "top: SHIFT annunciator (offset 0x4E, bit 1) is lit by the SHIFT key");

        -- console echo (paced at 2400 baud, so wait for the byte to come back)
        req_begin(3, hp, hl); op_hdr(WS, x"0020", 1, hp, hl); op_byte(x"41", hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rp(2) = x"01", "top: console byte accepted");
        wait for 10 ms;
        req_begin(4, hp, hl); op_hdr(RD, x"0022", 1, hp, hl); op_hdr(RS, x"0020", 4, hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rp(2) = x"01" and rp(3) = x"01" and rp(4) = x"41", "top: stub echoes the console byte");

        report integer'image(errors) & " error(s)";
        if errors = 0 then report "PASS"; finish;
        else report "FAIL"; finish(1);
        end if;
    end process;

    watchdog : process begin
        wait for 20 sec; report "TIMEOUT"; report "FAIL"; finish(1);
    end process;
end architecture;
