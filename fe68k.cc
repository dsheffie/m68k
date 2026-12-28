/* The C++ 68k front end: the model behind fe.sv (docs/FE68K.md).
 *
 * Clocked once a cycle by fe68k_tick with the signals a hardware front end
 * sees (fe.sv lists them); its outputs (fe68k_out) are registered there.
 * It reaches memory only through the fetch port (request a 16-byte line,
 * the response comes back later with the same tag), and the back end only
 * through the lane acks, the queue clear, decode active / hold, the restart
 * and the core's retire-time branch report (branch_pc_valid and the rest).
 *
 * Pipeline:
 *   fetch   one fetch block a cycle from the fetch pc, from the L1I (S6:
 *           4 KB, 4-way, 16-byte lines with predecode, l1i_line below): a
 *           hit gives the line now, a miss requests it over the fetch port
 *           (at most FETCH_OUTSTANDING in flight, FETCH_AHEAD bytes
 *           buffered; the fill installs the line and its predecode).  The
 *           block is predicted as it is fetched (below; on a hit the
 *           predecode adds predictions where the BTB has none, pd_scan): it
 *           ends at its line's end, or at a predicted-taken branch's end,
 *           and the next block starts at the line's end or at the predicted
 *           target.  A restart flushes the blocks, bumps the tag and
 *           refetches; an I-cache invalidate (CPUSH / CINV) drops lines and
 *           their predecode and holds fetch until the restart that follows.
 *   decode  up to DECODE_WIDTH instructions a cycle from the blocks' bytes,
 *           in order: the opword and the first extension word (select_flow's
 *           second-level XSEL decode may read it), then the instruction's
 *           ilen bytes.  The flow comes from uisa_model::select_flow (the
 *           uisa tree's generated tables); each flow uop's G_XREG / G_XREG2
 *           become the registers select_flow names, its immediate (ik / ioff)
 *           is resolved against the extension words (uisa_model::Machine::imm,
 *           the reference resolver, reading the blocks' bytes), and the flow
 *           is lowered (fe68k_scope.hh lower(): the guest-pc ops become core
 *           ops, decision 3, and each idx uop -- (d8,An,Xn), (d8,PC,Xn), the
 *           full formats -- expands from its extension word).  A full-format
 *           index word lengthens the instruction by its bd / od words
 *           (Machine::scan_full, the length decoder).  The uops carry pc = the instruction's address,
 *           npc = pc + ilen, eoi on the last, and on the branch (always the
 *           last uop) the prediction: taken, target and a bpu index.  Decode
 *           checks fetch's prediction against the instruction (below).
 *           A flow of more than FLOW_MAX core uops (S5: MOVEM, long index and
 *           bitfield forms; fe68k_scope.hh chunk_flow) goes out as several ICQ
 *           instructions at the 68k pc (eoi on each, insn_end on the last),
 *           through the long-flow sequencer queue (seqq), which feeds the uop
 *           queue as it drains; decode waits behind it.  A restart drops it.
 *   deliver two field lanes from the uop queue's head; pair = the two are one
 *           instruction.  The queue keeps the accepted uops of an instruction
 *           whose last uop has not been accepted, so a queue clear re-delivers
 *           the instruction from its first uop.
 * An instruction outside the slice (fe68k_scope.hh) is delivered as one
 * illegal uop at its pc (the core stops there when it is the oldest) and
 * decode stops until a restart; so does the end opword, as a halt uop.
 * S6: exceptions (enter_exc: raised at decode; lower_gfault: a routine's
 * gfault / gfaultr; the zero-divide assist: the back end's trap, the
 * instruction re-run as its routine) all run the uisa `exception` routine
 * within the instruction; a pending interrupt (be_irq_level) is entered at
 * a 68k instruction boundary in decode (never inside a routine or a long
 * flow) and acknowledged when its routine retires (docs/FE68K.md S6).
 *
 * Branch prediction (all of it front-end state):
 *   BTB      BTB_SETS x BTB_WAYS, indexed and tagged by the line holding a
 *            taken branch's last byte; an entry holds the branch's end (its
 *            npc: the fall-through, the full address), its last target and
 *            its class (fe68k_scope.hh BC_*: cond, uncond, call, ret, ind).
 *            Allocated by a taken branch at retire, replaced LRU.
 *   PHT      gshare: 2^LG_PHT 2-bit counters, index (end >> 1) ^ ghr, ghr the
 *            outcomes of the BTB-predicted conditional branches (GHR_LEN).
 *   RAS      RAS_DEPTH return addresses, circular (an overflow overwrites the
 *            oldest; an underflow predicts a stale entry).
 *   At fetch, the BTB entries of the block's line that end after its start
 *   are taken in order: a cond is predicted by the PHT (the ghr shifts), a
 *   call pushes its end, a ret pops its target, and the first predicted taken
 *   ends the block.  Each block keeps the history (ghr, RAS) from before its
 *   predictions, so decode can redo them.
 *   At decode: the instruction ending where fetch predicted a branch must be
 *   that branch (else the prediction is dropped and fetch goes on from the
 *   line's end: a "bogus" prediction), and a direct branch's predicted target
 *   is checked.  A direct unconditional jump or call that fetch did not
 *   predict, and a return, redirect fetch from decode (a return pops the RAS
 *   there).  Other branches without a fetch prediction go as not taken.
 *   Each delivered branch takes a bpu table entry (2^LG_BPU_TBL_SZ; the index
 *   rides with the uop to retire, as l1i.sv's does) recording what the front
 *   end knew: pc, npc, class, the PHT index and whether the ghr shifted.
 *   Training is from the core's retire-time branch report only (the bpu
 *   index names the entry): the BTB allocates / updates on a taken branch,
 *   the PHT counts the outcome, and a retired copy of the ghr and RAS follows
 *   the retired branches.  A restart (a mispredict restarts at retirement,
 *   after every older branch retired) reloads the speculative ghr and RAS
 *   from the retired copies: the RAS repair. */
#include "fe68k.hh"
#include "fe68k_scope.hh"
#include "uisa_iss.hh"

#include <algorithm>
#include <iterator>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <iostream>
#include <sstream>
#include <unordered_map>
#include <vector>

/* W6: the checker's ATC fill check (top.cc; fc_s bit 1 = the instruction ATC) */
extern "C" void m68k_atc_fill(int va, int fc_s, int pa, int attrs);

