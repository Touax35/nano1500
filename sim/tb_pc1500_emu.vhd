-- SPDX-License-Identifier: GPL-3.0-or-later
-- Runs pc1500_emu (the PC-1500 board behind the KVM1500 bridge ports). It resets the board,
-- runs the ROM for RUN_MS of simulated time, optionally taps keys, and prints the display RAM
-- as "DISP: <160 hex bytes>" after each step. tools/test.sh decodes the lines.
--   -gRUN_MS=N    simulated milliseconds before the first picture
--   -gSER_IN=HEX  bytes that the host sends to the CE-158 (hex digits), after tap SER_AT (0 = first)
--   -gGAPS=DIGITS one digit a tap: extra time after the tap, in units of 500 ms
--                 Each byte from the CE-158 prints "SER: <hex>".
--   -gTAPS=...    keys to tap, as "col row" pairs of one digit each, e.g. "04" = column 0, row 4.
--                 After each tap the testbench runs TAP_MS and prints a picture.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

entity tb_pc1500_emu is
    generic (
        CLK_HZ  : positive := 27000000;
        RUN_MS  : natural  := 100;
        SKIP    : natural  := 0;       -- first trace sample, in pOS periods
        TAP_MS  : natural  := 40;
        LONG_FROM : natural := 1000;   -- taps from this index (0 = first) hold the key LONG_MS instead of TAP_MS
        LONG_MS : natural  := 40;
        TAPS    : string   := "";
        XRAM_INIT : string := "";
        SER_IN  : string   := "";
        SER_AT  : natural  := 0;
        GAPS    : string   := "";
        TAPE_PRE  : string  := "";      -- bytes of a tape (hex digits) that are on the tape from the start: CLOAD can read them at once
        TAPE_LOOP : boolean := false;  -- the host plays back the bytes that CSAVE recorded (CLOAD reads them)
        FEED_MS : natural  := 0;       -- with FEED_MS > 0: the host presses the paper feed key of the CE-150 (byte A1) at FEED_MS and releases it (A0) FEED_LEN ms later
        FEED_LEN : natural := 100;
        PLTLOG  : boolean  := false;   -- log the plotter of the CE-150 as "PLT: us x y home pen color" on each change
        WRLOG   : boolean  := false;   -- log every CPU write in WR_LO to WR_HI as "WR: us addr data"
        BUS_T0  : natural  := 0;       -- with BUS_T1 > 0: log every bus cycle from BUS_T0 to BUS_T1 microseconds as "BUS: us rw addr data"
        BUS_T1  : natural  := 0;
        WR_LO   : natural  := 16#7000#;
        WR_HI   : natural  := 16#77FF#;
        CE155   : boolean  := true;    -- the CE-155 on the board (without XRAM)
        CE150   : boolean  := true;    -- the CE-150 on the board (without XRAM)
        MICROSD : boolean  := true;    -- the microSD interface (without XRAM)
        CARD    : string   := "";      -- sectors of the microSD card (pc1500/devices/microsd1500/tb/fatcard.py --hex). "": no card
        CARD_DUMP : string := "";      -- the card after the run, in the same form
        IWS     : boolean  := false;   -- the IWS video interface: each picture also prints its screen as "IWS:" lines
        XRAM    : boolean  := false    -- true: pc1500_xram_emu (extended RAM of Sail XRAM=1)
    );
end entity;

architecture sim of tb_pc1500_emu is
    function hexval(c : character) return natural is
    begin
        if c >= 'a' then return character'pos(c) - 87;
        elsif c >= 'A' then return character'pos(c) - 55;
        else return character'pos(c) - 48; end if;
    end function;
    constant PER : time := 1 sec / CLK_HZ;
    signal clk  : std_logic := '0';
    signal rst  : std_logic := '1';
    signal keys : std_logic_vector(87 downto 0) := (others => '0');
    signal daddr, ddata : std_logic_vector(7 downto 0) := (others => '0');
    signal c1rv, c1rr, c1tv, c1tr, c2rv, c2rr, c2tv, c2tr : std_logic := '0';
    signal c1rd, c1td, c2rd, c2td : std_logic_vector(7 downto 0) := (others => '0');
    signal done : boolean := false;
    signal sd_clk, sd_cs_n, sd_mosi, sd_miso, sd_miso_01 : std_logic;
    signal dump_card : std_logic := '0';
    signal ser_go : boolean := false;
    signal dpos, drw : std_logic;
    signal dad : std_logic_vector(15 downto 0);
    signal ddo : std_logic_vector(7 downto 0);
    signal dfl : std_logic_vector(2 downto 0);
    signal sb_addr : std_logic_vector(14 downto 0) := (others => '0');
    signal sb_rdata : std_logic_vector(7 downto 0);
    signal dbg_sel : std_logic;
    signal vcell : std_logic_vector(10 downto 0) := (others => '0');
    signal vtext, vcolor : std_logic_vector(7 downto 0);
    signal imode : std_logic_vector(2 downto 0);
    signal ir1 : std_logic_vector(7 downto 0);
    signal ir10 : std_logic_vector(6 downto 0);
    signal icursor : std_logic_vector(13 downto 0);
