-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.amba.all;
use work.sld_devices.all;
use work.gencomp.all;
use work.monitor_pkg.all;
use work.nocpackage.all;
use work.cachepackage.all;
use work.esp_acc_regmap.all;
use work.tile.all;

entity dma_p2p_pair_tb is
  generic (RX_MODE : natural := ACC_COH_NONE; EXPECT_MISROUTE : boolean := false);
end entity;

architecture test of dma_p2p_pair_tb is
  constant tx : natural := 0;
  constant rx : natural := 1;
  constant zero_xy : local_yx := (others => '0');
  constant one_xy : local_yx := std_logic_vector(to_unsigned(1, YX_WIDTH));
  constant x : yx_vec(0 to 1) := (tx => one_xy, rx => zero_xy);
  constant y : yx_vec(0 to 1) := (tx => zero_xy, rx => one_xy);
  constant empty_flit : dma_noc_flit_type := (others => '0');
  type flits is array (0 to 1) of dma_noc_flit_type;
  type apb_inputs is array (0 to 1) of apb_slv_in_type;
  signal apbi : apb_inputs := (others => apb_slv_in_none);
  signal mon : monitor_acc_vector(0 to 1);
  signal clk, rst, finished : std_ulogic := '0';
  signal plain_push, plain_pop, plain_full, plain_empty : std_ulogic_vector(0 to 1);
  signal coh_push, coh_pop, coh_full, coh_empty : std_ulogic_vector(0 to 1);
  signal plain_out, plain_in, coh_out, coh_in : flits;
