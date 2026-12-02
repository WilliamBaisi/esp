-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.stdlib.log2;
use work.stdlib.log2xx;

-- Per-socket dependencies between ordinary memory descriptors. The existing
-- data queues enforce issue order within each direction. Each live read/write
-- pair records its grant order and whether its physical ranges are independent.
entity esp_dma_ranges is
  generic (
    reads, writes : positive range 1 to 2;
    scatter_gather : integer range 0 to 1;
    tlb_entries : positive);
  port (
    clk, rst : in std_ulogic;
    grant_read, grant_write : in std_ulogic;
    rd_index, rd_length, wr_index, wr_length : in std_logic_vector(31 downto 0);
    src_offset, dst_offset : in std_logic_vector(31 downto 0);
    chunk_shift : in std_logic_vector(4 downto 0);
    issue_slot, reply_slot : in natural range 0 to reads - 1;
    read_captured, write_posted : in std_ulogic;
    probe_request : out std_ulogic;
    probe_page : out std_logic_vector(log2xx(tlb_entries)-1 downto 0);
    probe_grant : in std_ulogic;
    probe_base : in std_logic_vector(GLOB_PHYS_ADDR_BITS-1 downto 0);
    allow_read, allow_write : out std_ulogic);
end entity;

architecture rtl of esp_dma_ranges is
  constant slots : positive := reads + writes;
  constant beat_bits : natural := log2(DMA_NOC_WIDTH / 8);
  subtype virtual_address is unsigned(31 downto 0);
  subtype physical_address is unsigned(GLOB_PHYS_ADDR_BITS-1 downto 0);
  type descriptor_range is record
    first, last : virtual_address;
    wrapped : boolean;
  end record;
  type range_array is array (0 to slots-1) of descriptor_range;
  type pairs is array (0 to reads-1, reads to slots-1) of std_ulogic;
  signal spans : range_array;
  signal live : std_logic_vector(0 to slots-1);
  signal read_first, safe, checked : pairs;
  signal next_read : natural range 0 to reads-1;
  signal next_write, oldest_write : natural range reads to slots-1;

  function new_range(idx, length, offset : std_logic_vector(31 downto 0)) return descriptor_range is
    variable first : virtual_address;
    variable last : unsigned(32 downto 0);
    variable unit_bits : natural := 2;
    variable result : descriptor_range;
  begin
    if scatter_gather = 1 then unit_bits := beat_bits; end if;
    first := shift_left(unsigned(idx), unit_bits) + unsigned(offset);
    last := resize(first, last'length) + shift_left(resize(unsigned(length), last'length), unit_bits) - 1;
    result.first := first;
    result.last := last(31 downto 0);
    result.wrapped := unsigned(length) = 0 or shift_right(unsigned(length),32-unit_bits) /= 0 or last(32) = '1';
    return result;
  end;

  function apart(first_a, last_a, first_b, last_b : unsigned) return boolean is
  begin
    -- The native datapath can touch a complete beat at a subword endpoint.
    return shift_right(last_a, beat_bits) < shift_right(first_b, beat_bits) or
           shift_right(last_b, beat_bits) < shift_right(first_a, beat_bits);
  end;
