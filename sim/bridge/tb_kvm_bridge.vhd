-- SPDX-License-Identifier: GPL-3.0-or-later
-- Self-checking testbench for kvm_bridge v2 (host master, read/write ops).
-- UART at CLK_HZ/32 baud (32 clocks per bit); timers scaled down. Port of tb_kvm_bridge.v.
-- Every wait that depends on the clock is derived from CLK_HZ, so the same test runs
-- at any clock: GHDL -gCLK_HZ=1350000 (slow) or -gCLK_HZ=270000000 (fast). The console
-- baud is scaled with the clock (up to the 16-bit register), so a byte takes 67500 clocks.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.kvm_pkg.all;

entity tb_kvm_bridge is
    generic (CLK_HZ : positive := 27000000; BLOCK_RAM : boolean := false);
end entity;

architecture sim of tb_kvm_bridge is
    constant BIT_CLKS : positive := 32;
    constant BAUD   : positive := CLK_HZ / BIT_CLKS;
    constant TCLK   : time := integer(1.0e12 / real(CLK_HZ)) * 1 ps;
    constant MS     : positive := CLK_HZ / 1000;                  -- clocks in 1 ms
    constant C1BAUD : positive := minimum(65535, CLK_HZ / 6750);  -- 4000 at 27 MHz, 16-bit register
    constant PACE   : positive := integer(10.0 * real(CLK_HZ) / real(C1BAUD));  -- clocks per console byte
    constant C1B_LO : std_logic_vector(7 downto 0) := std_logic_vector(to_unsigned(C1BAUD mod 256, 8));
    constant C1B_HI : std_logic_vector(7 downto 0) := std_logic_vector(to_unsigned(C1BAUD / 256, 8));
    -- key gap: 1 ms at 27 MHz (27000 clocks), at least 1 ms at any clock
    constant GAP_MS  : positive := maximum(1, (27000 + MS - 1) / MS);
    -- key watchdog: 400000 clocks at 27 MHz, and always longer than a few key gaps
    constant WDOG    : natural := maximum(400000, 6 * GAP_MS * MS);
    -- clocks that last x clocks of a 27 MHz design
    function scaled(x : natural) return natural is
    begin return natural(real(x) * real(CLK_HZ) / 27.0e6); end function;
    subtype byte_t is std_logic_vector(7 downto 0);
    constant X5A : byte_t := x"5A";
    constant WR : byte_t := x"00";
    constant RD : byte_t := x"40";
    constant WS : byte_t := x"80";
    constant RS : byte_t := x"C0";

    -- a growing log of bytes with time stamps, shared between processes
    type logbuf_t is protected
        procedure put(b : byte_t; t : time);
        impure function size return natural;
        impure function byte_at(i : natural) return byte_t;
        impure function time_at(i : natural) return time;
    end protected;
    type logbuf_t is protected body
        type b_arr is array (0 to 16383) of byte_t;
        type t_arr is array (0 to 16383) of time;
        variable bs : b_arr;
        variable ts : t_arr;
        variable n  : natural := 0;
        procedure put(b : byte_t; t : time) is
        begin bs(n) := b; ts(n) := t; n := n + 1; end procedure;
        impure function size return natural is begin return n; end function;
        impure function byte_at(i : natural) return byte_t is begin return bs(i); end function;
        impure function time_at(i : natural) return time is begin return ts(i); end function;
    end protected body;

    shared variable q     : logbuf_t;     -- FPGA -> host capture
    shared variable c1log : logbuf_t;     -- console bytes towards the emulator
    shared variable c2log : logbuf_t;     -- aux bytes towards the FPGA logic

    signal clk : std_logic := '0';
    signal rst : std_logic := '1';
    signal host_tx : std_logic := '1';
    signal fpga_tx : std_logic;
    signal keys : std_logic_vector(87 downto 0);
    signal disp_addr : std_logic_vector(7 downto 0);
    signal disp_data : std_logic_vector(7 downto 0) := (others => '0');
    signal c1o_d, c2o_d : byte_t;
    signal c1o_v, c2o_v, c1i_r, c2i_r, emu_reset, link_up : std_logic;
    signal c1i_d, c2i_d : byte_t := (others => '0');
    signal c1i_v, c2i_v : std_logic := '0';
    signal c2o_r : std_logic := '1';
    signal c1_baud : std_logic_vector(15 downto 0);
    signal sb_addr : std_logic_vector(14 downto 0);
    signal sb_wdata, sb_rdata : byte_t := (others => '0');
    signal sb_we, sb_re : std_logic;

    -- emulated display RAM 160 x 8, registered read
    type mem_t is array (0 to 255) of byte_t;
    function init_dram return mem_t is
        variable m : mem_t := (others => x"00");
    begin
        for i in 0 to 159 loop m(i) := std_logic_vector(to_unsigned(i, 8) xor x"5A"); end loop;
        return m;
    end function;
    constant dram : mem_t := init_dram;

    -- sideband: 16-byte register file at 0x8000
    type sbr_t is array (0 to 15) of byte_t;
    signal sbr : sbr_t := (others => x"00");

    signal cap_d : byte_t;
    signal cap_v, cap_fe : std_logic;
    signal n_reset : natural := 0;
