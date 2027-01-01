-- SPDX-License-Identifier: GPL-3.0-or-later
-- Boots CP/M on cpm_core from the SD card model and types commands. tools/test_cpm.sh makes the card
-- image, runs it and checks the card afterwards. The console output goes to the file CON_LOG.
--   boot -> A>                       the boot ROM, the SD reads, SPV, the BIOS, the CCP
--   TYPE HELLO.TXT, on the serial line
--   DIR, on the PC-1500 keyboard matrix
--   SAVE 1 T.COM, on the serial line: a write to the card
--   TYPE HELLO.TXT again, after the write
-- Every byte of the console goes to CON_RAW, as a number. With IWS, one frame of the picture goes to
-- SCREEN at the end, one character a pixel. tools/cpm_screen.py compares the two.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use std.env.all;

entity tb_cpm is
    generic (
        IMAGE   : string := "card.hex";
        DUMP    : string := "dump.hex";
        CON_LOG : string := "console.log";
        CON_RAW : string := "console.raw";
        SCREEN  : string := "screen.txt";
        IWS     : boolean := true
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
    -- the picture. vclk only runs at the end, to save time
    signal vclk, vgo, vdone : std_logic := '0';
    signal v_cell   : std_logic_vector(10 downto 0);
    signal v_text, v_color, v_graph, v_font_d, v_user_d : std_logic_vector(7 downto 0);
    signal v_font_a : std_logic_vector(12 downto 0);
    signal v_user_a : std_logic_vector(11 downto 0);
    signal v_mode, v_dot : std_logic_vector(2 downto 0);
    signal v_ma     : std_logic_vector(13 downto 0);
    signal v_ra     : std_logic_vector(4 downto 0);
    signal v_de, v_cursor, v_hs, v_vs, v_hde, v_frame, hs, vs, de : std_logic;
    signal rgb      : std_logic_vector(23 downto 0);
begin
    clk <= not clk after TCLK / 2;

    dut : entity work.cpm_core
        generic map (CLK_PER_POS => 4, IWS => IWS)
        port map (clk => clk, rst => rst, keys => keys,
                  con_rx_data => rx_d, con_rx_valid => rx_v, con_rx_ready => rx_r,
                  con_tx_data => tx_d, con_tx_wr => tx_wr, con_tx_ready => '1',
                  sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso,
                  vclk => vclk, v_cell => v_cell, v_text => v_text, v_color => v_color, v_graph => v_graph,
                  v_font_a => v_font_a, v_font_d => v_font_d, v_user_a => v_user_a, v_user_d => v_user_d,
                  v_mode => v_mode, v_ma => v_ma, v_ra => v_ra, v_dot => v_dot, v_de => v_de, v_cursor => v_cursor,
                  v_hs => v_hs, v_vs => v_vs, v_hde => v_hde, v_frame => v_frame,
                  dbg_pv => pv, dbg_ad => open);

    g_iws : if IWS generate
        vclk <= not vclk after 500 ps when vgo = '1' else '0';
        display : entity work.iws_display
            port map (clk => vclk, v_cell => v_cell, v_text => v_text, v_color => v_color, v_graph => v_graph,
                      v_font_a => v_font_a, v_font_d => v_font_d, v_user_a => v_user_a, v_user_d => v_user_d,
                      mode => v_mode, v_ma => v_ma, v_ra => v_ra, v_dot => v_dot, v_de => v_de, v_cursor => v_cursor,
                      v_hs => v_hs, v_vs => v_vs, v_hde => v_hde, v_frame => v_frame,
                      rgb => rgb, hs => hs, vs => vs, de => de);
        picture : process
            file f : text open write_mode is SCREEN;
            variable l : line;
            variable n : natural := 0;
        begin
            -- the registers are taken at a vertical blanking: show the frame after it
            wait until rising_edge(vclk) and v_frame = '1';
            while n < 1280 * 720 loop
                wait until rising_edge(vclk);
                if de = '1' then
                    if rgb = x"000000" then write(l, '.'); else write(l, '#'); end if;
                    n := n + 1;
                    if n mod 1280 = 0 then writeline(f, l); end if;
                end if;
            end loop;
            vdone <= '1';
            wait;
        end process;
    end generate g_iws;
    g_term : if not IWS generate
        vdone <= '1';
        v_cell <= (others => '0'); v_font_a <= (others => '0'); v_user_a <= (others => '0');
    end generate g_term;

    sd_miso <= 'H';
    card : entity work.sd_card_model
        generic map (SECTORS => 2048, IMAGE => IMAGE, DUMP => DUMP)
        port map (cs_n => sd_cs_n, sclk => sd_clk, mosi => sd_mosi, miso => sd_miso, dump_req => dump_req);

    console : process (clk)
        file f : text open write_mode is CON_LOG;
        file r : text open write_mode is CON_RAW;
        variable l, lr : line;
        variable c : character;
    begin
        if rising_edge(clk) and tx_wr = '1' then
            c := character'val(to_integer(unsigned(tx_d)));
            tail <= tail(2 to 64) & c;
            nchar <= nchar + 1;
            write(lr, character'pos(c));
            writeline(r, lr);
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
        wait for 1 ms;                                       -- the last character reaches the screen
        vgo <= '1';
        if vdone /= '1' then wait until vdone = '1' for 20 ms; end if;
        assert vdone = '1' report "FAILED: no picture" severity error;
        report "PASS";
        finish;
    end process;
end architecture;
