-- ============================================================================
-- text_hdmi.vhd : RAM ecran -> HDMI pour Tang Nano 20K (GW2AR-18C)
--
-- C'est le module a instancier. Il contient l'affichage texte et la sortie HDMI
-- (../common/hdmi_out.vhd : PLL, codage TMDS et serialiseurs). Voir text_display.vhd pour le format de la
-- RAM ecran, le scroll et le curseur.
--
-- VIDEO_MODE  image       horloge pixel   horloge serie (x5)
--     0       800 x 480   33,3  MHz       166,5  MHz = 27 x 37 / 6
--     1       1280 x 720  74,25 MHz       371,25 MHz = 27 x 55 / 4
--
-- Le mode 1 affiche le meme texte centre dans une image 720p : pratique pour
-- essayer sur un moniteur ou une TV qui refuse le 800 x 480.
--
-- La sortie est au format DVI (video seule, sans son), que les entrees HDMI
-- acceptent normalement.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity text_hdmi is
  generic (
    VIDEO_MODE   : integer range 0 to 1 := 0;
    COLS         : positive := 80;
    ROWS         : positive := 24;
    ADDR_W       : positive := 11;
    INVERSE_BIT7 : boolean := true;
    FG_COLOR     : std_logic_vector(23 downto 0) := x"33FF66";
    BG_COLOR     : std_logic_vector(23 downto 0) := x"001004"
  );
  port (
    clk_27m    : in  std_logic;                   -- quartz de la carte
    reset      : in  std_logic;                   -- asynchrone, actif a 1
    -- RAM ecran, lue avec pix_clk (donnee un cycle apres l'adresse)
    pix_clk    : out std_logic;
    pix_rst    : out std_logic;
    vram_addr  : out std_logic_vector(ADDR_W-1 downto 0);
    vram_data  : in  std_logic_vector(7 downto 0);
    -- scroll et curseur
    first_row  : in  std_logic_vector(4 downto 0);
    cursor_col : in  std_logic_vector(6 downto 0);
    cursor_row : in  std_logic_vector(4 downto 0);
    cursor_on  : in  std_logic;
    frame_tick : out std_logic;
    -- connecteur HDMI
    tmds_clk_p : out std_logic;
    tmds_clk_n : out std_logic;
    tmds_d_p   : out std_logic_vector(2 downto 0);  -- 2 = R, 1 = V, 0 = B
    tmds_d_n   : out std_logic_vector(2 downto 0)
  );
end entity;

architecture rtl of text_hdmi is
  type int2_t is array (0 to 1) of integer;
  type sl2_t  is array (0 to 1) of std_logic;
  --                               800x480  1280x720
  constant IDIV    : int2_t := (         5,        3);  -- valeur - 1
  constant FBDIV   : int2_t := (        36,       54);  -- valeur - 1
  constant ODIV    : int2_t := (         4,        2);
  constant H_ACT   : int2_t := (       800,     1280);
  constant H_FP    : int2_t := (        40,      110);
  constant H_SW    : int2_t := (       128,       40);
  constant H_BP    : int2_t := (        88,      220);
  constant V_ACT   : int2_t := (       480,      720);
  constant V_FP    : int2_t := (        10,        5);
  constant V_SW    : int2_t := (         2,        5);
  constant V_BP    : int2_t := (        33,       20);
  constant POL     : sl2_t  := (       '0',      '1');

  signal clk_pix, rst : std_logic;
  signal rgb     : std_logic_vector(23 downto 0);
  signal hs, vs, de : std_logic;
begin
  -- sortie HDMI ---------------------------------------------------------------
  -- PLL, horloge pixel, codage TMDS et serialiseurs
  hdmi : entity work.hdmi_out
    generic map (
      IDIV_SEL  => IDIV(VIDEO_MODE),
      FBDIV_SEL => FBDIV(VIDEO_MODE),
      ODIV_SEL  => ODIV(VIDEO_MODE)
    )
    port map (
      clk_27m => clk_27m, reset => reset, pix_clk => clk_pix, pix_rst => rst,
      rgb => rgb, hs => hs, vs => vs, de => de,
      tmds_clk_p => tmds_clk_p, tmds_clk_n => tmds_clk_n,
      tmds_d_p => tmds_d_p, tmds_d_n => tmds_d_n
    );
  pix_clk <= clk_pix;
  pix_rst <= rst;

  -- texte --------------------------------------------------------------------
  display : entity work.text_display
    generic map (
      H_ACTIVE => H_ACT(VIDEO_MODE), H_FRONT => H_FP(VIDEO_MODE),
      H_SYNC   => H_SW(VIDEO_MODE),  H_BACK  => H_BP(VIDEO_MODE),
      V_ACTIVE => V_ACT(VIDEO_MODE), V_FRONT => V_FP(VIDEO_MODE),
      V_SYNC   => V_SW(VIDEO_MODE),  V_BACK  => V_BP(VIDEO_MODE),
      HS_POL   => POL(VIDEO_MODE),   VS_POL  => POL(VIDEO_MODE),
      COLS => COLS, ROWS => ROWS, ADDR_W => ADDR_W,
      INVERSE_BIT7 => INVERSE_BIT7,
      FG_COLOR => FG_COLOR, BG_COLOR => BG_COLOR
    )
    port map (
      clk => clk_pix, rst => rst,
      vram_addr => vram_addr, vram_data => vram_data,
      first_row => first_row, cursor_col => cursor_col,
      cursor_row => cursor_row, cursor_on => cursor_on,
      frame_tick => frame_tick,
      rgb => rgb, hs => hs, vs => vs, de => de
    );
end architecture;