begin
    clk <= not clk after PER / 2 when not done;

    g_std : if not XRAM generate
    dut : entity work.pc1500_emu
        generic map (CLK_HZ => CLK_HZ, CE155_ON => CE155, CE150_ON => CE150, PLTLOG => PLTLOG, MICROSD_ON => MICROSD, IWS_ON => IWS)
        port map (clk => clk, rst => rst, por => rst, keys => keys, disp_addr => daddr, disp_data => ddata,
                  c1_rx_data => c1rd, c1_rx_valid => c1rv, c1_rx_ready => c1rr,
                  c1_tx_data => c1td, c1_tx_valid => c1tv, c1_tx_ready => c1tr,
                  c2_rx_data => c2rd, c2_rx_valid => c2rv, c2_rx_ready => c2rr,
                  c2_tx_data => c2td, c2_tx_valid => c2tv, c2_tx_ready => c2tr,
                  dbg_pos => dpos, dbg_ad => dad, dbg_rw => drw, dbg_do => ddo, dbg_fl => dfl,
                  sd_clk => sd_clk, sd_cs_n => sd_cs_n, sd_mosi => sd_mosi, sd_miso => sd_miso_01,
                  iws_vclk => clk, iws_cell => vcell, iws_text => vtext, iws_color => vcolor,
                  iws_mode => imode, iws_r1 => ir1, iws_r10 => ir10, iws_cur_a => icursor);
    sd_miso    <= 'H';
    sd_miso_01 <= to_x01(sd_miso);
    g_card : if CARD /= "" generate
        u_card : entity work.sd_card_model
            generic map (SECTORS => 1024, IMAGE => CARD, DUMP => CARD_DUMP)
            port map (cs_n => sd_cs_n, sclk => sd_clk, mosi => sd_mosi, miso => sd_miso, dump_req => dump_card);
    end generate g_card;
    end generate g_std;
    g_xram : if XRAM generate
    dut_x : entity work.pc1500_xram_emu
        generic map (CLK_HZ => CLK_HZ, XRAM_INIT => XRAM_INIT)
        port map (clk => clk, rst => rst, keys => keys, disp_addr => daddr, disp_data => ddata,
                  c1_rx_data => c1rd, c1_rx_valid => c1rv, c1_rx_ready => c1rr,
                  c1_tx_data => c1td, c1_tx_valid => c1tv, c1_tx_ready => c1tr,
                  c2_rx_data => c2rd, c2_rx_valid => c2rv, c2_rx_ready => c2rr,
                  c2_tx_data => c2td, c2_tx_valid => c2tv, c2_tx_ready => c2tr,
                  dbg_pos => dpos, dbg_ad => dad, dbg_rw => drw, dbg_do => ddo, dbg_fl => dfl);
    end generate g_xram;
    dbg : entity work.nano_dbg
        generic map (SKIP_DEF => SKIP)
        port map (clk => clk, rst => rst, pos => dpos, ad => dad, rw => drw, dq => ddo, fl => dfl,
                  sb_addr => sb_addr, sb_we => '0', sb_wdata => x"00", sb_re => '1', sb_rdata => sb_rdata, sb_sel => dbg_sel);
    c1tr <= '1'; c2tr <= '1';

    -- Host end of the serial stream
    ser_out : process (clk)
        variable l : line;
    begin
        if rising_edge(clk) and c1tv = '1' then
            write(l, string'("SER: ")); hwrite(l, c1td); writeline(output, l);
        end if;
    end process;
    ser_send : process
        function nib(c : character) return natural is
        begin
            if c <= '9' then return character'pos(c) - character'pos('0');
            else return character'pos(c) - character'pos('A') + 10; end if;
        end function;
    begin
        wait until ser_go;
        for i in 0 to SER_IN'length / 2 - 1 loop
            c1rd <= std_logic_vector(to_unsigned(16 * nib(SER_IN(SER_IN'left + 2 * i)) + nib(SER_IN(SER_IN'left + 2 * i + 1)), 8));
            c1rv <= '1';
            wait until rising_edge(clk) and c1rr = '1';
        end loop;
        c1rv <= '0';
        wait;
    end process;

    -- Optional write log: one line for each CPU write in the window WR_LO to WR_HI (default: the display, 7000H-77FFH), sampled at the rising pOS
    -- as nano_dbg does. Compare it with the writes of the Sail model.
    buslog_p : if BUS_T1 > 0 generate
        process (dpos)
            variable l : line;
        begin
            if rising_edge(dpos) and now >= BUS_T0 * 1 us and now <= BUS_T1 * 1 us then
                write(l, string'("BUS: ")); write(l, (now - BUS_T0 * 1 us) / 1 ns); write(l, string'(" "));
                write(l, drw); write(l, string'(" ")); hwrite(l, dad); write(l, string'(" ")); hwrite(l, ddo);
                writeline(output, l);
            end if;
        end process;
    end generate;

    -- Aux stream of the CE-150 packets: one "AUX: ns hex" line for each byte.
    aux_p : process (clk)
        variable l : line;
    begin
        if rising_edge(clk) and c2tv = '1' and c2tr = '1' then
            write(l, string'("AUX: ")); write(l, now / 1 us); write(l, string'(" ")); hwrite(l, c2td);
            writeline(output, l);
        end if;
    end process;

    -- A host for the tape: it keeps the bytes of the packets 81 and sends them back as packets C1 when
    -- the board asks (relay on, play queue under 8). Like tools/ce150tape.py.
    feed_p : if FEED_MS > 0 and not TAPE_LOOP generate
        process
            procedure send(b : std_logic_vector(7 downto 0)) is
            begin
                wait until rising_edge(clk);
                c2rd <= b; c2rv <= '1';
                wait until rising_edge(clk);
                c2rv <= '0';
            end procedure;
        begin
            wait for FEED_MS * 1 ms;
            send(x"A1");
            wait for FEED_LEN * 1 ms;
            send(x"A0");
            wait;
        end process;
    end generate;

    tape_p : if TAPE_LOOP generate
        process (clk)
            type q_t is array (0 to 4095) of std_logic_vector(7 downto 0);
            variable q : q_t;
            variable qn, qp : natural := 0;
            variable n : natural := 0;                      -- bytes of the packet seen
            variable b0, b1 : std_logic_vector(7 downto 0);
            variable relay, prev : std_logic_vector(1 downto 0) := "00";
            variable fill : natural := 0;
            variable rec_done : boolean := false;           -- a recording has ended: the tape can play
            variable wait_clks : natural := 0;
            variable sidx : natural := 0;                   -- bytes of a C1 packet sent
            variable cur : std_logic_vector(7 downto 0);
            variable l : line;
            variable inited : boolean := false;
        begin
            if rising_edge(clk) then
                c2rv <= '0';
                if not inited then
                    inited := true;
                    for i in 0 to TAPE_PRE'length / 2 - 1 loop
                        q(qn) := std_logic_vector(to_unsigned(
                            16 * hexval(TAPE_PRE(TAPE_PRE'left + 2 * i)) + hexval(TAPE_PRE(TAPE_PRE'left + 2 * i + 1)), 8));
                        qn := qn + 1;
                    end loop;
                    if qn > 0 then rec_done := true; end if;
                end if;
                if wait_clks > 0 then wait_clks := wait_clks - 1; end if;
                if c2tv = '1' and c2tr = '1' then
                    if c2td(7) = '1' then b0 := c2td; n := 1;
                    elsif n = 1 then b1 := c2td; n := 2;
                    elsif n = 2 then
                        n := 0;
                        if b0 = x"81" then
                            q(qn) := c2td(0) & b1(6 downto 0); qn := qn + 1;
                        elsif b0 = x"82" then
                            prev := relay;
                            relay := b1(1 downto 0);
                            if relay = "00" and prev /= "00" and qn > 0 then rec_done := true; end if;
                            if relay /= "00" and prev = "00" and rec_done then qp := 0; end if;   -- rewind
                            fill := to_integer(unsigned(c2td(4 downto 0)));
                            write(l, string'("TAPE: relay ")); write(l, to_integer(unsigned(relay)));
                            write(l, string'(" fill ")); write(l, fill); write(l, string'(" recorded ")); write(l, qn);
                            write(l, string'(" played ")); write(l, qp);
                            writeline(output, l);
                        end if;
                    end if;
                end if;
                -- send one C1 packet byte by byte
                if sidx > 0 then
                    case sidx is
                        when 1 => c2rd <= '0' & q(qp)(6 downto 0);
                        when others => c2rd <= "0000000" & q(qp)(7);
                    end case;
                    c2rv <= '1';
                    if sidx = 2 then qp := qp + 1; sidx := 0; wait_clks := CLK_HZ / 1000; else sidx := sidx + 1; end if;
                elsif relay /= "00" and rec_done and fill < 8 and qp < qn and wait_clks = 0 then
                    c2rd <= x"C1"; c2rv <= '1'; sidx := 1; wait_clks := 4;
                end if;
            end if;
        end process;
    end generate;

    wrlog_p : if WRLOG generate
        process (dpos)
            variable l : line;
        begin
            if rising_edge(dpos) and drw = '0' and unsigned(dad) >= WR_LO and unsigned(dad) <= WR_HI then
                write(l, string'("WR: ")); write(l, now / 1 us);   -- us: a count of ns overflows after 2.1 s
                write(l, string'(" "));
                hwrite(l, dad); write(l, string'(" ")); hwrite(l, ddo);
                writeline(output, l);
            end if;
        end process;
    end generate;

    process
        procedure dump is
            variable l : line;
        begin
            write(l, string'("DISP:"));
            for i in 0 to 159 loop
                daddr <= std_logic_vector(to_unsigned(i, 8));
                wait until rising_edge(clk); wait until rising_edge(clk); wait until rising_edge(clk);
                write(l, string'(" "));
                hwrite(l, ddata);
            end loop;
            writeline(output, l);
            if IWS then
                -- the video RAM and the color RAM through the display port of the card
                write(l, string'("IWSR: ")); write(l, to_integer(unsigned(imode)));
                write(l, string'(" ")); write(l, to_integer(unsigned(ir1)));
                write(l, string'(" ")); write(l, to_integer(unsigned(ir10)));
                write(l, string'(" ")); write(l, to_integer(unsigned(icursor(10 downto 0))));
                writeline(output, l);
                for plane in 0 to 1 loop
                    if plane = 0 then write(l, string'("IWST: ")); else write(l, string'("IWSC: ")); end if;
                    for i in 0 to 1999 loop
                        vcell <= std_logic_vector(to_unsigned(i, 11));
                        wait until rising_edge(clk); wait until rising_edge(clk); wait until rising_edge(clk);
                        if plane = 0 then hwrite(l, vtext); else hwrite(l, vcolor); end if;
                    end loop;
                    writeline(output, l);
                end loop;
            end if;
        end procedure;
        procedure trace is
            variable l : line;
            variable b : std_logic_vector(31 downto 0);
        begin
            for n in 0 to 1023 loop
                for k in 0 to 3 loop
                    sb_addr <= std_logic_vector(to_unsigned(16#1000# + 4 * n + k, 15));
                    wait until rising_edge(clk); wait until rising_edge(clk); wait until rising_edge(clk);
                    b(31 - 8 * k downto 24 - 8 * k) := sb_rdata;
                end loop;
                write(l, string'("TRACE: ")); hwrite(l, b(31 downto 16)); write(l, string'(" "));
                hwrite(l, b(15 downto 8)); write(l, string'(" ")); write(l, b(0));
                writeline(output, l);
            end loop;
        end procedure;
        procedure chklog is
            variable l : line;
            variable b : std_logic_vector(31 downto 0);
        begin
            for n in 0 to 2047 loop
                for k in 0 to 3 loop
                    sb_addr <= std_logic_vector(to_unsigned(16#2000# + 4 * n + k, 15));
                    wait until rising_edge(clk); wait until rising_edge(clk); wait until rising_edge(clk);
                    b(31 - 8 * k downto 24 - 8 * k) := sb_rdata;
                end loop;
                write(l, string'("CHK: ")); hwrite(l, b);
                writeline(output, l);
            end loop;
        end procedure;
        variable col, row : natural;
    begin
        wait for 20 * PER;
        rst <= '0';
        wait for RUN_MS * 1 ms;
        trace;
        chklog;
        dump;
        for k in 0 to TAPS'length / 2 - 1 loop
            col := character'pos(TAPS(TAPS'left + 2 * k)) - 48;
            row := character'pos(TAPS(TAPS'left + 2 * k + 1)) - 48;
            report "TAP col " & integer'image(col) & " row " & integer'image(row);
            keys(col * 11 + row) <= '1';
            if k >= LONG_FROM then wait for LONG_MS * 1 ms; else wait for TAP_MS * 1 ms; end if;
            keys(col * 11 + row) <= '0';
            wait for TAP_MS * 1 ms;
            if k = SER_AT and SER_IN'length > 0 then ser_go <= true; end if;
            if k < GAPS'length then
                case GAPS(GAPS'left + k) is
                    when '0' to '9' => wait for (character'pos(GAPS(GAPS'left + k)) - 48) * 500 ms;
                    when others     => wait for 5 sec;
                end case;
            end if;
            dump;
        end loop;
        dump_card <= '1';
        wait for 1 us;
        report "PASS";
        done <= true;
        wait;
    end process;
end architecture;
