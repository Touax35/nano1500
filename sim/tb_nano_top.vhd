-- SPDX-License-Identifier: GPL-3.0-or-later
-- nano_top over its UART at the real rate (27 MHz, 115200 baud), with the PC-1500 board but
-- without the CE-158 and the CE-150, so that console and aux are loopbacks. Checks what the top
-- level adds to the bridge: the sideband scratch RAM, the LEDs, and the connection of the board.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.uart_host_pkg.all;

entity tb_nano_top is
    generic (
        CLK_HZ : positive := 27000000;
        BAUD   : positive := 115200;
        DBG    : boolean  := true
    );
end entity;

architecture sim of tb_nano_top is
    constant BIT_T : time := integer(1.0e12 / real(BAUD)) * 1 ps;
    constant TCLK  : time := integer(1.0e12 / real(CLK_HZ)) * 1 ps;
    signal clk     : std_logic := '0';
    signal host_tx : std_logic := '1';
    signal fpga_tx : std_logic;
    signal led     : std_logic_vector(5 downto 0);
    signal cap_d   : byte_t;
    signal cap_v, cap_fe : std_logic;
    shared variable rx_log : rx_log_t;
begin
    clk <= not clk after TCLK / 2;

    dut : entity work.nano_top
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD, CE158 => false, CE150 => false, DBG => DBG)
        port map (clk => clk, btn_rst => '0', uart_rx => host_tx, uart_tx => fpga_tx, led => led,
                  sd_clk => open, sd_cs_n => open, sd_mosi => open, sd_miso => '1');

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
        check(led(0) = '0', "top: link LED on after a request");

        req_begin(2, hp, hl); op_hdr(WR, x"0100", 1, hp, hl); op_byte(x"30", hp, hl); op_hdr(RD, x"1000", 12, hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rcrc_ok and rl = 14 and rp(1) = x"00", "top: key write + display read of the board");
        check(led(1) = '0', "top: key LED on while a key is held");

        req_begin(3, hp, hl); op_hdr(WS, x"0020", 1, hp, hl); op_byte(x"41", hp, hl); op_hdr(WS, x"0028", 1, hp, hl); op_byte(x"5A", hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rp(2) = x"01" and rp(3) = x"01", "top: console and aux bytes accepted");
        wait for 10 ms;
        req_begin(4, hp, hl); op_hdr(RS, x"0020", 4, hp, hl); op_hdr(RS, x"0028", 4, hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rp(2) = x"01" and rp(3) = x"41", "top: console loops back without the CE-158");
        check(rp(4) = x"01" and rp(5) = x"5A", "top: aux loops back without the CE-150");

        -- sideband scratch RAM
        req_begin(5, hp, hl); op_hdr(WR, x"8010", 2, hp, hl); op_byte(x"C3", hp, hl); op_byte(x"3C", hp, hl); op_hdr(RD, x"8010", 2, hp, hl);
        transact(BIT_T, host_tx, hp, hl, qr, rp, rl, rcrc_ok, rx_log);
        check(rp(1) = x"00" and rp(2) = x"C3" and rp(3) = x"3C", "top: sideband scratch RAM read back");

        report integer'image(errors) & " error(s)";
        if errors = 0 then report "PASS"; finish;
        else report "FAIL"; finish(1);
        end if;
    end process;

    watchdog : process begin
        wait for 20 sec; report "TIMEOUT"; report "FAIL"; finish(1);
    end process;
end architecture;