static bool ild_known(uint16_t op);   /* (N6a, below) */
extern "C" int fe68k_pd_probe(int op, int fill);   /* (N8f, below) */
static bool dvec_stable(uint16_t op);   /* (N7a, below) */
extern "C" int fe68k_mc_gfault_ok(int i);   /* (N7c, below) */
namespace fe68k {

namespace {

const int FETCH_OUTSTANDING = 4;
/* FETCH-L2: the fills in flight at the L2 port, of any stream (a redirected
 * one's stay until answered: the port answers in order), at most this many
 * (fe.sv's queue holds IFQ = 16) */
const size_t FETCH_FILLS_MAX = 8;
const uint32_t FETCH_AHEAD = 64;
const int DECODE_WIDTH = 2;
const size_t UOPQ_MAX = 8;
/* R1: a flow slot of the RTL uop sequencer (uop_seq.sv, machine.vh FLOW_MAX) */
const size_t FLOW_SLOT = 8;

/* the predictor */
const int LG_BTB_SETS = 8;
const int BTB_WAYS = 4;
const int LG_PHT = 12;
const int GHR_LEN = 48;   /* TAGE's longest table; gshare uses the low LG_PHT bits */
const int RAS_DEPTH = 8;
const int BPU_TBL = 64;   /* machine.vh LG_BPU_TBL_SZ = 6 */

struct fuop {
  uint16_t op;
  uint8_t rd, rs1, rs2;
  uint32_t imm, pc, npc;
  bool eoi;
  bool pred;
  uint32_t ptgt;
  uint8_t bpu;
  bool rewound;
  bool mc = false;    /* uop.vh mc: pc / npc are millicode addresses */
  bool end = false;   /* uop.vh insn_end: the 68k instruction ends here */
  /* the pipetrace tag (0: none yet): given when the uop is first presented
   * on a lane (fe68k_out FO_TAG), carried as the uop's raw_insn (a
   * Verilator-only debug field; the checker reads raw_insn only in uisa
   * mode: its low half), and looked up at retire (uop_text).  64 bits, so
   * it never wraps: the RTL's tag + step of a record's later uops must stay
   * the model's (a Linux boot passes 2^32 uops) */
  uint64_t tag = 0;
  /* S6, for the harness (the checker; no interface signal): an interrupt
   * routine's gexit carries the level it took (top.cc presents that level
   * to the reference for the step this gexit ends) */
  uint8_t irq = 0;
  /* S7: the folded base update (fe68k_scope.hh fold_bwb; FO_BWB) */
  bool bwb = false;
  int16_t binc = 0;
  /* MA: a byte piece of a split misaligned access (fe68k_scope.hh
   * split_mis; FO_BWB bits 20:17, uop.vh mis) */
  uint8_t mis = 0;
  /* W6: a fetch-fault uop (FO_BWB bit 21; imm the faulting word's VA) and
   * its FC's S (bit 22) */
  bool ifault = false;
  bool isup = false;
  /* B5: this uop ends a STOP (its routine's gexit) or is the reset sequence
   * of a checkpoint taken during STOP (FO_BWB bit 23, uop.vh m68k_stop) */
  bool stop = false;
  /* the millicode switch latency: the first uop of a ROM start's entry
   * sequence (set_mc_lat): the start waits until no uop is ahead of it */
  bool mc_head = false;
  bool alloc = false;   /* N1: it took a bpu index (alloc_bpu): the hand-over's counter moves past it */
  /* N2b: on a routine's first uop (mc_head), its record's flags for the
   * RTL's record queue: a STOP's, an SSW patch's (fe.sv r_rq_*) */
  bool rec_stop = false, rec_fix = false;
  bool no_kf = false;   /* N5g: a MOVEM's uop: the known values (kfile) skip it */
  /* N7a: a routine's first uop: its record's vector (-1: none); set_vec, the
   * uop lowers a gfault: the record's vector is this (fe.sv r_rq) */
  int16_t rec_vec = -1;
  bool set_vec = false;
  uint64_t rid = 0;     /* N7g: the record a routine's first uop or a gfault's belongs to */
  bool rec_retk = false;
  /* N7d: the record's resume pc (npc, after a steer), for the RTL's record
   * queue: on a routine's first uop, or (set_npc) a gfault's steer */
  uint32_t rec_npc = 0;
  bool set_npc = false;
  /* N7e: the record's exception-return-stack role: an exception or
   * interrupt routine (rec_exc: its gexit pushes rec_ers, the pc it
   * stacked if decode knew it, else 0) or RTE's (rec_rte) */
  bool rec_exc = false, rec_rte = false;
  uint32_t rec_ers = 0;
  uint32_t rec_ras = 0;   /* N8d: a line-A routine's RAS push (its gexit's retire pushes it; 0 none) */
  uint8_t rec_irq = 0;   /* N8b: an interrupt routine's level (its gexit's retire acknowledges it) */
  /* PLA slice: the instruction is handed to the sequencer as a record (its
   * opword and extension words, the words at pc + 2 .. pc + 9: pw[0] at
   * pc + 2), the RTL expanding it from the PLA ROM (pla68k_rows.sv); the
   * same on each uop of the instruction */
  bool pla = false;
  uint16_t popw = 0;
  uint16_t pw[4] = {0, 0, 0, 0};
  /* a front-end system piece, not slow-path work: the reset sequence (S4,
   * what a hardware front end's reset logic does) or a decode stop (the end
   * opword's halt, an out-of-slice stop).  PLA-only mode lets it through
   * (fe68k_hand 22, dec68k.sv pla_only) */
  bool sys = false;
  int frec = -1;   /* R1: its fetch record (uop.vh frec; index and wrap bit), -1 none (after the
		      * aggregate-initialized members) */
};

static bool g_mc_crack = false;
/* the millicode switch latency (set_mc_lat).  The hardware's slow-path
 * sequencer (FE68K_RTL.md, R2) is started by decoder 0, so it starts only
 * once the instruction is at the head of the raw instruction queue, with
 * everything older written to the core's queue.  It then loads the uPC from
 * the PLA map's entry and reads the ROM (synchronous): g_mc_start cycles
 * after reaching the head, the first word decodes.  A taken branch, call or
 * return inside a routine re-addresses the ROM: g_mc_taken cycles.  The
 * entry sequence's uops (the entry registers) need only the instruction's
 * own fields, so they go out while the ROM is read.  The defaults are the
 * estimate for a uPC load plus a one-cycle ROM: start 1 (the model's
 * hand-over to dec68k already stands for the ROM read and uisa decode),
 * taken 1.  start < 0: no gating, no wait (the model's old timing) */
static int g_mc_start = 1, g_mc_taken = 1;
/* measurement: retired millicode instructions by routine entry (MCENT lines at exit) */
static std::map<int32_t, uint64_t> g_mc_ent_retired;
/* the core uops a field uop becomes (uisa_uop.sv): a writeback store is two
 * (wb_op; no base-update folding), and with --crack 2 / 4 a millicode word's
 * guest access (CRACK_LD / CRACK_ST: counted for any millicode uop, at most);
 * anything else one */
static inline size_t core_uops(const fuop &u) {
  return ((u.op >= uisa::UISA_ST_8_PRE_H and u.op <= uisa::UISA_ST_32_POST_GA) or (g_mc_crack and u.mc)) ? 2 : 1;
}
/* 4-uop decode (docs/FE68K_RTL.md): the most core uops one queue entry may
 * carry (decoder 0's capacity) */
const size_t ENTRY_CORE_MAX = 4;

/* S7: base-update folding (top.cc --no-fold turns it off; fe.sv no_fold
 * then cracks writeback stores again) */
static bool g_fold = true;
/* N9 step 2: low68k.sv lowers at most this many PLA rows in one cycle (NI) */
static constexpr int LOW_NI = 6;
/* MA: top.cc --crack 2 / 4 (fe.sv mc_crack: a millicode word's guest
 * load or store becomes two core uops): a millicode word's split pieces are
 * then cut four to an ICQ instruction (at most 8 core uops, FLOW_MAX) */
static uint32_t g_reset_sr = 0x2700;   /* B8: set_reset_sr */
static bool g_reset_stopped = false;    /* B5: set_reset_stopped */

/* the pipetrace's tag table: the fields of the last TAG_TAB uops given a tag,
 * by tag (far more than the ROB and queues hold) */
const uint32_t TAG_TAB = 1u << 16;
static std::vector<fuop> g_tag_tab(TAG_TAB);
static uint64_t g_next_tag = 1;   /* 64 bits: never wraps */

/* the flow table (uisa build/uisa_flows.inc), for the PLA slice's
 * eligibility: the opword's own PLA flow, with no second-level decode */
namespace flows {
using uisa_model::uisa_fuop;
using uisa_model::UISA_PSEUDO_IDX;
#include "uisa_flows.inc"
}  // namespace flows
/* PLA slice: hand eligible instructions as records (top.cc --no-pla-hand) */
static bool g_pla_hand = true;

stop_info g_stop;
/* the pipetrace tag of a uop, given once */
static void tag_uop(fuop &u) {
  if(u.tag == 0) {
    u.tag = g_next_tag;
    ++g_next_tag;
    g_tag_tab[u.tag % TAG_TAB] = u;
  }
}
stats_t g_stats;
/* S5: the ICQ instructions of each long flow decoded, by its pc (for the
 * harness: top.cc counts restarts that land inside one) */
std::unordered_map<uint32_t, int> g_icq;

/* the speculative (or retired) predictor history: ghr and RAS */
struct hist_t {
  uint64_t ghr = 0;
  uint32_t ras[RAS_DEPTH] = {0};
  int tos = 0;
  int n = 0;   /* valid entries: past RAS_DEPTH pushes the oldest are lost, and a pop then reads one no call pushed */
  void shift(bool t) { ghr = ((ghr << 1) | (t ? 1u : 0u)) & ((1ull << GHR_LEN) - 1); }
  uint32_t top() const { return ras[tos]; }
  bool top_valid() const { return n > 0; }
  void push(uint32_t v) {
    tos = (tos + 1) % RAS_DEPTH;
    ras[tos] = v;
    n = std::min(n + 1, RAS_DEPTH);
  }
  uint32_t pop() {
    const uint32_t v = ras[tos];
    tos = (tos + RAS_DEPTH - 1) % RAS_DEPTH;
    n = std::max(n - 1, 0);
    return v;
  }
};

/* ---- the direction predictor: gshare (S6) or a mini-TAGE (l1i.sv's
 * geometry, machine.vh: a 2^14 bimodal base under two tagged tables of 2^10
 * entries on 16 and 48 bits of global history, 9-bit tags, 3-bit counters,
 * 2-bit useful counters).  Keyed by the branch's end address (68k) or its
 * millicode npc (mc, kept apart); a prediction keeps the history it used,
 * and the retire-time update recomputes the same indices from it.
 * (gshare was FE68K_BP=gshare's A/B; F3c's RTL is the TAGE alone) */
struct dirp_t {
  bool tage = true;
  /* gshare (S6): 2^LG_PHT 2-bit counters, index (addr >> 1) ^ ghr */
  uint8_t pht[1 << LG_PHT];
  /* TAGE */
  /* N9 step 3: one tagged table over the base (T2, on 48 bits, is gone) */
  static const int LG_BASE = 14, LG_T = 10, TAG_W = 9, NT = 1;
  static constexpr int HLEN[NT] = {16};
  uint8_t base[1 << LG_BASE];
  struct te {
    bool v = false;
    uint8_t slot = 0;  /* F3 line-keyed: the parcel of the line it predicts */
    uint16_t tag = 0;
    int8_t ctr = 0;    /* 3-bit signed: taken when >= 0 */
    uint8_t u = 0;     /* 2-bit useful */
  };
  te tab[NT][1 << LG_T];
  uint64_t updates = 0, allocs = 0, alloc_fails = 0, provider_hits[NT] = {0}, base_used = 0;
  /* F3: keyed by the line a branch ends in (its last byte's), the parcel
   * there a slot: the base holds 8 counters a line, a tagged entry names its
   * slot (superdupersparc l1i.sv's per-line mini-TAGE): one lookup a fetch
   * block, as the RTL makes it (bp68k.sv; F3a measured it against the end
   * address's key, FE68K.md) */
  bool line = true;
  dirp_t() {
    for(auto &c : pht) {
      c = 1;   /* weakly not taken */
    }
    for(auto &c : base) {
      c = 1;
    }
  }
  static uint32_t fold(uint64_t h, int len, int w) {
    h &= (len >= 64) ? ~0ull : ((1ull << len) - 1);
    uint32_t f = 0;
    for(int k = 0; k < len; k += w) {
      f ^= static_cast<uint32_t>(h & ((1ull << w) - 1));
      h >>= w;
    }
    return f & ((1u << w) - 1);
  }
  uint32_t key(uint32_t addr, bool mc) const {
    return (line ? ((addr - 1) >> 4) : (addr >> 1)) ^ (mc ? 0x2aaau : 0u);
  }
  int slot_of(uint32_t addr) const { return line ? static_cast<int>(((addr - 1) >> 1) & 7u) : 0; }
  int gidx(uint32_t addr, bool mc, uint64_t ghr) const {
    /* (the mode bit in the index: 68k and millicode branches do not alias) */
    return static_cast<int>(((addr >> 1) ^ static_cast<uint32_t>(ghr) ^ (mc ? (1u << (LG_PHT - 1)) : 0u)) &
			    ((1u << LG_PHT) - 1));
  }
  int tidx(int k, uint32_t kk, uint64_t ghr) const {
    return static_cast<int>((kk ^ (kk >> LG_T) ^ fold(ghr, HLEN[k], LG_T)) & ((1u << LG_T) - 1));
  }
  uint16_t ttag(int k, uint32_t kk, uint64_t ghr) const {
    return static_cast<uint16_t>((kk ^ fold(ghr, HLEN[k], TAG_W) ^ (fold(ghr, HLEN[k], TAG_W - 1) << 1)) &
				 ((1u << TAG_W) - 1));
  }
  int bidx(uint32_t kk, int sl) const {
    return line ? static_cast<int>(((kk << 3) | static_cast<uint32_t>(sl)) & ((1u << LG_BASE) - 1))
		: static_cast<int>(kk & ((1u << LG_BASE) - 1));
  }
  /* the provider (the longest table that hits, -1: the base) and the
   * alternate prediction under it */
  int provider(uint32_t kk, int sl, uint64_t ghr, bool &alt) const {
    int p = -1;
    alt = base[bidx(kk, sl)] >= 2;
    for(int k = 0; k < NT; k++) {
      const te &e = tab[k][tidx(k, kk, ghr)];
      if(e.v and e.tag == ttag(k, kk, ghr) and e.slot == sl) {
	if(p >= 0) {
	  alt = tab[p][tidx(p, kk, ghr)].ctr >= 0;
	}
	p = k;
      }
    }
    return p;
  }
  bool predict(uint32_t addr, bool mc, uint64_t ghr) const {
    if(not tage) {
      return pht[gidx(addr, mc, ghr)] >= 2;
    }
    const uint32_t kk = key(addr, mc);
    const int sl = slot_of(addr);
    bool alt = false;
    const int p = provider(kk, sl, ghr, alt);
    return (p >= 0) ? tab[p][tidx(p, kk, ghr)].ctr >= 0 : alt;
  }
  void update(uint32_t addr, bool mc, uint64_t ghr, bool took) {
    ++updates;
    if(not tage) {
      uint8_t &c = pht[gidx(addr, mc, ghr)];
      c = took ? std::min<uint8_t>(c + 1, 3) : (c > 0 ? c - 1 : 0);
      return;
    }
    const uint32_t kk = key(addr, mc);
    const int sl = slot_of(addr);
    bool alt = false;
    const int p = provider(kk, sl, ghr, alt);
    const bool pred = (p >= 0) ? tab[p][tidx(p, kk, ghr)].ctr >= 0 : alt;
    if(p >= 0) {
      ++provider_hits[p];
      te &e = tab[p][tidx(p, kk, ghr)];
      e.ctr = took ? std::min<int8_t>(e.ctr + 1, 3) : std::max<int8_t>(e.ctr - 1, -4);
      if(pred != alt) {
	e.u = (pred == took) ? std::min<uint8_t>(e.u + 1, 3) : (e.u > 0 ? e.u - 1 : 0);
      }
    }
    else {
      ++base_used;
      uint8_t &c = base[bidx(kk, sl)];
      c = took ? std::min<uint8_t>(c + 1, 3) : (c > 0 ? c - 1 : 0);
    }
    /* a misprediction allocates in a longer table: the first with u 0, else
     * every longer table's u decays */
    if(pred != took and p < NT - 1) {
      bool done = false;
      for(int k = p + 1; k < NT and not done; k++) {
	te &e = tab[k][tidx(k, kk, ghr)];
	if(not e.v or e.u == 0) {
	  e.v = true;
	  e.slot = static_cast<uint8_t>(sl);
	  e.tag = ttag(k, kk, ghr);
	  e.ctr = took ? 0 : -1;
	  e.u = 0;
	  done = true;
	  ++allocs;
	}
      }
      if(not done) {
	++alloc_fails;
	for(int k = p + 1; k < NT; k++) {
	  te &e = tab[k][tidx(k, kk, ghr)];
	  e.u = e.u > 0 ? e.u - 1 : 0;
	}
      }
    }
    /* N9 step 3: no periodic ageing (r9999 l1i.sv's mini-TAGE): a failed
     * allocation's decay above is the only ageing, so u lives in the RAM row */
  }
};
constexpr int dirp_t::HLEN[dirp_t::NT];
dirp_t g_dirp;
/* F3: millicode's branches (predicted at decode, mspec's history) have a
 * predictor of their own: g_dirp is the 68k stream's, the shadow of the RTL
 * fetch unit's (bp68k.sv) */
dirp_t g_mdirp;

/* ---- the RAS's jump-returns: an RTS used as a jump (Mac OS's Toolbox trap
 * dispatcher writes the routine's address over a stack slot and RTSes to it)
 * pops an entry no call pushed, and misaligns the RAS for every return
 * after.  A tagless table of 2-bit counters, by the RTS's end address,
 * learns at retire whether its target was the retired RAS's top; one that
 * is not is predicted as an indirect jump (the BTB's target) and does not
 * pop.  FE68K_NO_JRET=1 turns it off (A/B runs) */
struct jret_t {
  static const int LG_N = 8;
  uint8_t c[1 << LG_N] = {0};
  bool on = true;
  uint64_t jumps = 0, rets = 0;
  jret_t() { on = getenv("FE68K_NO_JRET") == nullptr; }
  static int idx(uint32_t end) { return static_cast<int>((end >> 1) & ((1u << LG_N) - 1)); }
  bool jump(uint32_t end) const { return on and c[idx(end)] >= 2; }
  void train(uint32_t end, bool was_jump) {
    uint8_t &x = c[idx(end)];
    x = was_jump ? std::min<uint8_t>(x + 1, 3) : (x > 0 ? x - 1 : 0);
    ++(was_jump ? jumps : rets);
  }
};
jret_t g_jret;

/* ---- the indirect-target predictor: bp68k.sv's, this its shadow ----
 * A tagged table of targets for indirect jumps and calls (JMP / JSR through
 * a register or memory, an RTS the jump-return table calls a jump), keyed
 * as the TAGE is: by the line the branch ends in and the history at its
 * block's start (superdupersparc l1i.sv's mini-ITTAGE; FE68K.md measured the
 * history choices), an entry naming its slot.  1,024 entries, 12-bit tags,
 * a 2-bit confidence (it predicts when >= 1).  Fetch's lookup gives the
 * line's entry; a BTB way of an indirect branch at its slot takes its
 * target.  Retire trains it: a hit gains confidence when right, loses it
 * when wrong and is replaced at 0; a miss allocates only for a mispredicted
 * branch (an invalid or unconfident entry; else that entry loses
 * confidence) */
struct itp_t {
  static const int LG_N = 10, TAG_W = 12;
  struct ie {
    bool v = false;
    uint8_t slot = 0;
    uint16_t tag = 0;
    uint32_t target = 0;
    uint8_t ctr = 0;
  };
  ie tab[1 << LG_N];
  uint64_t updates = 0, allocs = 0;
  static uint32_t kk_of(uint32_t end) { return (end - 1) >> 4; }
  static int slot_of(uint32_t end) { return static_cast<int>(((end - 1) >> 1) & 7u); }
  static int idx(uint32_t kk, uint64_t h) {
    return static_cast<int>((kk ^ (kk >> LG_N) ^ dirp_t::fold(h, 48, LG_N)) & ((1u << LG_N) - 1));
  }
  static uint16_t tag(uint32_t kk, uint64_t h) {
    return static_cast<uint16_t>((kk ^ (kk >> 7) ^ (dirp_t::fold(h, 48, TAG_W - 1) << 1)) & ((1u << TAG_W) - 1));
  }
  /* the lookup for a line (its key kk): the entry, if confident */
  bool lookup(uint32_t kk, uint64_t h, int &slot, uint32_t &tgt) const {
    const ie &e = tab[idx(kk, h)];
    if(e.v and e.tag == tag(kk, h) and e.ctr >= 1) {
      slot = e.slot;
      tgt = e.target;
      return true;
    }
    return false;
  }
  void update(uint32_t end, uint64_t h, uint32_t target, bool mis) {
    ++updates;
    const uint32_t kk = kk_of(end);
    const int sl = slot_of(end);
    ie &e = tab[idx(kk, h)];
    if(e.v and e.tag == tag(kk, h) and e.slot == sl) {
      if(e.target == target) {
	e.ctr = std::min<uint8_t>(e.ctr + 1, 3);
      }
      else if(e.ctr > 0) {
	--e.ctr;
      }
      else {
	e.target = target;
	e.ctr = 1;
      }
      return;
    }
    if(not mis) {
      return;
    }
    if(not e.v or e.ctr == 0) {
      e.v = true;
      e.slot = static_cast<uint8_t>(sl);
      e.tag = tag(kk, h);
      e.target = target;
      e.ctr = 1;
      ++allocs;
    }
    else {
      --e.ctr;
    }
  }
};
itp_t g_itp;

/* a prediction fetch made in a block: the branch ending at end */
struct pred_rec {
  uint32_t end;
  int cls;
  bool taken;
  uint32_t target;
  int pht;                /* >= 0: a direction prediction was made (with ghr) */
  bool from_pd = false;   /* S6: from the predecode (a BTB miss), not the BTB */
  uint64_t ghr = 0;       /* the history the direction prediction used */
};

void apply(hist_t &h, const pred_rec &r) {
  switch(r.cls) {
  case BC_COND: h.shift(r.taken); break;
  case BC_CALL: h.push(r.end); break;
  case BC_RET: h.pop(); break;
  default: break;
  }
}

/* ---- S6: the L1I's predecode, per 16-bit parcel (AMD-style: computed when
 * a line is filled, from the line's bytes alone) ----
 *   len    the instruction's length in bytes if one starts at this parcel
 *          (the length decoder's: select_flow's ilen plus full-format
 *          index words; a millicode instruction's brief-format length,
 *          which its routine corrects for full-format EA words)
 *   inc    incomplete: the length (or the selection) depends on bytes outside
 *          the line, or the instruction is millicode with an indexed EA
 *          (its routine may find full-format words the predecoder does not
 *          resolve); len then means nothing
 *   cls    the branch class (PD_*)
 *   route  where decode sends it (PDR_*): a PLA flow of one ICQ
 *          instruction, a long flow (MOVEM's sequencer, the chunked flows of
 *          S5), a millicode routine, or neither (out of the slice, or an
 *          exception decode raises)
 * What uses each field: decode (len, inc, route: the second decode slot of a
 * cycle, decode_one's slot rule) and fetch (cls: predictions on a BTB miss,
 * fetch_block).  Every decision taken from predecode is checked against the
 * full decode, and a disagreement is a re-decode, never trusted. */
enum { PD_NONE = 0, PD_BCC, PD_BRA, PD_BSR, PD_JMP, PD_JSR, PD_RTS, PD_RTE, PD_DBCC, PD_TRAP, PD_TRAPCC, PD_NUM };
static const char *const PD_NAMES[PD_NUM] = {"none", "bcc", "bra", "bsr", "jmp", "jsr", "rts", "rte", "dbcc", "trap",
					     "trapcc"};
enum { PDR_PLA = 0, PDR_LONG, PDR_MC, PDR_OUT, PDR_NUM };
/* H2 (FE68K.md "H"): what the model owns at the decode pc (fe68k_gd_cmd
 * bits [45:39], fe.sv r_h2_own): an entry not yet handed from its uop
 * queue, a
 * long flow in its sequencer queue, millicode, no decode (not running, a
 * stop, a fetch fault out), an assist or uncached re-run armed at the pc,
 * an MA re-run, an interrupt taken at this boundary */
enum { H2_OWN_QUEUE = 1, H2_OWN_SEQ = 2, H2_OWN_MC = 4, H2_OWN_STOP = 8, H2_OWN_ARM = 16, H2_OWN_MIS = 32,
       H2_OWN_IRQ = 64 };
static const int H2_OWN_N = 7;
static const char *const H2_OWN_NAMES[H2_OWN_N] = {"queue", "sequencer", "millicode", "no decode", "armed", "MA",
						   "interrupt"};
/* what the tick's first 68k decode did: none (millicode, not running), took a
 * PLA record, took something else, waited for bytes, waited for room in the
 * uop queue, or held otherwise */
enum { H2_WHY_NONE = 0, H2_WHY_PLA, H2_WHY_OTHER, H2_WHY_BYTES, H2_WHY_QROOM, H2_WHY_HELD, H2_WHY_LEAVE, H2_WHY_N };
static const char *const H2_WHY_NAMES[H2_WHY_N] = {"none", "a PLA record", "another flow", "bytes", "uop queue room",
						   "held", "left to the RTL"};
/* D1: what moved the decode pc in a tick (fe68k_gd_cmd) */
enum { DPE_NONE = 0, DPE_TAKE, DPE_RESTART, DPE_MC_RESTART, DPE_STEER, DPE_MC_ENTRY, DPE_UNCLEAN, DPE_NUM };
static const char *const PDR_NAMES[PDR_NUM] = {"pla", "long", "millicode", "out"};
struct pd_t {
  uint8_t len = 0;
  bool inc = true;
  uint8_t cls = PD_NONE;
  uint8_t route = PDR_OUT;
};

struct fblock {
  uint32_t line = 0, start = 0, end = 0;   /* bytes [start, end) of line */
  bool taken = false;                      /* it ends in a predicted-taken branch ... */
  uint32_t target = 0;                     /* ... to here */
  std::vector<pred_rec> recs;
  hist_t before;                           /* the history before recs */
  bool filled = false;
  uint64_t made = 0;                       /* F4c's measurement: the tick fetch made it */
  uint8_t b[16] = {0};
  int frec = -1;                           /* R1: its fetch record (fetch68k.sv; index and wrap bit) */
  /* W6: the line's physical address (the L1I's tag and the fetch port's
   * address), and a block of a page whose walk faulted (no bytes: decode
   * raises the fetch fault on the instruction that needs it) */
  uint32_t pa = 0;
  bool fault = false;
  /* the line is cache-inhibited (an ITT's or the page's CM 1x): fetched
   * uncached, never from or into the L1I, its bytes used by this block alone
   * (r9999 / superdupersparc l1i.sv: an uncached fill is used once) */
  bool nc = false;
};

/* ---- S6: the L1I ----
 * 4 KB, 4-way set associative, 16-byte lines (the 68040's organisation),
 * LRU; physically indexed and tagged (W6: by the ITLB's translation).  A line holds
 * its bytes and their predecode.  Filled over the fetch port (fe.sv,
 * FETCH_LAT cycles) on a miss; a hit gives the line to fetch the cycle it is
 * looked up (decode sees it the next cycle).  Not coherent with stores (the
 * 68040's contract): CPUSH / CINV of the I-cache (the invalidate port)
 * drops lines and their predecode. */
const int L1I_SETS = 64, L1I_WAYS = 4;
struct l1i_line {
  bool v = false;
  uint32_t line = 0;                       /* the line's physical address (its tag and index) */
  uint32_t lru = 0;
  uint8_t b[16] = {0};
};

struct btb_e {
  bool v = false;
  bool mc = false;   /* a millicode branch's (decision 5: the spaces overlap) */
  uint32_t end = 0, target = 0;
  int cls = BC_NONE;
};

struct bpu_e {
  bool v = false;
  bool mc = false;       /* a millicode branch */
  uint32_t pc = 0, npc = 0;
  int cls = BC_NONE;
  int pht = -1;          /* >= 0: fetch predicted its direction, with ghr (-1: none) */
  uint64_t ghr = 0;
  bool rts = false;      /* an RTS-like return (a gjr through a value from a7): jret learns from it */
  uint32_t ras_push = 0; /* a gexit's: the line-A entry's RAS push, into the retired RAS */
  bool shifted = false;  /* fetch shifted the ghr for it */
  bool btb = false;      /* fetch predicted it (a BTB hit) */
  /* S6, a gexit's: the exception vector its routine entered (-1: none; the
   * vector-target cache learns the handler from it), the interrupt level it
   * took (the acknowledge at its retirement), and the exception return stack
   * (ERS) operation its decode made: push the return pc (an exception or
   * interrupt), or pop (RTE) */
  int vec = -1;
  int irq = 0;
  int ers = 0;           /* +1 push ers_val, -1 pop */
  uint32_t ers_val = 0;
  /* the indirect-target predictor: an indirect branch's, the history its
   * lookup used, and the target the front end predicted */
  bool ind = false;
  uint64_t ith = 0;
  uint32_t ptgt = 0;
  bool ppred = false;

};

/* S6: the exception return stack -- the pc an exception or interrupt stacks,
 * for RTE's prediction (an RAS for exceptions) */
const int ERS_DEPTH = 8;
struct ers_t {
  uint32_t v[ERS_DEPTH] = {0};
  int tos = 0;
  void push(uint32_t x) {
    tos = (tos + 1) % ERS_DEPTH;
    v[tos] = x;
  }
  uint32_t pop() {
    const uint32_t x = v[tos];
    tos = (tos + ERS_DEPTH - 1) % ERS_DEPTH;
    return x;
  }
};

/* the predecoder's view of a line: its 16 bytes; a read outside them gives
 * zeros and is noted (the length or the selection then depends on bytes the
 * predecoder does not have: incomplete) */
struct line_mem : uisa_model::Mem {
  uint32_t line = 0;
  const uint8_t *b = nullptr;
  bool beyond = false;
  bool ifetch(uint32_t addr, int n, uint32_t &v) override {
    v = 0;
    for(int i = 0; i < n; i++) {
      const uint32_t off = addr + static_cast<uint32_t>(i) - line;
      uint8_t x = 0;
      if(off < 16) {
	x = b[off];
      }
      else {
	beyond = true;
      }
      v = (v << 8) | x;
    }
    return true;
  }
  bool load(int, uint32_t, int, uint32_t &v) override {
    v = 0;
    return false;
  }
  void store(int, uint32_t, int, uint32_t) override {}
  uint32_t probe(int, uint32_t, bool) override { return 0; }
};

/* the predecode class of a decoded instruction: its lowered branch class
 * (BC_*) or its routine, and the opword */
static uint8_t pd_class(uint16_t op, int route, int32_t mc_entry, int cls) {
  if(route == PDR_MC) {
    const uint32_t e = static_cast<uint32_t>(mc_entry);
    if(e == MC_SYM_rte) return PD_RTE;
    if(e == MC_SYM_trap or e == MC_SYM_illegal_insn or e == MC_SYM_line_a) return PD_TRAP;
    if(e == MC_SYM_trapv or e == MC_SYM_trapcc) return PD_TRAPCC;
    return PD_NONE;
  }
  switch(cls) {
  case BC_COND: return ((op & 0xf0f8) == 0x50c8) ? PD_DBCC : PD_BCC;
  case BC_UNCOND: return ((op & 0xff00) == 0x6000) ? PD_BRA : PD_JMP;
  case BC_CALL: return ((op & 0xff00) == 0x6100) ? PD_BSR : PD_JSR;
  case BC_RET: return PD_RTS;
  case BC_IND: return PD_JMP;
  default: return PD_NONE;
  }
}

/* B5: STOP #imm runs as MOVE #imm,SR (millicode to_sr: the privilege check,
 * set_sr from the extension word, the same 4-byte length); its gexit carries
 * fuop.stop and the core waits in STOPPED once it retires.  q800sim's
 * STOP fetches its extension word before the privilege check (decode_one's
 * priv_first keeps the real opword for that) */
static const uint16_t STOP_OPWORD = 0x4e72;
static inline uint16_t stop_as_move_sr(uint16_t op) { return (op == STOP_OPWORD) ? 0x46fc : op; }

/* H1 (FE68K.md "H"): a PLA flow's field uops with G_XREG / G_XREG2
 * substituted and their immediates resolved (Machine::imm against the
 * extension words, after read_idx).  -1, or the uop whose immediate did not
 * resolve (mach.why) */
static int pla_uops(const uisa_model::Flow &f, uisa_model::Machine &mach, std::vector<uisa_model::uisa_fuop> &us,
		    std::vector<uint32_t> &imms) {
  using namespace uisa_model;
  us.clear();
  imms.clear();
  for(int k = 0; k < f.len and f.kind == K_PLA; k++) {
    uisa_fuop u = f.uops[k];
    if(u.rd == G_XREG) u.rd = static_cast<uint8_t>(f.xreg);
    if(u.rs1 == G_XREG) u.rs1 = static_cast<uint8_t>(f.xreg);
    if(u.rs2 == G_XREG) u.rs2 = static_cast<uint8_t>(f.xreg);
    if(u.rd == G_XREG2) u.rd = static_cast<uint8_t>(f.xreg2);
    if(u.rs1 == G_XREG2) u.rs1 = static_cast<uint8_t>(f.xreg2);
    if(u.rs2 == G_XREG2) u.rs2 = static_cast<uint8_t>(f.xreg2);
    /* (a push of the return address -- JSR / BSR -- is past the full-format
     * extension words too, as the model's GPUSHR: Machine::full_extra;
     * found by Linux's syscall dispatch, JSR ([table, d0.l*4]) at 25ee) */
    const uint32_t imm = (u.op == UISA_PSEUDO_IDX) ? 0 :
			 mach.imm(u) + ((u.op == uisa::UISA_GPUSHR) ? static_cast<uint32_t>(mach.full_extra) : 0u);
    if(mach.fail != R_MATCH) {
      return k;
    }
    us.push_back(u);
    imms.push_back(imm);
  }
  return -1;
}

/* RTL coverage (stats_t cov): what lowering did to a PLA flow's template --
 * 0 nothing, 1 an opcode rename, 2 an immediate, 3 registers or the uop
 * count, 4 an index word, 5 a full-format one */
static int pla_cov(const std::vector<uisa_model::uisa_fuop> &us, const std::vector<uint32_t> &imms,
		   const std::vector<idx_word> &iw, const lowered &L) {
  bool has_idx = false, has_full = false;
  for(const uisa_model::uisa_fuop &u : us) {
    has_idx |= (u.op == uisa_model::UISA_PSEUDO_IDX);
  }
  for(const idx_word &I : iw) {
    has_full |= I.full;
  }
  if(has_full) {
    return 5;
  }
  if(has_idx) {
    return 4;
  }
  if(L.u.size() != us.size()) {
    return 3;
  }
  int c = 0;
  for(size_t k = 0; k < us.size() and c != 3; k++) {
    const low_uop &l = L.u[k];
    if(l.rd != us[k].rd or l.rs1 != us[k].rs1 or l.rs2 != us[k].rs2) {
      c = 3;
    }
    else if(l.imm != imms[k]) {
      c = 2;
    }
    else if(l.op != us[k].op and c < 1) {
      c = 1;
    }
  }
  return c;
}

/* H1: the PLA-record shape, what the RTL can expand from the PLA ROM
 * (dec68k.sv): the opword's own flow (no second-level decode), lowered with
 * at most an opcode rename, one ICQ instruction, at most 10 bytes and 4 core
 * uops (a decoder's most: the map's clen).  decode_one adds what is dynamic
 * (an MA re-run, --pla-hand); the length ROM's pla bit (gen_ild68k) is this,
 * the same for every extension word it probes */
static bool pla_shape(uint16_t opword, int cov_cls, const lowered &L, uint32_t ilen, size_t cl_max = ENTRY_CORE_MAX) {
  if(not(cov_cls >= 0 and cov_cls <= 1 and flows::XSEL_INDEX[opword] < 0 and
	 flows::FLOW_KIND[opword] == uisa_model::K_PLA and L.ends.size() == 1 and ilen <= 10)) {
    return false;
  }
  size_t cl = 0;
  for(const auto &x : L.u) {
    cl += (x.op >= uisa::UISA_ST_8_PRE_H and x.op <= uisa::UISA_ST_32_POST_GA) ? 2 : 1;
  }
  return cl <= cl_max;
}

/* T2 (FE68K.md "T"): pla_shape for a flow that lowering does more to than
 * rename (pla_cov 2-4), when the PLA's core rows (gen_cf) do the same:
 *   idx      a brief index word on a register base: two rows (pla68k_cf.vh
 *            xk), sext16 rd, Xn ; shNadd rd, rs1, rd -- or for .L the one
 *            shNadd rd, rs1, Xn and a skipped nop (lower_idx's); T4: a
 *            full-format one with a .L index, without memory indirection
 *            or a suppressed index, lower_idx's two uops (shNadd rd, rs1,
 *            Xn ; addi rd, rd, bd, or with a suppressed base slli rd, Xn,
 *            scale ; addi rd, rd, bd), a skipped nop for the one it omits
 *   gpcaddi  addi rd, x0, pc + b (pla68k_cf.vh ipc 1), or nothing when a gjr
 *            folds it and nothing else reads its temp (lower's drop)
 *   gpushr   addi x31, x0, pc + b (ipc 1) ; st.32.pre.gd x31, -4(rs1)
 *   gjr      through a gpcaddi's register: jal x0, its b (gen_cf folds
 *            only a gjr whose own immediate is 0); through x0: jal x0,
 *            b - pc (ipc 2); else as it is
 * everything else unchanged but an opcode rename; one ICQ instruction, at
 * most 10 bytes and 4 core uops. */
static bool pla_low_shape(uint16_t opword, const std::vector<uisa_model::uisa_fuop> &us,
			  const std::vector<uint32_t> &imms, const std::vector<idx_word> &iw, const lowered &L,
			  uint32_t pc, uint32_t ilen, size_t cl_max = ENTRY_CORE_MAX) {
  using namespace uisa;
  if(not(flows::XSEL_INDEX[opword] < 0 and flows::FLOW_KIND[opword] == uisa_model::K_PLA and L.ends.size() == 1 and
	 ilen <= 10)) {
    return false;
  }
  const size_t n = us.size();
  /* lower()'s folds and drops */
  std::vector<int> fold(n, -1), ix(n, -1);
  std::vector<bool> drop(n, false);
  int konst[64];
  for(int &r : konst) {
    r = -1;
  }
  {
    size_t m = 0;
    for(size_t k = 0; k < n; k++) {
      const uisa_model::uisa_fuop &u = us[k];
      if(u.op == uisa_model::UISA_PSEUDO_IDX) {
	if(m >= iw.size() or konst[u.rs1] >= 0) {
	  return false;   /* (a PC base: lower_idx's constant fold, not the PLA's) */
	}
	ix[k] = idx_xreg(iw[m++].w);
	konst[u.rd] = -1;
	continue;
      }
      if(u.op == UISA_GJR and konst[u.rs1] >= 0) {
	fold[k] = konst[u.rs1];
      }
      if(u.op == UISA_GPCADDI) {
	konst[u.rd] = static_cast<int>(k);
      }
      else if(OPS[u.op].writes_rd and u.rd != 0) {
	konst[u.rd] = -1;
      }
    }
  }
  for(size_t k = 0; k < n; k++) {
    const int j = fold[k];
    if(j < 0 or not is_flow_temp(us[static_cast<size_t>(j)].rd)) {
      continue;
    }
    const int t = us[static_cast<size_t>(j)].rd;
    bool read = false;
    for(size_t i = static_cast<size_t>(j) + 1; i < n and not read; i++) {
      if(i == k) {
	if(fu_writes(us[i], t)) {
	  break;
	}
	continue;
      }
      if(fu_reads(us[i], t, ix[i])) {
	read = true;
      }
      if(fu_writes(us[i], t)) {
	break;
      }
    }
    drop[static_cast<size_t>(j)] = not read;
  }
  static const uint16_t shadd[4] = {UISA_ADD, UISA_SH1ADD, UISA_SH2ADD, UISA_SH3ADD};
  size_t j = 0, m = 0, cl = 0;
  auto want = [&](uint16_t op, uint8_t rd, uint8_t rs1, uint8_t rs2, uint32_t imm) {
    if(j >= L.u.size()) {
      return false;
    }
    const low_uop &l = L.u[j];
    if(l.op != op or l.rd != rd or l.rs1 != rs1 or l.rs2 != rs2 or l.imm != imm or l.bwb) {
      return false;
    }
    j++;
    cl += (op >= UISA_ST_8_PRE_H and op <= UISA_ST_32_POST_GA) ? 2 : 1;
    return true;
  };
  for(size_t k = 0; k < n; k++) {
    const uisa_model::uisa_fuop &u = us[k];
    if(drop[k]) {
      continue;
    }
    if(u.op == uisa_model::UISA_PSEUDO_IDX) {
      const bool full = iw[m].full;
      const uint32_t bd = iw[m].bd;
      const uint16_t w = iw[m++].w;
      const uint8_t X = static_cast<uint8_t>(idx_xreg(w));
      const bool lng = (w & 0x800) != 0;
      const int sh = (w >> 9) & 3;
      if(full) {
	/* T4: a full-format word with a .L index, without memory indirection
	 * or a suppressed index: its template's full variant, two rows as
	 * lower_idx lowers it, one of them a skipped nop at most */
	if((w & 0x40) or (w & 7) or not lng) {
	  return false;
	}
	if(w & 0x80) {
	  /* (a suppressed base: lower_idx's constant 0) */
	  if(sh != 0 and not want(UISA_SLLI, u.rd, X, 0, static_cast<uint32_t>(sh))) {
	    return false;
	  }
	  if(not want(UISA_ADDI, u.rd, sh != 0 ? u.rd : X, 0, bd)) {
	    return false;
	  }
	  cl += (sh == 0) ? 1 : 0;
	}
	else {
	  if(not want(shadd[sh], u.rd, u.rs1, X, 0) or (bd != 0 and not want(UISA_ADDI, u.rd, u.rd, 0, bd))) {
	    return false;
	  }
	  cl += (bd == 0) ? 1 : 0;
	}
	continue;
      }
      if(not lng and not want(UISA_SEXT16, u.rd, X, 0, 0)) {
	return false;
      }
      if(not want(shadd[sh], u.rd, u.rs1, lng ? X : u.rd, 0)) {
	return false;
      }
      if(lng) {
	cl++;   /* (the skipped nop row is still a row of the entry's clen) */
      }
      continue;
    }
    if(u.op == UISA_GPCADDI) {
      if(not want(UISA_ADDI, u.rd, 0, 0, pc + imms[k])) {
	return false;
      }
      continue;
    }
    if(u.op == UISA_GPUSHR) {
      if(u.rd != u.rs1 or not want(UISA_ADDI, FE_TMP, 0, 0, pc + imms[k]) or
	 not want(UISA_ST_32_PRE_GD, u.rs1, u.rs1, FE_TMP, static_cast<uint32_t>(-4))) {
	return false;
      }
      continue;
    }
    if(u.op == UISA_GJR and fold[k] >= 0) {
      if(u.ik != 0 or u.imm != 0 or not want(UISA_JAL, 0, 0, 0, imms[static_cast<size_t>(fold[k])] + imms[k])) {
	return false;
      }
      continue;
    }
    if(u.op == UISA_GJR and u.rs1 == 0) {
      if(not want(UISA_JAL, 0, 0, 0, imms[k] - pc)) {
	return false;
      }
      continue;
    }
    if(j >= L.u.size()) {
      return false;
    }
    const low_uop &l = L.u[j++];
    if(l.rd != u.rd or l.rs1 != u.rs1 or l.rs2 != u.rs2 or l.imm != imms[k] or l.bwb) {
      return false;
    }
    cl += (l.op >= UISA_ST_8_PRE_H and l.op <= UISA_ST_32_POST_GA) ? 2 : 1;
  }
  return j == L.u.size() and m == iw.size() and cl <= cl_max;
}

/* H1: pla_shape for the instruction at pc whose bytes mem gives (decode's
 * selection, index words, immediates and lowering), at any size: gen_cf
 * knows the core rows (a folded base update is none) and applies
 * ENTRY_CORE_MAX */
static bool pla_probe_at(uisa_model::Mem &mem, uint32_t pc) {
  using namespace uisa_model;
  uint32_t v = 0;
  mem.ifetch(pc, 2, v);
  const uint16_t opword = stop_as_move_sr(static_cast<uint16_t>(v));
  const Flow f = eff_flow(select_flow(opword, 0x2700, pc, mem), select_flow(opword, 0x0000, pc, mem));
  if(f.kind != K_PLA) {
    return false;
  }
  Machine mach;
  mach.mem = &mem;
  mach.gpc_insn = pc;
  mach.full_n = 0;
  mach.full_extra = 0;
  mach.fail = R_MATCH;
  std::vector<idx_word> iw;
  if(not read_idx(mach, f, iw)) {
    return false;
  }
  const uint32_t ilen = static_cast<uint32_t>(f.ilen + mach.full_extra);
  std::vector<uisa_fuop> us;
  std::vector<uint32_t> imms;
  if(pla_uops(f, mach, us, imms) >= 0) {
    return false;
  }
  const lowered L = lower(us.data(), imms.data(), f.len, pc, iw.data());
  if(not L.why.empty() or not L.chunk_why.empty() or L.ends.empty() or L.ends.back() + 1 != L.u.size()) {
    return false;
  }
  const int cov = pla_cov(us, imms, iw, L);
  return (cov >= 2 and cov <= 4) ?
    pla_low_shape(opword, us, imms, iw, L, pc, ilen, SIZE_MAX) : pla_shape(opword, cov, L, ilen, SIZE_MAX);
}

/* E1 (FE68K.md "E"): the routine of a millicode instruction at a line's
 * start with its extension words all fill (eff_flow's), or -1 */
static int32_t mc_entry_fill(uint16_t op, uint16_t fill) {
  using namespace uisa_model;
  uint8_t b[16];
  b[0] = static_cast<uint8_t>(op >> 8);
  b[1] = static_cast<uint8_t>(op);
  for(int k = 1; k < 8; k++) {
    b[2 * k] = static_cast<uint8_t>(fill >> 8);
    b[2 * k + 1] = static_cast<uint8_t>(fill);
  }
  line_mem lm;
  lm.line = 0x10000;
  lm.b = b;
  const uint16_t o = stop_as_move_sr(op);
  const Flow f = eff_flow(select_flow(o, 0x2700, 0x10000, lm), select_flow(o, 0x0000, 0x10000, lm));
  return (f.kind == K_MILLICODE) ? f.mc_entry : -1;
}

/* the predecode of the instruction that would start at parcel k of the line
 * at addr (bytes b): the same selection, length decoder and scope as decode
 * (select_flow, scope_at, decode_exc_vector), on the line's bytes alone */
static pd_t predecode_one(uint32_t addr, const uint8_t b[16], int k) {
  using namespace uisa_model;
  pd_t p;
  const uint32_t pc = addr + 2 * static_cast<uint32_t>(k);
  const uint16_t op = stop_as_move_sr(static_cast<uint16_t>((b[2 * k] << 8) | b[2 * k + 1]));
  if(op == HALT_OPWORD) {
    p.len = 2;
    p.inc = false;
    return p;
  }
  line_mem lm;
  lm.line = addr;
  lm.b = b;
  const Flow fs = select_flow(op, 0x2700, pc, lm), fu = select_flow(op, 0x0000, pc, lm);
  const Flow &f = eff_flow(fs, fu);
  int n_core = 0, cls = BC_NONE, ilen = fs.ilen, chunks = 1, ev = 0;
  const std::string why = scope_at(fs, fu, true, lm, pc, &n_core, &cls, &ilen, true, &chunks, true, &ev);
  /* decode's length: the run flow's ilen and the full-format words */
  const int len = (ev != 0) ? 2 : f.ilen + (ilen - fs.ilen);
  p.len = static_cast<uint8_t>(len);
  p.inc = lm.beyond or (2 * k + len > 16) or len <= 0;
  if(not why.empty() or ev != 0) {
    p.route = PDR_OUT;
    p.cls = (ev != 0) ? PD_TRAP : PD_NONE;
  }
  else {
    p.route = (f.kind == K_MILLICODE) ? PDR_MC : (f.kind == K_SEQUENCER or chunks > 1) ? PDR_LONG : PDR_PLA;
    p.cls = pd_class(op, p.route, f.mc_entry, cls);
  }
  return p;
}

/* E1: the millicode entry ROM's word for opword op (gen_ild68k's
 * mc68k_entry.hex; decode's leave uses the same): the routine, when the
 * predecode routes op to millicode whatever its extension words (the length
 * ROM's four fills), the routine is the same for each, and it is not RTE's
 * (whose entry steers fetch to the exception return stack's prediction);
 * else -1 */
static int32_t mce_rom(uint16_t op) {
  static std::vector<int32_t> cache(65536, -2);
  if(cache[op] != -2) {
    return cache[op];
  }
  static const uint16_t fills[4] = {0x0000, 0x0001, 0x1234, 0xfe7f};
  int32_t e = -1;
  bool ok = true;
  for(int i = 0; i < 4 and ok; i++) {
    uint8_t b[16];
    b[0] = static_cast<uint8_t>(op >> 8);
    b[1] = static_cast<uint8_t>(op);
    for(int k = 1; k < 8; k++) {
      b[2 * k] = static_cast<uint8_t>(fills[i] >> 8);
      b[2 * k + 1] = static_cast<uint8_t>(fills[i]);
    }
    /* (the length ROM's entry must be known: the same predecode for every
     * fill, gen_ild68k's rule) */
    const pd_t p = predecode_one(0x10000, b, 0);
    static pd_t p0;
    p0 = (i == 0) ? p : p0;
    const int32_t x = mc_entry_fill(op, fills[i]);
    ok = not p.inc and p.route == PDR_MC and x >= 0 and (i == 0 or x == e) and p.len == p0.len and
	 p.cls == p0.cls and p.route == p0.route;
    e = x;
  }
  if(not ok or static_cast<uint32_t>(e) == MC_SYM_rte or static_cast<uint32_t>(e) == MC_SYM_rte_fmt1) {
    e = -1;
  }
  cache[op] = e;
  return e;
}

/* E3 (FE68K.md "E3"): a routine word the RTL decodes itself (the plain bit
 * of mc68k_rom.hex, gen_ild68k): the core takes it as a field uop and it
 * moves no control -- not a CTI, gexit, gfault, brk, jalr or halt -- so
 * decode_mc makes one uop at mpc and goes on at mpc + 4 */
static bool mc_plain(uint32_t w) {
  using namespace uisa;
  const dec_t d = decode(w);
  const opinfo &o = OPS[d.op];
  return d.op != UISA_ILLEGAL and o.cti == CTI_NONE and d.op != UISA_GEXIT and d.op != UISA_GFAULT and
	 d.op != UISA_GFAULTR and d.op != UISA_BRK and d.op != UISA_JALR and d.op != UISA_HALT and rtl_accepts(d);
}

/* M2 (FE68K.md "M"): a routine control word the RTL can take (bits 35:33
 * of mc68k_rom.hex, gen_ild68k): 1 jal, 2 call, 3 ret, 4 a conditional
 * branch, 5 bx (the RTL's only when decode does not know its register);
 * 6 gexit (N2b; 7 in the ROM: the common `exit` routine's, which ends a
 * STOP); 0 any other (gfault, ...: the model's) */
enum { MCC_NONE = 0, MCC_JAL = 1, MCC_CALL = 2, MCC_RET = 3, MCC_COND = 4, MCC_BX = 5, MCC_EXIT = 6, MCC_EXIT_STOP = 7 };
static int mc_ctl(uint32_t w) {
  using namespace uisa;
  const dec_t d = decode(w);
  if(d.op == UISA_GEXIT) {
    return MCC_EXIT;
  }
  if(d.op == UISA_ILLEGAL or not rtl_accepts(d)) {
    return MCC_NONE;
  }
  if(d.op == UISA_JAL) {
    return MCC_JAL;
  }
  if(d.op == UISA_CALL) {
    return MCC_CALL;
  }
  if(d.op == UISA_RET) {
    return MCC_RET;
  }
  if(d.op == UISA_BX) {
    return MCC_BX;
  }
  return (OPS[d.op].cti == CTI_BRANCH) ? MCC_COND : MCC_NONE;
}

struct model;

/* a millicode instruction the front end entered and whose gexit has not
 * retired (the gexit's retire report pops it): what a restart inside its
 * routine recovers (S4).  pc / npc: the 68k instruction's address and
 * fall-through (gexit's predicted target), entry: the routine */
struct mc_rec {
  /* N7g: the record's id, and its fields as the hand-over has them (the
   * entry's first uop, a gfault's first uop: fe.sv's record queue). A
   * restart into the routine takes these back: a gfault decode made and a
   * restart dropped unhanded must leave no trace (the RTL never saw it) */
  uint64_t rid = 0;
  bool h_v = false, h_exc = false, h_retk = false;
  uint32_t h_npc = 0, h_ret = 0;
  int h_vec = -1;
  uint32_t pc = 0, npc = 0;
  int32_t entry = 0;
  /* S6: an exception or interrupt routine runs for this instruction (an
   * entry at decode, or a gfault lowered): its vector (-1: none), the
   * interrupt level (0: not an interrupt), and the pc it stacks if decode
   * knows it (the ERS push) */
  int vec = -1;
  int irq = 0;
  bool ret_known = false;
  uint32_t ret_pc = 0;
  bool rte = false;      /* the routine is RTE's (its gexit pops the ERS) */
  uint32_t ras_push = 0; /* a line-A entry's RAS push (0: none) */
  bool exc = false;      /* an exception or interrupt routine runs (its gexit pushes the ERS) */
  /* W5: an access fault in a bitfield instruction on memory: before the
   * exception routine's gexit, decode patches the stacked SSW's SIZE to
   * byte (q800sim's; decode_mc); fix_out: the patch went out (a restart
   * into the routine sends it again: it is idempotent) */
  bool fix_ssw = false;
  bool fix_out = false;
  bool stop = false;     /* B5: the instruction is a STOP (its routine is to_sr) */
};

/* M3: the registers whose value decode knows (the entry registers x1-x4
 * and gpc, the constants the entry sequence wrote; whatever the routine's
 * words compute from known values with an immediate or x0): a bx through
 * one is resolved at decode (the dispatch tables on the opword), and a
 * gfaultr's vector and the pc an exception stacks are predicted from them.
 * One file, the RTL's (fe.sv r_kf), moved by each uop as it is handed
 * over (the model's lanes and the RTL's takes, PLA records aside): a
 * routine's first uop (mc_head) clears it; a write is known when it is an
 * addi / andi / ori / xori / slli / srli / lui or add of known operands (x0
 * is known, 0), else unknown; a folded base update makes its base unknown.
 * Decode's view is that file moved on by the uops not yet handed (kview).
 * A restart keeps it.  Prediction only: a stale value costs a mispredict */
struct kfile {
  uint32_t x[64] = {0};
  uint64_t k = 0;
  bool known(int r) const { return (k >> r) & 1; }
  void apply(const fuop &u) {
    using namespace uisa;
    if(u.mc_head) {
      k = 0;
    }
    if(u.op >= UISA_NUM_OPS) {
      return;
    }
    const opinfo &o = OPS[u.op];
    if(u.bwb and u.rs1 != 0) {
      k &= ~(1ull << u.rs1);
    }
    if(not o.writes_rd or u.rd == 0) {
      return;
    }
    const bool k1 = (u.rs1 == 0) or known(u.rs1), k2 = (u.rs2 == 0) or known(u.rs2);
    const uint32_t v1 = (u.rs1 == 0) ? 0 : x[u.rs1], v2 = (u.rs2 == 0) ? 0 : x[u.rs2];
    bool kn = false;
    uint32_t v = 0;
    switch(u.op) {
    case UISA_ADDI: kn = k1; v = v1 + u.imm; break;
    case UISA_ANDI: kn = k1; v = v1 & u.imm; break;
    case UISA_ORI: kn = k1; v = v1 | u.imm; break;
    case UISA_XORI: kn = k1; v = v1 ^ u.imm; break;
    case UISA_SLLI: kn = k1; v = v1 << (u.imm & 31); break;
    case UISA_SRLI: kn = k1; v = v1 >> (u.imm & 31); break;
    case UISA_LUI: kn = true; v = u.imm; break;
    case UISA_ADD: kn = k1 and k2; v = v1 + v2; break;
    default: break;
    }
    k = kn ? (k | (1ull << u.rd)) : (k & ~(1ull << u.rd));
    x[u.rd] = kn ? v : 0;
  }
  /* (the check's: fe.sv k_sum) */
  uint32_t sum() const {
    uint32_t s = 0;
    for(int r = 0; r < 64; r++) {
      s += known(r) ? x[r] * static_cast<uint32_t>(2 * r + 1) : 0;
    }
    return s;
  }
};

/* the decoder's view of instruction bytes: the run of block bytes from the
 * decode pc (to a predicted-taken end, or to what has arrived).  A read past
 * it gives zeros and is noted. */
struct queue_mem : uisa_model::Mem {
  model *m = nullptr;
  bool ifetch(uint32_t addr, int n, uint32_t &v) override;
  bool load(int, uint32_t, int, uint32_t &) override { return false; }
  void store(int, uint32_t, int, uint32_t) override {}
  uint32_t probe(int, uint32_t, bool) override { return 0; }
};

struct model {
  /* fetch */
  uint32_t tag = 0;
  std::deque<fblock> blocks;        /* requested, in order; the head is decode's */
  hist_t spec;                      /* the speculative history (after the last block) */
  hist_t ret;                       /* the retired history */
  /* the predictor tables */
  /* F3c: the 68k BTB is the RTL's (bp68k.sv); this is its shadow (the
   * answers checked, the updates applied when the RTL applies them).
   * Millicode's entries (its jump tables, looked up at decode) are the
   * model's own, btb_mc */
  btb_e btb[1 << LG_BTB_SETS][BTB_WAYS];
  btb_e btb_mc[1 << LG_BTB_SETS][BTB_WAYS];
  /* N9 step 3: each BTB's replacement way when a set is full (bp68k.sv's
   * r_brr: round robin, advanced by each replacement) -- no LRU, so a lookup
   * writes nothing */
  int btb_rr = 0, btb_mc_rr = 0;
  bpu_e bpu[BPU_TBL];
  int bpu_next = 0;
  /* decode */
  uint32_t dpc = 0;
  bool running = false;             /* a restart gave a pc */
  bool stopped = false;             /* an out-of-slice instruction or the end opword went out */
  /* B5, STOP: the core waits (core.sv STOPPED).  A STOP's gexit carries
   * fuop.stop (uop.vh m68k_stop); decode goes on past it, and the core
   * squashes that when the gexit retires.  Its wake is a restart at the pc
   * after the STOP with restart_irq (tick's restart_mc bit 1): the pending
   * interrupt goes first there (no irq_hold) */
  bool restart_irq = false;
  bool restart_irq_in = false;      /* this cycle's restart_irq (fe68k_tick) */
  /* millicode (S4): decode is in the routine at mpc (the ROM, fe68k_mc.hh)
   * instead of the 68k stream at dpc (where gexit is predicted to resume) */
  bool in_mc = false;
  int mc_frec = -1;   /* R1: the fetch record of the instruction whose millicode routine runs */
  int dec_frec = -1;  /* R1 / R2: the fetch record decode gives this instruction's uops */
  /* R2: decode's verified view of the branch it takes (fe68k_note_cmd, after
   * the tick): into its record (trn68k.sv), keyed by its end's parcel */
  bool note_v = false, note_ppred = false, note_btb = false, note_pht = false, note_ind = false, note_rts = false;
  int note_frec = 0, note_slot = 0, note_cls = 0;
  uint32_t note_ptgt = 0;
  /* the millicode switch latency (g_mc_start / g_mc_taken): decode of the
   * routine's words waits while mc_arm; mc_gate, the wait starts only once
   * the start's entry uop (mc_head) has nothing ahead of it in q */
  bool mc_arm = false, mc_gate = false, mc_tk = false;
  int mc_wait = 0;
  void mc_start() {
    ++g_stats.mc_starts;
    if(g_mc_start < 0) {
      return;
    }
    /* (N8a: no head wait by default -- the RTL's routine pc has none; the
     * same instructions retired with or without it, bench B 7,853,688 /
     * 7,853,690 in 15M cycles.  FE68K_MC_GATE: the old wait) */
    static const bool gate = getenv("FE68K_MC_GATE") != nullptr;
    mc_arm = true;
    mc_gate = gate;
    mc_tk = false;
    mc_wait = g_mc_start;
  }
  /* (M2: a taken control word the RTL took (follow): its wait counts from
   * the RTL's cycle, a tick before the model's follow -- the RTL's next
   * take waits the same cycles as the model's decode would) */
  void mc_taken() {
    ++g_stats.mc_taken;
    if(g_mc_start < 0 or g_mc_taken <= 0) {
      return;
    }
    mc_arm = true;
    mc_gate = false;
    mc_tk = true;
    mc_wait = follow ? g_mc_taken - 1 : g_mc_taken;
  }
  /* once a cycle, before decode: the wait counts down (see g_mc_start) */
  void mc_tick() {
    if(not mc_arm) {
      return;
    }
    if(mc_gate) {
      for(size_t k = 0; k < q.size(); k++) {
	if(q[k].mc_head) {
	  if(k > 0) {
	    ++g_stats.mc_head_wait;
	    return;
	  }
	  break;
	}
      }
      mc_gate = false;
    }
    if(mc_wait > 0) {
      --mc_wait;
      ++(mc_tk ? g_stats.mc_taken_stall : g_stats.mc_start_stall);
      return;
    }
    mc_arm = false;
  }
  uint32_t mpc = 0;
  std::deque<mc_rec> recs;          /* oldest first: entered, gexit not retired */
  hist_t mspec, mret;               /* millicode branch history and return stack (speculative, retired) */
  bool need_reset = true;           /* the reset sequence goes out at the first restart */
  bool reset_rtl = false;           /* N8f: the RTL hands it (its follow, kind 16, makes the uop) */
  bool restart_held = false;        /* restart_valid is still the one already taken */
  /* the decode run: bytes from dpc */
  std::vector<uint8_t> run;
  size_t run_blocks = 0;            /* blocks the run spans */
  bool run_taken_end = false;       /* it stops at a predicted-taken end (else at bytes not here yet) */
  bool beyond = false;              /* a read past the run */
  /* deliver */
  std::deque<fuop> q;               /* not yet accepted */
  /* S5: the long-flow sequencer: the uops of a flow of more than one ICQ
   * instruction not yet in q (it fills q as q drains; decode waits behind
   * it).  Its state is the flow's position, as a hardware sequencer's
   * (MOVEM's: the mask bits left) */
  std::deque<fuop> seqq;
  std::deque<fuop> open;            /* accepted uops of an instruction whose last is not */
  /* R1 (docs/FE68K_RTL.md): the RTL uop sequencer (uop_seq.sv) offers the
   * lanes.  Whole flows (eoi-delimited) go to it from q's front: q's first
   * `handed` uops have gone, at most two flows a cycle and no more than its
   * free flow slots (seq_free, fe68k_seq_in); a flow handed this cycle sits
   * in fe's decode output register and reaches its slots at the next
   * edge.  4-uop decode: the sequencer is the raw instruction queue
   * (dec68k.sv), `handed` the uops in it; decode reports the field uops it
   * wrote into the core's queue each cycle (fe68k_tick ack0), which leave q,
   * and the shadow compares them with q's (fe68k_qf, FE_SHADOW) */
  size_t handed = 0;
  kfile khand;                      /* M3: the known values through the uops handed over */
  /* N1: the bpu index past the last control uop handed over (the RTL's
   * counter, fe.sv r_bpu_cnt): a restart returns bpu_next to it (the
   * indices of uops it drops were never handed; nothing past it is in
   * flight) */
  int bpu_hand = 0;
  void hand_one(const fuop &u) {
    /* N7g: a record's fields as handed */
    if((u.mc_head or u.set_npc) and u.rid != 0) {
      for(mc_rec &r : recs) {
	if(r.rid == u.rid) {
	  r.h_v = true;
	  r.h_npc = u.rec_npc;
	  r.h_vec = u.rec_vec;
	  r.h_exc = u.rec_exc;
	  r.h_retk = u.rec_retk;
	  r.h_ret = u.rec_ers;
	}
      }
    }
    if(not u.pla and not u.no_kf) {
      khand.apply(u);
    }
    if(u.alloc) {
      bpu_hand = (u.bpu + 1) % BPU_TBL;
    }
  }
  bool hand_open = false;           /* the next entry continues a flow's pieces */
  int seq_free = 1 << 30;           /* (no sequencer: fe68k_unit) */
  int hand_n = 0;
  size_t hand_at[2] = {0, 0}, hand_len[2] = {0, 0}, hand_clen[2] = {0, 0};
  /* S6: exceptions and interrupts.  assist: the back end took a trap on the
   * 68k instruction at assist_pc (be_exc_req: a guest divide's zero divisor,
   * the PLA's trap) and restarts there: decode runs that instruction through
   * its millicode routine instead (divw / divl), which raises the exception
   * with the 68040's side effects.  irq_level: be_irq_level, the pending
   * interrupt level above the committed SR mask (0: none), taken at the next
   * 68k instruction boundary decode reaches.  The vector-target cache (the
   * last handler each vector's gexit went to) and the exception return stack
   * (speculative, retired) predict the routines' exits */
  bool assist = false;
  uint32_t assist_pc = 0;
  /* the assist applies to the decode after the core's restart at assist_pc,
   * not before it: the trap reaches the model a cycle after ARCH_FAULT, the
   * restart (WRITE_EPC) later, and in between fetch can decode a younger
   * copy of the same instruction (a tight loop's next iteration), which the
   * restart then discards */
  bool assist_armed = false;
  /* W5: the assist is the access-fault assist (exc_req 2 / 3: a guest
   * access fault at the ROB head; fe.sv): decode enters the uisa
   * `exception` routine with vector 2 at assist_pc (x2 = x3 = the
   * instruction's pc) instead of decoding the instruction.  The back end
   * wrote the fault CSRs the routine builds the format 7 frame from.
   * assist_double: the faulting uop was in the exception or interrupt
   * code (by its millicode pc): q800sim's double fault, a stop */
  bool assist_acc = false;
  bool assist_double = false;
  bool assist_mc = false;           /* the faulting uop was millicode */
  uint32_t assist_upc = 0;          /* its pc (exc_upc) */
  int irq_level = 0;
  /* a restart to a 68k pc: the instruction there goes before any interrupt.
   * A restart can land inside a long flow after part of it retired (an
   * xflush between its ICQ instructions; the assist on a chunked DIVU.L):
   * the front end sees the instruction's pc, but the committed state is
   * half of it.  It runs again from its first uop, which is correct (S5's
   * point-of-no-return rule) -- unless an interrupt is taken first, when the
   * handler would see that half (found by the xflush + interrupt campaign:
   * MOVEM's moved registers at the interrupt's boundary) */
  bool irq_hold = false;
  /* MA: the misaligned-access re-run (exc_req 4 / 5: the core flushed at a
   * misaligned access and restarts serialized at mis_pc, a millicode pc if
   * mis_mc).  mis_pending until that restart; then mis_mode: decode splits
   * every access of the 68k instruction into byte pieces (fe68k_scope.hh
   * split_mis), until it delivers the instruction's last uop (insn_end); in
   * a routine, the faulting word's access only.
   * A restart into the same routine keeps it; a restart to a 68k pc ends it.
   * mis_first: the next word decoded is the faulting one (a millicode
   * re-run restarts at it): a locked access there is the misaligned one */
  bool mis_pending = false, mis_mc = false, mis_mode = false, mis_first = false;
  uint32_t mis_pc = 0;
  /* U1 (FE68K.md "Uncached instructions in millicode"): the uncached
   * predictor, 64 entries direct-mapped by pc[6:1], tagged with pc[31:7]
   * (unc_tag: the pc's high bits, valid when nonzero is not enough: a valid
   * bit each).  B0's re-run of a 68k instruction (exc_req 6) writes its pc.
   * U2: the re-run itself is the uncached assist: unc_assist until the
   * core's restart at unc_pc arms it (as assist_armed), and the decode there
   * runs an opword with an uncached routine (unc_entry) through it */
  static const int UNC_N = 64;
  bool unc_v[UNC_N] = {false};
  uint32_t unc_tag[UNC_N] = {0};
  bool unc_assist = false, unc_armed = false;
  uint32_t unc_pc = 0;
  static int unc_idx(uint32_t pc) { return static_cast<int>((pc >> 1) & (UNC_N - 1)); }
  void unc_train(uint32_t pc) {
    const int i = unc_idx(pc);
    if(not unc_v[i] or unc_tag[i] != (pc >> 7)) {
      unc_v[i] = true;
      unc_tag[i] = pc >> 7;
      ++g_stats.unc_trains;
    }
  }
  bool unc_hit(uint32_t pc) const {
    const int i = unc_idx(pc);
    return unc_v[i] and unc_tag[i] == (pc >> 7);
  }
  /* the uncached routine for a 68k opword, or -1 (its PLA flow then re-runs
   * serialized, as B0 alone did).  U2: MOVE.B / .W / .L memory to memory
   * (not MOVEA, a data-alterable destination, a valid source).  Only an
   * instruction with two accesses can repeat one (a device read, then a
   * fault or split on the other); one with a single access keeps B0's
   * serialized re-run, which is faster than the routine (rdg / wrg
   * serialize rename) */
  static int32_t unc_entry(uint32_t op) {
    static const bool off = getenv("FE68K_NO_UNC") != nullptr;   /* (A/B: B0's serialized re-run alone) */
    if(off) {
      return -1;
    }
    const uint32_t sz = (op >> 12) & 3, dm = (op >> 6) & 7, dr = (op >> 9) & 7, sm = (op >> 3) & 7, sr = op & 7;
    if((op & 0xc000) != 0 or sz == 0 or dm == 1 or (dm == 7 and dr > 1) or (sm == 7 and sr > 4) or
       (sm == 1 and sz == 1) or dm == 0 or sm < 2 or (sm == 7 and sr == 4)) {
      return -1;
    }
    return static_cast<int32_t>(MC_SYM_unc_move);
  }
  uint32_t vtgt[256] = {0};
  bool vtgt_v[256] = {false};
  ers_t ers_spec, ers_ret;
  /* outputs */
  bool restart_ack = false;
  bool irq_ack = false;             /* the interrupt acknowledge (its gexit retired) */
  int irq_ack_level = 0;
  queue_mem qm;
  bool trace = getenv("FE68K_TRACE") != nullptr;   /* decode and prediction, to stderr */
  /* (F4: the fills in flight, the invalidate epoch, the fetch hold and the
   * fetch pc are fetch68k.sv's) */

