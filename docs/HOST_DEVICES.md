# Devices across PCIe: the card / host split (design note, 2026-12-15)

Status: design, nothing built.  The m68k design no longer fits the Ultra96's
ZU3EG (120K LUTs in SMALL_CONFIG against 70.5K), so FPGA runs move to an AWS
FPGA card, and the host side of the machine moves from the Zynq's Arm cores
to the x86 host across PCIe.

## The split stays; the interface changes

As on the Zynq, the FPGA holds the core and a little system logic (the
interrupt controller), and the rest of the machine is C++ on the host
(q800sim's device models).  On the Zynq, memory shared between the fabric
and the Arm was the interface for many devices, and the core's snoop port
kept it coherent; that was fine there, since a snoop was a few hundred
nanoseconds.  Over PCIe every snoop handshake and every host read of guest
memory is a microsecond-plus round trip, so:

**The rule: after boot the host never reads or writes guest memory.**  All
guest RAM (and video RAM) lives on the card, behind the L2.  Only the core
and on-card engines touch it, so coherence is entirely on-card, and nothing
on PCIe ever needs a snoop.  The host and the card exchange data only
through explicit message rings that the core can never cache.

This is henry's rule already (henry-the-wannabe-ip22-soc,
`docs/arm-device-protocol.md`, invariant 1), and henry has the logic.  The
work is to reuse its mechanisms, not invent new ones.

## What henry has

| henry | What it does | Reuse here |
|---|---|---|
| `rtl/dma_snoop_shim.sv` | Makes one DMA master coherent with the inclusive L2: per access, WBINV-snoop the line (the L2 probes the L1D), access DRAM, WBINV again after a write | As is: the m68k core_l1d_l1i has the same L2 snoop port (`snoop_req_valid/addr/ack/wbinv`, `snoop_done`) |
| `rtl/dma_engine.sv` | One engine, several channels (SCSI, ENET TX, ENET RX, VDMA) taking turns on one memory port behind the shim | The engine and its channel structure; the descriptor walks are new (SONIC's, not HPC3's) |
| Staging rings | Producer/consumer rings and slots in memory the core cannot reach; the host rings doorbells, the card publishes its indices; payload, then entry, then index | The protocol as is; where the rings live changes (below) |
| `rtl/gio_window.sv` | A host-served device window: each CPU access becomes a 16-byte record in a ring; stores are posted, a load is held until the host answers | For register devices the host serves (rarely read) |
| `scsi_shim.sv`, `enet_shim.sv`, `ioc.sv` (Z8530 SCC), `int3.sv`, the ds1386 clock in `hpc3.sv` | Register models in RTL, so the guest's polling stays on the card | The pattern; the SCC directly |
| `sim/ring_service.h` | One servicer source for the testbench and the board | The same: one servicer for the Verilator testbench and the AWS host |

## What changes for PCIe

