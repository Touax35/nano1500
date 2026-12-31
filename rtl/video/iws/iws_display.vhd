-- SPDX-License-Identifier: GPL-3.0-or-later
-- ============================================================================
-- iws_display: the picture of the IWS Video Interface (pc1500/devices/iws).
-- Video timing and character generator, on the pixel clock. The memories are in
-- iws_video: this unit gives an address and reads the data one clk later.
--
-- A cell is 8 dots wide and R9 + 1 scan lines high (11 with the ROM). A scan line
-- is shown twice. A dot is 2 pixels wide, or 4 in the 40 column mode (D400 bit 0).
-- With 80 x 25 cells the text is 1280 x 550 pixels, centered down in 1280 x 720.
--
-- A dot is on when the text character (font EPROM, set chosen by D400 bit 2) or
-- the graphics character (user character RAM, scan lines 0 to 9) has it. The color
-- byte of the cell gives background (high nibble) and foreground (low nibble) as
-- IRGB. A color byte of 00 shows the default colors: the ROM leaves 00 in the color
-- RAM after its start, and on a monochrome output the color RAM is not seen.
-- D400 bit 1 swaps foreground and background. The cursor of the CRT controller
-- (R10, R11, R14, R15) swaps them too, in its cell.
--
-- The registers come from another clock. They are taken at the start of each
-- vertical blanking.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity iws_display is
    generic (
        H_ACTIVE : positive := 1280;
        H_FRONT  : positive := 110;
        H_SYNC   : positive := 40;
        H_BACK   : positive := 220;
        V_ACTIVE : positive := 720;
        V_FRONT  : positive := 5;
        V_SYNC   : positive := 5;
        V_BACK   : positive := 20;
        HS_POL   : std_logic := '1';
        VS_POL   : std_logic := '1';
        Y0       : natural := 85;                      -- first line of the text
        BLINK_BIT : natural range 0 to 3 := 3;         -- frame counter bit of the fast blink
        FG_COLOR : std_logic_vector(23 downto 0) := x"E0E0E0";
        BG_COLOR : std_logic_vector(23 downto 0) := x"000000"
    );
    port (
        clk        : in  std_logic;
        rst        : in  std_logic;
        -- memories of iws_video
        v_cell     : out std_logic_vector(10 downto 0);
        v_text     : in  std_logic_vector(7 downto 0);
        v_color    : in  std_logic_vector(7 downto 0);
        v_graph    : in  std_logic_vector(7 downto 0);
        v_font_a   : out std_logic_vector(12 downto 0);
        v_font_d   : in  std_logic_vector(7 downto 0);
        v_user_a   : out std_logic_vector(11 downto 0);
        v_user_d   : in  std_logic_vector(7 downto 0);
        -- registers of iws_video
        mode       : in  std_logic_vector(2 downto 0);
        crtc_r1    : in  std_logic_vector(7 downto 0);
        crtc_r6    : in  std_logic_vector(6 downto 0);
        crtc_r9    : in  std_logic_vector(4 downto 0);
        crtc_r10   : in  std_logic_vector(6 downto 0);
        crtc_r11   : in  std_logic_vector(4 downto 0);
        crtc_start  : in std_logic_vector(13 downto 0);
        crtc_cursor : in std_logic_vector(13 downto 0);
        frame_tick : out std_logic;
        rgb        : out std_logic_vector(23 downto 0);
        hs         : out std_logic;
        vs         : out std_logic;
        de         : out std_logic
    );
end entity;

architecture rtl of iws_display is
    constant H_TOTAL : natural := H_ACTIVE + H_FRONT + H_SYNC + H_BACK;
    constant V_TOTAL : natural := V_ACTIVE + V_FRONT + V_SYNC + V_BACK;

    type regs_t is record
        mode   : std_logic_vector(2 downto 0);
        r1     : std_logic_vector(7 downto 0);
        r6     : std_logic_vector(6 downto 0);
        r9     : std_logic_vector(4 downto 0);
        r10    : std_logic_vector(6 downto 0);
        r11    : std_logic_vector(4 downto 0);
        start  : std_logic_vector(13 downto 0);
        cursor : std_logic_vector(13 downto 0);
    end record;
    constant REGS0 : regs_t := ("000", x"50", "0011001", "01010", "0100000", "00000",
                                (others => '0'), (others => '0'));
    signal sync1, sync2, regs : regs_t := REGS0;

    signal x : natural range 0 to H_TOTAL - 1 := 0;
    signal y : natural range 0 to V_TOTAL - 1 := 0;
    signal in_x, in_y : std_logic := '0';
    signal dot  : natural range 0 to 7 := 0;           -- dot of the cell
    signal sub  : natural range 0 to 3 := 0;           -- pixel of the dot
    signal col  : natural range 0 to 255 := 0;
    signal row  : natural range 0 to 127 := 0;
    signal ra   : unsigned(4 downto 0) := (others => '0');   -- scan line of the row
    signal twice : std_logic := '0';                   -- second copy of the scan line
    signal base : unsigned(13 downto 0) := (others => '0');  -- CRT address of the row
    signal ma   : unsigned(13 downto 0);
    signal frames : unsigned(4 downto 0) := (others => '0');

    -- pipeline: s0 cell address, s1 cell bytes and glyph address, s2 glyph bytes, then the pixel
    type pipe_t is record
        de, hs, vs, text, cur : std_logic;
        dot : natural range 0 to 7;
        ra  : unsigned(4 downto 0);
    end record;
    constant PIPE0 : pipe_t := ('0', not HS_POL, not VS_POL, '0', '0', 0, (others => '0'));
    signal s0, s1, s2 : pipe_t := PIPE0;
    signal attr : std_logic_vector(7 downto 0) := (others => '0');

    -- IRGB to 24 bits
    function irgb(c : std_logic_vector(3 downto 0)) return std_logic_vector is
        variable v : std_logic_vector(23 downto 0);
        function level(on_bit, hi : std_logic) return std_logic_vector is
        begin
            if on_bit = '1' and hi = '1' then return x"FF";
            elsif on_bit = '1' then return x"AA";
            elsif hi = '1' then return x"55";
            else return x"00"; end if;
        end function;
    begin
        v(23 downto 16) := level(c(2), c(3));
        v(15 downto 8)  := level(c(1), c(3));
        v(7 downto 0)   := level(c(0), c(3));
        return v;
    end function;