  /* ---- W6: the I side's MMU ----
   * The ITLB: 16 entries, fully associative, LRU, tagged {S, VA[31:12]}
   * (an 8K page fills one entry per 4K half, as the D-ATC), emptied by every
   * atc_flush pulse (any PFLUSH, a TC / TTR / URP / SRP write: q800sim
   * flushes everything for every form).  The ITTs are matched here (q800sim
   * tt_match); with TC.E clear and no ITT match fetch is untranslated.
   * Fetch translates at the committed S (fe.sv be_gsr_s) and waits
   * while a gsr writer is in the core (be_gsr_busy), unless the line's
   * translation does not depend on S (s_free).  A miss asks the shared walker
   * (iw_req, held until iw ack) only for the block decode is stalled on
   * (bytes_wait, every block before it filled, no uop of the front end's
   * still queued, not in millicode), so nothing older can be decoded while
   * it runs; the grant waits for the core to hold nothing older and the
   * l1d to be drained (core_l1d_l1i.sv).  A restart or a flush while the
   * walk is out drops its answer (iw_drop).  A faulting walk records its
   * page (ifl: dropped at a restart or flush) and fetch makes a faulted
   * block there; decode raises the fault uop at the instruction that needs
   * it (deliver_ifault) */
  /* F2: the ITLB itself (its entries, the ITT match, TC.E, the cache mode)
   * is the RTL's, itlb68k.sv, in the cycle of the L1I lookup; a walk's answer
   * this front end keeps goes there as a fill (if_*, one tick) */
  bool if_out = false, if_sup = false, if_nc = false;
  uint32_t if_va = 0, if_pa = 0;
  uint32_t m_tc = 0, m_itt0 = 0, m_itt1 = 0;
  bool m_sup = true, m_gsr_busy = false, m_walk_ok = false;
  bool iw_req = false, iw_sup = false, iw_busy = false, iw_drop = false;
  uint32_t iw_va = 0;
  bool ifl_v = false, ifl_s = false;
  uint32_t ifl_vpn = 0;
  bool bytes_wait = false;    /* decode returned for bytes not fetched yet */
  bool ifault_out = false;    /* a fault uop went out: decode waits for the restart */
  bool run_fault_end = false; /* the decode run ends at a faulted block */
  enum { TR_HIT, TR_MISS, TR_FAULT, TR_HOLD };
  static bool tt_match(uint32_t tt, uint32_t va, bool sup) {
    if(not(tt & 0x8000u)) {
      return false;
    }
    const uint32_t base = tt >> 24, mask = (tt >> 16) & 0xffu;
    if((((va >> 24) & ~mask) & 0xffu) != ((base & ~mask) & 0xffu)) {
      return false;
    }
    const uint32_t sf = (tt >> 13) & 3u;   /* 0 user only, 1 supervisor only, 2 / 3 both */
    return not((sf == 0 and sup) or (sf == 1 and not sup));
  }
  /* the translation of va does not depend on S: an ITT matches it in both
   * states, or TC.E is clear and none matches in either (the gsr hold is
   * needed only otherwise: an existing test's interrupt timing after RTE,
   * unc_irqfault, depends on fetch running on there) */
  bool s_free(uint32_t va) const {
    const bool m0 = tt_match(m_itt0, va, false) or tt_match(m_itt1, va, false);
    const bool m1 = tt_match(m_itt0, va, true) or tt_match(m_itt1, va, true);
    return (m0 and m1) or (not m0 and not m1 and not(m_tc & 0x8000u));
  }
  /* an ITT's or MMUSR's CM is 1x: cache-inhibited */
  static bool cm_nc(uint32_t r) { return ((r >> 5) & 3u) >= 2u; }
  /* a miss on the block at va: ask for a walk if decode is stalled on it */
  void want_walk(uint32_t va) {
    if(iw_req or iw_busy or not bytes_wait or not q.empty() or not seqq.empty() or in_mc or stopped) {
      return;
    }
    for(const fblock &bl : blocks) {
      if(not bl.filled) {
	return;
      }
    }
    iw_req = true;
    iw_va = va & ~0xfffu;
    iw_sup = m_sup;
    ++g_stats.itlb_misses;
    if(trace) {
      fprintf(stderr, "[fe68k] ITLB miss at %08x (S %d): walk\n", va, m_sup ? 1 : 0);
    }
  }
  void itlb_flush() {
    /* (F2: the entries are the RTL's, emptied by the same atc_flush; a fill
     * of this tick's walk answer goes too: it read the tables the flush
     * says changed) */
    ifl_v = false;
    if_out = false;
    iw_req = false;
    iw_drop |= iw_busy;
    ++g_stats.itlb_flushes;
  }
  /* this cycle's MMU inputs (fe.sv fe68k_mmu, before tick) */
  void mmu_in(uint32_t tc, uint32_t itt0, uint32_t itt1, bool sup, bool gsr_busy, bool walk_ok, bool flush, bool ack,
	      bool rsp_valid, bool rsp_fault, uint32_t rsp_mmusr, uint32_t rsp_pa) {
    if_out = false;   /* (F2: a fill is out for one tick) */
    m_tc = tc;
    m_itt0 = itt0;
    m_itt1 = itt1;
    m_sup = sup;
    m_gsr_busy = gsr_busy;
    m_walk_ok = walk_ok;
    if(rsp_valid) {
      if(not iw_busy) {
	std::cerr << "fe68k: an instruction walk response with no walk out\n";
	abort();
      }
      iw_busy = false;
      ++g_stats.itlb_walks;
      g_stats.itlb_walk_faults += rsp_fault ? 1 : 0;
      if(trace) {
	fprintf(stderr, "[fe68k] ITLB walk %08x (S %d): %s pa %08x mmusr %08x%s\n", iw_va, iw_sup ? 1 : 0,
		rsp_fault ? "fault" : "ok", rsp_pa, rsp_mmusr, iw_drop ? " (dropped)" : "");
      }
      if(not iw_drop) {
	if(rsp_fault) {
	  ifl_v = true;
	  ifl_s = iw_sup;
	  ifl_vpn = iw_va >> 12;
	}
	else {
	  /* F2: into the RTL's ITLB (itlb68k.sv), next cycle */
	  if_out = true;
	  lf_v = true;
	  lf_va = iw_va & ~0xfffu;
	  lf_sup = iw_sup;
	  lf_tick = f4c_tick;
	  if_va = iw_va & ~0xfffu;
	  if_sup = iw_sup;
	  if_nc = cm_nc(rsp_mmusr);
	  if_pa = rsp_pa & ~0xfffu;
	  ++g_stats.itlb_fills;
	  m68k_atc_fill(static_cast<int>(iw_va), 2 | (iw_sup ? 1 : 0), static_cast<int>(rsp_pa),
			static_cast<int>(rsp_mmusr));
	}
      }
      iw_drop = false;
    }
    if(ack) {
      if(trace) {
	fprintf(stderr, "[fe68k] ITLB walk %08x granted%s\n", iw_va, iw_req ? "" : " (no longer wanted)");
      }
      if(not iw_req) {
	/* (granted on the registered request the cycle the front end
	 * dropped it: the answer is not wanted) */
	iw_drop = true;
      }
      iw_req = false;
      iw_busy = true;
    }
    if(flush) {
      itlb_flush();
    }
  }
  /* W6: the fetch-fault uop (fe.sv makes it an II with the guest
   * access-fault mmu fields): the 68k instruction at dpc needs a word on a
   * page whose walk faulted, at fa (dpc for the opword; the faulted page's
   * first word for an extension word).  The core's access-fault assist
   * stacks the format 7 frame (SSW: TM = the program FC, SIZE word, RW, ATC,
   * as q800sim's fetch16 fault) and restarts here */
  /* W6: an FPU (line F, coprocessor 1) instruction's length as q800sim
   * fetches it, from the run's bytes (rlen of them: an operand word not here
   * counts as 2); 0 for any other opword.  cpGEN: the command word, the EA's
   * extension words (brief format), an immediate (by the command's format;
   * FMOVEM control registers: 4 each); FScc / FDBcc / FTRAPcc: the
   * condition word, FDBcc's displacement, FTRAPcc's operand or FScc's EA
   * words; FBcc.W / .L: 4 / 6; FSAVE / FRESTORE: the EA words */
  uint32_t fp_len(uint16_t op, uint32_t rlen) const {
    if((op & 0xfe00) != 0xf200) {
      return 0;
    }
    const uint32_t type = (op >> 6) & 7, mode = (op >> 3) & 7, reg = op & 7;
    const uint32_t cmd = (rlen >= 4) ? run16(2) : 0;
    const auto ea_words = [&](uint32_t immsz) -> uint32_t {
      if(mode == 5 or mode == 6) return 2;
      if(mode != 7) return 0;
      if(reg == 0 or reg == 2 or reg == 3) return 2;
      if(reg == 1) return 4;
      if(reg == 4) return immsz;
      return 0;
    };
    switch(type) {
    case 0: {
      const uint32_t oc = cmd >> 13;
      uint32_t immsz = 0;
      if((oc == 0 or oc == 2) and (cmd & 0x4000)) {
	static const uint32_t fsz[8] = {4, 4, 12, 12, 2, 8, 2, 12};
	immsz = fsz[(cmd >> 10) & 7];
	if(oc == 2 and ((cmd >> 10) & 0x3f) == 0x17) return 4;   /* FMOVECR */
      }
      else if(oc == 4) {
	immsz = 4 * ((((cmd >> 12) & 1) ? 1u : 0u) + (((cmd >> 11) & 1) ? 1u : 0u) + (((cmd >> 10) & 1) ? 1u : 0u));
      }
      else if(oc == 0 or oc == 2) {
	return 4;   /* register to register */
      }
      return 4 + ea_words(immsz);
    }
    case 1:
      if(mode == 1) return 6;                                  /* FDBcc */
      if(mode == 7 and reg >= 2 and reg <= 4) return (reg == 2) ? 6 : (reg == 3) ? 8 : 4;   /* FTRAPcc */
      return 4 + ea_words(2);                                  /* FScc */
    case 2: return 4;
    case 3: return 6;
    case 4: case 5: return 2 + ea_words(0);
    default: return 0;
    }
  }
  void deliver_ifault(uint32_t fa) {
    fuop u{uisa::UISA_ILLEGAL, 0, 0, 0, fa, dpc, dpc, true, false, dpc, 0, false};
    u.end = true;
    u.ifault = true;
    u.isup = m_sup;
    q.push_back(u);
    ifault_out = true;
    ++g_stats.ifetch_faults;
    if(trace) {
      fprintf(stderr, "[fe68k] %08x: instruction fetch fault at %08x\n", dpc, fa);
    }
  }

  model() {
    qm.m = this;
  }

  /* ---- F4: fetch68k.sv's commands ----
   * Each tick's fetch commands and the levels decode owns go to the unit
   * packed (fe68k_f4_cmds): it applies them at the next edge, before that
   * edge's fetch, and decode's next view (fe68k_f4_view) has them */
  enum { F4_NONE = 0, F4_POP, F4_RESTEER, F4_STEER, F4_PUSH };
  struct f4_cmd_t {
    int op = F4_NONE;
    uint32_t k = 0;
    bool taken = false, incl = false;
    int hop = 0;
    uint32_t end = 0, tgt = 0, val = 0;
    bool vf = false;   /* R3b: a branch-path resteer: fetch68k takes the verify stage's */
  };
  static const int F4_CMDS = 6;
  f4_cmd_t f4_cmds[F4_CMDS];
  int f4_ncmd = 0;
  bool f4_inv = false, f4_rs = false, f4_rs_push = false, f4_rh = false, f4_rh_took = false;
  int f4_rh_op = 0;   /* 1 shift, 2 push, 3 pop */
  uint32_t f4_rs_pc = 0, f4_rs_pv = 0, f4_rh_val = 0;
  uint32_t f4_step = 0;     /* the ticks since reset */
  bool f4_stepped = false;  /* this tick was one (not a reset's) */
  void f4_cmd(int op, uint32_t k, uint32_t end, bool taken, bool incl, int hop, uint32_t tgt, uint32_t val) {
    if(follow) {
      rs_vf_pending = false;
      return;   /* (H3: fetch68k applied the RTL take's resteer and pop itself) */
    }
    if(f4_ncmd >= F4_CMDS) {
      std::cerr << "fe68k: more than " << F4_CMDS << " fetch commands in a tick\n";
      abort();
    }
    f4_cmd_t &c = f4_cmds[f4_ncmd++];
    c.op = op;
    c.k = k;
    c.end = end;
    c.taken = taken;
    c.incl = incl;
    c.hop = hop;
    c.tgt = tgt;
    c.val = val;
    c.vf = (op == F4_RESTEER) and rs_vf_pending;
    rs_vf_pending = false;
  }
  /* the blocks decode is done with: pop the head while it is */
  void pop_done(uint32_t npc) {
    uint32_t n = 0;
    while(not blocks.empty() and blocks.front().filled and not blocks.front().taken and blocks.front().end <= npc) {
      blocks.pop_front();
      ++n;
    }
    if(n > 0) {
      f4_cmd(F4_POP, n, 0, false, false, 0, 0, 0);
    }
  }
  void pop_n(size_t n) {
    blocks.erase(blocks.begin(), blocks.begin() + static_cast<long>(n));
    f4_cmd(F4_POP, static_cast<uint32_t>(n), 0, false, false, 0, 0, 0);
  }

  static int btb_set(uint32_t end) { return static_cast<int>(((end - 1) >> 4) & ((1u << LG_BTB_SETS) - 1)); }
  static uint32_t line_of_end(uint32_t end) { return (end - 1) & ~15u; }

  /* (F4: fetch is fetch68k.sv's: a redirect reaches it as a command) */
  void flush_fetch(uint32_t pc) {
    (void)pc;
  }

  /* ---- S6: the L1I: F1, the RTL's (l1i68k.sv) ---- */
  /* CPUSH / CINV of the I-cache (the invalidate port): op 0 the line at
   * addr, 1 its page, 2 everything.  The lines go with their predecode;
   * fills in flight are not installed (inv_epoch); the blocks fetched so far
   * go, and fetch waits for the restart the serializing cache op makes (the
   * uops already decoded from them are younger than the cache op: the
   * restart drops them too) */
  void l1i_invalidate(int op, uint32_t addr) {
    /* (F1: the lines are the RTL's, l1i68k.sv, which drops them; a page is
     * TC.P's there too) */
    blocks.clear();
    f4_inv = true;
    ++g_stats.ic_invals;
    if(trace) {
      fprintf(stderr, "[fe68k] I-cache invalidate op %d at %08x\n", op, addr);
    }
  }

  /* FETCH-L2: the L2 drops a line (line) or its 128-byte block from the
   * L1I, which is inclusive in the L2 (before it replaces or writes around a
   * line the L1I may hold).  The lines go with their predecode; unlike a
   * CPUSH / CINV no restart follows, so fetch is not held and the blocks
   * already fetched keep their bytes (the values the line had: the drop is
   * no write) */
  void l2_drop(uint32_t addr, bool line) {
    /* (F1: the lines are the RTL's, l1i68k.sv, which drops them) */
    (void)addr;
    (void)line;
    ++g_stats.l1i_l2_drops;
  }

  /* a restart: to a 68k pc, or (mc) into the routine of the oldest
   * millicode instruction not yet retired -- the restarting uop's: every
   * older instruction has retired, every younger one is flushed */
  void redirect(uint32_t pc, bool mc) {
    if(unc_assist) {
      unc_armed = (not mc) and pc == unc_pc;
      unc_assist = unc_armed;
    }
    if(mis_pending) {
      mis_mode = (pc == mis_pc) and (mc == mis_mc);
      mis_first = mis_mode;
      mis_pending = false;
    }
    else if(not mc) {
      mis_mode = false;
    }
    blocks.clear();
    q.clear();
    seqq.clear();
    open.clear();
    handed = 0;
    hand_open = false;
    bpu_next = bpu_hand;
    /* W6: a walk asked for is withdrawn, one out is not used; a recorded
     * walk fault goes (the restart may follow a store that mapped the page:
     * the 68040 needs no PFLUSH for a page that was invalid) */
    iw_req = false;
    iw_drop |= iw_busy;
    ifl_v = false;
    ifault_out = false;
    spec = ret;
    mspec = mret;
    ers_spec = ers_ret;
    /* a restart into a line-A routine whose gexit has not retired: its RAS
     * push is not in the retired RAS yet */
    if(mc and not recs.empty() and recs.front().ras_push != 0) {
      spec.push(recs.front().ras_push);
      f4_rs_push = true;
      f4_rs_pv = recs.front().ras_push;
    }
    f4_rs = true;
    running = true;
    stopped = false;
    ++g_stats.restarts;
    if(mc) {
      if(recs.empty()) {
	std::cerr << "fe68k: a restart into millicode at " << std::hex << pc << std::dec
		  << " with no millicode instruction in flight\n";
	abort();
      }
      recs.erase(recs.begin() + 1, recs.end());
      recs.front().fix_out = false;
      if(recs.front().h_v) {
	mc_rec &r0 = recs.front();
	r0.npc = r0.h_npc;
	r0.vec = r0.h_vec;
	r0.exc = r0.h_exc;
	r0.ret_known = r0.h_retk;
	r0.ret_pc = r0.h_ret;
      }
      in_mc = true;
      mc_frec = -1;   /* (R1: the routine's record is retired or gone: its uops carry none) */
      mpc = pc;
      dpc = recs.front().npc;
      dpc_mark(DPE_MC_RESTART);
      mc_start();   /* (q is empty: no head wait) */
      flush_fetch(dpc);
      f4_rs_pc = dpc;
      ++g_stats.mc_restarts;
    }
    else {
      recs.clear();
      in_mc = false;
      mc_arm = false;
      dpc = pc;
      dpc_mark(DPE_RESTART);
      flush_fetch(pc);
      f4_rs_pc = pc;
      irq_hold = not restart_irq;
      g_stats.stop_wakes += restart_irq ? 1 : 0;
    }
  }

  void deliver_stop(uint16_t opword, uint16_t op, uint32_t npc, bool halt, const std::string &why) {
    q.push_back(fuop{op, 0, 0, 0, 0, dpc, npc, true, false, npc, 0, false});
    q.back().sys = true;
    g_stop.valid = true;
    g_stop.halt = halt;
    g_stop.pc = dpc;
    g_stop.mc = false;
    g_stop.insn_pc = dpc;
    g_stop.opword = opword;
    g_stop.why = why;
    stopped = true;
  }
  /* a stop in a millicode routine: an illegal uop at the millicode pc */
  void deliver_mc_stop(const std::string &why) {
    fuop u{uisa::UISA_ILLEGAL, 0, 0, 0, 0, mpc, mpc + 4, true, false, mpc + 4, 0, false};
    u.mc = true;
    q.push_back(u);
    g_stop.valid = true;
    g_stop.halt = false;
    g_stop.pc = mpc;
    g_stop.mc = true;
    g_stop.insn_pc = recs.empty() ? 0 : recs.back().pc;
    g_stop.opword = 0;
    g_stop.why = why;
    stopped = true;
  }

  /* ---- S6: exception and interrupt entry ---- */
  /* the speculative history at the decode point (the head block's
   * predictions that end at or before dpc applied) */
  hist_t hist_at_dpc() const {
    return blocks.empty() ? spec : hist_at(blocks.front(), dpc, true);
  }
  /* the predicted handler of vector vec (the vector-target cache), else
   * fallback */
  uint32_t handler_pred(int vec, uint32_t fallback) const {
    return (vec >= 0 and vec < 256 and vtgt_v[vec]) ? vtgt[vec] : fallback;
  }
  /* decode is in a routine whose gexit leaves to target (a handler, or RTE's
   * return): the 68k stream resumes there, so fetch goes there now (the
   * blocks fetched past the instruction are not that path) */
  /* N7d: the newest routine's first uop in q carries its record's npc */
  void mark_npc() {
    for(size_t k = q.size(); k-- > 0;) {
      if(q[k].mc_head) {
	q[k].rec_npc = recs.back().npc;
	q[k].rec_exc = recs.back().exc;
	q[k].rec_rte = recs.back().rte;
	q[k].rec_irq = static_cast<uint8_t>(recs.back().irq);
	q[k].rec_ras = recs.back().ras_push;
	q[k].rec_ers = recs.back().ret_known ? recs.back().ret_pc : 0;
	q[k].rec_retk = recs.back().ret_known;
	q[k].rec_vec = static_cast<int16_t>(recs.back().vec);
	q[k].rid = recs.back().rid;
	return;
      }
    }
  }
  uint64_t next_rid = 1;
  void steer_exit(mc_rec &r, uint32_t target) {
    if(r.npc == target and dpc == target) {
      return;
    }
    spec = hist_at_dpc();
    f4_cmd(F4_STEER, 0, 0, false, false, 0, target, dpc);
    blocks.clear();
    r.npc = target;
    dpc = target;
    if(not follow) {
      dpc_mark(DPE_STEER);   /* (N7a: the RTL's take moved its own) */
    }
    flush_fetch(target);
  }
  /* an exception (vec, irq 0) or an interrupt (irq = its level) entered at
   * decode, at the 68k instruction boundary dpc: an entry sequence (one ICQ
   * instruction at dpc, not an instruction end: the routine's gexit is) and
   * the routine.  Exception (uisa `exception` entry): x1 = vector, x2 = the
   * pc to stack, x3 = the instruction's address (both dpc: the instruction
   * did not run), gpc = dpc.  Interrupt (`interrupt` entry): x1 = level,
   * x2 = the vector (autovectored: 24 + level), gpc = dpc, the pc it
   * stacks */
  bool enter_exc(int vec, int irq) {
    const int n = irq ? 3 : EXC_ENTRY_UOPS;
    if(q.size() + static_cast<size_t>(n) > UOPQ_MAX and not follow) {
      return false;
    }
    const uint32_t ivals[3] = {static_cast<uint32_t>(irq), static_cast<uint32_t>(24 + irq), dpc};
    const uint8_t iregs[3] = {1, 2, MC_GPC};
    const uint32_t evals[4] = {static_cast<uint32_t>(vec), dpc, dpc, dpc};
    const uint8_t eregs[4] = {1, 2, 3, MC_GPC};
    mc_rec r;
    r.pc = dpc;
    r.npc = dpc;
    r.entry = static_cast<int32_t>(irq ? MC_EP_INTERRUPT : MC_EP_EXCEPTION);
    r.vec = irq ? 24 + irq : vec;
    r.irq = irq;
    r.exc = true;
    r.ret_known = true;
    r.ret_pc = dpc;
    for(int k = 0; k < n; k++) {
      const uint8_t rg = irq ? iregs[k] : eregs[k];
      const uint32_t v = irq ? ivals[k] : evals[k];
      q.push_back(fuop{uisa::UISA_ADDI, rg, 0, 0, v, dpc, dpc, k + 1 == n, false, dpc, 0, false});
      q.back().mc_head = (k == 0);
      q.back().rec_vec = static_cast<int16_t>((k == 0) ? r.vec : -1);
    }
    if(trace) {
      fprintf(stderr, "[fe68k] %08x: %s %d at decode\n", dpc, irq ? "interrupt level" : "exception vector",
	      irq ? irq : vec);
    }
    r.rid = next_rid++;
    recs.push_back(r);
    in_mc = true;
    mpc = MC_BASE + static_cast<uint32_t>(recs.back().entry);
    mc_start();
    g_stats.fuops += static_cast<uint64_t>(n);
    ++g_stats.insns;
    if(irq) {
      ++g_stats.irqs;
    }
    else {
      ++g_stats.exc_decode;
    }
    const uint32_t tpc = dpc;
    steer_exit(recs.back(), handler_pred(recs.back().vec, dpc));
    /* a line-A trap: Mac OS's dispatcher returns to the instruction after it
     * with an RTS, not RTE: the entry is a call to the RAS (its gexit carries
     * the push to the retired RAS; a restart into the routine redoes it).
     * (N7a: the trap's pc + 2, not the steered decode pc's) */
    if(irq == 0 and vec == 10 and g_jret.on) {
      recs.back().ras_push = tpc + 2;
      spec.push(tpc + 2);
      f4_cmd(F4_PUSH, 0, 0, false, false, 0, 0, tpc + 2);
      mark_npc();
      ++g_stats.linea_pushes;
    }
    mark_npc();
    return true;
  }

  /* ---- fetch ---- */
  /* F1: the L1I is the RTL's (l1i68k.sv).  Fetch issues a block's lookup
   * (fetch_issue: the translation, then the line's PA to the L1I) and
   * completes the block the next tick with the answer (fetch_complete: an
   * L1I hit gives its bytes, a miss requests the line over the fetch port
   * unless a fill of it is already in flight).  A cache-inhibited line is
   * never looked up: it completes as a miss at once.  The lookup out this
   * tick (lk_out) is answered at the next (lk_rsp_*, fe68k_l1i_rsp) */
  bool lk_here = false;             /* a lookup issued last tick: its answer is in lk_rsp_* */
  fblock lk_bl;                     /* the block it is for (translated, no bytes yet) */
  bool lk_rsp_hit = false;
  bool lk_sup = false;              /* the S it was issued in */
  int lk_rsp_tr = 0;                /* F2: the translation (bit 0 hit, 1 untranslated, 2 cache-inhibited) */
  uint32_t lk_rsp_pa = 0;
  uint8_t lk_rsp_b[16] = {0};
  /* F3c: the predictors' lookup goes with the L1I's, on the history at the
   * block's start (lk_ghr); bp68k.sv's answer (fe68k_bp_rsp): the BTB ways
   * that hit (a branch of the line ending past the start), their slots,
   * classes and targets, and the 8 slots' directions */
  uint64_t lk_ghr = 0;
  uint32_t bp_hit = 0, bp_slot = 0, bp_cls = 0, bp_dir = 0;
  bool bp_itp = false;           /* the indirect-target predictor's entry for the line */
  uint32_t bp_itp_slot = 0, bp_itp_tgt = 0;
  uint32_t bp_tgt[4] = {0, 0, 0, 0};
  /* the training port (a retired 68k branch, one a tick: bp68k.sv up_*), and
   * the shadow's updates: one sent in tick t is read from the RTL's block
   * RAMs in cycle t + 1 and written at the end of cycle t + 2, after that
   * cycle's lookup -- the shadow applies it at the start of tick t + 3 */
  struct bp_upd {
    uint64_t t = 0;
    bool cond = false, took = false, btb = false, ind = false, mis = false;
    int cls = BC_NONE;
    uint32_t end = 0, target = 0;
    uint64_t ghr = 0;
  };
  bool up_v = false;
  bp_upd up;
  /* R2: the training command retire made this tick (up), for trn68k.sv's check:
   * trn_chk when it is a 68k branch's (not millicode's, not a gexit's) */
  bool trn_v = false, trn_chk = false;
  bp_upd trn;
  std::deque<bp_upd> bp_q;
  uint64_t bp_tick = 0;
  /* M1 (FE68K.md "M"): millicode's predictor in RTL (fe.sv mbp, a bp68k
   * keyed apart): its training port (a retired millicode branch: mup, FO_MUP_*),
   * and the shadow's updates (mbp_q), applied as bp_q's.  The RTL's lookup of
   * last tick (fe68k_mbp_rsp): its line and history, its answer, and whether
   * they were this tick's (mlk_ok: the line of the routine pc the last tick
   * left, and its history) */
  bool mup_v = false;
  bp_upd mup;
  std::deque<bp_upd> mbp_q;
  bool mlk_here = false, mlk_ok = false;
  uint32_t mlk_line = 0;
  uint64_t mlk_ghr = 0;
  uint32_t mbp_hit = 0, mbp_slot = 0, mbp_cls = 0, mbp_dir = 0;
  uint32_t mbp_tgt[4] = {0, 0, 0, 0};
  int mbp_nword = 0;          /* routine words decoded this tick (M1's compare: the first two) */
  bool mbp_first_plain = false;
  /* a BTB write (the retire-time training): the branch's entry, else the
   * first invalid way, else the LRU one */
  void btb_write(btb_e (*tbl)[BTB_WAYS], int &rr, bool mc, uint32_t end, uint32_t target, int cls) {
    btb_e *set = tbl[btb_set(end)];
    btb_e *w = nullptr;
    for(int i = 0; i < BTB_WAYS; i++) {
      if(set[i].v and set[i].mc == mc and set[i].end == end) {
	w = &set[i];
      }
    }
    /* else the first invalid way, else the round-robin way (N9 step 3) */
    for(int i = 0; i < BTB_WAYS and w == nullptr; i++) {
      if(not set[i].v) {
	w = &set[i];
      }
    }
    if(w == nullptr) {
      w = &set[rr];
      rr = (rr + 1) % BTB_WAYS;
    }
    w->v = true;
    w->mc = mc;
    w->end = end;
    w->target = target;
    w->cls = cls;
  }
  void bp_apply(const bp_upd &u) {
    if(u.cond) {
      g_dirp.update(u.end, false, u.ghr, u.took);
    }
    if(u.btb) {
      btb_write(btb, btb_rr, false, u.end, u.target, u.cls);
    }
    if(u.ind) {
      g_itp.update(u.end, u.ghr, u.target, u.mis);
    }
  }
  /* the shadow's check of the RTL's answer to the lookup issued last tick
   * (made whether or not fetch uses it), then its touch of the hit ways */
  void bp_check() {
    const fblock &bl = lk_bl;
    btb_e *set = btb[btb_set(bl.line + 1)];
    for(int w = 0; w < BTB_WAYS; w++) {
      btb_e &e = set[w];
      const bool hit = e.v and line_of_end(e.end) == bl.line and e.end > bl.start;
      const uint32_t sl = (bp_slot >> (3 * w)) & 7u;
      const bool rhit = (bp_hit >> w) & 1u;
      if(hit != rhit or (hit and (bl.line + 2 * sl + 2 != e.end or static_cast<int>((bp_cls >> (3 * w)) & 7u) != e.cls or
				  bp_tgt[w] != e.target))) {
	fprintf(stderr, "fe68k: BTB MISMATCH line %08x start %08x way %d: rtl hit %d end %08x cls %u tgt %08x, model hit %d end %08x cls %d tgt %08x\n",
		bl.line, bl.start, w, rhit ? 1 : 0, bl.line + 2 * sl + 2, (bp_cls >> (3 * w)) & 7u, bp_tgt[w], hit ? 1 : 0,
		e.end, e.cls, e.target);
	abort();
      }
    }
    for(int k = 0; k < 8; k++) {
      const bool d = g_dirp.predict(bl.line + 2 * static_cast<uint32_t>(k) + 2, false, lk_ghr);
      if(d != (((bp_dir >> k) & 1u) != 0)) {
	fprintf(stderr, "fe68k: TAGE MISMATCH line %08x slot %d ghr %012llx: rtl %u model %d\n", bl.line, k,
		static_cast<unsigned long long>(lk_ghr), (bp_dir >> k) & 1u, d ? 1 : 0);
	abort();
      }
    }
    {
      int sl = 0;
      uint32_t tg = 0;
      const bool h = g_itp.lookup(bl.line >> 4, lk_ghr, sl, tg);
      if(h != bp_itp or (h and (static_cast<uint32_t>(sl) != bp_itp_slot or tg != bp_itp_tgt))) {
	fprintf(stderr, "fe68k: ITP MISMATCH line %08x ghr %012llx: rtl %d slot %u tgt %08x, model %d slot %d tgt %08x\n",
		bl.line, static_cast<unsigned long long>(lk_ghr), bp_itp ? 1 : 0, bp_itp_slot, bp_itp_tgt, h ? 1 : 0, sl, tg);
	abort();
      }
      g_stats.itp_preds += h ? 1 : 0;
    }
  }
  /* M1: the shadow's check of the RTL millicode predictor's answer to the
   * lookup of last tick (a line of routine words: the BTB's ways for it, the
   * TAGE's 8 slots), then its touch of the hit ways -- bp_check's, on
   * btb_mc and g_mdirp */
  void mbp_check() {
    const uint32_t line = mlk_line;
    btb_e *set = btb_mc[btb_set(line + 1)];
    for(int w = 0; w < BTB_WAYS; w++) {
      btb_e &e = set[w];
      const bool hit = e.v and line_of_end(e.end) == line;
      const uint32_t sl = (mbp_slot >> (3 * w)) & 7u;
      const bool rhit = (mbp_hit >> w) & 1u;
      if(hit != rhit or (hit and (line + 2 * sl + 2 != e.end or static_cast<int>((mbp_cls >> (3 * w)) & 7u) != e.cls or
				  mbp_tgt[w] != e.target))) {
	fprintf(stderr, "fe68k: M1 BTB MISMATCH line %08x way %d: rtl hit %d end %08x cls %u tgt %08x, model hit %d end %08x cls %d tgt %08x\n",
		line, w, rhit ? 1 : 0, line + 2 * sl + 2, (mbp_cls >> (3 * w)) & 7u, mbp_tgt[w], hit ? 1 : 0, e.end, e.cls,
		e.target);
	abort();
      }
    }
    for(int k = 0; k < 8; k++) {
      const bool d = g_mdirp.predict(line + 2 * static_cast<uint32_t>(k) + 2, true, mlk_ghr);
      if(d != (((mbp_dir >> k) & 1u) != 0)) {
	fprintf(stderr, "fe68k: M1 TAGE MISMATCH line %08x slot %d ghr %012llx: rtl %u model %d\n", line, k,
		static_cast<unsigned long long>(mlk_ghr), (mbp_dir >> k) & 1u, d ? 1 : 0);
	abort();
      }
    }
    ++g_stats.mbp_checks;
  }
  /* M1: the shadow's millicode predictor updates the RTL has applied by
   * tick `now` (the tick's own; M2's follow, before the tick, the next) */
  void mbp_drain(uint64_t now) {
    while(not mbp_q.empty() and mbp_q.front().t + 3 <= now) {
      const bp_upd &u = mbp_q.front();
      if(u.cond) {
	g_mdirp.update(u.end, true, u.ghr, u.took);
      }
      if(u.btb) {
	btb_write(btb_mc, btb_mc_rr, true, u.end, u.target, u.cls);
      }
      mbp_q.pop_front();
    }
  }
  /* M1: the RTL's answer for the control word at npc (its slot of the line it
   * looked up): a conditional's direction, a jump table's BTB target */
  bool mbp_answer(uint32_t npc, bool cond, uint32_t &tgt) const {
    const uint32_t sl = ((npc - 1) >> 1) & 7u;
    if(cond) {
      return ((mbp_dir >> sl) & 1u) != 0;
    }
    tgt = npc;
    for(int w = 0; w < BTB_WAYS; w++) {
      if(((mbp_hit >> w) & 1u) and ((mbp_slot >> (3 * w)) & 7u) == sl) {
	tgt = mbp_tgt[w];
      }
    }
    return tgt != npc;
  }
  /* F3: a block's history checkpoint, as the RTL keeps it: the ghr, the RAS's
   * top index, its valid count and its top entry -- not the whole stack.  A
   * repair to it keeps the stack fetch has now, so the entries below the
   * top that wrong-path calls overwrote stay overwritten.  FE68K_RAS_FULL=1:
   * the whole stack (the model's earlier repair) */
  hist_t ras_repair(const hist_t &before) const {
    static const bool full = getenv("FE68K_RAS_FULL") != nullptr;
    if(full) {
      return before;
    }
    hist_t h = spec;
    h.ghr = before.ghr;
    h.tos = before.tos;
    h.n = before.n;
    h.ras[h.tos] = before.ras[before.tos];
    return h;
  }

  /* the history after block bl's predictions that end before end (and, with
   * incl, at end too) */
  hist_t hist_at(const fblock &bl, uint32_t end, bool incl) const {
    hist_t h = ras_repair(bl.before);
    for(const pred_rec &r : bl.recs) {
      if(r.end < end or (incl and r.end == end)) {
	apply(h, r);
      }
    }
    return h;
  }

  /* decode redirects fetch: block bi ends at end, taken to target (taken), or
   * runs on to its line's end (not taken); the blocks after it go, and the
   * speculative history is h */
  void resteer(size_t bi, uint32_t end, bool taken, uint32_t target, bool incl, int hop) {
    /* F4: the history = block bi's checkpoint + its predictions before end
     * (with incl, at end too) + hop (1: push end, a direct call decode
     * found; 2: pop, a return) -- what fetch68k.sv computes from the same
     * command */
    hist_t h = hist_at(blocks[bi], end, incl);
    if(hop == 1) {
      h.push(end);
    }
    else if(hop == 2) {
      h.pop();
    }
    f4_cmd(F4_RESTEER, static_cast<uint32_t>(bi), end, taken, incl, hop, target, 0);
    fblock &bl = blocks[bi];
    std::vector<pred_rec> keep;
    for(const pred_rec &r : bl.recs) {
      if(r.end < end or (taken and r.end == end)) {
	keep.push_back(r);
      }
    }
    bl.recs = keep;
    bl.taken = taken;
    bl.target = target;
    bl.end = taken ? end : bl.line + 16;
    blocks.erase(blocks.begin() + static_cast<long>(bi) + 1, blocks.end());
    spec = h;
    flush_fetch(taken ? target : bl.line + 16);
  }

  /* ---- decode ---- */
  /* the run of bytes from dpc */
  void make_run() {
    run.clear();
    run_blocks = 0;
    run_taken_end = false;
    run_fault_end = false;
    uint32_t a = dpc;
    for(size_t i = 0; i < blocks.size() and run.size() < 32; i++) {
      const fblock &bl = blocks[i];
      if(i == 0 and not(bl.start <= a and a < bl.end)) {
	std::cerr << "fe68k: decode pc " << std::hex << dpc << " is not in the head block [" << bl.start << ", "
		  << bl.end << ")" << std::dec << "\n";
	abort();
      }
      if(i > 0 and bl.start != a) {
	std::cerr << "fe68k: blocks not contiguous at " << std::hex << a << std::dec << "\n";
	abort();
      }
      if(not bl.filled) {
	run_fault_end = bl.fault;
	break;
      }
      ++run_blocks;
      for(; a < bl.end; a++) {
	run.push_back(bl.b[a - bl.line]);
      }
      if(bl.taken) {
	run_taken_end = true;
	break;
      }
    }
  }
  uint16_t run16(uint32_t off) const {
    return static_cast<uint16_t>((run[off] << 8) | run[off + 1]);
  }

  /* the block of the run holding byte a */
  size_t block_of(uint32_t a) const {
    uint32_t s = dpc;
    for(size_t i = 0; i < run_blocks; i++) {
      if(s <= a and a < blocks[i].end) {
	return i;
      }
      s = blocks[i].end;
    }
    std::cerr << "fe68k: byte " << std::hex << a << std::dec << " not in the decode run\n";
    abort();
  }

  int alloc_bpu(const bpu_e &e) {
    const int i = bpu_next;
    bpu_next = (bpu_next + 1) % BPU_TBL;
    bpu[i] = e;
    bpu[i].v = true;
    return i;
  }

  void drain_seq() {
    while(not seqq.empty() and q.size() < UOPQ_MAX) {
      q.push_back(seqq.front());
      seqq.pop_front();
    }
  }

