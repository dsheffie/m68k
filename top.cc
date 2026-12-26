/* first: disassemble.hh (via top.hh) #defines names uisa.h uses (FMT_S, FMT_L) */
#include "uisa_iss.hh"
#include "top.hh"
#include <cstring>
#include <deque>
#include "sun4m.hh"
#include "ckpt.hh"
#include <iterator>
#include "fe68k.hh"
#include "m68k_ref.hh"
#include "m68k_board.hh"
#include "m68k_console.hh"
#include <map>
#include <array>
#include <algorithm>
#include <vector>
#include <sstream>

/* uisa Verilator testbench.  s holds the memory image the RTL's
 * memory port serves, and g_rtl_r the 64 integer registers the RTL's retire
 * stream writes back; g_iss is the checker, a uisa ISS (uisa_iss.hh) on ss's
 * memory, stepped once per retired instruction.  After each cycle's
 * retirements every register and the committed 68k flags (NZVC and X, each
 * its own rename: rtl_ccr) are compared.  A run ends where the core halts on
 * a fault at the ROB head (gexit, halt, an illegal or out-of-scope op, an
 * mfault, a guest trap); the ISS must stop at the same pc for the same reason, and the
 * flushed memory must match the ISS's byte for byte.
 *
 * The program image (-f) is a text file (uisa_tests/mkimg.py writes them):
 *   @<hex address>     the next words go here
 *   <hex word> ...     32-bit words, stored big-endian
 *   entry <hex address>
 *   # comment
 *
 * What follows describes the SPARC testbench this came from; the sun4m board
 * and checkpoint paths are unused (and the checkpoint option is gone).
 * SPARC V8 Verilator testbench.  s = the architectural state the RTL's retire
 * stream writes back (and the memory image the RTL's memory port serves); ss =
 * the checker ISS (interpret.cc), stepped once per retired instruction.
 *
 * Devices: with --checkpoint (an ss10sim full-system checkpoint) the memory
 * port serves RAM below ram_size and the sun4m devices (sun4m.cc, the same code
 * ss10sim runs) above it.  The device side effects happen once: an RTL device
 * load reads the board and its value is queued for the checker's replay (the
 * RTL issues uncached loads only at the ROB head, so the queue is in retire
 * order); a device store is performed when the checker retires it, and the
 * RTL's later write is only compared against it.  Time is the retired
 * instruction count (ss->icnt), as in ss10sim, so a run follows the same
 * device timeline the checkpoint did.  The board's interrupt level drives the
 * core's irl; the checker takes an interrupt where the RTL reports it took one. */

bool globals::enClockFuncts = false;
uint64_t globals::cycle = 0;
bool globals::trace_retirement = false;
bool globals::trace_fp = false;
bool globals::report_syscalls = false;

static state_t *s = nullptr;
static state_t *ss = nullptr;
static uisa_iss::machine *g_iss = nullptr;
static uint32_t g_rtl_r[64] = {0};

/* --m68k (docs/FE68K.md): the core runs 68k code through the C++ front end
 * (fe.sv, fe68k.cc) instead of the l1i and fe_uisa.  The checker is then
 * q800sim's 68040 interpreter (m68k_ref.hh) on ss's memory, stepped once per
 * retired 68k instruction (a uop with insn_end); after each retirement slot
 * that ends one, d0-d7 / a0-a7 (arch registers 32..47) and the CCR are
 * compared as of that slot (a later slot's writes, the next instruction's
 * first uops, land after), and the next retirement's pc must be the reference's pc (where
 * the last went: its fall-through or its branch's target).  The run ends at the end opword (BKPT #0,
 * fe68k_scope.hh HALT_OPWORD, delivered as a uisa halt): the reference must
 * be at that pc, and memory (flushed) must match byte for byte.  An
 * instruction outside the front end's slice is delivered as an illegal uop,
 * so the core stops at it: "M68K NOT IN SLICE", not a pass.  The core starts
 * at the image's entry with every register 0; the reference starts there in
 * supervisor mode (SR 0x2700), translation off (TC 0), no TTRs, as the core's
 * CSRs reset (the core's gsr is 0: no S1 flow reads it, fe68k_scope.hh). */
static bool g_m68k = false;
/* the m68k CPI breakdown (cpi.txt, cpi68k.txt, cpimc.txt; m68k_tests/
 * cpi_report.py): every cycle in one category, charged to the 68k side or to
 * millicode (the retiring uop's mc bit, or the stalled ROB head's) */
enum { CPI_RETIRE = 0, CPI_FE, CPI_ALLOC, CPI_RESTART, CPI_SER_B0, CPI_SER_OP, CPI_STOPPED, CPI_HEAD_MEM,
       CPI_HEAD_EXEC, CPI_GATE_OPEN, CPI_GATE_MEM, CPI_GATE_EXEC, CPI_GATE_SD, CPI_GATE_OTHER, CPI_N };
static const char *const CPI_NAME[CPI_N] = {
  "retire",        /* a uop retired (split by the retiring uops) */
  "fe_empty",      /* ROB empty, ACTIVE, the decode queue empty: the front end */
  "alloc",         /* ROB empty, ACTIVE, uops in the decode queue: allocation blocked */
  "restart",       /* a restart / flush / exception sequence (DRAIN, RAT, ARCH_FAULT, ...) */
  "ser_b0",        /* B0's serialized re-run (ALLOC_FOR_SERIALIZE / WAIT_..., r_gflow_ser) */
  "ser_op",        /* a serializing uop's (rdg, wrg, CSR writes, ...) */
  "stopped",       /* STOP: waiting for an interrupt */
  "head_mem",      /* the head is an incomplete memory op */
  "head_exec",     /* the head is an incomplete non-memory op */
  /* the head is complete but may not retire (the ICQ's atomic commit), its
   * instruction: */
  "gate_open",     /* not closed: its last uop not allocated yet */
  "gate_mem",      /* a younger memory op incomplete */
  "gate_exec",     /* a younger non-memory op incomplete */
  "gate_sd",       /* a store waiting for its data */
  "gate_other"};   /* none of those (a fault, the step gate, ...) */
static m68k_ref *g_ref = nullptr;
/* the checker's 68k instruction boundary (S4): a uop of the instruction the
 * reference is at has retired, and its insn_end has not */
static bool g_m68k_in_insn = false;
/* millicode instructions retired, by routine entry (its first millicode
 * pc): instructions and millicode uops */
static int64_t g_m68k_cur_mc_entry = -1;
static uint64_t g_m68k_cur_mc_uops = 0;
static std::map<int64_t, std::pair<uint64_t, uint64_t>> g_m68k_mc_stats;
/* S5, long flows (fe68k_scope.hh chunk_flow): a 68k instruction the front
 * end delivers as more than one ICQ instruction.  The ICQ instructions of the
 * current 68k instruction retired so far (not millicode), the long
 * instructions retired, those a restart landed inside (more ICQ instructions
 * retired than the front end delivers it as: the instruction ran again from
 * its first uop after part of it retired), and the point-of-no-return
 * probes made (below) */
static uint64_t g_m68k_cur_icq = 0;
static uint64_t g_m68k_long_insns = 0, g_m68k_long_restarts = 0, g_m68k_pnr_probes = 0;
static bool g_m68k_pnr_pending = false;
static uint64_t m68k_steps_total = 0;
/* B1 / B2 (FE68K.md, Milestone 2): --q800, the Quadra 800 board
 * (m68k_board.hh: q800sim's q800_t).  RAM and VRAM are the memory images
 * (sm0, the RTL's; sm1, the reference's); every other address is the
 * board's.  The RTL's device accesses are made on the board (the memory
 * port, m68k_dev_access) and recorded; the reference's device reads replay
 * them in order (sparse_bus::read: the same address and size, the value the
 * RTL read), and its device writes are made on the board at once (the
 * reference steps an instruction when the RTL retires it) and recorded, for
 * the RTL's own write (after retirement, from its store buffer) to be
 * compared with -- as the sun4m board's replay_dev did.  --replay-skip N
 * (test-only) drops the Nth replayed read: the checker must catch it. */
struct m68k_dev_rec {
  uint32_t pa;
  int size;
  uint32_t v;
  bool ok;
};
static m68k_board *g_m68k_board = nullptr;
static std::deque<m68k_dev_rec> g_m68k_dev_reads, g_m68k_dev_writes;
static uint64_t g_m68k_dev_nreads = 0, g_m68k_dev_nwrites = 0, g_m68k_replay_skip = 0;
/* device reads the board answered with a bus error (an access fault in the core) */
static uint64_t g_m68k_dev_buserrs = 0;
static bool g_m68k_dev_error = false;
static int64_t g_m68k_dev_err_cycle = -1;
static void m68k_dev_desync(const std::string &why) {
  if(not g_m68k_dev_error) {
    std::cout << "M68K DEVICE DESYNC: " << why << "\n";
  }
  g_m68k_dev_error = true;
}
static std::string hexs(uint32_t v) {
  char b[16];
  snprintf(b, sizeof b, "%x", v);
  return b;
}
/* MA: a device access the RTL made as its byte pieces (a misaligned access's
 * re-run splits every access of the instruction: fe68k_scope.hh split_mis).
 * q800sim makes it as one access; the two agree where the board composes a
 * wider access from its bytes (m68k_board::bytewise).  Elsewhere the core
 * cannot do what q800sim does: out of the slice */
static uint64_t g_m68k_dev_split = 0;
/* MA: an out-of-slice condition the checker finds (the run stops there as
 * "M68K NOT IN SLICE"): why, or "" */
static std::string g_m68k_mis_oos;
static void m68k_dev_split_check(uint32_t pa) {
  ++g_m68k_dev_split;
  if(not m68k_board::bytewise(pa) and g_m68k_mis_oos.empty()) {
    g_m68k_mis_oos = "a device access at pa " + hexs(pa) + " made as byte pieces (a misaligned access's re-run) "
      "where the board does not compose it from bytes (q800sim makes one access)";
  }
}
/* MA: a misaligned access's re-run (core.sv w_m68k_misal) runs the
 * instruction again.  Every older instruction has retired (and the reference
 * has consumed its device reads), so an RTL device read still queued here was
 * made by this instruction -- in a B0 re-run, ahead of the misaligned access
 * in program order -- and the re-run reads the device again, where q800sim
 * reads it once.  (Device writes go out after retirement: never twice.)
 * Out of the slice */
static void m68k_misal_devread_check() {
  if(not g_m68k_dev_reads.empty() and g_m68k_mis_oos.empty()) {
    g_m68k_mis_oos = "a device read (pa " + hexs(g_m68k_dev_reads.front().pa) + ") ahead of a misaligned access in "
      "one instruction (the re-run reads the device again; q800sim reads it once)";
  }
}
/* the reference's device read: the RTL's next one, replayed */
static bool m68k_replay_read(uint32_t pa, int size, uint32_t &v) {
  v = 0;
  if(size > 1 and not g_m68k_dev_reads.empty() and g_m68k_dev_reads.front().pa == pa and
     g_m68k_dev_reads.front().size == 1) {
    /* MA: the RTL's byte pieces, ascending */
    bool ok = true;
    m68k_dev_split_check(pa);
    for(int i = 0; i < size; i++) {
      const uint32_t a = pa + static_cast<uint32_t>(i);
      if(g_m68k_dev_reads.empty() or g_m68k_dev_reads.front().pa != a or g_m68k_dev_reads.front().size != 1) {
	m68k_dev_desync("the reference reads " + std::to_string(size) + " bytes at pa " + hexs(pa) +
			" but the RTL's byte pieces stop at pa " + hexs(a));
	return true;
      }
      v = (v << 8) | (g_m68k_dev_reads.front().v & 0xffu);
      ok = ok and g_m68k_dev_reads.front().ok;
      g_m68k_dev_reads.pop_front();
    }
    return ok;
  }
  if(g_m68k_dev_reads.empty() or g_m68k_dev_reads.front().pa != pa or g_m68k_dev_reads.front().size != size) {
    m68k_dev_desync("the reference reads " + std::to_string(size) + " bytes at pa " + hexs(pa) + " but the RTL read " +
		    (g_m68k_dev_reads.empty() ? std::string("nothing") :
		     std::to_string(g_m68k_dev_reads.front().size) + " bytes at pa " + hexs(g_m68k_dev_reads.front().pa)));
    return true;
  }
  const m68k_dev_rec r = g_m68k_dev_reads.front();
  g_m68k_dev_reads.pop_front();
  v = r.v;
  return r.ok;
}
/* the RTL's device write of n bytes = v at pa against the reference's next
 * one (false: a FAIL) */
static bool m68k_dev_write_cmp(uint32_t a, int n, uint32_t v) {
  if(n == 1 and g_m68k_dev_writes.front().size > 1 and g_m68k_dev_writes.front().pa == a) {
    /* MA: the RTL makes the reference's write as byte pieces, ascending */
    const m68k_dev_rec w0 = g_m68k_dev_writes.front();
    g_m68k_dev_writes.pop_front();
    m68k_dev_split_check(a);
    for(int i = w0.size - 1; i >= 0; i--) {
      g_m68k_dev_writes.push_front(m68k_dev_rec{w0.pa + static_cast<uint32_t>(i), 1,
						(w0.v >> (8 * (w0.size - 1 - i))) & 0xffu, w0.ok});
    }
  }
  const m68k_dev_rec w = g_m68k_dev_writes.front();
  g_m68k_dev_writes.pop_front();
  if(w.pa != a or w.size != n or w.v != v) {
    m68k_dev_desync("the RTL writes " + std::to_string(n) + " bytes = " + hexs(v) + " at pa " + hexs(a) +
		    ", the reference stored " + std::to_string(w.size) + " bytes = " + hexs(w.v) + " at pa " + hexs(w.pa));
  }
  if(not w.ok) {
    std::cout << "FAIL: a device write bus error (pa " << std::hex << a << std::dec << "): not modelled in the core\n";
    return false;
  }
  return true;
}
/* U2: the RTL's device writes made before the reference's (a millicode
 * routine's store words retire before its gexit), compared as the
 * reference makes its own.  Any left when the reference has stepped the
 * instruction were never stored by it (m68k_dev_writes_unmatched) */
static std::deque<m68k_dev_rec> g_m68k_rtl_writes;
static bool g_m68k_rtl_write_fail = false;
static void m68k_dev_writes_settle() {
  while(not g_m68k_rtl_writes.empty() and not g_m68k_dev_writes.empty()) {
    const m68k_dev_rec r = g_m68k_rtl_writes.front();
    g_m68k_rtl_writes.pop_front();
    if(not m68k_dev_write_cmp(r.pa, r.size, r.v)) {
      g_m68k_rtl_write_fail = true;
    }
  }
}
static void m68k_dev_writes_unmatched() {
  if(not g_m68k_rtl_writes.empty()) {
    const m68k_dev_rec r = g_m68k_rtl_writes.front();
    m68k_dev_desync("the RTL writes " + std::to_string(r.size) + " bytes = " + hexs(r.v) + " at pa " + hexs(r.pa) +
		    " that the reference never stored");
    g_m68k_rtl_writes.clear();
  }
}
/* the reference's device write: made on the board, kept for the RTL's */
static bool m68k_ref_write(uint32_t pa, int size, uint32_t v) {
  const bool ok = g_m68k_board->write(pa, size, v);
  g_m68k_dev_writes.push_back(m68k_dev_rec{pa, size, v, ok});
  m68k_dev_writes_settle();
  return ok;
}

/* B3 / B4 (FE68K.md, Milestone 2): the board's per-step work, at one
 * deterministic point: after each reference step (and once before the
 * first), which is where q800sim does it, before its next step.
 *  - the console script's poll (m68k_console.hh: q800sim main.cc's, every
 *    1024 instructions of the reference's count), its keys queued for the
 *    SCC's receiver;
 *  - q800_t::irq_level(), which has side effects (via1 / via2 update,
 *    scc.poll -- which hands the receiver the next console byte -- and
 *    sonic.tick, at the board's time: the reference's instruction count), as
 *    q800sim's service_interrupt calls it at the start of each step.  B4: its
 *    value drives the core's IPL pins (m68k_ipl) until the next step. */
static m68k_console g_m68k_con;
static int g_m68k_board_ipl = 0;
static bool g_m68k_con_quit = false;
static void m68k_board_step() {
  if(g_m68k_board == nullptr) {
    return;
  }
  if(g_m68k_con.active() and
     not g_m68k_con.poll(g_ref->icnt(), [](const std::string &keys) { g_m68k_board->console_in(keys); })) {
    g_m68k_con_quit = true;
  }
  g_m68k_board_ipl = g_m68k_board->irq_level();
}

/* B5, STOP and the idle warp.  q800sim's main loop, while the CPU is stopped:
 * idle_until_event (the board's time jumps to its next device event), then a
 * step, whose service_interrupt calls irq_level and takes a level above the
 * mask.  Here: after a reference step leaves it stopped, warp and present the
 * level (m68k_board_step) until one is above the mask (or 7), and hold it on
 * the pins with the board's time frozen: the core enters the interrupt at the
 * pc after the STOP and its gexit's step takes it (the interrupt step below).
 * A warp that finds no interrupt (an event with nothing enabled) goes on, a
 * bounded number per cycle */
static bool g_m68k_idle_wait = false;
static uint64_t g_m68k_idle_warps = 0, g_m68k_stops = 0;
/* --stop-delay N (test-only): the level a warp found reaches the pins N
 * cycles late (the reference stays stopped, the board's time frozen), so the
 * core waits in STOPPED with no level above its mask first */
static uint32_t g_stop_delay = 0, g_stop_delay_left = 0;
static void m68k_board_idle() {
  for(int k = 0; k < 4096; k++) {
    g_m68k_board->idle_until_event();
    ++g_m68k_idle_warps;
    m68k_board_step();
    const int mask = (g_ref->sr() >> 8) & 7;
    if(g_m68k_board_ipl == 7 or g_m68k_board_ipl > mask) {
      g_m68k_idle_wait = false;
      g_stop_delay_left = g_stop_delay;
      return;
    }
  }
  g_m68k_idle_wait = true;
}
/* the board's work after a reference step (not an interrupt's) */
static void m68k_board_after_step() {
  if(g_m68k_board != nullptr and g_ref->stopped()) {
    ++g_m68k_stops;
    m68k_board_idle();
    return;
  }
  m68k_board_step();
}

/* B0: the reference's side-effect test device (uisa_iss.hh testdev) in
 * --m68k mode without a board: its reads and writes, against the RTL's
 * (g_rtl_dev, below), at the end of the run */
static uisa_iss::testdev g_ref_dev;
static uint64_t g_ref_dev_reads = 0, g_ref_dev_writes = 0;
/* stores to copyback ROM the reference kept (sparse_bus::write), and the
 * core's write-backs of ROM lines the memory side dropped */
static uint64_t g_m68k_rom_stores = 0, g_m68k_rom_wbs = 0;
/* uncached instruction-line reads of device space, answered with a bus error */
static uint64_t g_m68k_ifetch_dev = 0;
class sparse_bus : public m68k_bus {
public:
  sparse_mem *m = nullptr;
  /* the device, when this bus is the reference's (g_ref_bus) */
  uisa_iss::testdev *dev = nullptr;
  /* B2: this is the reference's bus and a board is present (--q800) */
  bool board = false;
  bool read(uint32_t pa, int size, uint32_t &v) override {
    if(dev != nullptr and uisa_iss::testdev_hit(pa)) {
      v = dev->read(pa, size);
      ++g_ref_dev_reads;
      return true;
    }
    if(board and m68k_board::is_device(pa)) {
      return m68k_replay_read(pa, size, v);
    }
    v = 0;
    for(int i = 0; i < size; i++) {
      v = (v << 8) | m->mem[static_cast<uint32_t>(pa + i)];
    }
    if(watch_hit(pa, size)) {
      std::cout << "[watch] reference read " << size << " bytes " << std::hex << v << " at " << pa << " (pc "
		<< (g_ref ? g_ref->pc() : 0) << ")" << std::dec << "\n";
    }
    return true;
  }
  /* debug: M68K_WATCH=hexaddr prints the reference's accesses over it */
  static bool watch_hit(uint32_t pa, int size) {
    static const uint32_t watch = [] { const char *w = getenv("M68K_WATCH"); return w ? static_cast<uint32_t>(strtoul(w, nullptr, 16)) : 0xffffffffu; }();
    return watch != 0xffffffffu and pa <= watch and watch < pa + static_cast<uint32_t>(size);
  }
  bool write(uint32_t pa, int size, uint32_t v) override {
    if(dev != nullptr and uisa_iss::testdev_hit(pa)) {
      dev->write(pa, size, v);
      ++g_ref_dev_writes;
      return true;
    }
    if(board and m68k_board::is_device(pa)) {
      return m68k_ref_write(pa, size, v);
    }
    /* the ROM is read-only: the bus drops a store to it.  On a copyback page
     * (data cache on) a 68040 keeps the store in its cache until the line is
     * written back, and so does the core: the reference keeps it too, and the
     * core's write-back of the line drops it from both (rom_writeback).  q800sim
     * drops it at once; any other ROM store (write-through or noncachable)
     * would part the two: out of the slice */
    if(board and m68k_board::is_rom(pa)) {
      uint32_t mmusr = 0, ppa = 0;
      const bool dc_on = (g_ref->ctl(3) & 0x80000000u) != 0;
      if(dc_on and g_ref->translate(5, pa, true, true, mmusr, ppa) and ((mmusr >> 5) & 3) == 1) {
	++g_m68k_rom_stores;
	for(int i = 0; i < size; i++) {
	  m->mem[static_cast<uint32_t>(pa + i)] = static_cast<uint8_t>(v >> (8 * (size - 1 - i)));
	}
	return true;
      }
      if(g_m68k_mis_oos.empty()) {
	g_m68k_mis_oos = "a store to ROM at pa " + hexs(pa) + " (q800sim drops it; the core would cache it; CACR " +
	  hexs(g_ref->ctl(3)) + " TC " + hexs(g_ref->ctl(4)) + " DTT0 " + hexs(g_ref->ctl(7)) + " DTT1 " + hexs(g_ref->ctl(8));
	if(g_ref->translate(5, pa, true, true, mmusr, ppa)) {
	  g_m68k_mis_oos += "; VA " + hexs(pa) + " -> PA " + hexs(ppa) + " MMUSR " + hexs(mmusr) + " (CM " +
	    std::to_string((mmusr >> 5) & 3) + ")";
	}
	g_m68k_mis_oos += ")";
      }
      return true;
    }
    if(watch_hit(pa, size)) {
      std::cout << "[watch] reference write " << size << " bytes " << std::hex << v << " at " << pa << " (pc "
		<< (g_ref ? g_ref->pc() : 0) << " a4 " << (g_ref ? g_ref->a(4) : 0) << " a7 " << (g_ref ? g_ref->a(7) : 0)
		<< ")" << std::dec << "\n";
    }
    for(int i = 0; i < size; i++) {
      m->mem[static_cast<uint32_t>(pa + i)] = static_cast<uint8_t>(v >> (8 * (size - 1 - i)));
    }
    return true;
  }
  /* W1: the reference's table-walk U / M updates land in its memory (sm1)
   * like its stores; counted apart (M68K MMU line) */
  uint64_t walk_writes = 0;
  bool walk_write(uint32_t pa, int size, uint32_t v) override {
    ++walk_writes;
    return write(pa, size, v);
  }
};
static sparse_bus g_ref_bus;
/* a bus over the reference's memory that keeps its writes apart (the PNR
 * probe's reference copies must not write the reference's memory) */
class capture_bus : public m68k_bus {
public:
  m68k_bus *under = nullptr;
  std::map<uint32_t, uint8_t> w;
  /* B0: a copy of the reference's test device, so a probe's reads do not
   * move the real one */
  uisa_iss::testdev dev;
  /* B2: and the board's device reads: the RTL's recorded ones, peeked in
   * order (0 past the last: both copies alike), never consumed */
  size_t dev_peek = 0;
  bool read(uint32_t pa, int size, uint32_t &v) override {
    if(g_m68k_board != nullptr and m68k_board::is_device(pa)) {
      v = 0;
      if(dev_peek < g_m68k_dev_reads.size()) {
	v = g_m68k_dev_reads[dev_peek++].v;
      }
      return true;
    }
    if(g_m68k_board == nullptr and uisa_iss::testdev_hit(pa)) {
      v = dev.read(pa, size);
      return true;
    }
    v = 0;
    for(int i = 0; i < size; i++) {
      const uint32_t a = pa + static_cast<uint32_t>(i);
      const auto it = w.find(a);
      uint32_t b = 0;
      if(it != w.end()) {
	b = it->second;
      }
      else {
	under->read(a, 1, b);
      }
      v = (v << 8) | (b & 0xffu);
    }
    return true;
  }
  bool write(uint32_t pa, int size, uint32_t v) override {
    for(int i = 0; i < size; i++) {
      w[pa + static_cast<uint32_t>(i)] = static_cast<uint8_t>(v >> (8 * (size - 1 - i)));
    }
    return true;
  }
};
/* The point-of-no-return probe (S5).  After an ICQ instruction of a long
 * flow retires that is not its last, the instruction must be restartable
 * from its first uop: a fault on a later access (S6) or a restart between
 * two of its ICQ instructions (an xflush here) runs it again from the
 * state the RTL has now.  So a copy of the reference (still at the
 * instruction: it steps at its end) given the RTL's d0-d7 / a0-a7 and CCR
 * must reach the same registers, CCR, pc and stores as the reference from
 * the true state.  (The memory is the reference's, without the stores the
 * retired part made: chunk_flow's P3 makes those a function of registers
 * this checks.)  "" or what differs */
static std::string m68k_pnr_probe(const uint32_t *rtl_r, uint32_t rtl_ccr_v) {
  capture_bus gb, pb;
  gb.under = pb.under = &g_ref_bus;
  gb.dev = pb.dev = g_ref_dev;
  m68k_ref gold(*g_ref), pr(*g_ref);
  gold.set_bus(&gb);
  pr.set_bus(&pb);
  for(int i = 0; i < 8; i++) {
    pr.set_d(i, rtl_r[32 + i]);
    pr.set_a(i, rtl_r[40 + i]);
  }
  pr.set_ccr(rtl_ccr_v);
  gold.step();
  pr.step();
  std::ostringstream o;
  for(int i = 0; i < 16; i++) {
    const uint32_t g = (i < 8) ? gold.d(i) : gold.a(i - 8), v = (i < 8) ? pr.d(i) : pr.a(i - 8);
    if(g != v) {
      o << " " << ((i < 8) ? "d" : "a") << (i & 7) << " " << std::hex << v << " (not " << g << ")" << std::dec;
    }
  }
  if((gold.sr() & 0x1f) != (pr.sr() & 0x1f)) {
    o << " ccr " << std::hex << (pr.sr() & 0x1f) << " (not " << (gold.sr() & 0x1f) << ")" << std::dec;
  }
  if(gold.pc() != pr.pc()) {
    o << " pc " << std::hex << pr.pc() << " (not " << gold.pc() << ")" << std::dec;
  }
  if(gb.w != pb.w) {
    o << " stores differ";
  }
  return o.str();
}
/* S6: the core's CSRs as written (exec.sv: a CSR write is serializing, so it
 * executes non-speculatively and retires) -- the checker compares the
 * inactive stack pointer (USP in supervisor state, ISP in user state) and
 * the VBR with the reference's */
static uint32_t g_rtl_csr[256] = {0};
static bool g_rtl_csr_written[256] = {false};
#ifdef FE_RTL_ONLY
/* W0: the RTL's interrupt acknowledge this cycle (fe.sv fe68k_w0_irq):
 * the gexit at w0_irq_pc retiring now ends an interrupt entry at w0_irq_level */