begin
  clk <= not clk after 5 ns when finished = '0' else '0';
  assert CFG_LLC_ENABLE = 1 and CFG_CACHE_RTL = 1 and USE_SPANDEX = 0 and DMA_NOC_WIDTH = 64
    report "pair needs the 64-bit MESI configuration" severity failure;
  assert RX_MODE = ACC_COH_NONE or RX_MODE = ACC_COH_FULL severity failure;

  assert not EXPECT_MISROUTE or RX_MODE = ACC_COH_FULL severity failure;

  -- Each instance is the wrapper emitted by SocketGen, including its actual
  -- NoC/private-L2 mux. The physical topology stays identical in both runs.
  peers: for i in 0 to 1 generate
    socket: entity work.noc_p2pprobe_rtl
      generic map (hls_conf => HLSCFG_P2PPROBE_RTL_BASIC_DMA64, tech => virtex7,
        mem_num => 1, cacheable_mem_num => 1, mem_info => (others => tile_mem_info_none),
        io_x => zero_xy, io_y => zero_xy, scatter_gather => 0, has_l2 => i,
        sets => CFG_ACC_L2_SETS, ways => CFG_ACC_L2_WAYS,
        cache_tile_id => (others => rx), cache_x => (others => x(rx)), cache_y => (others => y(rx)))
      port map (clk => clk, rst => rst, local_x => x(i), local_y => y(i), tile_id => i,
        paddr => 0, pmask => 0, paddr_ext => 0, pmask_ext => 0, pirq => 0,
        apbi => apbi(i), apbo => open, pready => open, acc_activity => open,
        coherence_req_wrreq => open, coherence_req_data_in => open, coherence_req_full => '0',
        coherence_fwd_rdreq => open, coherence_fwd_data_out => (others => '0'), coherence_fwd_empty => '1',
        coherence_rsp_rcv_rdreq => open, coherence_rsp_rcv_data_out => (others => '0'), coherence_rsp_rcv_empty => '1',
        coherence_rsp_snd_wrreq => open, coherence_rsp_snd_data_in => open, coherence_rsp_snd_full => '0',
        coherence_fwd_snd_wrreq => open, coherence_fwd_snd_data_in => open, coherence_fwd_snd_full => '0',
        dma_rcv_rdreq => plain_pop(i), dma_rcv_data_out => plain_in(i), dma_rcv_empty => plain_empty(i),
        dma_snd_wrreq => plain_push(i), dma_snd_data_in => plain_out(i), dma_snd_full => plain_full(i),
        coherent_dma_rcv_rdreq => coh_pop(i), coherent_dma_rcv_data_out => coh_in(i), coherent_dma_rcv_empty => coh_empty(i),
        coherent_dma_snd_wrreq => coh_push(i), coherent_dma_snd_data_in => coh_out(i), coherent_dma_snd_full => coh_full(i),
        interrupt_wrreq => open, interrupt_data_in => open, interrupt_full => '0',
        interrupt_ack_rdreq => open, interrupt_ack_data_out => (others => '0'), interrupt_ack_empty => '1',
        mon_acc => mon(i), mon_cache => open, mon_dvfs => open, coherence => i * RX_MODE, tp_acc_rst => '1');
  end generate;

  -- The accelerator tile sends plain DMA on NoC6 and receives it on
  -- the peer's coherent input. NoC4 connects the return path in reverse.
  noc6: entity work.fifo0 generic map (4, DMA_NOC_FLIT_SIZE)
    port map (clk, rst, coh_pop(tx), plain_push(rx), plain_out(rx), coh_empty(tx), plain_full(rx), coh_in(tx));
  noc4: entity work.fifo0 generic map (4, DMA_NOC_FLIT_SIZE)
    port map (clk, rst, plain_pop(rx), coh_push(tx), coh_out(tx), plain_empty(rx), coh_full(tx), plain_in(rx));
  plain_in(tx) <= empty_flit; plain_empty(tx) <= '1'; plain_full(tx) <= '0';
  coh_in(rx) <= empty_flit; coh_empty(rx) <= '1'; coh_full(rx) <= '0';

  driver: process
    procedure write_reg(i, regnum, value : natural) is
    begin
      wait until falling_edge(clk);
      apbi(i).paddr <= std_logic_vector(to_unsigned(4 * regnum, 32));
      apbi(i).pwdata <= std_logic_vector(to_unsigned(value, 32));
      apbi(i).psel(0) <= '1'; apbi(i).pwrite <= '1';
      wait until falling_edge(clk);
      apbi(i).penable <= '1';
      wait until falling_edge(clk);
      apbi(i) <= apb_slv_in_none;
    end procedure;
  begin
    wait for 40 ns;
    wait until falling_edge(clk);
    rst <= '1';
    for k in 1 to CFG_ACC_L2_SETS * CFG_ACC_L2_WAYS + 32 loop wait until rising_edge(clk); end loop;
    write_reg(tx, COHERENCE_REG, ACC_COH_NONE);
    write_reg(rx, COHERENCE_REG, RX_MODE);
    write_reg(rx, 16, 1); -- endpoint.xml consumer register
    -- The single producer lives at (y=0, x=1).
    write_reg(rx, P2P_REG, 2**P2P_BIT_SRC_IS_P2P + 2**P2P_BIT_SRCS_YX);
    write_reg(tx, CMD_REG, 1);
    for k in 1 to 16 loop wait until rising_edge(clk); end loop;
    write_reg(rx, CMD_REG, 1);
    wait for 4 us;
    assert finished = '1' report "watchdog: receiver never reached test verdict" severity failure;
    wait;
  end process;

  -- Passive probes at the real accelerator and private-cache interfaces.
  observe: process
    alias rd_valid is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read_ctrl_valid : std_ulogic >>;
    alias rd_ready is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read_ctrl_ready : std_ulogic >>;
    alias wr_valid is << signal .dma_p2p_pair_tb.peers(0).socket.dma_write_ctrl_valid : std_ulogic >>;
    alias wr_ready is << signal .dma_p2p_pair_tb.peers(0).socket.dma_write_ctrl_ready : std_ulogic >>;
    alias rd_length is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read_ctrl_data_length : std_logic_vector(31 downto 0) >>;
    alias saved_header is << signal .dma_p2p_pair_tb.peers(1).socket.esp_acc_dma_1.header_r : dma_noc_flit_type >>;
    alias cache_write is << signal .dma_p2p_pair_tb.peers(1).socket.dma_write : std_ulogic >>;
    alias cache_read is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read : std_ulogic >>;
    alias cache_ready is << signal .dma_p2p_pair_tb.peers(1).socket.dma_ready : std_ulogic >>;
    alias cache_data_valid is << signal .dma_p2p_pair_tb.peers(1).socket.dma_snd_valid : std_ulogic >>;
    alias cache_data_ready is << signal .dma_p2p_pair_tb.peers(1).socket.dma_snd_ready : std_ulogic >>;
    alias cache_address is << signal .dma_p2p_pair_tb.peers(1).socket.dma_address : addr_t >>;
    alias cache_length is << signal .dma_p2p_pair_tb.peers(1).socket.dma_length : addr_t >>;
    alias data_valid is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read_chnl_valid : std_ulogic >>;
    alias data_ready is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read_chnl_ready : std_ulogic >>;
    alias data_last is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read_chnl_last : std_ulogic >>;
    alias data_word is << signal .dma_p2p_pair_tb.peers(1).socket.dma_read_chnl_data : std_logic_vector(63 downto 0) >>;
    variable cycle, granted : integer := -1;
    variable tx_grants, rx_grants, req_sent, req_taken, rsp_sent, beats, wrong_writes : natural := 0;
    variable tx_done_seen, rx_done_seen : boolean := false;
    variable preamble : noc_preamble_type;
    procedure trace(event : string) is
    begin
      report "PAIR cycle " & integer'image(cycle - granted) & "  " & event;
    end procedure;
    procedure check_request_header(flit : dma_noc_flit_type) is
    begin
      assert get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = PREAMBLE_HEADER and
             get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = REQ_P2P and
             get_origin_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = x(rx) and
             get_origin_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = y(rx) and
             get_destination_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = x(tx) and
             get_destination_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = y(tx)
        report "incorrect peer request header or destination" severity failure;
    end procedure;
  begin
    wait until rising_edge(clk);
    cycle := cycle + 1;
    if rst = '1' then
      if (wr_valid and wr_ready) = '1' then tx_grants := tx_grants + 1; end if;
      if (rd_valid and rd_ready) = '1' then
        assert tx_grants = 1 and rx_grants = 0 and unsigned(rd_length) = 16 severity failure;
        rx_grants := 1;
        granted := cycle;
        trace("receiver accepts P2P read, 16 x 32-bit words; producer already has write");
      end if;
      assert (plain_push(tx) or coh_push(rx) or cache_read) = '0' report "unexpected command or plane" severity failure;
      assert (plain_push(rx) and plain_full(rx)) = '0' and (coh_push(tx) and coh_full(tx)) = '0' severity failure;
      if plain_push(rx) = '1' then
        assert not EXPECT_MISROUTE and rx_grants = 1 report "unexpected NoC6 flit" severity failure;
        if req_sent = 0 then
          check_request_header(plain_out(rx));
          trace("NoC6 enqueue REQ_P2P from (1,0) to producer (0,1)");
        else
          assert req_sent = 1 and get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & plain_out(rx)) = PREAMBLE_TAIL
            and unsigned(plain_out(rx)(31 downto 0)) = 8 report "incorrect request length" severity failure;
          trace("NoC6 enqueue length=8 flits");
        end if;
        req_sent := req_sent + 1;
      end if;
      if coh_pop(tx) = '1' then
        assert coh_empty(tx) = '0' and req_taken < 2 severity failure;
        req_taken := req_taken + 1;
        if req_taken = 1 then trace("producer dequeues REQ_P2P"); end if;
      end if;
      assert (cache_data_valid and cache_data_ready) = '0' report "P2P transfer sent write data to L2" severity failure;
      if cache_write = '1' then
        assert RX_MODE = ACC_COH_FULL and rx_grants = 1 severity failure;
        check_request_header(saved_header);
        if cache_ready = '1' then
          wrong_writes := wrong_writes + 1;
          trace("saved REQ_P2P to (0,1); private L2 accepts WRITE, address=0x" & to_hstring(cache_address)
                & ", length=" & integer'image(to_integer(unsigned(cache_length))));
          assert EXPECT_MISROUTE report "P2P receiver issued a private L2 write command" severity failure;
        end if;
      end if;
      if coh_push(tx) = '1' then
        preamble := get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & coh_out(tx));
        if rsp_sent = 0 then
          assert req_taken = 2 and preamble = PREAMBLE_HEADER and
            get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & coh_out(tx)) = RSP_P2P and
            get_destination_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & coh_out(tx)) = x(rx) and
            get_destination_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & coh_out(tx)) = y(rx)
            report "incorrect peer response header or destination" severity failure;
          trace("NoC4 enqueue RSP_P2P to receiver (1,0)");
        elsif rsp_sent = 8 then
          assert preamble = PREAMBLE_TAIL severity failure;
        else
          assert rsp_sent < 8 and preamble = PREAMBLE_BODY severity failure;
        end if;
        rsp_sent := rsp_sent + 1;
      end if;
      if (data_valid and data_ready) = '1' then
        assert beats < 8 and data_word = x"50454552" & std_logic_vector(to_unsigned(beats, 32))
          report "lost, duplicated or incorrect P2P data" severity failure;
        if beats = 7 then assert data_last = '1' severity failure;
        else assert data_last = '0' severity failure; end if;
        beats := beats + 1;
        if beats = 1 or beats = 8 then trace("receiver accepts beat " & integer'image(beats)); end if;
      end if;
      if mon(tx).done = '1' and not tx_done_seen then
        tx_done_seen := true;
        trace("producer DONE");
      end if;
      if mon(rx).done = '1' and not rx_done_seen then
        rx_done_seen := true;
        trace("receiver DONE");
      end if;
      if granted >= 0 and cycle - granted = 128 then
        if EXPECT_MISROUTE then
          assert wrong_writes = 1 and req_sent = 0 and req_taken = 0 and rsp_sent = 0 and beats = 0
            and mon(rx).done = '0' and mon(tx).done = '0' report "expected private-L2 misroute not reproduced" severity failure;
          trace("MISROUTE REPRODUCED: one L2 write command; zero NoC6 request flits, NoC4 reply flits, L2 write data or IP read beats; both jobs pending");
        else
          assert wrong_writes = 0 and req_sent = 2 and req_taken = 2 and rsp_sent = 9 and beats = 8
            and mon(rx).done = '1' and mon(tx).done = '1' report "peer transfer failed to complete" severity failure;
          trace("DELIVERY PASSED: all 8 beats, final last and both DONE statuses checked");
        end if;
        report "PAIR TEST PASSED";
        finished <= '1';
      end if;
    end if;
  end process;
end architecture;