  /* G2a / G2b: decode's answer for the 68k instruction it takes (its
   * length, route and class, PDR_* / PD_*), with the bytes it took it from
   * (the run at dpc, up to 22), checked the next tick against the RTL's
   * window (align68k.sv, from the decode pc this model gave it after the
   * tick before: gd_pc) and general decoder (gdec68k.sv; fe68k_gd_rsp).  One
   * 68k instruction a cycle (G1), so one a tick; chk: decode took it at that
   * pc (not after a restart or a millicode exit in the same tick) */
  struct gd_rec {
    bool v = false, chk = false;
    uint32_t pc = 0;
    uint8_t n = 0;
    uint8_t b[22] = {0};
    uint32_t len = 0;
    int route = 0;
    uint8_t cls = 0;
    /* G2c: a PLA record's body (pla), and the flow's prediction lookup
     * (pv: fetch's record ending at npc, before decode's class check; a
     * direct branch's target) */
    bool pla = false, pv = false, have_rec = false, tk = false, direct = false;
    uint16_t op = 0;
    uint16_t pw[4] = {0, 0, 0, 0};
    uint32_t npc = 0, tgt = 0, dtgt = 0;
    int rcls = 0;
    /* R3: decode's policy for it (rec68k.sv's verify stage): the class,
     * direct, the final prediction, the last resteer it made (of block
     * rs_bi at npc), whether fetch's record was another branch's, and the
     * note */
    int vcls = 0, rs_bi = 0, rs_hop = 0;
    bool vdirect = false, vpred = false, rs_v = false, rs_tk = false, rs_incl = false, vbogus = false;
    uint32_t vptgt = 0, rs_tgt = 0;
    bool n_btb = false, n_pht = false, n_ind = false, n_rts = false;
    int n_frec = 0, n_slot = 0;
    /* H1: decode reached the PLA test (ps_v) and its static part, pla_shape (ps) */
    bool ps_v = false, ps = false;
  };
  bool rs_vf_pending = false;
  void gd_rs(size_t bi, bool tk, uint32_t tgt, bool incl, int hop) {
    rs_vf_pending = gd_now.chk;
    gd_now.rs_v = true;
    gd_now.rs_bi = static_cast<int>(bi);
    gd_now.rs_tk = tk;
    gd_now.rs_tgt = tgt;
    gd_now.rs_incl = incl;
    gd_now.rs_hop = hop;
  }
  gd_rec gd_now, gd_sent[1];
  /* H2 (FE68K.md "H"): what decode owns at the start of this tick's 68k
   * decode (H2_OWN_* bits), the pc it decodes at, and what its first
   * decode did (H2_WHY_*), sent with the tick's command (fe68k_gd_cmd)
   * and compared with the RTL's take a cycle later (fe68k_h2) */
  uint32_t own_now = 0, own_sent = 0, h2_dpc_now = 0, h2_dpc_sent = 0;
  int why_now = 0, why_sent = 0, h2_rlen_now = 0, h2_rlen_sent = 0;
  bool qroom_now = false;
  /* H3: decode left the PLA record at dpc to the RTL (leave_now), and the
   * run of ticks it has left the same pc; follow: decode_one is following
   * the RTL's take (fe68k_h3) -- no fetch commands, no decode-pc event, no
   * note, no wait for bytes or uop-queue room -- against the blocks and
   * history of the tick that left it (blocks_prev / spec_prev: fetch68k
   * popped them for the take since) */
  bool leave_now = false, follow = false, leave_mc = false;
  /* E2 (FE68K.md "E2"): the RTL millicode ROM's read for this tick (fe.sv,
   * fe68k_mc_words): the two words from e2_a, at the routine pc the last
   * tick left (FO_MPC_NEXT) */
  bool e2_v = false;
  uint32_t e2_a = 0, e2_w[2] = {0, 0};
  /* E3: what the model owns of a routine (E3_OWN_*): at the tick's start
   * (its leave) and after its hand-over (the RTL's take, FO_OWN_MC); a
   * plain word left to the RTL (leave_e3) and the run at one mpc */
  uint32_t own_mc_now = 0, own_mc_end = 0;
  bool own_dec = false;   /* N8: the tick's decode took something itself (FO_OWN_DEC) */
  bool leave_e3 = false, e3_took = false;
  int dec_i = 0;   /* (the tick's decode slot: E3 leaves only the first) */
  uint32_t e3_leave_pc = 0;
  uint64_t e3_leave_run = 0;
  uint32_t h3_own_mc() const {
    static const bool off = getenv("FE68K_NO_E3") != nullptr;   /* (debug: the model keeps every routine word) */
    uint32_t o = off ? 32 : 0;
    o |= (handed < q.size() or hand_open) ? 1 : 0;
    o |= not seqq.empty() ? 2 : 0;
    o |= (not running or stopped or ifault_out) ? 4 : 0;
    o |= (mis_mode and n8i_off()) ? 8 : 0;   /* (N8i: MA words are the RTL's) */
    o |= mc_arm ? 16 : 0;
    o |= not in_mc ? 32 : 0;
    return o;
  }
  /* M2: the RTL takes the routine word w (at the read's pc, or behind a
   * plain word prev): plain, or a control word it predicts -- a bx not on a
   * register the plain word before it writes (M3: on a known register, its
   * table entry; else its BTB) (fe.sv w_e3_n) */
  kfile kview() const {
    kfile v = khand;
    for(size_t i = handed; i < q.size(); i++) {
      if(not q[i].pla) {
	v.apply(q[i]);
      }
    }
    for(const fuop &u : seqq) {
      if(not u.pla) {
	v.apply(u);
      }
    }
    return v;
  }
  /* N7c: a gfault the RTL lowers (gen_ild68k's ROM bit 36), as the first word only */
  static bool gf_rtl(uint32_t a, uint32_t w) {
    const uisa::dec_t d = uisa::decode(w);
    return getenv("FE68K_NO_N7C") == nullptr and (d.op == uisa::UISA_GFAULT or d.op == uisa::UISA_GFAULTR) and
	   fe68k_mc_gfault_ok(static_cast<int>((a - MC_BASE) / 4)) != 0;
  }
  bool m2_ok(uint32_t w, const uint32_t *prev = nullptr) const {
    static const bool off = getenv("FE68K_NO_M2") != nullptr;   /* (debug: the RTL takes plain words only) */
    if(mc_plain(w)) {
      return true;
    }
    const int c = off ? MCC_NONE : mc_ctl(w);
    if(c == MCC_BX) {
      const uisa::dec_t d = uisa::decode(w);
      return not recs.empty() and (prev == nullptr or uisa::decode(*prev).rd != d.rs1);
    }
    if(c == MCC_EXIT) {
      /* (N8h: once its SSW patch is out, a patched routine's gexit is the RTL's too) */
      return not exit_patch() or (not n8h_off() and recs.back().fix_out);
    }
    return c != MCC_NONE;
  }
  /* W5: a routine with an SSW patch: the patch and its gexit stay the
   * model's (the RTL's record queue has the flag: it does not take it) */
  bool exit_patch() const {
    return not recs.empty() and recs.back().fix_ssw;
  }
  int h2_last_terms = 0;      /* (the RTL's last take terms and pc: fe68k_h2) */
  uint32_t h2_last_pc = 0;
  uint32_t leave_pc = 0;
  uint64_t leave_run = 0;
  std::deque<fblock> blocks_prev;
  hist_t spec_prev;
  bool gd_pc_v = false;
  uint32_t gd_pc = 0;
  /* D1 (FE68K.md "the decode pc"): what moved dpc this tick, for the RTL's
   * decode-pc register (fe.sv r_dpc; fe68k_gd_cmd): its writes (the
   * last one's kind), and the instructions decode took at the pc it was
   * given.  TAKE: dpc's one move is decode taking the instruction at the pc
   * the RTL decoded (its next pc is the verify stage's); SET: anything else
   * (the pc goes to the RTL); HOLD: dpc did not move */
  int dpc_n = 0, dpc_why = 0, dpc_take_n = 0;
  bool dpc_take_chk = false;
  void dpc_mark(int why) {
    ++dpc_n;
    dpc_why = why;
  }
  void gd_note(uint32_t len, int route, uint8_t cls) {
    g_stats.gd_multi += gd_now.v ? 1 : 0;
    gd_now = gd_rec();
    gd_now.v = true;
    gd_now.chk = gd_pc_v and gd_pc == dpc and (dpc & 1) == 0;   /* (an odd pc: a wrong path's, no window) */
    gd_now.pc = dpc;
    gd_now.n = static_cast<uint8_t>(std::min<size_t>(run.size(), 22));
    for(int i = 0; i < 22; i++) {
      gd_now.b[i] = (i < gd_now.n) ? run[i] : 0;
    }
    gd_now.len = len;
    gd_now.route = route;
    gd_now.cls = cls;
  }

  /* B5: a STOP's routine record (enter_mc pushed it) */
  bool mark_stop(bool entered, uint16_t opword0) {
    if(entered and opword0 == STOP_OPWORD) {
      recs.back().stop = true;
      for(size_t k = q.size(); k-- > 0;) {
	if(q[k].mc_head) {
	  q[k].rec_stop = true;
	  break;
	}
      }
      ++g_stats.stops;
    }
    return entered;
  }

  /* H2: what the model owns at the decode pc (H2_OWN_*): the RTL takes a
   * PLA record only when none of it holds */
  /* N2d: the model owns nothing at dpc but its queues */
  static bool n2d_off() {
    static const bool off = getenv("FE68K_N2D_OFF") != nullptr;   /* (measurement: H3's rule) */
    return off;
  }
  bool slow_now = false;   /* N5: the last 68k decode was one the RTL's slow take lowers */
  bool leave_two = false;  /* N5: the tick left a slow take of two pieces */
  bool lf_busy = false;    /* N5g: the RTL's MOVEM unit hands pieces next cycle: decode holds */
  bool lw_lok_rtl = false; /* N8i: low68k lowers the instruction at the decode pc (fe68k_lw_lok) */
  uint32_t lw_lok_pc = 0;  /* (the pc that verdict is for: the model waits a tick for its own) */
  static bool n8i_off() {
    static const bool off = getenv("FE68K_NO_N8I") != nullptr;
    return off;
  }
  static bool n8h_off() {
    static const bool off = getenv("FE68K_NO_N8H") != nullptr;
    return off;
  }
  static bool n8g_off() {
    static const bool off = getenv("FE68K_NO_N8G") != nullptr;
    return off;
  }
  static bool n8f_off() {
    static const bool off = getenv("FE68K_NO_N8F") != nullptr;
    return off;
  }
  /* N8f: the length ROM says the opword is out of the slice (route out, no
   * decode exception): the RTL's stop take */
  static bool rtl_out(uint16_t op) {
    if(not ild_known(op)) {
      return false;
    }
    const int p = fe68k_pd_probe(op, 0);
    return (p & 3) == PDR_OUT and ((p >> 2) & 15) != PD_TRAP;
  }
  static bool n8c_off() {
    static const bool off = getenv("FE68K_NO_N8C") != nullptr;
    return off;
  }
  static bool n8b_off() {
    static const bool off = getenv("FE68K_NO_N8B") != nullptr;
    return off;
  }
  bool n2d_free() const { return (h2_own() & ~static_cast<uint32_t>(H2_OWN_QUEUE | H2_OWN_SEQ)) == 0; }
  uint32_t h2_own() const {
    uint32_t o = 0;
    /* (H3: anything not yet handed -- a PLA record the model took for
     * another reason included -- orders a take behind it) */
    o |= (handed < q.size() or hand_open) ? H2_OWN_QUEUE : 0;
    o |= not seqq.empty() ? H2_OWN_SEQ : 0;
    o |= in_mc ? H2_OWN_MC : 0;
    o |= (not running or stopped or ifault_out) ? H2_OWN_STOP : 0;
    /* (N7b: the uncached re-run's arming is the RTL's too: fe.sv r_unc_armed) */
    /* (N8c: the assists are the RTL's takes, which hold every other take
     * at the assist's pc; FE68K_NO_N8C: the model's) */
    o |= (assist and assist_armed and dpc == assist_pc and n8c_off()) ? H2_OWN_ARM : 0;
    o |= (mis_mode and n8i_off()) ? H2_OWN_MIS : 0;   /* (N8i: an MA re-run is the RTL's) */
    /* (N8b: a pending interrupt is the RTL's take, which waits for nothing
     * else; FE68K_NO_N8B: the model's) */
    o |= (irq_level > 0 and not irq_hold and n8b_off()) ? H2_OWN_IRQ : 0;
    return o;
  }

  /* decode one instruction at dpc; false if it cannot yet */
  const char *dec_why = "?";   /* N8: what the model's own non-decoder decode was */
  bool decode_one() {
    using namespace uisa_model;
    slow_now = false;
    dec_why = "?";
    if(stopped or not seqq.empty() or ifault_out) {
      return false;
    }
    if(in_mc) {
      return decode_mc();
    }
    /* W5: the access-fault assist: the back end took a guest access fault in
     * the instruction at dpc and restarted here.  Nothing of it committed
     * (but the stores of an earlier ICQ instruction of a long flow, or of an
     * earlier millicode word, as q800sim's writes before its fault): enter
     * `exception` with vector 2 at this pc, as a decode-time exception */
    if(assist and assist_acc and assist_armed and dpc == assist_pc) {
      dec_why = "access-fault assist";
      if(assist_double) {
	/* N8l: the RTL's stop (fe.sv w_dtake; fe68k_h3 kind 20) */
	if(not follow and not n8c_off() and getenv("FE68K_NO_N8L") == nullptr and n2d_free()) {
	  leave_now = true;
	  return false;
	}
	if(q.size() + 1 > UOPQ_MAX and not follow) {
	  return false;
	}
	++g_stats.acc_double;
	deliver_stop(0, uisa::UISA_ILLEGAL, dpc, false,
		     "double fault: an access fault in an exception or interrupt routine (q800sim halts)");
	/* (the routine committed its writes ahead of the faulting frame store,
	 * e.g. the stack pointer: only memory compares, as at a stop inside a
	 * routine) */
	g_stop.mc = true;
	assist = false;
	return true;
      }
      /* q800sim's bitfield instructions read and write memory a byte at a
       * time, so its SSW says SIZE = byte for a fault in one; the core's
       * flows and the bitfield routine make word and longword accesses (at
       * the same addresses: the field's longwords are aligned).  For a
       * bitfield opword on memory the record asks decode_mc to patch the
       * stacked SSW before the routine's gexit (fix_ssw) */
      if(blocks.empty()) {
	bytes_wait = true;
	return false;
      }
      make_run();
      /* (W6: a fetch fault's restart: the run may end at the faulted page,
       * with no opword at all) */
      if(not run_fault_end and (run.size() < 2 or (run.size() < 6 and not run_taken_end))) {
	bytes_wait = true;
	return false;
      }
      const uint16_t aop = (run.size() >= 2) ? run16(0) : 0;
      /* (not when the fault is on a memory-indirect EA's pointer, a long
       * read in q800sim too: in millicode that load is ea.s's (the faulting
       * uop's pc, assist_upc); a PLA flow's cannot be told from the field's
       * accesses, so a full-format memory-indirect EA is left alone) */
      const bool ea_upc = assist_mc and assist_upc >= MC_BASE + MC_SYM_get_ext and assist_upc < MC_BASE + MC_SYM_dbcc;
      const int eam = (aop >> 3) & 7, ear = aop & 7;
      const bool full_ea = (eam == 6 or (eam == 7 and ear == 3)) and run.size() >= 6 and (run16(4) & 0x100) and
	(run16(4) & 7) != 0;
      /* (W6: not when the run ends at a faulted page before the bitfield
       * instruction's end -- opword, extension word, the EA's words: it never
       * ran, so the fault is the fetch fault, SIZE word in q800sim too) */
      uint32_t bf_len = 4 + ((eam == 5 or eam == 6) ? 2u : (eam == 7) ? ((ear == 1) ? 4u : (ear <= 3) ? 2u : 0u) : 0u);
      if((eam == 6 or (eam == 7 and ear == 3)) and run.size() >= 6 and (run16(4) & 0x100)) {
	const uint32_t xw = run16(4), bds = (xw >> 4) & 3, ods = xw & 3;   /* full format: bd, od */
	bf_len += ((bds == 2) ? 2u : (bds == 3) ? 4u : 0u) + ((ods == 2) ? 2u : (ods == 3) ? 4u : 0u);
      }
      /* (the patch's verdict needs the bitfield's bytes, or the run's end) */
      if(((aop & 0xf8c0) == 0xe8c0) and ((aop & 0x38) != 0) and run.size() < bf_len and not run_fault_end and
	 not run_taken_end) {
	bytes_wait = true;
	return false;
      }
      const bool ifetch_flt = run_fault_end and run.size() < bf_len;
      const bool bf_mem = ((aop & 0xf8c0) == 0xe8c0) and ((aop & 0x38) != 0) and not ea_upc and
	not(full_ea and not assist_mc) and not ifetch_flt;
      /* N8c: the RTL enters it (fe.sv w_atake): leave it, and follow the
       * take (fe68k_h3 kind 12) */
      if(not follow and not n8c_off() and n2d_free()) {
	leave_now = true;
	return false;
      }
      if(not enter_exc(2, 0)) {
	return false;
      }
      --g_stats.exc_decode;
      ++g_stats.acc_faults;
      recs.back().fix_ssw = bf_mem;
      for(size_t k = q.size(); k-- > 0;) {
	if(q[k].mc_head) {
	  q[k].rec_fix = bf_mem;
	  break;
	}
      }
      g_stats.acc_bf += bf_mem ? 1 : 0;
      g_stats.acc_faults_mc += assist_mc ? 1 : 0;
      /* the assist stays pending until the routine's gexit retires: a
       * restart at the pc before then (an xflush that replaced the entry
       * sequence) enters again.  Decoding the instruction instead would run
       * it twice, its stores before the fault included (acc_fault under
       * --xflush-every: BFCHG toggled its first page's bytes twice) */
      assist_armed = false;
      return true;
    }
    /* S6: a pending interrupt is taken here, at a 68k instruction boundary:
     * never inside a millicode routine (in_mc), between a long flow's ICQ
     * instructions (seqq) or after a stop */
    if(irq_level > 0 and not irq_hold) {
      dec_why = "interrupt";
      /* N8b: the RTL takes it (fe.sv w_itake, next cycle): leave it, and
       * follow the take (fe68k_h3 kind 10) */
      if(not follow and not n8b_off() and n2d_free()) {
	leave_now = true;
	return false;
      }
      return enter_exc(0, irq_level);
    }
    if(blocks.empty()) {
      bytes_wait = true;
      return false;
    }
    make_run();
    /* W6: the opword is on a page whose walk faulted */
    if(run_fault_end and run.size() < 2) {
      /* N8f: the RTL's fetch-fault take (fe68k_h3 kind 14) */
      if(not follow and not n8f_off() and n2d_free()) {
	leave_now = true;
	return false;
      }
      if(q.size() + 1 > UOPQ_MAX and not follow) {
	return false;
      }
      dec_why = "fetch fault";
      deliver_ifault(dpc);
      return true;
    }
    if(run.size() < 2 or (run.size() < 4 and not(run_taken_end or run_fault_end) and not follow)) {
      bytes_wait = true;
      return false;
    }
    const uint32_t rlen = static_cast<uint32_t>(run.size());
    const uint16_t opword0 = run16(0);
    const uint16_t opword = stop_as_move_sr(opword0);
    if(opword == HALT_OPWORD) {
      /* N8f: the RTL's stop take (fe68k_h3 kind 13) */
      if(not follow and not n8f_off() and n2d_free() and rtl_out(opword)) {
	leave_now = true;
	return false;
      }
      if(q.size() + 1 > UOPQ_MAX and not follow) {
	return false;
      }
      gd_note(2, PDR_OUT, PD_NONE);
      deliver_stop(opword, uisa::UISA_HALT, dpc + 2, true, "end opword");
      return true;
    }
    beyond = false;
    const Flow f_sup = select_flow(opword, 0x2700, dpc, qm);
    const Flow f_user = select_flow(opword, 0x0000, dpc, qm);
    /* the flow the front end runs (fe68k_scope.hh eff_flow: an SR-dependent
     * selection runs its millicode routine) */
    const Flow f = eff_flow(f_sup, f_user);
    /* S6: an exception decode raises (an illegal opword, an unimplemented
     * line-F opword, MOVEM with an illegal mode: fe68k_scope.hh
     * decode_exc_vector) needs no more than the opword */
    const int dvec = decode_exc_vector(opword, f);
    if(dvec != 0 and beyond and not(run_taken_end or run_fault_end)) {
      bytes_wait = true;
      return false;   /* the selection read words not here yet */
    }
    if(dvec != 0) {
      /* N7a: an exception the RTL raises at decode itself (the vector ROM's,
       * pla68k_dvec.hex: the same for every extension word): leave it, and
       * follow its take (fe68k_h3 kind 8) */
      if(not follow and n2d_free() and dvec_stable(opword) and getenv("FE68K_NO_N7A") == nullptr) {
	leave_now = true;
	return false;
      }
      if(q.size() + EXC_ENTRY_UOPS > UOPQ_MAX and not follow) {
	return false;
      }
      gd_note(2, PDR_OUT, PD_TRAP);
      dec_why = dvec_stable(opword) ? "decode exception (room)" : "decode exception (unstable)";
      return enter_exc(dvec, 0);
    }
    /* the length decoder: a full-format index word adds its bd / od words
     * (Machine::scan_full), and the index words are read for the expansion
     * (fe68k_scope.hh read_idx).  The same Machine resolves the immediates
     * below (Machine::imm, after scan_full: the extension words move) */
    Machine mach;
    mach.mem = &qm;
    mach.gpc_insn = dpc;
    mach.full_n = 0;
    mach.full_extra = 0;
    mach.fail = R_MATCH;
    std::vector<idx_word> iw;
    /* MOVEM (S5): its mask and EA words (an indexed mode's index word read
     * and scanned as a flow's) */
    seq_words sw;
    const bool idx_ok = (f.kind == K_SEQUENCER) ? movem_words(mach, opword, dpc, f, sw, iw)
						: ((f.kind != K_PLA) or read_idx(mach, f, iw));
    const uint32_t ilen = static_cast<uint32_t>(f.ilen + mach.full_extra);
    /* W6: an extension word is on the next page, whose walk faulted (the
     * selection's reads past the instruction's length are not fetches).  An
     * FPU instruction's routine reads words past the flow's length (an
     * FDBcc displacement, an FScc / FTRAPcc operand, an immediate: x2 / x3
     * or program-space loads), all of which q800sim fetches: its own length
     * (fp_len) counts */
    /* (and a millicode instruction's full-format index word: its routine
     * reads the bd / od words the brief length does not count, which q800sim
     * fetches -- the index word is the brief length's last) */
    uint32_t mc_full = 0;
    if(run_fault_end and f.kind == K_MILLICODE and ilen >= 4 and ilen <= rlen and
       (((opword >> 3) & 7) == 6 or (opword & 0x3f) == 0x3b)) {
      const int full0 = mach.full_extra;
      mach.scan_full(static_cast<int>(ilen) - 2);
      mc_full = static_cast<uint32_t>(mach.full_extra - full0);
    }
    const uint32_t need = std::max(ilen + mc_full, fp_len(opword, rlen));
    if(run_fault_end and need > rlen) {
      /* N8l: the RTL's fetch fault at an extension word (fe.sv w_fxtake; a
       * privilege-first opword's violation, w_pxtake): leave it, follow it
       * (fe68k_h3 kind 14, or 8) */
      if(not follow and getenv("FE68K_NO_N8L") == nullptr and n2d_free() and dvec == 0) {
	leave_now = true;
	return false;
      }
      if(q.size() + EXC_ENTRY_UOPS > UOPQ_MAX and not follow) {
	return false;
      }
      /* q800sim checks the privilege of MOVEC, MOVES, MOVE to / from SR and
       * FSAVE / FRESTORE before it fetches their extension words (ANDI /
       * ORI / EORI to SR and STOP fetch first): in user state they take the
       * privilege violation, not the fetch fault.  S is the committed one,
       * settled once nothing older is queued here and no gsr writer is in
       * the core */
      const bool priv_first = ((opword0 & 0xfffe) == 0x4e7a) or
			      ((opword0 & 0xff00) == 0x0e00 and ((opword0 >> 6) & 3) != 3) or
			      ((opword0 & 0xffc0) == 0x40c0) or ((opword0 & 0xffc0) == 0x46c0) or
			      ((opword0 & 0xff80) == 0xf300);
      if(priv_first) {
	if((not q.empty() or m_gsr_busy) and not follow) {
	  return false;
	}
	if(not m_sup) {
	  dec_why = "privilege before fetch fault";
	  return enter_exc(8, 0);
	}
      }
      dec_why = "fetch fault (extension)";
      deliver_ifault(dpc + rlen);
      return true;
    }
    if(ilen > rlen or (beyond and not follow and not(run_taken_end or run_fault_end))) {
      if(not run_taken_end) {
	bytes_wait = true;
	return false;   /* the rest is on its way */
      }
      /* N8g: the RTL drops that prediction (fe.sv w_drop) */
      if(not follow and not n8g_off() and n2d_free() and ild_known(opword0)) {
	bytes_wait = true;
	return false;
      }
      /* fetch predicted a taken branch ending inside this instruction: drop
       * that prediction, the block runs on to its line's end */
      const size_t bi = run_blocks - 1;
      const uint32_t e = blocks[bi].end;
      ++g_stats.bogus;
      if(trace) {
	fprintf(stderr, "[fe68k] %08x: fetch predicted a branch ending at %08x, mid-instruction\n", dpc, e);
      }
      resteer(bi, e, false, 0, false, 0);
      return false;
    }
    int n_core = 0;
    const std::string why = idx_ok ? scope(f_sup, f_user, true, &n_core, nullptr, iw.data(),
					   (f.kind == K_SEQUENCER) ? &sw : nullptr)
				   : "reserved full-format index word";
    if(not why.empty()) {
      /* N8f: the RTL's stop take (fe68k_h3 kind 13) */
      if(not follow and not n8f_off() and n2d_free() and rtl_out(opword0)) {
	leave_now = true;
	return false;
      }
      if(q.size() + 1 > UOPQ_MAX and not follow) {
	return false;
      }
      gd_note(ilen, PDR_OUT, PD_NONE);
      deliver_stop(opword, uisa::UISA_ILLEGAL, dpc + ilen, false, why);
      return true;
    }
    if(assist and not assist_acc and assist_armed and dpc == assist_pc) {
      /* S6, the zero-divide assist: the back end trapped this instruction
       * (a PLA flow's guest divide with a zero divisor) and restarted here.
       * It runs again as its millicode routine (DIVU.W / DIVS.W: divw;
       * DIVx.L: divl), which commits the 68040's side effects ((An)+ / -(An),
       * C cleared) and raises the zero-divide exception (gfault 5) */
      int32_t entry = -1;
      if((opword & 0xf0c0) == 0x80c0) {
	entry = static_cast<int32_t>(MC_SYM_divw);
      }
      else if((opword & 0xffc0) == 0x4c40) {
	entry = MC_ENTRY[opword];
      }
      /* N8c: the RTL enters the routine (fe.sv w_ztake, E1's entry):
       * leave it, and follow the take (fe68k_h3 kind 11) */
      bool z_full = false;
      for(const idx_word &I : iw) {
	z_full |= I.full;
      }
      if(not follow and not n8c_off() and n2d_free() and entry >= 0 and (rlen >= 10 or (run_fault_end and not n8g_off())) and
	 not z_full) {
	leave_now = true;
	leave_mc = true;
	return false;
      }
      if(entry < 0 or not mc_scope(entry).why.empty()) {
	std::cerr << "fe68k: a trap assist at " << std::hex << dpc << " for opword " << opword << std::dec
		  << ", which has no routine in the slice\n";
	abort();
      }
      Flow fm = f;
      fm.kind = K_MILLICODE;
      fm.mc_entry = entry;
      /* x4 is the brief-format fall-through (the routine adds full-format
       * words itself) */
      dec_why = "zero-divide assist (model)";
      if(not enter_mc(opword, fm, static_cast<uint32_t>(f.ilen))) {
	return false;   /* (its entry needs bytes not here yet: the assist stays pending) */
      }
      assist = false;
      ++g_stats.assists;
      return true;
    }
    if(unc_armed and dpc == unc_pc) {
      /* U2: B0's re-run of this instruction: an opword with an uncached
       * routine runs through it (every access once, in order); the rest
       * decode as before, their PLA flow serialized by the core */
      static const uint32_t unc_lo = getenv("FE68K_UNC_LO") ? strtoul(getenv("FE68K_UNC_LO"), nullptr, 0) : 0;
      static const uint32_t unc_hi = getenv("FE68K_UNC_HI") ? strtoul(getenv("FE68K_UNC_HI"), nullptr, 0) : ~0u;
      const int32_t entry = (dpc >= unc_lo and dpc <= unc_hi) ? unc_entry(opword) : -1;   /* (debug: a pc range) */
      if(entry >= 0 and f.kind == K_PLA and mc_scope(entry).why.empty()) {
	/* N7b: the RTL enters the routine itself (fe.sv w_utake): leave it */
	bool unc_full = false;
	for(const idx_word &I : iw) {
	  unc_full |= I.full;
	}
	/* (N8k: a full-format index word too: the RTL's entry takes the brief length) */
	if(not follow and n2d_free() and (not unc_full or getenv("FE68K_NO_N8K") == nullptr) and
	   (rlen >= 10 or (run_fault_end and not n8g_off())) and
	   getenv("FE68K_NO_N7B") == nullptr) {
	  leave_now = true;
	  leave_mc = true;
	  return false;
	}
	Flow fm = f;
	fm.kind = K_MILLICODE;
	fm.mc_entry = entry;
	dec_why = not n2d_free() ? "uncached routine (model): owned" : unc_full ? "uncached routine (model): full index" :
		  run_fault_end ? "uncached routine (model): fault end" : (rlen < 10) ? "uncached routine (model): short" :
		  "uncached routine (model): other";
	if(not enter_mc(opword, fm, static_cast<uint32_t>(f.ilen))) {
	  return false;   /* (its entry needs bytes not here yet: the assist stays armed) */
	}
	++g_stats.unc_assists;
      }
      unc_armed = false;
      unc_assist = false;
      if(entry >= 0 and f.kind == K_PLA and mc_scope(entry).why.empty()) {
	return true;
      }
    }
    if(f.kind == K_MILLICODE) {
      /* E1: a millicode instruction the RTL enters itself (fe.sv
       * w_mtake, next cycle, with the same own bits): the entry ROM has its
       * routine, the window has x2 / x3's bytes and no fault end.  Leave it
       * (nothing has changed yet) and follow the take (fe68k_h3) */
      /* (N7e: and RTE, whose steer pops the RTL's exception return stack) */
      const bool rte_rtl = opword0 == 0x4e73 and static_cast<uint32_t>(f.mc_entry) == MC_SYM_rte and
			   getenv("FE68K_NO_N7E") == nullptr;
      /* (N7f: and an XSEL opword's default routine -- a bitfield, DIVx.L or
       * MOVE16 whose extension word picks no variant -- with no full-format
       * index word at pc + 4: low68k.sv xdef) */
      uint32_t w4 = 0;
      qm.ifetch(dpc + 4, 2, w4);
      const bool xdef_rtl = flows::XSEL_INDEX[opword] >= 0 and
			    (((opword & 0xf8c0) == 0xe8c0) or ((opword & 0xffc0) == 0x4c40) or ((opword & 0xfff8) == 0xf620)) and
			    not((((opword >> 3) & 7) == 6 or (opword & 0x3f) == 0x3b) and (w4 & 0x100) and
				(opword & 0xfff8) != 0xf620) and
			    not ild_known(opword) and getenv("FE68K_NO_N7F") == nullptr;
      if(not follow and (n2d_off() ? own_now == 0 : n2d_free()) and (mce_rom(opword0) == f.mc_entry or rte_rtl or xdef_rtl) and
	 (rlen >= 10 or (run_fault_end and not n8g_off()))) {
	leave_now = true;
	leave_mc = true;
	return false;
      }
      if(not follow) {
	/* (why E1 left it to the model) */
	const int why = not(n2d_off() ? own_now == 0 : n2d_free()) ? 0 : mce_rom(opword0) != f.mc_entry ? 1 :
			rlen < 10 ? 2 : run_fault_end ? 3 : 4;
	++g_stats.e1_why[why];
	if(why == 1) {
	  ++g_stats.e1_mce[f.mc_entry & 0x3fff];
	}
      }
      if(rlen < 10 or (q.size() + MC_ENTRY_UOPS > UOPQ_MAX and not follow)) {
	static char eb[64];
	snprintf(eb, sizeof eb, "E1 %s %04x", (rlen < 10) ? (run_fault_end ? "fault end" : "short") : "room", opword0);
	dec_why = eb;
	return mark_stop(enter_mc(opword, f, ilen), opword0);   /* (it waits, or drops a fetch prediction: no decode yet) */
      }
      gd_note(ilen, PDR_MC, pd_class(opword, PDR_MC, f.mc_entry, BC_NONE));
      return mark_stop(enter_mc(opword, f, ilen), opword0);
    }
    /* the immediates: Machine::imm against the extension words */
    const uint32_t npc = dpc + ilen;
    std::vector<uisa_fuop> us;
    std::vector<uint32_t> imms;
    {
      const int bad = pla_uops(f, mach, us, imms);
      if(bad >= 0) {
	std::cerr << "fe68k: immediate of uop " << bad << " at pc " << std::hex << dpc << std::dec
		  << " not resolvable: " << mach.why << "\n";
	abort();
      }
    }
    lowered L = (f.kind == K_SEQUENCER) ? lower_movem(sw, iw.data())
					: lower(us.data(), imms.data(), f.len, dpc, iw.data());
    if(not L.why.empty() or not L.chunk_why.empty() or L.ends.empty() or L.ends.back() + 1 != L.u.size()) {
      std::cerr << "fe68k: lowering at pc " << std::hex << dpc << std::dec << ": " << L.why << L.chunk_why << "\n";
      abort();
    }
    /* RTL coverage (stats_t cov): what lowering did to the PLA template */
    const int cov_cls = (f.kind == K_PLA) ? pla_cov(us, imms, iw, L) : -1;
    const bool cov_mis = mis_mode;
    /* PLA slice: the RTL can expand it from the PLA ROM (pla_shape), unless
     * this is an MA re-run (no misaligned split, no fold: checked below) */
    const bool pla_s = pla_shape(opword, cov_cls, L, ilen);
    bool pla_rec = g_pla_hand and pla_s and not mis_mode;
    /* H3: a PLA record with nothing of the model's at the pc is the RTL's
     * (fe.sv w_take, next cycle, with the same own bits): leave it
     * (nothing has changed yet), and follow the RTL's take (fe68k_h3) */
    /* N2d (FE68K.md "Milestone 4"): and when all the model owns is its
     * queue (the RTL waits for the hand-over: the order) */
    if(pla_rec and not follow and (n2d_off() ? own_now == 0 : n2d_free())) {
      leave_now = true;
      return false;
    }
    /* the predecode's route is the unsplit flow's */
    const bool longf0 = L.ends.size() > 1;
    /* MA: the re-run of a misaligned access: every access split into byte
     * pieces, the flow cut again */
    int n_pieces = 0;
    /* N8i: an MA re-run's flow is the RTL's long-flow engine's (fe.sv
     * w_etake: low68k's lowering; MOVEM: lf68k's), its split's failure too:
     * leave it, and follow the take (fe68k_h3 kind 18) */
    if(mis_mode and not follow and not n8i_off() and not g_fold and n2d_free()) {
      bool xfull = false;
      for(const idx_word &I : iw) {
	xfull |= I.full;
      }
      const bool xs_ok = flows::XSEL_INDEX[opword] < 0 or (f.len <= 14 and (ild_known(opword) or not xfull));
      if(f.kind == K_PLA and xs_ok and L.u.size() <= 16 and lw_lok_pc != dpc) {
	bytes_wait = true;   /* (the RTL's verdict for this pc comes next tick) */
	return false;
      }
      if((f.kind == K_PLA and xs_ok and lw_lok_rtl and L.u.size() <= 16) or
	 (f.kind == K_SEQUENCER and not movem_indexed(opword))) {
	leave_now = true;
	return false;
      }
    }
    if(mis_mode) {
      const std::string mw = split_mis(L, &n_pieces);
      if(not mw.empty()) {
	if(q.size() + 1 > UOPQ_MAX) {
	  return false;
	}
	if(trace) {
	  fprintf(stderr, "[fe68k] %08x %04x: split flow out of the slice (%s):", dpc, opword, mw.c_str());
	  for(const low_uop &u : L.u) {
	    fprintf(stderr, " %s r%d,r%d,r%d,%08x;", uisa::OPS[u.op].mnem, u.rd, u.rs1, u.rs2, u.imm);
	  }
	  fprintf(stderr, "\n");
	}
	gd_note(ilen, PDR_OUT, PD_NONE);
	++g_stats.mis_stops;
	deliver_stop(opword, uisa::UISA_ILLEGAL, dpc + ilen, false, mw);
	mis_mode = false;
	return true;
      }
    }
    /* S7: fold the (An)+ / -(An) base updates into their accesses, inside
     * each ICQ instruction */
    bool cov_fold = false;
    if(g_fold and L.why.empty() and L.chunk_why.empty() and not L.ends.empty()) {
      int np = 0, nq = 0;
      fold_bwb(L, &np, &nq);
      cov_fold = (np + nq > 0);
      pla_rec = pla_rec and not cov_fold;
      g_stats.fold_post += static_cast<uint64_t>(np);
      g_stats.fold_pre += static_cast<uint64_t>(nq);
    }
    /* N5 (FE68K.md "N5"): a flow the RTL lowers itself (low68k.sv: a
     * K_PLA flow that is not a PLA record, one ICQ instruction handed as one
     * or two pieces -- hand_over's cut at 4 core uops) is the RTL's slow take
     * (fe.sv w_stake, next cycle): leave it, and follow */
    {
      const bool full_iw = false;
      size_t cl = 0, c1 = 0, c2 = 0;
      bool open1 = true;
      for(const low_uop &x : L.u) {
	const size_t c = static_cast<size_t>(::fe68k::core_uops(static_cast<uint16_t>(x.op)));
	cl += c;
	if(open1 and c1 + c <= ENTRY_CORE_MAX) {
	  c1 += c;
	}
	else {
	  open1 = false;
	  c2 += c;
	}
      }
      /* (N6: an XSEL opword's variant too, when it is a PLA flow of at most 7 uops) */
      /* (N6a: MULx.L, whose route the general decoder knows from the opword;
       * the other families wait for N6b) */
      /* (N6: an XSEL opword's variant, a PLA flow of at most 7 uops: low68k
       * resolves it when the length ROM does not, fe.sv w_gd_known2) */
      bool any_full = false;
      for(const idx_word &I : iw) {
	any_full |= I.full;
      }
      /* (N8k: low68k takes up to 14 rows; more than 8 lowered uops go to the long-flow engine) */
      const bool xsel_ok = flows::XSEL_INDEX[opword] < 0 or (f.len <= 14 and (ild_known(opword) or not any_full));
      const bool slow_ok = f.kind == K_PLA and xsel_ok and not pla_rec and not mis_mode and
			   L.ends.size() == 1 and L.u.size() <= 8 and c2 <= ENTRY_CORE_MAX and not longf0 and
			   f.len <= LOW_NI and getenv("FE68K_NO_N5") == nullptr;
      slow_now = slow_ok;
      if(f.kind == K_PLA and not pla_rec and not longf0 and not follow) {
	const int why = not xsel_ok ? 1 : mis_mode ? 2 : L.ends.size() != 1 ? 3 :
			(L.u.size() > 8 or c2 > ENTRY_CORE_MAX) ? 4 : not n2d_free() ? 5 : 0;
	++g_stats.slow_why[why];
	if(why == 1) {
	  ++g_stats.xsel_left[(static_cast<uint32_t>(opword) << 8) | static_cast<uint32_t>(std::min<size_t>(L.u.size(), 255))];
	}
      }
      if(trace) {
	fprintf(stderr, "[fe68k] %08x N5: slow %d (pla_rec %d mis %d full %d ends %zu uops %zu core %zu long %d) follow %d free %d own %x\n",
		dpc, slow_ok, pla_rec, mis_mode, full_iw, L.ends.size(), L.u.size(), cl, longf0, follow, n2d_free(), h2_own());
      }
      if(slow_ok and not follow and n2d_free()) {
	leave_now = true;
	leave_two = (c2 != 0);   /* (two pieces: the take waits for two raw-queue entries) */
	return false;
      }
      /* N8i: a flow low68k lowers that is more than one ICQ instruction (or
       * more than two pieces) is the long-flow engine's (fe68k_h3 kind 18) */
      /* (N9 step 2: the RTL's verdict is the row walker's, lw68k, some
       * cycles after the instruction reaches decode: wait for it) */
      if(f.kind == K_PLA and not slow_ok and not mis_mode and not pla_rec and xsel_ok and L.u.size() <= 16 and not follow and
	 not n8i_off() and not g_fold and n2d_free()) {
	if(lw_lok_pc != dpc) {
	  bytes_wait = true;
	  return false;
	}
	if(lw_lok_rtl) {
	  leave_now = true;
	  return false;
	}
      }
    }
    /* N5g: a MOVEM whose mode is not indexed is the RTL's (lf68k.sv) */
    if(f.kind == K_SEQUENCER and not movem_indexed(opword) and not mis_mode and not follow and n2d_free() and
       getenv("FE68K_NO_N5G") == nullptr) {
      leave_now = true;
      return false;
    }
    /* a long flow (S5: more than one ICQ instruction) goes to the sequencer
     * queue whole, which feeds the uop queue as it drains; anything else
     * waits for room in the uop queue */
    const bool longf = L.ends.size() > 1;
    if(not longf and q.size() + L.u.size() > UOPQ_MAX and not follow) {
      qroom_now = true;
      return false;
    }
    gd_note(ilen, (longf0 or f.kind == K_SEQUENCER) ? PDR_LONG : PDR_PLA, pd_class(opword, PDR_PLA, -1, L.cls));
    gd_now.npc = npc;
    gd_now.ps_v = true;
    gd_now.ps = pla_s;
    if(pla_rec) {
      gd_now.pla = true;
      gd_now.op = opword;
      for(int i = 0; i < 4; i++) {
	uint32_t v = 0;
	if(static_cast<uint32_t>(2 + 2 * i) < ilen) {
	  qm.ifetch(dpc + 2 + 2 * static_cast<uint32_t>(i), 2, v);
	}
	gd_now.pw[i] = static_cast<uint16_t>(v);
      }
    }
    /* a return the jump-return table has learned is a jump: predicted as an
     * indirect one (the BTB), no RAS pop */
    const bool is_rts = (L.cls == BC_RET);
    if(is_rts and g_jret.jump(npc)) {
      L.cls = BC_IND;
      ++g_stats.jret_preds;
    }

    /* what fetch predicted for a branch ending at npc */
    const size_t bi = block_of(npc - 1);
    pred_rec rec{0, BC_NONE, false, 0, -1};
    bool have_rec = false;
    for(const pred_rec &r : blocks[bi].recs) {
      if(r.end == npc) {
	rec = r;
	have_rec = true;
      }
    }
    gd_now.pv = true;
    gd_now.have_rec = have_rec;
    gd_now.rcls = rec.cls;
    gd_now.tk = rec.taken;
    gd_now.tgt = rec.target;
    gd_now.vbogus = have_rec and rec.cls != L.cls;
    if(have_rec and rec.cls != L.cls) {
      /* not the branch fetch took it for */
      ++g_stats.bogus;
      if(trace) {
	fprintf(stderr, "[fe68k] %08x: fetch predicted a %s, decode found a %s\n", dpc, BC_NAMES[rec.cls],
		BC_NAMES[L.cls]);
      }
      if(blocks[bi].taken and blocks[bi].end == npc) {
	gd_rs(bi, false, 0, false, 0);
	resteer(bi, npc, false, 0, false, 0);
      }
      have_rec = false;
    }
    bool pred = false;
    uint32_t ptgt = npc;
    bpu_e be;
    be.pc = dpc;
    be.npc = npc;
    be.cls = L.cls;
    be.rts = is_rts;
    const uint32_t dtgt = dpc + (L.u.empty() ? 0 : L.u.back().imm);   /* a direct branch's target */
    gd_now.direct = L.direct and L.cls != BC_NONE;
    gd_now.dtgt = dtgt;
    if(L.cls != BC_NONE and have_rec) {
      pred = rec.taken;
      ptgt = rec.taken ? rec.target : npc;
      be.pht = rec.pht;
      be.ghr = rec.ghr;
      be.shifted = (rec.cls == BC_COND);
      be.btb = true;
      if(pred and L.direct and ptgt != dtgt) {
	/* a stale target: decode has the right one */
	ptgt = dtgt;
	++g_stats.resteers;
	gd_rs(bi, true, dtgt, true, 0);
	resteer(bi, npc, true, dtgt, true, 0);
      }
    }
    else if(L.cls == BC_UNCOND or (L.cls == BC_CALL and L.direct) or L.cls == BC_RET) {
      /* decode predicts it taken: a direct jump or call to its target, a
       * return to the RAS's top */
      hist_t h = hist_at(blocks[bi], npc, false);
      pred = true;
      if(L.cls == BC_RET) {
	ptgt = h.pop();
      }
      else {
	ptgt = dtgt;
	if(L.cls == BC_CALL) {
	  h.push(npc);
	}
      }
      ++g_stats.resteers;
      gd_rs(bi, true, ptgt, false, (L.cls == BC_RET) ? 2 : (L.cls == BC_CALL) ? 1 : 0);
      resteer(bi, npc, true, ptgt, false, (L.cls == BC_RET) ? 2 : (L.cls == BC_CALL) ? 1 : 0);
    }
    /* an indirect branch trains the indirect-target predictor (bp68k.sv) at
     * retire, on its block's starting history */
    if(L.cls == BC_IND or ((L.cls == BC_CALL or L.cls == BC_UNCOND) and not L.direct)) {
      be.ind = true;
      be.ith = blocks[bi].before.ghr;
      be.ppred = pred;
      be.ptgt = ptgt;
    }
    const bool taken_end = blocks[bi].taken and blocks[bi].end == npc;
    if(pred != taken_end) {
      std::cerr << "fe68k: internal: prediction " << pred << " at " << std::hex << dpc
		<< " but the block's taken end is " << blocks[bi].end << std::dec << "\n";
      abort();
    }
    const int bidx = (L.cls != BC_NONE) ? alloc_bpu(be) : 0;
    dec_frec = blocks[bi].frec;
    gd_now.vcls = L.cls;
    gd_now.vdirect = L.direct;
    gd_now.vpred = pred;
    gd_now.vptgt = ptgt;
    gd_now.n_btb = be.btb;
    gd_now.n_pht = be.pht >= 0;
    gd_now.n_ind = be.ind;
    gd_now.n_rts = is_rts;
    gd_now.n_frec = blocks[bi].frec;
    gd_now.n_slot = static_cast<int>((npc - 2 - blocks[bi].line) / 2);
    if(L.cls != BC_NONE and not follow) {
      note_v = true;
      note_rts = is_rts;
      note_frec = blocks[bi].frec;
      note_slot = static_cast<int>((npc - 2 - blocks[bi].line) / 2);
      note_cls = L.cls;
      note_ppred = pred;
      note_ptgt = ptgt;
      note_btb = be.btb;
      note_pht = be.pht >= 0;
      note_ind = be.ind;
    }
    size_t chunk = 0;
    for(size_t k = 0; k < L.u.size(); k++) {
      const low_uop &u = L.u[k];
      const bool last = (k + 1 == L.u.size());
      /* eoi ends each ICQ instruction (chunk); the last ends the 68k
       * instruction (insn_end) and carries the prediction */
      const bool eoi = (k == L.ends[chunk]);
      fuop x{u.op, u.rd, u.rs1, u.rs2, u.imm, dpc, npc, eoi, last and pred, last ? ptgt : npc,
	     static_cast<uint8_t>(last ? bidx : 0), false};
      x.end = last;   /* a PLA flow's last uop ends the 68k instruction */
      x.alloc = last and L.cls != BC_NONE;
      x.bwb = u.bwb;
      x.binc = u.binc;
      x.mis = u.mis;
      if(pla_rec) {
	x.pla = true;
	x.popw = opword;
	for(int i = 0; i < 4; i++) {
	  uint32_t v = 0;
	  if(static_cast<uint32_t>(2 + 2 * i) < ilen) {
	    qm.ifetch(dpc + 2 + 2 * static_cast<uint32_t>(i), 2, v);
	  }
	  x.pw[i] = static_cast<uint16_t>(v);
	}
      }
      (longf ? seqq : q).push_back(x);
      chunk += eoi ? 1 : 0;
    }
    if(longf) {
      ++g_stats.long_insns;
      g_stats.long_chunks += L.ends.size();
      g_icq[dpc] = static_cast<int>(L.ends.size());
      drain_seq();
    }
    if(f.kind == K_SEQUENCER) {
      ++g_stats.movem_insns;
    }
    if(mis_mode) {
      ++g_stats.mis_insns;
      g_stats.mis_pieces += static_cast<uint64_t>(n_pieces);
      mis_mode = false;
      mis_first = false;
    }
    if(trace) {
      fprintf(stderr, "[fe68k] %08x %04x ilen %u%s:", dpc, opword, ilen, pla_rec ? " pla" : "");
      for(size_t k = 0, c = 0; k < L.u.size(); k++) {
	const low_uop &u = L.u[k];
	fprintf(stderr, " %s r%d,r%d,r%d,%08x%s%s%s", uisa::OPS[u.op].mnem, u.rd, u.rs1, u.rs2, u.imm,
		u.bwb ? (" [r" + std::to_string(u.rs1) + "+=" + std::to_string(u.binc) + "]").c_str() : "",
		u.mis ? (u.mis & 4) ? " [ma]" : " [mis]" : "",
		(L.ends.size() > 1 and k == L.ends[c] and k + 1 < L.u.size()) ? " |" : "");
	c += (k == L.ends[c]) ? 1 : 0;
      }
      if(L.cls != BC_NONE) {
	fprintf(stderr, " [%s%s pred %d -> %08x bpu %d]", BC_NAMES[L.cls], be.btb ? " btb" : "", pred, ptgt, bidx);
      }
      fprintf(stderr, "\n");
    }
    g_stats.fuops += L.u.size();
    ++g_stats.insns;
    if(cov_cls >= 0) {
      ++g_stats.cov[cov_cls];
      g_stats.cov_long += (L.ends.size() > 1) ? 1 : 0;
      g_stats.cov_fold += cov_fold ? 1 : 0;
      g_stats.cov_mis += cov_mis ? 1 : 0;
    }
    /* the blocks decode is done with */
    if(pred) {
      pop_n(bi + 1);
    }
    else {
      pop_done(npc);
    }
    dpc = pred ? ptgt : npc;
    if(not follow) {
      dpc_mark(DPE_TAKE);
      dpc_take_n++;
      dpc_take_chk = gd_now.v and gd_now.chk;
    }
    return true;
  }