static int w0_irq_ack = 0, w0_irq_level = 0;
static uint32_t w0_irq_pc = 0;
extern "C" void fe68k_w0_irq(int ack, int level, int pc) {
  w0_irq_ack = ack;
  w0_irq_level = level;
  w0_irq_pc = static_cast<uint32_t>(pc);
}
#endif
extern "C" void rtl_csr_wr(int idx, int v) {
  g_rtl_csr[idx & 255] = static_cast<uint32_t>(v);
  g_rtl_csr_written[idx & 255] = true;
}
/* W1 (FE68K.md "Milestone 2"), for the 68040 MMU slices W3 / W4; nothing in
 * the RTL calls these yet.
 *
 * m68k_walk_set: the RTL's table walker ORed bits (U 0x8, M 0x10) into the
 * descriptor word at pa in the RTL's memory, possibly for a wrong-path
 * access the reference never makes.  Mirror it into the reference's memory
 * (sm1) so the halt-time compare agrees (as mmu_set_ref, the SRMMU's R bit).
 *
 * m68k_atc_fill: the RTL filled an ATC entry for va (page) with pa (its
 * physical page; the low 12 bits are ignored) and attrs, the entry in the
 * 68040 MMUSR's low-bit layout: R (bit 0, resident), W (2, the accumulated
 * write protect), CM (6:5), S (7), U1 U0 (9:8), G (10); M (4) is not
 * compared (an entry filled by a read may predate a write's M).  fc_s:
 * bit 0 supervisor, bit 1 the instruction ATC.  Checked against the
 * reference's probe of the same function code and va in its memory (which
 * holds every retired store, as the walker sees memory): a TTR hit or TC.E
 * clear is a fill that should not have happened.  A difference is reported
 * (the first 10) and counted, not fatal, as tlb_fill. */
static uint64_t g_m68k_walk_sets = 0, g_m68k_atc_fills = 0, g_m68k_atc_fill_bad = 0;
/* W2: exec.sv's atc_flush pulses (a tlbflush, or a write to TC, a TTR, URP
 * or SRP): counted (M68K MMU line); how is the tlbflush imm (0 for a CSR
 * write: all) */
static uint64_t g_m68k_atc_flushes = 0;
extern "C" void rtl_atc_flush(int how, int va) {
  (void)how;
  (void)va;
  ++g_m68k_atc_flushes;
}
/* W3 (mmu040.sv): the checker's memory (sm1) in both modes, for the
 * mirror.  --walk-um (sim only): every walked probe sets U / M as an access's
 * walk would, in the RTL (the L2's pte_set) and in the checker -- the uisa
 * ISS's probe (uisa_iss.hh, walk_probe) or, in --m68k mode, a walk of the
 * reference's memory when the RTL's walk ends (m68k_walk_done).  The checker
 * then makes its own writes, so the mirror only counts: the halt-time memory
 * compare checks the L2's U / M writes against q800sim's.  W3 makes no other
 * U / M writes (an access with TC.E set and no TTR still stops). */
static sparse_mem *g_walk_mem = nullptr;
static bool g_walk_um = false;
static uint64_t g_m68k_walks = 0;
static sparse_bus g_walk_bus;
extern "C" int m68k_walk_um() {
  return g_walk_um ? 1 : 0;
}
/* W4: the walker's U / M writes for the walk in flight, (pa, the bits it
 * newly set), checked at its end (m68k_walk_done) against the writes
 * q800sim's own walk makes for the same access on the memory before the
 * walk: the mirror keeps the checker's memory in step with the RTL's (a
 * speculative walk sets its bits long before the reference reaches the
 * access, or for an access it never makes), which on its own would let any
 * U / M write the RTL makes pass the memory compare */
static std::vector<std::pair<uint32_t, uint32_t>> g_walk_pending;
static uint64_t g_m68k_um_checked = 0, g_m68k_um_bad = 0, g_m68k_um_stale = 0;
/* a bus over the checker's memory as it was before the walk in flight (its
 * mirrored bits taken out), which records walk writes instead of making them */
class prewalk_bus : public m68k_bus {
public:
  sparse_bus *under = nullptr;
  std::map<uint32_t, uint32_t> writes;
  bool read(uint32_t pa, int size, uint32_t &v) override {
    under->read(pa, size, v);
    if(size == 4) {
      for(const auto &p : g_walk_pending) {
	if(p.first == pa) {
	  v &= ~p.second;
	}
      }
    }
    return true;
  }
  bool write(uint32_t pa, int size, uint32_t v) override {
    (void)pa;
    (void)size;
    (void)v;
    return true;
  }
  bool walk_write(uint32_t pa, int size, uint32_t v) override {
    uint32_t old = 0;
    read(pa, size, old);
    writes[pa] |= v & ~old;
    return true;
  }
};
extern "C" void m68k_walk_set(int pa, int bits) {
  ++g_m68k_walk_sets;
  g_walk_pending.emplace_back(static_cast<uint32_t>(pa), static_cast<uint32_t>(bits));
  if(g_walk_mem == nullptr or g_walk_um) {
    return;
  }
  sparse_bus b;
  b.m = g_walk_mem;
  uint32_t v = 0;
  b.read(static_cast<uint32_t>(pa), 4, v);
  b.write(static_cast<uint32_t>(pa), 4, v | static_cast<uint32_t>(bits));
}
extern "C" void m68k_walk_done(int va, int fc_s, int write, int probe, int stale) {
  ++g_m68k_walks;
  /* W5: a walk outstanding across a pipeline restart is not checked: stores
   * that retired after the restart may have changed the reference's tables
   * since the walker read them (its U / M writes are mirrored all the same,
   * and its fill is dropped) */
  if(stale != 0 and probe == 0) {
    ++g_m68k_um_stale;
  }
  if(probe == 0 and stale == 0 and not g_walk_um and g_ref != nullptr and g_walk_mem != nullptr) {
    /* W4 (a D-ATC fill walk): its U / M writes must be q800sim's */
    sparse_bus b;
    b.m = g_walk_mem;
    prewalk_bus pb;
    pb.under = &b;
    uint32_t mmusr = 0, pa = 0;
    (void)m68k_ref::walk(&pb, g_ref->ctl(4), g_ref->ctl(10), g_ref->ctl(11), ((fc_s & 1) ? 4 : 0) | ((fc_s & 2) ? 2 : 1),
			 static_cast<uint32_t>(va), write != 0, false, mmusr, pa);
    std::map<uint32_t, uint32_t> rtl;
    for(const auto &p : g_walk_pending) {
      rtl[p.first] |= p.second;
    }
    std::map<uint32_t, uint32_t> ref;
    for(const auto &p : pb.writes) {
      if(p.second != 0) {
	ref[p.first] = p.second;
      }
    }
    ++g_m68k_um_checked;
    if(rtl != ref and ++g_m68k_um_bad <= 10) {
      std::cout << "M68K WALK U/M MISMATCH cycle " << globals::cycle << std::hex << ": va " << static_cast<uint32_t>(va)
		<< " s " << (fc_s & 1) << " write " << write << " | rtl";
      for(const auto &p : rtl) {
	std::cout << " " << p.first << ":" << p.second;
      }
      std::cout << " | reference";
      for(const auto &p : ref) {
	std::cout << " " << p.first << ":" << p.second;
      }
      std::cout << std::dec << "\n";
    }
  }
  g_walk_pending.clear();
  if(g_walk_um and g_ref != nullptr and probe == 0) {
    /* the reference's own U / M writes for the walk (--walk-um, --m68k) */
    uint32_t mmusr = 0, pa = 0;
    (void)m68k_ref::walk(&g_ref_bus, g_ref->ctl(4), g_ref->ctl(10), g_ref->ctl(11), ((fc_s & 1) ? 4 : 0) | ((fc_s & 2) ? 2 : 1),
			 static_cast<uint32_t>(va), write != 0, false, mmusr, pa);
  }
}
namespace uisa_iss {
bool walk_probe(sparse_mem &m, uint32_t tc, uint32_t urp, uint32_t srp, uint32_t fc, uint32_t va, bool write,
		bool commit, uint32_t &mmusr) {
  g_walk_bus.m = &m;
  uint32_t pa = 0;
  return m68k_ref::walk(&g_walk_bus, tc, urp, srp, static_cast<int>(fc), va, write, not(commit and g_walk_um), mmusr,
			pa);
}
}  // namespace uisa_iss
extern "C" void m68k_atc_fill(int va, int fc_s, int pa, int attrs) {
  ++g_m68k_atc_fills;
  if(g_ref == nullptr) {
    return;
  }
  const int fc = ((fc_s & 1) ? 4 : 0) | ((fc_s & 2) ? 2 : 1);
  uint32_t mmusr = 0, rpa = 0;
  g_ref->translate(fc, static_cast<uint32_t>(va), false, true, mmusr, rpa);
  const uint32_t amask = 0x7e5u;
  const bool untranslated = (mmusr & 0x2u) != 0 or (g_ref->ctl(4) & 0x8000u) == 0;
  const bool resident = (mmusr & 0x1u) != 0;
  const uint32_t want_pa = (mmusr & 0xfffff000u) | (static_cast<uint32_t>(va) & ((g_ref->ctl(4) & 0x4000u) ? 0x1000u : 0u));
  bool bad = untranslated or ((static_cast<uint32_t>(attrs) & amask) != (mmusr & amask));
  if(not bad and resident and ((static_cast<uint32_t>(pa) & 0xfffff000u) != want_pa)) {
    bad = true;
  }
  if(bad and ++g_m68k_atc_fill_bad <= 10) {
    std::cout << "M68K ATC FILL MISMATCH cycle " << globals::cycle << std::hex << ": va " << static_cast<uint32_t>(va)
	      << " fc " << fc << " rtl pa " << static_cast<uint32_t>(pa) << " attrs " << (attrs & 0x7ff)
	      << " | reference " << (untranslated ? "(untranslated) " : "") << "pa " << want_pa << " mmusr " << mmusr
	      << std::dec << "\n";
  }
}
/* W6: the front end's ITLB counts (a halt's summary and a --q800 run's) */
static void print_m68k_itlb() {
  const fe68k::stats_t &ifs = fe68k::stats();
  std::cout << "M68K ITLB: " << ifs.itlb_hits << " block translations hit, " << ifs.itlb_untranslated
	    << " untranslated (ITT / TC.E clear), " << ifs.itlb_misses << " misses, " << ifs.itlb_walks << " walks ("
	    << ifs.itlb_walk_faults << " faulted), " << ifs.itlb_fills << " fills, " << ifs.itlb_flushes
	    << " flushes, " << ifs.ifetch_holds << " fetch cycles held for a gsr write, " << ifs.ifetch_faults
	    << " fetch faults\n";
}
static std::string m68k_dis(uint32_t pc) {
  return g_ref ? g_ref->disasm(pc) : std::string("?");
}

/* Self-modifying code and the 68040's cache contract (decode_uisa.sv cpush/cinv).
 * The ISS has no caches, so the checker follows the RTL where the architecture
 * leaves it a choice:
 *  - stale fetch: an instruction whose retired word (the RTL's fetch) differs from
 *    the ISS's memory is "stale fetch (unflushed SMC)", not a mismatch, when that
 *    word is a value the memory word held before a store that no cpush / cinv of
 *    the I-cache has covered since (uisa_iss machine::old_words); the ISS then
 *    executes the RTL's word.  Any other difference -- including a stale word after
 *    a covering cpush / cinv retired -- is a BAD FETCH.
 *  - cinv of the D-cache drops dirty lines (l1d.sv l1d_discard): at the cinv's
 *    retirement each dropped 16-byte line of the ISS's memory takes the RTL's
 *    memory value (the L1D dropped it, MEM_INVL or the L2 flush put memory's value
 *    in DRAM), so later loads and the end-of-run memory compare agree.  A dropped
 *    line outside the cinv's scope, or one reported with no cinv, is a FAIL.
 * cpush / cinv are otherwise no-ops in the ISS. */
static std::vector<uint64_t> g_discards;
static uint64_t g_m68k_discards = 0;
static uint64_t g_m68k_cpush_lines = 0;   /* lines checked in memory after a CPUSH of the D-cache */   /* (m68k: applied at the instruction's end) */
static uint64_t g_n_stale = 0, g_n_discards = 0;

/* the image format above, into both memories; false on a malformed file */
static bool load_uisa_image(const std::string &fname, sparse_mem &m0, sparse_mem &m1, uint32_t &entry) {
  std::ifstream in(fname);
  if(not in) {
    std::cerr << "cannot open " << fname << "\n";
    return false;
  }
  bool have_entry = false;
  uint64_t addr = 0;
  std::string tok;
  while(in >> tok) {
    if(tok[0] == '#') {
      std::getline(in, tok);
      continue;
    }
    if(tok[0] == '@') {
      addr = std::stoull(tok.substr(1), nullptr, 16);
      continue;
    }
    if(tok == "entry") {
      in >> tok;
      entry = static_cast<uint32_t>(std::stoull(tok, nullptr, 16));
      have_entry = true;
      continue;
    }
    const uint32_t w = static_cast<uint32_t>(std::stoull(tok, nullptr, 16));
    for(int i = 0; i < 4; i++) {
      const uint8_t b = static_cast<uint8_t>(w >> (24 - 8 * i));
      m0.mem[static_cast<uint32_t>(addr + i)] = b;
      m1.mem[static_cast<uint32_t>(addr + i)] = b;
    }
    addr += 4;
  }
  if(not have_entry) {
    std::cerr << fname << ": no entry\n";
  }
  return have_entry;
}

static std::string uisa_dis(uint32_t pc) {
  return uisa_iss::disasm(get_insn(pc, s));
}

/* l2.sv's `ifdef VERILATOR` L2DBG descriptor-line tracer DPI probes are only
 * implemented in the henry full-system tb (henry_tb.cpp).  ooo_core does no L2
 * tracing, so give it no-op defs to satisfy the link. */
extern "C" void l2_line_log(int, unsigned long long, unsigned long long,
                            unsigned long long, int, int) {}
extern "C" void l2_chk_log(unsigned long long, int, int, int, int,
                           unsigned long long, unsigned long long) {}

/* Checkpoint-resume DPI seed hooks: at reset the RTL takes its integer
 * registers (rf4r2w), PSR/TBR (core.sv), icc, Y and the FSR (exec.sv), the
 * FP registers (fp_regfile) and SRMMU registers (mmu_preload) from the restored
 * checker state.  The FQ and the MMU fault registers start at their reset
 * values on both sides. */
static state_t *g_ckpt_state = nullptr;
/* B1 (--q800): the guest registers the core starts with when they are not
 * all 0 (q800sim's reset loads the SP from RAM 0, and a kernel's PT_LOAD may
 * cover it): seeded through the checkpoint path (rf4r2w.sv loadprf at the
 * reset rename map), the rest of the state at its reset values.  The B8
 * checkpoint start will fill the whole array. */
static bool g_m68k_preload_on = false;
static uint32_t g_m68k_preload[64] = {0};
/* B8 (--q800-restore): the checkpoint's CCR (X N Z V C), at the reset icc and
 * X versions (ckpt_sreg 3 / 6) */
static uint32_t g_m68k_preload_ccr = 0;
/* FP1 (--q800-restore): the checkpoint's FP0-FP7 as doubles */
static uint64_t g_m68k_fp_preload[8] = {0};
/* FP1: FPU instructions retired (their routines' entries: fe68k::fp_entry) */
static uint64_t g_m68k_fp_insns = 0, g_m68k_fp_uops = 0;
extern "C" {
  int       have_checkpoint(void)               { return g_ckpt_state != nullptr or g_m68k_preload_on; }
  int       have_ckpt_t(void)                   { return 0; }
  /* fp_regfile's reset identity map holds the SPARC pairs at the even arch
   * entries (decode_sparc.sv fidx): f[2k] the high word, f[2k+1] the low */
  long long loadfpr(int regid) {
    /* FP1 (--q800-restore): FPk is FP arch register 2k (uisa_uop.sv fp_reg) */
    if(g_m68k_preload_on and g_ckpt_state == nullptr) {
      return ((regid & 1) == 0 and regid < 16) ? static_cast<long long>(g_m68k_fp_preload[regid >> 1]) : 0;
    }
    if(g_ckpt_state == nullptr or (regid & 1) or regid >= 32) {
      return 0;
    }
    return static_cast<long long>((static_cast<uint64_t>(g_ckpt_state->f[regid]) << 32) | g_ckpt_state->f[regid + 1]);
  }
  /* physical register preg under core.sv's reset_preg map: the 32 integer
   * registers are identity-mapped (arch r -> pr) */
  long long loadprf(int preg, int depth) {
    (void)depth;
    if(g_m68k_preload_on and g_ckpt_state == nullptr) {
      return (preg >= 1 and preg < 64) ? static_cast<long long>(g_m68k_preload[preg]) : 0;
    }
    if(g_ckpt_state == nullptr or preg < 1 or preg >= N_ARCH_REGS) {
      return 0;
    }
    return static_cast<long long>(g_ckpt_state->r[preg]);
  }
  int ckpt_sreg(int id) {
    if(g_ckpt_state == nullptr) {
      /* (--q800's preload: the reset values, PSR S and EF: core.sv; B8: the
       * checkpoint's NZVC (3) and X (6)) */
      if(g_m68k_preload_on and id == 3) {
	return static_cast<int>(g_m68k_preload_ccr & 15);
      }
      if(g_m68k_preload_on and id == 6) {
	return static_cast<int>((g_m68k_preload_ccr >> 4) & 1);
      }
      return (g_m68k_preload_on and id == 0) ? ((1 << 12) | (1 << 7)) : 0;
    }
    switch(id)
      {
      case 0: return static_cast<int>(g_ckpt_state->get_psr());
      case 1: return 0;   /* (was WIM: no register windows) */
      case 2: return static_cast<int>(g_ckpt_state->tbr);
      case 3: return (g_ckpt_state->icc_n << 3) | (g_ckpt_state->icc_z << 2) | (g_ckpt_state->icc_v << 1) | g_ckpt_state->icc_c;
      case 4: return static_cast<int>(g_ckpt_state->y);
      case 5: return static_cast<int>(g_ckpt_state->fsr);
      default: return 0;
      }
  }
}

/* core.sv rtl_sregs: the RTL's committed PSR fields (the V8 layout: EF bit 12,
 * PIL 11:8, S 7, PS 6, ET 5; CWP is always 0) after its last retire cycle */
static uint32_t g_rtl_psr = 0;
static bool g_rtl_sregs_valid = false;
/* l1i.sv: an L1I line fill against memory (the checker's, ss, and the RTL
 * image, s); bus word k is the 4 bytes at line+4k as stored */
extern "C" void l1i_fill_chk(long long pa, int w0, int w1, int w2, int w3, int way, int idx) {
  static uint64_t n_bad = 0;
  if(ss == nullptr) {
    return;
  }
  const uint32_t w[4] = {static_cast<uint32_t>(w0), static_cast<uint32_t>(w1), static_cast<uint32_t>(w2), static_cast<uint32_t>(w3)};
  bool bad = false;
  for(int k = 0; k < 4; k++) {
    if(w[k] != ss->mem.get<uint32_t>(static_cast<uint64_t>(pa) + 4*k)) {
      bad = true;
    }
  }
  if(bad and (n_bad++ < 40)) {
    std::cout << "[L1IFILL] cyc " << globals::cycle << " pa " << std::hex << pa << " way " << way << " idx " << idx << " rtl";
    for(int k = 0; k < 4; k++) {
      std::cout << " " << w[k];
    }
    std::cout << " iss";
    for(int k = 0; k < 4; k++) {
      std::cout << " " << ss->mem.get<uint32_t>(static_cast<uint64_t>(pa) + 4*k);
    }
    std::cout << " rtlimg";
    for(int k = 0; k < 4; k++) {
      std::cout << " " << s->mem.get<uint32_t>(static_cast<uint64_t>(pa) + 4*k);
    }
    std::cout << std::dec << "\n";
  }
}
extern "C" void rtl_sregs(int psr) {
  g_rtl_psr = static_cast<uint32_t>(psr);
  g_rtl_sregs_valid = true;
}

/* tlb.sv tlb_fill: an RTL TLB fill, checked against the ISS walking the same VA
 * and context in its memory (which holds every retired store, as the RTL's
 * walker sees memory).  A difference is reported, not fatal: the first ones
 * localize a stale or mis-tagged translation. */
static uint64_t g_tlb_fills = 0, g_tlb_fill_bad = 0;
extern "C" void tlb_fill(int id, int va, int ctx, int ppn, int level, int c, int acc) {
  ++g_tlb_fills;
  if(ss == nullptr or not (ss->mmu_ctrl & MCR_E)) {
    return;
  }
  const uint32_t save_ctx = ss->mmu_ctx;
  ss->mmu_ctx = static_cast<uint32_t>(ctx);
  uint32_t pte = 0, lvl = 0;
  uint64_t pa = 0;
  const bool ok = debug_walk(ss, static_cast<uint32_t>(va), &pte, &lvl, &pa);
  ss->mmu_ctx = save_ctx;
  const uint32_t iss_ppn = (pte >> 8) & 0xffffff, iss_c = (pte >> 7) & 1, iss_acc = (pte >> 2) & 7;
  if(not ok or iss_ppn != static_cast<uint32_t>(ppn) or lvl != static_cast<uint32_t>(level) or
     iss_c != static_cast<uint32_t>(c) or iss_acc != static_cast<uint32_t>(acc)) {
    if(++g_tlb_fill_bad <= 10) {
      std::cout << "TLB FILL MISMATCH (" << (id ? "itlb" : "dtlb") << ") cycle " << globals::cycle
		<< " retired icnt " << ss->icnt << std::hex << ": va " << static_cast<uint32_t>(va)
		<< " ctx " << ctx << " rtl ppn " << ppn << " level " << level << " c " << c << " acc " << acc
		<< " | iss " << (ok ? "" : "(walk faults) ") << "ppn " << iss_ppn << " level " << lvl
		<< " c " << iss_c << " acc " << iss_acc << " (iss ctx now " << save_ctx << ")" << std::dec << "\n";
    }
  }
}

/* inbound DMA coherence: a device's DMA write to RAM (sun4m_t::dma_hook) does
 * not reach the RTL's memory image at once.  It queues per 16-byte line; each
 * line is snooped out of the RTL's caches (l2.sv snoop_req, WBINV: any dirty
 * copy written back, both levels invalidated -- as the MBus would) and only
 * then are the DMA bytes written into the image, so a partly-DMA'd line keeps
 * the CPU's dirty bytes and the DMA's win.  Until a line's snoop is done the
 * RTL can read the old data, the race a real coherent bus has too. */
struct dma_line_t {
  uint64_t line;
  uint8_t data[16];
  uint16_t mask;
  bool skip = false;   /* B7, --dma-skip (test-only): written with no snoop */
};
static std::deque<dma_line_t> g_dma_lines;
static sun4m_t *g_board = nullptr;
static bool g_snoop_req = false, g_snoop_busy = false;
static uint64_t g_snoops = 0;
/* sun4m_t::dma_busy: a device's DMA is complete (its interrupt, which a driver
 * may also poll for) only once all its lines have landed -- else a process woken
 * by a disk read reads the page's old bytes (a Solaris CD boot: 6K lines still
 * queued when ld.so read a paged-in page) */
static bool rtl_dma_busy(void *ctx) {
  (void)ctx;
  return not g_dma_lines.empty();
}
static uint64_t g_dma_skip = 0, g_dma_lines_queued = 0;
static uint32_t g_dma_slow = 0, g_dma_slow_wait = 0;   /* B7, --dma-slow (test-only) */
static void rtl_dma_hook(void *ctx, uint64_t pa, const uint8_t *buf, uint32_t len) {
  (void)ctx;
  for(uint32_t i = 0; i < len; ) {
    const uint64_t a = pa + i;
    dma_line_t l;
    l.line = a & ~15ULL;
    l.mask = 0;
    const uint32_t off = static_cast<uint32_t>(a & 15);
    const uint32_t n = std::min<uint32_t>(16 - off, len - i);
    for(uint32_t k = 0; k < n; k++) {
      l.data[off + k] = buf[i + k];
      l.mask |= static_cast<uint16_t>(1u << (off + k));
    }
    l.skip = (g_dma_skip != 0) and (++g_dma_lines_queued == g_dma_skip);
    g_dma_lines.push_back(l);
    i += n;
  }
}
/* before the clock edge: offer the next line's snoop */
template <typename T> static void snoop_drive(T *tb) {
  /* --dma-skip: the line lands in the RTL's image with no snoop (a stale
   * cached copy survives: the checker must catch it) */
  while(not g_snoop_req and not g_snoop_busy and not g_dma_lines.empty() and g_dma_lines.front().skip) {
    const dma_line_t &l = g_dma_lines.front();
    for(uint32_t k = 0; k < 16; k++) {
      if((l.mask >> k) & 1) {
	s->mem.set<uint8_t>(l.line + k, l.data[k]);
      }
    }
    g_dma_lines.pop_front();
  }
  /* --dma-slow N: each line's snoop is offered N cycles late (the holds
   * below must keep the RTL from seeing the DMA early) */
  if(not g_snoop_req and not g_snoop_busy and not g_dma_lines.empty() and g_dma_slow_wait < g_dma_slow) {
    ++g_dma_slow_wait;
    return;
  }
  if(not g_snoop_req and not g_snoop_busy and not g_dma_lines.empty()) {
    g_dma_slow_wait = 0;
    tb->snoop_req_valid = 1;
    tb->snoop_req_addr = g_dma_lines.front().line;
    tb->snoop_req_wbinv = 1;
    g_snoop_req = true;
  }
}
/* after the clock edge: the L2 took it / finished it (then the bytes land) */
template <typename T> static void snoop_sample(T *tb) {
  if(g_snoop_req and tb->snoop_req_ack) {
    tb->snoop_req_valid = 0;
    g_snoop_req = false;
    g_snoop_busy = true;
  }
  if(g_snoop_busy and tb->snoop_done) {
    const dma_line_t &l = g_dma_lines.front();
    for(uint32_t k = 0; k < 16; k++) {
      if((l.mask >> k) & 1) {
	s->mem.set<uint8_t>(l.line + k, l.data[k]);
      }
    }
    g_dma_lines.pop_front();
    g_snoop_busy = false;
    ++g_snoops;
    if(g_dma_lines.empty() and g_board != nullptr) {
      g_board->dma_drained();
    }
  }
}

/* B7, the SONIC's DMA (q800sim sonic.dma: descriptors, the CAM, the receive
 * resources and transmit buffers read; receive buffers and descriptor status
 * written).  q800sim's DMA reads and writes the CPU's memory at the
 * reference's instruction count, so here it is the reference's memory (sm1:
 * as of the instruction the reference last stepped, every older store in
 * it) -- a coherent bus.  A write also goes to the RTL's image behind L2
 * snoops (rtl_dma_hook: per line, WBINV, then the bytes), and until every
 * queued line has landed the RTL sees no device read's answer and no IPL
 * (the memory port's hold and the pins, below: sun4m_t::dma_busy's rule), so
 * a driver that learns of the DMA from the device or an interrupt reads the
 * new bytes.  (Not covered: the RTL's loads that ran speculatively, past a
 * held device read, from a line still queued -- the L1D squashes no load on
 * an invalidate.  Linux reads SONIC descriptors uncached and CINVs its
 * receive buffers, both after the device read) */
static uint64_t g_m68k_dma_rd = 0, g_m68k_dma_wr = 0, g_m68k_dma_hold = 0;
static void m68k_sonic_dma(uint32_t pa, void *buf, uint32_t len, bool to_mem) {
  uint8_t *b = static_cast<uint8_t *>(buf);
  const uint32_t ram = g_m68k_board->ram_size();
  for(uint32_t i = 0; i < len; i++) {
    const uint32_t a = pa + i;
    if(a >= ram) {
      if(not to_mem) {
	b[i] = 0;
      }
      continue;
    }
    if(to_mem) {
      g_ref_bus.m->mem[a] = b[i];
    }
    else {
      b[i] = g_ref_bus.m->mem[a];
    }
  }
  if(to_mem) {
    g_m68k_dma_wr += len;
    if(pa < ram) {
      rtl_dma_hook(nullptr, pa, b, std::min(len, ram - pa));
    }
  }
  else {
    g_m68k_dma_rd += len;
  }
}

/* ---------------------------------------------------------------- devices */

static bool g_dev_error = false;

/* reads the PROM serves have no side effects: both sides read it directly */
static bool dev_plain(uint64_t pa) {
  return pa >= SUN4M_PROM_BASE and pa < SUN4M_PROM_BASE + SUN4M_PROM_SIZE;
}

