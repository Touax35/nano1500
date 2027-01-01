-- SPDX-License-Identifier: GPL-3.0-or-later
-- KVM1500 bridge, version 2: the host is the master, the FPGA a slave.
-- The host sends one REQUEST frame holding a list of read/write operations on
-- a 16-bit byte address space; the FPGA executes them in order and answers
-- with one REPLY frame. See doc/protocol.md.
--
-- Address map (byte addresses)
--   0x0000-0x0003  ID            RO  "K" "V" 0x15 0x02
--   0x0004         STATUS        RW  b0 link up, b1 console overrun, b2 aux overrun,
--                                    b3 bad frame seen (write 1 to clear b1..b3)
--   0x0005         BAD_FRAMES    RO  count of bad frames, wraps
--   0x0008         CTRL          WO  b0 = pulse emu_reset
--   0x000A-0x000B  CONSOLE_BAUD  RW  little-endian, 0 = default, capped at C1_BAUD_MAX
--   0x000C         KEY_GAP_MS    RW  min time between two key events applied
--   0x0010         KEY_EVENT     W   stream port: b7 1=press 0=release, b6..4 col, b3..0 row
--   0x0011         KEY_CLEAR     WO  any write: release all keys, drop queued events
--   0x0012         KEY_FREE      RO  free entries in the key event queue
--   0x0020         CONSOLE_DATA  RW  stream port: write -> emulator, read <- emulator
--   0x0021         CONSOLE_FREE  RO  free bytes towards the emulator (capped 255)
--   0x0022         CONSOLE_AVAIL RO  bytes waiting from the emulator (capped 255)
--   0x0028-0x002A  AUX_DATA / AUX_FREE / AUX_AVAIL, same as console
--   0x0100-0x010F  KEY_MATRIX    RW  8 columns x u16 LE, bit r = row r, 1 = pressed
--                                    column = PA strobe 0..7, row 0..7 = CPU IN line 0..7
--                                    (PC-1500 matrix, see kvm_keymatrix). Column 0, row 8 = ON/BREAK.
--                                    Other rows 8..10 are reserved. ALL RESET = CTRL bit 0.
--   0x1000-0x109F  DISPLAY       RO  emulator display RAM, 160 bytes (doc/protocol.md)
--   0x8000-0xFFFF  SIDEBAND      --  external bus (sb_*), for extra registers/memories
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kvm_pkg.all;

entity kvm_bridge is
    generic (
        CLK_HZ       : positive := 27000000;
        BAUD         : positive := 115200;
        -- Time-based defaults follow CLK_HZ, so any clock from CLK_HZ >= 16*BAUD up to 1 GHz works.
        -- A testbench can give small cycle counts to run faster.
        GUARD_CYC    : natural  := CLK_HZ / 1000;   -- 1 ms turnaround before replying
        BYTE_TIMEOUT : natural  := CLK_HZ / 500;    -- 2 ms inter-byte timeout in a frame
        KEY_WDOG     : natural  := CLK_HZ / 2;      -- 500 ms without a request -> release keys
        C1_BAUD_DEF  : natural  := 2400;
        C1_BAUD_MAX  : natural  := 4000;
        KEY_GAP_DEF  : natural  := 25;         -- ms: a tap must last longer than 24 ROM key scans
        MAXLEN       : positive := 512;        -- max request / reply payload
        BLOCK_RAM    : boolean  := false       -- true: the FIFOs of the channels, the request and the
                                               -- reply buffer are in block RAM (6 blocks), not in LUT RAM
    );
    port (
        clk          : in  std_logic;
        rst          : in  std_logic;
        -- host UART (to BL616)
        uart_rx      : in  std_logic;
        uart_tx      : out std_logic;
        -- keyboard matrix to the emulator: bit (col*11 + row), 1 = pressed
        keys         : out std_logic_vector(87 downto 0);
        -- display RAM read port of the emulator, 1-cycle read latency
        disp_addr    : out std_logic_vector(7 downto 0);
        disp_data    : in  std_logic_vector(7 downto 0);
        -- console, host -> emulator (paced at the console baud, 10 bits per byte)
        c1_out_data  : out std_logic_vector(7 downto 0);
        c1_out_valid : out std_logic;
        c1_out_ready : in  std_logic;
        -- console, emulator -> host
        c1_in_data   : in  std_logic_vector(7 downto 0);
        c1_in_valid  : in  std_logic;
        c1_in_ready  : out std_logic;
        -- aux, host -> FPGA logic
        c2_out_data  : out std_logic_vector(7 downto 0);
        c2_out_valid : out std_logic;
        c2_out_ready : in  std_logic;
        -- aux, FPGA logic -> host
        c2_in_data   : in  std_logic_vector(7 downto 0);
        c2_in_valid  : in  std_logic;
        c2_in_ready  : out std_logic;
        -- sideband bus, host addresses 0x8000-0xFFFF -> sb_addr 0x0000-0x7FFF
        sb_addr      : out std_logic_vector(14 downto 0);
        sb_wdata     : out std_logic_vector(7 downto 0);
        sb_we        : out std_logic;        -- 1-cycle write strobe
        sb_re        : out std_logic;        -- 1-cycle read strobe, sb_rdata due next cycle
        sb_rdata     : in  std_logic_vector(7 downto 0);
        sb_ok_w      : in  std_logic;        -- for stream ops: a write would be accepted
        sb_ok_r      : in  std_logic;        -- for stream ops: a read has data
        -- misc
        emu_reset    : out std_logic;        -- 1-cycle pulse
        c1_baud      : out std_logic_vector(15 downto 0);   -- effective console baud
        link_up      : out std_logic         -- a request was seen within the watchdog time
    );