  /* H3 (FE68K.md "H"): the RTL took the PLA record at pc this cycle, the one
   * the last tick left it (fe68k_h3, before this tick).  Decode it as that
   * tick would have (its blocks and history), with no fetch commands, no
   * decode-pc event and no note (fetch68k, the decode pc and trn68k took
   * the RTL's), its uops into q as handed (dec68k has the record), tagged
   * from the tag the RTL gave it; then its next pc, bpu index and tag must
   * be the RTL's */
  void h3_follow(uint32_t pc, uint32_t next, int bpu_rtl, bool br, uint64_t tag, int kind) {
    /* (the RTL took: a word or record left since is a new wait -- a loop
     * re-entering the same pc is not one long wait) */
    leave_run = 0;
    e3_leave_run = 0;
    auto h3_fail = [&](const char *why) {
      std::cerr << "fe68k: H3: the RTL's take at " << std::hex << pc << std::dec << " (kind " << kind << "): " << why
		<< " (q " << q.size() << " handed " << handed << " last dec_why " << dec_why << ", opword " << std::hex
		<< [&] { uint32_t w = 0; qm.ifetch(pc, 2, w); return w; }() << std::dec << ")\n";
      abort();
    };
    if(kind == 16) {
      /* N8f: the RTL's reset sequence: the gsr write, at the restart pc */
      if(not reset_rtl or handed != q.size() or hand_open) {
	h3_fail("the model has no reset sequence to follow there");
      }
      q.push_back(fuop{uisa::UISA_ADDI, MC_GSR, 0, 0, g_reset_sr, pc, pc, true, false, pc, 0, false});
      q.back().sys = true;
      if(g_reset_stopped) {
	q.back().stop = true;
	++g_stats.stop_resets;
      }
      reset_rtl = false;
      tag_uop(q.back());
      hand_one(q.back());
      handed = q.size();
      if(q.back().tag != tag) {
	h3_fail("its tag is not the model's");
      }
      return;
    }
    if(kind == 19) {
      /* N8i: the RTL's split of the routine word at pc (MA) */
      if(not in_mc or pc != mpc or not running or not seqq.empty() or mc_arm or handed != q.size() or hand_open or
	 not mis_mode) {
	h3_fail("the model's decode is not at that MA routine word");
      }
      const size_t q0 = q.size();
      follow = true;
      const bool took = decode_mc();
      follow = false;
      while(not seqq.empty()) {
	q.push_back(seqq.front());
	seqq.pop_front();
      }
      if(not took or q.size() == q0) {
	h3_fail("the model's decode did not split that routine word");
      }
      khand = kfile();   /* (the known values clear: fe.sv) */
      for(size_t k = q0; k < q.size(); k++) {
	q[k].no_kf = true;
	q[k].frec = (q[k].frec < 0) ? mc_frec : q[k].frec;
	tag_uop(q[k]);
	hand_one(q[k]);
      }
      handed = q.size();
      if(q[q0].tag != tag) {
	h3_fail("its tag is not the model's");
      }
      return;
    }
    if(kind == 17) {
      /* N8h: the RTL's SSW patch ahead of the gexit at pc */
      if(not in_mc or pc != mpc or not running or not seqq.empty() or mc_arm or handed != q.size() or hand_open or
	 not exit_patch() or recs.back().fix_out) {
	h3_fail("the model's decode is not at that patch");
      }
      const size_t q0 = q.size();
      follow = true;
      const bool took = decode_mc();
      follow = false;
      if(not took or q.size() != q0 + 4 or not recs.back().fix_out) {
	h3_fail("the model's decode did not patch the SSW there");
      }
      for(size_t k = q0; k < q.size(); k++) {
	q[k].frec = (q[k].frec < 0) ? mc_frec : q[k].frec;
	tag_uop(q[k]);
	hand_one(q[k]);
      }
      handed = q.size();
      if(q[q0].tag != tag) {
	h3_fail("its tag is not the model's");
      }
      return;
    }
    if(kind == 15) {
      /* N8f: the RTL's stop at a routine's brk */
      if(not in_mc or pc != mpc or not running or not seqq.empty() or mc_arm or handed != q.size() or hand_open) {
	h3_fail("the model's decode is not at that routine pc");
      }
      const size_t q0 = q.size();
      follow = true;
      const bool took = decode_mc();
      follow = false;
      if(not took or not stopped or q.size() != q0 + 1) {
	h3_fail("the model's decode did not stop at that brk");
      }
      q[q0].frec = (q[q0].frec < 0) ? mc_frec : q[q0].frec;
      tag_uop(q[q0]);
      hand_one(q[q0]);
      handed = q.size();
      if(q[q0].tag != tag) {
	h3_fail("its tag is not the model's");
      }
      return;
    }
    if(kind == 3 or kind == 4) {
      /* E3: the RTL's plain routine words at pc (1 or 2: kind 3 / 4) */
      if(not in_mc or pc != mpc or not running or not seqq.empty() or mc_arm) {
	h3_fail("the model's decode is not at that routine pc");
      }
      if(handed != q.size() or hand_open) {
	h3_fail("entries the model has not handed are ahead of its words");
      }
      const size_t q0 = q.size();
      const int bpu0 = bpu_next;
      mbp_drain(bp_tick + 1);   /* (the tables the RTL's lookup this cycle saw) */
      follow = true;
      uint32_t wp = 0;
      int nctl = 0;
      for(int k = 0; k < kind - 2; k++) {
	const size_t qk = q.size();
	uint32_t w = 0;
	const bool gf = mc_read(mpc, w) and k == 0 and gf_rtl(mpc, w);
	const bool ok = mc_read(mpc, w) and (gf or m2_ok(w, (k > 0) ? &wp : nullptr)) and (k == 0 or mc_plain(wp));
	const int c = ok ? (mc_plain(w) ? MCC_NONE : gf ? MCC_JAL : mc_ctl(w)) : MCC_NONE;
	if(not ok or not decode_mc() or q.size() != qk + (gf ? 4 : 1)) {
	  follow = false;
	  h3_fail("the model's decode did not take a routine word the RTL takes there");
	}
	if(c == MCC_BX) {
	  ++g_stats.m3_bx_rtl[kview().known(uisa::decode(w).rs1) ? 1 : 0];
	}
	if(c != MCC_NONE) {
	  ++g_stats.m2_ctl[c];
	  ++nctl;
	}
	wp = w;
      }
      follow = false;
      if(br != (nctl != 0) or br != (bpu_next != bpu0) or (br and bpu_rtl != bpu0)) {
	h3_fail("its control word's bpu index is not the model's");
      }
      for(size_t k = q0; k < q.size(); k++) {
	q[k].frec = (q[k].frec < 0) ? mc_frec : q[k].frec;
	tag_uop(q[k]);
	hand_one(q[k]);
      }
      handed = q.size();
      if((in_mc ? mpc : 0xffffffffu) != next) {
	h3_fail("its next routine pc is not the model's (a control word's prediction)");
      }
      if(q[q0].tag != tag) {
	h3_fail("its tag is not the model's");
      }
      g_stats.e3_words += static_cast<uint64_t>(kind - 2);
      e3_took = true;
      return;
    }
    if(pc != dpc or not running or in_mc or not seqq.empty()) {
      h3_fail("the model's decode is not at that pc in the 68k stream");
    }
    if(handed != q.size() or hand_open) {
      h3_fail("entries the model has not handed are ahead of it");
    }
    const size_t q0 = q.size();
    const int bpu0 = bpu_next;
    std::deque<fblock> keep = blocks;
    const hist_t keep_spec = spec;
    blocks = blocks_prev;
    spec = spec_prev;
    dec_frec = blocks.empty() ? -1 : blocks.front().frec;
    follow = true;
    const bool took = decode_one();
    follow = false;
    blocks = keep;
    spec = keep_spec;
    if(kind == 1 and (not took or not gd_now.v or not gd_now.pla or q.size() == q0)) {
      h3_fail("the model's decode did not take it as a PLA record");
    }
    /* N7b: the RTL's uncached re-run routine: its 5 entry uops */
    if(kind == 9 and (not took or not in_mc or q.size() != q0 + MC_ENTRY_UOPS)) {
      h3_fail("the model's decode did not enter the uncached routine");
    }
    /* N8l: the RTL's double-fault stop */
    if(kind == 20 and (not took or not stopped or q.size() != q0 + 1)) {
      h3_fail("the model's decode did not stop at that double fault");
    }
    /* N8f: the RTL's stop, its fetch fault */
    if(kind == 13 and (not took or not stopped or q.size() != q0 + 1)) {
      fprintf(stderr, "fe68k: N8f follow at %08x: took %d stopped %d uops %zu run %zu opword %04x bytes_wait %d own %x out %d\n",
	      pc, took, stopped, q.size() - q0, run.size(), run.size() >= 2 ? run16(0) : 0, bytes_wait, h2_own(),
	      run.size() >= 2 ? rtl_out(run16(0)) : -1);
      h3_fail("the model's decode did not stop there");
    }
    if(kind == 14 and (not took or not ifault_out or q.size() != q0 + 1)) {
      h3_fail("the model's decode did not raise that fetch fault");
    }
    /* N8c: the RTL's assists: the zero-divide's routine entry, the access fault's exception */
    if(kind == 11 and (not took or not in_mc or q.size() != q0 + MC_ENTRY_UOPS or assist)) {
      h3_fail("the model's decode did not enter the zero-divide assist's routine");
    }
    if(kind == 12 and (not took or not in_mc or recs.empty() or not recs.back().exc or q.size() != q0 + EXC_ENTRY_UOPS)) {
      h3_fail("the model's decode did not enter the access-fault assist's exception");
    }
    /* N8b: the RTL's interrupt entry: the 3 entry uops, the routine */
    if(kind == 10 and (not took or not in_mc or recs.empty() or recs.back().irq == 0 or q.size() != q0 + 3)) {
      h3_fail("the model's decode did not take that interrupt");
    }
    /* N7a: the RTL's decode-time exception: the 4 entry uops, the routine */
    if(kind == 8 and (not took or not in_mc or recs.empty() or not recs.back().exc or q.size() != q0 + EXC_ENTRY_UOPS)) {
      fprintf(stderr, "fe68k: N7a follow at %08x: took %d in_mc %d recs %zu exc %d uops %zu bytes_wait %d leave %d qroom %d own %x dpc %08x run %zu\n",
	      pc, took, in_mc, recs.size(), recs.empty() ? 0 : recs.back().exc, q.size() - q0, bytes_wait, leave_now,
	      qroom_now, h2_own(), dpc, run.size());
      h3_fail("the model's decode did not raise that exception");
    }
    /* N8i: the long-flow engine's flow: the whole of it is the RTL's to hand */
    if(kind == 18) {
      if(not took or q.size() + seqq.size() == q0) {
	h3_fail("the model's decode did not take that flow for the long-flow engine");
      }
      while(not seqq.empty()) {
	q.push_back(seqq.front());
	seqq.pop_front();
      }
      /* (the known values clear, and the flow's uops leave them: fe.sv) */
      khand = kfile();
      for(size_t k = q0; k < q.size(); k++) {
	q[k].no_kf = true;
      }
    }
    /* N5g: the RTL's MOVEM: the whole flow is the RTL's to hand (into q as handed) */
    if(kind == 7) {
      if(not took or not gd_now.v or gd_now.route != PDR_LONG or q.size() + seqq.size() == q0) {
	h3_fail("the model's decode did not take it as a MOVEM");
      }
      while(not seqq.empty()) {
	q.push_back(seqq.front());
	seqq.pop_front();
      }
      for(size_t k = q0; k < q.size(); k++) {
	q[k].no_kf = true;   /* (its uops leave the known values as they are: fe.sv) */
      }
    }
    /* N5: the RTL's slow take: a flow the model lowers to one piece */
    if(kind == 6 and (not took or not gd_now.v or gd_now.pla or not slow_now or q.size() == q0 or q.size() > q0 + 8)) {
      h3_fail("the model's decode did not lower it to one piece (N5)");
    }
    /* E1: a millicode entry: its 5 entry uops, and decode in the routine */
    if(kind == 2 and (not took or not gd_now.v or gd_now.route != PDR_MC or not in_mc or
		      q.size() != q0 + MC_ENTRY_UOPS)) {
      h3_fail("the model's decode did not enter its routine");
    }
    for(size_t k = q0; k < q.size(); k++) {
      q[k].frec = (q[k].frec < 0) ? dec_frec : q[k].frec;
      tag_uop(q[k]);
      hand_one(q[k]);
    }
    handed = q.size();
    irq_hold = false;
    /* (E1: the routine's uops carry the entered instruction's record, as
     * the tick's decode loop sets it) */
    if(kind == 2 or kind == 8 or kind == 9 or kind == 10 or kind == 11 or kind == 12) {
      mc_frec = dec_frec;
    }
    if(dpc != next) {
      fprintf(stderr, "fe68k: H3 next pc: the RTL's %08x, the model's dpc %08x\n", next, dpc);
      h3_fail("its next pc is not the model's");
    }
    if(br != (bpu_next != bpu0) or (br and bpu_rtl != bpu0)) {
      h3_fail("its bpu index is not the model's");
    }
    if(q[q0].tag != tag) {
      h3_fail("its tag is not the model's");
    }
    /* the general decoder's and the verify stage's checks this cycle
     * (fe68k_gd_rsp) are against this decode; the decode pc's (fe68k_dp)
     * against its next pc */
    gd_sent[0] = gd_now;
    gd_now = gd_rec();
    gd_pc = dpc;
    ++g_stats.h3_takes;
    g_stats.e1_entries += (kind == 2) ? 1 : 0;
  }

  /* ---- millicode (S4) ----
   * A millicode instruction goes out as its entry sequence, an ICQ flow of
   * MC_ENTRY_UOPS uops at the instruction's pc (Machine::run_millicode's
   * convention, fe68k_mc.hh): x1 = opword, x2 / x3 = the 8 bytes after the
   * opword, x4 = pc + ilen, gpc = pc.  Then decode reads the routine from the
   * ROM, a word at a time, until its gexit; the 68k stream resumes at gexit's
   * predicted target, the fall-through (fetch has gone on there meanwhile).
   * Each millicode uop is its own ICQ instruction (eoi), mc set; gexit
   * carries insn_end. */
  bool enter_mc(uint16_t opword, const uisa_model::Flow &f, uint32_t ilen) {
    const uint32_t rlen = static_cast<uint32_t>(run.size());
    /* x2 / x3 need the 8 bytes after the opword, which may run past a short
     * instruction: bytes past a predicted-taken end are not this path's, so
     * that prediction is dropped (a correct-path result must not depend on a
     * prediction) */
    /* (W6: a run that ends at a faulted page: the instruction fits (decode
     * checked), the bytes past the page are the next instruction's, which
     * q800sim never fetches: zeros) */
    if(rlen < 10 and not run_fault_end) {
      if(not run_taken_end) {
	bytes_wait = true;
	return false;
      }
      /* N8g: the RTL drops that prediction (fe.sv w_drop) */
      if(not follow and not n8g_off() and n2d_free()) {
	bytes_wait = true;
	return false;
      }
      const size_t bi = run_blocks - 1;
      const uint32_t e = blocks[bi].end;
      ++g_stats.bogus;
      if(trace) {
	fprintf(stderr, "[fe68k] %08x: millicode entry needs the bytes past a predicted-taken end %08x\n", dpc, e);
      }
      resteer(bi, e, false, 0, false, 0);
      return false;
    }
    if(q.size() + MC_ENTRY_UOPS > UOPQ_MAX and not follow) {
      return false;
    }
    const uint32_t npc = dpc + ilen;
    const auto w16 = [&](uint32_t off) { return (off + 2 <= rlen) ? static_cast<uint32_t>(run16(off)) : 0u; };
    const uint32_t vals[MC_ENTRY_UOPS] = {opword, (w16(2) << 16) | w16(4), (w16(6) << 16) | w16(8), npc, dpc};
    const uint8_t regs[MC_ENTRY_UOPS] = {1, 2, 3, 4, MC_GPC};
    for(int k = 0; k < MC_ENTRY_UOPS; k++) {
      q.push_back(fuop{uisa::UISA_ADDI, regs[k], 0, 0, vals[k], dpc, npc, k + 1 == MC_ENTRY_UOPS, false, npc, 0,
		       false});
      q.back().mc_head = (k == 0);
    }
    mc_start();
    mc_rec r;
    r.pc = dpc;
    r.npc = npc;
    r.entry = f.mc_entry;
    r.rte = (static_cast<uint32_t>(f.mc_entry) == MC_SYM_rte);
    r.rid = next_rid++;
    recs.push_back(r);
    in_mc = true;
    mpc = MC_BASE + static_cast<uint32_t>(f.mc_entry);
    if(trace) {
      fprintf(stderr, "[fe68k] %08x %04x ilen %u: millicode entry %04x\n", dpc, opword, ilen, mpc);
    }
    g_stats.fuops += MC_ENTRY_UOPS;
    ++g_stats.insns;
    ++g_stats.mc_insns;
    /* the blocks decode is done with, as after any non-branch */
    pop_done(npc);
    dpc = npc;
    if(not follow) {
      dpc_mark(DPE_MC_ENTRY);
    }
    if(recs.back().rte) {
      /* S6: RTE returns to the pc the newest exception stacked (the ERS) */
      steer_exit(recs.back(), ers_spec.pop());
    }
    mark_npc();
    return true;
  }

  /* S6: gfault k / gfaultr rs at mpc, the routine raising an exception: the
   * uisa `exception` entry, lowered at decode to one ICQ instruction at mpc
   * (mc; the entry registers, then a direct jump):
   *     addi x1, x0, k   (gfaultr: add x1, rs, x0)   the vector
   *     add  x2, gpc, x0                            the pc to stack (gpc as
   *                                                 the routine left it)
   *     addi x3, x0, <the instruction's pc>         the format 2 address
   *     jal  x0, <exception> - mpc
   * and decode goes on in the exception routine, for the same 68k
   * instruction (its record): the routine's gexit ends it, at the handler.
   * The entry wants an empty millicode return stack (uisa: "the call stack
   * is empty on entry"); the core's is renamed registers that only call /
   * ret move, so a gfault reached inside a call (mc_scope's fault_depth: only
   * MOVEC's unknown-control-register path, ctl_read's `illegal`) stays a
   * stop.  A restart at mpc (an xflush replacing this ICQ instruction)
   * decodes the word again: the same lowering. */
  bool lower_gfault(const uisa::dec_t &d) {
    using namespace uisa;
    mc_rec &r = recs.back();
    const mc_scope_t &sc = mc_scope(r.entry);
    const auto it = sc.fault_depth.find(mpc);
    if(it == sc.fault_depth.end() or it->second != std::set<int>{0}) {
      deliver_mc_stop(std::string("millicode raises an exception (") + OPS[d.op].mnem +
		      (d.op == UISA_GFAULT ? " " + std::to_string(d.imm) : std::string()) +
		      ") inside a call: the return stack is not empty");
      return true;
    }
    if(q.size() + 4 > UOPQ_MAX) {
      return false;
    }
    const uint32_t npc = mpc + 4, exc = MC_BASE + static_cast<uint32_t>(MC_EP_EXCEPTION);
    int vec = -1;
    if(d.op == UISA_GFAULT) {
      vec = static_cast<int>(d.imm & 0xff);
    }
    const kfile kv = kview();
    if(d.op != UISA_GFAULT and kv.known(d.rs1)) {
      vec = static_cast<int>(kv.x[d.rs1] & 0xff);
    }
    fuop us[4] = {
      (d.op == UISA_GFAULT) ? fuop{UISA_ADDI, 1, 0, 0, d.imm & 0xff, mpc, npc, false, false, npc, 0, false}
			    : fuop{UISA_ADD, 1, d.rs1, 0, 0, mpc, npc, false, false, npc, 0, false},
      fuop{UISA_ADD, 2, MC_GPC, 0, 0, mpc, npc, false, false, npc, 0, false},
      fuop{UISA_ADDI, 3, 0, 0, r.pc, mpc, npc, false, false, npc, 0, false},
      fuop{UISA_JAL, 0, 0, 0, exc - mpc, mpc, npc, true, true, exc, 0, false}};
    us[0].set_vec = true;   /* (N7a: the record's vector, for the RTL's record queue) */
    us[0].rec_vec = static_cast<int16_t>(vec);
    us[0].set_npc = true;   /* (N7d: and its npc after the steer, below) */
    bpu_e be;
    be.mc = true;
    be.pc = mpc;
    be.npc = npc;
    be.cls = BC_UNCOND;
    us[3].bpu = static_cast<uint8_t>(alloc_bpu(be));
    us[3].alloc = true;
    for(fuop &u : us) {
      u.mc = true;
      q.push_back(u);
    }
    if(trace) {
      fprintf(stderr, "[fe68k]   mc %04x %s %d: exception entry (vector %d) for %08x\n", mpc, OPS[d.op].mnem,
	      (d.op == UISA_GFAULT) ? static_cast<int>(d.imm) : static_cast<int>(d.rs1), vec, r.pc);
    }
    /* (the known values: the lowered uops' own, as handed) */
    r.ret_known = kv.known(MC_GPC);
    r.ret_pc = kv.x[MC_GPC];
    r.vec = vec;
    r.exc = true;
    mbp_nword = 2;
    mpc = exc;
    mc_taken();
    g_stats.fuops += 4;
    g_stats.mc_uops += 4;
    ++g_stats.exc_gfault;
    steer_exit(r, handler_pred(vec, r.npc));
    q[q.size() - 4].rec_npc = r.npc;   /* (N7d) */
    q[q.size() - 4].rec_exc = true;    /* (N7e) */
    q[q.size() - 4].rec_ers = r.ret_known ? r.ret_pc : 0;
    q[q.size() - 4].rec_retk = r.ret_known;
    q[q.size() - 4].rid = r.rid;       /* (N7g) */
    return true;
  }


