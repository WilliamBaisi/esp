# Step 1 review — native DMA P2P receiver

On the Stage 2b handoff (`29ff5ca4b`), two generated sockets complete an eight-beat transfer in uncached mode. Changing the receiving accelerator to full coherence causes its private L2 to accept a write command for the P2P read. The producer receives no request.

| Cycles after the receiver grants the read | Uncached receiver | Fully coherent receiver |
| --- | --- | --- |
| 0 | Accepts 16 native 32-bit words | Accepts the same descriptor |
| 2 | Enqueues a NoC6 `REQ_P2P` addressed to the producer | Holds the same decoded peer header, asserts `coherent_dma_write`, and handshakes with the private L2 at address zero and length eight |
| 3–6 | Producer takes the request, then enqueues a NoC4 `RSP_P2P` | No request reaches the producer |
| 8–18 | Receiver accepts beats 1–8, with `last` on beat 8 at cycle 15. Producer and receiver report DONE at cycles 17 and 18 | Neither endpoint completes |
| 128 | Both DONE bits remain set | Zero request flits, response flits, L2 write payload beats, or accelerator read beats |

The pair uses production SocketGen wrappers, DMA controllers, TLBs and a real MESI private L2 on the receiver in both runs. A test accelerator at each native port supplies or checks the fixed transfer. Four-entry FIFOs connect the socket ports corresponding to NoC6 and NoC4. Coordinates in the trace are (y,x). The test uses direct addressing on a 64-bit VC707 fixture. The native descriptor sidebands idle at zero after the grant. This is socket-level evidence; no mesh routers, external memory or FPGA are part of the experiment. The observed cache event is a command handshake. No cache write data was transferred.

## Where to change the design in Step 2

The direct `rd_handshake` path chooses `fully_coherent_request` from the effective coherence mode. In that state, `DMA_TO_DEV` is recognized as a read and the remaining message types take the write path, including the saved `REQ_P2P`. The generated wrapper also connects the ordinary DMA stream to the private L2 while in full coherence. Step 2 should identify a consumer P2P transaction in the read dispatcher and select the physical peer queues for its request and replies through the final beat. Ordinary fully coherent memory transactions still need their private-cache route. Regression coverage should exercise the addressing modes and switching between peer and memory requests.

## Reproduce

Use Linux, Questa with mixed-language support (verified with 2024.1_2), the Vivado 2023.2 simulation sources and the normal ESP SoCGen build dependencies. Initialize the MESI submodule, put Questa on PATH, and set `XILINX_VIVADO` to your Vivado installation. From the repository root, use a new simulation directory.

```bash
git submodule update --init -- rtl/caches/esp-caches
bash rtl/sockets/proxy/sim/p2p_pair/run.sh ../dma-pair-step1 --reproduce
```

The script checks the successful uncached transfer in `rx-uncached.log`, the expected failure of the fully coherent delivery assertion in `rx-full-delivery.log`, and the full 128-cycle diagnostic trace in `rx-full-observation.log`. Omit `--reproduce` to require correct delivery in both modes. That functional check exits unsuccessfully on the handoff RTL and can be used as an acceptance test for the receiver fix.