end entity;

architecture rtl of kvm_bridge is
    subtype byte_t is std_logic_vector(7 downto 0);
    subtype addr_t is std_logic_vector(15 downto 0);

    constant T_REQ : byte_t := x"01";
    constant T_REP : byte_t := x"81";
    constant OP_WRITE   : std_logic_vector(1 downto 0) := "00";
    constant OP_READ    : std_logic_vector(1 downto 0) := "01";
    constant OP_WSTREAM : std_logic_vector(1 downto 0) := "10";
    constant OP_RSTREAM : std_logic_vector(1 downto 0) := "11";
    constant A_STATUS : addr_t := x"0004";
    constant A_BADCNT : addr_t := x"0005";
    constant A_CTRL   : addr_t := x"0008";
    constant A_BAUDL  : addr_t := x"000A";
    constant A_BAUDH  : addr_t := x"000B";
    constant A_KGAP   : addr_t := x"000C";
    constant A_KEV    : addr_t := x"0010";
    constant A_KCLR   : addr_t := x"0011";
    constant A_KFREE  : addr_t := x"0012";
    constant A_C1D    : addr_t := x"0020";
    constant A_C1F    : addr_t := x"0021";
    constant A_C1A    : addr_t := x"0022";
    constant A_C2D    : addr_t := x"0028";
    constant A_C2F    : addr_t := x"0029";
    constant A_C2A    : addr_t := x"002A";

    -- UART
    signal rxb, txb          : byte_t;
    signal rxv, rxferr       : std_logic;
    signal txs, txbusy       : std_logic;
    signal rx_ok             : std_logic;

    -- frame layer
    signal frm_valid, frm_bad : std_logic;
    signal frm_type, rd_data  : byte_t;
    signal frm_len            : std_logic_vector(15 downto 0);
    signal ip, ip_next        : unsigned(15 downto 0) := (others => '0');   -- request read pointer
    signal rd_addr            : std_logic_vector(8 downto 0);

    signal ftx_start          : std_logic := '0';
    signal rlen               : std_logic_vector(15 downto 0) := (others => '0');
    signal pl_idx             : std_logic_vector(15 downto 0);
    type rbuf_t is array (0 to 511) of byte_t;
    signal rbuf               : rbuf_t := (others => (others => '0'));   -- reply buffer, kept for retries
    signal rb_we              : std_logic;
    signal rb_wa              : unsigned(8 downto 0);
    signal rb_wd              : byte_t;
    signal pl_data            : byte_t;
    signal ftx_busy, ftx_done : std_logic;

    -- bus
    signal bus_addr  : addr_t;
    signal bus_wdata : byte_t;
    signal bus_we, bus_re : std_logic;

    -- FIFOs
    signal c1o_full, c1o_empty, c2o_full, c2o_empty : std_logic;
    signal c1o_cnt, c2o_cnt : unsigned(8 downto 0);
    signal pop1o, pop2o     : std_logic;
    signal c1o_push, c2o_push : std_logic;
    signal c1i_full, c1i_empty, c2i_full, c2i_empty : std_logic;
    signal c1i_dout, c2i_dout : byte_t;
    signal c1i_cnt, c2i_cnt : unsigned(8 downto 0);
    signal c1i_pop, c2i_pop : std_logic;
    signal key_clear   : std_logic := '0';
    signal kf_rst      : std_logic;
    signal kf_push     : std_logic;
    signal kf_full, kf_empty : std_logic;
    signal kf_dout     : byte_t;
    signal kf_cnt      : unsigned(5 downto 0);
    signal kf_pop      : std_logic := '0';

    -- registers
    signal baud_reg : unsigned(15 downto 0) := (others => '0');
    signal key_gap  : unsigned(7 downto 0) := to_unsigned(KEY_GAP_DEF, 8);
    signal ovr1, ovr2, bad_seen : std_logic := '0';
    signal bad_cnt  : unsigned(7 downto 0) := (others => '0');
    signal c1_baud_i : unsigned(15 downto 0);
    signal keys_i   : std_logic_vector(87 downto 0) := (others => '0');
    signal link_up_i : std_logic := '0';

    -- address decode
    signal in_sb, in_disp, in_mat, in_id, in_reg, bus_hit : std_logic;
    signal bus_ok_w, bus_ok_r : std_logic;
    signal mcol      : natural range 0 to 7;
    signal reg_rdata : byte_t := (others => '0');
    signal rsel      : unsigned(1 downto 0) := (others => '0');   -- 0 internal, 1 display, 2 sideband
    signal bus_rdata : byte_t;

    -- console pacer
    -- One bit time at c1_baud is a step of the accumulator against CLK_HZ, a byte is 10
    -- steps. (CLK_HZ * 10 in one accumulator would overflow 31 bits above 214 MHz.)
    constant PACE_LIM : natural := CLK_HZ;
    signal pace_acc : natural := 0;
    signal pace_bit : natural range 0 to 9 := 0;
    signal pace_ok  : std_logic := '0';

    -- executor
    type xstate_t is (X_IDLE, X_TAG, X_OP, X_AH, X_AL, X_CNT, X_DATA, X_CAP, X_DONE,
                      X_GUARD, X_SEND, X_WAIT);
    signal xs : xstate_t := X_IDLE;
    signal req_len, wp, npos : unsigned(15 downto 0) := (others => '0');
    signal op          : std_logic_vector(1 downto 0) := "00";
    signal fixed, stopped : std_logic := '0';
    signal addr        : unsigned(15 downto 0) := (others => '0');
    signal cnt, k, n   : unsigned(7 downto 0) := (others => '0');
    signal last_tag    : byte_t := (others => '0');
    signal have_cache  : std_logic := '0';
    signal status      : byte_t := (others => '0');
    signal cache_status : byte_t := (others => '0');
    signal gcnt        : natural := 0;
    signal request_seen : std_logic := '0';
    signal data_left, is_wr, retry_now : std_logic;

    -- register writes, keys, watchdog
    constant MS_CYC : positive := positive'(maximum(1, CLK_HZ / 1000));
    signal ms_div   : natural := 0;
    signal gap_left : unsigned(7 downto 0) := (others => '0');
    signal wdog     : natural := 0;
    signal emu_reset_i : std_logic := '0';

    function cap255(v : unsigned(8 downto 0)) return byte_t is
    begin
        if v(8) = '1' then return x"FF"; else return std_logic_vector(v(7 downto 0)); end if;
    end function;
