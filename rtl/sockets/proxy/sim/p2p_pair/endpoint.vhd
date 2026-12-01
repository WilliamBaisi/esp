-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0

library ieee;
use ieee.std_logic_1164.all;
use work.sld_devices.all;
use ieee.numeric_std.all;

entity p2pprobe_rtl_rtl is
    generic (
      hls_conf  : hlscfg_t
    );

    port (
      conf_info_consumer         : in  std_logic_vector(31 downto 0);
      clk                        : in  std_ulogic;
      acc_rst                    : in  std_ulogic;
      conf_done                  : in  std_ulogic;
      dma_read_ctrl_valid        : out std_ulogic;
      dma_read_ctrl_ready        : in  std_ulogic;
      dma_read_ctrl_data_index   : out std_logic_vector(31 downto 0);
      dma_read_ctrl_data_length  : out std_logic_vector(31 downto 0);
      dma_read_ctrl_data_size    : out std_logic_vector(2 downto 0);
      dma_read_ctrl_data_user    : out std_logic_vector(5 downto 0);
      dma_write_ctrl_valid       : out std_ulogic;
      dma_write_ctrl_ready       : in  std_ulogic;
      dma_write_ctrl_data_index  : out std_logic_vector(31 downto 0);
      dma_write_ctrl_data_length : out std_logic_vector(31 downto 0);
      dma_write_ctrl_data_size   : out std_logic_vector(2 downto 0);
      dma_write_ctrl_data_user   : out std_logic_vector(5 downto 0);
      dma_read_chnl_valid        : in  std_ulogic;
      dma_read_chnl_ready        : out std_ulogic;
      dma_read_chnl_data         : in  std_logic_vector(63 downto 0);
      dma_write_chnl_valid       : out std_ulogic;
      dma_write_chnl_ready       : in  std_ulogic;
      dma_write_chnl_data        : out std_logic_vector(63 downto 0);
      acc_done                   : out std_ulogic
    );
end entity;

-- A native accelerator model bound at the IP port of the generated socket.
-- The producer supplies two shorter descriptors for one consumer request.
architecture test of p2pprobe_rtl_rtl is
  type phase is (idle, descriptor, payload, finish);
  signal state : phase;
  signal beat : natural range 0 to 7;
  signal consumer : std_ulogic;
  signal stall : natural range 0 to 15;
begin
  consumer <= conf_info_consumer(0);
  dma_read_ctrl_valid <= consumer when state = descriptor else '0';
  dma_write_ctrl_valid <= not consumer when state = descriptor else '0';
  dma_read_ctrl_data_index <= (others => '0');
  dma_write_ctrl_data_index <= (others => '0');
  -- The direct-address ABI counts 32-bit words. Descriptor fields are
  -- meaningful through the grant edge and idle at zero outside valid.
  dma_read_ctrl_data_length <= x"00000010" when state = descriptor else (others => '0');
  dma_write_ctrl_data_length <= x"00000006" when state = descriptor and beat = 0 else
                                x"0000000a" when state = descriptor else (others => '0');
  dma_read_ctrl_data_size <= "011";
  dma_write_ctrl_data_size <= "011";
  dma_read_ctrl_data_user <= (others => '0'); -- source from the APB P2P register
  dma_write_ctrl_data_user <= "000001";
  dma_read_chnl_ready <= consumer when state = payload and stall = 0 else '0';
  dma_write_chnl_valid <= not consumer when state = payload else '0';
  dma_write_chnl_data <= x"50454552" & std_logic_vector(to_unsigned(beat, 32));
  acc_done <= '1' when state = finish else '0';

  process(clk, acc_rst)
  begin
    if acc_rst = '0' then
      state <= idle;
      beat <= 0;
      stall <= 0;
    elsif rising_edge(clk) then
      if stall /= 0 then stall <= stall - 1; end if;
      case state is
        when idle =>
          if conf_done = '1' then state <= descriptor; end if;
        when descriptor =>
          if (consumer = '1' and dma_read_ctrl_ready = '1') or
             (consumer = '0' and dma_write_ctrl_ready = '1') then
            state <= payload;
            if consumer = '1' then stall <= 15; end if;
          end if;
        when payload =>
          if (consumer = '1' and stall = 0 and dma_read_chnl_valid = '1') or
             (consumer = '0' and dma_write_chnl_ready = '1') then
            if beat = 7 then
              state <= finish;
            else
              beat <= beat + 1;
              if consumer = '0' and beat = 2 then state <= descriptor; end if;
            end if;
          end if;
        when finish =>
          state <= idle;
      end case;
    end if;
  end process;
end architecture;