  /* one millicode word at mpc */
  bool decode_mc() {
    using namespace uisa;
    if(mc_arm) {
      return false;   /* the switch latency (mc_tick) */
    }
    if(q.size() + 1 > UOPQ_MAX and not follow) {
      return false;
    }
    uint32_t w;
    if(not mc_read(mpc, w)) {
      deliver_mc_stop("millicode pc outside the ROM");
      return true;
    }
    /* E2: the word is the RTL ROM's read when it read this pc (checked
     * against the image); else the model's own read */
    if(e2_v and (mpc == e2_a or mpc == e2_a + 4)) {
      const uint32_t rw = e2_w[(mpc - e2_a) / 4];
      if(rw != w) {
	std::cerr << "fe68k: E2: the RTL millicode ROM's word at " << std::hex << mpc << " is " << rw << ", the image's "
		  << w << std::dec << "\n";
	abort();
      }
      w = rw;
      ++g_stats.e2_rtl;
    }
    else {
      ++g_stats.e2_model;
    }
    /* E3: a plain word is the RTL's (fe.sv w_e3_n, next cycle, at the
     * pc this tick leaves): leave it.  (Always safe: the RTL takes only at
     * the mpc the tick leaves, past anything decoded here) */
    /* (only with room in the raw queue: with none, decode runs ahead into
     * q, as before -- past the routine's branches and their switch
     * latency -- which a word left to the RTL would hold up) */
    /* (and only when the next word is plain too: the RTL then takes both;
     * a plain word before a control word stays the model's, which decodes
     * the pair in one tick, as the RTL's one word and the model's control
     * word a cycle later would not) */
    /* (M2: and the RTL's control words: one it predicts is left as a plain
     * word is, and a plain word is left before one) */
    /* N2a (FE68K.md "Milestone 4"): every word the RTL takes is the RTL's
     * -- the model leaves it whatever its own state (the RTL waits for the
     * hand-over, room and a fresh lookup), except in an MA re-run, whose
     * words the model splits */
    static const bool n2a_off = getenv("FE68K_N2A_OFF") != nullptr;   /* (measurement: M3's rule) */
    uint32_t w_next = 0;
    const bool rtl_word = (uisa::decode(w).op == uisa::UISA_BRK and not n8f_off()) or mc_plain(w) or (getenv("FE68K_NO_M2") == nullptr and mc_ctl(w) != MCC_NONE and
					  (not(mc_ctl(w) == MCC_EXIT and exit_patch()) or not n8h_off())) or gf_rtl(mpc, w);
    if(not follow and
       (n2a_off ? (own_mc_now == 0 and seq_free > 0 and m2_ok(w) and
		   (not mc_plain(w) or (mc_read(mpc + 4, w_next) and m2_ok(w_next, &w))))
		: ((own_mc_now & 8) == 0 and rtl_word))) {
      leave_now = true;
      leave_e3 = true;
      ++g_stats.e3_leaves;
      e3_leave_run = (mpc == e3_leave_pc) ? e3_leave_run + ((h2_last_terms >> 17) & 1) : ((h2_last_terms >> 17) & 1);
      e3_leave_pc = mpc;
      if(e3_leave_run > 64) {
	std::cerr << "fe68k: E3: decode left the plain routine word at " << std::hex << mpc << std::dec
		  << " to the RTL for 64 ticks it could take it, which it has not\n";
	abort();
      }
      return false;
    }
    const dec_t d = decode(w);
    const opinfo &o = OPS[d.op];
    std::string bad;
    /* N8: the routine words the model decodes itself, by why */
    if(not follow) {
      const char *why = (own_mc_now & 8) ? "MA" : (d.op == UISA_BRK) ? "brk" :
			(mc_ctl(w) == MCC_EXIT and exit_patch()) ? "exit_patch" :
			(d.op == UISA_GFAULT or d.op == UISA_GFAULTR) ? "gfault" : OPS[d.op].mnem;
      ++g_stats.mc_left[why];
    }
    if(d.op == UISA_GFAULT or d.op == UISA_GFAULTR) {
      return lower_gfault(d);
    }
    if(d.op == UISA_BRK) {
      /* FP1: the FPU routine's (millicode/fpd.c BRK_FP_*) */
      static const char *const fp_why[5] = {
	"a transcendental or FMOD / FREM (FP2)", "packed decimal", "an FMOVEM.X load of an extended value that is "
	"not exactly a double (the FP registers hold doubles)", "a full-format index extension word",
	"a form q800sim answers with an exception after changing state"};
      const std::string what = (d.imm >= 30 and d.imm <= 34) ? std::string("the FPU: ") + fp_why[d.imm - 30]
							     : std::string("a form the routine does not handle");
      deliver_mc_stop("millicode brk " + std::to_string(d.imm) + ": " + what);
      return true;
    }
    if(not rtl_accepts(d, &bad) or d.op == UISA_JALR) {
      deliver_mc_stop("millicode word not in the core: " + (bad.empty() ? std::string(o.mnem) : bad));
      return true;
    }
    if(d.op == UISA_GEXIT and not recs.empty() and recs.back().fix_ssw and not recs.back().fix_out) {
      /* W5: the bitfield SIZE patch of the format 7 frame the routine just
       * stored (its SSW at 12(a7)): ld.16u.gd / andi / ori / st.16.gd x5,
       * each its own ICQ instruction at the gexit's pc (millicode words,
       * not serializing); x5 is dead at the gexit.  The load and store are
       * made from the routine's own words (rte's first load, exc_frame's
       * first store), so the operand fields are the ROM's */
      if(q.size() + 4 > UOPQ_MAX) {
	return false;
      }
      uint32_t lw = 0, sw = 0;
      (void)mc_read(MC_BASE + MC_SYM_rte_frame, lw);      /* ld.16u.gd x10, 0(a7) */
      (void)mc_read(MC_BASE + MC_SYM_exc_frame, sw);      /* st.16.gd x10, 0(a7) */
      dec_t ld = decode(lw), st = decode(sw);
      if(ld.op != UISA_LD_16U_GD or st.op != UISA_ST_16_GD or ld.rd != 10) {
	std::cerr << "fe68k: the SSW patch's template words moved in the ROM\n";
	abort();
      }
      const uint8_t a7 = ld.rs1;
      const bool st_rs2 = (st.rs2 == 10);
      /* (N8h: one ICQ instruction, a read-modify-write: the RTL hands it as
       * one entry; FE68K_NO_N8H: four) */
      const bool one = not n8h_off();
      fuop f[4] = {fuop{UISA_LD_16U_GD, 5, a7, 0, 12, mpc, mpc, not one, false, mpc, 0, false},
		   fuop{UISA_ANDI, 5, 5, 0, 0xfffff79f, mpc, mpc, not one, false, mpc, 0, false},
		   fuop{UISA_ORI, 5, 5, 0, 0x20, mpc, mpc, not one, false, mpc, 0, false},
		   fuop{UISA_ST_16_GD, static_cast<uint8_t>(st_rs2 ? st.rd : 5), a7,
			static_cast<uint8_t>(st_rs2 ? 5 : st.rs2), 12, mpc, mpc, true, false, mpc, 0, false}};
      for(fuop &x : f) {
	x.mc = true;
	q.push_back(x);
      }
      recs.back().fix_out = true;
      mbp_nword = 2;
      if(trace) {
	fprintf(stderr, "[fe68k]   mc %04x: the SSW patch (SIZE byte) for %08x, vector %d\n", mpc, recs.back().pc,
		recs.back().vec);
      }
      g_stats.fuops += 4;
      g_stats.mc_uops += 4;
      return true;
    }
    const uint32_t npc = mpc + 4;
    /* MA: the re-run of a misaligned access: a word's access split into byte
     * pieces (fe68k_scope.hh split_mis), as one or two ICQ instructions at
     * the word's pc through the sequencer queue.  A restart inside it is at
     * the word's pc, so it runs again whole */
    const bool mfirst = mis_first;
    mis_first = false;
    if(mis_mode and mis_locked(d.op) and mfirst) {
      ++g_stats.mis_stops;
      deliver_mc_stop("a misaligned locked access (CAS / CAS2: the core does not split one)");
      return true;
    }
    if(mis_mode and mis_splittable(d.op)) {
      lowered L;
      L.u.push_back(low_uop{static_cast<uint16_t>(d.op), d.rd, d.rs1, d.rs2, d.imm});
      int np = 0;
      const std::string mw = split_mis(L, &np, false);
      if(not mw.empty()) {
	++g_stats.mis_stops;
	deliver_mc_stop(mw);
	return true;
      }
      if(g_mc_crack) {
	L.ends.clear();
	for(size_t k = 0; k < L.u.size(); k++) {
	  if(k % 4 == 3 or k + 1 == L.u.size()) {
	    L.ends.push_back(k);
	  }
	}
      }
      size_t chunk = 0;
      for(size_t k = 0; k < L.u.size(); k++) {
	const low_uop &p = L.u[k];
	const bool eoi = (k == L.ends[chunk]);
	fuop x{p.op, p.rd, p.rs1, p.rs2, p.imm, mpc, npc, eoi, false, npc, 0, false};
	x.mc = true;
	x.mis = p.mis;
	seqq.push_back(x);
	chunk += eoi ? 1 : 0;
      }
      if(trace) {
	fprintf(stderr, "[fe68k]   mc %04x %08x %s r%d,r%d,r%d,%08x split into %zu uops, %zu ICQ instructions\n", mpc, w,
		o.mnem, d.rd, d.rs1, d.rs2, d.imm, L.u.size(), L.ends.size());
      }
      g_stats.fuops += L.u.size();
      g_stats.mc_uops += L.u.size();
      ++g_stats.mis_mc_words;
      g_stats.mis_pieces += static_cast<uint64_t>(np);
      /* the faulting word only: the routine's later accesses go whole (a
       * device register keeps its access size), and one that is misaligned
       * too takes its own re-run */
      ++g_stats.mis_insns;
      mis_mode = false;
      mbp_nword = 2;
      mpc = npc;
      drain_seq();
      return true;
    }
    fuop u{static_cast<uint16_t>(d.op), d.rd, d.rs1, d.rs2, d.imm, mpc, npc, true, false, npc, 0, false};
    u.mc = true;
    bpu_e be;
    be.mc = true;
    be.pc = mpc;
    be.npc = npc;
    be.cls = BC_NONE;
    bool pred = false;
    uint32_t ptgt = npc;
    if(d.op == UISA_GEXIT) {
      /* the indirect jump to gpc (decision 4), predicted to the
       * instruction's fall-through (S6: an exception's or interrupt's
       * handler, from the vector-target cache; RTE's return, from the ERS:
       * the record's npc, where fetch went at its entry) */
      mc_rec &r = recs.back();
      u.op = UISA_GJR;
      u.rd = 0;
      u.rs1 = MC_GPC;
      u.rs2 = 0;
      u.imm = 0;
      u.end = true;
      u.irq = static_cast<uint8_t>(r.irq);
      /* B5: the core waits after it (STOPPED): the routine's own exit (the
       * common `exit`), not the gexit of an exception it raised (the
       * privilege violation's, exception.s), which runs in the same record */
      u.stop = r.stop and mpc == MC_SYM_exit + 4;
      be.cls = BC_EXIT;
      be.vec = r.vec;
      be.ras_push = r.ras_push;
      be.irq = r.irq;
      if(r.exc) {
	/* the exception stacked a pc: RTE will return there */
	be.ers = 1;
	be.ers_val = r.ret_known ? r.ret_pc : 0;
	ers_spec.push(be.ers_val);
      }
      else if(r.rte) {
	be.ers = -1;   /* (popped at RTE's entry) */
      }
      pred = true;
      ptgt = r.npc;
    }
    else if(d.op == UISA_JAL) {
      be.cls = BC_UNCOND;
      pred = true;
      ptgt = mpc + d.imm;
    }
    else if(d.op == UISA_CALL) {
      be.cls = BC_CALL;
      pred = true;
      ptgt = mpc + d.imm;
      mspec.push(npc);
    }
    else if(d.op == UISA_RET) {
      be.cls = BC_RET;
      pred = true;
      ptgt = mspec.pop();
    }
    else if(d.op == UISA_BX and kview().known(d.rs1)) {
      ++g_stats.m3_bx_known;
      /* a jump table on an entry register the routine has not written (the
       * dispatch on the opword, x1): decode knows the target (exec.sv
       * w_bx_target) */
      be.cls = BC_IND;
      const uint32_t sh = d.imm & 31, wid = (d.imm >> 5) & 31;
      const uint32_t mask = (wid == 0) ? 0xffffffffu : ~(0xffffffffu << wid);
      ptgt = npc + (((kview().x[d.rs1] >> sh) & mask) << 2);
      pred = (ptgt != npc);
    }
    else if(d.op == UISA_BX) {
      ++g_stats.m3_bx_unknown;
      /* a jump table: the BTB's last target for this word (mc), else the
       * table's first entry (npc) */
      be.cls = BC_IND;
      for(btb_e &e : btb_mc[btb_set(npc)]) {
	if(e.v and e.mc and e.end == npc) {
	  ptgt = e.target;
	  pred = (ptgt != npc);
	  be.btb = true;
	  /* (M1: the RTL's lookup touches the way, mbp_check) */
	}
      }
    }
    else if(o.cti == CTI_BRANCH) {
      be.cls = BC_COND;
      be.pht = 0;
      be.ghr = mspec.ghr;
      be.shifted = true;
      pred = g_mdirp.predict(npc, true, mspec.ghr);
      ptgt = pred ? mpc + d.imm : npc;
      mspec.shift(pred);
    }
    /* M1: the RTL millicode predictor's answer for a conditional or a jump
     * table on the BTB, when this is the tick's first word, or its second
     * behind a plain one (the words the RTL will take), in the line it
     * looked up; compared when its lookup was on this word's line and
     * history (the model's at this decode: an RTL take followed this tick
     * may have moved it past the lookup's) */
    if((be.cls == BC_COND or (be.cls == BC_IND and not kview().known(d.rs1))) and mlk_here and
       (mbp_nword == 0 or (mbp_nword == 1 and mbp_first_plain)) and ((npc - 1) & ~15u) == mlk_line) {
      ++g_stats.mbp_words;
      if(mlk_ghr == (be.cls == BC_COND ? be.ghr : mspec.ghr)) {
	uint32_t rt = npc;
	const bool rp = mbp_answer(npc, be.cls == BC_COND, rt);
	if(rp != pred or (be.cls == BC_IND and rt != ptgt)) {
	  fprintf(stderr, "fe68k: M1: the RTL predicts the millicode %s at %08x %d -> %08x, the model %d -> %08x\n",
		  BC_NAMES[be.cls], mpc, rp ? 1 : 0, rt, pred ? 1 : 0, ptgt);
	  abort();
	}
	++g_stats.mbp_ok;
      }
      else {
	++g_stats.mbp_stale;
      }
    }
    mbp_first_plain = (mbp_nword == 0) and be.cls == BC_NONE;
    ++mbp_nword;
    if(be.cls != BC_NONE) {
      u.bpu = static_cast<uint8_t>(alloc_bpu(be));
      u.alloc = true;
    }
    u.pred = pred;
    u.ptgt = pred ? ptgt : npc;
    q.push_back(u);
    if(trace) {
      fprintf(stderr, "[fe68k]   mc %04x %08x %s r%d,r%d,r%d,%08x", mpc, w, o.mnem, d.rd, d.rs1, d.rs2, d.imm);
      if(be.cls != BC_NONE) {
	fprintf(stderr, " [%s pred %d -> %08x bpu %d]", BC_NAMES[be.cls], pred, u.ptgt, u.bpu);
      }
      fprintf(stderr, "%s\n", follow ? " (the RTL's)" : "");
    }
    ++g_stats.fuops;
    ++g_stats.mc_uops;
    if(d.op == UISA_GEXIT) {
      in_mc = false;   /* the 68k stream resumes at dpc, the predicted target */
      if(mis_mode) {
	++g_stats.mis_insns;
	mis_mode = false;
      }
    }
    else {
      mpc = pred ? ptgt : npc;
      if(pred and ptgt != npc) {
	mc_taken();
      }
    }
    return true;
  }

  void f4_rh_set(int op, bool took, uint32_t v) {
    if(f4_rh) {
      std::cerr << "fe68k: two retired-history ops in a tick\n";
      abort();
    }
    f4_rh = true;
    f4_rh_op = op;
    f4_rh_took = took;
    f4_rh_val = v;
  }
  /* ---- training, from the core's retire-time branch report ---- */
  void retire_branch(uint32_t pc, uint32_t target, bool took, bool fault, int idx) {
    bpu_e &e = bpu[idx & (BPU_TBL - 1)];
    if(not e.v or e.pc != pc) {
      std::cerr << "fe68k: a branch retired at pc " << std::hex << pc << " with bpu index " << std::dec << idx
		<< ", which the front end gave " << (e.v ? "pc " : "nothing ") << std::hex << (e.v ? e.pc : 0)
		<< std::dec << "\n";
      abort();
    }
    if(e.mc) {
      ++g_stats.mc_br[e.cls];
      g_stats.mc_br_mis[e.cls] += fault ? 1 : 0;
    }
    else {
      ++g_stats.br[e.cls];
      g_stats.br_mis[e.cls] += fault ? 1 : 0;
      g_stats.br_fetch_pred[e.cls] += e.btb ? 1 : 0;
    }
    if(e.cls == BC_EXIT) {
      /* the millicode instruction has ended */
      if(recs.empty()) {
	std::cerr << "fe68k: a gexit retired at " << std::hex << pc << std::dec << " with no millicode instruction in flight\n";
	abort();
      }
      ++g_mc_ent_retired[recs.front().entry];
      recs.pop_front();
      /* W5: the first gexit to retire after an access-fault assist is its
       * exception routine's (every older instruction had retired) */
      if(assist and assist_acc) {
	assist = false;
      }
      /* S6: an exception's or interrupt's handler (the vector-target
       * cache), the exception return stack, and the interrupt acknowledge:
       * the interrupt is taken once its gexit retires */
      if(e.vec >= 0 and e.vec < 256) {
	if(trace) {
	  fprintf(stderr, "[fe68k] vtgt[%d] = %08x (gexit %08x bpu %d)\n", e.vec, target, pc, idx);
	}
	vtgt[e.vec] = target;
	vtgt_v[e.vec] = true;
      }
      if(e.ers > 0) {
	ers_ret.push(e.ers_val);
      }
      if(e.ras_push != 0) {
	ret.push(e.ras_push);
	f4_rh_set(2, false, e.ras_push);
      }
      else if(e.ers < 0) {
	ers_ret.pop();
      }
      if(e.irq > 0) {
	irq_ack = true;
	irq_ack_level = e.irq;
	++g_stats.irq_acks;
      }
    }
    /* the PHT */
    if(e.cls == BC_COND) {
      if(e.mc) {
	/* M1: through the RTL's training port (the shadow's at its latency) */
	mup_v = true;
	mup.cond = true;
	mup.ghr = (e.pht >= 0) ? e.ghr : mret.ghr;
      }
      else {
	up_v = true;
	up.cond = true;
	up.ghr = (e.pht >= 0) ? e.ghr : ret.ghr;
      }
    }
    /* the jump-returns: was this RTS's target the retired RAS's top?  (Only
     * when the top is one a call pushed: a return past an overflow says
     * nothing) */
    if(e.rts and not e.mc and ret.top_valid()) {
      g_jret.train(e.npc, target != ret.top());
    }
    /* the BTB: a taken branch's line (millicode: only the jump tables, which
     * decode cannot resolve; mc entries are tagged apart) */
    if(took and e.mc and e.cls == BC_IND) {
      mup_v = true;
      mup.btb = true;
      mup.target = target;
      mup.cls = e.cls;
    }
    else if(took and not e.mc) {
      up_v = true;
      up.btb = true;
      up.target = target;
      up.cls = e.cls;
    }
    /* the indirect-target predictor: the branch's target, whether the front
     * end predicted it (its history is the block's, as a conditional's) */
    if(e.ind and not e.mc) {
      const uint32_t actual = took ? target : e.npc;
      up_v = true;
      up.ind = true;
      up.mis = (e.ppred ? e.ptgt : e.npc) != actual;
      up.ghr = e.ith;
      up.target = actual;
    }
    /* R2: what trn68k.sv must make of it from the fetch record */
    trn_v = up_v;
    trn_chk = not e.mc and e.cls != BC_EXIT;
    trn = up;
    trn.took = took;
    trn.end = e.npc;
    if(mup_v) {
      mup.t = bp_tick;
      mup.took = took;
      mup.end = e.npc;
      mbp_q.push_back(mup);
    }
    /* F3c: the training port (bp68k.sv), and the shadow's copy */
    if(up_v) {
      up.t = bp_tick;
      up.took = took;
      up.end = e.npc;
      bp_q.push_back(up);
    }
    /* the retired history */
    hist_t &h = e.mc ? mret : ret;
    if(e.shifted) {
      h.shift(took);
      if(not e.mc) {
	f4_rh_set(1, took, 0);
      }
    }
    if(e.cls == BC_CALL) {
      h.push(e.npc);
      if(not e.mc) {
	f4_rh_set(2, false, e.npc);
      }
    }
    else if(e.cls == BC_RET) {
      h.pop();
      if(not e.mc) {
	f4_rh_set(3, false, 0);
      }
    }
    e.v = false;
  }

  /* ---- the I-cache invalidate port (S6: CPUSH / CINV of the I-cache) ----
   * inv_valid / inv_op (0 line, 1 page, 2 all) / inv_addr: the core's
   * request, a level held until it sees inv_ack (a pulse) */
  bool inv_ack = false;
  bool inv_busy = false;           /* the request now being worked on was taken */
  void inv_in(bool valid, int op, uint32_t addr) {
    inv_ack = false;
    if(not valid) {
      inv_busy = false;
      return;
    }
    if(inv_busy) {
      return;   /* acked: the core drops it next cycle */
    }
    l1i_invalidate(op, addr);
    inv_busy = true;
    inv_ack = true;
  }

  void tick(bool rst, int ack0, bool ack1, bool dq_clear, bool restart_valid, uint32_t restart_pc,
	    bool restart_mc, int exc_req, uint32_t exc_pc, uint32_t exc_upc, int irq_lvl, bool rsp_valid, uint32_t rsp_tag,
	    uint32_t rsp_addr, const uint32_t w[4],
	    bool br_valid, uint32_t br_pc, uint32_t br_target, bool br_took, bool br_fault, int br_idx) {
    restart_ack = false;
    irq_ack = false;
    /* (F4c: lk_here, the lookup fetch68k has out this cycle, is the view's) */
    up_v = false;
    up = bp_upd();
    mup_v = false;
    mup = bp_upd();
    mbp_nword = 0;
    mbp_first_plain = false;
    trn_v = false;
    trn_chk = false;
    /* FE68K_TRACE_FROM=N: the trace from the model's Nth tick (a long run's
     * failure, without its whole trace) */
    {
      static const uint64_t trace_from = [] { const char *s = getenv("FE68K_TRACE_FROM"); return s ? strtoull(s, nullptr, 0) : 0; }();
      static uint64_t ticks = 0;
      if(trace_from != 0 and ++ticks == trace_from) {
	trace = true;
	fprintf(stderr, "[fe68k] trace on at tick %llu\n", static_cast<unsigned long long>(ticks));
      }
    }
    if(rst) {
      const bool tr = trace;
      *this = model();
      qm.m = this;
      trace = tr;
      return;
    }
    /* F3c: the shadow's updates the RTL has applied, then its check of the
     * answer to last tick's lookup */
    ++bp_tick;
    while(not bp_q.empty() and bp_q.front().t + 3 <= bp_tick) {
      bp_apply(bp_q.front());
      bp_q.pop_front();
    }
    mbp_drain(bp_tick);
    if(lk_here) {
      bp_check();
    }
    if(mlk_here) {
      mbp_check();
    }
    /* S6: the back end trapped the 68k instruction at exc_pc (in m68k mode
     * only the PLA's trap: a guest divide's zero divisor) and restarts at it:
     * decode runs it through its routine (the assist, decode_one) */
    if(exc_req == 6) {
      /* U1: B0 re-runs the 68k instruction at exc_pc serialized: learn the
       * pc; U2: the re-run is its uncached routine if it has one */
      ++g_stats.unc_reruns;
      unc_train(exc_pc);
      unc_assist = true;
      unc_armed = false;
      unc_pc = exc_pc;
      if(trace) {
	fprintf(stderr, "[fe68k] uncached re-run at %08x\n", exc_pc);
      }
    }
    else if(exc_req == 4 or exc_req == 5) {
      mis_pending = true;
      mis_pc = exc_pc;
      mis_mc = (exc_req == 5);
      ++g_stats.mis_reruns;
      g_stats.mis_reruns_mc += mis_mc ? 1 : 0;
      if(trace) {
	fprintf(stderr, "[fe68k] misaligned access: re-run at %s %08x with its accesses split\n",
		mis_mc ? "millicode" : "68k", exc_pc);
      }
    }
    else if(exc_req) {
      assist = true;
      assist_pc = exc_pc;
      assist_armed = false;
      /* W5: 2 / 3: the access-fault assist (3: the faulting uop was
       * millicode at exc_upc; in the exception / interrupt code of
       * exception.s -- `exception` up to `trap` -- it is a double fault) */
      assist_acc = (exc_req >= 2);
      assist_double = (exc_req == 3) and exc_upc >= MC_BASE + MC_SYM_exception and exc_upc < MC_BASE + MC_SYM_trap;
      assist_mc = (exc_req == 3);
      assist_upc = exc_upc;
      if(trace) {
	fprintf(stderr, "[fe68k] trap at %08x: the next decode of it is the %s\n", exc_pc,
		assist_acc ? (assist_double ? "double fault stop" : "access-fault exception") : "millicode assist");
      }
    }
    irq_level = irq_lvl & 7;
    hand_n = 0;
    /* the field uops decode wrote into the core's queue this cycle (the
     * queue's head; ack0 counts them) */
    for(int i = 0; i < ack0; i++) {
      if(handed == 0) {
	std::cerr << "fe68k: decode wrote a uop never handed over\n";
	abort();
      }
      const fuop u = q.front();
      q.pop_front();
      --handed;
      g_stats.rewound_acked += u.rewound ? 1 : 0;
      if(u.eoi) {
	open.clear();
      }
      else {
	open.push_back(u);
      }
    }
    if(dq_clear and not open.empty()) {
      /* the cleared queue dropped the open instruction's first uops */
      while(not open.empty()) {
	q.push_front(open.back());
	q.front().rewound = true;
	open.pop_back();
	++handed;
      }
      ++g_stats.rewinds;
    }
    /* a retired branch (the core reports it with, or before, the restart a
     * mispredict makes), then the restart */
    if(br_valid) {
      if(trace) {
	fprintf(stderr, "[fe68k] retired branch %08x -> %08x took %d fault %d bpu %d\n", br_pc, br_target, br_took,
		br_fault, br_idx);
      }
      retire_branch(br_pc, br_target, br_took, br_fault, br_idx);
    }
    /* the core holds restart_valid until it sees the (registered) ack, and
     * for a cycle after: one restart, taken once.  A new restart cannot
     * follow without a gap (the ROB is empty after a restart) */
    const bool new_restart = restart_valid and not restart_held;
    restart_held = restart_valid and (restart_held or new_restart);
    if(new_restart) {
      if(trace) {
	fprintf(stderr, "[fe68k] restart at %s %08x%s (irq level %d)\n", restart_mc ? "millicode" : "68k", restart_pc,
		restart_irq_in ? ", the interrupt first" : "", irq_lvl & 7);
      }
      restart_irq = restart_irq_in;
      redirect(restart_pc, restart_mc);
      restart_irq = false;
      restart_ack = true;
      if(assist and not restart_mc and restart_pc == assist_pc) {
	assist_armed = true;
      }
      if(need_reset and not n8f_off()) {
	/* N8f: the RTL hands the reset sequence (fe68k_h3 kind 16) */
	need_reset = false;
	reset_rtl = true;
      }
      if(need_reset) {
	/* the reset sequence (S4): gsr = 0x2700, the 68040's reset SR system
	 * byte (supervisor, interrupts masked), which millicode reads (B8: a
	 * checkpoint's, set_reset_sr).  A
	 * write of gsr serializes (uisa_uop.sv), so it restarts at its npc,
	 * the entry; it is no 68k instruction (no insn_end) */
	q.push_back(fuop{uisa::UISA_ADDI, MC_GSR, 0, 0, g_reset_sr, restart_pc, restart_pc, true,
			 false, restart_pc, 0, false});
	q.back().sys = true;
	need_reset = false;
	/* B5: a checkpoint taken during STOP starts stopped at its pc: the
	 * gsr write is the STOP's uop (core.sv STOPPED after it retires) */
	if(g_reset_stopped) {
	  q.back().stop = true;
	  ++g_stats.stop_resets;
	}
      }
    }
    /* a fill (S6): the fetch port answers in request order.  A fill
     * requested since the last invalidate goes into the L1I (with its
     * predecode) and to every block waiting for its line, whatever fetch
     * redirect it was requested under (the bytes are the line's) */
    /* (F4c: the fill response is fetch68k.sv's: it fills the blocks
     * waiting for its line, which decode sees in its view) */
    if(rsp_valid) {
      ++g_stats.l1i_fills;
      g_stats.nc_fetch_buserrs += (rsp_tag & 16) ? 1 : 0;
      (void)rsp_addr;
      (void)w;
    }
    /* decode (behind the long-flow sequencer) */
    ++f4c_tick;
    own_now = H2_OWN_STOP;
    h2_dpc_now = dpc;
    why_now = H2_WHY_NONE;
    own_dec = false;
    if(running) {
      drain_seq();
      if(irq_level > 0 and (in_mc or not seqq.empty())) {
	++g_stats.irq_waits;
      }
      mc_tick();
      bytes_wait = false;
      qroom_now = false;
      leave_now = false;
      leave_mc = false;
      leave_two = false;
      leave_e3 = false;
      own_dec = false;
      own_now = h2_own();
      own_mc_now = h3_own_mc();
      h2_dpc_now = dpc;
      for(int i = 0; i < DECODE_WIDTH and not lf_busy; i++) {
	const bool was_mc = in_mc;
	/* R1: the uops this decode makes carry the fetch record of the
	 * instruction's block (the head: dpc is in it), or of the
	 * instruction whose routine this is */
	const size_t q0 = q.size(), s0 = seqq.size();
	dec_frec = was_mc ? mc_frec : (blocks.empty() ? -1 : blocks.front().frec);
	dec_i = i;
	const bool took = decode_one();
	own_dec = own_dec or took;
	/* N: the 68k instructions the model still decodes itself, by kind */
	if(took and not was_mc) {
	  const int k = not gd_now.v ? 5 : gd_now.route == PDR_MC ? 3 : gd_now.route == PDR_LONG ? 2 :
			gd_now.route == PDR_OUT ? 4 : gd_now.pla ? 0 : 1;
	  ++g_stats.model_dec[k];
	  if(k == 5) {
	    ++g_stats.other_why[dec_why];
	  }
	  else if(k == 1 or k == 2 or k == 4) {
	    char b[48];
	    snprintf(b, sizeof b, "%s %04x/%s", (k == 1) ? "one" : (k == 2) ? "long" : "out", (run.size() >= 2) ? run16(0) : 0,
		     mis_mode ? "MA" : slow_now ? "slow" : "");
	    ++g_stats.other_why[b];
	  }
	}
	if(i == 0 and not was_mc) {
	  why_now = took ? (gd_now.v and gd_now.pla ? H2_WHY_PLA : H2_WHY_OTHER) :
		    leave_now ? H2_WHY_LEAVE : bytes_wait ? H2_WHY_BYTES : qroom_now ? H2_WHY_QROOM : H2_WHY_HELD;
	  /* H3: the RTL must take what decode leaves it.  A full raw queue
	   * may hold it off for as long as the core stalls (a CPUSHA's
	   * flush: thousands of cycles); a run at one pc with room in the
	   * raw queue and no restart (fe68k_h2's terms, this edge's: bits 5
	   * and 6) means it never will */
	  if(leave_now) {
	    ++g_stats.h3_leaves;
	    /* (a millicode entry, or a slow take of two pieces, needs two entries: bit 16) */
	    const bool could = (h2_last_terms & ((leave_mc or leave_two) ? 65536 : 32)) and not(h2_last_terms & 64) and h2_last_pc == dpc;
	    leave_run = (dpc == leave_pc) ? leave_run + (could ? 1 : 0) : (could ? 1 : 0);
	    leave_pc = dpc;
	    g_stats.h3_leave_run = std::max(g_stats.h3_leave_run, leave_run);
	    if(leave_run > 64) {
	      std::cerr << "fe68k: H3: decode left the PLA record at " << std::hex << dpc << std::dec
			<< " to the RTL for 64 ticks with room, which has not taken it (its last terms " << std::hex
			<< h2_last_terms << " at " << h2_last_pc << ", own " << own_now << ", opword "
			<< ((run.size() >= 2) ? run16(0) : 0) << ", run " << std::dec << run.size() << ", fault end "
			<< run_fault_end << ")\n";
	      abort();
	    }
	  }
	  h2_rlen_now = blocks.empty() ? 0 : static_cast<int>(run.size());
	}
	/* (R2: a PLA or long flow's is its last byte's block's, dec_frec: its
	 * branch's prediction is there) */
	const int fr = dec_frec;
	for(size_t k = q0; k < q.size(); k++) {
	  q[k].frec = (q[k].frec < 0) ? fr : q[k].frec;
	}
	for(size_t k = s0; k < seqq.size(); k++) {
	  seqq[k].frec = (seqq[k].frec < 0) ? fr : seqq[k].frec;
	}
	if(not was_mc and in_mc) {
	  mc_frec = fr;
	}
	static const bool frt = getenv("FE68K_FR_TRACE") != nullptr;
	if(frt and q.size() + seqq.size() > q0 + s0) {
	  fprintf(stderr, "[FR] tick %llu decode %08x%s frec %d (blocks %zu%s)\n", static_cast<unsigned long long>(f4c_tick),
		  was_mc ? mpc : dpc, was_mc ? " mc" : "", fr, blocks.size(), took ? "" : ", not taken");
	}
	if(not took) {
	  break;
	}
	if(not was_mc) {
	  irq_hold = false;   /* (the restart pc's instruction has gone) */
	}
	/* G1: one 68k instruction a cycle (no predecode: the next instruction's
	 * start is this one's full decode) */
	if(not was_mc) {
	  break;
	}
      }
      /* F4c: fetch is fetch68k.sv's; a translation miss it reported last
       * cycle asks for a walk (the policy is decode's: bytes_wait is this
       * tick's) */
      static const bool n8e_off = getenv("FE68K_NO_N8E") != nullptr;
      if(f4v_tmiss and n8e_off) {
	want_walk_rtl(f4v_tmiss_line, f4v_tmiss_sup);
      }
    }
    hand_over();
    own_mc_end = h3_own_mc();
    if(f4_ncmd > 0 and not own_dec) {
      char b[48];
      snprintf(b, sizeof b, "f4 cmd %d without a decode", f4_cmds[0].op);
      ++g_stats.other_why[b];
    }
  }

  uint64_t f4c_tick = 0;

  /* F4c: the unit's view (fe68k_f4_view, before the tick) of last cycle's
   * fetch: a translation miss on line f4v_tmiss_line in S f4v_tmiss_sup */
  bool f4v_tmiss = false, f4v_tmiss_sup = false;
  uint32_t f4v_tmiss_line = 0;
  uint32_t f4v_fpc = 0;   /* the fetch pc after the unit applied last tick's commands */
  /* the last ITLB fill sent (a walk's answer): a miss reported for its page
   * in the next few cycles was looked up before the fill reached the ITLB,
   * and needs no walk */
  bool lf_v = false, lf_sup = false;
  uint32_t lf_va = 0;
  uint64_t lf_tick = 0;
  void want_walk_rtl(uint32_t line, bool sup) {
    /* only for the line fetch is still on (no redirect since the lookup:
     * not last tick's commands, not this tick's) */
    if((f4v_fpc & ~15u) != line) {
      return;
    }
    for(int c = 0; c < f4_ncmd; c++) {
      if(f4_cmds[c].op == F4_RESTEER or f4_cmds[c].op == F4_STEER) {
	return;
      }
    }
    if(f4_rs or f4_inv) {
      return;
    }
    if(lf_v and lf_sup == sup and lf_va == (line & ~0xfffu) and f4c_tick - lf_tick <= 4) {
      return;
    }
    if(sup != m_sup) {
      return;   /* (S changed since the lookup: the next one asks) */
    }
    if(ifl_v and ifl_s == sup and ifl_vpn == (line >> 12)) {
      return;   /* (its walk faulted since the lookup: the next makes the faulted block) */
    }
    want_walk(line);
  }

