-- SPDX-License-Identifier: GPL-3.0-or-later
-- ============================================================================
-- text_display: video timing and character generator of text_hdmi.
--
-- Screen RAM: one byte a character, COLS x ROWS, read with clk (the data come one clk after the
-- address). The line that is shown at the top is line first_row of the RAM: screen line r is RAM
-- line (first_row + r) mod ROWS, at address line * COLS + column. A scroll only changes first_row.
-- Bits 6..0 are the ASCII code. With INVERSE_BIT7, bit 7 shows the character in reverse video.
--
-- A character cell is 10 x 20 pixels: the 8 x 8 font with each line doubled, one pixel left and
-- right, two above and below. The text is centered in the active area.
-- cursor_col and cursor_row are screen positions. The cursor blinks at about 2 Hz.
-- frame_tick is high for one clk at the start of each vertical blanking.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.font_pkg.all;

entity text_display is
    generic (
        H_ACTIVE : positive := 800;
        H_FRONT  : positive := 40;
        H_SYNC   : positive := 128;
        H_BACK   : positive := 88;
        V_ACTIVE : positive := 480;
        V_FRONT  : positive := 10;
        V_SYNC   : positive := 2;
        V_BACK   : positive := 33;
        HS_POL   : std_logic := '0';
        VS_POL   : std_logic := '0';
        COLS     : positive := 80;
        ROWS     : positive := 24;
        ADDR_W   : positive := 11;
        INVERSE_BIT7 : boolean := true;
        FG_COLOR : std_logic_vector(23 downto 0) := x"33FF66";
        BG_COLOR : std_logic_vector(23 downto 0) := x"001004"
    );
    port (
        clk        : in  std_logic;
        rst        : in  std_logic;
        vram_addr  : out std_logic_vector(ADDR_W-1 downto 0);
        vram_data  : in  std_logic_vector(7 downto 0);
        first_row  : in  std_logic_vector(4 downto 0);
        cursor_col : in  std_logic_vector(6 downto 0);
        cursor_row : in  std_logic_vector(4 downto 0);
        cursor_on  : in  std_logic;
        frame_tick : out std_logic;
        rgb        : out std_logic_vector(23 downto 0);
        hs         : out std_logic;
        vs         : out std_logic;
        de         : out std_logic
    );
end entity;

architecture rtl of text_display is
    constant CW : natural := 10;
    constant CH : natural := 20;
    constant H_TOTAL : natural := H_ACTIVE + H_FRONT + H_SYNC + H_BACK;
    constant V_TOTAL : natural := V_ACTIVE + V_FRONT + V_SYNC + V_BACK;
    constant X0 : natural := (H_ACTIVE - COLS * CW) / 2;
    constant Y0 : natural := (V_ACTIVE - ROWS * CH) / 2;

    signal x : natural range 0 to H_TOTAL - 1 := 0;
    signal y : natural range 0 to V_TOTAL - 1 := 0;
    signal col  : natural range 0 to COLS - 1 := 0;
    signal px   : natural range 0 to CW - 1 := 0;
    signal row  : natural range 0 to ROWS - 1 := 0;     -- screen line
    signal py   : natural range 0 to CH - 1 := 0;
    signal line : natural range 0 to ROWS - 1 := 0;     -- RAM line of the screen line
    signal base : natural range 0 to ROWS * COLS - 1 := 0;
    signal in_x, in_y : std_logic := '0';
    signal blink : unsigned(4 downto 0) := (others => '0');

    -- pipeline: s0 address, s1 character from the RAM, s2 font byte, then the pixel
    type pipe_t is record
        de, hs, vs, text, cur : std_logic;
        px : natural range 0 to CW - 1;
        py : natural range 0 to CH - 1;
    end record;
    constant PIPE0 : pipe_t := ('0', not HS_POL, not VS_POL, '0', '0', 0, 0);
    signal s0, s1, s2 : pipe_t := PIPE0;
    signal bits : std_logic_vector(7 downto 0) := (others => '0');
    signal inv  : std_logic := '0';
    signal rom  : font_t := font_image;
