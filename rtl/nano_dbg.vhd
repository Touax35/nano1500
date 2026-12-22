-- SPDX-License-Identifier: GPL-3.0-or-later
-- Debug registers of the PC-1500 board on the sideband bus of the KVM1500 bridge.
--
-- A sample is taken at each rising edge of pOS: the address bus, R/W and the data bus. The first
-- TRACE_LEN samples after a reset are kept. The testbench of the simulation records the same
-- samples, so the two traces can be compared (tools/trace.py).
--
-- Host addresses (sideband 0x8000 + sb_addr), all bytes, big-endian where a value has more:
--   0x8100  STATUS    b0 = capturing, b1 = trace full. Any write arms a new capture.
--   0x8102  COUNT     2 bytes: samples in the trace (at most TRACE_LEN)
--   0x8104  POS_CNT   4 bytes: pOS periods since the reset
--   0x8108  LIVE_AD   2 bytes: address bus now
--   0x810A  LIVE_DO   data bus now
--   0x810B  LIVE_RW   b0 = R/W ('1' = read)
--   0x9000  TRACE     4 bytes per sample: AD high, AD low, DO, flags (b0 = R/W). Sample n at
--                     0x9000 + 4 * n. Flags b1 = PV, b2 = PU, b3 = DISP (the CPU pins).
--   0x8110  SKIP      4 bytes, read/write: the trace starts at this pOS period (default 0)
--   0x8114  TRIG      2 bytes, read/write: trigger address. 0x8116 b0 = 1 turns it on: the trace then
--                     starts at the first read cycle of this address after a write to STATUS (or
--                     after a reset), and the trigger sample is sample 0. SKIP is not used.
--   0xA000  CHKLOG    4 bytes per entry: entry i is the checksum of all samples up to pOS period
--                     1024 * (i + 1), i = 0..2047. The checksum is chk = rotl (chk, 5) xor sample
--                     (sample = the 4 trace bytes), from the reset. To find where the board leaves
--                     the simulation, compare the two logs, then read the trace with SKIP set.
-- Sideband addresses (sb_addr, 15 bits): 0x0100 + n for the registers, 0x1000 + 4 * n for the trace,
-- 0x2000 + 4 * i for CHKLOG.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity nano_dbg is
    generic (
        TRACE_LEN : positive := 1024;                     -- a power of 2
        SKIP_DEF  : natural  := 0                         -- the reset value of SKIP
    );
    port (
        clk      : in  std_logic;
        rst      : in  std_logic;                         -- the board reset: arms a capture
        pos      : in  std_logic;                         -- pOS of the LH5801
        ad       : in  std_logic_vector(15 downto 0);
        rw       : in  std_logic;
        dq       : in  std_logic_vector(7 downto 0);
        fl       : in  std_logic_vector(2 downto 0) := "000";   -- DISP, PU, PV
        sb_addr  : in  std_logic_vector(14 downto 0);
        sb_we    : in  std_logic;
        sb_wdata : in  std_logic_vector(7 downto 0);
        sb_re    : in  std_logic;
        sb_rdata : out std_logic_vector(7 downto 0);      -- valid one clk after the address
        sb_sel   : out std_logic                          -- '1' = this block owns sb_rdata
    );
end entity;

architecture rtl of nano_dbg is
    constant AW : positive := 10;                         -- log2 (TRACE_LEN)
    type trace_t is array (0 to TRACE_LEN - 1) of std_logic_vector(31 downto 0);
    signal trace   : trace_t := (others => (others => '0'));
    signal wp      : unsigned(AW downto 0) := (others => '0');   -- one more bit: full when wp = TRACE_LEN
    signal pos_q   : std_logic := '0';
    signal cnt     : unsigned(31 downto 0) := (others => '0');
    signal arm     : std_logic := '1';
    signal q       : std_logic_vector(31 downto 0) := (others => '0');
    signal sel_q   : unsigned(1 downto 0) := (others => '0');
    signal reg_q   : std_logic_vector(7 downto 0) := (others => '0');
    signal in_trace_q, in_reg_q : std_logic := '0';
    signal full    : std_logic;
    signal skip    : unsigned(31 downto 0) := to_unsigned(SKIP_DEF, 32);
    signal trig    : std_logic_vector(15 downto 0) := (others => '0');
    signal trig_en : std_logic := '0';
    signal hit     : std_logic := '0';                    -- the trigger address was seen
    signal chk     : std_logic_vector(31 downto 0) := (others => '0');
    type chklog_t is array (0 to 2047) of std_logic_vector(31 downto 0);
    signal chklog  : chklog_t := (others => (others => '0'));
    signal cq      : std_logic_vector(31 downto 0) := (others => '0');
    signal in_chk_q : std_logic := '0';