  /* R1: hand whole flows from q (past those handed) to the sequencer: at
   * most two, no more than its free slots, each complete (its eoi uop is in
   * q: a long flow's chunk may still be draining from seqq).  Each uop gets
   * its pipetrace tag here */
  void hand_over() {
    /* 4-uop decode: the raw instruction queue's entries, at most two a
     * cycle and no more than its free entries.  A PLA record is one entry
     * (at most 4 core uops); a C++ flow goes in pieces of whole field uops,
     * at most 4 core uops each, its last piece ending at its eoi uop.  A
     * flow is handed only once it is all in q */
    size_t i = handed;
    while(hand_n < 2 and hand_n < seq_free and i < q.size()) {
      size_t j = i;
      while(j < q.size() and not q[j].eoi) {
	++j;
      }
      if(j >= q.size()) {
	break;
      }
      if(not hand_open) {
	/* the flow's first entry: its stats */
	size_t cl = 0;
	for(size_t k = i; k <= j; k++) {
	  cl += core_uops(q[k]);
	}
	g_stats.pla_recs += q[i].pla ? 1 : 0;
	g_stats.flen[q[i].pla ? 1 : 0][std::min<size_t>(j - i + 1, 8)] += 1;
	g_stats.fclen[q[i].pla ? 1 : 0][cl < 16 ? cl : 16] += 1;
      }
      size_t e = i, cl = 0;
      if(q[i].pla) {
	e = j + 1;
	for(size_t k = i; k <= j; k++) {
	  cl += core_uops(q[k]);
	}
      }
      else {
	while(e <= j and cl + core_uops(q[e]) <= ENTRY_CORE_MAX) {
	  cl += core_uops(q[e]);
	  ++e;
	}
      }
      for(size_t k = i; k < e; k++) {
	tag_uop(q[k]);
	hand_one(q[k]);
      }
      hand_open = e != j + 1;
      hand_at[hand_n] = i;
      hand_len[hand_n] = e - i;
      hand_clen[hand_n] = cl;
      ++hand_n;
      i = e;
    }
    handed = i;
  }
};

bool queue_mem::ifetch(uint32_t addr, int n, uint32_t &v) {
  v = 0;
  for(int i = 0; i < n; i++) {
    const uint32_t off = addr + static_cast<uint32_t>(i) - m->dpc;
    uint8_t b = 0;
    if(off < m->run.size()) {
      b = m->run[off];
    }
    else {
      m->beyond = true;
    }
    v = (v << 8) | b;
  }
  return true;
}

model g_model;

}  // namespace

/* the address operand of a memory uop that also updates its base, in
 * AArch64's indexed syntax: pre-index `-4(a7)!` (the access is at base + k
 * and the base becomes that address), post-index `(a2), 1` (the access is at
 * the base, which then moves by k).  t: the uop's disassembly, whose address
 * operand is disp(base); dst: the register written with base + k; pre: the
 * access is at base + k.  A form neither shape fits (another register
 * written, or a displacement apart from the increment) keeps the explicit
 * annotation `; dst += k` */
static std::string index_text(const std::string &t, unsigned base, unsigned dst, int32_t disp, int32_t k, bool pre) {
  const std::string paren = "(" + uisa_iss::reg_name(base) + ")";
  const size_t at = t.rfind(paren);
  const size_t sp = (at == std::string::npos) ? at : t.rfind(' ', at);
  if(dst == base and at != std::string::npos and sp != std::string::npos and at + paren.size() == t.size()) {
    if(pre and disp == k) {
      return t + "!";
    }
    if(not pre and (disp == 0 or disp == k)) {
      return t.substr(0, sp + 1) + paren + ", " + std::to_string(k);
    }
  }
  return t + "  ; " + uisa_iss::reg_name(dst) + " += " + std::to_string(k);
}

const stop_info &last_stop() { return g_stop; }
const stats_t &stats() { return g_stats; }
std::string uop_text(uint32_t tag) {
  const fuop &u = g_tag_tab[tag % TAG_TAB];
  if(u.tag == 0 or static_cast<uint32_t>(u.tag) != tag) {
    return "?";
  }
  std::string t = uisa_iss::disasm_fields(u.op, u.rd, u.rs1, u.rs2, u.imm);
  /* S7: a folded base update (the model's, or a writeback store the core
   * folds: uisa_uop.sv fold), written as AArch64 writes its indexed forms
   * (index_text) */
  if(u.bwb) {
    t = index_text(t, u.rs1, u.rs1, static_cast<int32_t>(u.imm), u.binc, static_cast<int32_t>(u.imm) == u.binc);
  }
  else if(g_fold and uisa::OPS[u.op].wb != 0 and u.rd != 0) {
    const int32_t k = static_cast<int32_t>(u.imm);
    t = index_text(t, u.rs1, u.rd, k, k, uisa::OPS[u.op].wb == 1);
  }
  /* a routine's gexit is delivered as gjr gpc (S4) */
  return (u.mc and u.end and u.op == uisa::UISA_GJR) ? t + "  (gexit)" : t;
}

void set_fold(bool on) { g_fold = on; }
void set_pla_hand(bool on) { g_pla_hand = on; }
void set_mc_crack(bool on) { g_mc_crack = on; }
void set_mc_lat(int start, int taken) {
  g_mc_start = start;
  g_mc_taken = taken;
}
void set_reset_sr(uint32_t sr) { g_reset_sr = sr & 0xff00u; }
void set_reset_stopped(bool on) { g_reset_stopped = on; }
/* FP1: a millicode entry that is the FPU's (millicode/fpd.c) */
bool fp_entry(uint32_t mpc) {
  return mpc == MC_SYM_fpd_gen or mpc == MC_SYM_fpd_cc or mpc == MC_SYM_fpd_bcc or mpc == MC_SYM_fpd_save;
}
bool fold_on() { return g_fold; }

int uop_irq(uint32_t tag) {
  const fuop &u = g_tag_tab[tag % TAG_TAB];
  return (u.tag == 0 or static_cast<uint32_t>(u.tag) != tag) ? 0 : u.irq;
}

std::string uop_wb_text(uint32_t tag) {
  const fuop &u = g_tag_tab[tag % TAG_TAB];
  if(u.tag == 0 or static_cast<uint32_t>(u.tag) != tag) {
    return "?";
  }
  /* the writeback half of st.N.pre / st.N.post: rd = rs1 + imm */
  return uisa_iss::disasm_fields(uisa::UISA_ADDI, u.rd, u.rs1, 0, u.imm) + "  (wb)";
}

int icq_count(uint32_t pc) {
  const auto it = g_icq.find(pc);
  return (it == g_icq.end()) ? 1 : it->second;
}

/* the MCENT lines (retired millicode instructions by routine entry), one
 * per line on stdout: printed after the M68K BP line, not inside it, so they
 * never land in the middle of another stdout line */
std::string mcent_lines() {
  static bool done = false;   /* (a q800 run prints its summary twice) */
  std::ostringstream o;
  if(done) return "";
  done = true;
  for(auto &kv : g_mc_ent_retired) {
    o << "MCENT " << kv.first << " " << kv.second << "\n";
  }
  return o.str();
}

/* H2's counts (bp_summary) */
static std::string h2_text() {
  static const char *const MO[7] = {"no or another pc", "dropped by a restart", "unknown", "pla bit", "the model's", "no room",
				    "other"};
  std::ostringstream o;
  o << ", RTL only:";
  for(int w = 0; w < 8; w++) {
    if(g_stats.h2_rtl_only[w]) {
      o << " " << ((w < H2_WHY_N) ? H2_WHY_NAMES[w] : "another pc") << " " << g_stats.h2_rtl_only[w];
    }
  }
  o << ", model only:";
  for(int k = 0; k < 7; k++) {
    if(g_stats.h2_model_only[k]) {
      o << " " << MO[k] << " " << g_stats.h2_model_only[k];
    }
  }
  o << " (RTL-only bytes with the model's run under 4: " << g_stats.h2_bytes_short << "; the model's queue with room: "
    << g_stats.h2_queue_room << ")";
  o << " (E2: millicode words " << g_stats.e2_rtl << " from the RTL ROM, " << g_stats.e2_model << " the model's)";
  o << " (E3: " << g_stats.e3_words << " plain routine words the RTL's, " << g_stats.e3_leaves << " leaves; left and "
    << "not taken: restart " << g_stats.e3_miss[0] << ", own " << g_stats.e3_miss[1] << ", not plain "
    << g_stats.e3_miss[2] << ", no read " << g_stats.e3_miss[3] << ", two handed " << g_stats.e3_miss[4] << ", no room "
    << g_stats.e3_miss[5] << ", other " << g_stats.e3_miss[6] << ")";
  o << " (H3: " << g_stats.h3_takes << " RTL takes (" << g_stats.e1_entries << " millicode entries), " << g_stats.h3_leaves << " leaves, the longest run "
    << g_stats.h3_leave_run << ")";
  o << " (restart: clear " << g_stats.h2_rs[0] << ", first cycle " << g_stats.h2_rs[1] << ", second " << g_stats.h2_rs[2]
    << ")";
  o << " (the model's:";
  for(int b = 0; b < H2_OWN_N; b++) {
    if(g_stats.h2_own[b]) {
      o << " " << H2_OWN_NAMES[b] << " " << g_stats.h2_own[b];
    }
  }
  o << ")";
  return o.str();
}

std::string bp_summary() {
  std::ostringstream o;
  uint64_t n = 0, m = 0;
  for(int c = 1; c < BC_NUM; c++) {
    n += g_stats.br[c];
    m += g_stats.br_mis[c];
  }
  o << n << " branches retired, " << m << " mispredicted";
  if(n) {
    char b[32];
    snprintf(b, sizeof b, " (%.2f%% right)", 100.0 * static_cast<double>(n - m) / static_cast<double>(n));
    o << b;
  }
  o << ":";
  for(int c = 1; c < BC_NUM; c++) {
    o << " " << BC_NAMES[c] << " " << g_stats.br_mis[c] << "/" << g_stats.br[c] << " (btb " << g_stats.br_fetch_pred[c]
      << ")";
  }
  o << "; " << g_stats.resteers << " decode redirects, " << g_stats.bogus << " fetch predictions dropped, "
    << g_stats.rewound_acked << " re-delivered uops";
  /* millicode (S4), after the 68k counts */
  uint64_t mn = 0, mm = 0;
  for(int c = 1; c < BC_NUM; c++) {
    mn += g_stats.mc_br[c];
    mm += g_stats.mc_br_mis[c];
  }
  o << "; millicode: " << g_stats.mc_insns << " instructions entered, " << g_stats.mc_uops << " uops, "
    << g_stats.mc_restarts << " restarts into a routine, " << mn << " branches retired, " << mm << " mispredicted:";
  for(int c = 1; c < BC_NUM; c++) {
    o << " mc_" << BC_NAMES[c] << " " << g_stats.mc_br_mis[c] << "/" << g_stats.mc_br[c];
  }
  o << "; millicode switch (start " << g_mc_start << ", taken " << g_mc_taken << "): " << g_stats.mc_starts
    << " ROM starts, " << g_stats.mc_head_wait << " cycles waiting for the head, " << g_stats.mc_start_stall
    << " start stall cycles, " << g_stats.mc_taken << " taken redirects, " << g_stats.mc_taken_stall
    << " taken stall cycles";
  /* S5 */
  o << "; long flows: " << g_stats.long_insns << " instructions as " << g_stats.long_chunks << " ICQ instructions, "
    << g_stats.movem_insns << " movem";
  /* S6 */
  o << "; exceptions: " << g_stats.exc_decode << " at decode, " << g_stats.exc_gfault << " gfault, "
    << g_stats.assists << " assists, " << g_stats.irqs << " interrupts entered, " << g_stats.irq_acks
    << " acknowledged, " << g_stats.ic_invals << " I-cache invalidates, " << g_stats.irq_waits
    << " cycles an interrupt waited for an instruction's end";
  /* U1 / U2 */
  o << "; uncached: " << g_stats.unc_reruns << " re-runs, " << g_stats.unc_trains << " predictor writes, "
    << g_stats.unc_assists << " routines";
  o << "; stop: " << g_stats.stops << " decoded, " << g_stats.stop_wakes << " woken by an interrupt, "
    << g_stats.stop_resets << " started stopped";
  o << "; access faults: " << g_stats.acc_faults << " entered, " << g_stats.acc_faults_mc << " in millicode, "
    << g_stats.acc_double << " double, " << g_stats.acc_bf << " bitfield SIZE fixups";
  o << "; pla coverage: " << g_stats.cov[0] << " as-is, " << g_stats.cov[1] << " renamed, " << g_stats.cov[2]
    << " pc-relative, " << g_stats.cov[3] << " reshaped, " << g_stats.cov[4] << " brief index, " << g_stats.cov[5]
    << " full index; " << g_stats.cov_long << " long, " << g_stats.cov_fold << " folded, " << g_stats.cov_mis
    << " split; " << g_stats.pla_recs << " handed as PLA records";
  for(int p = 0; p < 2; p++) {
    o << "\nflow lengths (" << (p ? "PLA records" : "C++ uops") << "): field";
    for(int l = 1; l <= 8; l++) o << " " << l << ":" << g_stats.flen[p][l];
    o << "; core";
    for(int l = 1; l <= 16; l++) if(g_stats.fclen[p][l]) o << " " << l << ":" << g_stats.fclen[p][l];
  }
  o << "; folded base updates: " << g_stats.fold_post << " post, " << g_stats.fold_pre << " pre";
  o << "; direction: " << (g_dirp.tage ? "TAGE" : "gshare") << " (" << g_dirp.updates << " updates, provider T1 "
    << g_dirp.provider_hits[0] << " base " << g_dirp.base_used << ", "
    << g_dirp.allocs << " allocations, " << g_dirp.alloc_fails << " failed); RAS: " << g_stats.linea_pushes
    << " line-A pushes, " << g_stats.jret_preds << " returns predicted as jumps (" << g_jret.jumps << " jump-returns, "
    << g_jret.rets << " returns retired)" << "; indirect predictor: " << g_itp.updates << " updates, "
    << g_itp.allocs << " allocations, " << g_stats.itp_preds << " fetch predictions"
    << "; M1 millicode predictor: " << g_stats.mbp_checks << " lookups checked, " << g_stats.mbp_words
    << " first control words (" << g_stats.mbp_ok << " on its line and history, " << g_stats.mbp_stale << " not)"
    << "; M2 control words the RTL took: jal " << g_stats.m2_ctl[MCC_JAL] << " call " << g_stats.m2_ctl[MCC_CALL]
    << " ret " << g_stats.m2_ctl[MCC_RET] << " cond " << g_stats.m2_ctl[MCC_COND] << " bx " << g_stats.m2_ctl[MCC_BX]
    << " gexit " << g_stats.m2_ctl[MCC_EXIT]
    << "; the model's own 68k decodes: PLA records " << g_stats.model_dec[0] << ", one-chunk flows "
    << g_stats.model_dec[1] << ", long flows " << g_stats.model_dec[2] << ", millicode entries " << g_stats.model_dec[3]
    << ", out of the slice " << g_stats.model_dec[4] << ", other (exceptions, interrupts, faults, stops) "
    << g_stats.model_dec[5] << " (one-chunk flows by why: left " << g_stats.slow_why[0] << ", XSEL " << g_stats.slow_why[1]
    << ", MA " << g_stats.slow_why[2] << ", chunks " << g_stats.slow_why[3] << ", three pieces " << g_stats.slow_why[4]
    << ", owned " << g_stats.slow_why[5] << ")" << [] {
      std::vector<std::pair<uint64_t, uint32_t>> v;
      for(const auto &kv : fe68k::g_stats.xsel_left) v.push_back({kv.second, kv.first});
      std::sort(v.rbegin(), v.rend());
      std::string r = " (XSEL kept, opword/uops:";
      for(size_t i = 0; i < v.size() and i < 6; i++) {
	char b[48];
	snprintf(b, sizeof b, " %04x/%u:%llu", v[i].second >> 8, v[i].second & 255, static_cast<unsigned long long>(v[i].first));
	r += b;
      }
      return r + ")";
    }()
    << [] {
      std::string r = "; other decodes:";
      for(const auto &kv : g_stats.other_why) {
	r += " " + kv.first + " " + std::to_string(kv.second);
      }
      r += "; routine words the model decodes:";
      for(const auto &kv : g_stats.mc_left) {
	r += " " + kv.first + " " + std::to_string(kv.second);
      }
      return r;
    }()
    << "; E1 left to the model: owned " << g_stats.e1_why[0] << ", the entry ROM's routine differs " << g_stats.e1_why[1]
    << ", under 10 bytes " << g_stats.e1_why[2] << ", fault end " << g_stats.e1_why[3] << ", other " << g_stats.e1_why[4] << [] {
      std::string r = " (by routine:";
      for(const auto &kv : fe68k::g_stats.e1_mce) {
	if(kv.second >= 20) {
	  char b[48];
	  snprintf(b, sizeof b, " %x:%llu", kv.first, static_cast<unsigned long long>(kv.second));
	  r += b;
	}
      }
      return r + ")";
    }()
    << "; M3: bx decoded on a known register " << g_stats.m3_bx_known << ", not " << g_stats.m3_bx_unknown
    << " (the RTL's: known " << g_stats.m3_bx_rtl[1] << ", not " << g_stats.m3_bx_rtl[0] << ")"
    << "; general decoder: " << g_stats.gd_checked << " checked, " << g_stats.gd_unknown << " unknown, "
    << g_stats.gd_wrong << " wrong, " << g_stats.gd_full << " with a full-format index word, " << g_stats.gd_skip
    << " not at the pc given (a restart or a millicode exit that tick, or an odd pc), " << g_stats.gd_win_wrong << " windows wrong"
    << "; pla bit (H1): " << g_stats.h1_checked << " checked, " << g_stats.h1_pla << " PLA records, " << g_stats.h1_miss
    << " missed, " << g_stats.h1_wrong << " wrong, " << g_stats.h1_off << " set off the PLA path"
    << "; H2 take: " << g_stats.h2_both << " both" << h2_text()
    << "; record former: " << g_stats.gd_recs << " PLA records, " << g_stats.gd_preds << " prediction lookups, "
    << g_stats.gd_dtgts << " direct targets, " << g_stats.gd_rec_wrong << " wrong"
    << "; verify stage: " << g_stats.vf_checked << " checked, " << g_stats.vf_wrong << " wrong, " << g_stats.r3_rs_used
    << " resteers and " << g_stats.r3_note_used << " notes its (" << g_stats.r3_rs_fb << " / " << g_stats.r3_note_fb
    << " decode's)"
    << "; fetch records: " << g_stats.fr_max << " most live, "
    << (g_stats.fr_cycles ? static_cast<double>(g_stats.fr_occ) / static_cast<double>(g_stats.fr_cycles) : 0.0)
    << " live on average, " << g_stats.fr_stalls << " lookups held for a full table, " << g_stats.fr_bad << " bad retires"
    << "; record training: " << g_stats.trn_checked << " checked, " << g_stats.trn_wrong << " wrong, " << g_stats.trn_model
    << " millicode / gexit (the model's)"
    << "; decode pc: " << g_stats.dp_checked << " checked, " << g_stats.dp_wrong << " wrong; held " << g_stats.dp_how[0]
    << ", verify stage " << g_stats.dp_how[1] << ", unknown take " << g_stats.dp_how[2] << ", set " << g_stats.dp_how[3]
    << ", restart " << g_stats.dp_how[4] << "; model events take " << g_stats.dp_ev[DPE_TAKE] << " restart "
    << g_stats.dp_ev[DPE_RESTART] << " mc restart " << g_stats.dp_ev[DPE_MC_RESTART] << " steer " << g_stats.dp_ev[DPE_STEER]
    << " mc entry " << g_stats.dp_ev[DPE_MC_ENTRY] << " unclean " << g_stats.dp_ev[DPE_UNCLEAN];
  o << "; uncached fetch: " << g_stats.nc_fetches << " lines, " << g_stats.nc_fetch_buserrs << " bus errors";
  o << "; l1i: " << g_stats.l1i_hits << " hits, " << g_stats.l1i_misses << " misses, " << g_stats.l1i_fills
    << " fills, " << g_stats.l1i_evictions << " evictions, " << g_stats.l1i_inv_lines
    << " lines invalidated";
  return o.str();
}

}  // namespace fe68k

/* fe68k_out indices (fe.sv FO_*) */
enum { FO_VALID = 0, FO_OP = 1, FO_RD = 2, FO_RS1 = 3, FO_RS2 = 4, FO_IMM = 5, FO_PC = 6, FO_NPC = 7,
       FO_EOI = 8, FO_PRED = 9, FO_PTGT = 10, FO_BPU = 11, FO_MC = 12, FO_END = 13, FO_TAG = 14, FO_BWB = 15, FO_TAG_HI = 24, FO_PAIR = 32, FO_RESTART_ACK = 33, FO_REQ_VALID = 34,
       FO_REQ_TAG = 35, FO_REQ_ADDR = 36, FO_IRQ_ACK = 37, FO_IRQ_ACK_LEVEL = 38, FO_INV_ACK = 39,
       FO_IWALK_REQ = 40, FO_IWALK_VA = 41, FO_IWALK_SUP = 42, FO_REQ_NC = 43,
       FO_LK_VALID = 44, FO_LK_VA = 45, FO_LK_SUP = 46, FO_IF_VALID = 47, FO_IF_VA = 48, FO_IF_PA = 49,
       FO_LK_START = 50, FO_LK_GHR_LO = 51, FO_LK_GHR_HI = 52, FO_UP_CTL = 53, FO_UP_END = 54, FO_UP_GHR_LO = 55,
       FO_UP_GHR_HI = 56, FO_UP_TGT = 57, FO_NEXT_TAG = 58, FO_NEXT_TAG_HI = 59, FO_BPU_NEXT = 60, FO_MPC_NEXT = 61,
       FO_OWN_MC = 62, FO_MC_FREC = 63, FO_MGHR_LO = 64, FO_MGHR_HI = 65, FO_MUP_CTL = 66, FO_MUP_END = 67,
       FO_MUP_GHR_LO = 68, FO_MUP_GHR_HI = 69, FO_MUP_TGT = 70, FO_MRAS_TOP = 71, FO_MXK_LO = 72, FO_MXK_HI = 73,
       FO_MH_TOSN = 74, FO_MXV = 75, FO_MREC = 76, FO_OWN_DEC = 77 };

/* F1: the answer to last tick's L1I lookup (fe.sv's l1i68k, before
 * fe68k_tick): hit, and the line's 4 words (big-endian, as a fill's) */
extern "C" void fe68k_l1i_rsp(int hit, int w0, int w1, int w2, int w3, int evict, int inv_n, int drop_n, int tr, int pa) {
  fe68k::g_model.lk_rsp_tr = tr;
  fe68k::g_model.lk_rsp_pa = static_cast<uint32_t>(pa);
  fe68k::g_stats.l1i_evictions += static_cast<uint64_t>(evict);
  fe68k::g_stats.l1i_inv_lines += static_cast<uint64_t>(inv_n);
  fe68k::g_stats.l1i_l2_drop_lines += static_cast<uint64_t>(drop_n);
  fe68k::g_model.lk_rsp_hit = hit != 0;
  const uint32_t w[4] = {static_cast<uint32_t>(w0), static_cast<uint32_t>(w1), static_cast<uint32_t>(w2),
			 static_cast<uint32_t>(w3)};
  for(int k = 0; k < 16; k++) {
    fe68k::g_model.lk_rsp_b[k] = static_cast<uint8_t>(w[k / 4] >> (24 - 8 * (k % 4)));
  }
}

/* F5a: the model's predecode of opword op at parcel 0 of a line whose
 * other 7 parcels are fill (gen_ild68k: the length decoder's ROM):
 * {len[11:7], inc[6], cls[5:2], route[1:0]} */
extern "C" int fe68k_pd_probe(int op, int fill) {
  uint8_t b[16];
  b[0] = static_cast<uint8_t>(op >> 8);
  b[1] = static_cast<uint8_t>(op);
  for(int k = 1; k < 8; k++) {
    b[2 * k] = static_cast<uint8_t>(fill >> 8);
    b[2 * k + 1] = static_cast<uint8_t>(fill);
  }
  const fe68k::pd_t p = fe68k::predecode_one(0x10000, b, 0);
  return (static_cast<int>(p.len & 31) << 7) | (p.inc ? 64 : 0) | ((p.cls & 15) << 2) | (p.route & 3);
}

/* N7a: gen_ild68k's decode-exception vector ROM: the vector decode raises for
 * opword op (fe68k_scope.hh decode_exc_vector) with its extension words all
 * fill, 0 none */
extern "C" int fe68k_dvec_probe(int op, int fill) {
  using namespace uisa_model;
  uint8_t b[16];
  b[0] = static_cast<uint8_t>(op >> 8);
  b[1] = static_cast<uint8_t>(op);
  for(int k = 1; k < 8; k++) {
    b[2 * k] = static_cast<uint8_t>(fill >> 8);
    b[2 * k + 1] = static_cast<uint8_t>(fill);
  }
  fe68k::line_mem lm;
  lm.line = 0x10000;
  lm.b = b;
  const uint16_t o = fe68k::stop_as_move_sr(static_cast<uint16_t>(op));
  const Flow f = fe68k::eff_flow(select_flow(o, 0x2700, 0x10000, lm), select_flow(o, 0x0000, 0x10000, lm));
  return fe68k::decode_exc_vector(o, f);
}

/* N7a: the vector ROM has opword op (gen_ild68k: decode_exc_vector the same,
 * not 0, for every fill) */
static bool dvec_stable(uint16_t op) {
  static std::vector<int8_t> cache(65536, -1);
  if(cache[op] < 0) {
    static const int fills[4] = {0x0000, 0x0001, 0x1234, 0xfe7f};
    const int v0 = fe68k_dvec_probe(op, fills[0]);
    bool same = v0 != 0;
    for(int i = 1; i < 4; i++) {
      same = same and (fe68k_dvec_probe(op, fills[i]) == v0);
    }
    cache[op] = same ? 1 : 0;
  }
  return cache[op] != 0;
}

/* N6a: the length ROM knows opword op (gen_ild68k: its predecode is the same
 * for every fill: not inc) */
static bool ild_known(uint16_t op) {
  static std::vector<int8_t> cache(65536, -1);
  if(cache[op] < 0) {
    static const int fills[4] = {0x0000, 0x0001, 0x1234, 0xfe7f};
    const int p0 = fe68k_pd_probe(op, fills[0]);
    bool same = true;
    for(int i = 1; i < 4; i++) {
      same = same and (fe68k_pd_probe(op, fills[i]) == p0);
    }
    cache[op] = same ? 1 : 0;
  }
  return cache[op] != 0;
}

/* H1: gen_ild68k's pla bit: pla_shape for opword op at a line's start, its
 * extension words all fill */
extern "C" int fe68k_pla_probe(int op, int fill) {
  uint8_t b[16];
  b[0] = static_cast<uint8_t>(op >> 8);
  b[1] = static_cast<uint8_t>(op);
  for(int k = 1; k < 8; k++) {
    b[2 * k] = static_cast<uint8_t>(fill >> 8);
    b[2 * k + 1] = static_cast<uint8_t>(fill);
  }
  fe68k::line_mem lm;
  lm.line = 0x10000;
  lm.b = b;
  return fe68k::pla_probe_at(lm, 0x10000) and not lm.beyond;
}

/* F3c: bp68k.sv's answer to last tick's lookup (fe.sv, before
 * fe68k_tick): the hit ways, their slots and classes (3 bits a way), their
 * targets, the 8 slots' directions */
extern "C" void fe68k_bp_rsp(int hit, int slot, int cls, int t0, int t1, int t2, int t3, int dir, int itp, int itp_slot,
			     int itp_tgt) {
  fe68k::g_model.bp_itp = itp != 0;
  fe68k::g_model.bp_itp_slot = static_cast<uint32_t>(itp_slot);
  fe68k::g_model.bp_itp_tgt = static_cast<uint32_t>(itp_tgt);
  fe68k::g_model.bp_hit = static_cast<uint32_t>(hit);
  fe68k::g_model.bp_slot = static_cast<uint32_t>(slot);
  fe68k::g_model.bp_cls = static_cast<uint32_t>(cls);
  fe68k::g_model.bp_tgt[0] = static_cast<uint32_t>(t0);
  fe68k::g_model.bp_tgt[1] = static_cast<uint32_t>(t1);
  fe68k::g_model.bp_tgt[2] = static_cast<uint32_t>(t2);
  fe68k::g_model.bp_tgt[3] = static_cast<uint32_t>(t3);
  fe68k::g_model.bp_dir = static_cast<uint32_t>(dir);
}
/* M1: the RTL millicode predictor's answer to last tick's lookup (before
 * fe68k_tick): v, the line and history it looked up, whether they were the
 * routine pc and history the model's last tick left (ok), and the answer */
extern "C" void fe68k_mbp_rsp(int v, int ok, int line, int ghr_lo, int ghr_hi, int hit, int slot, int cls, int t0, int t1,
			      int t2, int t3, int dir) {
  fe68k::model &m = fe68k::g_model;
  m.mlk_here = v != 0;
  m.mlk_ok = ok != 0;
  m.mlk_line = static_cast<uint32_t>(line) & ~15u;
  m.mlk_ghr = (static_cast<uint64_t>(static_cast<uint32_t>(ghr_hi) & 0xffffu) << 32) | static_cast<uint32_t>(ghr_lo);
  m.mbp_hit = static_cast<uint32_t>(hit);
  m.mbp_slot = static_cast<uint32_t>(slot);
  m.mbp_cls = static_cast<uint32_t>(cls);
  m.mbp_tgt[0] = static_cast<uint32_t>(t0);
  m.mbp_tgt[1] = static_cast<uint32_t>(t1);
  m.mbp_tgt[2] = static_cast<uint32_t>(t2);
  m.mbp_tgt[3] = static_cast<uint32_t>(t3);
  m.mbp_dir = static_cast<uint32_t>(dir);
}
/* a harness without the RTL (fe68k_unit): the shadow answers for it */
extern "C" void fe68k_bp_self() {
  fe68k::model &m = fe68k::g_model;
  const fe68k::fblock &bl = m.lk_bl;
  uint32_t hit = 0, slot = 0, cls = 0, dir = 0;
  for(int w = 0; w < fe68k::BTB_WAYS; w++) {
    const fe68k::btb_e &e = m.btb[fe68k::model::btb_set(bl.line + 1)][w];
    if(e.v and fe68k::model::line_of_end(e.end) == bl.line and e.end > bl.start) {
      hit |= 1u << w;
      slot |= (((e.end - 1) >> 1) & 7u) << (3 * w);
      cls |= (static_cast<uint32_t>(e.cls) & 7u) << (3 * w);
      m.bp_tgt[w] = e.target;
    }
  }
  for(int k = 0; k < 8; k++) {
    dir |= fe68k::g_dirp.predict(bl.line + 2 * static_cast<uint32_t>(k) + 2, false, m.lk_ghr) ? (1u << k) : 0u;
  }
  m.bp_hit = hit;
  m.bp_slot = slot;
  m.bp_cls = cls;
  m.bp_dir = dir;
  int isl = 0;
  uint32_t itg = 0;
  m.bp_itp = fe68k::g_itp.lookup(bl.line >> 4, m.lk_ghr, isl, itg);
  m.bp_itp_slot = static_cast<uint32_t>(isl);
  m.bp_itp_tgt = itg;
}

/* FETCH-L2: an L1I drop from the L2 (fe.sv) */
extern "C" void fe68k_l2_drop(int addr, int line) {
  fe68k::g_model.l2_drop(static_cast<uint32_t>(addr), line != 0);
}

/* W6: this cycle's MMU inputs (fe.sv, before fe68k_tick) */
extern "C" int fe68k_mc_image(int i);
/* N8h: the SSW patch's register fields: 0 the load's base (a7), 1 the
 * store's rd, 2 its rs2 (as decode_mc makes them from the ROM's words) */
extern "C" int fe68k_ssw_patch(int which) {
  uint32_t lw = 0, sw = 0;
  lw = static_cast<uint32_t>(fe68k_mc_image(static_cast<int>(fe68k::MC_SYM_rte_frame / 4)));
  sw = static_cast<uint32_t>(fe68k_mc_image(static_cast<int>(fe68k::MC_SYM_exc_frame / 4)));
  const uisa::dec_t ld = uisa::decode(lw), st = uisa::decode(sw);
  if(ld.op != uisa::UISA_LD_16U_GD or ld.rd != 10 or st.op != uisa::UISA_ST_16_GD) {
    std::cerr << "fe68k: the SSW patch's template words moved in the ROM\n";
    abort();
  }
  const bool st_rs2 = (st.rs2 == 10);
  return (which == 0) ? ld.rs1 : (which == 1) ? (st_rs2 ? st.rd : 5) : (st_rs2 ? 5 : st.rs2);
}

/* N8f: the reset sequence's gsr value and whether it starts stopped (B5 / B8) */
extern "C" int fe68k_reset_info() {
  return static_cast<int>(fe68k::g_reset_sr | (fe68k::g_reset_stopped ? 0x10000u : 0u));
}

/* N8e: the RTL's walk request (fe.sv r_iw_*, the one the core sees this
 * cycle), before fe68k_mmu: the model's walk follows it */
extern "C" void fe68k_iw_rtl(int req, int va, int sup) {
  fe68k::model &m = fe68k::g_model;
  if(getenv("FE68K_NO_N8E") != nullptr) {
    return;
  }
  if(req and not m.iw_req) {
    ++fe68k::g_stats.itlb_misses;
  }
  m.iw_req = req != 0;
  m.iw_va = static_cast<uint32_t>(va);
  m.iw_sup = sup != 0;
}

extern "C" void fe68k_mmu(int tc, int itt0, int itt1, int sup, int gsr_busy, int walk_ok, int flush, int ack,
			  int rsp_valid, int rsp_fault, int rsp_mmusr, int rsp_pa) {
  fe68k::g_model.mmu_in(static_cast<uint32_t>(tc), static_cast<uint32_t>(itt0), static_cast<uint32_t>(itt1), sup != 0,
			gsr_busy != 0, walk_ok != 0, flush != 0, ack != 0, rsp_valid != 0, rsp_fault != 0,
			static_cast<uint32_t>(rsp_mmusr), static_cast<uint32_t>(rsp_pa));
}

/* F4b: the tick's fetch commands, packed for fetch68k.sv (its cmd input:
 * word 0 the flags, 1 the step, 2 the restart pc, 3 its RAS push, 4 the
 * faulted page, 5 the retired push, 6 a millicode restart's fetch pc; from
 * bit 256, 128 bits a command) */
extern "C" void fe68k_f4_cmds(uint32_t *v) {
  fe68k::model &m = fe68k::g_model;
  for(int k = 0; k < 32; k++) {
    v[k] = 0;
  }
  v[0] = (m.f4_stepped ? 1u : 0u) | (m.f4_inv ? 2u : 0u) | (m.f4_rs ? 4u : 0u) | (m.f4_rs_push ? 8u : 0u) |
	 (m.running ? 16u : 0u) | (m.stopped ? 32u : 0u) | (m.ifl_v ? 64u : 0u) | (m.ifl_s ? 128u : 0u) |
	 (m.f4_rh ? 256u : 0u) | (m.f4_rh_took ? 512u : 0u) | (static_cast<uint32_t>(m.f4_rh_op & 3) << 10);
  v[1] = m.f4_step;
  v[2] = m.f4_rs_pc;
  v[3] = m.f4_rs_pv;
  v[4] = m.ifl_vpn;
  v[5] = m.f4_rh_val;
  /* where a restart into millicode would resume 68k fetch: the oldest
   * millicode instruction's end (fetch68k.sv takes the core's restart in its
   * cycle and looks this up then) */
  v[6] = m.recs.empty() ? 0u : m.recs.front().npc;
  for(int c = 0; c < m.f4_ncmd; c++) {
    const fe68k::model::f4_cmd_t &x = m.f4_cmds[c];
    v[8 + 4 * c] = static_cast<uint32_t>(x.op & 15) | ((x.k & 7u) << 4) | (x.taken ? 256u : 0u) | (x.incl ? 512u : 0u) |
		   (static_cast<uint32_t>(x.hop & 3) << 10) | (x.vf ? 4096u : 0u);
    v[9 + 4 * c] = x.end;
    v[10 + 4 * c] = x.tgt;
    v[11 + 4 * c] = x.val;
  }
}
static uint64_t f4_bits(const uint32_t *v, int lsb, int w) {
  uint64_t x = 0;
  for(int i = 0; i < w; i++) {
    const int b = lsb + i;
    x |= static_cast<uint64_t>((v[b / 32] >> (b % 32)) & 1u) << i;
  }
  return x;
}

/* F4c: fetch68k.sv's view for this tick's decode (before fe68k_tick):
 * stage A's queue (qn blocks, 543 bits each) and speculative history, the
 * lookup it has out (answered this cycle: bp68k's shadow check), and last
 * cycle's fetch (st: {translation miss, faulted block, untranslated, ITLB
 * hit, fill requested, L1I miss, L1I hit, uncached}) */
extern "C" void fe68k_f4_view(int qn, const uint32_t *q, const uint32_t *spec, int lk, int lk_start, int lk_ghr_lo,
			      int lk_ghr_hi, int st, int st_line, int st_sup, int fpc) {
  fe68k::model &m = fe68k::g_model;
  /* H3: the blocks and history the last tick decoded against (fe68k_h3) */
  m.blocks_prev = m.blocks;
  m.spec_prev = m.spec;
  m.blocks.clear();
  for(int i = 0; i < qn; i++) {
    const int b0 = 543 * i;
    fe68k::fblock b;
    b.line = static_cast<uint32_t>(f4_bits(q, b0 + 506, 32));
    b.start = static_cast<uint32_t>(f4_bits(q, b0 + 474, 32));
    b.end = static_cast<uint32_t>(f4_bits(q, b0 + 442, 32));
    b.target = static_cast<uint32_t>(f4_bits(q, b0 + 410, 32));
    b.pa = static_cast<uint32_t>(f4_bits(q, b0 + 378, 32));
    b.taken = f4_bits(q, b0 + 377, 1) != 0;
    b.nc = f4_bits(q, b0 + 376, 1) != 0;
    b.fault = f4_bits(q, b0 + 375, 1) != 0;
    b.filled = f4_bits(q, b0 + 374, 1) != 0;
    /* R1: the block's fetch record: a block's is the one before it's + 1 */
    b.frec = static_cast<int>(f4_bits(q, b0 + 538, 5));
    if(i > 0 and b.frec != ((m.blocks.back().frec + 1) & 31)) {
      fprintf(stderr, "fe68k: FREC: block %d at %08x has record %d after %d\n", i, b.start, b.frec, m.blocks.back().frec);
      abort();
    }
    if(b.filled) {
      for(int k = 0; k < 4; k++) {
	const uint32_t w = static_cast<uint32_t>(f4_bits(q, b0 + 246 + 32 * k, 32));
	for(int j = 0; j < 4; j++) {
	  b.b[4 * k + j] = static_cast<uint8_t>(w >> (24 - 8 * j));
	}
      }
    }
    b.before.ghr = f4_bits(q, b0 + 39, 48);
    b.before.tos = static_cast<int>(f4_bits(q, b0 + 36, 3));
    b.before.n = static_cast<int>(f4_bits(q, b0 + 32, 4));
    b.before.ras[b.before.tos] = static_cast<uint32_t>(f4_bits(q, b0, 32));
    const int nr = static_cast<int>(f4_bits(q, b0 + 243, 3));
    for(int r = 0; r < nr; r++) {
      fe68k::pred_rec x{0, 0, false, 0, -1};
      x.end = b.line + 2 * static_cast<uint32_t>(f4_bits(q, b0 + 231 + 3 * r, 3)) + 2;
      x.cls = static_cast<int>(f4_bits(q, b0 + 219 + 3 * r, 3));
      x.taken = f4_bits(q, b0 + 215 + r, 1) != 0;
      x.target = static_cast<uint32_t>(f4_bits(q, b0 + 87 + 32 * r, 32));
      if(x.cls == fe68k::BC_COND) {
	x.pht = 0;
	x.ghr = b.before.ghr;
      }
      b.recs.push_back(x);
    }
    m.blocks.push_back(b);
  }
  m.spec.ghr = f4_bits(spec, 263, 48);
  m.spec.tos = static_cast<int>(f4_bits(spec, 260, 3));
  m.spec.n = static_cast<int>(f4_bits(spec, 256, 4));
  for(int k = 0; k < fe68k::RAS_DEPTH; k++) {
    m.spec.ras[k] = static_cast<uint32_t>(f4_bits(spec, 32 * k, 32));
  }
  m.lk_here = lk != 0;
  m.lk_bl = fe68k::fblock();
  m.lk_bl.start = static_cast<uint32_t>(lk_start);
  m.lk_bl.line = static_cast<uint32_t>(lk_start) & ~15u;
  m.lk_ghr = (static_cast<uint64_t>(static_cast<uint32_t>(lk_ghr_hi)) << 32) | static_cast<uint32_t>(lk_ghr_lo);
  const uint32_t s = static_cast<uint32_t>(st);
  fe68k::g_stats.nc_fetches += (s & 1) ? 1 : 0;
  fe68k::g_stats.l1i_hits += (s & 2) ? 1 : 0;
  fe68k::g_stats.l1i_misses += (s & 4) ? 1 : 0;
  fe68k::g_stats.fetches += (s & 8) ? 1 : 0;
  fe68k::g_stats.itlb_hits += (s & 16) ? 1 : 0;
  fe68k::g_stats.itlb_untranslated += (s & 32) ? 1 : 0;
  fe68k::g_stats.ifetch_holds += (s & 256) ? 1 : 0;
  m.f4v_tmiss = (s & 128) != 0;
  m.f4v_tmiss_line = static_cast<uint32_t>(st_line);
  m.f4v_tmiss_sup = st_sup != 0;
  m.f4v_fpc = static_cast<uint32_t>(fpc);
}

extern "C" void fe68k_tick(int rst, int ack0, int ack1, int dq_clear, int dec_active, int dec_hold,
			   int restart_valid, int restart_pc, int restart_mc, int exc_req, int exc_pc, int exc_upc,
			   int irq_level, int inv_valid, int inv_op, int inv_addr,
			   int rsp_valid, int rsp_tag, int rsp_addr, int rsp_w0, int rsp_w1, int rsp_w2, int rsp_w3,
			   int br_valid, int br_pc, int br_target, int br_took, int br_type, int br_fault,
			   int br_bpu_idx) {
  (void)dec_active;
  (void)dec_hold;
  (void)br_type;   /* the front end keeps each branch's class in its bpu table */
  const uint32_t w[4] = {static_cast<uint32_t>(rsp_w0), static_cast<uint32_t>(rsp_w1),
			 static_cast<uint32_t>(rsp_w2), static_cast<uint32_t>(rsp_w3)};
  {
    /* F4b: this tick's fetch commands (fe68k_f4_cmds) */
    fe68k::model &m = fe68k::g_model;
    m.f4_ncmd = 0;
    m.f4_inv = m.f4_rs = m.f4_rs_push = m.f4_rh = m.f4_rh_took = false;
    m.f4_rh_op = 0;
    m.f4_rs_pc = m.f4_rs_pv = m.f4_rh_val = 0;
    m.f4_stepped = false;
  }
  fe68k::g_model.inv_in(inv_valid != 0, inv_op, static_cast<uint32_t>(inv_addr));
  fe68k::g_model.restart_irq_in = (restart_mc & 2) != 0;   /* B5: core.sv restart_irq */
  fe68k::g_model.tick(rst != 0, ack0, ack1 != 0, dq_clear != 0, restart_valid != 0,
		      static_cast<uint32_t>(restart_pc), (restart_mc & 1) != 0, exc_req, static_cast<uint32_t>(exc_pc),
		      static_cast<uint32_t>(exc_upc),
		      irq_level, rsp_valid != 0, static_cast<uint32_t>(rsp_tag), static_cast<uint32_t>(rsp_addr), w,
		      br_valid != 0, static_cast<uint32_t>(br_pc), static_cast<uint32_t>(br_target), br_took != 0,
		      br_fault != 0, br_bpu_idx);
  if(rst == 0) {
    fe68k::model &m = fe68k::g_model;
    ++m.f4_step;
    m.f4_stepped = true;
  }
}

/* a lane field of a uop (FO_VALID..FO_BWB) */
static int fuop_field(fe68k::fuop &u, int f) {
  switch(f) {
  case FO_VALID: return 1;
  case FO_OP: return u.op;
  case FO_RD: return u.rd;
  case FO_RS1: return u.rs1;
  case FO_RS2: return u.rs2;
  case FO_IMM: return static_cast<int>(u.imm);
  case FO_PC: return static_cast<int>(u.pc);
  case FO_NPC: return static_cast<int>(u.npc);
  case FO_EOI: return u.eoi;
  case FO_PRED: return u.pred;
  case FO_PTGT: return static_cast<int>(u.ptgt);
  case FO_BPU: return u.bpu | ((u.frec >= 0) ? (0x800 | ((u.frec & 31) << 6)) : 0);   /* R1: {valid, frec} in 11:6 */
  case FO_MC: return u.mc;
  case FO_END: return u.end;
  case FO_BWB: return (u.bwb ? ((1 << 16) | (static_cast<int>(u.binc) & 0xffff)) : 0) | (static_cast<int>(u.mis & 15) << 17) |
		      (u.ifault ? (1 << 21) : 0) | (u.isup ? (1 << 22) : 0) | (u.stop ? (1 << 23) : 0);
  case FO_TAG:
    fe68k::tag_uop(u);
    return static_cast<int>(static_cast<uint32_t>(u.tag));
  case FO_TAG_HI:   /* the tag's high half (fe_seq.vh: 64 bits) */
    fe68k::tag_uop(u);
    return static_cast<int>(static_cast<uint32_t>(u.tag >> 32));
  default: return 0;
  }
}

/* R1: this cycle's free flow slots of the RTL uop sequencer (fe.sv, before
 * fe68k_tick) */
/* N5g: lf68k (fe.sv) hands a MOVEM's pieces next cycle: decode holds */
/* N8i: low68k's lowering of the instruction at the decode pc is good (the
 * long-flow engine can take it), before fe68k_tick */