begin
  dependencies: process(live, read_first, safe, issue_slot, oldest_write)
    variable r_ok, w_ok : std_ulogic;
  begin
    r_ok := live(issue_slot);
    w_ok := live(oldest_write);
    for w in reads to slots-1 loop
      if live(w) = '1' and read_first(issue_slot,w) = '0' and safe(issue_slot,w) = '0' then
        r_ok := '0';
      end if;
    end loop;
    for r in 0 to reads-1 loop
      if live(r) = '1' and read_first(r,oldest_write) = '1' and safe(r,oldest_write) = '0' then
        w_ok := '0';
      end if;
    end loop;
    allow_read <= r_ok;
    allow_write <= w_ok;
  end process;

  track: process(clk, rst)
  begin
    if rst = '0' then
      live <= (others => '0');
      read_first <= (others => (others => '0'));
      next_read <= 0;
      next_write <= reads;
      oldest_write <= reads;
    elsif rising_edge(clk) then
      if read_captured = '1' then live(reply_slot) <= '0'; end if;
      if write_posted = '1' then
        live(oldest_write) <= '0';
        oldest_write <= reads + (oldest_write-reads+1) mod writes;
      end if;
      -- Retire before replacing a slot. A double grant records read first.
      if grant_read = '1' then
        spans(next_read) <= new_range(rd_index, rd_length, src_offset);
        live(next_read) <= '1';
        for w in reads to slots-1 loop read_first(next_read,w) <= '0'; end loop;
        next_read <= (next_read+1) mod reads;
      end if;
      if grant_write = '1' then
        spans(next_write) <= new_range(wr_index, wr_length, dst_offset);
        live(next_write) <= '1';
        for r in 0 to reads-1 loop read_first(r,next_write) <= '1'; end loop;
        next_write <= reads + (next_write-reads+1) mod writes;
      end if;
    end if;
  end process;

  contiguous: if scatter_gather = 0 generate
    probe_request <= '0';
    probe_page <= (others => '0');
    rd: for r in 0 to reads-1 generate
      wr: for w in reads to slots-1 generate
        safe(r,w) <= '1' when not spans(r).wrapped and not spans(w).wrapped and
          apart(spans(r).first, spans(r).last, spans(w).first, spans(w).last) else '0';
      end generate;
    end generate;
  end generate;

  paged: if scatter_gather /= 0 generate
    type scan_state is (idle, read_lookup, read_result, write_lookup, write_result);
    signal state : scan_state;
    signal active_r, selected_r : natural range 0 to reads-1;
    signal active_w, selected_w : natural range reads to slots-1;
    signal found : boolean;
    signal read_cursor, write_cursor, cursor, segment_last, last_byte, page_mask : virtual_address;
    signal read_low, read_high : physical_address;
    signal low, high : unsigned(GLOB_PHYS_ADDR_BITS downto 0);
  begin
    -- For noncontiguous mappings, compare every physical read/write segment
    -- pair. A hole between pages never makes two disjoint descriptors alias.
    -- Until proven safe, a younger descriptor waits. The older can issue
    -- immediately and its retirement cancels an unfinished scan.
    select_pair: process(live, spans, checked, state, active_r, active_w)
    begin
      found <= false;
      selected_r <= active_r;
      selected_w <= active_w;
      if state = idle then
        outer: for r in 0 to reads-1 loop
          for w in reads to slots-1 loop
            if live(r) = '1' and live(w) = '1' and checked(r,w) = '0' and
               not spans(r).wrapped and not spans(w).wrapped then
              found <= true;
              selected_r <= r;
              selected_w <= w;
              exit outer;
            end if;
          end loop;
        end loop;
      end if;
    end process;
    page_mask <= not shift_left(virtual_address'(others => '1'), to_integer(unsigned(chunk_shift)));
    cursor <= read_cursor when state = read_lookup or state = read_result else write_cursor;
    last_byte <= spans(active_r).last when state = read_lookup or state = read_result else spans(active_w).last;
    segment_last <= last_byte when last_byte < (cursor or page_mask) else (cursor or page_mask);
    probe_request <= '1' when state = read_lookup or state = write_lookup else '0';
    probe_page <= std_logic_vector(resize(shift_right(cursor, to_integer(unsigned(chunk_shift))), probe_page'length));
    low <= resize(unsigned(probe_base), low'length) + (cursor and page_mask);
    high <= resize(unsigned(probe_base), high'length) + (segment_last and page_mask);

    scan: process(clk, rst)
    begin
      if rst = '0' then
        state <= idle;
        active_r <= 0;
        active_w <= reads;
        checked <= (others => (others => '0'));
        safe <= (others => (others => '0'));
      elsif rising_edge(clk) then
        if (read_captured = '1' and reply_slot = selected_r) or
           (write_posted = '1' and oldest_write = selected_w) then
          state <= idle;
        else
          case state is
            when idle =>
              if found then
                active_r <= selected_r;
                active_w <= selected_w;
                read_cursor <= spans(selected_r).first;
                write_cursor <= spans(selected_w).first;
                state <= read_lookup;
              end if;
            when read_lookup =>
              if probe_grant = '1' then state <= read_result; end if;
            when read_result =>
              if high(high'high) = '1' then
                checked(active_r,active_w) <= '1';
                state <= idle;
              else
                read_low <= resize(low, read_low'length);
                read_high <= resize(high, read_high'length);
                state <= write_lookup;
              end if;
            when write_lookup =>
              if probe_grant = '1' then state <= write_result; end if;
            when write_result =>
              if high(high'high) = '1' or not apart(read_low, read_high, low, high) then
                checked(active_r,active_w) <= '1';
                state <= idle;
              elsif segment_last /= spans(active_w).last then
                write_cursor <= segment_last + 1;
                state <= write_lookup;
              elsif (read_cursor or page_mask) < spans(active_r).last then
                read_cursor <= (read_cursor or page_mask) + 1;
                write_cursor <= spans(active_w).first;
                state <= read_lookup;
              else
                checked(active_r,active_w) <= '1';
                safe(active_r,active_w) <= '1';
                state <= idle;
              end if;
          end case;
        end if;
        if grant_read = '1' then
          for w in reads to slots-1 loop checked(next_read,w) <= '0'; safe(next_read,w) <= '0'; end loop;
        end if;
        if grant_write = '1' then
          for r in 0 to reads-1 loop checked(r,next_write) <= '0'; safe(r,next_write) <= '0'; end loop;
        end if;
      end if;
    end process;
  end generate;
end architecture;
