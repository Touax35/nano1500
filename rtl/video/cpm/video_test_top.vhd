-- SPDX-License-Identifier: GPL-3.0-or-later
-- Test of the screen alone: it writes numbered lines to the terminal, four lines a second.
-- tools/synth_cpm.sh video
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity video_test_top is
    generic (VIDEO_MODE : natural := 0);
    port (
        clk        : in  std_logic;
        btn_rst    : in  std_logic;
        tmds_clk_p : out std_logic;
        tmds_clk_n : out std_logic;
        tmds_d_p   : out std_logic_vector(2 downto 0);
        tmds_d_n   : out std_logic_vector(2 downto 0)
    );
end entity;

architecture rtl of video_test_top is
    signal pix_clk, pix_rst, ready, wr : std_logic;
    signal vaddr : std_logic_vector(10 downto 0);
    signal vdata, data : std_logic_vector(7 downto 0);
    signal first_row, cursor_row : std_logic_vector(4 downto 0);
    signal cursor_col : std_logic_vector(6 downto 0);
    signal wait_cnt : unsigned(22 downto 0) := (others => '0');
    signal idx  : unsigned(6 downto 0) := (others => '0');   -- position in the line
    signal line : unsigned(5 downto 0) := (others => '0');
    signal busy : std_logic := '0';
begin
    u_term : entity work.terminal
        port map (clk => clk, rst => btn_rst, wr => wr, data => data, ready => ready,
                  first_row => first_row, cursor_col => cursor_col, cursor_row => cursor_row,
                  vclk => pix_clk, vaddr => vaddr, vdata => vdata);

    u_hdmi : entity work.text_hdmi
        generic map (VIDEO_MODE => VIDEO_MODE)
        port map (clk_27m => clk, reset => btn_rst, pix_clk => pix_clk, pix_rst => pix_rst,
                  vram_addr => vaddr, vram_data => vdata, first_row => first_row,
                  cursor_col => cursor_col, cursor_row => cursor_row, cursor_on => '1', frame_tick => open,
                  tmds_clk_p => tmds_clk_p, tmds_clk_n => tmds_clk_n, tmds_d_p => tmds_d_p, tmds_d_n => tmds_d_n);

    -- a line: CR LF, then 70 characters that start one further each time
    data <= x"0D" when idx = 0 else
            x"0A" when idx = 1 else
            std_logic_vector(to_unsigned(33 + (to_integer(idx) - 2 + to_integer(line)) mod 94, 8));
    wr <= busy and ready;

    process (clk) begin
        if rising_edge(clk) then
            wait_cnt <= wait_cnt + 1;
            if wait_cnt = 0 then busy <= '1'; end if;
            if wr = '1' then
                if idx = 71 then idx <= (others => '0'); line <= line + 1; busy <= '0';
                else idx <= idx + 1; end if;
            end if;
        end if;
    end process;
end architecture;