extern "C" void fe68k_lw_lok(int lok, int pc) {
  fe68k::g_model.lw_lok_rtl = lok != 0;
  fe68k::g_model.lw_lok_pc = static_cast<uint32_t>(pc);
}

extern "C" void fe68k_lf_busy(int busy) {
  fe68k::g_model.lf_busy = busy != 0;
}

extern "C" void fe68k_seq_in(int free_slots) {
  fe68k::g_model.seq_free = free_slots;
}

/* R1: the flows handed to the sequencer this cycle (after fe68k_tick): f < 0
 * gives their number; field 16 flow f's length; else field `field` of its
 * k-th uop */
extern "C" int fe68k_hand(int f, int k, int field) {
  using fe68k::g_model;
  if(f < 0) {
    return g_model.hand_n;
  }
  if(f >= g_model.hand_n) {
    return 0;
  }
  if(field == 16) {
    return static_cast<int>(g_model.hand_len[f]);
  }
  if(field == 21) {
    return static_cast<int>(g_model.hand_clen[f]);
  }
  /* 22: the piece is a front-end system piece (fuop sys) */
  if(field == 22) {
    return g_model.q[g_model.hand_at[f]].sys ? 1 : 0;
  }
  /* 23: M3: the piece begins a routine (its first uop's mc_head: the RTL's
   * known values clear) */
  if(field == 23) {
    const fe68k::fuop &u = g_model.q[g_model.hand_at[f]];
    /* (N7a: bits 11:3 the record's vector {valid, vector}, bit 12 a gfault's set) */
    return (u.mc_head ? 1 : 0) | (u.rec_stop ? 2 : 0) | (u.rec_fix ? 4 : 0) |
	   ((u.rec_vec >= 0) ? ((256 | (u.rec_vec & 255)) << 3) : 0) | (u.set_vec ? 4096 : 0) | (u.set_npc ? 8192 : 0) |
	   (u.rec_rte ? 16384 : 0) | (u.rec_exc ? 32768 : 0) | ((u.rec_irq & 7) << 16);
  }
  /* 27: N8d: the record's RAS push */
  if(field == 27) {
    return static_cast<int>(g_model.q[g_model.hand_at[f]].rec_ras);
  }
  /* 26: N7e: the record's exception-return-stack value */
  if(field == 26) {
    return static_cast<int>(g_model.q[g_model.hand_at[f]].rec_ers);
  }
  /* 25: N7d: the record's npc (a routine's first uop, or a gfault's set) */
  if(field == 25) {
    return static_cast<int>(g_model.q[g_model.hand_at[f]].rec_npc);
  }
  /* PLA slice: 17 the flow is a PLA record, 18 its opword, 19 / 20 its
   * extension words (pc + 2 in bits 15:0 of 19 .. pc + 8 in 31:16 of 20) */
  if(field >= 17 and field <= 20) {
    const fe68k::fuop &u = g_model.q[g_model.hand_at[f]];
    switch(field) {
    case 17: return u.pla;
    case 18: return u.popw;
    case 19: return static_cast<int>(u.pw[0] | (static_cast<uint32_t>(u.pw[1]) << 16));
    default: return static_cast<int>(u.pw[2] | (static_cast<uint32_t>(u.pw[3]) << 16));
    }
  }
  if(k < 0 or static_cast<size_t>(k) >= g_model.hand_len[f]) {
    return 0;
  }
  return fuop_field(g_model.q[g_model.hand_at[f] + static_cast<size_t>(k)], field);
}

/* 4-uop decode, the shadow reference (fe.sv FE_SHADOW): field `field` of
 * the l-th uop handed over and not yet written (q's), before this cycle's
 * fe68k_tick; a uop not handed reads as an idle one (eoi) */
extern "C" int fe68k_qf(int l, int field) {
  using fe68k::g_model;
  if(l < 0 or static_cast<size_t>(l) >= g_model.handed) {
    return (field == FO_EOI) ? 1 : 0;
  }
  return fuop_field(g_model.q[static_cast<size_t>(l)], field);
}

extern "C" int fe68k_out(int idx) {
  using fe68k::g_model;
  if(idx < 32) {
    return 0;
  }
  switch(idx) {
  case FO_PAIR: return 0;
  case FO_RESTART_ACK: return g_model.restart_ack;
  case FO_IF_VALID: return g_model.if_out ? 1 : 0;
  case FO_IF_VA: return static_cast<int>(g_model.if_va | (g_model.if_sup ? 1u : 0u) | (g_model.if_nc ? 2u : 0u));
  case FO_IF_PA: return static_cast<int>(g_model.if_pa);
  /* F3c: the predictors' training port */
  case FO_UP_CTL:
    return g_model.up_v ? (1 | (g_model.up.cond ? 2 : 0) | (g_model.up.took ? 4 : 0) | (g_model.up.btb ? 8 : 0) |
			   ((g_model.up.cls & 7) << 4) | (g_model.up.ind ? 128 : 0) | (g_model.up.mis ? 256 : 0))
			: 0;
  case FO_UP_END: return static_cast<int>(g_model.up.end);
  case FO_UP_GHR_LO: return static_cast<int>(static_cast<uint32_t>(g_model.up.ghr));
  case FO_UP_GHR_HI: return static_cast<int>(static_cast<uint32_t>(g_model.up.ghr >> 32));
  case FO_UP_TGT: return static_cast<int>(g_model.up.target);
  case FO_IRQ_ACK: return g_model.irq_ack;
  case FO_IRQ_ACK_LEVEL: return g_model.irq_ack_level;
  case FO_INV_ACK: return g_model.inv_ack;
  case FO_IWALK_REQ: return g_model.iw_req;
  case FO_IWALK_VA: return static_cast<int>(g_model.iw_va);
  case FO_IWALK_SUP: return g_model.iw_sup;
  /* H3: the tag and bpu index the RTL's next take gets */
  case FO_NEXT_TAG: return static_cast<int>(static_cast<uint32_t>(fe68k::g_next_tag));
  case FO_NEXT_TAG_HI: return static_cast<int>(static_cast<uint32_t>(fe68k::g_next_tag >> 32));
  case FO_BPU_NEXT: return g_model.bpu_next;
  /* E2: the routine pc the next tick decodes at (-1: not in a routine) */
  case FO_MPC_NEXT: return g_model.in_mc ? static_cast<int>(g_model.mpc) : -1;
  /* E3: the routine's own bits after the tick, and its uops' record */
  case FO_OWN_MC: return static_cast<int>(g_model.own_mc_end);
  case FO_OWN_DEC: return (g_model.own_dec ? 1 : 0) | (g_model.mc_arm ? ((g_model.mc_wait + 1) << 1) : 0) |
                          (g_model.irq_hold ? 16 : 0) | (g_model.assist ? 32 : 0) | (g_model.assist_armed ? 64 : 0) |
                          (g_model.mis_mode ? 128 : 0) | (g_model.mis_pending ? 256 : 0) | (g_model.mis_first ? 512 : 0);
  case FO_MC_FREC: return (g_model.mc_frec >= 0) ? (32 | (g_model.mc_frec & 31)) : 0;
  /* M1: millicode's speculative history after the tick (the RTL's next
   * lookup), and its predictor's training port */
  case FO_MGHR_LO: return static_cast<int>(static_cast<uint32_t>(g_model.mspec.ghr));
  case FO_MGHR_HI: return static_cast<int>(static_cast<uint32_t>(g_model.mspec.ghr >> 32));
  case FO_MUP_CTL:
    return g_model.mup_v ? (1 | (g_model.mup.cond ? 2 : 0) | (g_model.mup.took ? 4 : 0) | (g_model.mup.btb ? 8 : 0) |
			    ((g_model.mup.cls & 7) << 4))
			 : 0;
  case FO_MUP_END: return static_cast<int>(g_model.mup.end);
  case FO_MUP_GHR_LO: return static_cast<int>(static_cast<uint32_t>(g_model.mup.ghr));
  case FO_MUP_GHR_HI: return static_cast<int>(static_cast<uint32_t>(g_model.mup.ghr >> 32));
  case FO_MUP_TGT: return static_cast<int>(g_model.mup.target);
  /* M2: millicode's RAS top after the tick (a ret's target) */
  case FO_MRAS_TOP: return static_cast<int>(g_model.mspec.top());
  /* M4: its RAS's top index and count (the RTL's history's check) */
  case FO_MH_TOSN: return g_model.mspec.tos | (g_model.mspec.n << 4);
  /* M3: the known values through this tick's hand-over (the RTL's r_kf
   * with these lanes: its check) */
  case FO_MXK_LO: return static_cast<int>(static_cast<uint32_t>(g_model.khand.k));
  case FO_MXK_HI: return static_cast<int>(static_cast<uint32_t>(g_model.khand.k >> 32));
  case FO_MXV: return static_cast<int>(g_model.khand.sum());
  /* N2b: the routine records in flight and the newest's flags (the RTL's
   * record queue's check) */
  case FO_MREC:
    return g_model.recs.empty() ? 0
				: static_cast<int>(g_model.recs.size()) | (g_model.recs.back().stop ? 256 : 0) |
				    (g_model.recs.back().fix_ssw ? 512 : 0);
  default: return 0;
  }
}

/* G2b: the decode pc for the next tick (after fe68k_tick), for align68k.sv:
 * bits [31:0] the pc, [32] valid (decode is in the 68k stream: running, not
 * in a millicode routine) */
extern "C" void fe68k_gd_cmd(uint32_t *v) {
  fe68k::model &m = fe68k::g_model;
  m.gd_pc_v = m.running and not m.in_mc;
  m.gd_pc = m.dpc;
  /* D1: bits [34:33] the event (0 hold, 1 take, 2 set), [38:35] its kind */
  int why = (m.dpc_n == 0) ? fe68k::DPE_NONE : m.dpc_why;
  if(why == fe68k::DPE_TAKE and (m.dpc_n != 1 or m.dpc_take_n != 1 or not m.dpc_take_chk)) {
    why = fe68k::DPE_UNCLEAN;
  }
  const uint32_t ev = (why == fe68k::DPE_NONE) ? 0u : (why == fe68k::DPE_TAKE) ? 1u : 2u;
  ++fe68k::g_stats.dp_ev[why];
  m.dpc_n = 0;
  m.dpc_take_n = 0;
  m.dpc_take_chk = false;
  v[0] = m.dpc;
  v[1] = (m.gd_pc_v ? 1u : 0u) | (ev << 1) | (static_cast<uint32_t>(why) << 3) | ((m.own_now & 127u) << 7);
  m.gd_sent[0] = m.gd_now;
  m.own_sent = m.own_now;
  m.why_sent = m.why_now;
  m.h2_dpc_sent = m.h2_dpc_now;
  m.h2_rlen_sent = m.h2_rlen_now;
  m.why_now = fe68k::H2_WHY_NONE;
  m.gd_now = fe68k::model::gd_rec();
}

/* G2a / G2b: align68k.sv's window and gdec68k.sv's answer (before
 * fe68k_tick) for the last tick's decode pc: when decode took a 68k
 * instruction at that pc last tick, the window must be its run's first bytes
 * (n of them, the run up to 22), and a length, route and class the decoder
 * claims (known) must be decode's (an out-of-slice instruction's length is
 * decode's business only: decode stops there; with a full-format index word
 * (full), a PLA flow and a long one are the flow expansion's choice, one
 * route here).  FE68K_GD_LAX=1: counted, not fatal */
static uint32_t gd_bits(const uint32_t *v, int lsb, int w) {
  uint64_t x = 0;
  for(int i = 0; i < w; i++) {
    x |= static_cast<uint64_t>((v[(lsb + i) / 32] >> ((lsb + i) % 32)) & 1u) << i;
  }
  return static_cast<uint32_t>(x);
}
/* G2c: rec68k.sv's record for the same instruction (rec: {op, w[63:0], npc,
 * rec_v, rec_cls[2:0], rec_tk, rec_tgt, dtgt_v, dtgt}, MSB first from bit
 * 181): a PLA record's body must be the one decode hands dec68k, and the
 * prediction lookup and a direct branch's target decode's */
static void gd_rec_check(const fe68k::model::gd_rec &r, const uint32_t *rec, const uint32_t *ver, bool lax) {
  const uint32_t dtgt = gd_bits(rec, 0, 32), rtgt = gd_bits(rec, 33, 32), npc = gd_bits(rec, 70, 32);
  const bool dtgt_v = gd_bits(rec, 32, 1) != 0, rtk = gd_bits(rec, 65, 1) != 0, rv = gd_bits(rec, 69, 1) != 0;
  const int rcls = static_cast<int>(gd_bits(rec, 66, 3));
  const uint16_t op = static_cast<uint16_t>(gd_bits(rec, 166, 16));
  uint16_t w[4];
  for(int i = 0; i < 4; i++) {
    w[i] = static_cast<uint16_t>(gd_bits(rec, 102 + 16 * i, 16));
  }
  std::string bad;
  if(r.pla) {
    ++fe68k::g_stats.gd_recs;
    if(op != r.op or npc != r.npc or w[0] != r.pw[0] or w[1] != r.pw[1] or w[2] != r.pw[2] or w[3] != r.pw[3]) {
      char t[200];
      snprintf(t, sizeof(t), " record rtl %04x %04x %04x %04x %04x npc %08x, model %04x %04x %04x %04x %04x npc %08x;", op,
	       w[0], w[1], w[2], w[3], npc, r.op, r.pw[0], r.pw[1], r.pw[2], r.pw[3], r.npc);
      bad += t;
    }
  }
  if(r.pv) {
    ++fe68k::g_stats.gd_preds;
    if(rv != r.have_rec or (rv and (rcls != r.rcls or rtk != r.tk or rtgt != r.tgt))) {
      char t[200];
      snprintf(t, sizeof(t), " prediction rtl %d cls %d tk %d tgt %08x, model %d cls %d tk %d tgt %08x;", rv ? 1 : 0, rcls,
	       rtk ? 1 : 0, rtgt, r.have_rec ? 1 : 0, r.rcls, r.tk ? 1 : 0, r.tgt);
      bad += t;
    }
    if(r.direct) {
      ++fe68k::g_stats.gd_dtgts;
      if(not dtgt_v or dtgt != r.dtgt) {
	char t[120];
	snprintf(t, sizeof(t), " direct target rtl %d %08x, model %08x;", dtgt_v ? 1 : 0, dtgt, r.dtgt);
	bad += t;
      }
    }
  }
  /* R3: the verify stage's decision, where decode made one (the branch path) */
  if(r.pv) {
    ++fe68k::g_stats.vf_checked;
    const bool rts = gd_bits(ver, 0, 1), ind = gd_bits(ver, 1, 1), pht = gd_bits(ver, 2, 1), btb = gd_bits(ver, 3, 1);
    const int slot = static_cast<int>(gd_bits(ver, 4, 3)), frec = static_cast<int>(gd_bits(ver, 7, 5));
    const bool bogus = gd_bits(ver, 12, 1);
    const int hop = static_cast<int>(gd_bits(ver, 13, 2));
    const bool incl = gd_bits(ver, 15, 1);
    const uint32_t rtgt = gd_bits(ver, 16, 32);
    const bool rtk = gd_bits(ver, 48, 1), rsv = gd_bits(ver, 49, 1);
    const int bi = static_cast<int>(gd_bits(ver, 50, 2));
    const uint32_t ptgt = gd_bits(ver, 52, 32);
    const bool pred = gd_bits(ver, 84, 1), direct = gd_bits(ver, 85, 1);
    const int cls = static_cast<int>(gd_bits(ver, 86, 3));
    bool ok = cls == r.vcls and bogus == r.vbogus and rsv == r.rs_v;
    if(r.vcls != fe68k::BC_NONE) {
      ok = ok and direct == r.vdirect and pred == r.vpred and ptgt == r.vptgt;
      ok = ok and frec == (r.n_frec & 31) and slot == r.n_slot and btb == r.n_btb and pht == r.n_pht and ind == r.n_ind and
	   rts == r.n_rts;
    }
    if(rsv and r.rs_v) {
      ok = ok and bi == r.rs_bi and rtk == r.rs_tk and (not rtk or rtgt == r.rs_tgt) and incl == r.rs_incl and hop == r.rs_hop;
    }
    if(not ok) {
      ++fe68k::g_stats.vf_wrong;
      char t[400];
      snprintf(t, sizeof(t), " verify rtl cls %d direct %d pred %d ptgt %08x bogus %d rs %d bi %d tk %d tgt %08x incl %d hop %d "
	       "note %d/%d btb %d pht %d ind %d rts %d; model cls %d direct %d pred %d ptgt %08x bogus %d rs %d bi %d tk %d tgt %08x "
	       "incl %d hop %d note %d/%d btb %d pht %d ind %d rts %d;", cls, direct, pred, ptgt, bogus, rsv, bi, rtk, rtgt, incl, hop,
	       frec, slot, btb, pht, ind, rts, r.vcls, r.vdirect, r.vpred, r.vptgt, r.vbogus, r.rs_v, r.rs_bi, r.rs_tk, r.rs_tgt,
	       r.rs_incl, r.rs_hop, r.n_frec & 31, r.n_slot, r.n_btb, r.n_pht, r.n_ind, r.n_rts);
      bad += t;
    }
  }
  if(bad.empty()) {
    return;
  }
  ++fe68k::g_stats.gd_rec_wrong;
  if(not lax or fe68k::g_stats.gd_rec_wrong <= 40) {
    fprintf(stderr, "fe68k: REC MISMATCH %08x:%s\n", r.pc, bad.c_str());
  }
  if(not lax) {
    abort();
  }
}

extern "C" void fe68k_gd_rsp(int v, int known, int full, int len, int route, int cls, int n, const uint32_t *win,
			     const uint32_t *rec, const uint32_t *ver) {
  fe68k::model &m = fe68k::g_model;
  const fe68k::model::gd_rec &r = m.gd_sent[0];
  if(not r.v) {
    return;
  }
  if(not r.chk) {
    ++fe68k::g_stats.gd_skip;
    return;
  }
  static const bool lax = getenv("FE68K_GD_LAX") != nullptr;
  uint8_t wb[22];
  for(int i = 0; i < 22; i++) {
    const int lsb = 175 - 8 * i - 7;
    wb[i] = static_cast<uint8_t>(win[lsb / 32] >> (lsb % 32));
  }
  bool win_ok = (v != 0) and (n == r.n);
  for(int i = 0; i < r.n and win_ok; i++) {
    win_ok = (wb[i] == r.b[i]);
  }
  if(not win_ok) {
    ++fe68k::g_stats.gd_win_wrong;
    if(not lax or fe68k::g_stats.gd_win_wrong <= 20) {
      fprintf(stderr, "fe68k: ALIGN MISMATCH %08x: rtl v %d n %d:", r.pc, v, n);
      for(int i = 0; i < n; i++) {
	fprintf(stderr, "%s%02x", (i & 1) ? "" : " ", wb[i]);
      }
      fprintf(stderr, ", model n %d:", r.n);
      for(int i = 0; i < r.n; i++) {
	fprintf(stderr, "%s%02x", (i & 1) ? "" : " ", r.b[i]);
      }
      fprintf(stderr, "\n");
    }
    if(not lax) {
      abort();
    }
    return;
  }
  ++fe68k::g_stats.gd_checked;
  /* (the record former uses the decoder's length: checked where it is
   * decode's) */
  if(known and static_cast<uint32_t>(len) == r.len) {
    gd_rec_check(r, rec, ver, lax);
  }
  if(not known) {
    ++fe68k::g_stats.gd_unknown;
    return;
  }
  /* H1: the ROM's pla bit against decode's pla_shape, where decode reached
   * it (a PLA or long flow); elsewhere (millicode, out of the slice, an
   * exception) it must be clear but for an MA re-run's split stop */
  {
    const bool rpla = gd_bits(rec, 182, 1) != 0;
    fe68k::stats_t &S = fe68k::g_stats;
    if(r.ps_v and static_cast<uint32_t>(len) == r.len) {
      ++S.h1_checked;
      S.h1_pla += r.ps ? 1 : 0;
      if(r.ps and not rpla) {
	++S.h1_miss;
	static int shown = 0;
	if(shown++ < 20) {
	  fprintf(stderr, "fe68k: H1 MISS %08x: opword %02x%02x is a PLA record, the ROM's pla bit is clear\n", r.pc,
		  r.b[0], r.b[1]);
	}
      }
      if(rpla and not r.ps) {
	++S.h1_wrong;
	if(not lax or S.h1_wrong <= 40) {
	  fprintf(stderr, "fe68k: H1 MISMATCH %08x:", r.pc);
	  for(int i = 0; i < r.n; i += 2) {
	    fprintf(stderr, " %02x%02x", r.b[i], (i + 1 < r.n) ? r.b[i + 1] : 0);
	  }
	  fprintf(stderr, ": the ROM's pla bit is set, decode's flow is not a PLA record\n");
	}
	if(not lax) {
	  abort();
	}
      }
    }
    else if(not r.ps_v and rpla) {
      ++S.h1_off;
    }
  }
  const bool len_ok = (static_cast<uint32_t>(len) == r.len) or (route == fe68k::PDR_OUT and r.route == fe68k::PDR_OUT);
  const bool pla_long = full and (route == fe68k::PDR_PLA or route == fe68k::PDR_LONG) and
			(r.route == fe68k::PDR_PLA or r.route == fe68k::PDR_LONG);
  fe68k::g_stats.gd_full += full ? 1 : 0;
  if(len_ok and (route == r.route or pla_long) and cls == r.cls) {
    return;
  }
  ++fe68k::g_stats.gd_wrong;
  if(not lax or fe68k::g_stats.gd_wrong <= 40) {
    fprintf(stderr, "fe68k: GD MISMATCH %08x:", r.pc);
    for(int i = 0; i < r.n; i += 2) {
      fprintf(stderr, " %02x%02x", r.b[i], (i + 1 < r.n) ? r.b[i + 1] : 0);
    }
    fprintf(stderr, " (%d bytes): rtl len %d route %s class %s, decode len %u route %s class %s\n", r.n, len,
	    fe68k::PDR_NAMES[route & 3], fe68k::PD_NAMES[cls % fe68k::PD_NUM], r.len, fe68k::PDR_NAMES[r.route & 3],
	    fe68k::PD_NAMES[r.cls % fe68k::PD_NUM]);
  }
  if(not lax) {
    abort();
  }
}

/* H2 (FE68K.md "H"): the RTL's take this cycle (fe.sv w_h2_take, after
 * fe68k_gd_rsp, before the tick) against the model's last tick, which
 * decoded the same instruction a cycle earlier.  terms: bit 0 the take, 1
 * the general decoder answered, 2 known, 3 the pla bit, 4 a decode pc, 5
 * room in the raw instruction queue, 6 a restart this cycle, 7 the model's
 * own bits nonzero, 8 a queue clear, 9 a restart's first cycle, 10 its
 * second; E1's: 11 the millicode route, 12 the entry ROM's routine, 13 10
 * bytes in the window, 14 a fault end, 15 its take, 16 two free entries.  pc: the decoder's pc (r_gd_pc2).  The RTL's own reasons
 * for a PLA record the model took and it did not, and the model's for one
 * the RTL took and it did not, are counted (fe68k.hh h2_*) */
extern "C" void fe68k_h2(int terms, int pc) {
  fe68k::model &m = fe68k::g_model;
  /* E3: a plain word the last tick left, not taken this cycle: the RTL's
   * first reason (fe.sv terms 18-23) */
  if(m.leave_e3 and not m.e3_took) {
    static const int order[6] = {23, 18, 22, 21, 20, 19};
    int k = 6;
    for(int i = 0; i < 6 and k == 6; i++) {
      const int b = order[i];
      const bool hit = (b == 21 or b == 22) ? not((terms >> b) & 1) : ((terms >> b) & 1);
      k = hit ? i : 6;
    }
    ++fe68k::g_stats.e3_miss[k];
  }
  m.e3_took = false;
  m.h2_last_terms = terms;
  m.h2_last_pc = static_cast<uint32_t>(pc);
  fe68k::stats_t &S = fe68k::g_stats;
  const bool rt = (terms & 1) != 0, mt = (m.why_sent == fe68k::H2_WHY_PLA);
  const bool same_pc = (static_cast<uint32_t>(pc) == m.h2_dpc_sent);
  if(not rt and not mt) {
    return;
  }
  if(rt and mt and same_pc) {
    ++S.h2_both;
    return;
  }
  if(rt) {
    /* the RTL took, the model did not (or took at another pc) */
    const int w = same_pc ? m.why_sent : fe68k::H2_WHY_N;
    ++S.h2_rtl_only[w];
    S.h2_bytes_short += (w == fe68k::H2_WHY_BYTES and m.h2_rlen_sent < 4) ? 1 : 0;
    static int shown = 0;
    if(w != fe68k::H2_WHY_QROOM and w != fe68k::H2_WHY_LEAVE and w != fe68k::H2_WHY_BYTES and shown++ < 20) {
      fprintf(stderr, "fe68k: H2 RTL-ONLY %08x (model at %08x): the model's decode %s (its run %d bytes), own %02x\n", pc,
	      m.h2_dpc_sent, (w < fe68k::H2_WHY_N) ? fe68k::H2_WHY_NAMES[w] : "was at another pc", m.h2_rlen_sent,
	      m.own_sent);
    }
    return;
  }
  /* the model took a PLA record, the RTL did not: its first reason */
  int k;
  if(not(terms & 16) or not same_pc) {
    k = 0;   /* no decode pc, or another */
  }
  else if(terms & 64) {
    k = 1;   /* a restart: the model's take is a wrong path's, which dec68k drops */
    S.h2_rs[0] += (terms & 256) ? 1 : 0;
    S.h2_rs[1] += (terms & 512) ? 1 : 0;
    S.h2_rs[2] += (terms & 1024) ? 1 : 0;
  }
  else if(not(terms & 2) or not(terms & 4)) {
    k = 2;   /* the decoder did not know it */
  }
  else if(not(terms & 8)) {
    k = 3;   /* the pla bit */
  }
  else if(terms & 128) {
    k = 4;   /* the model owns the pc */
    for(int b = 0; b < fe68k::H2_OWN_N; b++) {
      if(m.own_sent & (1u << b)) {
	++S.h2_own[b];
	S.h2_queue_room += (b == 0 and (terms & 32)) ? 1 : 0;
	break;
      }
    }
  }
  else if(not(terms & 32)) {
    k = 5;   /* no room in the raw queue */
  }
  else {
    k = 6;
  }
  ++S.h2_model_only[k];
  static int shown = 0;
  if((k == 2 or k == 3 or k == 6) and shown++ < 20) {
    fprintf(stderr, "fe68k: H2 MODEL-ONLY %08x: terms %02x\n", pc, terms);
  }
}

/* H3: the RTL took the PLA record at pc (fe.sv w_take, before
 * fe68k_dp / fe68k_gd_rsp / fe68k_tick): the model follows it */
extern "C" void fe68k_h3(int pc, int next, int bpu, int br, int tag_lo, int tag_hi, int kind) {
  fe68k::g_model.h3_follow(static_cast<uint32_t>(pc), static_cast<uint32_t>(next), bpu, br != 0,
			   (static_cast<uint64_t>(static_cast<uint32_t>(tag_hi)) << 32) | static_cast<uint32_t>(tag_lo),
			   kind);
}

/* E2: the RTL millicode ROM's read (fe.sv, before fe68k_tick): v, the
 * address read (the last tick's FO_MPC_NEXT), its word and the next */
extern "C" void fe68k_mc_words(int v, int a, int w0, int w1) {
  fe68k::model &m = fe68k::g_model;
  m.e2_v = v != 0;
  m.e2_a = static_cast<uint32_t>(a);
  m.e2_w[0] = static_cast<uint32_t>(w0);
  m.e2_w[1] = static_cast<uint32_t>(w1);
}

/* N7c: gen_ild68k's entry points: 0 the exception routine, 1 the interrupt routine */
extern "C" int fe68k_mc_ep(int which) {
  /* (N8: 2 RTE's routine, 3 the uncached move's) */
  /* (N8c: 4 divw, 5 get_ext, 6 dbcc, 7 trap) */
  const uint32_t e = (which == 0) ? MC_EP_EXCEPTION : (which == 1) ? MC_EP_INTERRUPT : (which == 2) ? fe68k::MC_SYM_rte
		     : (which == 3) ? fe68k::MC_SYM_unc_move : (which == 4) ? fe68k::MC_SYM_divw
		     : (which == 5) ? fe68k::MC_SYM_get_ext : (which == 6) ? fe68k::MC_SYM_dbcc : fe68k::MC_SYM_trap;
  return static_cast<int>(MC_BASE + e);
}

/* N8: the default routine of XSEL index idx's opword (its MC_ENTRY: the
 * flow when the extension word picks no variant), -1 past the last index */
extern "C" int fe68k_xdef_entry(int idx) {
  for(int op = 0; op < 65536; op++) {
    if(fe68k::flows::XSEL_INDEX[op] == idx) {
      return (MC_ENTRY[op] >= 0) ? static_cast<int>(MC_BASE + static_cast<uint32_t>(MC_ENTRY[op])) : 0;
    }
  }
  return -1;
}

/* N7c: gen_ild68k's gfault bit for ROM word i: a gfault / gfaultr the RTL
 * lowers -- every routine scope that reaches it reaches it with an empty
 * millicode return stack (mc_scope fault_depth = {0}: lower_gfault's rule) */
extern "C" int fe68k_mc_gfault_ok(int i) {
  static std::map<uint32_t, int> ok;
  static bool done = false;
  if(not done) {
    std::set<int32_t> entries;
    for(int op = 0; op < 65536; op++) {
      if(MC_ENTRY[op] >= 0) {
	entries.insert(MC_ENTRY[op]);
      }
    }
    entries.insert(static_cast<int32_t>(MC_EP_EXCEPTION));
    entries.insert(static_cast<int32_t>(MC_EP_INTERRUPT));
    entries.insert(static_cast<int32_t>(fe68k::MC_SYM_unc_move));
    entries.insert(static_cast<int32_t>(fe68k::MC_SYM_divw));
    for(int32_t e : entries) {
      const fe68k::mc_scope_t &sc = fe68k::mc_scope(e);
      for(const auto &kv : sc.fault_depth) {
	const bool good = sc.why.empty() and kv.second == std::set<int>{0};
	ok[kv.first] = (ok.count(kv.first) ? ok[kv.first] : 1) & (good ? 1 : 0);
      }
    }
    done = true;
  }
  const uint32_t a = MC_BASE + 4 * static_cast<uint32_t>(i);
  return ok.count(a) ? ok[a] : 0;
}

/* E3: gen_ild68k's plain bit for ROM word i */
extern "C" int fe68k_mc_plain(int i) {
  uint32_t w = 0;
  return fe68k::mc_read(MC_BASE + 4 * static_cast<uint32_t>(i), w) and fe68k::mc_plain(w);
}

/* M2: gen_ild68k's control class of millicode word i (mc_ctl) */
extern "C" int fe68k_mc_ctl(int i) {
  uint32_t w = 0;
  const uint32_t a = MC_BASE + 4 * static_cast<uint32_t>(i);
  const int c = fe68k::mc_read(a, w) ? fe68k::mc_ctl(w) : 0;
  return (c == fe68k::MCC_EXIT and a == fe68k::MC_SYM_exit + 4) ? fe68k::MCC_EXIT_STOP : c;
}

/* E2: gen_ild68k's millicode ROM image (fe68k_mc.hh MC_IMAGE) */
extern "C" int fe68k_mc_image(int i) {
  uint32_t w = 0;
  return fe68k::mc_read(MC_BASE + 4 * static_cast<uint32_t>(i), w) ? static_cast<int>(w) : 0;
}

/* E1: gen_ild68k's millicode entry ROM word (mce_rom) */
extern "C" int fe68k_mce_rom(int op) {
  return fe68k::mce_rom(static_cast<uint16_t>(op));
}

/* R1: fetch68k.sv's fetch-record table (before fe68k_tick): {head, tail}
 * (5 bits each, wrap bits included), a lookup held for a full table, and a
 * retired index outside [head, tail) -- a record freed under an instruction
 * in flight, or never given (FE68K_FR_LAX=1: counted, not fatal) */
extern "C" void fe68k_fr(int ht, int stall, int bad, int ret) {
  const int head = (ht >> 5) & 31, tail = ht & 31, n = (tail - head) & 31;
  static const bool frt = getenv("FE68K_FR_TRACE") != nullptr;
  if(frt and (ret & 32)) {
    fprintf(stderr, "[FR] tick %llu retire %d table [%d, %d)\n", static_cast<unsigned long long>(fe68k::g_model.f4c_tick),
	    ret & 31, head, tail);
  }
  fe68k::g_stats.fr_max = std::max<uint64_t>(fe68k::g_stats.fr_max, static_cast<uint64_t>(n));
  fe68k::g_stats.fr_stalls += stall ? 1 : 0;
  fe68k::g_stats.fr_occ += static_cast<uint64_t>(n);
  ++fe68k::g_stats.fr_cycles;
  if(bad) {
    ++fe68k::g_stats.fr_bad;
    static const bool lax = getenv("FE68K_FR_LAX") != nullptr;
    if(not lax or fe68k::g_stats.fr_bad <= 20) {
      fprintf(stderr, "fe68k: FREC: a retired uop's record %d is outside the table [%d, %d) (tick %llu)\n", ret & 31, head, tail,
	      static_cast<unsigned long long>(fe68k::g_model.f4c_tick));
    }
    if(not lax) {
      abort();
    }
  }
}

/* R2: decode's note of the branch it took this tick (after fe68k_tick), for
 * trn68k.sv: [31:0] its final predicted target, [36:32] its fetch record,
 * [39:37] its end's parcel in the record's line, [42:40] its class (BC_*),
 * [43] predicted taken, [44] fetch predicted it (a BTB hit, after decode's
 * class check), [45] fetch predicted its direction, [46] indirect (the
 * indirect-target predictor trains), [47] valid, [48] a return (the
 * jump-return table trains on it) */
extern "C" void fe68k_note_cmd(uint32_t *v) {
  fe68k::model &m = fe68k::g_model;
  v[0] = m.note_ptgt;
  v[1] = static_cast<uint32_t>(m.note_frec & 31) | (static_cast<uint32_t>(m.note_slot & 7) << 5) |
	 (static_cast<uint32_t>(m.note_cls & 7) << 8) | (m.note_ppred ? (1u << 11) : 0) | (m.note_btb ? (1u << 12) : 0) |
	 (m.note_pht ? (1u << 13) : 0) | (m.note_ind ? (1u << 14) : 0) | (m.note_v ? (1u << 15) : 0) |
	 (m.note_rts ? (1u << 16) : 0) | (m.gd_now.chk ? (1u << 17) : 0);
  m.note_v = false;
}

/* R2: trn68k.sv's training command for this tick's retired branch (after
 * fe68k_tick, from the core's report and the branch's fetch record): a 68k
 * branch's must be the model's (up); a millicode branch's or a gexit's is the
 * model's alone (FE68K_TRN_LAX=1: counted, not fatal) */
extern "C" void fe68k_trn_chk(int v, int flags, int cls, int end, int target, int ghr_lo, int ghr_hi) {
  fe68k::model &m = fe68k::g_model;
  if(not m.trn_chk) {
    fe68k::g_stats.trn_model += m.trn_v ? 1 : 0;
    return;
  }
  ++fe68k::g_stats.trn_checked;
  const fe68k::model::bp_upd &u = m.trn;
  const bool cond = flags & 1, took = flags & 2, btb = flags & 4, ind = flags & 8, mis = flags & 16;
  const uint64_t ghr = (static_cast<uint64_t>(static_cast<uint32_t>(ghr_hi) & 0xffff) << 32) | static_cast<uint32_t>(ghr_lo);
  bool ok = (v != 0) == m.trn_v;
  if(ok and m.trn_v) {
    ok = cond == u.cond and took == u.took and btb == u.btb and ind == u.ind and static_cast<uint32_t>(end) == u.end;
    ok = ok and (not(u.cond or u.ind) or ghr == (u.ghr & 0xffffffffffffull));
    ok = ok and (not btb or (cls == u.cls and static_cast<uint32_t>(target) == u.target));
    ok = ok and (not ind or (mis == u.mis and static_cast<uint32_t>(target) == u.target));
  }
  if(ok) {
    return;
  }
  ++fe68k::g_stats.trn_wrong;
  static const bool lax = getenv("FE68K_TRN_LAX") != nullptr;
  if(not lax or fe68k::g_stats.trn_wrong <= 40) {
    fprintf(stderr, "fe68k: TRN MISMATCH end %08x: rtl v %d cond %d took %d btb %d ind %d mis %d cls %d target %08x ghr %012llx; "
	    "model v %d cond %d took %d btb %d ind %d mis %d cls %d target %08x ghr %012llx\n", u.end, v, cond, took, btb, ind,
	    mis, cls, target, static_cast<unsigned long long>(ghr), m.trn_v ? 1 : 0, u.cond, u.took, u.btb, u.ind, u.mis, u.cls,
	    u.target, static_cast<unsigned long long>(u.ghr & 0xffffffffffffull));
  }
  if(not lax) {
    abort();
  }
}

/* R3b: this cycle's hand-over to the verify stage (before fe68k_tick): a
 * branch-path resteer fetch68k took from rec68k.sv, or fell back to decode's;
 * a branch note trn68k took from rec68k.sv, or from decode */
/* D1: the RTL's decode pc (fe.sv w_dpc, before fe68k_tick) must be the
 * one the model gave after the last tick (gd_pc), where decode is in the 68k
 * stream; how: 0 held, 1 the verify stage's next pc, 2 a take the general
 * decoder did not know (the model's pc), 3 the model's pc (a set), 4 the
 * core's restart pc.  FE68K_DP_LAX=1: counted, not fatal */
extern "C" void fe68k_dp(int pc, int how) {
  const fe68k::model &m = fe68k::g_model;
  if(not m.gd_pc_v) {
    return;
  }
  static const bool lax = getenv("FE68K_DP_LAX") != nullptr;
  ++fe68k::g_stats.dp_checked;
  ++fe68k::g_stats.dp_how[how & 7];
  if(static_cast<uint32_t>(pc) != m.gd_pc) {
    ++fe68k::g_stats.dp_wrong;
    if(not lax or fe68k::g_stats.dp_wrong <= 40) {
      fprintf(stderr, "fe68k: DECODE PC MISMATCH rtl %08x (how %d), model %08x\n", static_cast<uint32_t>(pc), how, m.gd_pc);
    }
    if(not lax) {
      abort();
    }
  }
}

extern "C" void fe68k_r3(int rs_used, int rs_fb, int note_used, int note_fb) {
  fe68k::g_stats.r3_rs_used += rs_used ? 1 : 0;
  fe68k::g_stats.r3_rs_fb += rs_fb ? 1 : 0;
  fe68k::g_stats.r3_note_used += note_used ? 1 : 0;
  fe68k::g_stats.r3_note_fb += note_fb ? 1 : 0;
}
