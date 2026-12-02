#!/usr/bin/env bash
# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage: $0 <new simulation directory> [generated Spandex RTL directory]" >&2
    exit 2
fi
: "${XILINX_VIVADO:?Set XILINX_VIVADO to your Vivado installation}"
testdir=$(cd -- "$(dirname -- "$0")" && pwd)
repo=$(cd -- "$testdir/../../../../.." && pwd)
rtl=$repo/rtl
cache=$rtl/caches/esp-caches
[[ -d "$cache/l2/rtl" ]] || { echo 'Initialize rtl/caches/esp-caches for the MESI L2.' >&2; exit 2; }
spandex=
if [[ $# == 2 ]]; then
    spandex=$(cd -- "$2" && pwd)
    [[ -d "$spandex/sccs/l2_spandex" && -d "$spandex/memgen/l2_spandex" ]] || {
        echo "Expected generated sccs/l2_spandex and memgen/l2_spandex under $spandex" >&2; exit 2;
    }
fi
board=xilinx-vc707-xc7vx485t
mkdir -- "$1"
cd -- "$1"
socgen=$PWD/board/socgen/esp
socketgen=$PWD/socketgen
acc=tech/acc/p2pprobe_rtl
mkdir -p "$socgen" "$socketgen" "$acc/p2pprobe_rtl_basic_dma64" tech/sccs axi
cp "$testdir/endpoint.xml" "$acc/p2pprobe_rtl.xml"
if [[ ${RANGE_DMA:-false} == true ]]; then
    sed -i 's/disjoint_dma="1"/range_dma="1"/' "$acc/p2pprobe_rtl.xml"
elif [[ ${ORDERED_DMA:-false} == true ]]; then
    sed -i 's/disjoint_dma="1"/ordered_dma="1"/' "$acc/p2pprobe_rtl.xml"
fi
cp "$repo/socs/$board/"{Makefile,top.vhd} board/
sed 's/^#CONFIG_CACHE_EN is not set$/CONFIG_CACHE_EN = y/' \
    "$repo/socs/defconfig/esp_${board}_defconfig" > "$socgen/.esp_config"
if [[ -n $spandex ]]; then
    ln -s "$spandex/sccs/l2_spandex" tech/sccs/l2_spandex
    sed -i 's/^CONFIG_CACHE_RTL = y$/#CONFIG_CACHE_RTL is not set/;
            s/^#CONFIG_CACHE_SPANDEX is not set$/CONFIG_CACHE_SPANDEX = y/' "$socgen/.esp_config"
fi
echo 'CONFIG_DMA_MAX_READS = 2' >> "$socgen/.esp_config"
(cd board && make ESP_ROOT="$repo" SCCS= esp-config)
python3 "$repo/tools/socketgen/socketgen.py" 64 ariane 128 64 tech axi \
    "$repo/tools/socketgen/templates" "$socketgen"
vmap -c >/dev/null
vlib work
vlib unisim
vmap unisim unisim
vcom -quiet -93 -work unisim "$XILINX_VIVADO/data/vhdl/src/unisims/unisim_retarget_VCOMP.vhd"
vcom -quiet -93 "$socgen/esp_global.vhd" "$rtl"/misc/stdlib/{version,stdlib,config_types,config}.vhd \
    "$rtl/techmap/maps/gencomp.vhd" "$socketgen"/{sld_devices,genacc,allcaches}.vhd \
    "$rtl"/sockets/bus/{amba,devices}.vhd "$rtl/cores/leon3/coretypes.vhd" \
    "$rtl/sockets/proxy/esp_acc_regmap.vhd" "$rtl/sockets/monitor/monitor_pkg.vhd" \
    "$rtl/noc/nocpackage.vhd" "$rtl/misc/misc.vhd" "$rtl/caches/cachepackage.vhd" \
    "$rtl/sockets/csr/esp_noc_csr_pkg.vhd" "$rtl/sockets/proxy/tile.vhd"
vcom -quiet -93 "$rtl/techmap/maps/allmem.vhd" "$rtl/techmap/inferred/memory_inferred.vhd" \
    "$rtl/techmap/virtex7/memory_unisim.vhd" "$rtl/techmap/maps/syncram.vhd" \
    "$rtl/sockets/proxy/esp_dma_ranges.vhd" "$rtl/sockets/proxy/esp_acc_tlb.vhd" "$rtl/sockets/proxy/esp_acc_dma.vhd" \
    "$rtl/cores/leon3/leon3.vhd" "$socgen/../grlib/grlib_config.vhd" "$socgen/socmap.vhd" \
    "$rtl/caches/gencaches.vhd" "$socketgen/caches.vhd" "$rtl/noc/fifo.vhd" "$rtl/caches/l2_acc_wrapper.vhd"
vlog -quiet -sv +define+FPGA_CACHE_MEM+STATS_ENABLE +incdir+"$socgen" \
    +incdir+"$cache/common/defs" +incdir+"$cache/l2/rtl" \
    "$cache"/common/rtl/*.sv "$cache"/l2/rtl/*.sv
if [[ -n $spandex ]]; then
    vlog -quiet "$spandex"/memgen/l2_spandex/*.v "$spandex"/sccs/l2_spandex/*/*.v
fi
v=$XILINX_VIVADO/data/verilog/src
vlog -quiet "$rtl"/techmap/virtex7/mem/BRAM*.v \
    "$v"/retarget/RAMB16_S{1_S1,2_S2,4_S4,9_S9,18_S18,36_S36}.v \
    "$v"/unisims/RAMB{18,36}E1.v "$v/glbl.v"
vcom -quiet -93 "$testdir/endpoint.vhd" "$socketgen/noc_p2pprobe_rtl.vhd"
vcom -quiet -2008 "$testdir/tb.vhd"
# The original Step 1 reproducer remains at native-dma/p2p-receiver-step1.
# Exercise the two established ESP plane assignments with real sockets.
opts=(-voptargs=+acc)
if [[ -n $spandex ]]; then opts=(-voptargs="-O0 +acc"); fi
for pair in "0 0" "0 3" "3 0" "3 3" "1 1" "1 2" "2 1" "2 2"; do
    read -r tx rx <<< "$pair"
    log="tx-$tx-rx-$rx.log"
    vsim -c -quiet -t 1ps "${opts[@]}" -gTX_MODE="$tx" -gRX_MODE="$rx" \
        work.dma_p2p_pair_tb work.glbl -do 'onbreak {quit -code 1}; run -all; quit -f' > "$log"
    grep -q 'PAIR TEST PASSED' "$log" && grep -q 'Errors: 0,' "$log" || {
        tail -15 "$log" >&2; exit 1;
    }
    echo "PASS producer mode $tx, receiver mode $rx"
done