struct dev_rec_t {
  uint64_t pa;
  uint32_t size, v;
  bool bus_error;
};

/* the checker's device space: loads replay what the RTL read, stores happen
 * here (at retirement, as in ss10sim) and wait for the RTL's to compare */
class replay_dev : public dev_if {
public:
  std::deque<dev_rec_t> reads, writes;
  uint32_t read(state_t *st, uint64_t pa, uint32_t size, bool *bus_error) override {
    if(dev_plain(pa)) {
      return g_board->read(st, pa, size, bus_error);
    }
    if(reads.empty() or reads.front().pa != pa or reads.front().size != size) {
      std::cout << "DEVICE DESYNC: the checker loads " << size << " bytes at pa " << std::hex << pa
		<< " (pc " << st->pc << ") but the RTL read ";
      if(reads.empty()) {
	std::cout << "nothing";
      }
      else {
	std::cout << reads.front().size << " bytes at pa " << reads.front().pa;
      }
      std::cout << std::dec << "\n";
      g_dev_error = true;
      return 0;
    }
    dev_rec_t r = reads.front();
    reads.pop_front();
    *bus_error = r.bus_error;
    return r.v;
  }
  void write(state_t *st, uint64_t pa, uint32_t size, uint32_t v, bool *bus_error) override {
    g_board->write(st, pa, size, v, bus_error);
    writes.push_back(dev_rec_t{pa, size, v, *bus_error});
  }
};
static replay_dev g_replay;

/* one RTL access to device space (size 1, 2 or 4), at the board's current time */
static uint32_t rtl_dev_read(uint64_t pa, uint32_t size, bool *bus_error) {
  if(ss->icnt >= g_board->next_event_icnt) {
    g_board->timer_event(ss);
  }
  uint32_t v = g_board->read(ss, pa, size, bus_error);
  if(not dev_plain(pa)) {
    g_replay.reads.push_back(dev_rec_t{pa, size, v, *bus_error});
  }
  return v;
}

static void rtl_dev_write(uint64_t pa, uint32_t size, uint32_t v) {
  if(g_replay.writes.empty()) {
    std::cout << "DEVICE DESYNC: the RTL writes " << size << " bytes = " << std::hex << v << " at pa " << pa
	      << " that the checker never stored" << std::dec << "\n";
    g_dev_error = true;
    return;
  }
  dev_rec_t w = g_replay.writes.front();
  g_replay.writes.pop_front();
  if(w.pa != pa or w.size != size or w.v != v) {
    std::cout << "DEVICE DESYNC: the RTL writes " << size << " bytes = " << std::hex << v << " at pa " << pa
	      << ", the checker stored " << std::dec << w.size << " bytes = " << std::hex << w.v
	      << " at pa " << w.pa << std::dec << "\n";
    g_dev_error = true;
  }
}

/* the memory port's 16-byte line + byte mask to device accesses: each run of
 * enabled bytes is one access (an 8-byte run is two words, high then low, as
 * the checker's ldd/std make them).  data[i] holds bytes line+4i.. in host
 * order of the big-endian image (perform_word_load's layout). */
static void dev_line_access(bool store, uint64_t line, uint16_t mask, uint32_t data[4], bool *bus_error) {
  uint8_t bytes[16];
  for(int i = 0; i < 16; i++) {
    bytes[i] = static_cast<uint8_t>(data[i / 4] >> (8 * (i % 4)));
  }
  int k = 0;
  while(k < 16) {
    if(not ((mask >> k) & 1)) {
      ++k;
      continue;
    }
    int e = k;
    while(e < 16 and ((mask >> e) & 1)) {
      ++e;
    }
    for(int a = k; a < e; ) {
      uint32_t size = static_cast<uint32_t>(std::min(e - a, 4));
      if(size == 3) {
	size = 2;
      }
      uint64_t pa = line + a;
      if(store) {
	uint32_t v = 0;
	for(uint32_t b = 0; b < size; b++) {
	  v = (v << 8) | bytes[a + b];
	}
	rtl_dev_write(pa, size, v);
      }
      else {
	bool be = false;
	uint32_t v = rtl_dev_read(pa, size, &be);
	*bus_error |= be;
	for(uint32_t b = 0; b < size; b++) {
	  bytes[a + b] = static_cast<uint8_t>(v >> (8 * (size - 1 - b)));
	}
      }
      a += size;
    }
    k = e;
  }
  if(not store) {
    for(int i = 0; i < 4; i++) {
      data[i] = 0;
      for(int j = 0; j < 4; j++) {
	data[i] |= static_cast<uint32_t>(bytes[4 * i + j]) << (8 * j);
      }
    }
  }
}

/* the uisa CSRs' reset values (exec.sv r_csr; the ISS starts with the same):
 * CACR from --cacr, the rest 0 */
static uint32_t g_csr_preload[256] = {0};
extern "C" int uisa_csr_preload(int csr) {
  return static_cast<int>(g_csr_preload[csr & 255]);
}

/* the RTL's side-effect test device (uisa_iss.hh testdev; the ISS has its own):
 * its memory-port accesses.  One request is one device access -- an uncached
 * load or store, whose mask selects the bytes of one register.  A cached access
 * (a line fill or writeback: a TTR that maps the device cachable, or a guest
 * access to it with no TTR) would read every register and cache the values, so
 * it is a FAIL, never served */
static uisa_iss::testdev g_rtl_dev;
static uint64_t g_dev_reads = 0, g_dev_writes = 0;
/* B0: core.sv's serialized re-runs (GFAULT_FLOW at the ROB head, m68k mode),
 * and how many restarted at a millicode pc */
static uint64_t g_m68k_gflow_reruns = 0, g_m68k_gflow_mc = 0;
/* M68K_RERUN_HIST (env): count B0 and MA re-runs by pc (a 68k pc, or a
 * millicode pc), with the instruction's text at its first re-run, for the
 * end-of-run table (which instructions reach uncached memory) */
struct rerun_hist_t {
  uint64_t gflow = 0, misal = 0;
  std::string text;
};
static bool g_rerun_hist_on = getenv("M68K_RERUN_HIST") != nullptr;
static std::map<std::pair<uint32_t, int>, rerun_hist_t> g_rerun_hist;
static std::map<uint32_t, uint64_t> g_rerun_exec;   /* retired instructions by pc */
static std::string m68k_dis(uint32_t pc);
static rerun_hist_t &rerun_hist_at(int pc, int mc) {
  rerun_hist_t &h = g_rerun_hist[{static_cast<uint32_t>(pc), mc}];
  if(h.text.empty()) {
    h.text = mc ? std::string("(millicode)") : m68k_dis(static_cast<uint32_t>(pc));
  }
  return h;
}
static void rerun_hist_print() {
  if(not g_rerun_hist_on) {
    return;
  }
  std::vector<std::pair<std::pair<uint32_t, int>, rerun_hist_t>> v(g_rerun_hist.begin(), g_rerun_hist.end());
  std::sort(v.begin(), v.end(), [](const auto &a, const auto &b) {
    return (a.second.gflow + a.second.misal) > (b.second.gflow + b.second.misal);
  });
  std::cout << "M68K RERUN HIST: " << v.size() << " pcs (gflow misal retired mc pc text)\n";
  for(const auto &e : v) {
    const auto x = g_rerun_exec.find(e.first.first);
    std::cout << "RERUN " << e.second.gflow << " " << e.second.misal << " "
	      << ((e.first.second == 0 and x != g_rerun_exec.end()) ? x->second : 0) << " " << e.first.second << " " << std::hex
	      << e.first.first << std::dec << " " << e.second.text << "\n";
  }
}
extern "C" void m68k_gflow_rerun(int pc, int mc) {
  ++g_m68k_gflow_reruns;
  if(mc) {
    ++g_m68k_gflow_mc;
  }
  if(g_rerun_hist_on) {
    ++rerun_hist_at(pc, mc).gflow;
  }
}
/* MA: core.sv's misaligned-access re-runs (a misaligned guest access at the
 * ROB head, m68k mode: the instruction re-run serialized with its accesses
 * split into byte pieces by the front end), how many restarted at a millicode
 * pc, and how many of the faulting accesses crossed a 16-byte line / a 4K
 * page (by the faulting uop's address and the largest access, 4 bytes: an
 * estimate for the line) */
static uint64_t g_m68k_misal_reruns = 0, g_m68k_misal_mc = 0, g_m68k_misal_line = 0, g_m68k_misal_page = 0;
/* MA: line crossers the l1d made in two port-1 passes (l1d.sv t_xre: the
 * second pass of a guest access across two lines of a page) */
static uint64_t g_m68k_xpass = 0;
extern "C" void l1d_xpass() { ++g_m68k_xpass; }
static void m68k_misal_devread_check();
extern "C" void m68k_misal_rerun(int pc, int mc, int va) {
  /* (a re-run at a millicode word: the routine's earlier words retired and
   * are not repeated -- U2's uncached routines read the device once) */
  if(not mc) {
    m68k_misal_devread_check();
  }
  if(g_rerun_hist_on) {
    ++rerun_hist_at(pc, mc).misal;
  }
  ++g_m68k_misal_reruns;
  g_m68k_misal_mc += mc ? 1 : 0;
  const uint32_t a = static_cast<uint32_t>(va);
  g_m68k_misal_line += ((a & 15u) > 12u) ? 1 : 0;
  g_m68k_misal_page += ((a & 0xfffu) > 0xffcu) ? 1 : 0;
}
static bool testdev_line(uint64_t pa) {
  return (pa & ~15ULL) == uisa_iss::TESTDEV_BASE;
}
/* data[] in perform_word_load's layout: byte j of word i at bits 8j of data[i] */
static bool testdev_access(bool store, bool uncached, uint64_t line, uint16_t mask, const uint32_t sdata[4],
			   uint32_t ldata[4]) {
  for(int i = 0; i < 4; i++) {
    ldata[i] = 0;
  }
  if(not uncached) {
    std::cout << "FAIL: a cached " << (store ? "write" : "read") << " of the side-effect test device (pa "
	      << std::hex << line << " mask " << mask << std::dec << "): it must be mapped noncachable\n";
    return false;
  }
  int lo = 0;
  while(lo < 16 and not ((mask >> lo) & 1)) {
    ++lo;
  }
  int hi = lo;
  while(hi < 16 and ((mask >> hi) & 1)) {
    ++hi;
  }
  const int n = hi - lo;
  if(lo == 16 or (mask >> hi) != 0 or (n != 1 and n != 2 and n != 4) or ((lo & 3) + n) > 4) {
    std::cout << "FAIL: a test-device access the device does not take (pa " << std::hex << line
	      << " mask " << mask << std::dec << ")\n";
    return false;
  }
  const uint32_t a = static_cast<uint32_t>(line) + static_cast<uint32_t>(lo);
  if(store) {
    uint32_t v = 0;
    for(int b = lo; b < hi; b++) {
      v = (v << 8) | ((sdata[b / 4] >> (8 * (b % 4))) & 0xff);
    }
    g_rtl_dev.write(a, n, v);
    ++g_dev_writes;
  }
  else {
    const uint32_t v = g_rtl_dev.read(a, n);
    for(int b = lo; b < hi; b++) {
      ldata[b / 4] |= ((v >> (8 * (hi - 1 - b))) & 0xff) << (8 * (b % 4));
    }
    ++g_dev_reads;
  }
  return true;
}

/* B2: an RTL memory-port request to the Quadra 800 board's space (--q800):
 * one uncached access per request (a byte mask of 1, 2 or 4 bytes in one
 * longword), made on the board.  A read is recorded for the reference to
 * replay; a write is compared with the reference's (made on the board when
 * the reference stepped the instruction).  A cached access (a line fill or
 * write-back of device space: a TTR or page that maps it cachable), a mask the
 * board cannot take, and a write bus error (not modelled: device writes go out
 * after retirement) are FAILs.  A read bus error is answered as one (*bad, the
 * memory port's mem_rsp_bad): the core takes it as an access fault and the
 * reference, replaying the read, takes q800sim's.  data[] in
 * perform_word_load's layout. */
static bool m68k_dev_access(bool store, bool uncached, uint64_t line, uint16_t mask, const uint32_t sdata[4],
			    uint32_t ldata[4], bool *bad) {
  *bad = false;
  for(int i = 0; i < 4; i++) {
    ldata[i] = 0;
  }
  if(not uncached) {
    std::cout << "FAIL: a cached " << (store ? "write" : "read") << " of the Quadra 800's device space (pa "
	      << std::hex << line << " mask " << mask << std::dec << "): it must be mapped noncachable\n";
    return false;
  }
  int lo = 0;
  while(lo < 16 and not ((mask >> lo) & 1)) {
    ++lo;
  }
  int hi = lo;
  while(hi < 16 and ((mask >> hi) & 1)) {
    ++hi;
  }
  const int n = hi - lo;
  if(lo == 16 or (mask >> hi) != 0 or (n != 1 and n != 2 and n != 4) or ((lo & 3) + n) > 4) {
    std::cout << "FAIL: a device access the board does not take (pa " << std::hex << line << " mask " << mask
	      << std::dec << ")\n";
    return false;
  }
  const uint32_t a = static_cast<uint32_t>(line) + static_cast<uint32_t>(lo);
  if(store) {
    uint32_t v = 0;
    for(int b = lo; b < hi; b++) {
      v = (v << 8) | ((sdata[b / 4] >> (8 * (b % 4))) & 0xff);
    }
    ++g_m68k_dev_nwrites;
    if(g_m68k_dev_writes.empty()) {
      /* U2: a millicode word's store retires (and goes out) before the
       * routine's gexit, so before the reference steps the instruction: it
       * waits for the reference's write (m68k_dev_writes_settle) */
      g_m68k_rtl_writes.push_back(m68k_dev_rec{a, n, v, true});
      return true;
    }
    if(not m68k_dev_write_cmp(a, n, v)) {
      return false;
    }
  }
  else {
    uint32_t v = 0;
    const bool ok = g_m68k_board->read(a, n, v);
    ++g_m68k_dev_nreads;
    /* --replay-skip: the reference never sees this one (the checker must notice) */
    if(g_m68k_replay_skip == 0 or g_m68k_dev_nreads != g_m68k_replay_skip) {
      g_m68k_dev_reads.push_back(m68k_dev_rec{a, n, v, ok});
    }
    if(not ok) {
      ++g_m68k_dev_buserrs;
      *bad = true;
      return true;
    }
    for(int b = lo; b < hi; b++) {
      ldata[b / 4] |= ((v >> (8 * (hi - 1 - b))) & 0xff) << (8 * (b % 4));
    }
  }
  return true;
}

/* SRMMU registers at reset (--mmu-ctrl/--mmu-ctpr/--mmu-ctx), until lda/sta to
 * ASI 0x4 reach the RTL's MMU: mmu.sv reads them at reset and the checker ISS
 * starts with the same values. */
static uint32_t g_mmu_preload[3] = {0x800 /* MCR_RESET: MBus mode */, 0, 0};
extern "C" int mmu_preload(int regid) {
  return static_cast<int>(g_mmu_preload[regid]);
}
/* the walker set R in a PTE, possibly for a wrong-path access the ISS never
 * makes: mirror it into the checker's memory so the halt-time compare agrees.
 * (The R bit is bit 5 of the big-endian word: the byte at pte_pa + 3.) */
extern "C" void mmu_set_ref(long long pte_pa, int pte) {
  (void)pte;
  uint64_t a = static_cast<uint64_t>(pte_pa) + 3;
  ss->mem.set<uint8_t>(a, ss->mem.get<uint8_t>(a) | 0x20);
}

/* the FP register compare: the RTL's architectural FP state is its FP retire RAT
 * (even arch entries: SPARC pairs, decode_sparc.sv fidx) over its FP PRF, both
 * mirrored here as they are written (fp_regfile.sv / core.sv); the PRF and the
 * retire RAT start as the reset seed (identity; zero, or the checkpoint's FP
 * registers -- loadfpr -- which main copies in here) */
static uint64_t g_rtl_fp_prf[1024] = {0};
static uint32_t g_rtl_fp_rrat[32] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
				    16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31};
extern "C" void fp_prf_wr(int ptr, long long data) {
  g_rtl_fp_prf[ptr & 1023] = static_cast<uint64_t>(data);
}
extern "C" void fp_rrat_wr(int arch, int preg) {
  g_rtl_fp_rrat[arch & 31] = static_cast<uint32_t>(preg);
}
static uint64_t rtl_fp_pair(uint32_t k) {
  return g_rtl_fp_prf[g_rtl_fp_rrat[2 * k] & 1023];
}
/* FP1: the 68k FP registers are FP arch registers 0, 2, .., 14 (uisa f0-f7:
 * uisa_uop.sv fp_reg) and hold doubles.  The checker compares q800sim's 80-bit
 * images with the core's doubles as q800sim's from_d would store them (exact;
 * a NaN keeps its sign and payload, zeros below) -- in integers: no host FP
 * in the checker */
static void m68k_d_to_ext(uint64_t d, uint16_t &se, uint64_t &m) {
  const uint16_t sg = (d >> 63) ? 0x8000 : 0;
  const uint32_t e = static_cast<uint32_t>(d >> 52) & 0x7ff;
  const uint64_t f = d & 0x000fffffffffffffull;
  if(e == 0x7ff and f != 0) { se = sg | 0x7fff; m = (1ull << 63) | (f << 11); return; }   /* sign and payload kept */
  if(e == 0x7ff) { se = sg | 0x7fff; m = 0; return; }
  if(e == 0 and f == 0) { se = sg; m = 0; return; }
  if(e != 0) { se = static_cast<uint16_t>(sg | (e - 1023 + 16383)); m = (1ull << 63) | (f << 11); return; }
  const int lz = __builtin_clzll(f);
  m = f << lz;
  se = static_cast<uint16_t>(sg | (16383 - 1011 - lz));
}
/* the double an 80-bit image is exactly (q800sim to_d of a value from_d made),
 * or false: a register the core's doubles cannot hold */
static bool m68k_ext_to_d(uint16_t se, uint64_t m, uint64_t &d) {
  const uint64_t sign = (se & 0x8000) ? (1ull << 63) : 0;
  const uint32_t e = se & 0x7fff;
  if(e == 0x7fff) {
    if(m == 0) { d = sign | 0x7ff0000000000000ull; return true; }
    d = sign | 0x7ff0000000000000ull | ((m >> 11) & 0x000fffffffffffffull);   /* a NaN: its upper payload */
    uint16_t se2;
    uint64_t m2;
    m68k_d_to_ext(d, se2, m2);
    return (d & 0x000fffffffffffffull) != 0 and se2 == se and m2 == m;
  }
  if(m == 0) { d = sign; return e == 0; }
  if(!(m >> 63)) return false;
  const int x = static_cast<int>(e) - 16383;
  if(x >= 1024) return false;
  if(x >= -1022) {
    if(m & 0x7ff) return false;
    d = sign | (static_cast<uint64_t>(x + 1023) << 52) | ((m >> 11) & 0x000fffffffffffffull);
    return true;
  }
  const int sh = -1022 - x + 11;   /* a double denormal */
  if(sh >= 64 or (m & ((1ull << sh) - 1))) return false;
  d = sign | (m >> sh);
  uint16_t se2;
  uint64_t m2;
  m68k_d_to_ext(d, se2, m2);
  return se2 == se and m2 == m;
}

/* uisa: the RTL's committed 68k flags.  NZVC (the icc rename) and X are
 * renamed apart; their versions are mirrored here as exec.sv writes them, and
 * core.sv names the retired version of each (version 0, all clear, at reset) */
static uint32_t g_rtl_icc_prf[64] = {0}, g_rtl_x_prf[64] = {0}, g_rtl_u_prf[64] = {0};
static uint32_t g_rtl_icc_rrat = 0, g_rtl_x_rrat = 0, g_rtl_u_rrat = 0;
/* which: 0 NZVC, 1 X, 2 u (the millicode predicate: not guest-visible, but
 * its committed value is compared with the ISS's U all the same) */
extern "C" void flags_prf_wr(int which, int idx, int val) {
  ((which == 2) ? g_rtl_u_prf : (which == 1) ? g_rtl_x_prf : g_rtl_icc_prf)[idx & 63] = static_cast<uint32_t>(val);
}
/* core.sv reports the versions after slot 0 alone (icc0, x0, u0) and after
 * the whole cycle; the view (g_rtl_*_rrat) starts at slot 0's, so the m68k
 * checker can compare after a slot-0 instruction end before slot 1's writes
 * land, then m68k_slot1_lands() moves it to the cycle's */
/* core.sv rtl_icq_open: the last retired uop left its ICQ instruction open */
static bool g_rtl_icq_open = false;
extern "C" void rtl_icq_open(int open) {
  g_rtl_icq_open = open != 0;
}
static uint32_t g_rtl_icc_rrat_fin = 0, g_rtl_x_rrat_fin = 0, g_rtl_u_rrat_fin = 0;
extern "C" void flags_rrat_wr(int icc0, int x0, int u0, int icc, int x, int u) {
  g_rtl_icc_rrat = static_cast<uint32_t>(icc0) & 63;
  g_rtl_x_rrat = static_cast<uint32_t>(x0) & 63;
  g_rtl_u_rrat = static_cast<uint32_t>(u0) & 63;
  g_rtl_icc_rrat_fin = static_cast<uint32_t>(icc) & 63;
  g_rtl_x_rrat_fin = static_cast<uint32_t>(x) & 63;
  g_rtl_u_rrat_fin = static_cast<uint32_t>(u) & 63;
}
static bool rtl_u() {
  return (g_rtl_u_prf[g_rtl_u_rrat] & 1) != 0;
}
/* the committed CCR, X N Z V C in bits 4..0 */
static uint32_t rtl_ccr() {
  return ((g_rtl_x_prf[g_rtl_x_rrat] & 1) << 4) | (g_rtl_icc_prf[g_rtl_icc_rrat] & 15);
}

/* the store check (r9999's, from rv64core): l1d.sv reports each store it writes
 * into the L1D array (wr_log, ENABLE_STORE_CHECK), the ISS each store it writes
 * into cacheable RAM (interpret.cc STORE_CHECK); both are program order, so the
 * first front-to-front mismatch is the root store -- a lost, extra or wrong
 * store, caught where it happens rather than when something reads it back */
#ifdef STORE_CHECK
std::deque<store_rec> g_iss_stores;
bool g_store_check = false;
static std::deque<store_rec> g_rtl_stores;
static bool g_store_diverged = false;
static uint64_t g_stores_checked = 0;
#endif
extern "C" void wr_log(long long pc, int rob_ptr, unsigned long long addr,
		       unsigned long long data, int is_atomic) {
  (void)rob_ptr;
  (void)is_atomic;
#ifdef STORE_CHECK
  if(g_store_check) {
    g_rtl_stores.emplace_back(static_cast<uint64_t>(pc), addr, data);
  }
#else
  (void)pc;
  (void)addr;
  (void)data;
#endif
}
#ifdef STORE_CHECK
static void drain_store_check() {
  while(not g_iss_stores.empty() and not g_rtl_stores.empty()) {
    const store_rec &i = g_iss_stores.front(), &r = g_rtl_stores.front();
    if((static_cast<uint32_t>(i.pc) != static_cast<uint32_t>(r.pc)) or (i.addr != r.addr) or (i.data != r.data)) {
      fprintf(stderr, "[STORE-CHECK] ROOT STORE DIVERGENCE at cycle %llu (%llu stores matched)\n"
	      "  ISS pc=%08x addr=%09llx data=%016llx\n"
	      "  RTL pc=%08x addr=%09llx data=%016llx\n",
	      static_cast<unsigned long long>(globals::cycle), static_cast<unsigned long long>(g_stores_checked),
	      static_cast<uint32_t>(i.pc), static_cast<unsigned long long>(i.addr), static_cast<unsigned long long>(i.data),
	      static_cast<uint32_t>(r.pc), static_cast<unsigned long long>(r.addr), static_cast<unsigned long long>(r.data));
      fprintf(stderr, "  [queues] ISS depth=%zu RTL depth=%zu\n", g_iss_stores.size(), g_rtl_stores.size());
      for(size_t k = 0; (k < 8) and (k < g_iss_stores.size()); k++) {
	fprintf(stderr, "    ISS[%zu] pc=%08x addr=%09llx data=%016llx\n", k, static_cast<uint32_t>(g_iss_stores[k].pc),
		static_cast<unsigned long long>(g_iss_stores[k].addr), static_cast<unsigned long long>(g_iss_stores[k].data));
      }
      for(size_t k = 0; (k < 8) and (k < g_rtl_stores.size()); k++) {
	fprintf(stderr, "    RTL[%zu] pc=%08x addr=%09llx data=%016llx\n", k, static_cast<uint32_t>(g_rtl_stores[k].pc),
		static_cast<unsigned long long>(g_rtl_stores[k].addr), static_cast<unsigned long long>(g_rtl_stores[k].data));
      }
      g_store_diverged = true;
      return;
    }
    g_iss_stores.pop_front();
    g_rtl_stores.pop_front();
    g_stores_checked++;
  }
}
#endif
extern "C" void l1d_wb_log(unsigned long long, unsigned long long, unsigned long long) {
}
extern "C" void rd_log(long long, unsigned long long, unsigned long long, int) {
}
extern "C" void l1d_fill(unsigned long long, long long, unsigned long long, unsigned long long,
			 unsigned long long) {
}
extern "C" void l1d_cacheop(unsigned long long, long long, unsigned long long, int) {
}
extern "C" void l1d_discard(unsigned long long pa) {
  g_discards.push_back(pa);
}
extern "C" void dirtydrop(unsigned long long cycle, long long pc, unsigned long long pa, int by_refill) {
  static uint64_t n = 0;
  if(n++ < 64) {
    fprintf(stderr, "[dirtydrop] cyc=%llu pc=%08x pa=%09llx store's dirty bit lost to %s\n",
	    cycle, (uint32_t)pc, pa, by_refill ? "a refill" : "an invalidate");
  }
}

static uint64_t insns_retired = 0;
static uint64_t pipestart = 0, pipeend = ~(0UL);
static pipeline_logger *pl = nullptr;
/* the instruction word at a pc for the pipeline log and the TIP report: through the
 * checker ISS's MMU state (ss), since the RTL-side image is physical and a VA read
 * there gives garbage once the MMU is on; the physical read when that fails */
static uint32_t insn_at(uint32_t pc, const state_t *s) {
  uint32_t iw = 0;
  if(ss != nullptr and debug_fetch(ss, pc, &iw)) {
    return iw;
  }
  return get_insn(pc, s);
}
static uint64_t l1d_misses = 0, l1d_insns = 0;
static uint64_t last_retire_cycle = 0, last_retire_pc  = 0;

static std::map<uint64_t, uint64_t> retire_map;

static uint64_t n_fetch[5] = {0};
static uint64_t n_resteer_bubble = 0;
static uint64_t n_fq_full = 0;

static uint64_t n_uq_full[3] = {0};
static uint64_t n_alloc[3] = {0};
static uint64_t n_rdy[3] = {0};

static uint64_t n_int_exec[2] = {0};
static uint64_t n_mem_exec[3] = {0};

static uint64_t q_full[3] = {0};
static uint64_t dq_empty =  0;
static uint64_t uq_full = 0;
static uint64_t n_active = 0;
static uint64_t rob_full = 0;

static uint64_t l1d_reqs = 0;
static uint64_t l1d_acks = 0;
static uint64_t l1d_stores = 0;

static std::map<int,uint64_t> block_distribution;
static std::map<int,uint64_t> restart_distribution;
static std::map<int,uint64_t> restart_ds_distribution;
static std::map<int,uint64_t> fault_distribution;
static std::map<int,uint64_t> branch_distribution;
static std::map<int,uint64_t> fault_to_restart_distribution;

/* uop.vh UISA_CRACK_TMP: the test-only cracking's temporary register */
static const uint32_t UISA_CRACK_TMP = 54;

