#!/usr/bin/env bash
# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
tests=$(cd -- "$(dirname -- "$0")" && pwd)
cd -- "${1:?Expected a compiled ESP simulation directory}"
vcom -quiet -93 "$tests/esp_acc_dma_tb.vhd"
vlog -quiet -sv "$tests/dma_axi_test_memory.sv"
if [[ ${RANGE_DMA:-false} == true && ${2:-} != --slm ]]; then
    vcom -quiet -93 "$tests/esp_dma_ranges_tb.vhd"
    vsim -c -quiet -t 1ps work.esp_dma_ranges_tb -do 'onbreak {quit -code 1}; run -all; quit -f' > range-scoreboard.log
    grep -q 'DMA RANGE SCOREBOARD PASSED' range-scoreboard.log && grep -q 'Errors: 0,' range-scoreboard.log || {
        tail -15 range-scoreboard.log; exit 1;
    }
fi
fixture=
tops=(work.esp_acc_dma_tb)
opts=()
paths=("0 0 true" "0 1 true" "0 -1 true")
if [[ ${2:-} == --slm ]]; then
    rtl=$(cd "$tests/../../.." && pwd)
    vcom -quiet -93 "$rtl/noc/fifo.vhd" "$rtl/sockets/proxy/noc2ahbmst.vhd" "$tests/dma_ahb_test_memory.vhd"
    fixture=slm-
    opts+=(-gAHB_SLM=true)
    paths=("0 -1 true")
fi
if [[ ${2:-} == --coherent ]]; then
    tops+=(work.glbl)
    opts+=(-voptargs=-O0)
    vlog -quiet -sv "$tests/dma_cache_backing.sv"
    vcom -quiet -93 "$tests/dma_cache_test_memory.vhd"
    paths=("1 -1 true" "2 -1 true" "3 -1 true" "3 -1 false")
fi
# Time 32- and 64-beat overlap at the same 2x2 split-issue configuration as D1.
if [[ ${DMA_OVERLAP_PERF:-false} == true ]]; then
    for path in "${paths[@]}"; do
        read -r mode axi l2 <<< "$path"
        for sg in 0 1; do
            for ranged in false true; do
                ordered=true
                if [[ $ranged == true ]]; then ordered=false; fi
                log="overlap-${fixture}sg${sg}-coh${mode}-axi${axi}-l2${l2}-range${ranged}.log"
                vsim -c -quiet -t 1ps "${opts[@]}" -gORDER_TEST=true -gOVERLAP_PERF=true \
                    -gORDERED="$ordered" -gRANGED="$ranged" -gSPLIT_ISSUE=true -gREAD_DEPTH=2 -gWRITE_DEPTH=2 \
                    -gSG="$sg" -gCOH_MODE="$mode" -gAXI_OT="$axi" -gPRIVATE_L2="$l2" "${tops[@]}" \
                    -do 'onbreak {quit -code 1}; run -all; quit -f' > "$log"
                grep -q 'OVERLAP COMPARISON PASSED' "$log" && grep -q 'Errors: 0,' "$log" || {
                    tail -18 "$log"; exit 1;
                }
                echo "PASS $log"
            done
        done
    done
    exit 0
fi
run_case() {
    local test=$1 ordered=$2 split=$3 reads=$4 writes=$5 sg=$6 mode=$7 axi=$8 l2=$9
    local extra=() marker="ORDERED DMA TB PASSED"
    case "$test" in
        credit) extra+=(-gCREDIT_TEST=true); marker="ORDERED CREDIT TB PASSED" ;;
        compare) extra+=(-gPERF_ONLY=true); marker="DISJOINT COMPARISON PASSED" ;;
    esac
    local ranged=false label=$fixture
    if [[ ${RANGE_DMA:-false} == true ]]; then
        label="range-$fixture"
        if [[ $ordered == true ]]; then ranged=true; fi
    fi
    local disjoint=false
    if [[ $ordered == false ]]; then disjoint=true; fi
    local log="order-${label}${test}-sg${sg}-coh${mode}-axi${axi}-l2${l2}-r${reads}w${writes}-split${split}-ordered${ordered}.log"
    vsim -c -quiet -t 1ps "${opts[@]}" "${extra[@]}" -gORDER_TEST=true -gRANGED="$ranged" -gORDERED="$ordered" \
        -gDISJOINT="$disjoint" -gSPLIT_ISSUE="$split" -gREAD_DEPTH="$reads" -gWRITE_DEPTH="$writes" \
        -gSG="$sg" -gCOH_MODE="$mode" -gAXI_OT="$axi" -gPRIVATE_L2="$l2" "${tops[@]}" \
        -do 'onbreak {quit -code 1}; run -all; quit -f' > "$log" || { tail -18 "$log"; return 1; }
    grep -q "$marker" "$log" && grep -q 'Errors: 0,' "$log" || { tail -18 "$log"; return 1; }
    echo "PASS $log"
}
for path in "${paths[@]}"; do
    read -r mode axi l2 <<< "$path"
    for sg in 0 1; do
        for split in false true; do
            for reads in 1 2; do
                for writes in 1 2; do
                    run_case hazards true "$split" "$reads" "$writes" "$sg" "$mode" "$axi" "$l2"
                done
            done
        done
        run_case compare false true 2 2 "$sg" "$mode" "$axi" "$l2"
    done
    if [[ $axi != -1 ]]; then run_case credit true true 2 2 1 "$mode" "$axi" "$l2"; fi
done
