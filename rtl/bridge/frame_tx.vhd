-- SPDX-License-Identifier: GPL-3.0-or-later
-- Frame transmitter: SYNC TYPE LEN_HI LEN_LO PAYLOAD CRC_HI CRC_LO.
-- Pulse start with f_type/f_len; payload byte i is read from pl_data. pl_idx = i comes at
-- least two clocks before that, so the memory behind it can have a registered read.
-- done pulses at the end.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.kvm_pkg.all;

entity frame_tx is
    port (
        clk      : in  std_logic;
        rst      : in  std_logic;
        start    : in  std_logic;
        f_type   : in  std_logic_vector(7 downto 0);
        f_len    : in  std_logic_vector(15 downto 0);
        pl_idx   : out std_logic_vector(15 downto 0);
        pl_data  : in  std_logic_vector(7 downto 0);
        tx_data  : out std_logic_vector(7 downto 0);
        tx_start : out std_logic;
        tx_busy  : in  std_logic;
        busy     : out std_logic;
        done     : out std_logic
    );
end entity;

architecture rtl of frame_tx is
    signal pos     : unsigned(16 downto 0) := (others => '0');
    signal crc     : std_logic_vector(15 downto 0) := x"FFFF";
    signal t       : std_logic_vector(7 downto 0) := (others => '0');
    signal l       : std_logic_vector(15 downto 0) := (others => '0');
    signal ph      : unsigned(1 downto 0) := (others => '0');
    signal idx_r   : unsigned(15 downto 0) := x"FFFC";   -- = pos - 4, or pos - 3 after the byte is taken
    signal busy_i  : std_logic := '0';
    signal crc_pos : unsigned(16 downto 0);
    signal cur     : std_logic_vector(7 downto 0);
begin
    crc_pos <= to_unsigned(4, 17) + resize(unsigned(l), 17);
    cur <= x"7E"            when pos = 0 else
           t                when pos = 1 else
           l(15 downto 8)   when pos = 2 else
           l(7 downto 0)    when pos = 3 else
           pl_data          when pos < crc_pos else
           crc(15 downto 8) when pos = crc_pos else
           crc(7 downto 0);
    pl_idx <= std_logic_vector(idx_r);
    busy   <= busy_i;

    process (clk) begin
        if rising_edge(clk) then
            done <= '0';
            if rst = '1' then
                busy_i <= '0'; tx_start <= '0'; ph <= (others => '0'); pos <= (others => '0');
                crc <= x"FFFF"; t <= (others => '0'); l <= (others => '0');
                tx_data <= (others => '0'); idx_r <= x"FFFC";
            elsif busy_i = '0' then
                if start = '1' then
                    busy_i <= '1'; pos <= (others => '0'); ph <= (others => '0');
                    t <= f_type; l <= f_len; crc <= x"FFFF";
                    idx_r <= x"FFFC";
                end if;
            else
                case ph is
                    when "00" =>
                        tx_data  <= cur;
                        tx_start <= '1';
                        if pos >= 1 and pos < crc_pos then crc <= crc16_upd(crc, cur); end if;
                        ph <= "01";
                    when "01" =>
                        tx_start <= '0'; ph <= "10"; idx_r <= idx_r + 1;
                    when others =>
                        if tx_busy = '0' then
                            ph <= "00";
                            if pos = crc_pos + 1 then
                                busy_i <= '0'; done <= '1';
                            else
                                pos <= pos + 1;
                            end if;
                        end if;
                end case;
            end if;
        end if;
    end process;
end architecture;