1. **Ring placement follows direction.**  Over PCIe, writes are posted
   (cheap, no wait) and reads are round trips.  So each side only writes
   across the link and only reads its own memory:
   - host -> card (RX frames, SCSI read data, doorbells): rings and slots in
     card memory; the host fills them with posted writes and rings a BAR
     doorbell register.
   - card -> host (TX frames, SCSI write data, access records, video
     frames, the card's indices): rings in host memory; the card writes
     them as a PCIe master, payload then entry then index, and the host
     polls its own DRAM.

   On the Zynq both sides polled one shared DDR; here the card needs a
   PCIe master path to host memory (open: what the AWS shell provides).
2. **Held loads cost a round trip.**  A `gio_window`-style READ holds the
   CPU until the host answers: at least a PCIe round trip plus the host's
   poll interval.  So any register the guest reads often must be an RTL
   model on the card, and the host-served window is for registers read
   rarely.  Stores stay posted records.
3. **No `ext_flush_*`, no snoop FIFO from the host.**  The core's
   host-facing flush and snoop ports are unused; only on-card engines drive
   the snoop port, through `dma_snoop_shim`.

## The Quadra 800's devices

(io offsets from q800sim `q800.cc`; the I/O block is at 0x50000000.)

| Device | What the guest does | Where it goes |
|---|---|---|
| VIA1, VIA2 (`via.cc`) | Interrupt flags and enables, timers T1/T2 (the 60 Hz tick, delays), polled hard | RTL register models, timers included (henry's i8254 and ds1386 are the precedent).  The interrupt controller: VIA and device lines to the 68040's IPL, as `int3.sv` |
| RTC / PRAM (bit-banged through VIA1 port B) | Serial clock and data bits, one register access per bit | RTL, behind the VIA (as henry's ds1386); the host loads and saves PRAM contents at boot and exit |
| ADB (VIA1 shift register) | Keyboard and mouse transactions | The transceiver in RTL; key and mouse events arrive from the host on a ring |
| SCC (`escc.cc`, Z8530) | Serial ports; the console for Linux / NetBSD | henry's `ioc.sv` SCC, its Tx/Rx bytes on rings |
| SCSI (`esp.cc`, 53C96) | Register model, then **pseudo-DMA**: the CPU moves every byte through the PDMA window | The register model and a per-command mailbox in RTL (as `scsi_shim.sv`); the PDMA window reads and writes an on-card data buffer the host streams in bulk (henry's SCSI READ staging and WRITE capture).  No engine walks guest memory: the CPU is the mover, so no snoops at all |
| SONIC Ethernet (`sonic.cc`) | A real bus master: transmit descriptors, the receive resource list, receive descriptors, CAM loads | A `dma_engine` channel set for SONIC's descriptor formats, through `dma_snoop_shim`; frames cross on TX/RX slot rings exactly as henry's ENET (drop on a full ring, as Ethernet may) |
| Video (DAFB registers and 1 MB VRAM, `q800.cc`) | The CPU draws into VRAM; the DAFB sets the mode and palette | VRAM in card memory; the DAFB registers in RTL; a scanout channel reads the frame buffer through the shim and posts frames to host memory.  Tearing is acceptable, and it works whatever cache mode Mac OS gives VRAM |
| ASC sound | Sample FIFOs written by the CPU, level interrupts | The FIFOs and their status in RTL; the host drains samples in bulk |
| SWIM floppy | | Not needed (boot from SCSI); bus-error or read-zero |

### Measured: what Mac OS 7.5.3 touches (q800sim, 2026-12-15)

A Quadra 800 ROM boot of the 7.5.3 install CD to an idle Finder, with
per-register access counters on q800sim's device window (a scratch build,
`Q8_IOCOUNT`; not in any repo).  Guest time is q800sim's 40 ns per
instruction (25 MIPS).  Accesses per guest second:

| Phase (instructions) | ESP regs | PDMA (4 B) | VIA2 | VIA1 | DAFB | VRAM writes |
|---|---|---|---|---|---|---|
| ROM, SCSI scan (0-2.45B, 98 s) | 3.59M rd, 0.99M wr | 170 | 70K rd | 15K rd, 2.7K wr | 2.6K rd | 5.4K |
| System load (2.45-2.75B, 12 s) | 3.09M rd, 0.70M wr | 27K | 320K rd | 12K rd, 2.9K wr | 18K rd | 26K |
| Extensions, Finder draw (2.75-3.0B, 10 s) | 68K rd | 45K | 0.3K | 11K rd, 2.6K wr | 60 | 58K |
| Finder idle (3.0-3.5B, 20 s) | 0 | 0 | 241 rd, 120 wr | 10.7K rd, 2.3K wr | 60 | 0 |

What the counts say:

- **Every hot read is a poll loop, and every one is SCSI.**  Through the
  ROM's SCSI manager, the status register (r4) alone takes 2.1M reads a
  second; the interrupt, FIFO-flags and command registers each take about
  0.5M.  VIA2's IFR is read as a longword up to 320K a second, waiting on
  the SCSI DRQ / IRQ lines.  A poll's count only measures how long the
  device takes to answer, not work done.  On a host-served window each
  poll becomes a PCIe round trip (about 1-2 us), so the loop simply spins
  fewer times.  The device's own latency still sets the time to completion,
  as long as status is answered on the card.  So the ESP's status,
  interrupt and FIFO-flags registers, and VIA2's IFR, go in RTL.
- **PDMA is the real data path:** one 4-byte read per longword, 45K a
  second while the Finder loads.  Host-served, that is a round trip per
  4 bytes.  This confirms the plan above: an on-card buffer the host
  streams ahead.
- **Steady state is cheap.**  In an idle Finder only VIA1 is busy: about
  10.7K reads and 2.3K writes a second.  That is port B (ADB state, 6.2K),
  the shift register and ACR (1.7K, ADB auto-poll), and IFR/IER (2.6K, one
  VIA1 interrupt every ~0.75 ms).  VIA2 and the DAFB see 60 a second (the
  VBL).  Even host-served, VIA1 would cost 10-20 ms of every second.  It
  belongs in RTL for interrupt latency, not bandwidth.
- **The SCC is idle** under Mac OS (127 reads a second in the ROM, none
  after).  ASC: about 60K reads and 120K writes in the whole boot (the
  chime; unmodeled).  SONIC: none.
- **VRAM is write-mostly** (58K writes a second while drawing, about 1K
  reads).  Posted writes into card memory are right.

## Order

1. The host link: BAR doorbells, the card's PCIe master writes into host
   rings, one shared servicer for the testbench and the host (from
   `ring_service.h`).  Console first (SCC), so a boot is visible.
2. The register models the guest polls: VIAs with timers, RTC/PRAM, the
   interrupt controller.  Then SCSI (register model plus the PDMA data
   buffer) for a disk boot.
3. Video scanout.
4. SONIC on `dma_engine` + `dma_snoop_shim`; ADB events; ASC.

## The AWS F2 shell (from its documents, 2026-12-18; not yet built or tested)

From the aws-fpga f2 branch and the F2 HDK documents.  The ring model needs
no DMA engine in the shell.

| Need | F2 path | Notes |
|---|---|---|
| Card-to-host rings (the card writes host memory) | PCIM | 512-bit AXI4, physical addresses, full 64 B beats, INCR bursts, no 4 KB crossing.  An 8 us timeout disables PCIM until the AFI is reloaded.  The SDK cannot pin a host buffer or give its address: a small kernel module (`dma_alloc_coherent`) or hugepages plus pagemap.  IOMMU: unverified |
| Doorbells, card registers | OCL: AppPF BAR0, 32-bit AXI-Lite | Host side `fpga_pci_poke` / `fpga_pci_peek` (`sdk/userspace/include/fpga_pci.h`) |
| Host-to-card rings (host writes card memory) | PCIS: AppPF BAR4, 512-bit | 64 B beats only; write-combining needs our own mapping |
| Guest RAM | DDR4, one 64 GB channel | AWS `sh_ddr` wrapper, a 512-bit AXI4 port at 250 MHz.  Also 16 GB HBM on 32 AXI3 channels; its monitor APB ports must be wired or AFI creation fails |
| Interrupts to the host | 16 MSI-X sources (`cl_sh_apppf_irq_req`) | Needs a host kernel driver we write |
| Clocks | `clk_main_a0` 250 MHz | Core clocks from the `AWS_CLK_GEN` recipes or our own MMCM |
| Area | Small Shell: 88% of the VU47P to the CL (no DMA); XDMA Shell: 80% | ~120K LUTs is small here |
| Simulation | The shell testbench on XSIM, VCS or Questa | Not Verilator |

Erratum: Function Level Reset is broken on F2 (aws-fpga #811).  henry goes
first as the pipeclean; its F2 CL wrapper is to be reused here.

## Open questions

- (The shell: answered above, from the documents only.)  Still open: the
  host-buffer pinning (a kernel module or hugepages) and whether there is
  an IOMMU in the way of PCIM's physical addresses.
- Scanout snoop load: snooping every line of a 640x480x8 frame is about
  19K snoops a frame; at 60 Hz that is 1.2M a second, and the L2 serves a
  snoop only when idle.  If it costs the core, scan at 20-30 Hz, or skip
  the snoop when the page is cache-inhibited.
- (Answered above: the ESP status registers, VIA2 IFR and the PDMA window
  are the hot reads; VIA1 is steady but light.)  Still open: the same
  counts for a Linux boot, whose SCSI and SCC drivers use interrupts
  rather than polls.