begin
    clk <= not clk after TCLK / 2;

    dut : entity work.kvm_bridge
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD, GUARD_CYC => 300,
                     BYTE_TIMEOUT => 2000, KEY_WDOG => WDOG, C1_BAUD_MAX => C1BAUD, BLOCK_RAM => BLOCK_RAM)
        port map (
            clk => clk, rst => rst, uart_rx => host_tx, uart_tx => fpga_tx,
            keys => keys, disp_addr => disp_addr, disp_data => disp_data,
            c1_out_data => c1o_d, c1_out_valid => c1o_v, c1_out_ready => '1',
            c1_in_data => c1i_d, c1_in_valid => c1i_v, c1_in_ready => c1i_r,
            c2_out_data => c2o_d, c2_out_valid => c2o_v, c2_out_ready => c2o_r,
            c2_in_data => c2i_d, c2_in_valid => c2i_v, c2_in_ready => c2i_r,
            sb_addr => sb_addr, sb_wdata => sb_wdata, sb_we => sb_we, sb_re => sb_re,
            sb_rdata => sb_rdata, sb_ok_w => '1', sb_ok_r => '1',
            emu_reset => emu_reset, c1_baud => c1_baud, link_up => link_up);

    process (clk) begin
        if rising_edge(clk) then disp_data <= dram(to_integer(unsigned(disp_addr))); end if;
    end process;

    process (clk) begin
        if rising_edge(clk) then
            if sb_we = '1' then sbr(to_integer(unsigned(sb_addr(3 downto 0)))) <= sb_wdata; end if;
            if sb_re = '1' then sb_rdata <= sbr(to_integer(unsigned(sb_addr(3 downto 0)))); end if;
        end if;
    end process;

    -- FPGA -> host capture
    cap : entity work.uart_rx generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
        port map (clk => clk, rst => rst, rx => fpga_tx, data => cap_d, valid => cap_v, ferr => cap_fe);
    process (clk) begin
        if rising_edge(clk) and cap_v = '1' then q.put(cap_d, now); end if;
    end process;

    process (clk) begin
        if rising_edge(clk) then
            if c1o_v = '1' then c1log.put(c1o_d, now); end if;
            if c2o_v = '1' and c2o_r = '1' then c2log.put(c2o_d, now); end if;
        end if;
    end process;

    process (emu_reset) begin
        if emu_reset = '1' then n_reset <= n_reset + 1; end if;
    end process;

    -- ---------------------------------------------------------------- tests
    test : process
        variable errors : natural := 0;
        variable qr     : natural := 0;
        variable cc     : std_logic_vector(15 downto 0);
        variable ok     : boolean;

        type buf_t is array (0 to 1023) of byte_t;
        variable hp : buf_t;                 -- request under construction: hp(0) = tag
        variable hl : natural;
        variable rp : buf_t;                 -- last reply payload
        variable rt : byte_t;
        variable rl : natural;
        variable rcrc_ok : boolean;
        variable n0 : natural;
        constant hello : string := "HELLO";

        procedure check(cond : boolean; msg : string) is
        begin
            if not cond then errors := errors + 1; report "FAIL: " & msg;
            else report "ok:   " & msg; end if;
        end procedure;

        procedure clks(n : natural) is
        begin for i in 1 to n loop wait until rising_edge(clk); end loop; end procedure;

        function cat16(h, l : byte_t) return std_logic_vector is
        begin return h & l; end function;
        function b8(i : integer) return byte_t is
        begin return std_logic_vector(to_unsigned(i mod 256, 8)); end function;
        function ch(c : character) return byte_t is
        begin return b8(character'pos(c)); end function;

        -- host side helpers
        procedure send_byte(b : byte_t) is
        begin
            host_tx <= '0'; clks(BIT_CLKS);
            for i in 0 to 7 loop host_tx <= b(i); clks(BIT_CLKS); end loop;
            host_tx <= '1'; clks(BIT_CLKS);
        end procedure;

        procedure req_begin(tag : integer) is
        begin hp(0) := b8(tag); hl := 1; end procedure;
        procedure op_hdr(o : byte_t; a : std_logic_vector(15 downto 0); c : integer) is
        begin
            hp(hl) := o; hp(hl+1) := a(15 downto 8); hp(hl+2) := a(7 downto 0);
            hp(hl+3) := b8(c); hl := hl + 4;
        end procedure;
        procedure op_byte(b : byte_t) is
        begin hp(hl) := b; hl := hl + 1; end procedure;

        procedure send_req(corrupt : boolean) is
            variable c : std_logic_vector(15 downto 0);
            variable lv : std_logic_vector(15 downto 0);
        begin
            lv := std_logic_vector(to_unsigned(hl, 16));
            c := crc16_upd(crc16_upd(crc16_upd(x"FFFF", x"01"), lv(15 downto 8)), lv(7 downto 0));
            for i in 0 to hl - 1 loop c := crc16_upd(c, hp(i)); end loop;
            if corrupt then c := c xor x"0100"; end if;
            send_byte(x"7E"); send_byte(x"01"); send_byte(lv(15 downto 8)); send_byte(lv(7 downto 0));
            for i in 0 to hl - 1 loop send_byte(hp(i)); end loop;
            send_byte(c(15 downto 8)); send_byte(c(7 downto 0));
        end procedure;

        procedure pop(b : out byte_t) is
            variable t : natural := 0;
        begin
            while qr = q.size and t < 300000 loop wait until rising_edge(clk); t := t + 1; end loop;
            if qr = q.size then b := (others => 'X');
            else b := q.byte_at(qr); qr := qr + 1; end if;
        end procedure;

        procedure recv is
            variable b, h, l, chi, clo : byte_t;
            variable c : std_logic_vector(15 downto 0);
        begin
            pop(b);
            while b /= x"7E" and not is_x(b) loop pop(b); end loop;
            pop(rt); pop(h); pop(l);
            if is_x(h) or is_x(l) then rl := 0; else rl := to_integer(unsigned(cat16(h, l))); end if;
            c := crc16_upd(crc16_upd(crc16_upd(x"FFFF", rt), h), l);
            for i in 0 to rl - 1 loop pop(rp(i)); c := crc16_upd(c, rp(i)); end loop;
            pop(chi); pop(clo);
            rcrc_ok := (cat16(chi, clo) = c) and rt = x"81";
        end procedure;

        procedure transact(corrupt : boolean) is
        begin send_req(corrupt); recv; end procedure;
    begin
        cc := x"FFFF";
        for i in 0 to 8 loop cc := crc16_upd(cc, ch(character'val(character'pos('1') + i))); end loop;
        check(cc = x"29B1", "CRC-16/CCITT-FALSE check value 0x29B1");

        clks(20); rst <= '0'; clks(100);

        -- T1 read ID
        req_begin(1); op_hdr(RD, x"0000", 4); transact(false);
        check(rcrc_ok and rl = 6 and rp(0) = x"01" and rp(1) = x"00", "T1 reply type/len/CRC, tag echoed, status 0");
        check(rp(2) = ch('K') and rp(3) = ch('V') and rp(4) = x"15" and rp(5) = x"02", "T1 ID reads KV 15 02");
        check(link_up = '1', "T1 link_up after a request");

        -- T2 read the display
        req_begin(2); op_hdr(RD, x"1000", 160); transact(false);
        ok := (rl = 162);
        for k in 0 to 159 loop if rp(2 + k) /= (b8(k) xor X5A) then ok := false; end if; end loop;
        check(ok, "T2 READ 0x1000 x160 returns the whole display RAM");

        -- T3 key events through the stream port, applied one per gap
        req_begin(3); op_hdr(WR, x"000C", 1); op_byte(b8(GAP_MS));         -- gap: 27000 clocks or more
        op_hdr(WS, x"0010", 3); op_byte(x"80"); op_byte(x"00"); op_byte(x"FA");
        transact(false);
        check(rl = 3 and rp(2) = x"03", "T3 WSTREAM of 3 key events accepted 3");
        clks(scaled(2000));
        check(keys(0) = '1', "T3 press col0 row0 applied");
        clks(GAP_MS * MS);
        check(keys(0) = '0', "T3 release col0 row0 applied after the gap");
        clks(GAP_MS * MS);
        check(keys(7*11 + 10) = '1', "T3 press col7 row10 applied");
        req_begin(4); op_hdr(RD, x"010E", 2); transact(false);
        check(rp(2) = x"00" and rp(3) = x"04", "T3 KEY_MATRIX col7 reads back 0x0400");

        -- T4 console from the emulator, read as a stream
        for k in 0 to 4 loop
            wait until falling_edge(clk);
            c1i_d <= ch(hello(k + 1)); c1i_v <= '1';
        end loop;
        wait until falling_edge(clk); c1i_v <= '0';
        req_begin(5); op_hdr(RD, x"0022", 1); op_hdr(RS, x"0020", 20); transact(false);
        check(rp(2) = x"05" and rp(3) = x"05" and rl = 9, "T4 CONSOLE_AVAIL = 5, RSTREAM returns 5");
        check(rp(4) = ch('H') and rp(8) = ch('O'), "T4 console bytes HELLO");

        -- T5 retry with the same tag: cached reply, FIFO not read twice
        wait until falling_edge(clk); c1i_d <= ch('X'); c1i_v <= '1';
        wait until falling_edge(clk); c1i_v <= '0';
        transact(false);
        check(rp(0) = x"05" and rp(1) = x"04" and rp(3) = x"05" and rp(4) = ch('H'), "T5 same tag -> cached reply, retry flag");
        req_begin(6); op_hdr(RS, x"0020", 20); transact(false);
        check(rp(1) = x"00" and rp(2) = x"01" and rp(3) = ch('X'), "T5 new tag reads the next byte only");

        -- T6 console towards the emulator, paced at 4000 baud
        req_begin(7); op_hdr(WR, x"000A", 2); op_byte(C1B_LO); op_byte(C1B_HI);
        op_hdr(WS, x"0020", 8); for k in 0 to 7 loop op_byte(b8(character'pos('A') + k)); end loop;
        transact(false);
        check(unsigned(c1_baud) = C1BAUD and rp(2) = x"08", "T6 console baud set (4000 at 27 MHz), 8 console bytes accepted");
        clks(8 * PACE + 1000);
        check(c1log.size = 8 and c1log.byte_at(0) = ch('A') and c1log.byte_at(7) = ch('H'), "T6 8 bytes delivered in order");
        ok := true;
        for k in 1 to c1log.size - 1 loop
            if c1log.time_at(k) - c1log.time_at(k-1) < (PACE - 100) * TCLK then ok := false; end if;
        end loop;
        check(ok, "T6 bytes spaced >= 10 bit times at 4000 baud");

        -- T7 flow control: aux sink stalled, 300 bytes offered, 256 accepted
        c2o_r <= '0';
        req_begin(8); op_hdr(WS, x"0028", 255); for k in 0 to 254 loop op_byte(b8(k)); end loop;
        op_hdr(WS, x"0028", 45); for k in 0 to 44 loop op_byte(b8(k + 255)); end loop;
        op_hdr(RD, x"0029", 1);
        transact(false);
        check(rp(2) = x"FF" and rp(3) = x"01" and rp(4) = x"00", "T7 WSTREAM stops when full (255+1), AUX_FREE 0");
        c2o_r <= '1'; clks(400);
        ok := (c2log.size = 256);
        if ok then for k in 0 to 255 loop if c2log.byte_at(k) /= b8(k) then ok := false; end if; end loop; end if;
        check(ok, "T7 the 256 accepted aux bytes arrive in order");

        -- T8 sideband registers
        req_begin(9); op_hdr(WR, x"8000", 4); op_byte(x"DE"); op_byte(x"AD"); op_byte(x"BE"); op_byte(x"EF");
        op_hdr(RD, x"8001", 2); transact(false);
        check(rp(1) = x"00" and rp(2) = x"AD" and rp(3) = x"BE", "T8 sideband write then read back");
        check(sbr(0) = x"DE" and sbr(3) = x"EF", "T8 sideband registers hold the data");

        -- T9 unmapped address
        req_begin(10); op_hdr(RD, x"4000", 1); transact(false);
        check(rp(1) = x"01" and rp(2) = x"00", "T9 unmapped read -> status bit 0, data 0");

        -- T10 corrupted request: no reply; BAD_FRAMES counts it
        req_begin(11); op_hdr(RD, x"0000", 1); send_req(true);
        clks(20000);
        check(qr = q.size, "T10 corrupted request gets no reply");
        req_begin(12); op_hdr(RD, x"0004", 2); transact(false);
        check(rp(3) = x"01" and rp(2)(3) = '1', "T10 BAD_FRAMES = 1 and STATUS bad-frame bit set");

        -- T11 malformed (truncated op)
        req_begin(13); op_hdr(WR, x"8000", 4); op_byte(x"11"); transact(false);
        check(rp(1) = x"02", "T11 truncated write -> status bit 1 (malformed)");

        -- T12 KEY_CLEAR and watchdog
        req_begin(14); op_hdr(WR, x"0100", 2); op_byte(x"FF"); op_byte(x"07"); transact(false);
        check(keys(10 downto 0) = "11111111111", "T12 KEY_MATRIX write sets col0");
        req_begin(15); op_hdr(WR, x"0011", 1); op_byte(x"00"); transact(false);
        check(keys = (keys'range => '0'), "T12 KEY_CLEAR releases all keys");
        req_begin(16); op_hdr(WR, x"0102", 1); op_byte(x"01"); transact(false);
        clks(WDOG + 100);
        check(keys = (keys'range => '0') and link_up = '0', "T12 watchdog releases keys when the host is silent");

        -- T13 CTRL reset pulse
        n0 := n_reset;
        req_begin(17); op_hdr(WR, x"0008", 1); op_byte(x"01");
        transact(false);
        check(n_reset = n0 + 1, "T13 CTRL bit 0 pulses emu_reset");

        -- T14 tag 0 is never cached
        req_begin(0); op_hdr(RS, x"0020", 4); transact(false);
        wait until falling_edge(clk); c1i_d <= ch('Q'); c1i_v <= '1';
        wait until falling_edge(clk); c1i_v <= '0';
        transact(false);
        check(rp(1) = x"00" and rp(2) = x"01" and rp(3) = ch('Q'), "T14 tag 0 always executes");

        report integer'image(errors) & " error(s)";
        if errors = 0 then report "PASS"; finish;
        else report "FAIL"; finish(1);
        end if;
    end process;

    watchdog : process begin
        wait for 20 sec;
        report "TIMEOUT"; report "FAIL"; finish(1);
    end process;
end architecture;
