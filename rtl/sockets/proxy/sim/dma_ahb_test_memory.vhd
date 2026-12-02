-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
-- The accelerator DMA port of tile_slm's AHB proxy, with a wait-state RAM.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.amba.all;
use work.gencomp.all;
use work.nocpackage.all;

entity dma_ahb_test_memory is
  port (clk, rst, push, pop : in std_ulogic;
        req : in dma_noc_flit_type;
        full, empty : out std_ulogic;
        rsp : out dma_noc_flit_type;
        write_beat : out std_ulogic);
end;

architecture test of dma_ahb_test_memory is
  signal mi : ahb_mst_in_type := ahbm_in_none;
  signal mo : ahb_mst_out_type;
  signal req_empty, req_pop, rsp_push, rsp_full, four_free, three_free : std_ulogic;
  signal req_front, rsp_in : dma_noc_flit_type;
  signal used : natural range 0 to 8;
  signal phase_valid, phase_write : std_ulogic;
  signal phase_address : unsigned(31 downto 0);
  signal clock_count : unsigned(2 downto 0);
  signal read_word : std_logic_vector(63 downto 0);
  function bus_word(w : std_logic_vector(63 downto 0)) return std_logic_vector is
    variable result : std_logic_vector(63 downto 0);
  begin
    if GLOB_CPU_RISCV = 0 then return w; end if;
    for k in 0 to 7 loop result(8*k+7 downto 8*k) := w(63-8*k downto 56-8*k); end loop;
    return result;
  end;
begin
  assert ARCH_BITS = 64 and DMA_NOC_WIDTH = 64 severity failure;
  requests: entity work.fifo0 generic map (8, DMA_NOC_FLIT_SIZE)
    port map (clk, rst, req_pop, push, req, req_empty, full, req_front);
  replies: entity work.fifo0 generic map (8, DMA_NOC_FLIT_SIZE)
    port map (clk, rst, pop, rsp_push, rsp_in, empty, rsp_full, rsp);
  four_free <= '1' when used <= 4 else '0';
  three_free <= '1' when used = 5 else '0';
  proxy: entity work.noc2ahbmst
    generic map (tech => virtex7, hindex => 0, axitran => GLOB_CPU_AXI,
                 little_end => GLOB_CPU_RISCV, cacheline => 1, l2_cache_en => 0,
                 this_coh_flit_size => DMA_NOC_FLIT_SIZE)
    port map (rst => rst, clk => clk, local_y => (others => '0'), local_x => (others => '0'),
              ahbmi => mi, ahbmo => mo, coherence_req_rdreq => open,
              coherence_req_data_out => (others => '0'), coherence_req_empty => '1',
              coherence_fwd_wrreq => open, coherence_fwd_data_in => open, coherence_fwd_full => '0',
              coherence_rsp_snd_wrreq => open, coherence_rsp_snd_data_in => open,
              coherence_rsp_snd_full => '0', dma_rcv_rdreq => req_pop, dma_rcv_data_out => req_front,
              dma_rcv_empty => req_empty, dma_snd_wrreq => rsp_push, dma_snd_data_in => rsp_in,
              dma_snd_full => rsp_full, dma_snd_atleast_4slots => four_free,
              dma_snd_exactly_3slots => three_free);
  mi.hgrant(0) <= '1';
  mi.hready <= '0' when phase_valid = '1' and clock_count = 5 else '1';
  mi.hrdata <= bus_word(read_word);
  write_beat <= phase_write and mi.hready;
  ram: process(clk)
    type addresses is array (0 to 4095) of unsigned(31 downto 0);
    type words is array (0 to 4095) of std_logic_vector(63 downto 0);
    variable address_log : addresses;
    variable data_log : words;
    variable count, chunk : natural;
    variable addr, base : unsigned(31 downto 0);
  begin
    if rising_edge(clk) then
      if rst = '0' then
        clock_count <= (others => '0');
        used <= 0; phase_valid <= '0'; phase_write <= '0'; count := 0;
      else
        clock_count <= clock_count + 1;
        if rsp_push = '1' and pop = '0' then used <= used + 1;
        elsif rsp_push = '0' and pop = '1' then used <= used - 1; end if;
        if mi.hready = '1' then
          if phase_write = '1' then
            address_log(count) := phase_address;
            data_log(count) := bus_word(mo.hwdata);
            count := count + 1;
          end if;
          phase_valid <= mo.htrans(1);
          phase_write <= '0';
          if mo.htrans(1) = '1' then
            addr := unsigned(mo.haddr);
            phase_address <= addr;
            phase_write <= mo.hwrite;
            if mo.hwrite = '0' then
              if addr >= x"10000000" and addr < x"10000040" then
                chunk := to_integer(addr(5 downto 3));
                if chunk = 7 then chunk := 1; end if;
                if chunk mod 2 = 0 then base := x"40000000"; else base := x"80000000"; end if;
                read_word <= x"00000000" & std_logic_vector(base + chunk * 16#100000#);
              else
                read_word <= std_logic_vector(addr) & std_logic_vector(not addr);
                for j in count-1 downto 0 loop
                  if address_log(j) = addr then read_word <= data_log(j); exit; end if;
                end loop;
              end if;
            end if;
          end if;
        end if;
      end if;
    end if;
  end process;
end;