begin
    timing : process (clk)
        variable last_sub : natural range 0 to 3;
    begin
        if rising_edge(clk) then
            frame_tick <= '0';
            sync1 <= (mode, crtc_r1, crtc_r6, crtc_r9, crtc_r10, crtc_r11, crtc_start, crtc_cursor);
            sync2 <= sync1;

            if x = H_TOTAL - 1 then
                x <= 0;
                if y = V_TOTAL - 1 then y <= 0; else y <= y + 1; end if;
                -- vertical cell counters, for the next line
                if (y + 1 = Y0) or (Y0 = 0 and y = V_TOTAL - 1) then
                    if unsigned(regs.r6) /= 0 then in_y <= '1'; end if;
                    row <= 0; ra <= (others => '0'); twice <= '0'; base <= unsigned(regs.start);
                elsif y = V_TOTAL - 1 then
                    in_y <= '0';
                elsif in_y = '1' then
                    if twice = '0' then
                        twice <= '1';
                    else
                        twice <= '0';
                        if ra >= unsigned(regs.r9) then
                            ra <= (others => '0');
                            base <= base + resize(unsigned(regs.r1), 14);
                            if row + 1 >= to_integer(unsigned(regs.r6)) then in_y <= '0';
                            else row <= row + 1; end if;
                        else
                            ra <= ra + 1;
                        end if;
                    end if;
                end if;
                if y = V_ACTIVE - 1 then
                    frame_tick <= '1'; frames <= frames + 1; regs <= sync2;
                end if;
            else
                x <= x + 1;
            end if;

            -- horizontal cell counters: in_x is high while x is in the text
            if regs.mode(0) = '1' then last_sub := 3; else last_sub := 1; end if;
            if x = H_TOTAL - 1 then
                if unsigned(regs.r1) /= 0 then in_x <= '1'; end if;
                col <= 0; dot <= 0; sub <= 0;
            elsif x = H_ACTIVE - 1 then
                in_x <= '0';
            elsif in_x = '1' then
                if sub >= last_sub then
                    sub <= 0;
                    if dot = 7 then
                        dot <= 0;
                        if col + 1 >= to_integer(unsigned(regs.r1)) then in_x <= '0';
                        else col <= col + 1; end if;
                    else
                        dot <= dot + 1;
                    end if;
                else
                    sub <= sub + 1;
                end if;
            end if;

            if rst = '1' then x <= 0; y <= 0; in_x <= '0'; in_y <= '0'; end if;
        end if;
    end process;

    ma <= base + to_unsigned(col, 14);
    v_cell <= std_logic_vector(ma(10 downto 0));

    s0.de   <= '1' when x < H_ACTIVE and y < V_ACTIVE else '0';
    s0.hs   <= HS_POL when x >= H_ACTIVE + H_FRONT and x < H_ACTIVE + H_FRONT + H_SYNC else not HS_POL;
    s0.vs   <= VS_POL when y >= V_ACTIVE + V_FRONT and y < V_ACTIVE + V_FRONT + V_SYNC else not VS_POL;
    s0.text <= in_x and in_y;
    -- R10 bits 6 and 5: 00 steady, 01 no cursor, 10 and 11 blink at 1/16 and 1/32 of the frames
    s0.cur  <= '1' when ma = unsigned(regs.cursor)
                        and ra >= unsigned(regs.r10(4 downto 0)) and ra <= unsigned(regs.r11)
                        and (regs.r10(6 downto 5) = "00"
                             or (regs.r10(6 downto 5) = "10" and frames(BLINK_BIT) = '0')
                             or (regs.r10(6 downto 5) = "11" and frames(BLINK_BIT + 1) = '0')) else '0';
    s0.dot  <= dot;
    s0.ra   <= ra;

    -- s1: the cell bytes are there, give the glyph addresses
    v_font_a <= regs.mode(2) & v_text & std_logic_vector(s1.ra(3 downto 0));
    v_user_a <= v_graph & std_logic_vector(s1.ra(3 downto 0));

    pixels : process (clk)
        variable bits : std_logic_vector(7 downto 0);
        variable on_p : std_logic;
        variable fg, bg : std_logic_vector(23 downto 0);
    begin
        if rising_edge(clk) then
            s1 <= s0;
            s2 <= s1;
            attr <= v_color;
            -- s2: the pixel. Bit 7 is the left dot.
            bits := (others => '0');
            if s2.ra < 16 then bits := v_font_d; end if;
            if s2.ra < 10 then bits := bits or v_user_d; end if;
            on_p := (bits(7 - s2.dot) xor s2.cur xor regs.mode(1)) and s2.text;
            if attr = x"00" then fg := FG_COLOR; bg := BG_COLOR;
            else fg := irgb(attr(3 downto 0)); bg := irgb(attr(7 downto 4)); end if;
            if s2.de = '0' then rgb <= (others => '0');
            elsif s2.text = '0' then rgb <= BG_COLOR;
            elsif on_p = '1' then rgb <= fg;
            else rgb <= bg; end if;
            de <= s2.de; hs <= s2.hs; vs <= s2.vs;
        end if;
    end process;
end architecture;