begin
    -- Checks at elaboration: the UART receiver needs 16 clocks per bit, the frame
    -- timeout must cover two byte times, the console pacer one tick per clock at most.
    assert CLK_HZ >= 16 * BAUD and CLK_HZ <= 1000000000
        report "kvm_bridge: CLK_HZ must be between 16 x BAUD and 1 GHz" severity failure;
    assert BYTE_TIMEOUT >= 20 * (CLK_HZ / BAUD)
        report "kvm_bridge: BYTE_TIMEOUT is shorter than two byte times" severity failure;
    assert C1_BAUD_MAX <= CLK_HZ and GUARD_CYC >= 1
        report "kvm_bridge: C1_BAUD_MAX above CLK_HZ or GUARD_CYC = 0" severity failure;

    keys    <= keys_i;
    link_up <= link_up_i;
    emu_reset <= emu_reset_i;

    -- ------------------------------------------------------------------ UART
    rx_ok <= rxv and not rxferr;
    u_rx : entity work.uart_rx
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
        port map (clk => clk, rst => rst, rx => uart_rx, data => rxb, valid => rxv, ferr => rxferr);
    u_tx : entity work.uart_tx
        generic map (CLK_HZ => CLK_HZ, BAUD => BAUD)
        port map (clk => clk, rst => rst, data => txb, start => txs, tx => uart_tx, busy => txbusy);

    -- ----------------------------------------------------------- frame layer
    rd_addr <= std_logic_vector(ip(8 downto 0));
    u_frx : entity work.frame_rx
        generic map (TIMEOUT => BYTE_TIMEOUT, MAXLEN => MAXLEN, BLOCK_RAM => BLOCK_RAM)
        port map (clk => clk, rst => rst, rx_data => rxb, rx_valid => rx_ok,
                  frm_valid => frm_valid, frm_type => frm_type, frm_len => frm_len,
                  rd_addr => rd_addr, rd_next => std_logic_vector(ip_next(8 downto 0)), rd_data => rd_data, bad => frm_bad);

    process (clk) begin
        if rising_edge(clk) then
            if rb_we = '1' then rbuf(to_integer(rb_wa)) <= rb_wd; end if;
        end if;
    end process;
    g_lut : if not BLOCK_RAM generate
        pl_data <= rbuf(to_integer(unsigned(pl_idx(8 downto 0))));
    end generate g_lut;
    g_block : if BLOCK_RAM generate
        process (clk) begin
            if rising_edge(clk) then pl_data <= rbuf(to_integer(unsigned(pl_idx(8 downto 0)))); end if;
        end process;
    end generate g_block;

    u_ftx : entity work.frame_tx
        port map (clk => clk, rst => rst, start => ftx_start, f_type => T_REP, f_len => rlen,
                  pl_idx => pl_idx, pl_data => pl_data, tx_data => txb, tx_start => txs,
                  tx_busy => txbusy, busy => ftx_busy, done => ftx_done);

    -- ------------------------------------------------------------------ bus
    bus_addr  <= std_logic_vector(addr);
    bus_wdata <= rd_data;

    -- ------------------------------------------------------------------ FIFOs
    c1o_push <= bus_we and to_sl(bus_addr = A_C1D);
    c2o_push <= bus_we and to_sl(bus_addr = A_C2D);
    u_c1o : entity work.sync_fifo generic map (W => 8, AW => 8, BLOCK_RAM => BLOCK_RAM)
        port map (clk => clk, rst => rst, din => bus_wdata, push => c1o_push, full => c1o_full,
                  dout => c1_out_data, pop => pop1o, empty => c1o_empty, count => c1o_cnt);
    u_c2o : entity work.sync_fifo generic map (W => 8, AW => 8, BLOCK_RAM => BLOCK_RAM)
        port map (clk => clk, rst => rst, din => bus_wdata, push => c2o_push, full => c2o_full,
                  dout => c2_out_data, pop => pop2o, empty => c2o_empty, count => c2o_cnt);

    c1i_pop <= bus_re and to_sl(bus_addr = A_C1D);
    c2i_pop <= bus_re and to_sl(bus_addr = A_C2D);
    u_c1i : entity work.sync_fifo generic map (W => 8, AW => 8, BLOCK_RAM => BLOCK_RAM)
        port map (clk => clk, rst => rst, din => c1_in_data, push => c1_in_valid, full => c1i_full,
                  dout => c1i_dout, pop => c1i_pop, empty => c1i_empty, count => c1i_cnt);
    u_c2i : entity work.sync_fifo generic map (W => 8, AW => 8, BLOCK_RAM => BLOCK_RAM)
        port map (clk => clk, rst => rst, din => c2_in_data, push => c2_in_valid, full => c2i_full,
                  dout => c2i_dout, pop => c2i_pop, empty => c2i_empty, count => c2i_cnt);
    c1_in_ready <= not c1i_full;
    c2_in_ready <= not c2i_full;

    kf_rst  <= rst or key_clear;
    kf_push <= bus_we and to_sl(bus_addr = A_KEV);
    u_kf : entity work.sync_fifo generic map (W => 8, AW => 5)
        port map (clk => clk, rst => kf_rst, din => bus_wdata, push => kf_push, full => kf_full,
                  dout => kf_dout, pop => kf_pop, empty => kf_empty, count => kf_cnt);

    -- ---------------------------------------------------------- registers
    c1_baud_i <= to_unsigned(C1_BAUD_DEF, 16) when baud_reg = 0 else
                 to_unsigned(C1_BAUD_MAX, 16) when baud_reg > C1_BAUD_MAX else
                 baud_reg;
    c1_baud <= std_logic_vector(c1_baud_i);

    -- address decode
    in_sb   <= bus_addr(15);
    in_disp <= to_sl(bus_addr(15 downto 8) = x"10" and unsigned(bus_addr(7 downto 0)) < 160);
    in_mat  <= to_sl(bus_addr(15 downto 4) = x"010");
    in_id   <= to_sl(bus_addr(15 downto 2) = "00000000000000");
    in_reg  <= in_id or
               to_sl(bus_addr = A_STATUS or bus_addr = A_BADCNT or bus_addr = A_CTRL or
                     bus_addr = A_BAUDL or bus_addr = A_BAUDH or bus_addr = A_KGAP or
                     bus_addr = A_KEV or bus_addr = A_KCLR or bus_addr = A_KFREE or
                     bus_addr = A_C1D or bus_addr = A_C1F or bus_addr = A_C1A or
                     bus_addr = A_C2D or bus_addr = A_C2F or bus_addr = A_C2A);
    bus_hit <= in_sb or in_disp or in_mat or in_reg;
    bus_ok_w <= not kf_full  when bus_addr = A_KEV else
                not c1o_full when bus_addr = A_C1D else
                not c2o_full when bus_addr = A_C2D else
                sb_ok_w      when in_sb = '1' else
                '1';
    bus_ok_r <= not c1i_empty when bus_addr = A_C1D else
                not c2i_empty when bus_addr = A_C2D else
                sb_ok_r       when in_sb = '1' else
                '1';

    disp_addr <= bus_addr(7 downto 0);
    sb_addr   <= bus_addr(14 downto 0);
    sb_wdata  <= bus_wdata;
    sb_we     <= bus_we and in_sb;
    sb_re     <= bus_re and in_sb;

    -- internal read data, registered so every region has 1-cycle latency
    mcol <= to_integer(unsigned(bus_addr(3 downto 1)));
    process (clk) begin
        if rising_edge(clk) then
            if bus_re = '1' then
                if in_sb = '1' then rsel <= "10";
                elsif in_disp = '1' then rsel <= "01";
                else rsel <= "00";
                end if;
                if in_mat = '1' then
                    if bus_addr(0) = '1' then
                        reg_rdata <= "00000" & keys_i(mcol*11 + 10 downto mcol*11 + 8);
                    else
                        reg_rdata <= keys_i(mcol*11 + 7 downto mcol*11);
                    end if;
                else
                    case bus_addr is
                        when x"0000" => reg_rdata <= x"4B";   -- "K"
                        when x"0001" => reg_rdata <= x"56";   -- "V"
                        when x"0002" => reg_rdata <= x"15";
                        when x"0003" => reg_rdata <= x"02";
                        when A_STATUS => reg_rdata <= "0000" & bad_seen & ovr2 & ovr1 & link_up_i;
                        when A_BADCNT => reg_rdata <= std_logic_vector(bad_cnt);
                        when A_BAUDL  => reg_rdata <= std_logic_vector(baud_reg(7 downto 0));
                        when A_BAUDH  => reg_rdata <= std_logic_vector(baud_reg(15 downto 8));
                        when A_KGAP   => reg_rdata <= std_logic_vector(key_gap);
                        when A_KFREE  => reg_rdata <= std_logic_vector(to_unsigned(32, 8) - resize(kf_cnt, 8));
                        when A_C1D    => reg_rdata <= c1i_dout;
                        when A_C1F    => reg_rdata <= cap255(to_unsigned(256, 9) - c1o_cnt);
                        when A_C1A    => reg_rdata <= cap255(c1i_cnt);
                        when A_C2D    => reg_rdata <= c2i_dout;
                        when A_C2F    => reg_rdata <= cap255(to_unsigned(256, 9) - c2o_cnt);
                        when A_C2A    => reg_rdata <= cap255(c2i_cnt);
                        when others   => reg_rdata <= x"00";
                    end case;
                end if;
            end if;
        end if;
    end process;
    bus_rdata <= sb_rdata  when rsel = "10" else
                 disp_data when rsel = "01" else
                 reg_rdata;

    -- ------------------------------------------- console pacer (host -> emu)
    c1_out_valid <= (not c1o_empty) and pace_ok;
    pop1o        <= (not c1o_empty) and pace_ok and c1_out_ready;
    c2_out_valid <= not c2o_empty;
    pop2o        <= (not c2o_empty) and c2_out_ready;
    process (clk) begin
        if rising_edge(clk) then
            if rst = '1' then
                pace_acc <= 0; pace_bit <= 0; pace_ok <= '0';
            else
                if pace_ok = '0' then
                    if pace_acc + to_integer(c1_baud_i) >= PACE_LIM then
                        pace_acc <= pace_acc + to_integer(c1_baud_i) - PACE_LIM;
                        if pace_bit = 9 then pace_bit <= 0; pace_ok <= '1';
                        else pace_bit <= pace_bit + 1;
                        end if;
                    else
                        pace_acc <= pace_acc + to_integer(c1_baud_i);
                    end if;
                end if;
                if pop1o = '1' then pace_ok <= '0'; end if;
            end if;
        end if;
    end process;

    -- ------------------------------------------------------------ executor
    -- NOTE: the request is executed from the buffer of frame_rx, and a new frame is accepted
    -- only in X_IDLE. A frame that arrives earlier overwrites the buffer. The host must wait for
    -- the reply, or for its timeout, before it sends again (the link is half duplex).
    data_left <= to_sl(ip < req_len);
    is_wr     <= to_sl(op = OP_WRITE or op = OP_WSTREAM);
    -- a write happens this cycle when executing a write byte that is not skipped
    bus_we <= '1' when xs = X_DATA and k /= cnt and is_wr = '1' and data_left = '1' and
                       (op = OP_WRITE or (stopped = '0' and bus_ok_w = '1')) else '0';
    bus_re <= '1' when xs = X_DATA and k /= cnt and is_wr = '0' and wp < MAXLEN and
                       (op = OP_READ or (stopped = '0' and bus_ok_r = '1')) else '0';

    retry_now <= to_sl(rd_data /= x"00" and rd_data = last_tag and have_cache = '1');

    process (all) begin
        rb_we <= '0'; rb_wa <= (others => '0'); rb_wd <= (others => '0');
        case xs is
            when X_TAG =>
                rb_we <= '1';
                if retry_now = '1' then
                    rb_wa <= to_unsigned(1, 9); rb_wd <= cache_status or x"04";
                else
                    rb_wa <= to_unsigned(0, 9); rb_wd <= rd_data;
                end if;
            when X_DATA =>
                if k = cnt and (op = OP_WSTREAM or op = OP_RSTREAM) then
                    rb_we <= '1'; rb_wa <= npos(8 downto 0); rb_wd <= std_logic_vector(n);
                end if;
            when X_CAP =>
                rb_we <= '1'; rb_wa <= wp(8 downto 0); rb_wd <= bus_rdata;
            when X_DONE =>
                rb_we <= '1'; rb_wa <= to_unsigned(1, 9); rb_wd <= status;
            when others => null;
        end case;
    end process;

    -- The request pointer: its next value is also the read address of a block RAM buffer.
    process (all) begin
        ip_next <= ip;
        case xs is
            when X_IDLE => ip_next <= (others => '0');
            when X_TAG => if retry_now = '0' then ip_next <= to_unsigned(1, 16); end if;
            when X_OP =>
                if data_left = '1' and to_integer(ip) + 4 <= to_integer(req_len) then ip_next <= ip + 1; end if;
            when X_AH | X_AL | X_CNT => ip_next <= ip + 1;
            when X_DATA => if k /= cnt and is_wr = '1' and data_left = '1' then ip_next <= ip + 1; end if;
            when others => null;
        end case;
        if rst = '1' then ip_next <= (others => '0'); end if;
    end process;
    process (clk) begin
        if rising_edge(clk) then ip <= ip_next; end if;
    end process;

    process (clk) begin
        if rising_edge(clk) then
            ftx_start    <= '0';
            request_seen <= '0';
            if rst = '1' then
                xs <= X_IDLE; req_len <= (others => '0');
                wp <= (others => '0'); npos <= (others => '0'); op <= "00"; fixed <= '0';
                stopped <= '0'; addr <= (others => '0'); cnt <= (others => '0');
                k <= (others => '0'); n <= (others => '0'); last_tag <= (others => '0');
                have_cache <= '0'; status <= (others => '0'); cache_status <= (others => '0');
                gcnt <= 0; rlen <= (others => '0');
            else
                case xs is
                    when X_IDLE =>
                        if frm_valid = '1' and frm_type = T_REQ and frm_len /= x"0000" then
                            req_len <= unsigned(frm_len); xs <= X_TAG;
                            request_seen <= '1';
                        end if;
                    when X_TAG =>
                        if retry_now = '1' then                      -- resend cached reply
                            cache_status <= cache_status or x"04";
                            gcnt <= 0; xs <= X_GUARD;
                        else
                            last_tag <= rd_data; have_cache <= '0';
                            wp <= to_unsigned(2, 16); status <= (others => '0');
                            xs <= X_OP;
                        end if;
                    when X_OP =>
                        if data_left = '0' then
                            xs <= X_DONE;
                        elsif to_integer(ip) + 4 > to_integer(req_len) then
                            status <= status or x"02"; xs <= X_DONE;
                        else
                            op <= rd_data(7 downto 6); fixed <= rd_data(5) or rd_data(7);
                            xs <= X_AH;
                        end if;
                    when X_AH =>
                        addr(15 downto 8) <= unsigned(rd_data); xs <= X_AL;
                    when X_AL =>
                        addr(7 downto 0) <= unsigned(rd_data); xs <= X_CNT;
                    when X_CNT =>
                        cnt <= unsigned(rd_data); k <= (others => '0'); n <= (others => '0');
                        stopped <= '0';
                        if op = OP_WSTREAM or op = OP_RSTREAM then
                            if wp >= MAXLEN then
                                status <= status or x"08"; xs <= X_DONE;
                            else
                                npos <= wp; wp <= wp + 1; xs <= X_DATA;
                            end if;
                        else
                            xs <= X_DATA;
                        end if;
                    when X_DATA =>
                        if k = cnt then
                            xs <= X_OP;
                        else
                            if bus_hit = '0' then status <= status or x"01"; end if;
                            if op = OP_WRITE or op = OP_WSTREAM then
                                if data_left = '0' then
                                    status <= status or x"02"; xs <= X_DONE;
                                else
                                    if bus_we = '1' and op = OP_WSTREAM then n <= n + 1; end if;
                                    if op = OP_WSTREAM and bus_ok_w = '0' then stopped <= '1'; end if;
                                    k <= k + 1;
                                    if fixed = '0' then addr <= addr + 1; end if;
                                end if;
                            else                                      -- reads
                                if wp >= MAXLEN then
                                    status <= status or x"08"; xs <= X_DONE;
                                elsif bus_re = '1' then
                                    xs <= X_CAP;
                                else
                                    k <= cnt;                         -- stream has no more data
                                end if;
                            end if;
                        end if;
                    when X_CAP =>
                        wp <= wp + 1; k <= k + 1;
                        if op = OP_RSTREAM then n <= n + 1; end if;
                        if fixed = '0' then addr <= addr + 1; end if;
                        xs <= X_DATA;
                    when X_DONE =>
                        cache_status <= status; rlen <= std_logic_vector(wp);
                        have_cache <= '1'; gcnt <= 0; xs <= X_GUARD;
                    when X_GUARD =>
                        if gcnt = GUARD_CYC then xs <= X_SEND; else gcnt <= gcnt + 1; end if;
                    when X_SEND =>
                        if ftx_busy = '0' then ftx_start <= '1'; xs <= X_WAIT; end if;
                    when X_WAIT =>
                        if ftx_done = '1' then xs <= X_IDLE; end if;
                end case;
            end if;
        end if;
    end process;

    -- ------------------------------------- register writes, keys, watchdog
    -- Priority on keys_i, by the order of the assignments: a bus write wins over the watchdog,
    -- which wins over a queued event, when they meet in one clock.
    process (clk)
        variable ev_col : natural range 0 to 7;
        variable ev_row : natural range 0 to 15;
    begin
        if rising_edge(clk) then
            emu_reset_i <= '0';
            key_clear   <= '0';
            kf_pop      <= '0';
            ev_col := to_integer(unsigned(kf_dout(6 downto 4)));
            ev_row := to_integer(unsigned(kf_dout(3 downto 0)));
            if rst = '1' then
                keys_i <= (others => '0'); baud_reg <= (others => '0');
                key_gap <= to_unsigned(KEY_GAP_DEF, 8); ovr1 <= '0'; ovr2 <= '0';
                bad_seen <= '0'; bad_cnt <= (others => '0'); ms_div <= 0;
                gap_left <= (others => '0'); wdog <= 0; link_up_i <= '0';
            else
                if frm_bad = '1' then bad_cnt <= bad_cnt + 1; bad_seen <= '1'; end if;
                if c1_in_valid = '1' and c1i_full = '1' then ovr1 <= '1'; end if;
                if c2_in_valid = '1' and c2i_full = '1' then ovr2 <= '1'; end if;

                -- key events: one per KEY_GAP_MS so short taps are seen
                if ms_div = MS_CYC - 1 then
                    ms_div <= 0;
                    if gap_left /= 0 then gap_left <= gap_left - 1; end if;
                else
                    ms_div <= ms_div + 1;
                end if;
                if kf_empty = '0' and gap_left = 0 and kf_pop = '0' then
                    kf_pop <= '1';
                    if ev_row <= 10 then keys_i(ev_col*11 + ev_row) <= kf_dout(7); end if;
                    gap_left <= key_gap; ms_div <= 0;
                end if;

                -- watchdog
                if request_seen = '1' then
                    wdog <= 0; link_up_i <= '1';
                elsif wdog = KEY_WDOG then
                    keys_i <= (others => '0'); key_clear <= '1'; link_up_i <= '0';
                else
                    wdog <= wdog + 1;
                end if;

                if bus_we = '1' then
                    if in_mat = '1' then
                        if bus_addr(0) = '1' then
                            keys_i(mcol*11 + 10 downto mcol*11 + 8) <= bus_wdata(2 downto 0);
                        else
                            keys_i(mcol*11 + 7 downto mcol*11) <= bus_wdata;
                        end if;
                    else
                        case bus_addr is
                            when A_STATUS =>
                                if bus_wdata(1) = '1' then ovr1 <= '0'; end if;
                                if bus_wdata(2) = '1' then ovr2 <= '0'; end if;
                                if bus_wdata(3) = '1' then bad_seen <= '0'; end if;
                            when A_CTRL =>
                                if bus_wdata(0) = '1' then emu_reset_i <= '1'; end if;
                            when A_BAUDL => baud_reg(7 downto 0)  <= unsigned(bus_wdata);
                            when A_BAUDH => baud_reg(15 downto 8) <= unsigned(bus_wdata);
                            when A_KGAP  => key_gap <= unsigned(bus_wdata);
                            when A_KCLR  => keys_i <= (others => '0'); key_clear <= '1';
                            when others  => null;
                        end case;
                    end if;
                end if;
            end if;
        end if;
    end process;
end architecture;