begin
    timing : process (clk)
        variable first : natural range 0 to ROWS - 1;
    begin
        if rising_edge(clk) then
            frame_tick <= '0';
            if unsigned(first_row) < ROWS then first := to_integer(unsigned(first_row)); else first := 0; end if;

            if x = H_TOTAL - 1 then
                x <= 0;
                if y = V_TOTAL - 1 then y <= 0; else y <= y + 1; end if;
                -- vertical cell counters, for the next line
                if y = V_TOTAL - 1 then
                    in_y <= '0'; row <= 0; py <= 0; line <= first; base <= first * COLS;
                elsif in_y = '1' then
                    if py = CH - 1 then
                        py <= 0;
                        if row = ROWS - 1 then
                            in_y <= '0';
                        else
                            row <= row + 1;
                            if line = ROWS - 1 then line <= 0; base <= 0;
                            else line <= line + 1; base <= base + COLS; end if;
                        end if;
                    else
                        py <= py + 1;
                    end if;
                end if;
                if y + 1 = Y0 or (Y0 = 0 and y = V_TOTAL - 1) then
                    in_y <= '1'; row <= 0; py <= 0; line <= first; base <= first * COLS;
                end if;
                if y = V_ACTIVE - 1 then frame_tick <= '1'; blink <= blink + 1; end if;
            else
                x <= x + 1;
            end if;

            -- horizontal cell counters: in_x is high while x is in the text
            if (X0 > 0 and x = X0 - 1) or (X0 = 0 and x = H_TOTAL - 1) then
                in_x <= '1'; col <= 0; px <= 0;
            elsif in_x = '1' then
                if px = CW - 1 then
                    px <= 0;
                    if col = COLS - 1 then in_x <= '0'; else col <= col + 1; end if;
                else
                    px <= px + 1;
                end if;
            end if;

            if rst = '1' then x <= 0; y <= 0; in_x <= '0'; in_y <= '0'; end if;
        end if;
    end process;

    vram_addr <= std_logic_vector(to_unsigned(base + col, ADDR_W));

    s0.de   <= '1' when x < H_ACTIVE and y < V_ACTIVE else '0';
    s0.hs   <= HS_POL when x >= H_ACTIVE + H_FRONT and x < H_ACTIVE + H_FRONT + H_SYNC else not HS_POL;
    s0.vs   <= VS_POL when y >= V_ACTIVE + V_FRONT and y < V_ACTIVE + V_FRONT + V_SYNC else not VS_POL;
    s0.text <= in_x and in_y;
    s0.cur  <= '1' when cursor_on = '1' and blink(4) = '0'
                        and col = to_integer(unsigned(cursor_col)) and row = to_integer(unsigned(cursor_row)) else '0';
    s0.px   <= px;
    s0.py   <= py;

    pixels : process (clk)
        variable fa   : unsigned(9 downto 0);
        variable on_p : std_logic;
    begin
        if rising_edge(clk) then
            s1 <= s0;
            -- s1: vram_data is the character of s0
            fa := unsigned(vram_data(6 downto 0)) & to_unsigned(((s1.py + CH - 2) mod CH / 2) mod 8, 3);
            bits <= rom(to_integer(fa));
            if INVERSE_BIT7 then inv <= vram_data(7); else inv <= '0'; end if;
            s2 <= s1;
            -- s2: the pixel
            on_p := '0';
            if s2.px >= 1 and s2.px <= 8 and s2.py >= 2 and s2.py <= 17 then on_p := bits(s2.px - 1); end if;
            on_p := (on_p xor inv xor s2.cur) and s2.text;
            if s2.de = '0' then rgb <= (others => '0');
            elsif on_p = '1' then rgb <= FG_COLOR;
            else rgb <= BG_COLOR; end if;
            de <= s2.de; hs <= s2.hs; vs <= s2.vs;
        end if;
    end process;
end architecture;
