-- SPDX-License-Identifier: GPL-3.0-or-later
-- Boots CP/M on cpm_core from the SD card model and types commands. tools/test_cpm.sh makes the card
-- image, runs it and checks the card afterwards. The console output goes to the file CON_LOG.
--   boot -> A>                       the boot ROM, the SD reads, SPV, the BIOS, the CCP
--   TYPE HELLO.TXT, on the serial line
--   DIR, on the PC-1500 keyboard matrix
--   SAVE 1 T.COM, on the serial line: a write to the card
--   TYPE HELLO.TXT again, after the write
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity tb_cpm is
    generic (
        IMAGE   : string := "card.hex";
        DUMP    : string := "dump.hex";
        CON_LOG : string := "console.log"
    );
end entity;

architecture sim of tb_cpm is
    constant TCLK : time := 1 sec / 27000000;
    signal clk  : std_logic := '0';
    signal rst  : std_logic := '1';
    signal keys : std_logic_vector(87 downto 0) := (others => '0');
    signal rx_d : std_logic_vector(7 downto 0) := (others => '0');
    signal tx_d : std_logic_vector(7 downto 0);
    signal rx_v, dump_req : std_logic := '0';
    signal rx_r, tx_wr, pv : std_logic;
    signal sd_clk, sd_cs_n, sd_mosi, sd_miso : std_logic;
    signal tail : string(1 to 64) := (others => ' ');    -- the last characters printed
    signal nchar : natural := 0;
begin
    clk <= not clk after TCLK / 2;

    dut : entity work.cpm_core
        generic map (CLK_PER_POS => 4)
        port map (clk => clk, rst => rst, keys => keys,
                  con_rx_data => rx_d, con_rx_valid => rx_v, con_rx_ready => rx_r,
                  con_tx_data => tx_d, con_tx_wr => tx_wr, con_tx_ready => '1',
                  sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso,
                  dbg_pv => pv, dbg_ad => open);

    sd_miso <= 'H';
    card : entity work.sd_card_model
        generic map (SECTORS => 256, IMAGE => IMAGE, DUMP => DUMP)
        port map (cs_n => sd_cs_n, sclk => sd_clk, mosi => sd_mosi, miso => sd_miso, dump_req => dump_req);

    console : process (clk)
        file f : text open write_mode is CON_LOG;
        variable l : line;
        variable c : character;
    begin
        if rising_edge(clk) and tx_wr = '1' then
            c := character'val(to_integer(unsigned(tx_d)));
            tail <= tail(2 to 64) & c;
            nchar <= nchar + 1;
            if c = LF then
                writeline(f, l);
                flush(f);
            elsif c /= CR then
                write(l, c);
            end if;
            if c = '>' then
                writeline(f, l);
                flush(f);
            end if;
        end if;
    end process;

    test : process
        -- wait until the last characters printed are s, after character number "from"
        procedure expect(s : string; from : natural; limit : time := 2 sec) is
            variable t0 : time := now;
        begin
            loop
                if nchar >= from + s'length and tail(65 - s'length to 64) = s then
                    report "seen: " & s;
                    return;
                end if;
                assert now - t0 < limit report "FAILED: no '" & s & "' on the console" severity failure;
                wait on nchar for 1 ms;
            end loop;
        end procedure;

        procedure serial(s : string) is
        begin
            for i in s'range loop
                rx_d <= std_logic_vector(to_unsigned(character'pos(s(i)), 8));
                rx_v <= '1';
                wait until rx_r = '1' for 1 sec;
                assert rx_r = '1' report "FAILED: the serial key was not read" severity failure;
                rx_v <= '0';
                wait for 200 us;
            end loop;
        end procedure;

        procedure tap(col, row : natural) is
        begin
            keys(col * 11 + row) <= '1';
            wait for 4 ms;
            keys(col * 11 + row) <= '0';
            wait for 4 ms;
        end procedure;

        variable mark : natural;
    begin
        wait for 20 us;
        rst <= '0';
        expect("A>", 0, 5 sec);

        mark := nchar;
        serial("TYPE HELLO.TXT" & CR);
        expect("A>", mark + 4);

        -- DIR on the PC-1500 keyboard: D, I, R, ENTER
        mark := nchar;
        tap(4, 3); tap(3, 5); tap(5, 5); tap(3, 7);
        expect("A>", mark + 4);

        mark := nchar;
        serial("SAVE 1 T.COM" & CR);
        expect("A>", mark + 4);

        mark := nchar;
        serial("TYPE HELLO.TXT" & CR);
        expect("A>", mark + 4);

        assert pv = '1' report "FAILED: PV is not 1" severity error;
        dump_req <= '1';
        wait for 1 us;
        report "PASS";
        finish;
    end process;
end architecture;
