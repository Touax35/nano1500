-- SPDX-License-Identifier: GPL-3.0-or-later
-- terminal: an 80 x 24 text terminal with the codes of the ADM-3A.
--
--   07H BEL    ignored            0CH ^L   cursor right
--   08H BS     cursor left        0DH CR   column 0
--   09H TAB    next column 8, 16  1AH ^Z   clear the screen, cursor home
--   0AH LF     cursor down, scroll at the last line
--   0BH ^K     cursor up          1EH ^^   cursor home
--   ESC = r c  cursor to line r - 20H, column c - 20H
-- Other control codes and other ESC sequences are ignored. A character in the last column moves the
-- cursor to the next line at once, as on the ADM-3A.
--
-- A byte is taken in a clk with wr = '1' and ready = '1'. The screen RAM is written here and read by
-- text_display with its own clock. A scroll moves first_row and clears the new last line.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity terminal is
    port (
        clk        : in  std_logic;
        rst        : in  std_logic;
        wr         : in  std_logic;
        data       : in  std_logic_vector(7 downto 0);
        ready      : out std_logic;
        first_row  : out std_logic_vector(4 downto 0);
        cursor_col : out std_logic_vector(6 downto 0);
        cursor_row : out std_logic_vector(4 downto 0);
        -- read port of the screen RAM
        vclk       : in  std_logic;
        vaddr      : in  std_logic_vector(10 downto 0);
        vdata      : out std_logic_vector(7 downto 0)
    );
end entity;

architecture rtl of terminal is
    constant COLS : natural := 80;
    constant ROWS : natural := 24;
    type vram_t is array (0 to 2047) of std_logic_vector(7 downto 0);
    signal vram : vram_t := (others => x"20");

    type state_t is (CLEAR, IDLE, ESC, ESC_ROW, ESC_COL);
    signal state : state_t := CLEAR;
    signal col   : natural range 0 to COLS - 1 := 0;
    signal row   : natural range 0 to ROWS - 1 := 0;          -- screen line
    signal first : natural range 0 to ROWS - 1 := 0;          -- RAM line at the top
    signal caddr : natural range 0 to 2047 := 0;              -- clear: next address
    signal clast : natural range 0 to 2047 := COLS * ROWS - 1;
    signal we    : std_logic;
    signal waddr : natural range 0 to 2047;
    signal wdata : std_logic_vector(7 downto 0);

    function ram_line(r, f : natural) return natural is
    begin
        if r + f >= ROWS then return r + f - ROWS; else return r + f; end if;
    end function;

    function printable(d : std_logic_vector(7 downto 0)) return boolean is
    begin
        return unsigned(d(6 downto 0)) >= 16#20# and unsigned(d(6 downto 0)) /= 16#7F#;
    end function;
begin
    ready      <= '1' when state /= CLEAR else '0';
    first_row  <= std_logic_vector(to_unsigned(first, 5));
    cursor_col <= std_logic_vector(to_unsigned(col, 7));
    cursor_row <= std_logic_vector(to_unsigned(row, 5));

    we    <= '1' when state = CLEAR or (state = IDLE and wr = '1' and printable(data)) else '0';
    waddr <= caddr when state = CLEAR else ram_line(row, first) * COLS + col;
    wdata <= x"20" when state = CLEAR else data;

    process (clk) begin
        if rising_edge(clk) then
            if we = '1' then vram(waddr) <= wdata; end if;
        end if;
    end process;
    process (vclk) begin
        if rising_edge(vclk) then vdata <= vram(to_integer(unsigned(vaddr))); end if;
    end process;

    process (clk)
        variable c    : natural range 0 to 127;
        variable down : boolean;
        variable n    : integer range -32 to 255;
    begin
        if rising_edge(clk) then
            down := false;
            if state = CLEAR then
                if caddr = clast then state <= IDLE; else caddr <= caddr + 1; end if;
            elsif wr = '1' then
                c := to_integer(unsigned(data(6 downto 0)));
                n := to_integer(unsigned(data(6 downto 0))) - 32;
                case state is
                    when IDLE =>
                        if printable(data) then
                            if col = COLS - 1 then col <= 0; down := true; else col <= col + 1; end if;
                        else
                            case c is
                                when 8  => if col > 0 then col <= col - 1; end if;
                                when 9  =>
                                    if col / 8 < COLS / 8 - 1 then col <= (col / 8 + 1) * 8; else col <= COLS - 1; end if;
                                when 10 => down := true;
                                when 11 => if row > 0 then row <= row - 1; end if;
                                when 12 => if col < COLS - 1 then col <= col + 1; end if;
                                when 13 => col <= 0;
                                when 26 =>
                                    col <= 0; row <= 0; first <= 0;
                                    caddr <= 0; clast <= COLS * ROWS - 1; state <= CLEAR;
                                when 27 => state <= ESC;
                                when 30 => col <= 0; row <= 0;
                                when others => null;
                            end case;
                        end if;
                    when ESC =>
                        if c = character'pos('=') then state <= ESC_ROW; else state <= IDLE; end if;
                    when ESC_ROW =>
                        if n >= 0 and n < ROWS then row <= n; end if;
                        state <= ESC_COL;
                    when ESC_COL =>
                        if n >= 0 and n < COLS then col <= n; end if;
                        state <= IDLE;
                    when CLEAR => null;
                end case;
            end if;

            if down then
                if row < ROWS - 1 then
                    row <= row + 1;
                else
                    -- the top line becomes the new last line
                    if first = ROWS - 1 then first <= 0; else first <= first + 1; end if;
                    caddr <= first * COLS; clast <= first * COLS + COLS - 1; state <= CLEAR;
                end if;
            end if;

            if rst = '1' then
                col <= 0; row <= 0; first <= 0;
                caddr <= 0; clast <= COLS * ROWS - 1; state <= CLEAR;
            end if;
        end if;
    end process;
end architecture;