static const char* l1d_stall_str[8] =
  {
   "no stall", //0
   "got miss", //1 
   "full memory queue", //2
   "not possible", //3
   "load retry", //4
   "store to same set", //5
   "cm block stall", //6
   "inflight rob ptr", //7
};
static uint64_t l1d_stall_reasons[8] = {0};

static bool pending_fault = false;
static uint64_t fault_start_cycle = 0;

void record_branches(int n_branches) {
  branch_distribution[n_branches]++;
}

// timer-IRQ trace DPI: only henry_tb records it (for its monitor `timer` query);
// ooo_core just needs the symbol, so this is a no-op here.
void log_timer_irq(void) {}

void record_faults(int n_faults) {
  fault_distribution[n_faults]++;
  if(n_faults && not(pending_fault)) {
    pending_fault = true;
    fault_start_cycle = globals::cycle;
  }
}

void record_restart(int cycles) {
  restart_distribution[cycles]++;
  pending_fault = false;

  fault_to_restart_distribution[(globals::cycle - fault_start_cycle)]++;
  fault_start_cycle = 0;
  //std::cout << "clearing fault took "
  //<< (globals::cycle - fault_start_cycle)
  //<< " cycles\n";
}

void record_ds_restart(int cycles) {
  restart_ds_distribution[cycles]++;
}


void record_l1d(int req, int ack, int ack_st, int blocked, int stall_reason) {
  l1d_reqs += req;
  l1d_acks += ack;
  l1d_stores += ack_st;
  block_distribution[__builtin_popcount(blocked)]++;
  l1d_stall_reasons[stall_reason&15]++;
}

static std::map<int, uint64_t> int_sched_rdy_map;

void report_exec(int int_valid, int int_ready,
		 int mem_valid, int mem_ready,
		 int fp_valid,  int fp_ready,
		 int intq_full, int memq_full,
		 int fpq_full,
		 int blocked_by_store,
		 int ready_int) {
  n_int_exec[0] += int_valid;
  n_int_exec[1] += int_ready;
  n_mem_exec[0] += mem_valid;
  n_mem_exec[1] += mem_ready;
  n_mem_exec[2] += blocked_by_store;
    
  q_full[0] += intq_full;
  q_full[1] += memq_full;
  q_full[2] += fpq_full;
  
  int_sched_rdy_map[__builtin_popcount(ready_int)]++;
}


void record_alloc(int rf,
		  int a1, int a2, int de,
		  int f1, int f2,
		  int r1, int r2, int active) {

  rob_full += rf;
  dq_empty += de;
  uq_full += f1;
  n_active += active;
  
  if(a2)
    ++n_alloc[2];
  else if(a1)
    ++n_alloc[1];
  else
    ++n_alloc[0];

  if(f2)
    ++n_uq_full[2];
  else if(f1)
    ++n_uq_full[1];
  else
    ++n_uq_full[0];
  
  if(r2)
    ++n_rdy[2];
  else if(r1)
    ++n_rdy[1];
  else
    ++n_rdy[0];
  
}


void record_fetch(int p1, int p2, int p3, int p4, 
		  long long pc1, long long pc2, long long pc3, long long pc4,
		  int bubble, int fq_full) {
  n_resteer_bubble += bubble;
  n_fq_full += fq_full;


  if(p1)
    ++n_fetch[1];
  else if(p2)
    ++n_fetch[2];
  else if(p3)
    ++n_fetch[3];
  else if(p4)
    ++n_fetch[4];
  else
    ++n_fetch[0];
}

static std::map<int, uint64_t> mem_lat_map, fp_lat_map, non_mem_lat_map;

int check_insn_bytes(long long pc, int data) {
  uint32_t insn = get_insn(pc, s);
  return (*reinterpret_cast<uint32_t*>(&data)) == insn;
}

static long long lrc = -1;
static uint64_t record_insns_retired = 0;

/* TOP-DOWN accounting (core.sv `ifdef TOPDOWN, --topdown).  core.sv reports, every
 * cycle, the state, how many uops the decode queue offered (0/1/2), how many
 * allocated and retired, and why an offered slot did not allocate.  Accumulated
 * only inside the --pipestart/--pipeend retired-insn window. */
namespace topdown {
  static bool enabled = false;
  static uint64_t cycles = 0, retired = 0, allocated = 0;
  static uint64_t fe_lat = 0, fe_bw = 0;        /* 0 offered / 1 offered (slots) */
  static uint64_t be[8] = {0};                  /* offered-not-allocated slots by reason */
  static uint64_t state_cyc[32] = {0};          /* cycles by core state */
}
extern "C" void topdown_cycle(int st, int avail, int nalloc, int nret, int be0, int be1) {
  if(!topdown::enabled || record_insns_retired < pipestart || record_insns_retired >= pipeend) {
    return;
  }
  topdown::cycles++;
  topdown::retired += nret;
  topdown::allocated += nalloc;
  topdown::state_cyc[st & 31]++;
  if(st == 2) {                                 /* ACTIVE: classify the 2 slots */
    if(avail == 0) {
      topdown::fe_lat += 2;
    }
    else if(avail == 1) {
      topdown::fe_bw += 1;
    }
    if(be0) {
      topdown::be[be0 & 7] += avail;            /* nothing allocated: every offered slot */
    }
    if(be1) {
      topdown::be[be1 & 7] += 1;
    }
  }
}
/* fetch groups (l1i.sv TOPDOWN): insns pushed into the fetch queue per cycle,
 * why the group ended, and fetch queue occupancy */
namespace topdown {
  static uint64_t f_cyc = 0, f_insns = 0;
  static uint64_t f_why_cyc[16] = {0}, f_why_insns[16] = {0};
  static uint64_t f_npush[8] = {0}, f_fqcnt[64] = {0};
}
extern "C" void topdown_fetch(int npush, int why, int fq_cnt) {
  if(!topdown::enabled || record_insns_retired < pipestart || record_insns_retired >= pipeend) {
    return;
  }
  topdown::f_cyc++;
  topdown::f_insns += npush;
  topdown::f_why_cyc[why & 15]++;
  topdown::f_why_insns[why & 15] += npush;
  topdown::f_npush[npush & 7]++;
  topdown::f_fqcnt[fq_cnt & 63]++;
}
/* per-uop stage stamps (core.sv / exec.sv TOPDOWN), keyed by rob index.  All in
 * globals::cycle; the ROB's completion stamp is on the core's own r_cycle and is
 * converted with the offset measured at retirement. */
namespace topdown {
  struct stamp_t { uint64_t a = 0, q = 0, i = 0, m = 0; };
  static stamp_t slot[64];
  /* per class (0 alu, 1 branch, 2 load, 3 store): n, and sums of alloc->sched,
   * sched->issue, issue->complete, alloc->complete, complete->retire */
  static uint64_t cls_n[4] = {0};
  static double cls_seg[4][5] = {{0}};
  static uint64_t cls_min[4][5];
  static bool min_init = false;
}
extern "C" void topdown_uop(int ev, int rob_ptr) {
  if(!topdown::enabled) {
    return;
  }
  topdown::stamp_t &e = topdown::slot[rob_ptr & 63];
  const uint64_t c = globals::cycle;
  switch(ev)
    {
    case 0: e = topdown::stamp_t(); e.a = c; break;   /* allocation: a fresh entry */
    case 1: e.q = c; break;                           /* enters the ALU scheduler */
    case 2: e.i = c; break;                           /* ALU execute starts */
    case 3: e.m = c; break;                           /* memory uop to address gen */
    default: break;
    }
}
extern "C" void topdown_retire_uop(int rob_ptr, long long alloc_c, long long complete_c,
                                   long long retire_c, int is_br, int is_store) {
  using namespace topdown;
  if(!enabled || record_insns_retired < pipestart || record_insns_retired >= pipeend) {
    return;
  }
  if(!min_init) {
    for(auto &r : cls_min) { for(auto &x : r) { x = ~0ull; } }
    min_init = true;
  }
  const stamp_t &e = slot[rob_ptr & 63];
  const long long off = (long long)globals::cycle - retire_c;     /* core r_cycle -> globals::cycle */
  const uint64_t c = (uint64_t)(complete_c + off), r = globals::cycle;
  if(e.a == 0 || c < e.a) {
    return;                                        /* no allocation stamp (window edge) */
  }
  int k;
  uint64_t start;                                  /* when it left the queue for execution */
  if(e.m) {
    k = is_store ? 3 : 2;
    start = e.m;
  }
  else if(e.i) {
    k = is_br ? 1 : 0;
    start = e.i;
  }
  else {
    return;                                        /* nop / never issued: skip */
  }
  const uint64_t q = e.m ? e.m : (e.q ? e.q : start);
  const uint64_t seg[5] = {q - e.a, start - q, c - start, c - e.a, r - c};
  cls_n[k]++;
  for(int j = 0; j < 5; j++) {
    cls_seg[k][j] += seg[j];
    cls_min[k][j] = std::min(cls_min[k][j], seg[j]);
  }
}
static void topdown_report() {
  using namespace topdown;
  static const char *st_name[16] = {"FLUSH_FOR_HALT","HALT","ACTIVE","DRAIN","RAT","-",
    "ALLOC_FOR_SERIALIZE","HALT_WAIT_FOR_RESTART","WAIT_FOR_SERIALIZE_AND_RESTART","ARCH_FAULT",
    "WRITE_EPC","EXCEPTION_DRAIN","-",
    "-","CACHE_FLUSH","DEAD"};
  static const char *be_name[8] = {"-","ROB full","uop queue full","free list short",
    "oldest-first pending","pending fault","other","pairing rule"};
  const double slots = 2.0 * cycles;
  if(cycles == 0) {
    std::cout << "topdown: no cycles in window\n";
    return;
  }
  /* non-ACTIVE cycles: recovery after a mispredict/exception = bad speculation,
   * serialization = backend */
  uint64_t recov = 0, serial = 0;
  for(int i = 0; i < 16; i++) {
    if(i == 3 || i == 4 || i == 5 || i == 9 || i == 10 || i == 11 || i == 12 || i == 13) {
      recov += state_cyc[i];
    }
    else if(i != 2) {
      serial += state_cyc[i];
    }
  }
  uint64_t be_sum = 0;
  for(int i = 1; i < 8; i++) {
    be_sum += be[i];
  }
  const double squashed = (allocated > retired) ? (double)(allocated - retired) : 0.0;
  const double t_ret = retired / slots, t_bad = (squashed + 2.0 * recov) / slots;
  const double t_fe = (fe_lat + fe_bw) / slots, t_be = (be_sum + 2.0 * serial) / slots;
  std::cout << "==== TOP-DOWN (retired-insn window " << pipestart << ".." << pipeend
            << ", " << cycles << " cycles, " << (uint64_t)slots << " slots, IPC "
            << (double)retired / cycles << ") ====\n";
  printf("  retiring        %5.1f%%\n", 100 * t_ret);
  printf("  bad speculation %5.1f%%   (squashed uops %.0f + recovery %lu cyc)\n", 100 * t_bad, squashed, (unsigned long)recov);
  printf("  frontend bound  %5.1f%%   (latency: nothing offered %5.1f%%, bandwidth: 1 of 2 offered %5.1f%%)\n",
         100 * t_fe, 100 * fe_lat / slots, 100 * fe_bw / slots);
  printf("  backend bound   %5.1f%%   (serializing states %lu cyc)\n", 100 * t_be, (unsigned long)serial);
  for(int i = 1; i < 8; i++) {
    if(be[i]) {
      printf("      %-22s %5.1f%%\n", be_name[i], 100 * be[i] / slots);
    }
  }
  static const char *cls_name[4] = {"alu", "branch", "load", "store"};
  printf("  stage latency, mean (min) cycles:   alloc->sched   sched->issue   issue->complete   alloc->complete   complete->retire\n");
  for(int k = 0; k < 4; k++) {
    if(cls_n[k] == 0) {
      continue;
    }
    printf("    %-7s n=%-6lu", cls_name[k], (unsigned long)cls_n[k]);
    for(int j = 0; j < 5; j++) {
      printf("   %6.2f (%2lu)", cls_seg[k][j] / cls_n[k], (unsigned long)cls_min[k][j]);
    }
    printf("\n");
  }
  printf("    (memory ops: 'sched' = dispatch from the memory uop queue to address generation)\n");
  printf("  (sum %.1f%%)  cycles by state:", 100 * (t_ret + t_bad + t_fe + t_be));
  for(int i = 0; i < 16; i++) {
    if(state_cyc[i]) {
      printf(" %s=%lu", st_name[i], (unsigned long)state_cyc[i]);
    }
  }
  printf("\n");
  if(f_cyc) {
    static const char *why_name[10] = {"full group of 4","cut at 16B line end","cut before taken cflow",
      "cflow insn alone","-","fetch queue full","resteer bubble","miss/tlb/other state",
      "restart/flush","group + taken br"};
    printf("  fetch: %.3f insns/cycle over %lu cycles; group size hist:", (double)f_insns / f_cyc,
           (unsigned long)f_cyc);
    for(int i = 0; i <= 4; i++) {
      printf(" %d=%.1f%%", i, 100.0 * f_npush[i] / f_cyc);
    }
    printf("\n    why the group ended      %%cycles   insns/group\n");
    for(int i = 0; i < 10; i++) {
      if(f_why_cyc[i]) {
        printf("    %-24s %6.1f%%   %.2f\n", why_name[i], 100.0 * f_why_cyc[i] / f_cyc,
               (double)f_why_insns[i] / f_why_cyc[i]);
      }
    }
    double occ = 0;
    printf("    fetch queue occupancy:");
    for(int i = 0; i < 64; i++) {
      occ += (double)i * f_fqcnt[i];
      if(f_fqcnt[i]) {
        printf(" %d=%.1f%%", i, 100.0 * f_fqcnt[i] / f_cyc);
      }
    }
    printf("  (mean %.2f)\n", occ / f_cyc);
  }
}

/* pipetrace stage events (+define+PIPETRACE hooks in core/exec/l1d), keyed by rob
 * index: cleared at allocation, appended by the pipe, attached to the record
 * when pt_retire names the rob slot record_retirement is about to retire. */
namespace pt {
  static std::list<std::pair<uint64_t, char>> ev[64];
  /* the uop in each rob slot, from allocation: raw_insn (uisa mode: the
   * fetched word; m68k mode: the front end's tag, fe68k::uop_text), and its
   * eoi / insn_end / mc */
  static uint32_t raw[64];
  static bool eoi[64], iend[64], mc[64];
  static int cur = -1;
}
extern "C" void pt_alloc(int rob_ptr, int raw_insn, int eoi, int insn_end, int mc) {
  const int k = rob_ptr & 63;
  pt::ev[k].clear();
  pt::raw[k] = static_cast<uint32_t>(raw_insn);
  pt::eoi[k] = eoi != 0;
  pt::iend[k] = insn_end != 0;
  pt::mc[k] = mc != 0;
}
extern "C" void pt_event(int rob_ptr, int letter, long long cycle) {
  if(pl != nullptr) {
    pt::ev[rob_ptr & 63].emplace_back((uint64_t)cycle, (char)letter);
  }
}
extern "C" void pt_retire(int rob_ptr) {
  pt::cur = rob_ptr & 63;
}

void record_retirement(long long pc, long long fetch_cycle, long long alloc_cycle, long long complete_cycle, long long retire_cycle,
		       int faulted , int is_mem, int is_fp, int missed_l1d) {

  //if(pc == 0x2033c || pc == 0x20340 || pc == 0x20344 || pc == 0x20348) {
  //auto i = getAsmString(get_insn(pc, s), pc);
  //std::cout << std::hex << pc << std::dec << " " << i << " : " << alloc_cycle << "," << complete_cycle << "," << retire_cycle << "," << faulted << "\n";
  //}
  uint32_t insn = get_insn(pc, s);
  uint64_t delta = retire_cycle - last_retire_cycle;

  if(retire_cycle < lrc) {
    std::cout << "retirement cycle out-of-order\n";
    exit(-1);
  }
  lrc = retire_cycle;
  
  if(is_mem) {
    //auto i = getAsmString(insn, pc);
    //std::cout << std::hex << pc << std::dec << " " << i << " : " << alloc_cycle << ","
    //<< complete_cycle << "," << retire_cycle << "," << faulted << "\n";
    //std::cout << std::hex << pc << std::dec << " " << i << " : "
    mem_lat_map[(complete_cycle-alloc_cycle)]++;
    //<< (complete_cycle-alloc_cycle) << "\n";    
  }
  else if(is_fp) {
    fp_lat_map[(complete_cycle-alloc_cycle)]++;
  }
  else {
    non_mem_lat_map[(complete_cycle-alloc_cycle)]++;
  }
  //if(delta == 3) {
  //std::cout << "curr = " << std::hex << pc << std::dec << " : " << getAsmString(get_insn(pc, s), pc) << "\n";
  //std::cout << "last = " << std::hex << last_retire_pc << std::dec << " : " << getAsmString(get_insn(last_retire_pc, s), last_retire_pc) << "\n";
  //}
  //std::cout << "delta = " << delta << "\n";
  retire_map[delta]++;
  
  last_retire_cycle = retire_cycle;
  last_retire_pc = pc;
  
  if(missed_l1d) {
    //std::cout << "pc = " << std::hex << pc << " missed cache " << std::dec
    //<< " : " << getAsmString(get_insn(pc, s), pc)
    //<< "\n";
    ++l1d_misses;
  }
  l1d_insns += is_mem;
  
  if((pl != nullptr) and (record_insns_retired >= pipestart) and (record_insns_retired < pipeend)) {
    static const std::list<std::pair<uint64_t, char>> no_events;
    const int k = pt::cur;
    std::string uop = "?";
    bool mc = false, last = true;
    if(k >= 0) {
      mc = pt::mc[k];
      last = g_m68k ? pt::iend[k] : pt::eoi[k];
      if(pt::raw[k] != 0) {
	uop = g_m68k ? fe68k::uop_text(pt::raw[k]) : uisa_iss::disasm(pt::raw[k]);
      }
      /* a writeback store is two core uops of one field uop (uisa_uop uop,
       * uop_wb): the second is the register update */
      static uint32_t prev_raw = 0;
      static bool prev_eoi = true;
      if(g_m68k and not prev_eoi and pt::raw[k] != 0 and pt::raw[k] == prev_raw) {
	uop = fe68k::uop_wb_text(pt::raw[k]);
      }
      prev_raw = pt::raw[k];
      prev_eoi = pt::eoi[k];
    }
    /* a millicode uop's pc is a millicode address: no 68k disassembly */
    const std::string dis = mc ? std::string("") : g_m68k ? m68k_dis(static_cast<uint32_t>(pc)) : getAsmString(insn_at(pc, s), pc);
    pl->append(record_insns_retired, dis, pc, fetch_cycle,
	       alloc_cycle, complete_cycle, retire_cycle, faulted, (k >= 0) ? pt::ev[k] : no_events, uop, mc,
	       last);
  }
  pt::cur = -1;
  ++record_insns_retired;
}


/* the memory port presents a 16B line and a 16-bit byte mask; s->mem holds the
 * big-endian image, the port carries host-order words of it (as r9999 did) */
static uint32_t perform_word_load(state_t *s, uint32_t addr, uint16_t m) {
  uint32_t d = 0;
  uint32_t k = addr & 15;
  for(int j = 0; j < 4; j++) {
    if(((m >> k) & 1)) {
      uint32_t by = s->mem.get<uint8_t>(addr + j);
      d |= (by << (j*8));
    }
    k++;
  }
  return d;
}

static void perform_word_store(state_t *s, uint32_t addr, uint16_t m, uint32_t d) {
  uint32_t k = addr & 15;
  for(int j = 0; j < 4; j++) {
    if(((m >> k) & 1)) {
      s->mem.set<uint8_t>(addr + j, (d >> (8*j)) & 0xff);
    }
    k++;
  }
}

static inline void clock_tb(Vcore_l1d_l1i *tb) {
  tb->clk = 1;
  tb->eval();
  tb->clk = 0;
  tb->eval();
}

static void dump_regs(const state_t *st) {
  for(uint32_t i = 0; i < N_ARCH_REGS; i += 8) {
    std::cout << "r[" << std::dec << i << "]" << std::hex;
    for(uint32_t j = i; (j < (i + 8)) && (j < N_ARCH_REGS); j++) {
      std::cout << " " << st->r[j];
    }
    std::cout << std::dec << "\n";
  }
}

/* (as in ss10sim main.cc) --scsi-disk / --scsi-cdrom: "[ID:]image" targets on the ESP's bus; without an
 * ID the next free one from first_id up (the initiator, the ESP, is ID 7) */
static bool attach_scsi(sun4m_t *m, const std::vector<std::string> &specs, scsi_dev_t::type_t t,
			uint32_t first_id) {
  uint32_t next = first_id;
  for(const std::string &spec : specs) {
    uint32_t id;
    std::string path = spec;
    const size_t colon = spec.find(':');
    if(colon == 1 and spec[0] >= '0' and spec[0] <= '6') {
      id = spec[0] - '0';
      path = spec.substr(2);
    }
    else {
      while(next < 7 and m->scsi[next] != nullptr) {
	next++;
      }
      id = next;
    }
    if(id >= 7 or m->scsi[id] != nullptr) {
      fprintf(stderr, "scsi: no free target ID for '%s'\n", spec.c_str());
      return false;
    }
    scsi_dev_t *d = new scsi_dev_t(t, path);
    if(not d->ok()) {
      delete d;
      return false;
    }
    m->scsi[id] = d;
    fprintf(stderr, "scsi: target %u: %s\n", id, path.c_str());
  }
  return true;
}

// Verilator 5's runtime references the legacy time hook; time is kept in the
// VerilatedContext (timeInc below), so this is only a link-time stub
double sc_time_stamp() { return 0; }

/* --fb-every (q800): the screen as the core drew it, as a PPM: the visible
 * frame from the RTL's memory image (sm0) at the board's VRAM, coloured by
 * the video controller's colour table (the board's: the core's device writes
 * set it).  geom: depth (1, 2, 4 or 8 bits per pixel), the row stride and
 * the frame's offset in VRAM (bytes), width and height.  A frame identical
 * to the last one written (pixels and colours) is skipped.  (Lines the core
 * holds dirty in its caches are not in sm0 yet: a frame can lag them.) */
struct fb_geom_t {
  uint32_t depth = 8, stride = 1152, offset = 0x80, w = 1152, h = 870;
};
static uint64_t g_fb_last_hash = 0;
static uint64_t g_fb_frames = 0, g_fb_skipped = 0;
static void fb_dump(const sparse_mem *sm, const fb_geom_t &g, const std::string &dir, uint64_t cycle, uint64_t icnt) {
  const uint8_t *vram = sm->mem + m68k_board::VRAM_BASE;
  const uint8_t *lut = g_m68k_board->clut();
  const uint32_t mask = (1u << g.depth) - 1;
  std::vector<uint8_t> rgb(3ull * g.w * g.h);
  uint64_t hash = 1469598103934665603ull;
  for(uint32_t y = 0; y < g.h; y++) {
    const uint64_t row = static_cast<uint64_t>(g.offset) + static_cast<uint64_t>(y) * g.stride;
    for(uint32_t x = 0; x < g.w; x++) {
      const uint64_t bit = static_cast<uint64_t>(x) * g.depth;
      const uint64_t a = row + bit / 8;
      const uint8_t byte = (a < m68k_board::VRAM_SIZE) ? vram[a] : 0;
      uint32_t idx = (byte >> (8 - g.depth - bit % 8)) & mask;
      if(g.depth < 8) {
	idx *= 255 / mask;   /* (as tools/macshot.py) */
      }
      uint8_t *d = &rgb[3ull * (static_cast<uint64_t>(y) * g.w + x)];
      for(int c = 0; c < 3; c++) {
	d[c] = lut ? lut[3 * idx + c] : static_cast<uint8_t>(idx);
	hash = (hash ^ d[c]) * 1099511628211ull;
      }
    }
  }
  if(g_fb_frames + g_fb_skipped != 0 and hash == g_fb_last_hash) {
    ++g_fb_skipped;
    return;
  }
  g_fb_last_hash = hash;
  char name[64];
  snprintf(name, sizeof name, "/fb_%012llu_%012llu.ppm", static_cast<unsigned long long>(cycle),
	   static_cast<unsigned long long>(icnt));
  FILE *f = fopen((dir + name).c_str(), "wb");
  if(f == nullptr) {
    std::cerr << "fb: can't write " << dir << name << "\n";
    return;
  }
  fprintf(f, "P6\n%u %u\n255\n", g.w, g.h);
  fwrite(rgb.data(), 1, rgb.size(), f);
  fclose(f);
  ++g_fb_frames;
}

