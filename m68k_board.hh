/* The Quadra 800 board for ooo_core --m68k --q800 (docs/FE68K.md, Milestone 2,
 * B1 / B2): q800sim's q800_t (~/code/q800sim q800.cc: VIA1 / VIA2, the SCC,
 * the ESP and its disks, the SONIC, the built-in video), hosted by the
 * testbench as top.cc hosted ss10sim's sun4m_t.  q800sim's types (state_t,
 * bus_t, esp_t, escc_t, scsi_dev_t, ...) collide with this tree's, so they
 * stay behind this interface: m68k_board.cc and the q800sim objects are built
 * with the Makefile's Q8_FLAGS (the renames).
 *
 * The board's time base is the checker's 68040 (m68k_ref): q800_t reads only
 * its instruction count (and pc, for its logs).  A device access the RTL makes
 * is non-speculative (at the ROB head, or in a serialized re-run: FE68K.md
 * B0), so every older instruction has retired and the reference has stepped
 * it: the board sees the access at the instruction count q800sim itself would.
 *
 * The memory map (B2), physical:
 *   RAM   [0, 0x40000000)                      the memory image (sparse_mem)
 *   VRAM  [0xf9000000, 0xf9400000)             the memory image
 *   everything else (the ROM, the I/O window 0x50000000-0x53ffffff, the
 *   machine ID, the DAFB registers, NuBus, unmapped space): the board. */
#ifndef __m68k_board_hh__
#define __m68k_board_hh__

#include <cstdint>
#include <functional>
#include <string>
#include <vector>

class m68k_ref;

class m68k_board {
public:
  m68k_board(uint32_t ram_mb, uint32_t rtc_seconds);
  ~m68k_board();
  /* the time base: the reference CPU (set before the first device access) */
  void set_cpu(m68k_ref *ref);
  /* q800sim's direct Linux boot (q800_t::load_linux): the kernel's PT_LOAD
   * segments, the initrd at the top of RAM, the bootinfo records past the
   * kernel, the reset PC at RAM 4 (the SP at RAM 0 stays 0).  Into the
   * board's RAM; the caller copies it into the memory images (ram()) */
  bool load_linux(const std::string &kernel, const std::string &initrd, const std::string &append);
  uint32_t ram_size() const;
  const uint8_t *ram() const;
  /* the reset PC and SP (RAM 4 and 0) */
  uint32_t reset_pc() const;
  uint32_t reset_sp() const;
  /* an address the board serves (not RAM, VRAM or ROM) */
  static bool is_device(uint32_t pa);
  /* the ROM (q800.cc ROM_BASE and its ROM_ALIAS, ROM_SIZE each): memory to
   * the core, cacheable and read-only.  Its bytes go into both memory images
   * at both addresses; the reference drops a store there, as q800sim does */
  static constexpr uint32_t ROM_BASE = 0x40800000u, ROM_ALIAS = 0x40000000u, ROM_SIZE = 0x100000u;
  static bool is_rom(uint32_t pa);
  /* the board's ROM image (a checkpoint's, or set_rom's; empty in a direct
   * Linux boot, where q800sim's fake ROM reads 0) */
  const std::vector<uint8_t> &rom() const;
  /* test-only (--q800-rom): an image as the board's ROM, with the direct
   * boot (no reset vectors from it, no ROM-boot device modes) */
  bool set_rom(const std::vector<uint8_t> &image);
  /* MA (FE68K.md): the board makes a 2- or 4-byte access at pa as its byte
   * accesses in ascending order (q800_t::io_read / io_write's byte-wide
   * devices: VIA1 / VIA2, the SCC, the ESP's registers, unmodelled I/O; the
   * the SONIC's PROM), so the core's byte pieces of a misaligned
   * device access do to it what q800sim's one access does.  False for the
   * SONIC's registers, the ESP's pseudo-DMA port, the machine ID, the DAFB
   * and unmapped space */
  static bool bytewise(uint32_t pa);
  /* one device access, size 1, 2 or 4: q800_t::read / write.  false: a bus
   * error */
  bool read(uint32_t pa, int size, uint32_t &v);
  bool write(uint32_t pa, int size, uint32_t v);
  /* B8: a q800sim checkpoint (q800_t::restore_checkpoint: RAM, VRAM, the
   * DAFB, the VIAs, the SCC, the ESP, the SONIC, idle time) restored with the
   * board's stand-in CPU, whose state then goes to the reference
   * (copy_cpu_to: m68k_ref::set_q8_state); set_cpu(ref) after that, so the
   * board's clock continues from the checkpoint's instruction count.  The
   * caller attaches the disks (q800sim saves clones as F.scsiN) */
  bool restore(const std::string &path);
  void copy_cpu_to(m68k_ref *ref);
  bool attach_scsi(int id, bool cdrom, const std::string &path);
  static constexpr uint32_t VRAM_BASE = 0xf9000000u, VRAM_SIZE = 0x400000u;
  const uint8_t *vram() const;
  /* the video controller's colour table, 256 x {R, G, B}, as the core's
   * device writes left it: the Mac q800sim's DAFB model (dafb.cc); nullptr
   * with a q800sim that keeps the DAFB as plain registers */
  const uint8_t *clut() const;
  /* the interrupt level the glue presents (q800_t::irq_level) */
  int irq_level();
  /* B5: while the CPU is stopped, advance the board's time to its next
   * device event (q800_t::idle_until_event, as q800sim's main loop does
   * before each stopped step) */
  void idle_until_event();
  /* B7: the SONIC's DMA (q800sim's sonic.dma reads and writes q800_t's own
   * RAM, which here is no one's memory) goes to f instead: pa, the bytes, and
   * the direction (to_mem: a write into RAM) */
  void set_dma(std::function<void(uint32_t pa, void *buf, uint32_t len, bool to_mem)> f);
  /* q800sim's bus-error log (stderr) */
  void set_trace_unmapped(bool on);
  /* B3, the console: the SCC's channel A (Linux's ttyS0).  The board prints
   * every byte it transmits on stdout itself (escc_t::write, as q800sim
   * does); on_tx also sees each one (escc_t::on_tx: the console script's
   * text).  console_in queues bytes for the channel's receiver
   * (escc_t::console_in), which irq_level()'s scc.poll() takes one at a time
   * while the receiver is free. */
  void set_on_tx(std::function<void(uint8_t)> f);
  void console_in(const std::string &keys);
  size_t console_pending() const;
private:
  struct impl;
  impl *p;
};

#endif
