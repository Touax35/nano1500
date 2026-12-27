-- SPDX-License-Identifier: GPL-3.0-or-later
-- The host end of the KVM1500 UART link, for testbenches: it sends a REQUEST frame and reads the
-- REPLY. Used by tb_bridge_uart (bridge and stub) and sim/tb_nano_top.vhd (the real top level).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kvm_pkg.all;

package uart_host_pkg is
    subtype byte_t is std_logic_vector(7 downto 0);
    constant WR : byte_t := x"00";
    constant RD : byte_t := x"40";
    constant WS : byte_t := x"80";
    constant RS : byte_t := x"C0";
    type buf_t is array (0 to 1023) of byte_t;

    -- bytes received from the FPGA: the testbench fills it from a uart_rx, transact drains it
    type rx_log_t is protected
        procedure put(b : byte_t);
        impure function size return natural;
        impure function byte_at(i : natural) return byte_t;
    end protected;

    function b8(i : integer) return byte_t;
    procedure req_begin(tag : integer; variable hp : inout buf_t; variable hl : inout natural);
    procedure op_hdr(o : byte_t; a : std_logic_vector(15 downto 0); c : integer;
                     variable hp : inout buf_t; variable hl : inout natural);
    procedure op_byte(b : byte_t; variable hp : inout buf_t; variable hl : inout natural);
    -- Sends the request and waits for the reply. qr: read index in rx_log. ok: CRC and type right.
    procedure transact(constant bit_t : in time; signal tx : out std_logic;
                       variable hp : in buf_t; variable hl : in natural; variable qr : inout natural;
                       variable rp : inout buf_t; variable rl : out natural; variable ok : out boolean;
                       variable rx_log : inout rx_log_t);
end package;

package body uart_host_pkg is
    type rx_log_t is protected body
        type b_arr is array (0 to 4095) of byte_t;
        variable bs : b_arr;
        variable n  : natural := 0;
        procedure put(b : byte_t) is begin bs(n) := b; n := n + 1; end procedure;
        impure function size return natural is begin return n; end function;
        impure function byte_at(i : natural) return byte_t is begin return bs(i); end function;
    end protected body;

    function b8(i : integer) return byte_t is
    begin return std_logic_vector(to_unsigned(i mod 256, 8)); end function;

    procedure req_begin(tag : integer; variable hp : inout buf_t; variable hl : inout natural) is
    begin hp(0) := b8(tag); hl := 1; end procedure;

    procedure op_hdr(o : byte_t; a : std_logic_vector(15 downto 0); c : integer;
                     variable hp : inout buf_t; variable hl : inout natural) is
    begin
        hp(hl) := o; hp(hl+1) := a(15 downto 8); hp(hl+2) := a(7 downto 0);
        hp(hl+3) := b8(c); hl := hl + 4;
    end procedure;

    procedure op_byte(b : byte_t; variable hp : inout buf_t; variable hl : inout natural) is
    begin hp(hl) := b; hl := hl + 1; end procedure;

    procedure transact(constant bit_t : in time; signal tx : out std_logic;
                       variable hp : in buf_t; variable hl : in natural; variable qr : inout natural;
                       variable rp : inout buf_t; variable rl : out natural; variable ok : out boolean;
                       variable rx_log : inout rx_log_t) is
        variable b, h, l, chi, clo, rt : byte_t;
        variable c, lv : std_logic_vector(15 downto 0);
        variable len : natural;

        procedure send_byte(d : byte_t) is
        begin
            tx <= '0'; wait for bit_t;
            for i in 0 to 7 loop tx <= d(i); wait for bit_t; end loop;
            tx <= '1'; wait for bit_t;
        end procedure;
        -- the next received byte, or XX after 40 ms
        procedure pop(d : out byte_t) is
            variable t : natural := 0;
        begin
            while qr = rx_log.size and t < 40000 loop wait for 1 us; t := t + 1; end loop;
            if qr = rx_log.size then d := (others => 'X'); else d := rx_log.byte_at(qr); qr := qr + 1; end if;
        end procedure;
    begin
        lv := std_logic_vector(to_unsigned(hl, 16));
        c := crc16_upd(crc16_upd(crc16_upd(x"FFFF", x"01"), lv(15 downto 8)), lv(7 downto 0));
        for i in 0 to hl - 1 loop c := crc16_upd(c, hp(i)); end loop;
        send_byte(x"7E"); send_byte(x"01"); send_byte(lv(15 downto 8)); send_byte(lv(7 downto 0));
        for i in 0 to hl - 1 loop send_byte(hp(i)); end loop;
        send_byte(c(15 downto 8)); send_byte(c(7 downto 0));

        pop(b);
        while b /= x"7E" and not is_x(b) loop pop(b); end loop;
        pop(rt); pop(h); pop(l);
        if is_x(h) or is_x(l) then len := 0; else len := to_integer(unsigned(std_logic_vector'(h & l))); end if;
        c := crc16_upd(crc16_upd(crc16_upd(x"FFFF", rt), h), l);
        for i in 0 to len - 1 loop pop(rp(i)); c := crc16_upd(c, rp(i)); end loop;
        pop(chi); pop(clo);
        rl := len;
        ok := std_logic_vector'(chi & clo) = c and rt = x"81";
    end procedure;
end package body;