int main(int argc, char **argv) {
  namespace po = boost::program_options;
  bool enable_checker = true, user = false;
  std::string pipelog, sparc_binary;
  std::string log_name = "log.txt";
  std::string pushout_name = "pushout.txt";
  std::string branch_name = "branch_info.txt";
  uint64_t heartbeat = 1UL<<36, start_trace_at = ~0UL;
  uint64_t max_cycle = 0, max_icnt = 0, mem_lat = 2;
  /* --warmup: retire this many instructions before measuring.  A checkpoint resumes
   * with every cache, TLB and predictor cold; the stats file (-l) then covers only
   * the --maxicnt instructions after the warm-up (the RTL's own counters printed at
   * the end still cover the whole run). */
  uint64_t warmup = 0;
  struct {
    uint64_t cycle = 0, insns = 0, mispredicts = 0, l1d_hits = 0, l1d_acc = 0;
    uint64_t l2_hits = 0, l2_acc = 0, loads = 0, stores = 0;
  } w0;
  /* MBus mode, data cache enabled (DE), MMU-off accesses cacheable (AC): an elf
   * runs cached, as the RTL caches only with DE (and AC with the MMU off) */
  std::string mmu_ctrl = "0x8900", mmu_ctpr = "0", mmu_ctx = "0";
  /* the uisa CACR at reset: both caches enabled (DE, IE), so guest-space data
   * runs cached as it did before guest accesses took CACR.DE (exec.sv w_g_*) */
  std::string cacr = "0x80008000";
  std::string ckpt_file, tcx_rom;
  std::vector<std::string> scsi_disks, scsi_cdroms;
  bool cg14 = false;
  bool no_kbd = false;
  std::map<uint32_t, uint64_t> pushout_histo;
  /* --crack: decode_uisa.sv's test-only cracking (uop.vh CRACK_*), so faults
   * land on uops that are not their instruction's first; --xflush-every: an
   * external page writeback-invalidate (the core's ext_flush_req, an
   * interrupt-like decode-time replacement of an instruction) every N cycles */
  uint32_t crack_mode = 0;
  /* --crack-pre / --crack-post: test-only long flows (fe_uisa.sv, uop.vh
   * CRACK_PRE_LO): pads before / after an ALU op's or a guest load's uop */
  uint32_t crack_pre = 0, crack_post = 0;
  /* the millicode switch latency (fe68k.cc g_mc_start / g_mc_taken) */
  int mc_start_lat = 1, mc_taken_lat = 1;
  /* S7 (docs/FE68K.md): base-update folding (uop.vh bdst), on in m68k mode
   * unless --no-fold, off in uisa mode unless --fold-uisa */
  /* (default on: the RTL folds only with +define+ENABLE_FOLD, machine.vh;
   * fe.sv stops on a folded uop the RTL cannot take) */
  bool no_fold = true, fold_uisa = false, no_pla_hand = false, pla_only = false;
  uint64_t xflush_every = 0;
  /* --m68k, S6: the test interrupt source (autovectored) */
  uint64_t m68k_irq_every = 0;
  uint64_t fb_every = 0;
  std::string fb_dir = ".", fb_geom_s;
  fb_geom_t fb_geom;
  uint32_t m68k_irq_level_opt = 0;
  std::string xflush_page = "0";
  /* B1: --q800, the Quadra 800 board with q800sim's direct Linux boot */
  bool q800 = false, q800_buserr_log = false, cacr_given = false;
  std::string q8_console_script, q8_console_out;
  std::string q8_restore, q8_rom;
  std::vector<std::string> q8_scsi_disks;
  std::string q8_kernel, q8_initrd, q8_append;
  uint32_t q8_ram_mb = 128, q8_rtc = 0xd8000000u;
  std::map<uint64_t, double> tip_map;          /* full per-cycle attribution (TIP, ported from rv64core) */
  /* the m68k CPI breakdown: cycles by (pc, mc) and by 68k instruction (a
   * routine's cycles charged to the 68k pc that entered it: the last retired
   * non-millicode uop's), routine entries by entry pc, categories, uops */
  std::map<uint64_t, double> cpi_tip;
  std::map<uint32_t, double> cpi_tip68k;
  std::map<uint32_t, std::array<double, CPI_N>> cpi_cat68k;
  std::map<uint32_t, uint64_t> cpi_mcent;
  double cpi_cat[2][CPI_N] = {};
  uint64_t cpi_uops[2] = {0, 0};
  uint32_t cpi_gpc = 0;
  bool cpi_last_mc = false;
  uint64_t cpi_last_key = 0;
  /* the head's status and pc a cycle ago: retire_valid / retire_pc are core.sv
   * flops, a cycle behind the combinational head status */
  uint32_t cpi_prev_hs = 1;
  uint32_t cpi_prev_head_pc = 0;
  int64_t mem_reply_cycle = -1L;
  uint64_t rsto_len = 0, rsto_n = 0, rsto_short = 0, rsto_min = 0, rsto_max = 0;
  try {
    po::options_description desc("Options");
    desc.add_options()
      ("help", "Print help messages")
      ("checker,c", po::value<bool>(&enable_checker)->default_value(true), "use checker")
      ("file,f", po::value<std::string>(&sparc_binary), "uisa program image (the text format at the top of top.cc)")
      ("heartbeat,h", po::value<uint64_t>(&heartbeat)->default_value(1<<24), "heartbeat for stats")
      ("log,l", po::value<std::string>(&log_name), "stats log filename")
      ("pushout", po::value<std::string>(&pushout_name), "pushout log filename")
      ("branch", po::value<std::string>(&branch_name), "branch log filename")
      ("memlat,m", po::value<uint64_t>(&mem_lat)->default_value(4), "memory latency")
      ("pipelog,p", po::value<std::string>(&pipelog), "log for pipeline tracing")
      ("pipestart", po::value<uint64_t>(&pipestart)->default_value(0), "when to start logging")
      ("pipeend", po::value<uint64_t>(&pipeend)->default_value(~0UL), "when to stop logging")
      ("topdown", po::value<bool>(&topdown::enabled)->default_value(false), "top-down slot accounting over the pipestart..pipeend window (build with +define+TOPDOWN)")
      ("maxcycle", po::value<uint64_t>(&max_cycle)->default_value(1UL<<34), "maximum cycles")
      ("maxicnt", po::value<uint64_t>(&max_icnt)->default_value(1UL<<50), "maximum icnt (after --warmup)")
      ("warmup", po::value<uint64_t>(&warmup)->default_value(0), "instructions retired before the stats (-l) start counting")
      ("trace,t", po::value<bool>(&globals::trace_retirement)->default_value(false), "trace retired instruction stream")
      ("mmu-ctrl", po::value<std::string>(&mmu_ctrl), "SRMMU control register at reset (sim: until ASI 0x4 is plumbed)")
      ("mmu-ctpr", po::value<std::string>(&mmu_ctpr), "SRMMU context table pointer at reset")
      ("mmu-ctx", po::value<std::string>(&mmu_ctx), "SRMMU context at reset")
      ("cacr", po::value<std::string>(&cacr), "uisa CACR at reset (DE bit 31: guest-space data cache enable)")
      ("starttrace,s", po::value<uint64_t>(&start_trace_at)->default_value(~0UL), "start tracing retired instructions")
      ("crack-pre", po::value<uint32_t>(&crack_pre)->default_value(0), "test-only long flows: pads before the uop of each plain ALU op / guest load (fe_uisa.sv)")
      ("crack-post", po::value<uint32_t>(&crack_post)->default_value(0), "test-only long flows: pads after it (pre + post <= 15)")
      ("pla-only", po::value<bool>(&pla_only)->default_value(false), "--m68k: PLA-only mode (dec68k.sv): no slow path; the run stops (M68K PLA-ONLY STOP) at the first instruction off the fast path (--pla-only 1)")
      ("no-pla-hand", po::value<bool>(&no_pla_hand)->default_value(false), "--m68k: hand every instruction to the uop sequencer as uops (no PLA records: the RTL PLA slice off; --no-pla-hand 1)")
      ("no-fold", po::value<bool>(&no_fold)->default_value(true), "--m68k: no base-update folding (S7): writeback stores and (An)+ / -(An) updates as separate addi uops (takes a value, as uisa_tests/run_tests.py --args wants: --no-fold 1)")
      ("fold-uisa", po::value<bool>(&fold_uisa)->default_value(false), "uisa mode: fold writeback stores (st.N.pre / .post) into one uop with a base update (S7; --fold-uisa 1)")
      ("mc-start", po::value<int>(&mc_start_lat)->default_value(1), "millicode switch: cycles after a ROM start reaches decoder 0's head before the routine's first word decodes (-1: the old timing, no head wait)")
      ("mc-taken", po::value<int>(&mc_taken_lat)->default_value(1), "millicode switch: cycles a taken branch, call or return inside a routine waits for its target word")
      ("crack", po::value<uint32_t>(&crack_mode)->default_value(0), "test-only uop cracking bits (uop.vh CRACK_*: 1 wb store in 3, 2 loads, 4 stores, 8 ALU ops, 16 cas with a read ahead (not exact), 32 cas as the PLA's serialized cas flow)")
      ("xflush-every", po::value<uint64_t>(&xflush_every)->default_value(0), "inject an external page writeback-invalidate every N cycles (0: never)")
      ("xflush-page", po::value<std::string>(&xflush_page), "the physical address of the page --xflush-every flushes")
      ("walk-um", po::value<bool>(&g_walk_um)->default_value(false), "test-only (W3): a walked probe sets U / M as an access's table walk would, in the RTL and the checker (--walk-um 1)")
      ("m68k", po::bool_switch(&g_m68k), "run 68k code: the C++ 68k front end (fe.sv) feeds the core, q800sim's 68040 checks it")
      ("irq-every", po::value<uint64_t>(&m68k_irq_every)->default_value(0), "--m68k: raise an autovectored interrupt request once N 68k instructions have retired since the last was acknowledged (held until the core acknowledges it; 0: never)")
      ("irq-level", po::value<uint32_t>(&m68k_irq_level_opt)->default_value(4), "--m68k: the level of --irq-every's requests (1-7; 0: a different level 1-6 each time)")
      ("q800", po::bool_switch(&q800), "--m68k: the Quadra 800 board (q800sim's q800_t, m68k_board.hh): RAM and VRAM in the memory image, every other address a device access; boots --kernel (no -f)")
      ("kernel", po::value<std::string>(&q8_kernel), "--q800: a 68k ELF, loaded as q800sim's direct Linux boot (load_linux: bootinfo records past it, the reset PC at RAM 4)")
      ("initrd", po::value<std::string>(&q8_initrd), "--q800: an initial ramdisk (at the top of RAM)")
      ("append", po::value<std::string>(&q8_append), "--q800: the kernel command line (the bootinfo's BI_COMMAND_LINE)")
      ("ram", po::value<uint32_t>(&q8_ram_mb)->default_value(128), "--q800: RAM in MB")
      ("rtc", po::value<uint32_t>(&q8_rtc)->default_value(0xd8000000u), "--q800: the RTC's seconds since 1904 (q800sim: --rtc; fixed by default, for repeatable runs)")
      ("q800-buserr-log", po::bool_switch(&q800_buserr_log), "--q800: q800sim's bus-error log on stderr")
      ("q800-rom", po::value<std::string>(&q8_rom), "--q800, test-only: FILE (at most 1 MiB) as the board's ROM, at 0x40800000 and its 0x40000000 alias, with the direct boot (no reset vectors from it)")
      ("q800-restore", po::value<std::string>(&q8_restore), "--m68k (B8): start the Quadra 800 board, the reference and the core from a q800sim checkpoint (its --checkpoint-at; same --ram; implies --q800, no --kernel)")
      ("scsi-disk", po::value<std::vector<std::string>>(&q8_scsi_disks), "--q800: ID:FILE, a disk image at SCSI ID (q800sim's --scsi-disk; with --q800-restore an APFS clone of the checkpoint's F.scsiN: writes go straight to it)")
      ("console-script", po::value<std::string>(&q8_console_script), "--q800 (B3): drive the console as q800sim's --console-script does (expect / send / wait / on TEXT => KEYS / ondelay / quit), keyed on the reference's instruction count")
      ("fb-every", po::value<uint64_t>(&fb_every)->default_value(0), "--q800: every N cycles, write the screen (the core's VRAM, the board's colour table) to --fb-dir as fb_CYCLE_INSNS.ppm, when it changed (0: never); and at the end")
      ("fb-dir", po::value<std::string>(&fb_dir), "--q800: --fb-every's directory (default .)")
      ("fb-geom", po::value<std::string>(&fb_geom_s), "--q800: --fb-every's frame: DEPTH,STRIDE,OFFSET,WIDTH,HEIGHT (default: with a colour table, Mac OS's 8,1152,0x80,1152,870; else Linux's 8,0x340,0xe00,800,600)")
      ("console-out", po::value<std::string>(&q8_console_out), "--q800 (B3): also write the SCC's console output (channel A) to this file")
      ("dma-slow", po::value<uint32_t>(&g_dma_slow)->default_value(0), "--q800, test-only (B7): offer each DMA line's snoop N cycles late")
      ("stop-delay", po::value<uint32_t>(&g_stop_delay)->default_value(0), "--q800, test-only (B5): the level an idle warp finds reaches the pins N cycles late (the core waits in STOPPED)")
      ("dma-skip", po::value<uint64_t>(&g_dma_skip)->default_value(0), "--q800, test-only (B7): the Nth DMA line written into the RTL's memory with no snoop of its caches (the checker must catch the stale copy)")
      ("replay-skip", po::value<uint64_t>(&g_m68k_replay_skip)->default_value(0), "--q800, test-only (B2): the reference never sees the RTL's Nth device read (the checker must catch it)")
      ;
    po::variables_map vm;
    po::store(po::parse_command_line(argc, argv, desc), vm);
    po::notify(vm);
    cacr_given = vm.count("cacr") != 0 and not vm["cacr"].defaulted();
    if(q800 and not g_m68k) {
      std::cerr << "--q800 needs --m68k\n";
      return -1;
    }
    if(not q8_restore.empty()) {
      q800 = true;
    }
    if(fb_every != 0 and not q800) {
      std::cerr << "--fb-every needs --q800\n";
      return -1;
    }
    if(q800 and m68k_irq_every != 0) {
      std::cerr << "--q800: the board's interrupt glue drives the IPL (no --irq-every)\n";
      return -1;
    }
    if(q800 and q8_kernel.empty() == q8_restore.empty()) {
      std::cerr << "--q800 needs exactly one of --kernel and --q800-restore\n";
      return -1;
    }
    if(vm.count("help") or (sparc_binary.empty() and not q800)) {
      std::cout << desc << "\n";
      return -1;
    }
  }
  catch(po::error &e) {
    std::cerr <<"command-line error : " << e.what() << "\n";
    return -1;
  }

  std::map<uint32_t, uint64_t> mispredicts;
  uint64_t inflight[32] = {0};
  uint32_t max_inflight = 0;

  const std::unique_ptr<VerilatedContext> contextp{new VerilatedContext};
  contextp->commandArgs(argc, argv);

  sparse_mem *sm0 = new sparse_mem();
  sparse_mem *sm1 = new sparse_mem();
  s = new state_t(*sm0);
  ss = new state_t(*sm1);
  ss->user_emu = user;
  initState(s);
  initState(ss);
#ifdef STORE_CHECK
  g_store_check = enable_checker;
#endif
  (void)cg14; (void)no_kbd; (void)ckpt_file; (void)tcx_rom; (void)scsi_disks; (void)scsi_cdroms;
  initCapstone();
  uint32_t entry = 0;
  if(q800) {
    /* B1: q800sim's direct boot into the board's RAM, copied into both
     * images (its nonzero pages); the core and the reference start at the
     * reset PC with every register 0 (the reset SP, RAM 0, is 0 as well) */
    g_m68k_board = new m68k_board(q8_ram_mb, q8_rtc);
    if(g_m68k_board->clut() == nullptr) {
      fb_geom = fb_geom_t{8, 0x340, 0xe00, 800, 600};   /* (q800.hh FB_*: the direct Linux boot's frame) */
    }
    if(not fb_geom_s.empty()) {
      unsigned long v[5];
      char *e = const_cast<char *>(fb_geom_s.c_str());
      int k = 0;
      for(; k < 5; k++) {
	v[k] = strtoul(e, &e, 0);
	if(k < 4 and *e++ != ',') {
	  break;
	}
      }
      if(k != 5 or *e != 0 or not (v[0] == 1 or v[0] == 2 or v[0] == 4 or v[0] == 8) or v[3] == 0 or v[4] == 0) {
	std::cerr << "--fb-geom: DEPTH,STRIDE,OFFSET,WIDTH,HEIGHT (depth 1, 2, 4 or 8)\n";
	return -1;
      }
      fb_geom = fb_geom_t{static_cast<uint32_t>(v[0]), static_cast<uint32_t>(v[1]), static_cast<uint32_t>(v[2]),
			  static_cast<uint32_t>(v[3]), static_cast<uint32_t>(v[4])};
    }
    g_m68k_board->set_trace_unmapped(q800_buserr_log);
    /* the disks first: q800sim's checkpoint holds the ESP's per-device state
     * (sense, unit attention, block sizes) for each attached device, inside
     * its record, so a restore with none attached reads the rest of the
     * board from the wrong bytes (q800sim's main attaches, then restores) */
    for(const std::string &spec : q8_scsi_disks) {
      const size_t colon = spec.find(':');
      const int id = (colon == std::string::npos) ? -1 : atoi(spec.substr(0, colon).c_str());
      if(id < 0 or not g_m68k_board->attach_scsi(id, false, spec.substr(colon + 1))) {
	std::cerr << "can't attach SCSI disk " << spec << "\n";
	return -1;
      }
    }
    if(not q8_restore.empty()) {
      /* B8: the checkpoint into the board (its stand-in CPU takes the CPU
       * state; the reference gets it below) */
      if(not g_m68k_board->restore(q8_restore)) {
	return -1;
      }
    }
    else if(not g_m68k_board->load_linux(q8_kernel, q8_initrd, q8_append)) {
      return -1;
    }
    /* the board's RAM (and with a checkpoint its VRAM), nonzero pages, into
     * both images */
    auto copy_in = [&](const uint8_t *src, uint32_t base, uint32_t size) {
      uint64_t n = 0;
      for(uint32_t off = 0; off < size; off += sparse_mem::pgsize) {
	bool nz = false;
	for(uint32_t i = 0; i < sparse_mem::pgsize and not nz; i++) {
	  nz = src[off + i] != 0;
	}
	if(nz) {
	  memcpy(sm0->mem + base + off, src + off, sparse_mem::pgsize);
	  memcpy(sm1->mem + base + off, src + off, sparse_mem::pgsize);
	  ++n;
	}
      }
      return n;
    };
    if(not q8_rom.empty()) {
      std::ifstream rf(q8_rom, std::ios::binary);
      const std::vector<uint8_t> img((std::istreambuf_iterator<char>(rf)), std::istreambuf_iterator<char>());
      if(not rf.good() and not rf.eof()) {
	std::cerr << "can't read ROM image " << q8_rom << "\n";
	return -1;
      }
      if(not g_m68k_board->set_rom(img)) {
	std::cerr << "ROM image " << q8_rom << ": empty or larger than 1 MiB\n";
	return -1;
      }
    }
    uint64_t pages = copy_in(g_m68k_board->ram(), 0, g_m68k_board->ram_size());
    if(not q8_restore.empty()) {
      pages += copy_in(g_m68k_board->vram(), m68k_board::VRAM_BASE, m68k_board::VRAM_SIZE);
    }
    /* the ROM (a checkpoint's, or --q800-rom's) at its address and its alias:
     * cacheable, read-only memory to the core (m68k_board::is_rom) */
    {
      const std::vector<uint8_t> &rom = g_m68k_board->rom();
      std::vector<uint8_t> padded(m68k_board::ROM_SIZE, 0);
      std::copy(rom.begin(), rom.end(), padded.begin());
      if(not rom.empty()) {
	pages += copy_in(padded.data(), m68k_board::ROM_BASE, m68k_board::ROM_SIZE);
	pages += copy_in(padded.data(), m68k_board::ROM_ALIAS, m68k_board::ROM_SIZE);
      }
    }
    entry = g_m68k_board->reset_pc();
    if(not q8_restore.empty()) {
      /* (the pc and the registers come from the checkpoint, below) */
    }
    else if(g_m68k_board->reset_sp() != 0) {
      /* q800sim's reset: a7 from RAM 0 (here the kernel's first longword) */
      g_m68k_preload_on = true;
      g_m68k_preload[47] = g_m68k_board->reset_sp();
      g_rtl_r[47] = g_m68k_board->reset_sp();
    }
    std::cout << "M68K Q800: " << q8_ram_mb << " MB RAM, " << pages << " pages loaded, entry " << std::hex << entry
	      << std::dec << "\n";
  }
  else if(not load_uisa_image(sparc_binary, *sm0, *sm1, entry)) {
    return -1;
  }
  s->pc = ss->pc = entry;
  if(g_m68k) {
#ifdef FE_RTL_ONLY
    std::cout << "M68K FE RTL-ONLY: the front end's RTL decides everything; the C++ model is not ticked\n";
#endif
    g_ref_bus.m = sm1;
    if(g_m68k_board != nullptr) {
      g_ref_bus.board = true;
    }
    else if(g_board == nullptr) {
      g_ref_bus.dev = &g_ref_dev;
    }
    g_ref = new m68k_ref(&g_ref_bus, entry);
    if(g_m68k_board != nullptr and not q8_restore.empty()) {
      /* B8: the checkpoint's CPU into the reference; its instruction count
       * continues (the board's clock).  The core starts at its pc with its
       * registers (the checkpoint seeding path: rf4r2w loadprf), CCR
       * (exec.sv's reset icc / X versions), SR system byte (the front end's
       * reset sequence writes gsr) and control registers (CSR preload,
       * below) */
      g_m68k_board->copy_cpu_to(g_ref);
      /* B5: a checkpoint taken during STOP: the core starts stopped at its
       * pc and the board warps first (q800sim's next loop iteration) */
      fe68k::set_reset_stopped(g_ref->stopped());
      entry = g_ref->pc();
      s->pc = ss->pc = entry;
      g_m68k_preload_on = true;
      for(int i = 0; i < 16; i++) {
	g_m68k_preload[32 + i] = (i < 8) ? g_ref->d(i) : g_ref->a(i - 8);
	g_rtl_r[32 + i] = g_m68k_preload[32 + i];
      }
      g_m68k_preload[49] = g_ref->sr() & 0xff00u;
      g_rtl_r[49] = g_m68k_preload[49];
      g_m68k_preload_ccr = g_ref->sr() & 0x1fu;
      g_rtl_icc_prf[0] = g_m68k_preload_ccr & 15;
      g_rtl_x_prf[0] = (g_m68k_preload_ccr >> 4) & 1;
      fe68k::set_reset_sr(g_ref->sr() & 0xff00u);
      std::cout << "M68K Q800: restored " << q8_restore << " at instruction " << g_ref->icnt() << ", pc " << std::hex
		<< entry << " sr " << g_ref->sr() << " tc " << g_ref->ctl(4) << " cacr " << g_ref->ctl(3) << std::dec
		<< "\n";
    }
    if(g_m68k_board != nullptr) {
      g_m68k_board->set_cpu(g_ref);
      if(q8_restore.empty()) {
	g_ref->set_a(7, g_m68k_board->reset_sp());
      }
      /* B3: the console */
      if(not q8_console_script.empty() and not g_m68k_con.load(q8_console_script)) {
	return -1;
      }
      if(not q8_console_out.empty()) {
	g_m68k_con.out = fopen(q8_console_out.c_str(), "wb");
	if(g_m68k_con.out == nullptr) {
	  perror(q8_console_out.c_str());
	  return -1;
	}
      }
      g_m68k_board->set_on_tx([](uint8_t ch) { g_m68k_con.tx(ch); });
      g_m68k_board->set_dma(m68k_sonic_dma);   /* B7 */
      m68k_board_after_step();   /* (q800sim's poll before its first step; B5: a stopped checkpoint's warp) */
    }
  }
  g_iss = new uisa_iss::machine(*sm1);
  g_iss->pc = entry;
  g_walk_mem = sm1;
  /* (--q800: q800sim's reset CACR, 0 -- the caches off until the kernel
   * enables them -- unless --cacr is given) */
  if(q800 and not cacr_given) {
    cacr = "0";
  }
  g_csr_preload[3] = static_cast<uint32_t>(std::stoul(cacr, nullptr, 0)) & 0x80008000u;
  if(not q8_restore.empty()) {
    /* B8: the checkpoint's control registers (uisa CSRs 0x00-0x0e: VBR SFC
     * DFC CACR TC ITT0 ITT1 DTT0 DTT1 MMUSR URP SRP USP ISP MSP, the
     * reference's ctl() order; the CACR as the uisa CSR keeps it: DE, IE) */
    for(int i = 0; i <= 14; i++) {
      g_csr_preload[i] = g_ref->ctl(i);
    }
    g_csr_preload[3] &= 0x80008000u;
    /* FP1: the FPU (uisa CSRs fpcr fpsr fpiar fpused; the FP registers as
     * doubles through loadfpr, and the checker's PRF mirror) */
    g_csr_preload[0x20] = g_ref->fpcr();
    g_csr_preload[0x21] = g_ref->fpsr();
    g_csr_preload[0x22] = g_ref->fpiar();
    g_csr_preload[0x24] = g_ref->fpu_null() ? 0 : 1;
    for(int k = 0; k < 8; k++) {
      uint16_t se;
      uint64_t m, d = 0;
      g_ref->fp(k, se, m);
      if(not m68k_ext_to_d(se, m, d)) {
	std::cout << "M68K NOT IN SLICE: the checkpoint's FP" << k << " (" << std::hex << se << ":" << m << std::dec
		  << ") is not exactly a double (the core's FP registers hold doubles)\n";
	return 3;
      }
      g_m68k_fp_preload[k] = d;
      g_rtl_fp_prf[2 * k] = d;
    }
  }
  if(g_ref) {
    /* the 68040's CACR as the core's (MOVEC CACR,Rn reads it: S4) */
    g_ref->set_cacr(g_csr_preload[3]);
  }
  for(int i = 0; i < 256; i++) {
    g_iss->csr[i] = g_csr_preload[i];
    g_rtl_csr[i] = g_csr_preload[i];
  }
  g_mmu_preload[0] = std::stoul(mmu_ctrl, nullptr, 0);
  g_mmu_preload[1] = std::stoul(mmu_ctpr, nullptr, 0) & ~3u;
  g_mmu_preload[2] = std::stoul(mmu_ctx, nullptr, 0) & 0xffffu;
  ss->mmu_ctrl = g_mmu_preload[0];
  ss->mmu_ctpr = g_mmu_preload[1];
  ss->mmu_ctx = g_mmu_preload[2];
  /* the stop the core halts on: the fault code of the ROB head in ARCH_FAULT */
  int rtl_stop = -1;
  uint32_t rtl_stop_pc = 0;

  std::unique_ptr<Vcore_l1d_l1i> tb(new Vcore_l1d_l1i);
  uint64_t last_match_pc = 0;
  uint64_t last_retire = 0, last_check = 0;
  uint64_t last_retired_pc = 0;
  uint64_t mismatches = 0, n_stores = 0, n_loads = 0;
  uint64_t n_branches = 0, n_mispredicts = 0, n_checks = 0, n_flush_cycles = 0;
  bool incorrect = false;
  /* RTL and ISS agree, but the program ended on a fault rather than gexit/halt */
  bool clean_fault_stop = false;
  bool program_ended = false;

  //assert reset
  tb->retire_allowed = 1;
  if(crack_pre + crack_post > 15) {
    std::cerr << "--crack-pre + --crack-post must be at most 15\n";
    return -1;
  }
  tb->crack_mode = (crack_mode & 63) | ((crack_pre & 15) << 6) | ((crack_post & 15) << 10) |
    ((fold_uisa ? 1u : 0u) << 14) | ((no_fold ? 1u : 0u) << 15);
  fe68k::set_fold(not no_fold);
  fe68k::set_pla_hand(not no_pla_hand);
  fe68k::set_mc_crack((crack_mode & 6) != 0);
  fe68k::set_mc_lat(mc_start_lat, mc_taken_lat);
  tb->m68k_mode = g_m68k ? 1 : 0;
  tb->pla_only = pla_only ? 1 : 0;
  g_iss->crack = crack_mode & 63;
  g_iss->fold = fold_uisa;
  tb->ext_flush_req = 0;
  tb->ext_flush_whole = 0;
  tb->ext_flush_drop = 0;
  tb->ext_flush_ppn = static_cast<uint32_t>(std::stoul(xflush_page, nullptr, 0) >> 12);
  bool xflush_busy = false;
  uint64_t xflush_done_steps = 0;   /* m68k: the instruction count xflush_streak counts from */
  int xflush_streak = 0;            /* flushes completed with no instruction ending */
  const int XFLUSH_STREAK = 3;
  uint64_t n_xflush = 0;
  /* a register write retired by a uop that is not its instruction's last, with
   * that instruction's last uop not yet retired (the ICQ never allows a stop
   * there) */
  bool partial_insn = false;
  tb->mem_rsp_bad = 0;
  /* a checkpoint resume seeds the register file one entry per bank per reset
   * cycle (rf4r2w.sv): hold reset past its depth */
  /* >= 128 cycles: exec.sv seeds its backing RF of the window registers one
   * entry per reset cycle (and rf4r2w a checkpoint's PRF, HALF per bank) */
  const uint64_t reset_cycles = (g_ckpt_state or g_m68k_preload_on) ? 2 * (1u << 10) : 256;
  for(globals::cycle = 0; (globals::cycle < reset_cycles) && !Verilated::gotFinish(); ++globals::cycle) {
    contextp->timeInc(1);
    tb->mem_rsp_valid = 0;
    tb->reset = 1;
    clock_tb(tb.get());
    ++globals::cycle;
  }
  tb->resume_pc = s->pc;
  contextp->timeInc(1);
  tb->reset = 0;
  clock_tb(tb.get());
  while(!tb->ready_for_resume) {
    ++globals::cycle;
    clock_tb(tb.get());
  }
  ++globals::cycle;
  tb->resume = 1;
  clock_tb(tb.get());
  ++globals::cycle;
  tb->resume = 0;
  clock_tb(tb.get());

  if(not(pipelog.empty())) {
    pl = new pipeline_logger(pipelog);
  }

  ++globals::cycle;
  tb->resume = 1;
  tb->resume_pc = s->pc;
  clock_tb(tb.get());
  ++globals::cycle;
  tb->resume = 0;
  clock_tb(tb.get());
  //done with initialize
  globals::cycle = 0;

  tb->single_step = 0;
  tb->step = 0;
  double t0 = timestamp();
  bool irq_pending = false;
  uint32_t irq_pc = 0, irq_level = 0;
  uint32_t m68k_irq_pending = 0;
  int m68k_board_ipl_last = 0;
  uint64_t m68k_irq_dropped = 0;   /* B4: taken with the board's level below it by then */
  uint32_t m68k_ipl_seen = 0;   /* B4: the levels the board presented since the last acknowledge */
  /* (level 7 is not masked: the first waits for the program to set its vector
   * table up) */
  uint64_t m68k_irq_next = (m68k_irq_level_opt == 7) ? 100 : 0;
  uint64_t m68k_irq_raised = 0, m68k_irq_acked = 0, m68k_irq_taken = 0;
  while(!Verilated::gotFinish() && (globals::cycle < max_cycle) && (insns_retired < (max_icnt + warmup))) {
    if(fb_every != 0 and globals::cycle % fb_every == 0) {
      fb_dump(sm0, fb_geom, fb_dir, globals::cycle, g_ref ? g_ref->icnt() : 0);
    }
    if(g_board) {
      /* an APC halt (sun4m.cc) holds retirement; time skips to the next timer
       * event until an interrupt is requested (ss10sim's rule) */
      if(g_board->cpu_halted) {
	if(ss->et and ss->irl != 0) {
	  g_board->cpu_halted = false;
	}
	else if(not g_board->warp_to_next_event(ss)) {
	  std::cout << "FAIL: the CPU halted with no timer event to wake it\n";
	  incorrect = true;
	  break;
	}
      }
      tb->retire_allowed = g_board->cpu_halted ? 0 : 1;
    }
    contextp->timeInc(1);
    snoop_drive(tb.get());
    tb->ext_flush_req = 0;
    /* --m68k, S6: the interrupt source.  Once --irq-every 68k instructions
     * have retired since the last request was acknowledged (or since the
     * start) it raises one (the IPL pins, held); the core's acknowledge (the
     * front end's, once the interrupt routine retired) drops it.  (Counted
     * in instructions from the acknowledge: a source that interrupts faster
     * than the handler and its RTE take starves the program on any CPU; this
     * one lets N instructions through, the handler's two among them.)  The
     * reference takes it where the core did (below: the interrupt routine's
     * gexit) */
    if(g_m68k and m68k_irq_every != 0 and m68k_irq_pending == 0 and m68k_steps_total >= m68k_irq_next) {
      m68k_irq_pending = (m68k_irq_level_opt != 0) ? (m68k_irq_level_opt & 7) : (1 + (m68k_irq_raised % 6));
      ++m68k_irq_raised;
    }
    /* B4: with the board, its interrupt glue (q800_t::irq_level, computed
     * after each reference step: m68k_board_step) drives the IPL pins.  It is
     * a level-sensitive source: the level may drop or change before the core
     * acknowledges, so the checks below accept any level the board presented
     * since the last acknowledge (g_m68k_ipl_seen) */
    if(g_m68k_board != nullptr and g_m68k_idle_wait) {
      m68k_board_idle();
    }
    if(g_m68k_board != nullptr) {
      if(g_m68k_board_ipl != 0 and m68k_board_ipl_last == 0) {
	++m68k_irq_raised;
      }
      m68k_board_ipl_last = g_m68k_board_ipl;
      m68k_irq_pending = static_cast<uint32_t>(g_m68k_board_ipl);
      m68k_ipl_seen |= 1u << (g_m68k_board_ipl & 7);
    }
    /* B7: no level while the board's DMA writes are still landing */
    tb->m68k_ipl = (g_m68k_board != nullptr and not g_dma_lines.empty()) ? 0 : m68k_irq_pending;
    if(g_stop_delay_left != 0) {
      --g_stop_delay_left;
      tb->m68k_ipl = 0;
    }
    /* m68k: a flush restarts the 68k instruction it lands in from its first
     * uop (a long flow too: docs/FE68K.md S5).  Flushes on a fixed cycle
     * period can phase-lock with a long flow and restart it forever, so after
     * XFLUSH_STREAK flushes with no instruction ending in between, the next
     * waits for one to end (a stimulus property, as --irq-every counts
     * instructions; the flushes still land inside long flows) */
    if(m68k_steps_total != xflush_done_steps) {
      xflush_done_steps = m68k_steps_total;
      xflush_streak = 0;
    }
    if(xflush_every != 0 and not xflush_busy and globals::cycle != 0 and (globals::cycle % xflush_every) == 0 and
       not(g_m68k and xflush_streak >= XFLUSH_STREAK)) {
      tb->ext_flush_req = 1;
      xflush_busy = true;
      ++n_xflush;
    }
    tb->clk = 1;
    tb->eval();
    snoop_sample(tb.get());
    if(tb->ext_flush_done) {
      xflush_busy = false;
      ++xflush_streak;
    }
    if(tb->m68k_irq_ack and g_m68k_board != nullptr) {
      if(((m68k_ipl_seen >> (tb->m68k_irq_ack_level & 7)) & 1) == 0 or tb->m68k_irq_ack_level == 0) {
	std::cout << "M68K IRQ: acknowledge of level " << static_cast<int>(tb->m68k_irq_ack_level)
		  << ", which the board has not presented since the last acknowledge (levels seen mask "
		  << std::hex << m68k_ipl_seen << std::dec << ")\n";
	incorrect = true;
	break;
      }
      m68k_ipl_seen = 1u << (g_m68k_board_ipl & 7);
      ++m68k_irq_acked;
    }
    else if(tb->m68k_irq_ack) {
      if(tb->m68k_irq_ack_level != m68k_irq_pending) {
	std::cout << "M68K IRQ: acknowledge of level " << static_cast<int>(tb->m68k_irq_ack_level)
		  << " with level " << m68k_irq_pending << " pending\n";
	incorrect = true;
	break;
      }
      m68k_irq_pending = 0;
      ++m68k_irq_acked;
      m68k_irq_next = m68k_steps_total + m68k_irq_every;
    }

    if(tb->retire_reg_valid) {
      g_rtl_r[tb->retire_reg_ptr & 63] = tb->retire_reg_data;
    }
    /* S7: slot 0's folded base update, after its rd (a different register) */
    if(tb->retire_breg_valid) {
      g_rtl_r[tb->retire_breg_ptr & 63] = tb->retire_breg_data;
    }
    /* instruction boundaries: a non-final uop reports a register write with no
     * architectural retirement in its slot (core.sv retire_valid) */
    if(tb->retire_valid) {
      partial_insn = false;
    }
    else if(tb->retire_reg_valid or tb->retire_breg_valid) {
      partial_insn = true;
    }
    if(tb->retire_two_valid) {
      partial_insn = false;
    }
    else if(tb->retire_reg_two_valid or tb->retire_breg_two_valid) {
      partial_insn = true;
    }
    if(tb->core_state == 9) {   /* core.sv ARCH_FAULT */
      rtl_stop = tb->fault_tt;
      rtl_stop_pc = tb->fault_pc;
    }
    if(tb->branch_pc_valid) {
      ++n_branches;
    }
    if(tb->branch_fault) {
      mispredicts[tb->branch_pc]++;
      ++n_mispredicts;
    }
    if(tb->in_flush_mode) {
      ++n_flush_cycles;
    }

    /* TIP: full per-cycle attribution (rv64core top.cc parity). ROB-empty ->
     * blame last-retired (stall is upstream/fetch); nothing retires -> blame the
     * true ROB head (dbg_head_pc); something retires -> split 1.0/total across the
     * retiring ops. sum(tip) == total cycles. */
    if(tb->dbg_head_status & 0x1) {
      tip_map[last_retired_pc] += 1.0;
    }
    else if(!(tb->retire_valid || tb->retire_two_valid)) {
      tip_map[tb->dbg_head_pc] += 1.0;
    }
    else {
      double total = static_cast<double>(tb->retire_valid) + static_cast<double>(tb->retire_two_valid);
      if(tb->retire_valid) {
	tip_map[tb->retire_pc] += 1.0 / total;
      }
      if(tb->retire_two_valid) {
	tip_map[tb->retire_two_pc] += 1.0 / total;
      }
    }
    if(g_m68k) {
      const uint32_t hs = cpi_prev_hs;
      const uint32_t head_pc = cpi_prev_head_pc;
      cpi_prev_hs = tb->dbg_head_status;
      cpi_prev_head_pc = tb->dbg_head_pc;
      const bool rob_empty = hs & 1, head_done = (hs >> 1) & 1, dq_empty = (hs >> 7) & 1, head_mc = (hs >> 8) & 1,
		 head_mem = (hs >> 14) & 1, gser = (hs >> 15) & 1;
      const int st = (hs >> 9) & 31;   /* core.sv state_t */
      auto charge = [&](uint64_t key, double w, int cat) {
	const bool mc = key >> 32;
	const uint32_t pc = static_cast<uint32_t>(key);
	const uint32_t g = mc ? cpi_gpc : pc;
	cpi_tip[key] += w;
	cpi_tip68k[g] += w;
	cpi_cat68k[g][cat] += w;
	cpi_cat[mc ? 1 : 0][cat] += w;
      };
      /* every retiring uop (retire_valid is only instruction ends) */
      const int n = (tb->retire_uop_valid ? 1 : 0) + (tb->retire_uop_two_valid ? 1 : 0);
      if(n != 0) {
	for(int i = 0; i < 2; i++) {
	  if(not (i == 0 ? tb->retire_uop_valid : tb->retire_uop_two_valid)) {
	    continue;
	  }
	  const bool mc = (i == 0) ? tb->retire_mc : tb->retire_two_mc;
	  const uint32_t pc = static_cast<uint32_t>(i == 0 ? tb->retire_pc : tb->retire_two_pc);
	  if(not mc) {
	    cpi_gpc = pc;
	  }
	  else if(not cpi_last_mc) {
	    ++cpi_mcent[pc];
	  }
	  cpi_last_mc = mc;
	  ++cpi_uops[mc ? 1 : 0];
	  cpi_last_key = (static_cast<uint64_t>(mc) << 32) | pc;
	  charge(cpi_last_key, 1.0 / n, CPI_RETIRE);
	}
      }
      else {
	int cat;
	if(st == 6 or st == 8) {   /* ALLOC_FOR_SERIALIZE, WAIT_FOR_SERIALIZE_AND_RESTART */
	  cat = gser ? CPI_SER_B0 : CPI_SER_OP;
	}
	else if(st == 5) {
	  cat = CPI_STOPPED;
	}
	else if(st != 2) {         /* not ACTIVE */
	  cat = CPI_RESTART;
	}
	else if(rob_empty) {
	  cat = dq_empty ? CPI_FE : CPI_ALLOC;
	}
	else if(not head_done) {
	  cat = head_mem ? CPI_HEAD_MEM : CPI_HEAD_EXEC;
	}
	else if((hs >> 16) & 1) {
	  cat = CPI_GATE_OPEN;
	}
	else if((hs >> 17) & 1) {
	  cat = CPI_GATE_MEM;
	}
	else if((hs >> 18) & 1) {
	  cat = CPI_GATE_EXEC;
	}
	else if((hs >> 19) & 1) {
	  cat = CPI_GATE_SD;
	}
	else {
	  cat = CPI_GATE_OTHER;
	}
	const uint64_t key = rob_empty ? cpi_last_key : ((static_cast<uint64_t>(head_mc) << 32) | head_pc);
	charge(key, 1.0, cat);
      }
    }

    /* the m68k architectural compare: d0-d7, a0-a7 (arch registers 32..47),
     * the CCR and the SR's system byte (gsr, arch register 49), the inactive
     * stack pointer and the VBR against the 68040, as of the retirement slot
     * that ended a 68k instruction.  A later slot's writes (the next
     * instruction's first uops, which may retire beside it: core.sv
     * t_retire_two) have not landed yet: m68k_slot1_lands().  CSR writes
     * serialize, so none belongs to a later instruction. */
    auto m68k_compare = [&]() -> bool {
      bool bad = false;
      if((g_rtl_r[49] & 0xffffu) != (g_ref->sr() & 0xff00u)) {
	++mismatches;
	std::cout << "M68K MISMATCH: SR system byte (gsr) does not match : rtl " << std::hex << g_rtl_r[49]
		  << " reference " << (g_ref->sr() & 0xff00u) << " after " << last_match_pc << std::dec << " : "
		  << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	bad = true;
      }
      for(int i = 0; i < 16; i++) {
	const uint32_t want = (i < 8) ? g_ref->d(i) : g_ref->a(i - 8);
	if(g_rtl_r[32 + i] != want) {
	  ++mismatches;
	  std::cout << "M68K MISMATCH: " << ((i < 8) ? "d" : "a") << (i & 7) << " does not match : rtl "
		    << std::hex << g_rtl_r[32 + i] << " reference " << want
		    << " after " << last_match_pc << std::dec << " : "
		    << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	  bad = true;
	}
      }
      /* S6: the inactive stack pointer (the CSR usp in supervisor state, isp
       * in user state: uisa CSRs 0x0c / 0x0d) and the VBR, once the core has
       * written them (their reset values are the reference's: 0) */
      {
	const bool sup = (g_ref->sr() & 0x2000) != 0;
	const int ci = sup ? 0x0c : 0x0d;
	const uint32_t want = g_ref->ctl(sup ? 12 : 13);
	if(g_rtl_csr[ci] != want) {
	  ++mismatches;
	  std::cout << "M68K MISMATCH: " << (sup ? "USP" : "ISP") << " (the inactive stack pointer) does not match : rtl "
		    << std::hex << g_rtl_csr[ci] << " reference " << want << " after " << last_match_pc << std::dec
		    << " : " << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	  bad = true;
	}
	if(g_rtl_csr[0] != g_ref->ctl(0)) {
	  ++mismatches;
	  std::cout << "M68K MISMATCH: VBR does not match : rtl " << std::hex << g_rtl_csr[0] << " reference "
		    << g_ref->ctl(0) << std::dec << "\n";
	  bad = true;
	}
	/* W1: the MMU registers, uisa CSRs 0x04-0x0b (TC ITT0 ITT1 DTT0 DTT1
	 * MMUSR URP SRP: the reference's ctl() order, so the same index);
	 * their reset values are the reference's (0) */
	static const char *const mmu_names[8] = {"TC", "ITT0", "ITT1", "DTT0", "DTT1", "MMUSR", "URP", "SRP"};
	for(int ci = 4; ci <= 11; ci++) {
	  if(g_rtl_csr[ci] != g_ref->ctl(ci)) {
	    ++mismatches;
	    std::cout << "M68K MISMATCH: " << mmu_names[ci - 4] << " does not match : rtl " << std::hex << g_rtl_csr[ci]
		      << " reference " << g_ref->ctl(ci) << " after " << last_match_pc << std::dec << " : "
		      << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	    bad = true;
	  }
	}
      }
      /* FP1: the FPU: FP0-FP7 (the core's doubles as q800sim's 80-bit
       * images), FPCR, FPSR, FPIAR (uisa CSRs 0x20-0x22) and q800sim's
       * fpu_null (CSR 0x24 fpused, inverted) */
      for(int k = 0; k < 8; k++) {
	uint16_t rse, fse;
	uint64_t rm, fm;
	m68k_d_to_ext(rtl_fp_pair(static_cast<uint32_t>(k)), rse, rm);
	g_ref->fp(k, fse, fm);
	if(rse != fse or rm != fm) {
	  ++mismatches;
	  std::cout << "M68K MISMATCH: FP" << k << " does not match : rtl " << std::hex << rse << ":" << rm
		    << " (double " << rtl_fp_pair(static_cast<uint32_t>(k)) << ") reference " << fse << ":" << fm
		    << " after " << last_match_pc << std::dec << " : " << m68k_dis(static_cast<uint32_t>(last_match_pc))
		    << "\n";
	  bad = true;
	}
      }
      {
	static const char *const fpc_names[3] = {"FPCR", "FPSR", "FPIAR"};
	const uint32_t want[3] = {g_ref->fpcr(), g_ref->fpsr(), g_ref->fpiar()};
	for(int ci = 0; ci < 3; ci++) {
	  if(g_rtl_csr[0x20 + ci] != want[ci]) {
	    ++mismatches;
	    std::cout << "M68K MISMATCH: " << fpc_names[ci] << " does not match : rtl " << std::hex << g_rtl_csr[0x20 + ci]
		      << " reference " << want[ci] << " after " << last_match_pc << std::dec << " : "
		      << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	    bad = true;
	  }
	}
	if((g_rtl_csr[0x24] & 1) != (g_ref->fpu_null() ? 0u : 1u)) {
	  ++mismatches;
	  std::cout << "M68K MISMATCH: the FPU's used state (FSAVE frame: CSR fpused) does not match : rtl "
		    << (g_rtl_csr[0x24] & 1) << " reference fpu_null " << g_ref->fpu_null() << " after " << std::hex
		    << last_match_pc << std::dec << " : " << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	  bad = true;
	}
      }
      if(rtl_ccr() != (g_ref->sr() & 0x1fu)) {
	++mismatches;
	std::cout << "M68K MISMATCH: CCR (X N Z V C) does not match : rtl " << std::hex << rtl_ccr()
		  << " reference " << (g_ref->sr() & 0x1fu) << " after " << last_match_pc << std::dec
		  << " : " << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	bad = true;
      }
      if(bad) {
	std::cout << "rtl/ref:" << std::hex;
	for(int i = 0; i < 16; i++) {
	  std::cout << " " << ((i < 8) ? "d" : "a") << (i & 7) << "=" << g_rtl_r[32 + i] << "/"
		    << ((i < 8) ? g_ref->d(i) : g_ref->a(i - 8));
	}
	std::cout << std::dec << "\n";
      }
      return bad;
    };
    /* the checker: the ISS must be at each retiring pc, then steps once.  It
     * holds that invariant across traps because the ISS steps exactly the
     * instructions that retire. */
    uint64_t retire_pcs[2];
    int retire_slot[2] = {0, 1};
    int n_retire = 0;
    /* slot 1's register and flags writes land after slot 0's: the m68k
     * checker compares after a slot-0 instruction end before they do */
    bool slot1_landed = false;
    auto m68k_slot1_lands = [&]() {
      if(slot1_landed) {
	return;
      }
      slot1_landed = true;
      if(tb->retire_reg_two_valid) {
	g_rtl_r[tb->retire_reg_two_ptr & 63] = tb->retire_reg_two_data;
      }
      /* S7: slot 1's folded base update, after its rd */
      if(tb->retire_breg_two_valid) {
	g_rtl_r[tb->retire_breg_two_ptr & 63] = tb->retire_breg_two_data;
      }
      g_rtl_icc_rrat = g_rtl_icc_rrat_fin;
      g_rtl_x_rrat = g_rtl_x_rrat_fin;
      g_rtl_u_rrat = g_rtl_u_rrat_fin;
    };
    if(tb->retire_valid) {
      retire_pcs[n_retire++] = tb->retire_pc;
      if(tb->retire_two_valid) {
	retire_pcs[n_retire++] = tb->retire_two_pc;
      }
    }
    else if(g_m68k and tb->retire_two_valid) {
      /* m68k: slot 0 retired a non-final uop (no architectural retirement) and
       * slot 1 its instruction's last ICQ uop */
      retire_slot[0] = 1;
      retire_pcs[n_retire++] = tb->retire_two_pc;
    }
    for(int k = 0; k < n_retire; k++) {
      const int i = retire_slot[k];
      const uint32_t rpc = static_cast<uint32_t>(retire_pcs[k]);
      if(i == 1) {
	m68k_slot1_lands();
      }
      ++insns_retired;
      if(insns_retired == warmup) {
	w0.cycle = globals::cycle;
	w0.insns = insns_retired;
	w0.mispredicts = n_mispredicts;
	w0.l1d_hits = tb->l1d_cache_hits;
	w0.l1d_acc = tb->l1d_cache_accesses;
	w0.l2_hits = tb->l2_cache_hits;
	w0.l2_acc = tb->l2_cache_accesses;
	w0.loads = n_loads;
	w0.stores = n_stores;
	std::cout << "warm-up done at cycle " << globals::cycle << "\n";
      }
      if(last_retire > 1) {
	pushout_histo[rpc] += last_retire;
      }
      last_retire = 0;
      last_retired_pc = rpc;
      if(insns_retired >= start_trace_at) {
	globals::trace_retirement = true;
      }
      if(((insns_retired % heartbeat) == 0) or globals::trace_retirement) {
	std::cout << "retiring "
		  << std::hex << rpc << std::dec
		  << " cycle " << globals::cycle
		  << " " << (g_m68k ? m68k_dis(rpc) : uisa_dis(rpc))
		  << std::fixed
		  << ", " << static_cast<double>(insns_retired) / globals::cycle << " IPC "
		  << ", insns_retired " << insns_retired
		  << ", mispredict pki " << (static_cast<double>(n_mispredicts) / insns_retired) * 1000.0
		  << std::defaultfloat << " \n";
      }
      if(not(enable_checker)) {
	continue;
      }
      if(g_m68k) {
	/* S4: every retired uop that is not millicode (a PLA flow's, a
	 * millicode instruction's entry sequence, the reset sequence) carries
	 * its 68k instruction's pc, which must be the reference's: where the
	 * last instruction went (its fall-through, or its branch's target).
	 * Millicode uops (retire_mc: millicode addresses) come only inside an
	 * instruction, after its entry sequence.  The reference steps when the
	 * uop with insn_end retires (uop.vh): a PLA flow's last uop or a
	 * routine's gexit. */
	const bool mc = (i == 0) ? tb->retire_mc : tb->retire_two_mc;
	const bool iend = (i == 0) ? tb->retire_insn_end : tb->retire_two_insn_end;
	/* S5: an ICQ instruction of a long flow that does not end it: probe
	 * the point of no return once the cycle's writebacks have landed */
	if(not mc) {
	  ++g_m68k_cur_icq;
	  if(not iend and fe68k::icq_count(rpc) > 1) {
	    g_m68k_pnr_pending = true;
	  }
	}
	if(mc) {
	  if(not g_m68k_in_insn) {
	    incorrect = true;
	    std::cout << "M68K DESYNC: millicode pc " << std::hex << rpc << " retired outside a 68k instruction, last match "
		      << last_match_pc << std::dec << " " << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	    break;
	  }
	  ++g_m68k_cur_mc_uops;
	  if(g_m68k_cur_mc_entry < 0) {
	    g_m68k_cur_mc_entry = static_cast<int64_t>(rpc);   /* a routine's first word is its entry */
	  }
	}
	else {
	  if(rpc != g_ref->pc()) {
	    incorrect = true;
	    std::cout << "M68K DESYNC: the core retired pc " << std::hex << rpc << " where the reference is at "
		      << g_ref->pc() << ", last match " << last_match_pc << std::dec << " "
		      << m68k_dis(static_cast<uint32_t>(last_match_pc)) << "\n";
	    break;
	  }
	  g_m68k_in_insn = true;
	}
	if(iend) {
	  if(not g_m68k_in_insn) {
	    incorrect = true;
	    std::cout << "M68K DESYNC: an instruction end retired at " << std::hex << rpc << " outside an instruction\n" << std::dec;
	    break;
	  }
	  last_match_pc = g_ref->pc();
	  if(g_rerun_hist_on) {
	    ++g_rerun_exec[static_cast<uint32_t>(last_match_pc)];
	  }
	  /* (the first instruction ends after the reset sequence, an ICQ
	   * instruction at its pc: not a restart) */
	  if(g_m68k_cur_mc_entry < 0 and m68k_steps_total != 0) {
	    const uint64_t k = static_cast<uint64_t>(fe68k::icq_count(static_cast<uint32_t>(last_match_pc)));
	    g_m68k_long_insns += (k > 1) ? 1 : 0;
	    g_m68k_long_restarts += (g_m68k_cur_icq > k) ? 1 : 0;
	  }
	  g_m68k_cur_icq = 0;
	  g_m68k_pnr_pending = false;
	  ++m68k_steps_total;
	  /* S6: an interrupt routine's gexit: the core took the interrupt at
	   * this boundary, so the reference's bus presents that level for this
	   * step (q800sim's step takes a pending interrupt above the mask
	   * instead of the instruction; at or below it, it runs the instruction
	   * and the core's interrupt shows as a desync) */
#ifdef FE_RTL_ONLY
	  const int irq_l = (w0_irq_ack and mc and static_cast<uint32_t>(rpc) == w0_irq_pc) ? w0_irq_level : 0;
#else
	  const int irq_l = fe68k::uop_irq(static_cast<uint32_t>((i == 0) ? tb->retire_insn : tb->retire_two_insn));
#endif
	  if(irq_l != 0) {
	    if(g_m68k_board != nullptr and ((m68k_ipl_seen >> irq_l) & 1) == 0) {
	      std::cout << "M68K IRQ: the core took level " << irq_l << ", which the board has not presented since the "
			<< "last acknowledge (levels seen mask " << std::hex << m68k_ipl_seen << std::dec << ")\n";
	      incorrect = true;
	      break;
	    }
	    if(g_m68k_board == nullptr and irq_l != static_cast<int>(m68k_irq_pending) and m68k_irq_pending != 0) {
	      std::cout << "M68K IRQ: the core took level " << irq_l << " with level " << m68k_irq_pending
			<< " requested\n";
	      incorrect = true;
	      break;
	    }
	    const uint16_t sr0 = g_ref->sr();
	    /* B4: the board's level when the reference takes it (it may have
	     * dropped since the core decided: a level-sensitive source) */
	    if(g_m68k_board != nullptr and g_m68k_board_ipl < irq_l) {
	      ++m68k_irq_dropped;
	    }
	    g_ref->set_irq(irq_l);
	    g_ref->step();
	    g_ref->set_irq(0);
	    m68k_board_step();
	    ++m68k_irq_taken;
	    if((g_ref->sr() & 0x2700) != (0x2000 | (irq_l << 8)) or
	       (irq_l != 7 and (sr0 & 0x0700) >= (irq_l << 8))) {
	      std::cout << "M68K IRQ: the reference did not take the level " << irq_l << " interrupt the core took at "
			<< std::hex << last_match_pc << " (SR " << sr0 << " -> " << g_ref->sr() << ")" << std::dec << "\n";
	      incorrect = true;
	      break;
	    }
	  }
	  else {
	    /* a CPUSH of the D-cache (line or page; the PA in An): once it has
	     * retired, the RTL's memory image -- DRAM, what another bus master
	     * reads -- must hold every older store to those lines.  (Nothing
	     * else in the run reads DRAM around the caches: the SONIC reads the
	     * reference's memory, the halt flush pushes everything.)  (CPUSHA,
	     * which machine.vh's CPUSH_TO_DRAM lets stop at the L2, is not
	     * checked here) */
	    uint32_t cp_pa = 0, cp_len = 0, cp_op = 0;
	    {
	      uint32_t mmusr = 0, ppc = 0;
	      if(g_ref->translate(6, g_ref->pc(), false, true, mmusr, ppc)) {
		const uint16_t op = static_cast<uint16_t>((sm1->mem[ppc] << 8) | sm1->mem[ppc + 1]);
		const uint32_t sc = (op >> 3) & 3;
		if((op & 0xff20) == 0xf420 and (op & 0x40) and (sc == 1 or sc == 2)) {
		  const uint32_t pg = (g_ref->ctl(4) & 0x4000) ? 0x2000u : 0x1000u;
		  cp_len = (sc == 1) ? 16u : pg;
		  cp_pa = g_ref->a(op & 7) & ~(cp_len - 1);
		  cp_op = op;
		}
	      }
	    }
	    const uint32_t cp_pc = g_ref->pc();
	    const bool cp_sup = (g_ref->sr() & 0x2000) != 0;
	    g_ref->step();
	    /* (only a push that ran: a CPUSH in user state takes the privilege
	     * violation in both, and pushes nothing -- the random programs'
	     * user-state segments) */
	    if(not cp_sup or g_ref->pc() != cp_pc + 2) {
	      cp_len = 0;
	    }
	    m68k_board_after_step();
	    if(cp_len != 0) {
	      for(uint32_t l = 0; l < cp_len; l += 16) {
		const uint64_t a = static_cast<uint64_t>(cp_pa) + l;
		++g_m68k_cpush_lines;
		if(memcmp(sm0->mem + a, sm1->mem + a, 16) != 0) {
		  std::cout << "M68K CPUSH: after the push at " << std::hex << last_match_pc << " (" << cp_op << ", "
			    << cp_len << " bytes from " << cp_pa << "), line " << a
			    << " in the RTL's memory is not the reference's (a dirty copy the push missed)" << std::dec
			    << "\n  rtl ";
		  for(int b = 0; b < 16; b++) std::cout << std::hex << std::setw(2) << std::setfill('0') << static_cast<int>(sm0->mem[a + b]);
		  std::cout << "\n  ref ";
		  for(int b = 0; b < 16; b++) std::cout << std::hex << std::setw(2) << std::setfill('0') << static_cast<int>(sm1->mem[a + b]);
		  std::cout << std::dec << std::setfill(' ') << "\n";
		  incorrect = true;
		  break;
		}
	      }
	      if(incorrect) {
		break;
	      }
	    }
	  }
	  /* U2: the routine's device writes that went out before the
	   * reference stepped it are matched by now */
	  m68k_dev_writes_unmatched();
	  if(g_m68k_rtl_write_fail) {
	    incorrect = true;
	    break;
	  }
	  ++n_checks;
	  last_check = 0;
	  g_m68k_in_insn = false;
	  /* CINV of the D-cache: a dirty line the L1D dropped without writing it
	   * back (l1d_discard, while this instruction ran) is lost, as on a 68040;
	   * q800sim has no caches and keeps it.  The reference takes the RTL's
	   * memory for the line (the L2's MEM_INVL has written any dirty L2 copy
	   * to it by now: the cinv completed before retiring), as the uisa path
	   * does.  (Before this the m68k path never applied them) */
	  for(uint64_t pa : g_discards) {
	    for(uint32_t b = 0; b < 16; b++) {
	      sm1->mem[pa + b] = sm0->mem[pa + b];
	    }
	    ++g_m68k_discards;
	  }
	  g_discards.clear();
	  /* the architectural compare, as of this slot: its own writes and
	   * slot 0's have landed, a later slot's have not */
	  if(m68k_compare()) {
	    incorrect = true;
	    break;
	  }
	  if(g_m68k_cur_mc_entry >= 0) {
	    g_m68k_mc_stats[g_m68k_cur_mc_entry].first++;
	    g_m68k_mc_stats[g_m68k_cur_mc_entry].second += g_m68k_cur_mc_uops;
	    if(fe68k::fp_entry(static_cast<uint32_t>(g_m68k_cur_mc_entry))) {
	      ++g_m68k_fp_insns;
	      g_m68k_fp_uops += g_m68k_cur_mc_uops;
	    }
	  }
	  g_m68k_cur_mc_entry = -1;
	  g_m68k_cur_mc_uops = 0;
	}
	continue;
      }
      if(rpc != g_iss->pc) {
	if(++last_check > 2) {
	  incorrect = true;
	  std::cout << "COSIM DESYNC: rtl pc " << std::hex << rpc
		    << " != sim pc " << g_iss->pc << std::dec
		    << " -- control flow diverged, last match "
		    << std::hex << last_match_pc << std::dec << "\n";
	  break;
	}
	continue;
      }
      /* the retired instruction word against the checker's memory: a difference
       * is a bad fetch caught at retirement, unless it is a stale copy of code an
       * unflushed store changed (the rule at g_discards) */
      const uint32_t rtl_w = static_cast<uint32_t>((i == 0) ? tb->retire_insn : tb->retire_two_insn);
      const uint32_t mem_w = g_iss->fetch(rpc);
      bool stale = false;
      if(rtl_w != 0 and rtl_w != mem_w) {
	if(not g_iss->stale_ok(rpc, rtl_w)) {
	  std::cout << "BAD FETCH at pc " << std::hex << rpc << ": rtl " << rtl_w
		    << ", memory " << mem_w << std::dec << "\n";
	  incorrect = true;
	  break;
	}
	if(g_n_stale++ < 16) {
	  std::cout << "stale fetch (unflushed SMC) at pc " << std::hex << rpc << ": rtl " << rtl_w
		    << ", memory " << mem_w << std::dec << "\n";
	}
	stale = true;
	g_iss->poke(rpc, rtl_w);
      }
      /* cpush / cinv: the I-cache side ends the stale allowance for its scope; a
       * cinv of the D-cache takes the RTL's memory for the lines it dropped */
      {
	const uisa::dec_t d = uisa::decode(g_iss->fetch(rpc));
	const bool cop = (d.op == uisa::UISA_CPUSH) or (d.op == uisa::UISA_CINV);
	const uint32_t ea = g_iss->R[d.rs1], scope = (d.imm >> 2) & 3;
	if(cop and (d.imm & 2)) {
	  g_iss->icache_flushed(ea, scope);
	}
	for(uint64_t pa : g_discards) {
	  const bool in_scope = (scope >= 2) or
	    ((pa >> ((scope == 0) ? 4 : 12)) == (ea >> ((scope == 0) ? 4 : 12)));
	  if(not((d.op == uisa::UISA_CINV) and (d.imm & 1) and in_scope)) {
	    std::cout << "FAIL: the L1D dropped dirty line " << std::hex << pa << " at the retirement of pc "
		      << rpc << std::dec << " " << uisa_dis(rpc) << ", not a cinv of the D-cache covering it\n";
	    incorrect = true;
	  }
	  ++g_n_discards;
	  for(uint32_t b = 0; b < 16; b++) {
	    sm1->mem[pa + b] = sm0->mem[pa + b];
	  }
	}
	g_discards.clear();
	if(incorrect) {
	  break;
	}
      }
      const int iss_stop = g_iss->stop_at();
      if(iss_stop != uisa_iss::STOP_NONE) {
	/* the RTL retired an instruction the ISS stops at */
	std::cout << "FAIL: the RTL retired pc " << std::hex << rpc << std::dec << " " << uisa_dis(rpc)
		  << ", where the ISS stops (" << uisa_iss::stop_name(iss_stop) << ")\n";
	incorrect = true;
	break;
      }
      g_iss->step();
      if(stale and g_iss->fetch(rpc) == rtl_w) {
	g_iss->poke(rpc, mem_w);   /* the stale word was fetched, not stored */
      }
      ++n_checks;
      last_check = 0;
      last_match_pc = rpc;
    }
    if(g_dev_error or g_m68k_dev_error) {
      incorrect = true;
    }
    if(not g_m68k_mis_oos.empty() and not incorrect) {
      std::cout << "M68K NOT IN SLICE: pc " << std::hex << g_ref->pc() << std::dec << " (" << m68k_dis(g_ref->pc())
		<< "): " << g_m68k_mis_oos << ", " << n_checks << " instructions checked\n";
      clean_fault_stop = true;
      program_ended = true;
      break;
    }
#ifdef STORE_CHECK
    drain_store_check();
    if(g_store_diverged) {
      incorrect = true;
    }
#endif
    if(incorrect) {
      break;
    }

    m68k_slot1_lands();

    /* (not while an ICQ instruction is part retired: the second slot may
     * begin the next chunk, which then retires whole, with no restart point
     * inside it; the probe waits for that chunk's end) */
    if(g_m68k and enable_checker and g_m68k_pnr_pending and g_m68k_in_insn and g_m68k_cur_mc_entry < 0 and
       not g_rtl_icq_open and not incorrect) {
      g_m68k_pnr_pending = false;
      ++g_m68k_pnr_probes;
      const std::string d = m68k_pnr_probe(g_rtl_r, rtl_ccr());
      if(not d.empty()) {
	std::cout << "M68K PNR FAIL: restarting the instruction at " << std::hex << g_ref->pc() << std::dec << " ("
		  << m68k_dis(g_ref->pc()) << ") from the RTL's state after " << g_m68k_cur_icq
		  << " of its ICQ instructions retired would not give its result:" << d << "\n";
	incorrect = true;
	break;
      }
    }
    if(not g_m68k and enable_checker and (n_retire != 0)) {
      for(uint32_t i = 0; i < 64; i++) {
	/* r50..r53 are the RTL's hidden return-stack registers (decode_uisa.sv):
	 * their live entries compare against the ISS's return stack, and popped
	 * entries keep stale values; every other register compares directly */
	const bool rs = (i >= 50) and (i < 54);
	if(rs and (i - 50) >= g_iss->rstack.size()) {
	  continue;
	}
	/* the test-only cracking's temporary is not architectural */
	if((crack_mode | crack_pre | crack_post) != 0 and i == UISA_CRACK_TMP) {
	  continue;
	}
	const uint32_t want = rs ? g_iss->rstack[i - 50] : g_iss->R[i];
	if(g_rtl_r[i] != want) {
	  ++mismatches;
	  std::cout << "register r[" << i << "] does not match : rtl "
		    << std::hex << g_rtl_r[i] << " simulator " << want << std::dec
		    << " after " << std::hex << last_match_pc << std::dec
		    << " : " << uisa_dis(last_match_pc) << "\n";
	  incorrect = true;
	}
      }
      /* the committed flags, NZVC and X */
      const uint32_t iss_ccr = uisa::CCR_PACK(g_iss->X, g_iss->N, g_iss->Z, g_iss->V, g_iss->C);
      if(rtl_ccr() != iss_ccr) {
	++mismatches;
	std::cout << "flags: CCR (X N Z V C) does not match : rtl " << std::hex << rtl_ccr()
		  << " simulator " << iss_ccr << std::dec
		  << " after " << std::hex << last_match_pc << std::dec
		  << " : " << uisa_dis(last_match_pc) << "\n";
	incorrect = true;
      }
      /* the committed millicode predicate u */
      if(rtl_u() != g_iss->U) {
	++mismatches;
	std::cout << "flags: u does not match : rtl " << rtl_u() << " simulator " << g_iss->U
		  << " after " << std::hex << last_match_pc << std::dec
		  << " : " << uisa_dis(last_match_pc) << "\n";
	incorrect = true;
      }
      if(incorrect) {
	std::cout << "iss: pc " << std::hex << g_iss->pc << std::dec << "\n";
	for(uint32_t i = 0; i < 64; i += 8) {
	  std::cout << "r[" << std::dec << i << "]" << std::hex;
	  for(uint32_t j = i; j < (i + 8); j++) {
	    std::cout << " " << g_rtl_r[j] << "/" << g_iss->R[j];
	  }
	  std::cout << std::dec << "\n";
	}
	break;
      }
    }

    /* B3: the console script's quit ends the run (a clean end) */
    if(g_m68k_con_quit and not incorrect) {
      program_ended = true;
      std::cout << "M68K CONSOLE: the script quit at instruction " << g_m68k_con.quit_icnt << ", " << n_checks
		<< " instructions checked\n";
      break;
    }
    ++last_retire;
    if(g_board and g_board->cpu_halted) {
      last_retire = 0;
    }
    /* B5: the core waits for an interrupt (the reference is stopped) */
    if(g_m68k and g_ref != nullptr and g_ref->stopped()) {
      last_retire = 0;
    }
    /* FLUSH_FOR_HALT (core state 0) walks the whole L2 before got_break: with a
     * 512KB L2 that alone is ~2^16 cycles with nothing retiring; so does a
     * whole-L1D cpush / cinv (the flush sequencer chains the L2 flush: in_flush_mode)
     * -- the sequencer has its own STUCK report */
    if((tb->core_state == 0) or tb->in_flush_mode) {
      last_retire = 0;
    }
    if(last_retire > (1U<<16) && not(tb->in_flush_mode)) {
      std::cerr << "no retire in " << last_retire << " cycles, last retired "
		<< std::hex << last_retired_pc << std::dec
		<< " " << uisa_dis(last_retired_pc)
		<< "\ncore state " << static_cast<int>(tb->core_state)
		<< ", rob head pc " << std::hex << tb->dbg_head_pc << " status " << static_cast<int>(tb->dbg_head_status) << std::dec
		<< ", checker pc " << std::hex << g_iss->pc << std::dec
		<< ", lsu device reads queued " << g_replay.reads.size() << " writes " << g_replay.writes.size()
		<< ", l1i state " << static_cast<int>(tb->l1i_state) << " l1d state " << static_cast<int>(tb->l1d_state)
		<< ", flush done i/d/l2 " << static_cast<int>(tb->l1i_flush_done) << static_cast<int>(tb->l1d_flush_done)
		<< static_cast<int>(tb->l2_flush_done) << "\n";
      incorrect = true;
      break;
    }
    if(tb->got_break and g_m68k) {
      /* the core stopped at epc: the front end's end opword (a halt) or an
       * instruction outside its slice (an illegal uop) */
      const uint32_t epc = static_cast<uint32_t>(tb->epc);
#ifdef FE_RTL_ONLY
      /* W0: no model, so the stop is the core's: a halt uop is the end
       * opword, anything else an out-of-slice or routine stop at epc (the
       * reference's pc is then the instruction's) */
      fe68k::stop_info st_rtl;
      st_rtl.valid = true;
      st_rtl.halt = rtl_stop == uisa_iss::STOP_HALT;
      st_rtl.pc = epc;
      /* (in a routine: the stop came inside an instruction whose millicode
       * uops have begun retiring -- a double fault, a gfault's stop) */
      st_rtl.mc = (g_m68k_in_insn and g_m68k_cur_mc_uops != 0) or g_ref->pc() != epc;
      st_rtl.insn_pc = g_ref->pc();
      st_rtl.why = st_rtl.mc ? "a stop in a routine (RTL-only: the core's)" : "the core's stop (RTL-only)";
      const fe68k::stop_info &st = st_rtl;
#else
      const fe68k::stop_info &st = fe68k::last_stop();
#endif
      program_ended = true;
      std::cout << "RTL stop at pc " << std::hex << epc << std::dec << ": "
		<< uisa_iss::stop_name(rtl_stop) << " (" << m68k_dis(epc) << ")\n";
      if(enable_checker) {
	uint64_t n_bad_pages = 0, first_bad = 0;
	for(uint64_t pa = 0; pa < sparse_mem::sz; pa += sparse_mem::pgsize) {
	  if(memcmp(sm0->mem + pa, sm1->mem + pa, sparse_mem::pgsize) != 0) {
	    if(n_bad_pages == 0) {
	      first_bad = pa;
	      while(sm0->mem[first_bad] == sm1->mem[first_bad]) {
		++first_bad;
	      }
	    }
	    ++n_bad_pages;
	    /* the differing bytes of the first few pages (where to look) */
	    for(uint64_t a = pa, k = 0; a < pa + sparse_mem::pgsize and n_bad_pages <= 4 and k < 16; a++) {
	      if(sm0->mem[a] != sm1->mem[a]) {
		std::cout << "memory differs at " << std::hex << a << ": rtl " << static_cast<uint32_t>(sm0->mem[a])
			  << " reference " << static_cast<uint32_t>(sm1->mem[a]) << std::dec << "\n";
		++k;
	      }
	    }
	  }
	}
	if(partial_insn) {
	  std::cout << "FAIL: the core stopped at pc " << std::hex << epc << std::dec
		    << " with part of an instruction committed\n";
	  incorrect = true;
	}
	/* a stop inside a millicode routine (gfault: an exception, S6; brk)
	 * comes after the routine's own writes ahead of it (an exception's
	 * effects, e.g. DIVx.L's (An)+ before the zero check and C cleared):
	 * the reference has not run the instruction, so only memory compares */
	for(int i = 0; i < 16 and not st.mc; i++) {
	  const uint32_t want = (i < 8) ? g_ref->d(i) : g_ref->a(i - 8);
	  if(g_rtl_r[32 + i] != want) {
	    std::cout << "FAIL: at the stop " << ((i < 8) ? "d" : "a") << (i & 7) << " does not match : rtl "
		      << std::hex << g_rtl_r[32 + i] << " reference " << want << std::dec << "\n";
	    incorrect = true;
	  }
	}
	if(not st.mc and rtl_ccr() != (g_ref->sr() & 0x1fu)) {
	  std::cout << "FAIL: at the stop the CCR does not match : rtl " << std::hex << rtl_ccr()
		    << " reference " << (g_ref->sr() & 0x1fu) << std::dec << "\n";
	  incorrect = true;
	}
	/* B2: every device access replayed / compared */
	if(g_m68k_board != nullptr and (not g_m68k_dev_reads.empty() or not g_m68k_dev_writes.empty())) {
	  std::cout << "FAIL: device accesses left over: " << g_m68k_dev_reads.size()
		    << " RTL reads the reference never made, " << g_m68k_dev_writes.size()
		    << " reference writes the RTL never made\n";
	  for(size_t k = 0; k < g_m68k_dev_reads.size() and k < 8; k++) {
	    std::cout << "  left over RTL read: " << g_m68k_dev_reads[k].size << " bytes at pa " << hexs(g_m68k_dev_reads[k].pa) << "\n";
	  }
	  for(size_t k = 0; k < g_m68k_dev_writes.size() and k < 8; k++) {
	    std::cout << "  left over reference write: " << g_m68k_dev_writes[k].size << " bytes at pa " << hexs(g_m68k_dev_writes[k].pa) << "\n";
	  }
	  incorrect = true;
	}
	/* B0: the test device -- the RTL read it exactly as often as q800sim */
	if(g_rtl_dev.ticks != g_ref_dev.ticks or g_rtl_dev.count != g_ref_dev.count or
	   g_rtl_dev.fifo != g_ref_dev.fifo or g_dev_reads != g_ref_dev_reads or g_dev_writes != g_ref_dev_writes) {
	  std::cout << "FAIL: the test device differs: rtl ticks " << g_rtl_dev.ticks << " count " << g_rtl_dev.count
		    << " fifo " << g_rtl_dev.fifo << " reads " << g_dev_reads << " writes " << g_dev_writes
		    << ", reference ticks " << g_ref_dev.ticks << " count " << g_ref_dev.count << " fifo "
		    << g_ref_dev.fifo << " reads " << g_ref_dev_reads << " writes " << g_ref_dev_writes << "\n";
	  incorrect = true;
	}
	if(incorrect) {
	  /* reported above */
	}
	else if(n_bad_pages != 0) {
	  std::cout << "FAIL: memory differs in " << n_bad_pages << " pages, first at "
		    << std::hex << first_bad << " : rtl " << static_cast<uint32_t>(sm0->mem[first_bad])
		    << " reference " << static_cast<uint32_t>(sm1->mem[first_bad]) << std::dec << "\n";
	  incorrect = true;
	}
	else if(rtl_stop == uisa_iss::STOP_MISALIGN and rtl_stop_pc == epc and g_ref->pc() == epc) {
	  /* B8: a misaligned guest data access at a 68k pc (the 68040 makes it;
	   * the core requires natural alignment: FE68K.md S1 open problems).
	   * The reference has not run it: an out-of-slice stop, as the front
	   * end's are */
	  std::cout << "M68K NOT IN SLICE: pc " << std::hex << epc << std::dec << " (" << m68k_dis(epc)
		    << "): a misaligned data access (the core requires natural alignment), " << n_checks
		    << " instructions checked\n";
	  clean_fault_stop = true;
	}
	else if(rtl_stop == uisa_iss::STOP_PLAONLY and rtl_stop_pc == epc) {
	  /* PLA-only mode: decoder 0 met an instruction off the fast path (or an
	   * exception's millicode entry) and decoded it as a stop.  Everything
	   * before it retired and checked: a clean end, unless the reference
	   * disagrees on where it is */
	  const bool mc = g_ref->pc() != epc;
	  std::cout << "M68K PLA-ONLY STOP: pc " << std::hex << g_ref->pc() << std::dec << " ("
		    << m68k_dis(g_ref->pc()) << ")" << (mc ? " in a millicode routine" : "") << ", " << n_checks
		    << " instructions checked\n";
	  const fe68k::stats_t &fs = fe68k::stats();
	  std::cout << "M68K FE: " << fs.insns << " instructions, " << fs.fuops << " field uops delivered, "
		    << fs.restarts << " restarts, " << fs.rewinds << " rewinds, " << fs.fetches << " lines fetched\n";
	  clean_fault_stop = true;
	}
	else if(not st.valid or st.pc != epc or rtl_stop_pc != epc or g_ref->pc() != (st.mc ? st.insn_pc : epc)) {
	  std::cout << "FAIL: the core stopped at pc " << std::hex << epc << " / " << rtl_stop_pc
		    << ", the front end stopped delivering at " << (st.valid ? st.pc : 0)
		    << ", the reference is at " << g_ref->pc() << std::dec << "\n";
	  incorrect = true;
	}
	else if(st.halt and rtl_stop == uisa_iss::STOP_HALT) {
	  const fe68k::stats_t &fs = fe68k::stats();
	  std::cout << "M68K END: halt at pc " << std::hex << epc << std::dec << ", " << n_checks
		    << " instructions checked\n";
	  std::cout << "M68K FE: " << fs.insns << " instructions, " << fs.fuops << " field uops delivered, "
		    << fs.restarts << " restarts, " << fs.rewinds << " rewinds, " << fs.fetches << " lines fetched\n";
	  std::cout << "M68K BP: " << fe68k::bp_summary() << "\n" << fe68k::mcent_lines();
	  std::cout << "M68K IRQ: " << m68k_irq_raised << " interrupt requests raised, " << m68k_irq_taken
		    << " taken, " << m68k_irq_acked << " acknowledged, " << fe68k::stats().exc_decode
		    << " exceptions raised at decode, " << fe68k::stats().exc_gfault << " by millicode, "
		    << fe68k::stats().assists << " zero-divide assists\n";
	  if(g_m68k_board != nullptr) {
	    std::cout << "M68K Q800 IRQ: " << m68k_irq_taken << " interrupts taken, " << m68k_irq_dropped
		      << " with the board's level below theirs by then\n";
	    std::cout << "M68K Q800: " << g_m68k_dev_nreads << " device reads replayed, " << g_m68k_dev_nwrites
		      << " device writes compared, reference at instruction " << g_ref->icnt() << ", "
		      << g_m68k_dev_buserrs << " read bus errors\n";
	  }
	  std::cout << "M68K UNCACHED: " << g_m68k_gflow_reruns << " serialized re-runs (" << g_m68k_gflow_mc
		    << " in millicode), test device " << g_dev_reads << " bus reads / " << g_dev_writes
		    << " writes (reference " << g_ref_dev_reads << " reads / " << g_ref_dev_writes << " writes), count "
		    << g_rtl_dev.count << "\n";
	  {
	    const fe68k::stats_t &mfs = fe68k::stats();
	    std::cout << "M68K MISALIGN: " << g_m68k_misal_reruns << " misaligned re-runs (" << g_m68k_misal_mc
		      << " in millicode, " << g_m68k_misal_line << " across a line, " << g_m68k_misal_page
		      << " across a page), " << mfs.mis_insns << " instructions split, " << mfs.mis_mc_words
		      << " millicode words split, " << mfs.mis_pieces << " byte pieces, " << mfs.mis_stops
		      << " stops, " << g_m68k_dev_split << " device accesses as byte pieces, " << g_m68k_xpass
		      << " line crossers in two l1d passes\n";
	  }
	  std::cout << "M68K CINV: " << g_m68k_discards << " dirty L1D lines discarded (the reference takes the RTL's memory); "
		    << g_m68k_cpush_lines << " lines in memory checked after a CPUSH\n";
	  if(g_m68k_ifetch_dev != 0) {
	    std::cout << "M68K IFETCH: " << g_m68k_ifetch_dev
		      << " uncached instruction fetches of device space answered with a bus error\n";
	  }
	  if(g_m68k_rom_stores != 0 or g_m68k_rom_wbs != 0) {
	    std::cout << "M68K ROM: " << g_m68k_rom_stores << " stores to copyback ROM kept in the cache, "
		      << g_m68k_rom_wbs << " ROM line write-backs dropped\n";
	  }
	  std::cout << "M68K FPU: " << g_m68k_fp_insns << " FPU instructions retired (" << g_m68k_fp_uops
		    << " millicode uops)\n";
	  std::cout << "M68K LONG: " << g_m68k_long_insns << " long-flow instructions retired, "
		    << g_m68k_long_restarts << " restarted after part of one retired, " << g_m68k_pnr_probes
		    << " point-of-no-return probes\n";
	  std::cout << "M68K MMU: " << g_ref_bus.walk_writes << " reference table-walk writes, " << g_m68k_walk_sets
		    << " walker U/M mirrors, " << g_m68k_atc_fills << " ATC fills checked, " << g_m68k_atc_fill_bad
		    << " mismatched, " << g_m68k_atc_flushes << " ATC flushes, " << g_m68k_walks << " walks, "
		    << g_walk_bus.walk_writes << " ISS walk writes, " << g_m68k_um_checked << " fill walks' U/M checked, "
		    << g_m68k_um_bad << " mismatched, " << g_m68k_um_stale << " stale (not checked)\n";
	  print_m68k_itlb();
	  for(const auto &kv : g_m68k_mc_stats) {
	    std::cout << "M68K MC: entry " << std::hex << kv.first << std::dec << " instructions " << kv.second.first
		      << " uops " << kv.second.second << "\n";
	  }
	}
	else if(not st.halt and rtl_stop == uisa_iss::STOP_ILLEGAL) {
	  char ow[8];
	  snprintf(ow, sizeof ow, "%04x", st.opword);
	  std::cout << "M68K NOT IN SLICE: pc " << std::hex << (st.mc ? st.insn_pc : epc) << std::dec << " opword " << ow
		    << " (" << m68k_dis(st.mc ? st.insn_pc : epc) << ")"
		    << (st.mc ? " in its millicode routine" : "") << ": " << st.why << ", " << n_checks
		    << " instructions checked\n";
	  clean_fault_stop = true;
	}
	else {
	  std::cout << "FAIL: the core stopped at pc " << std::hex << epc << std::dec << " with "
		    << uisa_iss::stop_name(rtl_stop) << ", the front end delivered "
		    << (st.halt ? "the end opword" : "an out-of-slice stop") << " there\n";
	  incorrect = true;
	}
      }
      break;
    }
    if(tb->got_break) {
      /* the RTL halted on a fault at epc without retiring that instruction:
       * the ISS must stop there too, for the same reason */
      const int iss_stop = g_iss->stop_at();
      program_ended = true;
      std::cout << "RTL stop at pc " << std::hex << tb->epc << std::dec << ": "
		<< uisa_iss::stop_name(rtl_stop) << " (" << uisa_dis(tb->epc) << ")\n";
      if(enable_checker) {
	/* the L1D and L2 were flushed (FLUSH_FOR_HALT) before got_break, so sm0 is
	 * the RTL's final memory.  It must match the ISS's byte for byte: the
	 * register compare never sees a bad store that is not loaded back */
	uint64_t n_bad_pages = 0, first_bad = 0;
	for(uint64_t pa = 0; pa < sparse_mem::sz; pa += sparse_mem::pgsize) {
	  if(memcmp(sm0->mem + pa, sm1->mem + pa, sparse_mem::pgsize) != 0) {
	    if(n_bad_pages == 0) {
	      first_bad = pa;
	      while(sm0->mem[first_bad] == sm1->mem[first_bad]) {
		++first_bad;
	      }
	    }
	    ++n_bad_pages;
	  }
	}
	/* nothing of the stopped instruction committed: no register write by
	 * one of its earlier uops (partial_insn), and the registers are the
	 * ISS's as of the last instruction it executed */
	if(partial_insn) {
	  std::cout << "FAIL: the RTL stopped at pc " << std::hex << tb->epc << std::dec
		    << " with part of an instruction committed (a register write by a uop before its last)\n";
	  incorrect = true;
	}
	for(uint32_t i = 0; i < 64; i++) {
	  const bool rs = (i >= 50) and (i < 54);
	  if((rs and (i - 50) >= g_iss->rstack.size()) or ((crack_mode | crack_pre | crack_post) != 0 and i == UISA_CRACK_TMP)) {
	    continue;
	  }
	  const uint32_t want = rs ? g_iss->rstack[i - 50] : g_iss->R[i];
	  if(g_rtl_r[i] != want) {
	    std::cout << "FAIL: at the stop register r[" << i << "] does not match : rtl " << std::hex
		      << g_rtl_r[i] << " simulator " << want << std::dec << "\n";
	    incorrect = true;
	  }
	}
	/* the test device: the RTL made exactly the program's reads of it (each
	 * architectural load one bus read) and stores to it */
	if(g_rtl_dev.ticks != g_iss->dev.ticks or g_rtl_dev.count != g_iss->dev.count or
	   g_rtl_dev.fifo != g_iss->dev.fifo) {
	  std::cout << "FAIL: the test device differs: rtl ticks " << g_rtl_dev.ticks << " count " << g_rtl_dev.count
		    << " fifo " << g_rtl_dev.fifo << ", iss ticks " << g_iss->dev.ticks << " count "
		    << g_iss->dev.count << " fifo " << g_iss->dev.fifo << "\n";
	  incorrect = true;
	}
	if(incorrect) {
	  /* reported above */
	}
	else if(n_bad_pages != 0) {
	  std::cout << "FAIL: memory differs in " << n_bad_pages << " pages, first at "
		    << std::hex << first_bad << " : rtl " << static_cast<uint32_t>(sm0->mem[first_bad])
		    << " simulator " << static_cast<uint32_t>(sm1->mem[first_bad]) << std::dec << "\n";
	  incorrect = true;
	}
	else if(g_iss->pc != static_cast<uint32_t>(tb->epc) or rtl_stop_pc != static_cast<uint32_t>(tb->epc) or
		iss_stop != rtl_stop) {
	  std::cout << "FAIL: the ISS is at pc " << std::hex << g_iss->pc << std::dec
		    << " (" << uisa_iss::stop_name(iss_stop) << "), the RTL stopped at "
		    << std::hex << tb->epc << " / " << rtl_stop_pc << std::dec
		    << " (" << uisa_iss::stop_name(rtl_stop) << ")\n";
	  incorrect = true;
	}
	else {
	  std::cout << "UISA END: " << uisa_iss::stop_name(rtl_stop) << " at pc " << std::hex << tb->epc
		    << std::dec << ", " << n_checks << " instructions checked\n";
	  if(n_xflush != 0) {
	    std::cout << "UISA XFLUSH: " << n_xflush << " external page flushes injected\n";
	  }
	  if(g_dev_reads != 0 or g_dev_writes != 0) {
	    std::cout << "UISA TESTDEV: " << g_dev_reads << " bus reads, " << g_dev_writes << " bus writes, count "
		      << g_rtl_dev.count << "\n";
	  }
	  if(g_n_stale != 0 or g_n_discards != 0) {
	    std::cout << "UISA SMC: " << g_n_stale << " stale fetches (unflushed SMC), "
		      << g_n_discards << " dirty lines dropped by cinv\n";
	  }
	  std::cout << "UISA REGS:" << std::hex;
	  for(uint32_t i = 0; i < 64; i++) {
	    std::cout << " " << g_iss->R[i];
	  }
	  std::cout << std::dec << "\n";
	  if(rtl_stop != uisa_iss::STOP_GEXIT and rtl_stop != uisa_iss::STOP_HALT) {
	    clean_fault_stop = true;
	  }
	}
      }
      break;
    }
    else if(tb->got_ud) {
      std::cerr << "GOT UD for " << std::hex << tb->epc << std::dec
		<< " " << getAsmString(get_insn(tb->epc, s), tb->epc) << "\n";
      break;
    }
    else if(tb->got_bad_addr) {
      std::cerr << "GOT BAD VA for " << std::hex << tb->epc << std::dec
		<< " " << getAsmString(get_insn(tb->epc, s), tb->epc) << "\n";
      break;
    }
    inflight[tb->inflight & 31]++;
    max_inflight = std::max(max_inflight, static_cast<uint32_t>(tb->inflight));

    /* the reset output (the RESET instruction): its pulses and their lengths */
    if(tb->m68k_rsto) {
      rsto_len++;
    }
    else if(rsto_len != 0) {
      rsto_min = (rsto_n == 0) ? rsto_len : std::min(rsto_min, rsto_len);
      rsto_max = std::max(rsto_max, rsto_len);
      rsto_short += (rsto_len < 512);
      rsto_n++;
      rsto_len = 0;
    }

    //negedge
    tb->mem_rsp_valid = 0;
    if(tb->mem_req_valid && (mem_reply_cycle == -1)) {
      mem_reply_cycle = globals::cycle + (tb->mem_req_opcode == 4 ? 1 : 2)*mem_lat;
    }
    /* B7: a device read waits for the board's DMA writes to land.  Not by
     * stalling the answer (the L2 takes a snoop only in IDLE, so it would never
     * take the queued ones): the read is NACKed (mem_rsp_retry, l2.sv's MBus
     * relinquish-and-retry), the L2 serves the snoops and re-issues it */
    tb->mem_rsp_retry = 0;
    if(mem_reply_cycle == static_cast<int64_t>(globals::cycle) and g_m68k_board != nullptr and
       not g_dma_lines.empty() and tb->mem_req_opcode == 4 and m68k_board::is_device(static_cast<uint32_t>(tb->mem_req_addr))) {
      mem_reply_cycle = -1;
      last_retire = 0;
      tb->mem_rsp_valid = 1;
      tb->mem_rsp_retry = 1;
      tb->mem_rsp_bad = 0;
      ++g_m68k_dma_hold;
    }
    else if(mem_reply_cycle == static_cast<int64_t>(globals::cycle)) {
      uint16_t m = tb->mem_req_mask;
      last_retire = 0;
      mem_reply_cycle = -1;
      assert(tb->mem_req_valid);
      tb->mem_rsp_bad = 0;
      const uint64_t pa = tb->mem_req_addr;
      /* an uncached ldstub/swap (mem_op_t MEM_LDSTUB 8 / MEM_SWAP 9, l1d.sv):
       * the memory side's atomic read-modify-write -- answer the old line, write
       * the store data under the mask */
      const bool atomic = (tb->mem_req_opcode == 8) or (tb->mem_req_opcode == 9);
      if(g_m68k_board != nullptr and m68k_board::is_device(static_cast<uint32_t>(pa)) and
	 tb->mem_req_opcode == 4 and tb->mem_req_uncached and m == 0xffff) {
	/* an uncached 16-byte line read of device space: an instruction fetch
	 * through a cache-inhibited ITT or page (fe68k.cc fblock nc; a data
	 * access to the board is 1, 2 or 4 bytes).  The fetch may be a
	 * wrong-path prefetch (Mac OS's ITT1 maps NuBus space 0x80-0xff
	 * transparently), so it must not reach the board, whose reads have side
	 * effects and are replayed into the reference: a bus error, as empty
	 * NuBus space answers.  Code run from a device's registers is not
	 * modelled: the fault would part the core from the reference */
	for(int i = 0; i < 4; i++) {
	  tb->mem_rsp_load_data[i] = 0;
	}
	tb->mem_rsp_bad = 1;
	tb->mem_rsp_valid = 1;
	++g_m68k_ifetch_dev;
      }
      else if(g_m68k_board != nullptr and m68k_board::is_device(static_cast<uint32_t>(pa))) {
	/* B2: the Quadra 800 board (no atomics: the core's cas is cached-only) */
	uint32_t sd[4], ld[4];
	bool bad = false;
	for(int i = 0; i < 4; i++) {
	  sd[i] = tb->mem_req_store_data[i];
	}
	const bool st = (tb->mem_req_opcode == 7);
	if(atomic or not (st or tb->mem_req_opcode == 4) or
	   not m68k_dev_access(st, tb->mem_req_uncached, pa & ~15ULL, m, sd, ld, &bad)) {
	  if(atomic) {
	    std::cout << "FAIL: an atomic access to the Quadra 800's device space\n";
	  }
	  incorrect = true;
	  break;
	}
	if(not st) {
	  for(int i = 0; i < 4; i++) {
	    tb->mem_rsp_load_data[i] = ld[i];
	  }
	  tb->mem_rsp_bad = bad ? 1 : 0;
	}
	tb->mem_rsp_valid = 1;
      }
      else if(g_m68k_board == nullptr and testdev_line(pa)) {
	/* the side-effect test device (no atomics: the core's cas is cached-only
	 * or an uncached ldstub/swap-style op the device does not take) */
	uint32_t sd[4], ld[4];
	for(int i = 0; i < 4; i++) {
	  sd[i] = tb->mem_req_store_data[i];
	}
	const bool st = (tb->mem_req_opcode == 7);
	if(atomic or not (st or tb->mem_req_opcode == 4) or
	   not testdev_access(st, tb->mem_req_uncached, pa, m, sd, ld)) {
	  if(atomic) {
	    std::cout << "FAIL: an atomic access to the side-effect test device\n";
	  }
	  incorrect = true;
	  break;
	}
	if(not st) {
	  for(int i = 0; i < 4; i++) {
	    tb->mem_rsp_load_data[i] = ld[i];
	  }
	}
	tb->mem_rsp_valid = 1;
      }
      else if(g_board and pa >= s->ram_size) {
	/* sun4m device space (uncached, so one access per request) */
	uint32_t d[4] = {0, 0, 0, 0};
	bool be = false;
	if(tb->mem_req_opcode == 7) {
	  for(int i = 0; i < 4; i++) {
	    d[i] = tb->mem_req_store_data[i];
	  }
	}
	dev_line_access(tb->mem_req_opcode == 7, pa & ~15ULL, m, d, &be);
	if(atomic and not be) {
	  uint32_t w[4];
	  for(int i = 0; i < 4; i++) {
	    w[i] = tb->mem_req_store_data[i];
	  }
	  dev_line_access(true, pa & ~15ULL, m, w, &be);
	}
	if(tb->mem_req_opcode == 4 or atomic) {
	  for(int i = 0; i < 4; i++) {
	    tb->mem_rsp_load_data[i] = d[i];
	  }
	  tb->mem_rsp_bad = be ? 1 : 0;
	}
	tb->mem_rsp_valid = 1;
      }
      else if(atomic) {
	assert((tb->mem_req_addr & 0xf) == 0);
	for(int i = 0; i < 4; i++) {
	  uint32_t ea = (tb->mem_req_addr + 4*i) & (~0U);
	  tb->mem_rsp_load_data[i] = perform_word_load(s, ea, 0xffff);
	  perform_word_store(s, ea, m, tb->mem_req_store_data[i]);
	}
	++n_loads;
	++n_stores;
      }
      else if(tb->mem_req_opcode == 4) { /* load line */
	for(int i = 0; i < 4; i++) {
	  uint32_t ea = (tb->mem_req_addr + 4*i) & (~0U);
	  tb->mem_rsp_load_data[i] = perform_word_load(s, ea, m);
	}
	assert((tb->mem_req_addr & 0xf) == 0);
	++n_loads;
      }
      else if(tb->mem_req_opcode == 7 and g_m68k_board != nullptr and m68k_board::is_rom(static_cast<uint32_t>(pa))) {
	/* the core writing a ROM line back (a store the reference kept on a
	 * copyback page, sparse_bus::write): the bus drops it, as a 68040's does,
	 * and the line is ROM again in both memories: the core's copy has left
	 * its caches */
	for(uint32_t b = 0; b < 16; b++) {
	  const uint32_t a = static_cast<uint32_t>(pa & ~15ULL) + b;
	  g_ref_bus.m->mem[a] = sm0->mem[a];
	}
	++g_m68k_rom_wbs;
	++n_stores;
      }
      else if(tb->mem_req_opcode == 7) { /* store line */
	for(int i = 0; i < 4; i++) {
	  uint32_t ea = (tb->mem_req_addr + 4*i) & (~0U);
	  perform_word_store(s, ea, m, tb->mem_req_store_data[i]);
	}
	++n_stores;
      }
      tb->mem_rsp_valid = 1;
    }

    tb->clk = 0;
    tb->eval();
    ++globals::cycle;
  }

  tb->final();
  t0 = timestamp() - t0;
  if(g_m68k_board != nullptr) {
    if(fb_every != 0) {
      fb_dump(sm0, fb_geom, fb_dir, globals::cycle, g_ref ? g_ref->icnt() : 0);
      std::cout << "fb: " << g_fb_frames << " frames written to " << fb_dir << ", " << g_fb_skipped << " unchanged skipped\n";
    }
    rerun_hist_print();
    /* B3-B8: however the run ended */
    std::cout << "M68K Q800 RUN: " << n_checks << " instructions checked in " << globals::cycle << " cycles ("
	      << (globals::cycle ? static_cast<double>(n_checks) / globals::cycle : 0.0) << " per cycle), reference at instruction "
	      << g_ref->icnt() << ", " << g_m68k_gflow_reruns << " serialized re-runs, " << g_m68k_misal_reruns
	      << " misaligned re-runs, " << g_m68k_dev_nreads
	      << " device reads (" << g_m68k_dev_buserrs << " bus errors), " << g_m68k_dev_nwrites << " device writes, " << m68k_irq_taken << " interrupts taken, "
	      << g_m68k_fp_insns << " FPU instructions, " << g_m68k_xpass << " line crossers in two l1d passes, "
	      << g_m68k_stops << " stops (" << g_m68k_idle_warps << " idle warps)\n";
    std::cout << "M68K RSTO: " << rsto_n << " pulses, " << rsto_short << " short of 512, " << rsto_min << " to " << rsto_max << " cycles\n";
    std::cout << "M68K Q800 DMA: " << g_m68k_dma_rd << " bytes read, " << g_m68k_dma_wr << " bytes written, "
	      << g_snoops << " lines snooped, " << g_dma_lines.size() << " still queued, " << g_m68k_dma_hold
	      << " device reads retried\n";
    print_m68k_itlb();
    std::cout << "M68K FE: " << fe68k::stats().insns << " instructions, " << fe68k::stats().fuops
	      << " field uops delivered\n";
    std::cout << "M68K BP: " << fe68k::bp_summary() << "\n" << fe68k::mcent_lines();
    std::cout << "M68K ATC: " << g_m68k_atc_fills << " ATC fills checked, " << g_m68k_atc_fill_bad << " mismatched, "
	      << g_m68k_um_checked << " fill walks' U/M checked, " << g_m68k_um_bad << " mismatched\n";
  }

  if(!incorrect) {
    std::ofstream out(log_name);
    /* everything below the warm-up line is measured from it (w0 is zero without one) */
    const uint64_t m_cycles = globals::cycle - w0.cycle, m_insns = insns_retired - w0.insns;
    if(warmup != 0) {
      out << "warmup = " << warmup << " insns, " << w0.cycle << " cycles\n";
    }
    out << "n_mispredicts = " << (n_mispredicts - w0.mispredicts)
	<<  ", cycles = " << m_cycles
	<< ", insns = " << m_insns
	<< ", n_checks = " << n_checks
	<< "\n";
    out << static_cast<double>(m_insns) / m_cycles << " insn per cycle\n";
    double avg_inflight = 0, sum = 0;
    for(int i = 0; i < 32; i++) {
      if(inflight[i] == 0) continue;
      avg_inflight += i * inflight[i];
      sum += inflight[i];
      //printf("inflight[%d] = %lu\n", i, inflight[i]);
    }
    avg_inflight /= sum;
    out << insns_retired << " insns retired\n";

  
    out << "avg insns in ROB = " << avg_inflight
	      << ", max inflight = " << max_inflight << "\n";
  

    out << "l1d cache hits = " << (tb->l1d_cache_hits - w0.l1d_hits) << "\n";
    out << "l1d cache accesses = " << (tb->l1d_cache_accesses - w0.l1d_acc) << "\n";
    out << "l1d hit rate = "
	      << 100.0 *(static_cast<double>(tb->l1d_cache_hits - w0.l1d_hits) / (tb->l1d_cache_accesses - w0.l1d_acc))
	      << "\n";
    out << "l1i cache hits = " << tb->l1i_cache_hits << "\n";
    out << "l1i cache accesses = " << tb->l1i_cache_accesses << "\n";
    out << "l1i hit rate = "
	      << 100.0 *(static_cast<double>(tb->l1i_cache_hits) / tb->l1i_cache_accesses)
	      << "\n";

    out << "l2 cache hits = " << (tb->l2_cache_hits - w0.l2_hits) << "\n";
    out << "l2 cache accesses = " << (tb->l2_cache_accesses - w0.l2_acc) << "\n";


    out << "branch mispredict rate = "
	      << (static_cast<double>(n_mispredicts)/n_branches)*100.0
	      << "\n";

    out << "mispredicts per kiloinsn = "
	      << (static_cast<double>(n_mispredicts - w0.mispredicts) / m_insns) * 1000.0
	      << "\n";
    out << n_flush_cycles << " cycles spent flushing caches\n";
    out << (n_loads - w0.loads) << " cache line loads\n";
    out << (n_stores - w0.stores) << " cache line stores\n";
    out << l1d_misses << " l1d misses\n";
    out << l1d_insns << " insns access the l1d\n";

    uint64_t total_fetch = 0, total_fetch_cycles = 0;
    for(int i = 0; i < 5; i++) {
      //out << "n_fetch[" << i << "] = " << n_fetch[i] << "\n";
      total_fetch_cycles += n_fetch[i];
      total_fetch += n_fetch[i] * i;
    }
    out << "avg fetch = " << static_cast<double>(total_fetch) / total_fetch_cycles << "\n";
    out << "resteer bubble = " << n_resteer_bubble << "\n";
    out << "front-end queues full = " << n_fq_full << "\n";
    double total_fetch_cap = 0.0;

  
    // for(int i = 0; i < 3; i++) {
    //   out << "uq_full[" << i << "] = " << n_uq_full[i] << "\n";
    // }
    // for(int i = 0; i < 3; i++) {
    //   out << "alloc[" << i << "] = " << n_alloc[i] << "\n";
    // }
    out << n_int_exec[0] << " cycles where int exec queue is not empty\n";
    out << n_int_exec[1] << " cycles where int exec queue dispatches\n";
    out << n_mem_exec[0] << " cycles where mem exec queue is not empty\n";
    out << n_mem_exec[1] << " cycles where mem exec queue dispatches\n";
    out << n_mem_exec[2] << " cycles where mem exec queue is blocked by a store\n";

    out << q_full[0] << " cycles with int queue full\n";
    out << q_full[1] << " cycles with mem queue full\n";
    out << dq_empty  << " cycles with an empty decode queue\n";
    out << uq_full   << " cycles with a  full uop queue\n";
    out << n_active << " cycles where the machine is in active state\n";
    out << rob_full << " cycles where the rob is full\n";
  
    //for(int i = 0; i < 3; i++) {
    //out << "insn ready " << i
    //		<< " "
    //<< n_rdy[i] << "\n";
    //}
    double avg_restart = 0.0;
    uint64_t total_restart = 0, accum_restart = 0;
    for(auto &p : restart_distribution) {
      avg_restart += (p.first * p.second);
      total_restart += p.second;
    }
    for(auto &p : restart_distribution) {
      accum_restart += p.second;
      if(accum_restart >= (total_restart/2)) {
	out << p.first << " median flush cycles\n";
	break;
      }
    }
    if(total_restart != 0) {
      out << avg_restart << " cycles spent in pipeline flush\n";
      avg_restart /= total_restart;
      out << total_restart << " times pipeline was flushed\n";
      out << avg_restart << " cycles to flush on avg\n";
      out << restart_distribution.begin()->first << " min cycles to flush\n";
      out << restart_distribution.rbegin()->first << " max cycles to flush\n";
    }
    
    double avg_ds_restart = 0.0;
    uint64_t total_ds_restart = 0, accum_ds_restart = 0;
    for(auto &p : restart_ds_distribution) {
      avg_ds_restart += (p.first * p.second);
      total_ds_restart += p.second;
    }
    for(auto &p : restart_ds_distribution) {
      accum_ds_restart += p.second;
      if(accum_ds_restart >= (total_ds_restart/2)) {
	out << p.first << " median mispredict drain cycles\n";
	break;
      }
    }
    if(total_ds_restart != 0) {
      out << avg_ds_restart << " cycles spent in mispredict drain\n";
      avg_ds_restart /= total_ds_restart;
      out << avg_ds_restart << " mispredict drain cycles on avg\n";
      out << restart_ds_distribution.begin()->first << " min mispredict drain cycles\n";
      out << restart_ds_distribution.rbegin()->first << " max mispredict drain cycles\n";
    }
    for(auto &p : fault_distribution) {
      out << p.first << " faults inflight, " << p.second << " times\n";
    }
    for(auto &p : branch_distribution) {
      out << p.first << " branches inflight, " << p.second << " times\n";
    }
    for(auto &p : fault_to_restart_distribution) {
      out << p.first << " cycles before restart, " << p.second << " times\n";
    }
    dump_histo(branch_name, mispredicts, s);
    uint64_t total_pushout = 0;
    for(auto &p : pushout_histo) {
      total_pushout += p.second;
    }
    out << total_pushout << " cycles of pushout\n";
    dump_histo(pushout_name, pushout_histo, s);

    /* TIP dump (rv64core-format: PC:disasm,cycles,per-kiloinsn), sorted desc */
    {
      double tip_total = 0.0;
      for(auto &p : tip_map) { tip_total += p.second; }
      std::cout << "tip cycles  = " << tip_total << "\n";
      std::vector<std::pair<uint64_t,double>> tv(tip_map.begin(), tip_map.end());
      std::sort(tv.begin(), tv.end(), [](const std::pair<uint64_t,double> &a, const std::pair<uint64_t,double> &b){ return a.second > b.second; });
      std::ofstream tf("tip.txt");
      for(auto &p : tv) {
	uint32_t pc = static_cast<uint32_t>(p.first);
	tf << std::hex << p.first << std::dec << ":"
	   << getAsmString(insn_at(pc, s), pc) << ","
	   << p.second << ","
	   << (insns_retired ? (p.second / insns_retired) * 1000.0 : 0.0) << "\n";
      }
      tf.close();
    }
    /* the m68k CPI breakdown (m68k_tests/cpi_report.py reads these) */
    if(g_m68k) {
      double cyc = 0.0;
      for(int m = 0; m < 2; m++) for(int c = 0; c < CPI_N; c++) cyc += cpi_cat[m][c];
      std::ofstream cf("cpi.txt");
      cf << "cycles " << static_cast<uint64_t>(cyc + 0.5) << "\n";
      cf << "insns68k " << n_checks << "\n";
      cf << "uops68k " << cpi_uops[0] << "\nuopsmc " << cpi_uops[1] << "\n";
      cf << "ipc " << (cyc > 0 ? n_checks / cyc : 0.0) << "\n";
      cf << "upc " << (cyc > 0 ? (cpi_uops[0] + cpi_uops[1]) / cyc : 0.0) << "\n";
      for(int c = 0; c < CPI_N; c++) {
	cf << "cat " << CPI_NAME[c] << " " << cpi_cat[0][c] << " " << cpi_cat[1][c] << "\n";
      }
      cf.close();
      std::vector<std::pair<uint32_t, double>> v(cpi_tip68k.begin(), cpi_tip68k.end());
      std::sort(v.begin(), v.end(), [](const auto &a, const auto &b) { return a.second > b.second; });
      std::ofstream gf("cpi68k.txt");   /* pc cycles <category cycles...> ; disassembly */
      for(size_t i = 0; i < v.size() and i < 2000; i++) {
	gf << std::hex << v[i].first << std::dec << " " << v[i].second;
	for(int c = 0; c < CPI_N; c++) gf << " " << cpi_cat68k[v[i].first][c];
	gf << " ; " << m68k_dis(v[i].first) << "\n";
      }
      gf.close();
      std::ofstream mf("cpimc.txt");    /* millicode pc cycles entries */
      for(auto &p : cpi_tip) {
	if(p.first >> 32) {
	  const uint32_t pc = static_cast<uint32_t>(p.first);
	  auto e = cpi_mcent.find(pc);
	  mf << std::hex << pc << std::dec << " " << p.second << " " << (e == cpi_mcent.end() ? 0 : e->second) << "\n";
	}
      }
      for(auto &e : cpi_mcent) {
	if(cpi_tip.count((1ULL << 32) | e.first) == 0) {
	  mf << std::hex << e.first << std::dec << " 0 " << e.second << "\n";
	}
      }
      mf.close();
    }

    //std::ofstream branch_info("retire_info.csv");
    uint64_t total_retire = 0, total_cycle = 0;
    for(auto &p : retire_map) {
      total_retire += p.second;
    }
    for(auto &p : retire_map) {
      //branch_info << p.first << "," << p.second << "," << static_cast<double>(p.second) / total_retire << "\n";
      total_cycle += (p.first * p.second);
    }
    //branch_info.close();
    int median_int_rdy;
    double avg_int_rdy = histo_mean_median(int_sched_rdy_map, median_int_rdy);
    out << "avg int rdy insn = " << avg_int_rdy << "\n";
    out << "median int rdy insn = " << median_int_rdy << "\n";
    
    int median_mem_lat = 0;
    double avg_mem_lat = histo_mean_median(mem_lat_map, median_mem_lat);
    out << "avg mem alloc to complete = " << avg_mem_lat << "\n";
    out << "median mem alloc to complete = " << median_mem_lat << "\n";

    avg_mem_lat = histo_mean_median(non_mem_lat_map, median_mem_lat);
    out << "avg non-mem alloc to complete = " << avg_mem_lat << "\n";
    out << "median non-mem alloc to complete = " << median_mem_lat << "\n";

    
    out << "l1d_reqs = " << l1d_reqs << "\n";
    out << "l1d_acks = " << l1d_acks << "\n";
    out << "l1d_stores = " << l1d_stores << "\n";
    out << "l1d tput = " << (static_cast<double>(l1d_acks) /l1d_reqs) << "\n";
    
    //for(auto &p :block_distribution) {
    //out << p.first << "," << p.second << "\n";
    //}
    for(int i = 1; i < 8; i++) {
      if(l1d_stall_reasons[i] != 0) {
	out << l1d_stall_reasons[i] << " " << l1d_stall_str[i] << "\n";
      }
    }
    std::cout << "total_retire = " << total_retire << "\n";
    std::cout << "total_cycle  = " << total_cycle << "\n";
    std::cout << "total ipc    = " << static_cast<double>(total_retire) / total_cycle << "\n";
#ifdef STORE_CHECK
    std::cout << "stores checked = " << g_stores_checked << " (unmatched: ISS " << g_iss_stores.size()
	      << ", RTL " << g_rtl_stores.size() << ")\n";
#endif
    /* L1D/L1I/L2 access+hit counters (l1d.sv).  Tied off at the henry_soc level,
     * so nothing has ever read them -- print here to establish WHAT THEY COUNT
     * before wiring them to AXI regs. */
    std::cout << "[ctr] l1d acc=" << tb->l1d_cache_accesses << " hit=" << tb->l1d_cache_hits;
    if(tb->l1d_cache_accesses) std::cout << " (" << (100.0*tb->l1d_cache_hits)/tb->l1d_cache_accesses << "%)";
    std::cout << "\n[ctr] l1i acc=" << tb->l1i_cache_accesses << " hit=" << tb->l1i_cache_hits;
    std::cout << "\n[ctr] l2  acc=" << tb->l2_cache_accesses  << " hit=" << tb->l2_cache_hits << "\n";
    if(topdown::enabled) {
      topdown_report();
    }

    out.close();
  }
  else {
    std::cout << "instructions retired = " << insns_retired << "\n";
  /* L1D/L1I/L2 access+hit counters (l1d.sv r_cache_accesses/r_cache_hits).  These
   * have never been read by anything -- they are tied off at the henry_soc level
   * -- so print them here to establish WHAT THEY COUNT before anyone wires them
   * to AXI regs and draws conclusions from them. */
  std::cout << "[ctr] l1d_accesses = " << tb->l1d_cache_accesses
            << "  l1d_hits = " << tb->l1d_cache_hits;
  if(tb->l1d_cache_accesses) {
    std::cout << "  (" << (100.0*tb->l1d_cache_hits)/tb->l1d_cache_accesses << "% hit)";
  }
  std::cout << "\n[ctr] l1i_accesses = " << tb->l1i_cache_accesses
            << "  l1i_hits = " << tb->l1i_cache_hits << "\n";
  std::cout << "[ctr] l2_accesses  = " << tb->l2_cache_accesses
            << "  l2_hits  = " << tb->l2_cache_hits << "\n";
  }
  
  /* the checks with no failure of their own: how much they saw */
  std::cout << "tlb fills checked = " << g_tlb_fills << ", mismatched = " << g_tlb_fill_bad << "\n";
  std::cout << "dma line snoops = " << g_snoops << " (" << g_dma_lines.size() << " still queued)\n";
  std::cout << "simulation took " << t0 << " seconds, " << (insns_retired/t0)
	    << " insns per second\n";



  delete s;
  delete ss;
  if(pl) {
    delete pl;
  }
  stopCapstone();
  if(not incorrect and not program_ended) {
    /* the run hit a limit (cycles, instructions) before the program ended */
    std::cout << "FAIL: no stop: the run ended at a limit\n";
    return 2;
  }
  return incorrect ? -1 : (clean_fault_stop ? 3 : EXIT_SUCCESS);
}
