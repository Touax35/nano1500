-- SPDX-License-Identifier: GPL-3.0-or-later
-- ============================================================================
-- hdmi_out: the HDMI output of the Tang Nano 20K (GW2AR-18C), for the video
-- units of ../cpm and ../iws. It holds the PLL, the pixel clock, the TMDS
-- encoders and the serializers. The picture (rgb, hs, vs, de) comes from the
-- user, on pix_clk.
--
-- The PLL makes the serial clock, 27 MHz x (FBDIV_SEL + 1) / (IDIV_SEL + 1).
-- The pixel clock is that divided by 5.
--
-- The output is DVI (video only, no sound), which HDMI inputs accept.
-- ============================================================================
library ieee;
use ieee.std_logic_1164.all;
use work.gowin_prims.all;

entity hdmi_out is
  generic (
    IDIV_SEL  : integer;
    FBDIV_SEL : integer;
    ODIV_SEL  : integer
  );
  port (
    clk_27m    : in  std_logic;                   -- crystal of the board
    reset      : in  std_logic;                   -- asynchronous, active at 1
    pix_clk    : out std_logic;
    pix_rst    : out std_logic;
    -- picture, on pix_clk
    rgb        : in  std_logic_vector(23 downto 0);
    hs         : in  std_logic;
    vs         : in  std_logic;
    de         : in  std_logic;
    -- HDMI connector
    tmds_clk_p : out std_logic;
    tmds_clk_n : out std_logic;
    tmds_d_p   : out std_logic_vector(2 downto 0);  -- 2 = R, 1 = G, 0 = B
    tmds_d_n   : out std_logic_vector(2 downto 0)
  );
end entity;

architecture rtl of hdmi_out is
  signal clk_ser, clk_pix, pll_lock : std_logic;
  signal rst_async : std_logic;
  signal rst_sr  : std_logic_vector(3 downto 0) := (others => '1');
  signal rst     : std_logic;
  signal ctrl_b  : std_logic_vector(1 downto 0);
  type sym_t is array (0 to 3) of std_logic_vector(9 downto 0);
  signal sym     : sym_t;                         -- 0 to 2 = B G R, 3 = clock
  signal ser     : std_logic_vector(3 downto 0);
begin
  -- clocks -------------------------------------------------------------------
  pll : rPLL
    generic map (
      FCLKIN    => "27",
      DEVICE    => "GW2AR-18C",
      IDIV_SEL  => IDIV_SEL,
      FBDIV_SEL => FBDIV_SEL,
      ODIV_SEL  => ODIV_SEL
    )
    port map (
      CLKOUT => clk_ser, LOCK => pll_lock,
      CLKOUTP => open, CLKOUTD => open, CLKOUTD3 => open,
      RESET => '0', RESET_P => '0', CLKIN => clk_27m, CLKFB => '0',
      FBDSEL => "000000", IDSEL => "000000", ODSEL => "000000",
      PSDA => "0000", DUTYDA => "0000", FDLY => "0000"
    );

  div5 : CLKDIV
    generic map (DIV_MODE => "5", GSREN => "false")
    port map (HCLKIN => clk_ser, RESETN => pll_lock, CALIB => '1',
              CLKOUT => clk_pix);

  -- reset: asserted asynchronously, released synchronously
  rst_async <= reset or not pll_lock;
  process (clk_pix, rst_async)
  begin
    if rst_async = '1' then
      rst_sr <= (others => '1');
    elsif rising_edge(clk_pix) then
      rst_sr <= rst_sr(2 downto 0) & '0';
    end if;
  end process;
  rst     <= rst_sr(3);
  pix_clk <= clk_pix;
  pix_rst <= rst;

  -- TMDS ---------------------------------------------------------------------
  ctrl_b <= vs & hs;
  enc_b : entity work.tmds_encoder
    port map (clk => clk_pix, de => de, ctrl => ctrl_b,
              d => rgb(7 downto 0),   q => sym(0));
  enc_g : entity work.tmds_encoder
    port map (clk => clk_pix, de => de, ctrl => "00",
              d => rgb(15 downto 8),  q => sym(1));
  enc_r : entity work.tmds_encoder
    port map (clk => clk_pix, de => de, ctrl => "00",
              d => rgb(23 downto 16), q => sym(2));
  sym(3) <= "0000011111";                         -- clock channel

  serializers : for i in 0 to 3 generate
    oser : OSER10
      port map (
        Q  => ser(i),
        D0 => sym(i)(0), D1 => sym(i)(1), D2 => sym(i)(2), D3 => sym(i)(3),
        D4 => sym(i)(4), D5 => sym(i)(5), D6 => sym(i)(6), D7 => sym(i)(7),
        D8 => sym(i)(8), D9 => sym(i)(9),
        FCLK => clk_ser, PCLK => clk_pix, RESET => rst
      );
  end generate;

  data_buf : for i in 0 to 2 generate
    obuf : TLVDS_OBUF port map (I => ser(i), O => tmds_d_p(i), OB => tmds_d_n(i));
  end generate;
  clk_buf : TLVDS_OBUF port map (I => ser(3), O => tmds_clk_p, OB => tmds_clk_n);
end architecture;
