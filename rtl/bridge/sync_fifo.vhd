-- SPDX-License-Identifier: GPL-3.0-or-later
-- Synchronous first-word-fall-through FIFO, depth 2**AW.
-- BLOCK_RAM = true: the memory has a registered read and maps to block RAM. The ports behave
-- the same, clock for clock: the read address is the one of the next clock, and a byte that
-- goes in at that address at the same time takes a register around the memory.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity sync_fifo is
    generic (
        W  : positive := 8;
        AW : positive := 8;
        BLOCK_RAM : boolean := false
    );
    port (
        clk   : in  std_logic;
        rst   : in  std_logic;
        din   : in  std_logic_vector(W-1 downto 0);
        push  : in  std_logic;
        full  : out std_logic;
        dout  : out std_logic_vector(W-1 downto 0);
        pop   : in  std_logic;
        empty : out std_logic;
        count : out unsigned(AW downto 0)
    );
end entity;

architecture rtl of sync_fifo is
    type mem_t is array (0 to 2**AW - 1) of std_logic_vector(W-1 downto 0);
    signal mem     : mem_t := (others => (others => '0'));
    signal wp, rp  : unsigned(AW-1 downto 0) := (others => '0');
    signal cnt     : unsigned(AW downto 0) := (others => '0');
    signal full_i  : std_logic;
    signal empty_i : std_logic;
    signal do_push : std_logic;
    signal do_pop  : std_logic;
begin
    full_i  <= '1' when cnt = 2**AW else '0';
    empty_i <= '1' when cnt = 0 else '0';
    do_push <= push and not full_i;
    do_pop  <= pop and not empty_i;
    full    <= full_i;
    empty   <= empty_i;
    count   <= cnt;

    process (clk) begin
        if rising_edge(clk) then
            if do_push = '1' then mem(to_integer(wp)) <= din; end if;
        end if;
    end process;

    g_lut : if not BLOCK_RAM generate
        dout <= mem(to_integer(rp));
    end generate g_lut;

    g_block : if BLOCK_RAM generate
        signal rp_next : unsigned(AW-1 downto 0);
        signal q, near : std_logic_vector(W-1 downto 0) := (others => '0');
        signal use_near : std_logic := '0';
    begin
        rp_next <= rp + 1 when do_pop = '1' else rp;
        process (clk) begin
            if rising_edge(clk) then
                q <= mem(to_integer(rp_next));
                near <= din;
                use_near <= '0';
                if do_push = '1' and wp = rp_next then use_near <= '1'; end if;
            end if;
        end process;
        dout <= near when use_near = '1' else q;
    end generate g_block;

    process (clk) begin
        if rising_edge(clk) then
            if rst = '1' then
                wp <= (others => '0'); rp <= (others => '0'); cnt <= (others => '0');
            else
                if do_push = '1' then wp <= wp + 1; end if;
                if do_pop  = '1' then rp <= rp + 1; end if;
                if do_push = '1' and do_pop = '0' then cnt <= cnt + 1;
                elsif do_push = '0' and do_pop = '1' then cnt <= cnt - 1;
                end if;
            end if;
        end if;
    end process;
end architecture;
