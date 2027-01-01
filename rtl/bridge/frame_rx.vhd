-- SPDX-License-Identifier: GPL-3.0-or-later
-- Frame receiver: SYNC(0x7E) TYPE LEN_HI LEN_LO PAYLOAD[LEN] CRC16(hi,lo).
-- CRC-16/CCITT-FALSE over TYPE, LEN and PAYLOAD. Payload is kept in a
-- 512-byte buffer readable through rd_addr/rd_data (combinational). With BLOCK_RAM = true the
-- buffer has a registered read and maps to block RAM: rd_next must then be the value that rd_addr
-- has one clock later, and rd_data is still the byte at rd_addr.
-- frm_valid pulses on a good CRC; the buffer stays stable until the next
-- frame's payload starts (at least 4 byte times later).
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kvm_pkg.all;

entity frame_rx is
    generic (
        TIMEOUT : natural  := 54000;   -- max clocks between bytes inside a frame
        MAXLEN  : positive := 512;
        BLOCK_RAM : boolean := false
    );
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;
        rx_data   : in  std_logic_vector(7 downto 0);
        rx_valid  : in  std_logic;
        frm_valid : out std_logic;
        frm_type  : out std_logic_vector(7 downto 0);
        frm_len   : out std_logic_vector(15 downto 0);
        rd_addr   : in  std_logic_vector(8 downto 0);
        rd_next   : in  std_logic_vector(8 downto 0);
        rd_data   : out std_logic_vector(7 downto 0);
        bad       : out std_logic      -- pulse: CRC error, oversize or timeout
    );
end entity;

architecture rtl of frame_rx is
    type buf_t is array (0 to 511) of std_logic_vector(7 downto 0);
    signal pbuf : buf_t := (others => (others => '0'));

    type state_t is (S_HUNT, S_TYPE, S_LENH, S_LENL, S_PAY, S_CRCH, S_CRCL);
    signal st   : state_t := S_HUNT;
    signal idx  : unsigned(15 downto 0) := (others => '0');
    signal crc  : std_logic_vector(15 downto 0) := x"FFFF";
    signal crch : std_logic_vector(7 downto 0) := (others => '0');
    signal tmo  : natural := 0;
    signal len_i : std_logic_vector(15 downto 0) := (others => '0');
begin
    g_lut : if not BLOCK_RAM generate
        rd_data <= pbuf(to_integer(unsigned(rd_addr)));
    end generate g_lut;
    g_block : if BLOCK_RAM generate
        process (clk) begin
            if rising_edge(clk) then rd_data <= pbuf(to_integer(unsigned(rd_next))); end if;
        end process;
    end generate g_block;
    frm_len <= len_i;

    process (clk) begin
        if rising_edge(clk) then
            if st = S_PAY and rx_valid = '1' then
                pbuf(to_integer(idx(8 downto 0))) <= rx_data;
            end if;
        end if;
    end process;

    process (clk)
        variable plen : unsigned(15 downto 0);
    begin
        if rising_edge(clk) then
            frm_valid <= '0';
            bad       <= '0';
            if rst = '1' then
                st <= S_HUNT; idx <= (others => '0'); crc <= x"FFFF"; tmo <= 0;
                frm_type <= (others => '0'); len_i <= (others => '0'); crch <= (others => '0');
            else
                if rx_valid = '1' or st = S_HUNT then
                    tmo <= 0;
                elsif tmo = TIMEOUT then
                    st <= S_HUNT; bad <= '1'; tmo <= 0;
                else
                    tmo <= tmo + 1;
                end if;

                if rx_valid = '1' then
                    case st is
                        when S_HUNT =>
                            if rx_data = x"7E" then st <= S_TYPE; crc <= x"FFFF"; end if;
                        when S_TYPE =>
                            frm_type <= rx_data; crc <= crc16_upd(crc, rx_data); st <= S_LENH;
                        when S_LENH =>
                            len_i(15 downto 8) <= rx_data; crc <= crc16_upd(crc, rx_data); st <= S_LENL;
                        when S_LENL =>
                            len_i(7 downto 0) <= rx_data; crc <= crc16_upd(crc, rx_data);
                            idx <= (others => '0');
                            plen := unsigned(std_logic_vector'(len_i(15 downto 8) & rx_data));
                            if plen > MAXLEN then
                                st <= S_HUNT; bad <= '1';
                            elsif plen = 0 then
                                st <= S_CRCH;
                            else
                                st <= S_PAY;
                            end if;
                        when S_PAY =>
                            crc <= crc16_upd(crc, rx_data);
                            idx <= idx + 1;
                            if idx = unsigned(len_i) - 1 then st <= S_CRCH; end if;
                        when S_CRCH =>
                            crch <= rx_data; st <= S_CRCL;
                        when S_CRCL =>
                            if (crch & rx_data) = crc then frm_valid <= '1';
                            else bad <= '1';
                            end if;
                            st <= S_HUNT;
                    end case;
                end if;
            end if;
        end if;
    end process;
end architecture;
