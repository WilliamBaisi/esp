# Native DMA P2P receiver checkpoint

The receiver uses the captured peer selection to route its request and every return packet through the physical NoC queues. A fully coherent memory request from the same accelerator uses the private L2. The socket and its generated wrapper share one route-select signal. The receiver compares each peer packet tail with the saved transfer length in DMA beats. This lets a producer satisfy a read with several shorter descriptors even if the consumer presents new values on its control port immediately after grant.

The receiver RTL is pinned at `0d77131f7` on the Stage 2b + P2P development line.

## Two-socket regression

The fixture connects two generated accelerator sockets with four-entry FIFOs on the physical NoC4 and NoC6 ports. Each socket has a private L2. One consumer requests eight 64-bit beats, drops its descriptor fields after grant, and stalls its read port. The producer provides three beats in its first descriptor and five in its second. The test checks the peer coordinates, the request length, both response headers and tails, stable data under backpressure, every accepted beat and both DONE statuses. Only beat eight may assert the accelerator's last signal. A FULL-mode endpoint completes its normal cache flush or fence.

ESP assigns P2P planes using each endpoint's effective runtime mode. The runner exercises all ordered pairs within each row.

| Effective modes of the two endpoints | Consumer request | Producer response |
| --- | --- | --- |
| NONE, FULL with a private L2 | NoC6 | NoC4 |
| LLC, RECALL | NoC4 | NoC6 |

In the NONE-producer / FULL-receiver run, the receiver granted the read at cycle 0 and accepted its eighth beat at cycle 24 on both backends. Its DONE status followed at cycle 4,127 on MESI and cycle 35 on Spandex with this particular cache configuration. Restoring the live descriptor-length comparison while keeping the routing fix made the test fail on the first packet's tail.

Endpoints in different rows select incompatible planes. A tile configured for FULL with no private L2 uses RECALL when the LLC is enabled.

With Questa and the ESP SoCGen build dependencies installed, set `XILINX_VIVADO` and run from the ESP root. Each invocation creates a new simulation directory.

```bash
git submodule update --init -- rtl/caches/esp-caches
bash rtl/sockets/proxy/sim/p2p_pair/run.sh ../p2p-pair-mesi
bash rtl/sockets/proxy/sim/p2p_pair/run.sh ../p2p-pair-spandex /path/to/generated-spandex-rtl
```

The optional Spandex directory contains `sccs/l2_spandex` and `memgen/l2_spandex` for the 512-set, four-way accelerator L2 with 128-bit lines and 64-bit words. The Stage 1 cache RTL archive provides this layout. Each simulator transcript records the two mode settings in its filename.

## Checking a P2P launch in software

A consumer sends one request to its producer and waits for data. If the producer listens on the other plane, it never sees that request. For example, with an LLC present, a producer in NONE listens on NoC6 while a consumer in RECALL sends on NoC4. Changing the consumer to NONE makes the link compatible. NONE and FULL also work together when the FULL endpoint has a private L2.

**Linux.** Submit both endpoints in the same `esp_run` or `esp_run_parallel` call and use their canonical ESP device names. Before starting the first worker, libesp checks each enabled consumer's static sources and each selectable entry in its dynamic YX table against enabled peers in that launch. It checks each multicast connection individually. Independent pipelines can use different plane assignments. A mismatch terminates the call through libesp's usual fatal-error path and identifies the producer, consumer, effective modes and request planes.

The dynamic table describes possible peers. The accelerator chooses the entry later. Limit the table to the peers it can select in this invocation. When several enabled invocations share a peer name, the check considers each a candidate. For a peer started in another call or process, the application coordinates the two configurations. A direct-ioctl orchestrator can query `ESP_IOC_P2P_MODE` on both device descriptors before starting either endpoint. It passes the requested mode, footprint and reuse factor for the upcoming invocation and reads back `effective`.

Generate the board configuration with `make esp-config`, rebuild and install the matching `esp.ko`, and relink applications with the updated `libesp.a`. SoCGen records the LLC setting and private accelerator L2 locations used by the bitstream. The driver uses the same AUTO policy for the query and the eventual transfer. It leaves the application's descriptor intact. Two explicit NONE endpoints, or two endpoints each explicitly using LLC or RECALL, are compatible on every topology and need no query. When a query is necessary, an older driver reports an error before the launch.

**Bare metal.** Before writing `CMD_MASK_START` to either endpoint, choose an explicit mode for each socket. With the LLC disabled every socket uses NONE. With the LLC enabled, a socket configured for FULL without a private L2 uses RECALL. Use the table above to check the resulting request plane for every producer/consumer pair, including every multicast consumer and every selectable dynamic peer. Two sockets programmed for FULL can therefore be incompatible when only one has a private L2. The bare-metal helpers `esp_p2p_init` and `esp_set_acc_yx_table` program peer addresses. The application owns this mode check.

**Verification.** Run the host regression from the ESP root.

```sh
python3 soft/common/drivers/linux/libesp/tests/p2p_launch.py
```

The test drives both public launch functions with simulated device I/O and the driver's production mode-selection code. It checks 648 ordered combinations across LLC presence, per-endpoint L2 presence, explicit modes and AUTO thresholds. Thirteen additional cases cover dynamic selection, multicast, independent pipelines, cross-group launch, disabled peers, ordinary memory, old drivers and malformed configuration. Every rejected case requires zero device starts. Compatible cases check which descriptors reach the device and retain their requested mode. In a separate replay on the two generated RTL sockets, all eight compatible ordered pairs completed on MESI and on Spandex. The Linux module and library also cross-built for RISC-V and LEON3. The host regression and RTL simulation run separately. A Linux-on-board end-to-end launch remains pending.

## Memory and peer reads in one invocation

The native socket regression also drives an ordinary read, selects a peer with the next descriptor's user field, clears that field immediately after grant, then issues another ordinary read. The scoreboard checks the data for all three transfers. This uses direct and scatter-gather addressing, including the real page-table fetch in the latter case. The cache-enabled cases use the production private L2 and LLC and a modeled peer. The FULL-without-L2 case exercises the fallback. Run `rtl/sockets/proxy/sim/run_dma_tb.sh` in the corresponding compiled workspace, adding `--coherent` for the MESI and Spandex fixtures.

The earlier reproducer is preserved at `native-dma/p2p-receiver-step1` (`867ae3254`). In that version the private L2 accepted a write command for a peer read and the producer received no request.