begin
    assert TRACE_LEN = 1024 report "nano_dbg: AW is for 1024 samples" severity failure;
    full <= wp(AW);

    process (clk)
        variable n : natural;
        variable w, c : std_logic_vector(31 downto 0);
        variable go   : boolean;
    begin
        if rising_edge(clk) then
            pos_q <= pos;
            if sb_we = '1' and sb_addr(14 downto 5) = "0000001000" then   -- SKIP, 0x0110-0x0113, TRIG, 0x0114-0x0116
                case sb_addr(4 downto 0) is
                    when "10000" => skip(31 downto 24) <= unsigned(sb_wdata);
                    when "10001" => skip(23 downto 16) <= unsigned(sb_wdata);
                    when "10010" => skip(15 downto 8)  <= unsigned(sb_wdata);
                    when "10011" => skip(7 downto 0)   <= unsigned(sb_wdata);
                    when "10100" => trig(15 downto 8)  <= sb_wdata;
                    when "10101" => trig(7 downto 0)   <= sb_wdata;
                    when "10110" => trig_en            <= sb_wdata(0);
                    when others  => null;
                end case;
            end if;
            if rst = '1' or (sb_we = '1' and sb_addr = "000000100000000") then
                wp <= (others => '0');
                cnt <= (others => '0');
                chk <= (others => '0');
                hit <= '0';
            elsif pos = '1' and pos_q = '0' then
                w := ad & dq & "0000" & fl & rw;
                c := chk(26 downto 0) & chk(31 downto 27);
                c := c xor w;
                chk <= c;
                cnt <= cnt + 1;
                if trig_en = '1' then
                    go := hit = '1' or (ad = trig and rw = '1');
                    if go then hit <= '1'; end if;
                else
                    go := cnt >= skip;
                end if;
                if full = '0' and go then
                    trace(to_integer(wp(AW - 1 downto 0))) <= w;
                    wp <= wp + 1;
                end if;
                if cnt(9 downto 0) = "1111111111" and cnt(31 downto 10) < 2048 then
                    chklog(to_integer(cnt(20 downto 10))) <= c;
                end if;
            end if;

            -- reads: registered, valid one clk after the address
            q <= trace(to_integer(unsigned(sb_addr(AW + 1 downto 2))));
            cq <= chklog(to_integer(unsigned(sb_addr(12 downto 2))));
            in_chk_q <= '1' when sb_addr(14 downto 13) = "01" else '0';
            sel_q <= unsigned(sb_addr(1 downto 0));
            in_trace_q <= '1' when sb_addr(14 downto 12) = "001" else '0';
            in_reg_q   <= '1' when sb_addr(14 downto 8) = "0000001" else '0';
            n := to_integer(unsigned(sb_addr(4 downto 0)));
            case n is
                when 0  => reg_q <= "000000" & full & not full;
                when 2  => reg_q <= "00000" & std_logic_vector(wp(10 downto 8));
                when 3  => reg_q <= std_logic_vector(wp(7 downto 0));
                when 4  => reg_q <= std_logic_vector(cnt(31 downto 24));
                when 5  => reg_q <= std_logic_vector(cnt(23 downto 16));
                when 6  => reg_q <= std_logic_vector(cnt(15 downto 8));
                when 7  => reg_q <= std_logic_vector(cnt(7 downto 0));
                when 8  => reg_q <= ad(15 downto 8);
                when 9  => reg_q <= ad(7 downto 0);
                when 10 => reg_q <= dq;
                when 11 => reg_q <= "0000000" & rw;
                when 16 => reg_q <= std_logic_vector(skip(31 downto 24));
                when 17 => reg_q <= std_logic_vector(skip(23 downto 16));
                when 18 => reg_q <= std_logic_vector(skip(15 downto 8));
                when 19 => reg_q <= std_logic_vector(skip(7 downto 0));
                when 20 => reg_q <= trig(15 downto 8);
                when 21 => reg_q <= trig(7 downto 0);
                when 22 => reg_q <= "0000000" & trig_en;
                when others => reg_q <= x"00";
            end case;
        end if;
    end process;

    process (all)
        variable tb, cb : std_logic_vector(7 downto 0);
    begin
        case sel_q is
            when "00"   => tb := q(31 downto 24);
            when "01"   => tb := q(23 downto 16);
            when "10"   => tb := q(15 downto 8);
            when others => tb := q(7 downto 0);
        end case;
        case sel_q is
            when "00"   => cb := cq(31 downto 24);
            when "01"   => cb := cq(23 downto 16);
            when "10"   => cb := cq(15 downto 8);
            when others => cb := cq(7 downto 0);
        end case;
        if in_trace_q = '1' then sb_rdata <= tb;
        elsif in_chk_q = '1' then sb_rdata <= cb;
        elsif in_reg_q = '1' then sb_rdata <= reg_q;
        else sb_rdata <= x"00";
        end if;
    end process;
    sb_sel <= in_trace_q or in_reg_q or in_chk_q;
end architecture;
