-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;

entity esp_dma_ranges_tb is
end entity;

architecture tb of esp_dma_ranges_tb is
  signal clk, rst, grant_r, grant_w, captured, posted : std_ulogic := '0';
  signal permit, ask, ack, can_r, can_w : std_ulogic := '0';
  signal ri, rl, wi, wl : std_logic_vector(31 downto 0) := (others => '0');
  signal issue_slot, reply_slot : natural range 0 to 1 := 0;
  signal page : std_logic_vector(2 downto 0);
  signal base : std_logic_vector(GLOB_PHYS_ADDR_BITS-1 downto 0);
  signal done : boolean := false;
begin
  clk <= not clk after 5 ns when not done else '0';
  dut: entity work.esp_dma_ranges
    generic map (reads => 2, writes => 2, scatter_gather => 1, tlb_entries => 8)
    port map (clk, rst, grant_r, grant_w, ri, rl, wi, wl, x"00000000", x"00000000",
              "00110", issue_slot, reply_slot, captured, posted, ask, page, ack, base, can_r, can_w);
  ack <= ask and permit;
  -- Synchronous lookup. Pages 0/1 and 2/3 form disjoint interleaved
  -- physical sets. Page 4 aliases page 1. Page 5 deliberately overflows.
  page_table: process(clk)
    variable addr : unsigned(base'range);
  begin
    if rising_edge(clk) and ack = '1' then
      addr := (others => '0');
      case to_integer(unsigned(page)) is
        when 1 | 4 => addr(addr'high) := '1';
        when 2 => addr(10) := '1';
        when 3 => addr(10) := '1'; addr(addr'high) := '1';
        when 5 => addr := (others => '1');
        when others => null;
      end case;
      base <= std_logic_vector(addr);
    end if;
  end process;
  stimulus: process
    procedure tick is
    begin
      wait until rising_edge(clk); wait for 1 ns;
    end;
    procedure reset is
    begin
      rst <= '0'; captured <= '0'; posted <= '0'; grant_r <= '0'; grant_w <= '0';
      issue_slot <= 0; reply_slot <= 0; permit <= '1';
      tick; rst <= '1'; tick;
    end;
    procedure pair(rd, len_r, wr, len_w : natural) is
    begin
      ri <= std_logic_vector(to_unsigned(rd,32)); rl <= std_logic_vector(to_unsigned(len_r,32));
      wi <= std_logic_vector(to_unsigned(wr,32)); wl <= std_logic_vector(to_unsigned(len_w,32));
      grant_r <= '1'; grant_w <= '1'; tick; grant_r <= '0'; grant_w <= '0';
    end;
    constant units_per_page : natural := 64 / (DMA_NOC_WIDTH/8);
  begin
    assert units_per_page >= 1 severity failure;
    reset;
    permit <= '0';
    pair(0, 2*units_per_page, 2*units_per_page, 2*units_per_page);
    for i in 1 to 8 loop tick; assert can_r = '1' and can_w = '0' severity failure; end loop;
    permit <= '1';
    for i in 1 to 40 loop tick; exit when can_w = '1'; end loop;
    assert can_w = '1' report "disjoint noncontiguous physical sets failed to bypass" severity failure;

    -- A newer read aliases the last page of the older write. A still newer
    -- write to the same bytes must also wait for this read after slot reuse.
    pair(3*units_per_page, 1, 3*units_per_page, 1);
    issue_slot <= 1;
    for i in 1 to 30 loop tick; assert can_r = '0' severity failure; end loop;
    reply_slot <= 0; captured <= '1'; posted <= '1'; tick;
    captured <= '0'; posted <= '0';
    assert can_r = '1' and can_w = '0' severity failure;
    reply_slot <= 1; captured <= '1'; tick; captured <= '0';
    assert can_w = '1' severity failure;

    reset;
    pair(0, 2*units_per_page, 4*units_per_page, 1);
    for i in 1 to 40 loop tick; assert can_w = '0' report "missed late physical alias" severity failure; end loop;
    captured <= '1'; tick; captured <= '0'; assert can_w = '1' severity failure;

    reset;
    pair(5*units_per_page, 2, 2*units_per_page, 1);
    for i in 1 to 20 loop tick; assert can_w = '0' report "wrapped physical range bypassed" severity failure; end loop;
    reset;
    ri <= (others => '0'); rl <= x"ffffffff"; wi <= x"00000010"; wl <= x"00000001";
    grant_r <= '1'; grant_w <= '1'; tick; grant_r <= '0'; grant_w <= '0';
    for i in 1 to 10 loop tick; assert can_w = '0' report "wrapped virtual range bypassed" severity failure; end loop;
    report "DMA RANGE SCOREBOARD PASSED"; done <= true; wait;
  end process;
end architecture;
