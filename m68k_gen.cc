/* m68k_gen: random 68k programs for ooo_core --m68k (m68k_tests/run_m68k.py).
 *
 *   m68k_gen [--cf] --seed S --n N -o prog.hex [--stats stats.txt]
 *
 * Without --cf, straight-line programs (slice S1, below); with --cf, programs
 * with guest control flow (slice S2: gen_cf, at its definition).
 *
 * A program sets every data and address register (MOVE.L / MOVEA.L #imm),
 * then runs N random instructions, then the end opword (BKPT #0,
 * fe68k_scope.hh).  Each instruction is a random opword with random extension
 * words, kept only if
 *   - its flow is in the front end's slice (fe68k_scope.hh s1_scope: the same
 *     check the front end makes, on the real extension words);
 *   - the reference 68040 (q800sim, m68k_ref.hh) runs it with no exception, to
 *     the next instruction (no control flow), with every data access naturally
 *     aligned (the core, as the uisa ISS, stops on a misaligned access; a
 *     68040 does not) and inside a data region (no stores into the code);
 *   - the uisa model of its flow (uisa_model::exec_flow, the flows the core
 *     runs) gives the reference's registers, CCR, pc and stores.  A
 *     disagreement is a flow-versus-68040 difference, not a core bug: it is
 *     counted and reported (--stats), and the instruction is not used.
 * Address registers that wander out of the data regions are set again
 * (MOVEA.L #imm), and one is reloaded every 64 instructions.
 *
 * Memory: data regions [0x1000, 0x8000) (abs.W reaches it) and
 * [0x80000, 0x90000), both filled with random bytes; code from 0x10000.
 *
 * --mmu (W4, FE68K.md "Milestone 2"): the program starts with an MMU
 * prologue (MOVEC to URP, SRP, ITT0 and TC; mmu_tables, below) and its data
 * accesses run translated through identity-mapped tables (4K or 8K pages,
 * by seed).
 *
 * --unc (B0; implies --mmu): one page in four is noncachable (CM 1x).
 *
 * --itlb (W6; implies --mmu): ITT0 stays off, so instruction fetch -- the
 * program, the handlers -- runs translated through the same identity tables
 * (the front end's ITLB).  With --afault, one page break in three is of the
 * code page after the frontier's (invalid or supervisor-only): execution
 * reaches it later, by an opword or by an extension word crossing into it,
 * takes the fetch fault, and h_acc puts it back (from the frame's FA).  Not
 * with --cf (its constructs run code out of emission order).
 *
 * --afault (W5; implies --mmu): the programs take access faults.  Now and
 * then (supervisor state) a page some address register points into is
 * broken -- MOVE.L #d,(slot).L / PFLUSHA: invalid, write-protected or
 * supervisor-only -- and the vector 2 handler (h_acc) records the format 7
 * frame and puts the page's good descriptor back from a shadow table,
 * PFLUSHA, RTE: the instruction runs again (afault_rounds). */
#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <functional>
#include <iostream>
#include <map>
#include <random>
#include <regex>
#include <set>
#include <string>
#include <vector>

#include "fe68k_scope.hh"
#include "m68k_ref.hh"

using namespace uisa_model;

namespace {

const uint32_t MEM_SZ = 1u << 20;
/* millicode instructions (S4) are a few hundred of the ~47000 opwords in the
 * slice: one draw in MC_BIAS is from them */
const uint32_t MC_BIAS = 8;
/* the core's CACR at reset (ooo_core --cacr's default; top.cc sets the
 * reference's to it): MOVEC CACR,Rn reads it (S4) */
const uint32_t CORE_CACR = 0x80008000;
/* --no-mc: no millicode instructions (the S3 programs, byte for byte: no
 * draw is made from the empty millicode pool) */
bool g_no_mc = false;
/* --s4: the S4 scope (no MOVEM, no flow over FLOW_MAX: fe68k_scope.hh
 * scope's s5 = false) and no S5 draws: the S4 programs, byte for byte (the
 * S5 regression baseline, as --no-mc gives the S3 programs) */
bool g_s4 = false;
/* S6 (not --s5 / --s4): exceptions, user state and interrupt safety in the
 * programs.  --s5: the S5 scope (no decode-time exception, no routine that
 * always takes one) and none of the S6 machinery: the S5 programs, byte for
 * byte (the S6 regression baseline) */
bool g_s5 = false;
bool s6() { return not g_s5 and not g_s4; }
/* S5: one random instruction in MOVEM_BIAS is a MOVEM, made (movem_maker),
 * not drawn; in --cf mode one new subroutine in PROLOGUE_BIAS saves and
 * restores registers with a MOVEM prologue / epilogue pair */
const uint32_t MOVEM_BIAS = 12;
/* CAS: one random instruction in CAS_BIAS is a CAS (.B / .W / .L) or CAS2
 * (.W / .L), made: on memory an address register points at, and half the
 * time with Dc set to the operand first (a MOVE.L #, Dn construct), so the
 * compare succeeds; drawn freely, CAS2's address-register extension words
 * and an equal Dc almost never happen */
const uint32_t CAS_BIAS = 48;
/* MOVE16: one random instruction in MOVE16_BIAS is a MOVE16, made: one of
 * the five forms on lines address registers point at (an absolute address is
 * another address register's value, low bits and all), so the lines are in
 * the data regions; drawn freely, an absolute address almost never is */
const uint32_t MOVE16_BIAS = 40;
/* a MOVE16's words: form r % 6 (0-3 the absolute forms, 4-5 (Ax)+,(Ay)+),
 * the absolute address abs; the form's name in *what */
std::vector<uint16_t> move16_words(uint32_t r, uint32_t ax, uint32_t ay, uint32_t abs, std::string *what) {
  const uint32_t form = r % 6;
  static const char *const names[6] = {"(Ay)+,abs", "abs,(Ay)+", "(Ay),abs", "abs,(Ay)", "(Ax)+,(Ay)+", "(Ax)+,(Ay)+"};
  *what = names[form];
  if(form >= 4) {
    if(ax == ay) *what = "(Ax)+,(Ax)+";
    return {static_cast<uint16_t>(0xf620 | ax), static_cast<uint16_t>(0x8000 | (ay << 12))};
  }
  return {static_cast<uint16_t>(0xf600 | (form << 3) | ay), static_cast<uint16_t>(abs >> 16), static_cast<uint16_t>(abs)};
}
/* S6: one random instruction in EXC_BIAS is an opword decode raises an
 * exception for (illegal, unimplemented line F, MOVEM's illegal modes: ~7000
 * opwords, a seventh of the slice, drawn freely they would be one in seven) */
const uint32_t EXC_BIAS = 40;
const uint32_t PROLOGUE_BIAS = 3;
/* the class of a long flow (more than one ICQ instruction), for the stats */
std::string long_class(uint16_t op, const Flow &f) {
  if(f.kind == K_SEQUENCER) return "movem";
  if((op & 0xf8c0) == 0xe8c0) return "bitfield";
  for(int k = 0; k < f.len; k++) {
    if(f.uops[k].op == UISA_PSEUDO_IDX) return "indexed";
  }
  if((op & 0xffc0) == 0x4c40) return "divl";
  return "other";
}
/* CPUSH / CINV: at most one in CACHE_GAP kept instructions (a page or
 * whole-cache push walks the L1D and the L2, tens of thousands of cycles;
 * drawn freely they were ~80% of a program's cycles) */
const uint64_t CACHE_GAP = 100;
uint64_t g_kept = 0, g_last_cache = 0;
bool cache_op(uint16_t op) { return (op & 0xff00) == 0xf400; }
/* the millicode candidates by routine: a draw picks a routine, then one of
 * its opwords (the routines' opword counts differ by 100x) */
struct mc_pool {
  std::map<int32_t, std::vector<uint16_t>> by;
  std::vector<int32_t> keys;
  void add(int32_t e, uint16_t op) {
    if(by[e].empty()) keys.push_back(e);
    if(std::find(by[e].begin(), by[e].end(), op) == by[e].end()) by[e].push_back(op);
  }
  bool empty() const { return keys.empty(); }
  uint16_t draw(std::mt19937_64 &r) {
    for(;;) {
      const std::vector<uint16_t> &v = by[keys[r() % keys.size()]];
      const uint16_t op = v[r() % v.size()];
      if(cache_op(op) and g_kept < g_last_cache + CACHE_GAP) {
	continue;   /* (machine_gate: not yet) */
      }
      return op;
    }
  }
};
const uint32_t CODE = 0x10000;
const uint32_t R1_LO = 0x1000, R1_HI = 0x8000, R2_LO = 0x80000, R2_HI = 0x90000;
std::vector<uint8_t> g_mem(MEM_SZ, 0);

/* ---- --mmu (W4): translated data accesses ----
 * The image holds 68040 tables at TBL_LO that map all of memory (1 MB) one
 * to one: one root table (URP = SRP), one pointer table, four page tables
 * of 4K pages (or 8K pages, TC.P, for an odd seed).  Each page descriptor
 * gets a random cachable mode (CM 00 / 01), random U1 / U0 / G bits, M
 * already set now and then, and one in eight is reached through an indirect
 * descriptor; no page is invalid, write-protected or supervisor-only (W4
 * runs no access faults).  The prologue enables ITT0 over region 0x00 for
 * program space (the core's I side is untranslated until W6, and the
 * reference must then not walk for its fetches), then TC.E.  The machine
 * gate still rejects random MOVECs to TC / TTRs / URP / SRP; PFLUSH and
 * PTEST stay in the programs.  The reference's table walks read the tables
 * (gen_bus, not a violation) and write U / M into g_mem directly; the image
 * carries the tables as they started (g_tbl0). */
bool g_mmu = false;
/* --mmu: the reference whose translation the uisa model's probes take
 * (PTEST: q800sim's MMUSR, TTRs and table walk; nothing written) */
m68k_ref *g_probe_ref = nullptr;
bool g_mmu_setup = false;   /* the prologue's MOVECs pass the machine gate */
const uint32_t TBL_LO = 0xf0000;
/* --afault: the shadow table of good page descriptors follows the tables */
const uint32_t TBL_PGT = TBL_LO + 0x400, TBL_SHADOW = 0xf2000;
uint32_t TBL_HI = 0xf2000;
bool g_afault = false;
/* --unc (B0; implies --mmu): one page descriptor in four gets a noncachable
 * mode (CM 10 / 11), so the core's flows make uncached accesses there (a
 * serialized re-run, FE68K.md B0).  Without --unc no draw is added: the --mmu
 * and --afault programs are unchanged */
bool g_unc = false;
bool g_itlb = false;   /* W6: --itlb */
bool g_cf = false;     /* --cf (gen_cf): no code-page breaks (W6) */
/* --misalign (MA, FE68K.md): misaligned data accesses.  The reference and the
 * flow model take them (no "misaligned read / write" rejection), address
 * registers are set to misaligned addresses half the time (mis_addr: an odd
 * or 2 mod 4 offset, the end of a 16-byte line, the end of a 4K page), and
 * displacements may be odd.  a7 stays even (an odd stack pointer is an
 * address error on the 68040's exception stacking: out).  Without
 * --misalign no draw is added: every other mode's programs are unchanged */
bool g_misalign = false;
/* FP1 --fp: FPU instructions (fp_maker: made, not drawn), FP registers with
 * interesting values and the FPCR's modes.  Without it no draw is added and
 * the coprocessor-1 opwords stay out of the pools (their routines are in the
 * slice since FP1; before it they had none): every other mode's programs are
 * unchanged. */
bool g_fp = false;
bool cp1(uint32_t op) { return (op & 0xfe00) == 0xf200; }
/* --afault: a write to the page tables is allowed (the breaker's store, the
 * handler's fix) */
bool g_allow_tbl = false;
std::vector<uint8_t> g_tbl0;
uint32_t g_mmu_tc = 0;
bool in_tbl(uint32_t a, int n) { return a >= TBL_LO and static_cast<uint64_t>(a) + static_cast<uint64_t>(n) <= TBL_HI; }
void put32(uint32_t a, uint32_t v) {
  for(int i = 0; i < 4; i++) g_mem[a + i] = static_cast<uint8_t>(v >> (24 - 8 * i));
}
void mmu_tables(uint64_t seed) {
  std::mt19937_64 r(seed ^ 0x6d6d7534ull);
  const bool p8k = (seed & 1) != 0;
  const uint32_t pg = p8k ? 0x2000 : 0x1000, npg = 0x40000 / pg, tsz = npg * 4;
  const uint32_t root = TBL_LO, ptr = TBL_LO + 0x200, pgt = TBL_LO + 0x400, ind = TBL_LO + 0x1000;
  put32(root, ptr | 2);
  for(uint32_t k = 0; k < 4; k++) put32(ptr + 4 * k, (pgt + tsz * k) | 2);
  uint32_t nind = 0;
  for(uint32_t j = 0; j < 4 * npg; j++) {
    uint32_t d = j * pg | 1 | ((r() & 1) << 5) | ((r() % 4 == 0) ? 0x10 : 0) | (static_cast<uint32_t>(r() & 7) << 8);
    if(g_unc and r() % 4 == 0) {
      d = (d & ~0x60u) | ((2u | static_cast<uint32_t>(r() & 1)) << 5);
    }
    if(r() % 8 == 0 and nind < 0x400) {
      put32(ind + 4 * nind, d);
      d = (ind + 4 * nind) | 2;
      ++nind;
    }
    put32(pgt + 4 * j, d);
  }
  g_mmu_tc = p8k ? 0xc000 : 0x8000;
  if(g_afault) {
    /* the shadow: every page descriptor slot's good value (h_acc copies it back) */
    TBL_HI = TBL_SHADOW + 4 * 4 * npg;
    for(uint32_t j = 0; j < 4 * npg; j++) {
      for(int i = 0; i < 4; i++) g_mem[TBL_SHADOW + 4 * j + i] = g_mem[pgt + 4 * j + i];
    }
  }
  g_tbl0.assign(g_mem.begin() + TBL_LO, g_mem.begin() + TBL_HI);
}
/* --afault: the page size, and whether the page at a can hold the
 * supervisor stack now (its descriptor in g_mem valid and not write-
 * protected; an S page is fine: the stack is the supervisor's) */
uint32_t pg_size() { return (g_mmu_tc & 0x4000) ? 0x2000 : 0x1000; }
bool stack_page_ok(uint32_t a) {
  if(not g_afault or a >= (1u << 20)) return true;
  const uint32_t slot = TBL_PGT + 4 * (a / pg_size());
  auto rd = [](uint32_t x) {
    return static_cast<uint32_t>((g_mem[x] << 24) | (g_mem[x + 1] << 16) | (g_mem[x + 2] << 8) | g_mem[x + 3]);
  };
  uint32_t d = rd(slot);
  if((d & 3) == 2) d = rd(d & ~3u);
  return ((d & 3) == 1 or (d & 3) == 3) and not(d & 4);
}
/* the prologue: MOVE.L #v,D0 / MOVEC D0,<ctl> for URP, SRP, ITT0, TC */
std::vector<std::vector<uint16_t>> mmu_prologue() {
  std::vector<std::vector<uint16_t>> c;
  const std::pair<uint32_t, uint16_t> regs[] = {{TBL_LO, 0x806}, {TBL_LO, 0x807}, {g_itlb ? 0u : 0x0000c000u, 0x004},
						{g_mmu_tc, 0x003}};
  for(const auto &rv : regs) {
    c.push_back({0x203c, static_cast<uint16_t>(rv.first >> 16), static_cast<uint16_t>(rv.first)});
    c.push_back({0x4e7b, rv.second});
  }
  return c;
}

/* ---- S6: exceptions, user state, interrupt safety ----
 * The vector table is at 0 (VBR stays 0: the core's and the reference's
 * reset value; no MOVEC to VBR is kept), the handlers at HCODE.  Every
 * handler counts in HCNT (abs.W) and the recording ones copy their frame's
 * words there (word moves: a frame's longwords are at word offsets), so the
 * end-of-run memory compare checks the last frame of each kind:
 *   h_skip   illegal (4), privilege (8), line A (10), line F (11): the
 *            stacked pc is the instruction's own: it adds 2 (the generator
 *            puts the next instruction at pc + 2: the opword alone faulted)
 *   h_fmt2   zero divide (5), CHK (6), TRAPV / TRAPcc (7): format 2
 *   h_trap   TRAP #0-#14
 *   h_super  TRAP #15: S set in the stacked SR (back from user state)
 *   h_irq    the autovectors (24-31): counts in ICNT, which the programs
 *            never read (interrupts land at run time, not here), RTE
 *   h_rec    any other vector
 * A kept instruction that takes an exception runs with its handler as one
 * step of the generator: the reference steps through the handler to its
 * RTE, and the next instruction goes at the pc it returns to.
 * Interrupt safety (top.cc --irq-every may interrupt any boundary of any S6
 * program): the interrupt stack pointer (a7 in supervisor state, the ISP in
 * user state) is kept even and at least GUARD bytes into a data region at
 * every boundary, and a read of a byte an interrupt frame may have written
 * since the program last wrote it (one within GUARD below that pointer at a
 * boundary since: g_pt > g_wt) is rejected -- the generator never sees the
 * interrupts, so nothing it keeps may depend on what they write. */
const uint32_t VEC_HI = 0x400;
const uint32_t HCNT = 0x800, HCNT_HI = 0x900;
const uint32_t ICNT = 0x900;
const uint32_t HCODE = 0xc000, HCODE_HI = 0xd000;
const uint32_t GUARD = 128;
uint32_t g_hcode_end = HCODE;
std::vector<uint32_t> g_wt, g_pt;   /* per byte: the boundary of its last program write; the last one an interrupt could have written it at */
uint32_t g_t = 1;
bool in_handler(uint32_t pc) { return pc >= HCODE and pc < HCODE_HI; }
bool fault_vec(int v) { return v == 4 or v == 8 or v == 10 or v == 11; }

/* (64-bit ends: an address near 2^32 must not wrap into a region) */
bool in_range(uint32_t a, int n, uint32_t lo, uint32_t hi) {
  return a >= lo and static_cast<uint64_t>(a) + static_cast<uint64_t>(n) <= hi;
}
bool in_data(uint32_t a, int n) {
  return in_range(a, n, R1_LO, R1_HI) or in_range(a, n, R2_LO, R2_HI);
}
/* --cf: JSR (A7) / d16(A7) (cf_gen::a7_jsr): the junk words before the
 * routine, where the return address is pushed (code, never executed) */
uint32_t g_jw_lo = 0, g_jw_hi = 0;
bool in_jw(uint32_t a, int n) { return in_range(a, n, g_jw_lo, g_jw_hi); }
/* --cf: constant pools in the code, readable by d16(PC) loads */
std::vector<std::pair<uint32_t, uint32_t>> g_pools;
bool in_pool(uint32_t a, int n) {
  for(const auto &p : g_pools) {
    if(in_range(a, n, p.first, p.second)) {
      return true;
    }
  }
  return false;
}
/* --cf: the data writes, for a rollback (address, old byte) */
std::vector<std::pair<uint32_t, uint8_t>> g_undo;
bool aligned(uint32_t a, int n) { return (a & static_cast<uint32_t>(n - 1)) == 0; }
/* --misalign: a (4-aligned, in a data region) moved, half the time, to a
 * misaligned address in its page: an offset 1-3, the last bytes of its
 * 16-byte line, or the last bytes of its 4K page (accesses there cross into
 * the next page) */
uint32_t mis_addr(uint32_t a, std::mt19937_64 &r) {
  switch(r() % 6) {
  case 0: return a + 1 + static_cast<uint32_t>(r() % 3);
  case 1: return (a & ~15u) + 13 + static_cast<uint32_t>(r() % 3);
  case 2: return (a & ~0xfffu) + 0xffd + static_cast<uint32_t>(r() % 3);
  default: return a;
  }
}

/* the reference's bus: reads see this instruction's writes; writes wait for
 * the instruction to be kept */
struct gen_bus : m68k_bus {
  std::map<uint32_t, uint8_t> pend;
  /* --afault: the writes of the instruction's faulting attempts and their
   * handler runs (afault_rounds): seen by reads, kept with the instruction */
  std::map<uint32_t, uint8_t> pend0;
  uint32_t ilo = 0, ihi = 0;   /* the instruction's own bytes (its fetches) */
  uint32_t fetch_end = 0;      /* the end of the highest of them read */
  /* --cf: the return addresses' stack window, written only by the calls */
  uint32_t prot_lo = 0, prot_hi = 0;
  bool allow_prot = false;
  bool violation = false;
  std::string why;
  /* S6: an exception frame's longwords are at word offsets (the reference
   * makes 32-bit accesses there, the core pairs of word accesses: uisa
   * exception.s), so a word-aligned longword access is noted (mis) rather
   * than flagged, and the caller allows exactly the frame's (check_mis); a
   * handler reads and writes its counters (HCNT); the vector table is
   * readable */
  bool exc_ok = false, in_hnd = false;
  struct mis_t {
    uint32_t a;
    bool w;
  };
  std::vector<mis_t> mis;
  uint8_t byte(uint32_t a) const {
    auto it = pend.find(a);
    if(it != pend.end()) return it->second;
    auto it0 = pend0.find(a);
    return it0 != pend0.end() ? it0->second : g_mem[a];
  }
  bool frame_ok(uint32_t pa, int size, bool w) {
    if(exc_ok and size == 4 and (pa & 1) == 0) {
      mis.push_back(mis_t{pa, w});
      return true;
    }
    return false;
  }
  bool read(uint32_t pa, int size, uint32_t &v) override {
    v = 0;
    const bool fetch = in_range(pa, size, ilo, ihi);
    if(fetch and pa + static_cast<uint32_t>(size) > fetch_end) {
      fetch_end = pa + static_cast<uint32_t>(size);
    }
    if(not fetch) {
      const bool s6x = s6() and (in_range(pa, size, 0, VEC_HI) or (in_hnd and in_range(pa, size, HCNT, HCNT_HI)));
      /* data reads only from the data regions: code bytes past the pc are
       * not final while the program is generated */
      if(not in_data(pa, size) and not in_pool(pa, size) and not s6x and not (g_mmu and in_tbl(pa, size)) and
	 not in_jw(pa, size)) {
	/* flagged, not a bus error: the reference then takes no double fault
	 * (--mmu: the tables are read by the reference's walks) */
	violation = true;
	why = "read outside memory";
      }
      if(not aligned(pa, size) and not g_misalign and not frame_ok(pa, size, false)) {
	violation = true;
	why = "misaligned read";
      }
      if(s6() and in_data(pa, size)) {
	for(int i = 0; i < size; i++) {
	  const uint32_t a = pa + static_cast<uint32_t>(i);
	  if(pend.find(a) == pend.end() and pend0.find(a) == pend0.end() and g_pt[a] > g_wt[a]) {
	    violation = true;
	    why = "read of memory an interrupt may have written";
	  }
	}
      }
    }
    for(int i = 0; i < size; i++) {
      v = (v << 8) | (in_range(pa + i, 1, 0, MEM_SZ) ? byte(pa + i) : 0);
    }
    return true;
  }
  bool write(uint32_t pa, int size, uint32_t v) override {
    if(not in_data(pa, size) and not (s6() and in_hnd and in_range(pa, size, HCNT, HCNT_HI)) and
       not in_jw(pa, size) and
       not (g_afault and (in_hnd or g_allow_tbl) and in_range(pa, size, TBL_PGT, TBL_SHADOW))) {
      violation = true;
      why = "write outside the data regions";
      return true;
    }
    if(not aligned(pa, size) and not g_misalign and not frame_ok(pa, size, true)) {
      violation = true;
      why = "misaligned write";
    }
    if(not allow_prot and pa < prot_hi and pa + static_cast<uint32_t>(size) > prot_lo) {
      violation = true;
      why = "write into the return addresses";
    }
    for(int i = 0; i < size; i++) {
      pend[pa + i] = static_cast<uint8_t>(v >> (8 * (size - 1 - i)));
    }
    return true;
  }
  /* --mmu: a U / M update by the reference's walk, at once (not the
   * instruction's: kept even if the instruction is not) */
  bool walk_write(uint32_t pa, int size, uint32_t v) override {
    if(in_tbl(pa, size)) {
      for(int i = 0; i < size; i++) {
	/* (--afault: a descriptor the instruction's handler run rewrote is
	 * still pending: the walk's bits go there, or the commit would drop
	 * them and a rollback restore them) */
	const uint32_t a = pa + static_cast<uint32_t>(i);
	const uint8_t b = static_cast<uint8_t>(v >> (8 * (size - 1 - i)));
	auto it = pend.find(a);
	auto it0 = pend0.find(a);
	if(it != pend.end()) it->second = b;
	else if(it0 != pend0.end()) it0->second = b;
	else g_mem[a] = b;
      }
    }
    return true;
  }
};

/* the uisa model's memory: instruction bytes from the code, loads checked as
 * the reference's, stores kept apart */
std::map<uint32_t, uint8_t> *g_pend0 = nullptr;   /* --afault: the bus's pend0 (the model reads it too) */
struct model_mem : Mem {
  std::map<uint32_t, uint8_t> st;
  bool bad = false;
  std::string why;
  /* the instruction's own bytes: millicode reads extension words past the
   * entry's x2 / x3 from guest program space (ea.s get_ext_mem); the end of
   * the highest such load (it must be inside the instruction's final length) */
  uint32_t ilo = 0, ihi = 0;
  uint32_t load_end = 0;
  uint8_t byte(uint32_t a) const {
    auto it = st.find(a);
    if(it != st.end()) return it->second;
    if(g_pend0 != nullptr) {
      auto it0 = g_pend0->find(a);
      if(it0 != g_pend0->end()) return it0->second;
    }
    return g_mem[a];
  }
  bool ifetch(uint32_t addr, int n, uint32_t &v) override {
    v = 0;
    if(not in_range(addr, n, 0, MEM_SZ)) {
      return false;
    }
    for(int i = 0; i < n; i++) {
      v = (v << 8) | g_mem[addr + i];
    }
    return true;
  }
  bool load(int, uint32_t addr, int n, uint32_t &v) override {
    v = 0;
    if((not in_data(addr, n) and not in_pool(addr, n) and not in_range(addr, n, ilo, ihi) and not in_jw(addr, n) and
	not (s6() and in_range(addr, n, 0, VEC_HI))) or (not aligned(addr, n) and not g_misalign)) {
      bad = true;
      why = "model load outside memory or misaligned";
      return false;
    }
    if(in_range(addr, n, ilo, ihi) and addr + static_cast<uint32_t>(n) > load_end) {
      load_end = addr + static_cast<uint32_t>(n);
    }
    for(int i = 0; i < n; i++) {
      v = (v << 8) | byte(addr + i);
    }
    return true;
  }
  void store(int, uint32_t addr, int n, uint32_t v) override {
    if((not in_data(addr, n) and not in_jw(addr, n) and not (g_allow_tbl and in_range(addr, n, TBL_PGT, TBL_SHADOW))) or
       (not aligned(addr, n) and not g_misalign)) {
      bad = true;
      why = "model store outside the data regions or misaligned";
      return;
    }
    for(int i = 0; i < n; i++) {
      st[addr + i] = static_cast<uint8_t>(v >> (8 * (n - 1 - i)));
    }
  }
  uint32_t probe(int fc, uint32_t addr, bool write) override {
    uint32_t mmusr = 0, pa = 0;
    if(g_mmu and g_probe_ref != nullptr) {
      (void)g_probe_ref->translate(fc, addr, write, true, mmusr, pa);
    }
    return mmusr;
  }
};

struct zero_mem : Mem {
  bool ifetch(uint32_t, int, uint32_t &v) override { v = 0; return true; }
  bool load(int, uint32_t, int, uint32_t &v) override { v = 0; return false; }
  void store(int, uint32_t, int, uint32_t) override {}
  uint32_t probe(int, uint32_t, bool) override { return 0; }
};

/* extension words all w (the candidate lists: an opword whose flow depends on
 * its extension word, e.g. DIVx.L with a 64-bit dividend, bit 10) */
struct const_mem : Mem {
  uint16_t w = 0;
  bool ifetch(uint32_t, int n, uint32_t &v) override {
    v = (n == 4) ? ((static_cast<uint32_t>(w) << 16) | w) : w;
    return true;
  }
  bool load(int, uint32_t, int, uint32_t &v) override { v = 0; return false; }
  void store(int, uint32_t, int, uint32_t) override {}
  uint32_t probe(int, uint32_t, bool) override { return 0; }
};

/* the millicode forms an opword takes with extension bit 10 set (DIVx.L
 * Dr:Dq, a 64-bit dividend: the PLA flows cover only 32-bit ones) */
void add_mc_ext_forms(mc_pool &p) {
  const_mem cm;
  cm.w = 0x0400;
  for(uint32_t op = 0; op < 65536; op++) {
    if(op == fe68k::HALT_OPWORD or cp1(op)) continue;
    const Flow f = select_flow(static_cast<uint16_t>(op), 0x2700, CODE, cm);
    const Flow fu = select_flow(static_cast<uint16_t>(op), 0x0000, CODE, cm);
    int cls = fe68k::BC_NONE;
    if(fe68k::eff_flow(f, fu).kind == K_MILLICODE and
       fe68k::scope(f, fu, true, nullptr, &cls, nullptr, nullptr, true, nullptr, s6()).empty() and
       cls == fe68k::BC_NONE) {
      p.add(fe68k::eff_flow(f, fu).mc_entry, static_cast<uint16_t>(op));
    }
  }
}

/* FP1: the reference's FPU state into a model state (uisa_m68k_state's FP
 * fields): FP0-FP7 as doubles -- exactly, as q800sim's registers always are
 * after an instruction the generator kept (an FMOVEM.X load of a value that is
 * not a double is out of the slice: the model's routine stops) --, FPCR, FPSR,
 * FPIAR and fpused */
bool fp_x2d(uint16_t se, uint64_t m, uint64_t &d) {
  const uint64_t sign = (se & 0x8000) ? (1ull << 63) : 0;
  const uint32_t e = se & 0x7fff;
  if(e == 0x7fff) {
    if(m == 0) { d = sign | 0x7ff0000000000000ull; return true; }
    /* a NaN as from_d stores it: the integer bit set, its payload's upper 52
     * bits, zeros below */
    d = sign | 0x7ff0000000000000ull | ((m >> 11) & 0x000fffffffffffffull);
    return (m >> 63) and !(m & 0x7ff) and (d & 0x000fffffffffffffull) != 0;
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
  const int sh = -1022 - x + 11;
  if(sh >= 64 or (m & ((1ull << sh) - 1))) return false;
  d = sign | (m >> sh);
  return true;
}
void fp_state(const m68k_ref &ref, uisa_m68k_state &s) {
  s.fp_valid = UISA_FP_VALID;
  for(int k = 0; k < 8; k++) {
    uint16_t se;
    uint64_t m;
    ref.fp(k, se, m);
    if(not fp_x2d(se, m, s.fp[k])) {
      s.fp_valid = 0;
      s.fp[k] = 0;
    }
  }
  s.fpcr = ref.fpcr();
  s.fpsr = ref.fpsr();
  s.fpiar = ref.fpiar();
  s.fpused = ref.fpu_null() ? 0 : 1;
}

/* FP1 --fp: FPU instructions, made (the opwords' random draws would be
 * mostly forms the routine stops on).  The kinds:
 *   arith   FPm,FPn (opclass 000) or <ea>,FPn (010) for every opmode the
 *           routine computes (FS* / FD* forms included; FSSQRT / FDSQRT,
 *           square roots since the 68881 rework), every source format but
 *           packed (L S W B from Dn), every memory mode, #imm;
 *   out     FMOVE FPn,<ea> in every format (L W B S to Dn too);
 *   cr      FMOVECR, any ROM offset;
 *   ctl     FMOVE(M) of FPCR / FPSR / FPIAR, Dn / An / memory / #imm;
 *   movem   FMOVEM.X to memory, or a store and the load of the same images
 *           (static and dynamic lists, -(An) / (An)+ / control modes);
 *   cond    FScc, FBcc and FDBcc to their fall-through, FTRAPcc;
 *   save    FSAVE / FRESTORE (-(An) / (An)+ and control modes);
 *   special FMOVE.D / .X / .S #imm of a value from a list (denormals, the
 *           limits, infinities, signed zeros, NaNs, extended values that are
 *           and are not doubles), and FMOVE.L #imm,FPCR (any rounding mode
 *           and precision, enables). */
struct fp_maker {
  std::mt19937_64 &rng;
  std::function<uint32_t(int)> reg;
  std::function<uint32_t()> data_addr;
  std::string last;
  explicit fp_maker(std::mt19937_64 &r) : rng(r) {}
  uint32_t rnd(uint32_t k) { return static_cast<uint32_t>(rng() % k); }
  /* interesting doubles */
  uint64_t special_d() {
    static const uint64_t v[] = {
      0x0000000000000001ull, 0x000fffffffffffffull, 0x0008000000000000ull, 0x0010000000000000ull,
      0x0010000000000001ull, 0x7fefffffffffffffull, 0x7fe0000000000000ull, 0x7ff0000000000000ull,
      0x0000000000000000ull, 0x7ff8000000000000ull, 0x7ff0000000000001ull, 0x7ff4000000000000ull,
      0x7fffffffffffffffull, 0x3ff0000000000000ull, 0x3fe0000000000000ull, 0x4330000000000000ull,
      0x41dfffffffc00000ull, 0x41e0000000000000ull, 0x47efffffe0000000ull, 0x47effffff0000000ull,
      0x3810000000000000ull, 0x380fffffffffffffull, 0x36a0000000000000ull, 0x369fffffffffffffull,
      0x3ff0000000000001ull, 0x3fefffffffffffffull, 0x4000000000000000ull, 0x400921fb54442d18ull,
      0x40c3880000000000ull, 0x3cb0000000000000ull, 0x4130000000000000ull, 0x4070000000000000ull};
    uint64_t x = v[rnd(sizeof v / sizeof v[0])];
    if(rnd(2)) x ^= 0x8000000000000000ull;
    if(rnd(5) == 0) x ^= rnd(4);
    if(rnd(6) == 0) x = rng();
    return x;
  }
  /* an EA for a memory operand of size bytes (or a register): returns
   * (mode, reg) and its extension words */
  bool ea(bool dn_ok, bool imm_ok, int size, int &mode, int &reg, std::vector<uint16_t> &x, bool write) {
    x.clear();
    for(int t = 0; t < 20; t++) {
      const uint32_t k = rnd(12);
      reg = static_cast<int>(rnd(8));
      if(k == 0 and dn_ok) { mode = 0; return true; }
      if(k == 1) { mode = 2; return true; }
      if(k == 2) { mode = 3; return true; }
      if(k == 3) { mode = 4; return true; }
      if(k == 4 or k == 5) {
	mode = 5;
	x.push_back(static_cast<uint16_t>((static_cast<int16_t>(rnd(256)) - 128) & ~3));
	return true;
      }
      if(k == 6) {
	mode = 6;
	const int xn = static_cast<int>(rnd(8));   /* a small data register index: d0-d7 masked */
	(void)xn;
	/* (d8,An,Xn) with Xn = An itself scaled 0: d8 small */
	x.push_back(static_cast<uint16_t>(0x8000 | (reg << 12) | 0x0000 | ((static_cast<int>(rnd(64)) - 32) & 0xfc)));
	/* an index of An.W: An's low half, sign-extended (often far): keep it
	 * only when the sum stays in the data regions (attempt decides) */
	return true;
      }
      if(k == 7 or k == 8) {
	mode = 7;
	reg = 1;
	const uint32_t a = data_addr();
	x.push_back(static_cast<uint16_t>(a >> 16));
	x.push_back(static_cast<uint16_t>(a));
	return true;
      }
      if(k >= 9 and imm_ok and not write) {
	mode = 7;
	reg = 4;
	return true;
      }
    }
    mode = 2;
    reg = static_cast<int>(rnd(8));
    return true;
  }
  void imm_words(int fmt, std::vector<uint16_t> &x) {
    switch(fmt) {
    case 0: case 1: {   /* L S */
      uint32_t v = static_cast<uint32_t>(rng());
      if(fmt == 1 and rnd(2)) {
	static const uint32_t sv[] = {0x00000001, 0x007fffff, 0x00800000, 0x7f7fffff, 0x7f800000, 0x7fc00000,
				      0x7f800001, 0x3f800000, 0x00000000, 0x7fa00000};
	v = sv[rnd(sizeof sv / sizeof sv[0])] ^ (rnd(2) ? 0x80000000u : 0);
      }
      if(fmt == 0 and rnd(3) == 0) v = static_cast<uint32_t>(static_cast<int32_t>(rnd(200)) - 100);
      x.push_back(static_cast<uint16_t>(v >> 16));
      x.push_back(static_cast<uint16_t>(v));
      break;
    }
    case 2: {   /* X */
      uint16_t se;
      uint64_t m;
      const uint32_t k = rnd(5);
      if(k == 0) {
	/* a double's image (exact) */
	const uint64_t d = special_d();
	const uint32_t e = static_cast<uint32_t>(d >> 52) & 0x7ff;
	se = static_cast<uint16_t>(((d >> 63) ? 0x8000 : 0) | (e == 0x7ff ? 0x7fff : e == 0 ? 0 : e - 1023 + 16383));
	m = e == 0 ? (d << 11) : ((1ull << 63) | (d << 11));
      }
      else {
	se = static_cast<uint16_t>(rng());
	const uint32_t r = rnd(4);
	if(r == 0) se = static_cast<uint16_t>((se & 0x8000) | (15360 + rnd(120) - 60));       /* near the double subnormals */
	else if(r == 1) se = static_cast<uint16_t>((se & 0x8000) | (16383 + rnd(2100) - 1050));
	else if(r == 2) se = static_cast<uint16_t>((se & 0x8000) | (16383 + 1020 + rnd(10)));
	m = rng();
	if(rnd(2)) m |= 1ull << 63;
	if(rnd(3) == 0) m = (m & ~0x7ffull) | (rnd(2) ? 0x400 : 0x3ff);
      }
      x.push_back(se);
      x.push_back(0);
      for(int i = 3; i >= 0; i--) x.push_back(static_cast<uint16_t>(m >> (16 * i)));
      break;
    }
    case 5: {   /* D */
      const uint64_t d = rnd(3) ? special_d() : static_cast<uint64_t>(rng());
      for(int i = 3; i >= 0; i--) x.push_back(static_cast<uint16_t>(d >> (16 * i)));
      break;
    }
    case 4: x.push_back(static_cast<uint16_t>(rng())); break;   /* W */
    default: x.push_back(static_cast<uint16_t>(rng() & 0xff)); break;   /* B: a word's low byte */
    }
  }
  static int fmt_size(int fmt) {
    static const int sz[8] = {4, 4, 12, 12, 2, 8, 1, 0};
    return sz[fmt];
  }
  /* the last FMOVEM.X store to an abs.L address the generator kept */
  bool have_st = false, pend_st = false;
  uint32_t st_addr = 0, pend_addr = 0;
  uint8_t st_list = 0, pend_list = 0;
  void kept() {
    if(pend_st) {
      have_st = true;
      st_addr = pend_addr;
      st_list = pend_list;
    }
    pend_st = false;
  }
  /* the instruction at pc: its words in w */
  bool make(std::vector<uint16_t> &w, bool super) {
    w.clear();
    pend_st = false;
    static const uint8_t opms[] = {0x00, 0x01, 0x03, 0x04, 0x18, 0x1a, 0x1e, 0x1f, 0x20, 0x22, 0x23, 0x24, 0x26,
				   0x27, 0x28, 0x38, 0x3a, 0x40, 0x41, 0x44, 0x45, 0x58, 0x5a, 0x5c, 0x5e, 0x60,
				   0x62, 0x63, 0x64, 0x66, 0x67, 0x68, 0x6c};
    std::vector<uint16_t> x;
    int mode, reg;
    const uint32_t k = rnd(100);
    if(k < 40) {
      /* arithmetic */
      const uint8_t opm = opms[rnd(sizeof opms)];
      const int dn = static_cast<int>(rnd(8));
      if(rnd(3) == 0) {
	last = "arith FPm,FPn";
	w = {0xf200, static_cast<uint16_t>((rnd(8) << 10) | (dn << 7) | opm)};
	return true;
      }
      static const int fmts[] = {0, 1, 2, 4, 5, 6, 5, 2};
      const int fmt = fmts[rnd(sizeof fmts / sizeof fmts[0])];
      ea(fmt != 2 and fmt != 5, true, fmt_size(fmt), mode, reg, x, false);
      if(mode == 7 and reg == 4) imm_words(fmt, x);
      static const char *const fn[8] = {"L", "S", "X", "P", "W", "D", "B", "?"};
      last = std::string("arith <ea>.") + fn[fmt] + (mode == 0 ? " Dn" : (mode == 7 and reg == 4) ? " #imm" : " mem");
      w = {static_cast<uint16_t>(0xf200 | (mode << 3) | reg), static_cast<uint16_t>(0x4000 | (fmt << 10) | (dn << 7) | opm)};
      w.insert(w.end(), x.begin(), x.end());
      return true;
    }
    if(k < 52) {
      /* FMOVE FPn,<ea> */
      static const int fmts[] = {0, 1, 2, 4, 5, 6};
      const int fmt = fmts[rnd(sizeof fmts / sizeof fmts[0])];
      ea(fmt != 2 and fmt != 5, false, fmt_size(fmt), mode, reg, x, true);
      static const char *const fn[8] = {"L", "S", "X", "P", "W", "D", "B", "?"};
      last = std::string("fmove out .") + fn[fmt] + (mode == 0 ? " Dn" : " mem");
      w = {static_cast<uint16_t>(0xf200 | (mode << 3) | reg), static_cast<uint16_t>(0x6000 | (fmt << 10) | (rnd(8) << 7))};
      w.insert(w.end(), x.begin(), x.end());
      return true;
    }
    if(k < 56) {
      last = "fmovecr";
      static const uint8_t offs[] = {0x00, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f, 0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36,
				     0x37, 0x38, 0x39, 0x3a, 0x3b, 0x3c, 0x3d, 0x3e, 0x3f};
      const uint8_t off = rnd(8) ? offs[rnd(sizeof offs)] : static_cast<uint8_t>(rnd(128));
      w = {0xf200, static_cast<uint16_t>(0x5c00 | (rnd(8) << 7) | off)};
      return true;
    }
    if(k < 64) {
      /* FMOVE(M) of control registers */
      const uint32_t lst = 1 + rnd(7);
      const bool to_mem = rnd(2);
      const int n = __builtin_popcount(lst);
      const uint32_t r = rnd(6);
      if(n == 1 and r == 0) { mode = 0; reg = static_cast<int>(rnd(8)); }
      else if(lst == 1 and r == 1) { mode = 1; reg = static_cast<int>(rnd(8)); }
      else if(not to_mem and r == 2) { mode = 7; reg = 4; }
      else ea(false, false, 4 * n, mode, reg, x, to_mem);
      if(mode == 7 and reg == 4) {
	for(int i = 0; i < n; i++) {
	  uint32_t v = static_cast<uint32_t>(rng());
	  x.push_back(static_cast<uint16_t>(v >> 16));
	  x.push_back(static_cast<uint16_t>(v));
	}
      }
      last = std::string("fmovem ctl ") + (to_mem ? "out" : "in") + " n=" + std::to_string(n);
      w = {static_cast<uint16_t>(0xf200 | (mode << 3) | reg),
	   static_cast<uint16_t>(0x8000 | (to_mem ? 0x2000 : 0) | (lst << 10))};
      w.insert(w.end(), x.begin(), x.end());
      return true;
    }
    if(k < 72) {
      /* FMOVEM.X: to memory (-(An), control) or from memory ((An)+,
       * control).  A load takes, one time in two, the images the last
       * FMOVEM.X to an abs.L address stored; otherwise random memory
       * (arbitrary extended values, rounded to doubles as q800sim does) */
      if(have_st and rnd(2) == 0) {
	last = "fmovem.x in (stored images)";
	w = {0xf239, static_cast<uint16_t>(0xc000 | (2 << 11) | st_list), static_cast<uint16_t>(st_addr >> 16),
	     static_cast<uint16_t>(st_addr)};
	return true;
      }
      const bool to_mem = rnd(3) != 0;
      const bool dyn = rnd(4) == 0;
      const uint8_t lst = static_cast<uint8_t>(rng());
      ea(false, false, 12, mode, reg, x, to_mem);
      if(to_mem and not dyn and mode == 7 and reg == 1) {
	pend_st = true;
	pend_addr = (static_cast<uint32_t>(x[0]) << 16) | x[1];
	pend_list = lst;
      }
      if(mode == 4 and not to_mem) mode = 3;
      if(mode == 3 and to_mem) mode = 4;
      const int lmode = ((mode == 4) ? 0 : 2) | (dyn ? 1 : 0);
      last = std::string("fmovem.x ") + (to_mem ? "out" : "in") + (dyn ? " dynamic" : "");
      w = {static_cast<uint16_t>(0xf200 | (mode << 3) | reg),
	   static_cast<uint16_t>(0xc000 | (to_mem ? 0x2000 : 0) | (lmode << 11) | (dyn ? (rnd(8) << 4) : lst))};
      w.insert(w.end(), x.begin(), x.end());
      return true;
    }
    if(k < 84) {
      /* conditions, to the fall-through */
      const uint16_t cc = static_cast<uint16_t>(rnd(32));
      const uint32_t r = rnd(5);
      if(r == 0) { last = "fbcc.w"; w = {static_cast<uint16_t>(0xf280 | cc), 2}; return true; }
      if(r == 1) { last = "fbcc.l"; w = {static_cast<uint16_t>(0xf2c0 | cc), 0, 4}; return true; }
      if(r == 2) { last = "fdbcc"; w = {static_cast<uint16_t>(0xf248 | rnd(8)), cc, 2}; return true; }
      if(r == 3) {
	last = "ftrapcc";
	const uint32_t t = rnd(3);
	w = {static_cast<uint16_t>(0xf27a + t), cc};
	if(t == 0) w.push_back(static_cast<uint16_t>(rng()));
	if(t == 1) { w.push_back(static_cast<uint16_t>(rng())); w.push_back(static_cast<uint16_t>(rng())); }
	return true;
      }
      ea(true, false, 1, mode, reg, x, true);
      last = std::string("fscc") + (mode == 0 ? " Dn" : " mem");
      w = {static_cast<uint16_t>(0xf240 | (mode << 3) | reg), cc};
      w.insert(w.end(), x.begin(), x.end());
      return true;
    }
    if(k < 88 and super) {
      const bool save = rnd(2);
      ea(false, false, 4, mode, reg, x, save);
      if(save and mode == 3) mode = 4;
      if(not save and mode == 4) mode = 3;
      last = save ? "fsave" : "frestore";
      w = {static_cast<uint16_t>((save ? 0xf300 : 0xf340) | (mode << 3) | reg)};
      w.insert(w.end(), x.begin(), x.end());
      return true;
    }
    if(k < 94) {
      /* FMOVE.L #imm,FPCR: a rounding mode and precision (and enables) */
      last = "fpcr";
      const uint32_t v = (rnd(4) << 4) | (rnd(4) << 6) | (rnd(3) == 0 ? (rnd(256) << 8) : 0);
      w = {0xf23c, 0x9000, static_cast<uint16_t>(v >> 16), static_cast<uint16_t>(v)};
      return true;
    }
    /* a special value into FPn */
    const int dn = static_cast<int>(rnd(8));
    const uint32_t r = rnd(3);
    const int fmt = (r == 0) ? 5 : (r == 1) ? 2 : 1;
    imm_words(fmt, x);
    last = std::string("special ") + (fmt == 5 ? "D" : fmt == 2 ? "X" : "S");
    w = {0xf23c, static_cast<uint16_t>(0x4000 | (fmt << 10) | (dn << 7))};
    w.insert(w.end(), x.begin(), x.end());
    return true;
  }
};

void put16(uint32_t a, uint16_t v) {
  g_mem[a] = static_cast<uint8_t>(v >> 8);
  g_mem[a + 1] = static_cast<uint8_t>(v);
}

/* ---- S6 ---- */
/* the handlers at HCODE and the vector table at 0 (g_mem) */
void install_handlers() {
  g_wt.assign(MEM_SZ, 0);
  g_pt.assign(MEM_SZ, 0);
  auto emit = [](const std::vector<uint16_t> &w) {
    const uint32_t a = g_hcode_end;
    for(uint16_t x : w) {
      put16(g_hcode_end, x);
      g_hcode_end += 2;
    }
    return a;
  };
  /* move.w (a7) / 2(a7) / 4(a7) / 6(a7) [/ 8(a7) / 10(a7)], <off>.w */
  auto rec = [](uint16_t off, bool fmt2) {
    std::vector<uint16_t> w = {0x31d7, off, 0x31ef, 2, static_cast<uint16_t>(off + 2), 0x31ef, 4,
			       static_cast<uint16_t>(off + 4), 0x31ef, 6, static_cast<uint16_t>(off + 6)};
    if(fmt2) {
      w.insert(w.end(), {0x31ef, 8, static_cast<uint16_t>(off + 8), 0x31ef, 10, static_cast<uint16_t>(off + 10)});
    }
    return w;
  };
  auto cat = [](std::vector<uint16_t> a, const std::vector<uint16_t> &b) {
    a.insert(a.end(), b.begin(), b.end());
    return a;
  };
  const uint16_t C = static_cast<uint16_t>(HCNT);
  const uint32_t h_rec = emit(cat(rec(C + 0x10, false), {0x52b8, C, 0x4e73}));
  const uint32_t h_fmt2 = emit(cat(rec(C + 0x20, true), {0x52b8, static_cast<uint16_t>(C + 4), 0x4e73}));
  const uint32_t h_skip = emit(cat(rec(C + 0x30, false), {0x546f, 4, 0x52b8, static_cast<uint16_t>(C + 8), 0x4e73}));
  const uint32_t h_super = emit(cat(rec(C + 0x40, false), {0x0057, 0x2000, 0x52b8, static_cast<uint16_t>(C + 12), 0x4e73}));
  const uint32_t h_trap = emit(cat(rec(C + 0x50, false), {0x52b8, static_cast<uint16_t>(C + 16), 0x4e73}));
  const uint32_t h_irq = emit({0x52b8, static_cast<uint16_t>(ICNT), 0x4e73});
  /* --afault: h_acc (vector 2, a format 7 frame at 12(a7) once d0-d1 / a0
   * are saved): the PC, format / vector, EA, SSW and FA words to HCNT +
   * 0x60, a count in HCNT + 0x70; the faulting page's descriptor slot
   * (TBL_PGT + 4 * (FA / page)) gets its good value from the shadow table,
   * PFLUSHA, RTE (the instruction runs again) */
  uint32_t h_acc = h_rec;
  if(g_afault) {
    const uint16_t lsr2 = (g_mmu_tc & 0x4000) ? 0xea88 : 0xe888;   /* lsr.l #5 / #4,d0 */
    std::vector<uint16_t> w = {0x48e7, 0xc080};
    const uint16_t offs[8] = {14, 16, 18, 20, 22, 24, 32, 34};
    for(int k = 0; k < 8; k++) w.insert(w.end(), {0x31ef, offs[k], static_cast<uint16_t>(C + 0x60 + 2 * k)});
    w.insert(w.end(), {0x52b8, static_cast<uint16_t>(C + 0x70), 0x202f, 32, 0xe088, lsr2, 0xd080, 0xd080,
		       0x41f9, static_cast<uint16_t>(TBL_SHADOW >> 16), static_cast<uint16_t>(TBL_SHADOW), 0x2230, 0x0800,
		       0x41f9, static_cast<uint16_t>(TBL_PGT >> 16), static_cast<uint16_t>(TBL_PGT), 0x2181, 0x0800,
		       0xf518, 0x4cdf, 0x0103, 0x4e73});
    h_acc = emit(w);
  }
  for(int v = 0; v < 256; v++) {
    const uint32_t h = fault_vec(v) ? h_skip : (v >= 5 and v <= 7) ? h_fmt2 : (v >= 24 and v <= 31) ? h_irq :
		       (v == 47) ? h_super : (v >= 32 and v <= 46) ? h_trap : (v == 2) ? h_acc : h_rec;
    put16(4 * static_cast<uint32_t>(v), static_cast<uint16_t>(h >> 16));
    put16(4 * static_cast<uint32_t>(v) + 2, static_cast<uint16_t>(h));
  }
}
/* the interrupt stack pointer: a7 in supervisor state, else the ISP */
uint32_t isp_of(const m68k_ref &r) { return (r.sr() & 0x2000) ? r.a(7) : r.ctl(13); }
/* an interrupt (levels 1-6: the mask at 7 holds them off) may land here:
 * its frame (and a nested one's) goes below the interrupt stack pointer,
 * which must be even and at least GUARD bytes into a data region */
bool irq_safe(const m68k_ref &r) {
  if((r.sr() & 0x0700) == 0x0700) {
    return true;
  }
  const uint32_t sp = isp_of(r);
  return (sp & 1) == 0 and (in_range(sp - GUARD, static_cast<int>(GUARD), R1_LO, R1_HI) or
			    in_range(sp - GUARD, static_cast<int>(GUARD), R2_LO, R2_HI)) and
    stack_page_ok(sp - GUARD) and stack_page_ok(sp - 1);
}
/* (--afault: and the frames' pages can be written: an interrupt's or an
 * access fault's frame there would be a double fault) */
bool irq_safe_at(uint32_t sp) {
  return (sp & 1) == 0 and (in_range(sp - GUARD, static_cast<int>(GUARD), R1_LO, R1_HI) or
			    in_range(sp - GUARD, static_cast<int>(GUARD), R2_LO, R2_HI)) and
    stack_page_ok(sp - GUARD) and stack_page_ok(sp - 1);
}
/* a boundary: what an interrupt may write from here on */
void mark_poison(const m68k_ref &r) {
  ++g_t;
  if((r.sr() & 0x0700) == 0x0700 or not irq_safe(r)) {
    return;
  }
  const uint32_t sp = isp_of(r);
  for(uint32_t a = sp - GUARD; a < sp; a++) {
    g_pt[a] = g_t;
  }
}
/* S6: a routine with a gfault reached inside a call (mc_scope fault_depth:
 * MOVEC's unknown-control-register path) cannot enter the exception routine
 * on the core (the front end stops there): an exception from such a
 * routine is not kept */
bool exc_routine_ok(const Flow &fe) {
  if(fe.kind != K_MILLICODE) {
    return true;
  }
  for(const auto &kv : fe68k::mc_scope(fe.mc_entry).fault_depth) {
    if(kv.second != std::set<int>{0}) {
      return false;
    }
  }
  return true;
}
/* after a step that may have taken an exception: the word-aligned longword
 * accesses it made must be the frame's (exc: it took one, its frame at the
 * new a7: the pc at +2, a format 2 address at +8), else "" -> why */
std::string check_mis(const gen_bus &bus, bool exc, uint32_t sp) {
  for(const gen_bus::mis_t &m : bus.mis) {
    if(not(exc and m.w and (m.a == sp + 2 or m.a == sp + 8))) {
      return m.w ? "misaligned write" : "misaligned read";
    }
  }
  return "";
}
/* the reference took an exception in this step (it is in a handler): the
 * handler's steps to its RTE, each a boundary.  The vector (from the frame's
 * format / vector word) and the pc it returns to, or 0 (why) */
uint32_t run_handler(m68k_ref &ref, gen_bus &bus, uint64_t &steps, int &vec, std::string &why, bool mis_ok = false) {
  const uint32_t sp = ref.a(7);
  /* the frame was stacked outside memory (a7 wild when the exception hit) */
  if(sp >= MEM_SZ - 8) {
    why = "an exception frame outside memory";
    return 0;
  }
  vec = ((bus.byte(sp + 6) << 8 | bus.byte(sp + 7)) & 0xfff) / 4;
  bus.in_hnd = true;
  for(int k = 0; k < 24 and in_handler(ref.pc()) and why.empty(); k++) {
    if(not irq_safe(ref)) {
      why = "the interrupt stack pointer in a handler";
      break;
    }
    mark_poison(ref);
    bus.ilo = ref.pc();
    bus.ihi = ref.pc() + 22;
    bus.fetch_end = 0;
    bus.mis.clear();
    const uint32_t sp0 = ref.a(7);
    ref.step();
    ++steps;
    /* (RTE's read of the stacked pc) */
    for(const gen_bus::mis_t &m : bus.mis) {
      if((m.w or m.a != sp0 + 2) and not mis_ok) {
	why = "misaligned access in a handler";
      }
    }
    if(bus.violation) {
      why = bus.why;
    }
    else if(ref.halted()) {
      why = "halted";
    }
  }
  bus.in_hnd = false;
  if(why.empty() and in_handler(ref.pc())) {
    why = "handler did not return";
  }
  return why.empty() ? ref.pc() : 0;
}

/* --afault: one random instruction in BREAK_BIAS (supervisor state) is
 * preceded by a page break: MOVE.L #d,(slot).L for a page an address
 * register a0-a6 points into (in a data region, page 0 never: the vectors
 * and counters), not a page under the interrupt stack pointer's window:
 * d is the good descriptor made invalid (1/2), write-protected (1/4) or
 * supervisor-only (1/4); an indirect slot is made invalid.  The PFLUSHA
 * follows (the caller).  False if no register qualifies */
const uint32_t BREAK_BIAS = 24;
/* W6 (--itlb): page k's descriptor differs from its shadow (broken) */
bool page_broken(uint32_t k) {
  if(k * pg_size() >= (1u << 20)) return false;
  for(int i = 0; i < 4; i++) {
    if(g_mem[TBL_PGT + 4 * k + i] != g_mem[TBL_SHADOW + 4 * k + i]) return true;
  }
  return false;
}
bool break_page(const m68k_ref &ref, std::mt19937_64 &rng, std::vector<uint16_t> &w, uint32_t code_pc = 0) {
  const uint32_t pg = pg_size();
  const int r = static_cast<int>(rng() % 7);
  const uint32_t a = ref.a(r);
  const uint32_t sp = isp_of(ref);
  /* W6 (--itlb): the code page after the frontier's (never the frontier's
   * own: the fetches before the PFLUSHA may walk it again, where q800sim's
   * TLB still holds it) */
  /* (no break -- its store and PFLUSHA are constructs, which cannot be
   * drawn again -- at or just before a broken code page: they would take
   * its fetch fault) */
  if(g_itlb and code_pc >= CODE and
     (page_broken(code_pc / pg) or (page_broken(code_pc / pg + 1) and code_pc + 32 > (code_pc / pg + 1) * pg))) {
    return false;
  }
  /* (not with --cf: its constructs run code out of emission order, so a
   * broken code page is reached elsewhere when the program replays) */
  const bool code = g_itlb and not g_cf and code_pc >= CODE and (rng() % 3 == 0);
  const uint32_t page = code ? code_pc / pg + 1 : a / pg;
  if(code) {
    if(page * pg >= (1u << 20) or page == (sp - 1) / pg or page == sp / pg or page == (sp - GUARD - 64) / pg) return false;
    const uint32_t slot = TBL_PGT + 4 * page;
    const uint32_t sh = TBL_SHADOW + 4 * page;
    const uint32_t good = static_cast<uint32_t>((g_mem[sh] << 24) | (g_mem[sh + 1] << 16) | (g_mem[sh + 2] << 8) | g_mem[sh + 3]);
    const uint32_t d = ((good & 3) == 2 or rng() % 2 == 0) ? (good & ~3u) : (good | 0x80);
    w = {0x23fc, static_cast<uint16_t>(d >> 16), static_cast<uint16_t>(d), static_cast<uint16_t>(slot >> 16),
	 static_cast<uint16_t>(slot)};
    return true;
  }
  if(not in_data(a, 4) or a < pg) return false;
  if(page == (sp - 1) / pg or page == (sp - GUARD - 64) / pg or page == sp / pg) return false;
  const uint32_t slot = TBL_PGT + 4 * page;
  const uint32_t sh = TBL_SHADOW + 4 * page;
  const uint32_t good = static_cast<uint32_t>((g_mem[sh] << 24) | (g_mem[sh + 1] << 16) | (g_mem[sh + 2] << 8) | g_mem[sh + 3]);
  const uint32_t k = static_cast<uint32_t>(rng() % 4);
  const uint32_t d = ((good & 3) == 2 or k < 2) ? (good & ~3u) : (k == 2) ? (good | 4) : (good | 0x80);
  w = {0x23fc, static_cast<uint16_t>(d >> 16), static_cast<uint16_t>(d), static_cast<uint16_t>(slot >> 16),
       static_cast<uint16_t>(slot)};
  return true;
}

/* --afault: the instruction at at took an access fault (the reference is in
 * h_acc with a format 7 frame): the handler runs to its RTE, which must
 * return to at, the attempt's and the handler's writes go to bus.pend0, and
 * the instruction runs again -- up to three faults (a later one on another
 * page).  "" when the reference is past them (at the retry's end, or in
 * another exception's handler: the caller's paths), else why.  steps / n:
 * the attempts' and the handlers' steps, the faults */
std::string afault_rounds(m68k_ref &ref, gen_bus &bus, uint32_t at, uint64_t &steps, int &n, int32_t mc_entry) {
  const uint32_t ilo = bus.ilo, ihi = bus.ihi;
  for(int round = 0; g_afault and in_handler(ref.pc()); round++) {
    const uint32_t sp = ref.a(7);
    if(sp >= MEM_SZ - 64) {
      return "an exception frame outside memory";
    }
    const int vec = ((bus.byte(sp + 6) << 8 | bus.byte(sp + 7)) & 0xfff) / 4;
    if(vec != 2) {
      return "";
    }
    if(round >= 3) return "access faults that do not end";
    if(bus.violation) return bus.why;
    if(ref.halted()) return "halted";
    uint64_t hs = 0;
    int v = -1;
    /* (an access outside memory faults on the tables' invalid root before
     * the bus sees it: h_acc cannot map it) */
    const uint32_t fa = static_cast<uint32_t>((bus.byte(sp + 20) << 24) | (bus.byte(sp + 21) << 16) |
					      (bus.byte(sp + 22) << 8) | bus.byte(sp + 23));
    /* uisa bfwrite writes the CCR before its stores (and byte 4 before the
     * others): a fault on one of them leaves the flags changed where
     * q800sim restores them (FE68K.md W5) */
    const uint16_t ssw = static_cast<uint16_t>((bus.byte(sp + 12) << 8) | bus.byte(sp + 13));
    /* (W6, --itlb: an instruction fetch fault -- TM program space -- on a
     * code page break_page broke.  Every instruction at the frontier takes
     * it, so a stack pointer that is not 4-aligned cannot be avoided by
     * another draw: its misaligned frame longwords are taken (the core's MA
     * re-run stores them, as acc_fault's --misalign frames)) */
    const bool ifetch = g_itlb and (ssw & 3) == 2 and fa >= CODE and fa < (1u << 20);
    std::string why = ifetch ? std::string() : check_mis(bus, true, sp);
    if(not why.empty()) return why;
    /* (uisa exception.s stores the format 7 frame's longwords as such: the
     * core needs them aligned) */
    if((sp & 3) != 0 and not g_misalign and not ifetch) return "an access fault with the stack pointer not 4-aligned";
    if(not in_data(fa, 1) and not ifetch) return "an access fault outside the data regions";
    if(mc_entry == static_cast<int32_t>(fe68k::MC_SYM_bfwrite) and not(ssw & 0x100)) {
      return "a write fault in bfwrite (it writes the CCR first)";
    }
    /* CAS: a CAS2 write fault -- q800sim writes (Rn1), then faults on (Rn2)
     * and restarts the instruction, which reads (Rn1) again; the routine
     * writes (Rn2)'s old value back first, so it faults before writing
     * (Rn1) (uisa's faults-before-commits rule; a 68040 completes the
     * pending write at RTE instead: FE68K.md CAS) */
    if(mc_entry == static_cast<int32_t>(fe68k::MC_SYM_cas2) and not(ssw & 0x100)) {
      return "a CAS2 write fault (q800sim's restart against the routine's write order)";
    }
    /* a PLA bitfield flow with a memory-indirect EA: the front end cannot
     * tell a fault on the pointer (q800sim: SIZE long) from one on the
     * field (SIZE byte), and patches neither (FE68K.md W5) */
    const uint16_t aop = static_cast<uint16_t>((g_mem[at] << 8) | g_mem[at + 1]);
    const uint16_t aext = static_cast<uint16_t>((g_mem[at + 4] << 8) | g_mem[at + 5]);
    const int eam = (aop >> 3) & 7, ear = aop & 7;
    if(mc_entry < 0 and (aop & 0xf8c0) == 0xe8c0 and (eam == 6 or (eam == 7 and ear == 3)) and (aext & 0x100) and
       (aext & 7) != 0) {
      return "an access fault in a PLA bitfield with a memory-indirect EA";
    }
    /* (W6: a fetch fault's handler may run on a stack 2 mod 4: above) */
    const uint32_t cont = run_handler(ref, bus, hs, v, why, ifetch and (sp & 3) != 0);
    if(not why.empty()) return why;
    if(cont != at) return "an access fault that returns elsewhere";
    steps += 1 + hs;
    ++n;
    for(const auto &kv : bus.pend) bus.pend0[kv.first] = kv.second;
    bus.pend.clear();
    bus.mis.clear();
    bus.violation = false;
    bus.ilo = ilo;
    bus.ihi = ihi;
    bus.fetch_end = 0;
    mark_poison(ref);
    ref.step();
  }
  return "";
}
/* --afault: keep the faulting attempts' writes (before the instruction's own) */
void commit_pend0(gen_bus &bus, std::vector<std::pair<uint32_t, uint8_t>> *undo) {
  for(const auto &kv : bus.pend0) {
    if(undo != nullptr) undo->emplace_back(kv.first, g_mem[kv.first]);
    g_mem[kv.first] = kv.second;
    if(s6()) g_wt[kv.first] = g_t;
  }
  bus.pend0.clear();
}

/* S4: what a kept instruction may not do to the machine, now that millicode
 * (MOVE / ORI / ANDI / EORI to SR, MOVEC, CINV / CPUSH ...) is in the
 * programs.  "" = fine.  op / ext: the opword and the word after it; sr: the
 * reference's SR after the instruction */
std::string machine_gate(uint16_t op, uint16_t ext, uint16_t sr, uint16_t sr0 = 0x2000, bool to_user = false) {
  /* stay in supervisor state on the interrupt stack, untraced (S = 1,
   * T1 = T0 = 0, M = 0): the core's flows and the tests assume it.  The
   * interrupt mask may change.  S6: user state too, entered only by the
   * generator's own construct (to_user) and left only through TRAP #15
   * (h_super) */
  if(s6()) {
    if((sr & 0xd000) != 0 or (((sr0 & 0x2000) != 0) and not to_user and (sr & 0x2000) == 0)) {
      return "SR leaves supervisor / no-trace state";
    }
    if(op == 0x4e7b and (ext & 0xfff) == 0x801) {
      return "MOVEC to VBR (the vector table stays at 0)";
    }
  }
  else if((sr & 0xf000) != 0x2000) {
    return "SR leaves supervisor / no-trace state";
  }
  /* MOVEC to a register that changes how memory or the caches behave (CACR,
   * TC, the TTRs, URP, SRP): SFC, DFC, USP, VBR, MSP, ISP (a7) and MMUSR may
   * be written */
  if(op == 0x4e7b and not g_mmu_setup) {
    const int c = ext & 0xfff;
    if((c >= 0x002 and c <= 0x007) or c == 0x806 or c == 0x807) {
      return "MOVEC to a control register that changes memory behaviour";
    }
  }
  /* CINV of the data cache discards dirty lines, which the reference (no
   * caches) cannot follow */
  if((op & 0xff20) == 0xf400 and (op & 0x0040)) {
    return "CINV of the data cache";
  }
  if(cache_op(op) and g_kept < g_last_cache + CACHE_GAP) {
    return "CPUSH / CINV within CACHE_GAP of the last";
  }
  return "";
}

/* the operand classes of a disassembled instruction (coverage) */
std::vector<std::string> ea_classes(const std::string &dis) {
  std::vector<std::string> out;
  const size_t sp = dis.find(' ');
  if(sp == std::string::npos) {
    return out;
  }
  std::string ops = dis.substr(sp + 1);
  /* split on commas outside parentheses */
  std::vector<std::string> parts;
  int depth = 0;
  std::string cur;
  for(char ch : ops) {
    if(ch == '(') depth++;
    if(ch == ')') depth--;
    if(ch == ',' and depth == 0) {
      parts.push_back(cur);
      cur.clear();
      continue;
    }
    if(ch != ' ') cur += ch;
  }
  if(not cur.empty()) parts.push_back(cur);
  static const std::regex dn("^d[0-7]$"), an("^(a[0-7]|sp)$"), ind("^\\((a[0-7]|sp)\\)$"),
    post("^\\((a[0-7]|sp)\\)\\+$"), pre("^-\\((a[0-7]|sp)\\)$"), dan("^-?\\$?[0-9a-fx]+\\((a[0-7]|sp)\\)$"),
    pcd("^.*\\(pc\\)$"), absw("^\\$[0-9a-f]+\\.w$"), absl("^\\$[0-9a-f]+(\\.l)?$"), imm("^#.*$");
  for(const std::string &p : parts) {
    std::string c = "other(" + p + ")";
    if(std::regex_match(p, dn)) c = "Dn";
    else if(std::regex_match(p, an)) c = "An";
    else if(std::regex_match(p, ind)) c = "(An)";
    else if(std::regex_match(p, post)) c = "(An)+";
    else if(std::regex_match(p, pre)) c = "-(An)";
    else if(std::regex_match(p, dan)) c = "d16(An)";
    else if(std::regex_match(p, pcd)) c = "d16(PC)";
    else if(std::regex_match(p, absw)) c = "abs.W";
    else if(std::regex_match(p, absl)) c = "abs.L";
    else if(std::regex_match(p, imm)) c = "#imm";
    else if(p.find('[') != std::string::npos) c = (p.find("pc") != std::string::npos) ? "([..],PC..)" : "([..],An..)";
    else if(p.find('(') != std::string::npos and
	    (p.find(',') != std::string::npos or std::regex_search(p, std::regex("\\.[wl](\\*[248])?\\)$"))))
      c = (p.find("pc") != std::string::npos) ? "(d,PC,Xn)" : "(d,An,Xn)";
    else if(p == "ccr" or p == "sr" or p == "usp") c = p;
    else if(p.find('/') != std::string::npos or p.find('-') != std::string::npos) c = "reglist";
    else if(p.find('{') != std::string::npos) c = "bitfield";
    out.push_back(c);
  }
  return out;
}

/* ---- indexed addressing (slice S3) ----
 *
 * A random opword whose flow has idx uops (UISA_PSEUDO_IDX: (d8,An,Xn),
 * (d8,PC,Xn) and the 68020 full formats) almost never lands in the data with
 * random extension words, so the index words are made, not drawn: for each
 * idx uop in instruction order, with its base (An's value, the extension
 * word's address for PC, 0 when suppressed):
 *   brief  an index register, .W / .L and scale such that base + index is
 *          within d8 of a 4-aligned readable address, and that d8 (random
 *          index registers, every scale, negative d8 included; the values
 *          that land are the registers' own -- An.W, small Dn);
 *   full   (one in four, when allowed) base / index suppress, bd null / .W /
 *          .L, and no indirection, pre- or post-indexed memory indirection
 *          with od null / .W / .L: bd (and od) are solved so the address
 *          (and the pointer, read from the memory as it is) land.
 * The other extension words keep their random values (moved past a full
 * format's bd / od).  The instruction is then checked as any other (the
 * reference and the flow model); a guess that misses (an An the instruction
 * itself changes first, a bitfield's byte offset) is just rejected. */
struct idx_maker {
  std::mt19937_64 &rng;
  std::function<uint32_t(int)> reg;              /* d0-d7, a0-a7 */
  std::function<bool(uint32_t, int)> readable;
  std::function<uint32_t(uint32_t)> load32;
  bool full_ok = true;
  std::vector<std::string> last;   /* the forms apply() made for the last instruction */
  explicit idx_maker(std::mt19937_64 &r) : rng(r) {}
  uint32_t rnd(uint32_t k) { return static_cast<uint32_t>(rng() % k); }
  static uint32_t ival(uint32_t x, bool lng, int s) {
    if(not lng) x = static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(x)));
    return x << s;
  }
  static bool fits16(uint32_t v) {
    const int32_t i = static_cast<int32_t>(v);
    return i >= -32768 and i <= 32767;
  }
  void note(const std::string &k) { last.push_back(k); }
  /* a 4-aligned readable address near v (within d8), or false */
  bool near(uint32_t v, uint32_t &t) {
    for(int i = 0; i < 8; i++) {
      t = (v + static_cast<uint32_t>(static_cast<int32_t>(rnd(256)) - 128)) & ~3u;
      const int32_t d = static_cast<int32_t>(t - v);
      if(d >= -128 and d <= 127 and readable(t, 4)) return true;
    }
    return false;
  }
  /* a random 4-aligned readable target in the data regions */
  uint32_t target() {
    for(;;) {
      const uint32_t t = rnd(4) == 0 ? R1_LO + 0x100 + 4 * rnd((R1_HI - R1_LO - 0x200) / 4)
				     : R2_LO + 0x100 + 4 * rnd((R2_HI - R2_LO - 0x200) / 4);
      if(readable(t, 4)) return t;
    }
  }
  /* the words of one index EA with base value b (pc: a PC base) */
  bool make(uint32_t b, bool pc, std::vector<uint16_t> &w) {
    w.clear();
    if(not full_ok or rnd(4) != 0) {
      for(int i = 0; i < 64; i++) {
	const int x = static_cast<int>(rnd(16));
	const bool lng = rnd(3) == 0;
	const int s = static_cast<int>(rnd(4));
	const uint32_t v = b + ival(reg(x), lng, s);
	uint32_t t;
	if(near(v, t)) {
	  const uint32_t d8 = t - v;
	  w.push_back(static_cast<uint16_t>((x << 12) | (lng ? 0x800 : 0) | (s << 9) | (d8 & 0xff)));
	  char k[64];
	  snprintf(k, sizeof k, "brief %s base, %s.%c*%d, d8 %s", pc ? "PC" : "An", x < 8 ? "Dn" : "An",
		   lng ? 'L' : 'W', 1 << s, static_cast<int32_t>(d8) < 0 ? "< 0" : ">= 0");
	  note(k);
	  return true;
	}
      }
      if(not full_ok) return false;
    }
    /* full format */
    const bool bs = rnd(8) == 0;
    const bool is = rnd(6) == 0;
    int x = static_cast<int>(rnd(16));
    bool lng = rnd(2);
    int s = static_cast<int>(rnd(4));
    const uint32_t base = bs ? 0 : b;
    int mode = static_cast<int>(rnd(3));   /* none, pre, post */
    if(is and mode == 2) mode = 1;
    int bdsz = 1 + static_cast<int>(rnd(3));   /* 1 null, 2 word, 3 long */
    int odsz = 1 + static_cast<int>(rnd(3));
    bool nullbd = false;
    if(bdsz == 1 and not is and mode != 2) {
      /* a null bd: an index that lands the address (or the pointer) by itself */
      bool &found = nullbd;
      for(int i = 0; i < 64 and not found; i++) {
	x = static_cast<int>(rnd(16));
	lng = rnd(2);
	s = static_cast<int>(rnd(4));
	const uint32_t a = base + ival(reg(x), lng, s);
	found = (a & 3) == 0 and readable(a, 4);
      }
    }
    const uint32_t xi = is ? 0 : ival(reg(x), lng, s);
    uint32_t bd = 0, od = 0;
    auto solve = [&](uint32_t want, uint32_t have, int &sz, uint32_t &d) -> bool {
      d = want - have;
      if(sz == 1 and d != 0) sz = 2;
      if(sz == 2 and not fits16(d)) sz = 3;
      return true;
    };
    if(mode == 0) {
      solve(nullbd ? base + xi : target(), base + xi, bdsz, bd);
    }
    else {
      const uint32_t p = nullbd ? base + xi : target();   /* the pointer's address */
      solve(p, base + (mode == 1 ? xi : 0), bdsz, bd);
      const uint32_t val = load32(p);
      solve(target(), val + (mode == 2 ? xi : 0), odsz, od);
    }
    const int iis = mode == 0 ? 0 : (mode == 1 ? odsz : 4 + odsz);
    w.push_back(static_cast<uint16_t>((x << 12) | (lng ? 0x800 : 0) | (s << 9) | 0x100 | (bs ? 0x80 : 0) |
				      (is ? 0x40 : 0) | (bdsz << 4) | iis));
    if(bdsz == 2) w.push_back(static_cast<uint16_t>(bd));
    if(bdsz == 3) {
      w.push_back(static_cast<uint16_t>(bd >> 16));
      w.push_back(static_cast<uint16_t>(bd));
    }
    if(mode != 0) {
      if(odsz == 2) w.push_back(static_cast<uint16_t>(od));
      if(odsz == 3) {
	w.push_back(static_cast<uint16_t>(od >> 16));
	w.push_back(static_cast<uint16_t>(od));
      }
    }
    static const char *const mn[3] = {"no indirection", "pre-indexed", "post-indexed"};
    char k[96];
    snprintf(k, sizeof k, "full %s base%s, %s, bd %d, %s", pc ? "PC" : "An", bs ? " suppressed" : "",
	     is ? "index suppressed" : "index", bdsz == 1 ? 0 : (bdsz == 2 ? 16 : 32), mn[mode]);
    note(k);
    return true;
  }
  /* rewrite the instruction at at (opword and random words in g_mem) so its
   * index EAs land; false: none made (no idx uop, or no landing found) */
  bool apply(uint32_t at) {
    last.clear();
    const uint16_t op = static_cast<uint16_t>((g_mem[at] << 8) | g_mem[at + 1]);
    zero_mem z;
    struct here_mem : Mem {
      bool ifetch(uint32_t addr, int n, uint32_t &v) override {
	v = 0;
	for(int i = 0; i < n; i++) v = (v << 8) | g_mem[(addr + i) & (MEM_SZ - 1)];
	return true;
      }
      bool load(int, uint32_t, int, uint32_t &v) override { v = 0; return false; }
      void store(int, uint32_t, int, uint32_t) override {}
      uint32_t probe(int, uint32_t, bool) override { return 0; }
    } hm;
    (void)z;
    const Flow f = select_flow(op, 0x2700, at, hm);
    if(f.kind != K_PLA) return false;
    /* the idx uops' offsets and bases (an An, or a gpcaddi temp: PC) */
    std::map<int, int> idx;   /* ioff -> base: 0-7 An, -1 PC */
    int pcreg[64];
    for(int r = 0; r < 64; r++) pcreg[r] = 0;
    for(int k = 0; k < f.len; k++) {
      const uisa_fuop &u = f.uops[k];
      if(u.op == UISA_PSEUDO_IDX) {
	if(u.rs1 >= G_A and u.rs1 < G_A + 8) idx[u.ioff] = u.rs1 - G_A;
	else if(pcreg[u.rs1]) idx[u.ioff] = -1;
	else return false;
      }
      else if(u.op == uisa::UISA_GPCADDI) {
	pcreg[u.rd] = 1;
      }
    }
    if(idx.empty()) return false;
    std::vector<uint16_t> orig;
    for(int i = 0; i < 12; i++) orig.push_back(static_cast<uint16_t>((g_mem[at + 2 * i] << 8) | g_mem[at + 2 * i + 1]));
    std::vector<uint16_t> out = {op};
    for(int off = 2; off < f.ilen; off += 2) {
      auto it = idx.find(off);
      if(it == idx.end()) {
	out.push_back(orig[static_cast<size_t>(off / 2)]);
	continue;
      }
      const uint32_t wa = at + 2 * static_cast<uint32_t>(out.size());
      const uint32_t b = it->second < 0 ? wa : reg(8 + it->second);
      std::vector<uint16_t> w;
      if(not make(b, it->second < 0, w)) return false;
      out.insert(out.end(), w.begin(), w.end());
    }
    for(size_t i = static_cast<size_t>(f.ilen / 2); out.size() < 12 and i < orig.size(); i++) out.push_back(orig[i]);
    for(size_t i = 0; i < out.size(); i++) put16(at + 2 * static_cast<uint32_t>(i), out[i]);
    return true;
  }
};


/* ---- MOVEM (slice S5) ----
 *
 * A MOVEM is made, not drawn (a random mask and EA almost never land): the
 * direction, .W / .L, a legal mode and a mask class, then an address that
 * lands in the data with room for the whole transfer:
 *   masks     prologue-like lists (subsets of d2-d7/a2-a6 and the usual
 *             compiler lists), random 16-bit masks, all 16, a few registers,
 *             one register, empty; one in three also names the base An (and
 *             an indexed mode's index register): the base-in-list cases the
 *             68040 defines (-(An) stores An - size, (An)+ ignores the
 *             loaded value, a control-mode base is loaded)
 *   modes     registers to memory: (An), -(An), d16(An), (d8,An,Xn) / full,
 *             abs.W, abs.L; memory to registers: (An), (An)+, d16(An),
 *             (d8,An,Xn) / full, abs.W, abs.L, (d8,PC,Xn) / full PC (the
 *             index words from idx_maker), d16(PC) in --cf mode (a pool)
 * An An whose value does not fit the transfer is replaced by another, or
 * the EA by abs.L.  The instruction is then checked as any other (the
 * reference and the flow model's run_movem). */
struct movem_maker {
  std::mt19937_64 &rng;
  std::function<uint32_t(int)> reg;
  idx_maker *im = nullptr;
  /* --cf: the last constant pool, for d16(PC) */
  std::function<bool(uint32_t &, uint32_t &)> pool;
  std::string last;   /* the made instruction's class (stats) */
  explicit movem_maker(std::mt19937_64 &r) : rng(r) {}
  uint32_t rnd(uint32_t k) { return static_cast<uint32_t>(rng() % k); }
  static uint16_t rev16(uint16_t m) {
    uint16_t r = 0;
    for(int i = 0; i < 16; i++) {
      if(m & (1u << i)) r |= static_cast<uint16_t>(1u << (15 - i));
    }
    return r;
  }
  /* a mask in D0..A7 order, and its class */
  uint16_t mask(std::string &cls) {
    static const uint16_t pro[] = {0x7cfc, 0x3cfc, 0x1cf8, 0x0404, 0x0c00, 0x001c, 0x3c0c, 0x7c00, 0x00fc, 0x4cc0};
    const uint32_t r = rnd(20);
    if(r < 7) {
      cls = "prologue";
      uint16_t m = pro[rnd(sizeof pro / sizeof pro[0])];
      if(rnd(3) == 0) m &= static_cast<uint16_t>(rng() | 0x0404);
      return m;
    }
    if(r < 13) {
      cls = "random";
      return static_cast<uint16_t>(rng());
    }
    if(r < 15) {
      cls = "single";
      return static_cast<uint16_t>(1u << rnd(16));
    }
    if(r < 16) {
      cls = "empty";
      return 0;
    }
    if(r < 17) {
      cls = "all16";
      return 0xffff;
    }
    cls = "few";
    uint16_t m = 0;
    for(uint32_t k = 2 + rnd(3); k > 0; k--) m |= static_cast<uint16_t>(1u << rnd(16));
    return m;
  }
  /* a random address in the data with room for span bytes, aligned to al;
   * low: below 0x8000 (abs.W) */
  uint32_t target(uint32_t span, uint32_t al, bool low) {
    for(;;) {
      const uint32_t t = (low or rnd(4) == 0) ? R1_LO + 0x100 + rnd(R1_HI - R1_LO - 0x200 - span)
					       : R2_LO + 0x100 + rnd(R2_HI - R2_LO - 0x200 - span);
      const uint32_t a = t & ~(al - 1);
      if(in_data(a, static_cast<int>(span))) return a;
    }
  }
  bool make(uint32_t at, std::vector<uint16_t> &w) {
    w.clear();
    if(im) im->last.clear();
    const bool to_regs = rnd(2);
    const bool lng = rnd(4) != 0;
    const uint32_t size = lng ? 4 : 2;
    std::string mcls;
    uint16_t m = mask(mcls);
    /* modes: 2 (An) 3 (An)+ 4 -(An) 5 d16 6 idx 70 abs.W 71 abs.L 72 d16(PC) 73 PC idx */
    static const int st_modes[] = {2, 4, 4, 5, 6, 70, 71};
    static const int ld_modes[] = {2, 3, 3, 5, 6, 70, 71, 72, 73};
    int mode = to_regs ? ld_modes[rnd(9)] : st_modes[rnd(7)];
    int an = static_cast<int>(rnd(8));
    const bool base_in = rnd(3) == 0;
    std::vector<uint16_t> ea;
    auto nregs = [&]() { int c = 0; for(int i = 0; i < 16; i++) c += (m >> i) & 1; return c; };
    auto fits = [&](uint32_t lo) { return (lo & (size - 1)) == 0 and in_data(lo, static_cast<int>(std::max(1, nregs()) * size)); };
    if(base_in and mode >= 2 and mode <= 6) m |= static_cast<uint16_t>(1u << (8 + an));
    const uint32_t span = static_cast<uint32_t>(std::max(1, nregs())) * size;
    if(mode == 2 or mode == 3 or mode == 4) {
      bool ok = false;
      for(int t = 0; t < 8 and not ok; t++) {
	const uint32_t v = reg(8 + an);
	ok = fits(mode == 4 ? v - span : v);
	if(not ok) {
	  const int a2 = static_cast<int>(rnd(8));
	  if(base_in) {
	    m = static_cast<uint16_t>((m & ~(1u << (8 + an))) | (1u << (8 + a2)));
	  }
	  an = a2;
	}
      }
      if(not ok) mode = 71;
    }
    if(mode == 5) {
      const int32_t d = static_cast<int32_t>(target(span, size, false) - reg(8 + an));
      if(d >= -32768 and d <= 32767) ea.push_back(static_cast<uint16_t>(d));
      else mode = 71;
    }
    if(mode == 6 or mode == 73) {
      if(im == nullptr or not im->make(mode == 6 ? reg(8 + an) : at + 4, mode == 73, ea)) {
	ea.clear();
	mode = 71;
      }
      else if(base_in) {
	/* and the index register */
	m |= static_cast<uint16_t>(1u << ((ea[0] >> 12) & 15));
      }
    }
    if(mode == 72) {
      uint32_t lo = 0, hi = 0;
      if(pool and pool(lo, hi) and hi - lo >= span) {
	const uint32_t t = lo + ((rnd(hi - lo - span + 1)) & ~(size - 1));
	const int64_t d = static_cast<int64_t>(t) - static_cast<int64_t>(at + 4);
	if(d >= -32768 and d <= 32767 and t >= lo) ea.push_back(static_cast<uint16_t>(d));
	else mode = 71;
      }
      else mode = 71;
    }
    if(mode == 70) ea.push_back(static_cast<uint16_t>(target(span, size, true)));
    if(mode == 71) {
      const uint32_t t = target(span, size, false);
      ea = {static_cast<uint16_t>(t >> 16), static_cast<uint16_t>(t)};
    }
    const int md = (mode >= 70) ? 7 : mode;
    const int rg = (mode >= 70) ? mode - 70 : an;
    const uint16_t op = static_cast<uint16_t>(0x4880 | (to_regs ? 0x400 : 0) | (lng ? 0x40 : 0) | (md << 3) | rg);
    w.push_back(op);
    w.push_back(mode == 4 ? rev16(m) : m);
    w.insert(w.end(), ea.begin(), ea.end());
    static const char *const mn[] = {"", "", "(An)", "(An)+", "-(An)", "d16(An)", "(d8,An,Xn)"};
    static const char *const m7[] = {"abs.W", "abs.L", "d16(PC)", "(d8,PC,Xn)"};
    std::string mname = (mode >= 70) ? m7[mode - 70] : mn[mode];
    if((mode == 6 or mode == 73) and (ea[0] & 0x100)) mname += "_full";
    bool bin = false;
    if(mode >= 2 and mode <= 6) bin = (m >> (8 + an)) & 1;
    if(mode == 6 or mode == 73) bin = bin or ((m >> ((ea[0] >> 12) & 15)) & 1);
    last = std::string(to_regs ? "load" : "store") + (lng ? ".l " : ".w ") + mname + " " + mcls +
      (bin ? " base-in-list" : "");
    return true;
  }
};
}  // namespace

/* ---- --cf: programs with guest control flow (slice S2) ----
 *
 * The generator follows the program's execution on the reference: it emits
 * code at the frontier (pc) as the reference reaches it, so every executed
 * instruction is checked (reference and flow model, as the straight-line
 * mode) with the operands it really has.  Constructs:
 *   fwd    Bcc / BRA (.B / .W, any condition) over a block of random
 *          instructions: the block is generated as if it falls through, then
 *          the branch is decided on the state before it; taken, the block's
 *          stores are undone and it stays in the code unexecuted.
 *   loop   DBF Dn or SUBQ.L #1,Dn + BNE back to a body of items, Dn set
 *          small first and protected in the body (random instructions may not
 *          change it); the later iterations are replayed (every instruction
 *          checked again) and a failure rolls the whole loop back.
 *   call   BSR.B / BSR.W / JSR (An) / JSR d16(An) / JSR abs.L / JSR d16(PC)
 *          to a new subroutine (laid out [call][BRA.W over][body][RTS]), its
 *          body items at depth + 1; sometimes a chain 9-12 deep (past the
 *          RAS).  In a subroutine a7 is protected and so is the stack window
 *          of the return addresses (only the calls write it).
 *   recall a call to a finished subroutine from elsewhere, replayed.
 *   jmp    JMP d16(PC) / abs.L / (An) / d16(An), BRA.W over junk words
 *          (never executed: wrong-path decode material).
 *   pool   a constant pool (BRA.W over random longwords), and d16(PC)
 *          loads from it (MOVE / ADD / SUB / AND / OR / CMP / TST / MOVEA,
 *          LEA).
 * A rollback restores the reference, the data writes (an undo log), the
 * frontier and the generator's lists.  At the end the program is run again
 * from its image on a fresh reference: it must reach the end opword in the
 * same number of instructions with the same registers and memory (the
 * generator's own check), and that run gives the coverage. */
namespace {

struct cf_gen {
  std::mt19937_64 rng;
  gen_bus bus;
  m68k_ref ref;
  uint32_t pc = CODE;            /* the emission frontier */
  uint64_t dyn = 0;              /* instructions executed */
  std::vector<uint16_t> cand;    /* random instructions' opwords: in S2 scope, not branches */
  mc_pool mc_cand;               /* the millicode ones among them (S4), drawn 1 in MC_BIAS */
  std::set<uint32_t> ctl;        /* construct instructions' pcs (exempt from the protections) */
  int prot[16] = {0};            /* protected guest registers (d0-d7 a0-a7) */
  int depth = 0;                 /* call depth */
  int loops = 0;                 /* loop nesting */
  std::vector<uint32_t> subs;    /* finished subroutines */
  std::map<std::string, uint64_t> rejects, disagree, built, mc_made, long_made, movem_made, exc_made, move16_made;
  std::map<std::string, std::string> disagree_ex;
  std::vector<uint16_t> exc_cand;   /* S6: opwords decode raises an exception for, drawn 1 in EXC_BIAS */
  uint64_t rollbacks = 0;
  /* --afault: the current instruction's faulting attempts (afault_rounds),
   * and the totals kept */
  uint64_t af_steps = 0;
  int af_n = 0;
  uint64_t afaults = 0, breaks = 0;
  static const int MAXD = 12;
  idx_maker im;
  movem_maker mvm;
  fp_maker fpm;
  std::map<std::string, uint64_t> idx_made, fp_made;

  explicit cf_gen(uint64_t seed) : rng(seed), ref(&bus, CODE), im(rng), mvm(rng), fpm(rng) {
    ref.set_cacr(CORE_CACR);
    g_pend0 = &bus.pend0;
    im.reg = [this](int r) { return reg(r); };
    im.readable = [](uint32_t a, int nb) { return in_data(a, nb) or in_pool(a, nb); };
    im.load32 = [](uint32_t a) {
      return static_cast<uint32_t>((g_mem[a] << 24) | (g_mem[a + 1] << 16) | (g_mem[a + 2] << 8) | g_mem[a + 3]);
    };
    mvm.reg = [this](int r) { return reg(r); };
    mvm.im = &im;
    mvm.pool = [](uint32_t &lo, uint32_t &hi) {
      if(g_pools.empty()) return false;
      lo = g_pools.back().first;
      hi = g_pools.back().second;
      return true;
    };
    fpm.reg = [this](int r) { return reg(r); };
    fpm.data_addr = [this]() { return data_addr(); };
  }
  uint32_t rnd(uint32_t k) { return static_cast<uint32_t>(rng() % k); }
  static uint16_t word(uint32_t a) { return static_cast<uint16_t>((g_mem[a] << 8) | g_mem[a + 1]); }
  uint32_t reg(int r) const { return r < 8 ? ref.d(r) : ref.a(r - 8); }

  struct snap {
    m68k_ref ref;
    size_t undo;
    uint32_t pc;
    uint64_t dyn;
    size_t nsubs, npools;
    int depth, loops;
    int prot[16];
    uint32_t plo, phi;
  };
  snap save() const {
    snap s{ref, g_undo.size(), pc, dyn, subs.size(), g_pools.size(), depth, loops, {0}, bus.prot_lo, bus.prot_hi};
    for(int i = 0; i < 16; i++) s.prot[i] = prot[i];
    return s;
  }
  void undo_to(size_t n) {
    while(g_undo.size() > n) {
      g_mem[g_undo.back().first] = g_undo.back().second;
      if(s6()) {
	g_wt[g_undo.back().first] = 0;   /* (S6: as if never written: conservative) */
      }
      g_undo.pop_back();
    }
  }

  /* S6: the instruction at at took an exception (the reference is at a
   * handler): as the straight-line mode's (main): the model against the
   * reference at the handler, then the handler to its RTE, all one
   * instruction of the generator (dyn counts the handler's steps too: the
   * replay check steps them) */
  bool exc_tail(bool construct, uint32_t at, uint16_t op, int ilen, bool mc, int xvec, const Flow &fe, model_mem &mm,
		const uisa_m68k_state &pre, const m68k_ref &saved, uint16_t sr0) {
    const int MC_XLEN = 20;
    std::string why6 = construct ? std::string("an exception in a construct")
				 : bus.violation ? bus.why : ref.halted() ? std::string("halted") : check_mis(bus, true, ref.a(7));
    if(why6.empty() and not exc_routine_ok(fe)) why6 = "an exception from a routine with a gfault inside a call";
    const uint32_t fetch_end0 = bus.fetch_end;
    if(why6.empty() and xvec == 0 and (fe.kind == K_PLA or fe.kind == K_MILLICODE)) {
      Machine m;
      setup(m, mm, op, pre);
      const uint32_t model_pc = exec_flow(m, fe);
      uisa_m68k_state post;
      for(int i = 0; i < 8; i++) {
	post.r[i] = ref.d(i);
	post.r[8 + i] = ref.a(i);
      }
      post.pc = ref.pc();
      post.sr = ref.sr();
      for(int i = 0; i < UISA_CTL_NUM; i++) post.ctl[i] = ref.ctl(i);

      fp_state(ref, post);
      std::string bad;
      if(mm.bad) {
	why6 = mm.why;
      }
      else if(m.fail != R_MATCH) {
	bad = std::string("model: ") + R_NAMES[m.fail] + " " + m.why;
      }
      else {
	const int r = compare_regs(m, post, model_pc);
	if(r != R_MATCH) bad = std::string("flow vs 68040 (exception): ") + R_NAMES[r];
	else if(mm.st != bus.pend) bad = "flow vs 68040 (exception): stores";
      }
      if(not bad.empty()) {
	char ow[8];
	snprintf(ow, sizeof ow, "%04x", op);
	const std::string dis = m68k_ref(saved).disasm(at);
	const std::string key = bad + " [" + dis.substr(0, dis.find(' ')) + "]";
	if(disagree[key]++ == 0) disagree_ex[key] = std::string(ow) + " " + dis;
	why6 = "flow vs 68040";
      }
    }
    uint64_t hsteps = 0;
    int vec = -1;
    uint32_t cont = 0;
    if(why6.empty()) {
      cont = run_handler(ref, bus, hsteps, vec, why6);
    }
    if(why6.empty()) {
      const bool okc = fault_vec(vec) ? (cont == at + 2)
				      : (cont > at and cont <= at + static_cast<uint32_t>(ilen + (mc ? MC_XLEN : 0)) and
					 ((cont - at) & 1) == 0);
      if(not okc) why6 = "an exception that returns elsewhere";
      /* a decode-time exception: the reference's vector must be the one the
       * front end raises (both were never compared before seed 96243) */
      if(why6.empty() and xvec != 0 and vec != xvec) why6 = "a decode-time exception with another vector";
    }
    if(why6.empty()) why6 = machine_gate(op, word(at + 2), ref.sr(), sr0, false);
    if(why6.empty() and (fetch_end0 > cont or mm.load_end > cont)) why6 = "read of the code past the instruction";
    if(why6.empty() and not irq_safe(ref)) why6 = "the interrupt stack pointer";
    if(why6.empty()) {
      for(int r = 0; r < 16; r++) {
	if(prot[r] and reg(r) != pre.r[r]) {
	  why6 = "changes a protected register";
	}
      }
    }
    if(not why6.empty()) {
      if(why6 != "flow vs 68040") rejects[why6]++;
      ref = saved;
      return false;
    }
    commit_pend0(bus, &g_undo);
    for(auto &kv : bus.pend) {
      g_undo.emplace_back(kv.first, g_mem[kv.first]);
      g_mem[kv.first] = kv.second;
      g_wt[kv.first] = g_t;
    }
    mark_poison(ref);
    dyn += 1 + hsteps + af_steps;
    afaults += static_cast<uint64_t>(af_n);
    ++g_kept;
    exc_made["vector " + std::to_string(vec) + (xvec ? " (decode)" : "")]++;
    return true;
  }
  void restore(const snap &s) {
    ref = s.ref;
    undo_to(s.undo);
    pc = s.pc;
    dyn = s.dyn;
    subs.resize(s.nsubs);
    g_pools.resize(s.npools);
    depth = s.depth;
    loops = s.loops;
    for(int i = 0; i < 16; i++) prot[i] = s.prot[i];
    bus.prot_lo = s.plo;
    bus.prot_hi = s.phi;
    ctl.erase(ctl.lower_bound(s.pc), ctl.end());
    ++rollbacks;
  }

  /* run the instruction at the reference's pc and check it; on failure the
   * reference is as before */
  bool exec_one(bool construct) {
    const uint32_t at = ref.pc();
    if(at < CODE or at > R2_LO - 32) {   /* not at + 32 > R2_LO: it wraps near 0xffffffff */
      rejects["pc outside the code"]++;
      return false;
    }
    const uint16_t op = word(at);
    model_mem mm;
    const Flow f = select_flow(op, 0x2700, at, mm);
    const Flow fu = select_flow(op, 0x0000, at, mm);
    const Flow &fe = fe68k::eff_flow(f, fu);
    const bool mc = (fe.kind == K_MILLICODE);
    const int MC_XLEN = 20;   /* as the straight-line mode's (main) */
    int cls = fe68k::BC_NONE;
    int ilen = fe.ilen;
    int chunks = 1;
    int xvec = 0;   /* S6: an exception decode raises */
    const std::string scope = (g_no_mc and mc) ? std::string("flow kind millicode (S4)")
					       : fe68k::scope_at(f, fu, true, mm, at, nullptr, &cls, &ilen, not g_s4, &chunks,
								 s6(), &xvec);
    if(not scope.empty()) {
      rejects["out of slice: " + scope]++;
      return false;
    }
    if(not construct and cls != fe68k::BC_NONE) {
      rejects["a branch outside a construct"]++;
      return false;
    }
    const m68k_ref saved = ref;
    bus.pend.clear();
    bus.pend0.clear();
    bus.violation = false;
    bus.ilo = at;
    bus.ihi = at + static_cast<uint32_t>(ilen + (mc ? MC_XLEN : 0));
    bus.fetch_end = 0;
    mm.ilo = bus.ilo;
    mm.ihi = bus.ihi;
    bus.allow_prot = construct;
    /* (--afault: a construct may write the page tables: a page break, also
     * when a loop replays it) */
    struct tbl_guard {
      bool old;
      explicit tbl_guard(bool on) : old(g_allow_tbl) { g_allow_tbl = old or (on and g_afault); }
      ~tbl_guard() { g_allow_tbl = old; }
    } tg(construct);
    uisa_m68k_state pre;
    for(int i = 0; i < 8; i++) {
      pre.r[i] = ref.d(i);
      pre.r[8 + i] = ref.a(i);
    }
    pre.pc = at;
    pre.sr = ref.sr();
    for(int i = 0; i < UISA_CTL_NUM; i++) pre.ctl[i] = ref.ctl(i);

    fp_state(ref, pre);
    const uint16_t sr0 = ref.sr();
    bus.exc_ok = s6();
    bus.mis.clear();
    ref.step();
    /* --afault: access faults first (h_acc, then the instruction again) */
    af_steps = 0;
    af_n = 0;
    if(g_afault) {
      const std::string w = afault_rounds(ref, bus, at, af_steps, af_n, mc ? fe.mc_entry : -1);
      if(not w.empty()) {
	rejects[w]++;
	ref = saved;
	return false;
      }
    }
    if(s6() and in_handler(ref.pc()) and not in_handler(at)) {
      return exc_tail(construct, at, op, ilen, mc, xvec, fe, mm, pre, saved, sr0);
    }
    std::string bad;
    const uint32_t rlen = ref.pc() - at;
    const bool longer = mc and rlen > static_cast<uint32_t>(ilen) and rlen <= static_cast<uint32_t>(ilen + MC_XLEN) and
      (rlen & 1) == 0;
    std::string gate = machine_gate(op, word(at + 2), ref.sr(), sr0, false);
    if(s6()) {
      const std::string m6 = check_mis(bus, false, 0);
      if(not m6.empty() and not bus.violation) {
	bus.violation = true;
	bus.why = m6;
      }
      if(gate.empty() and not irq_safe(ref)) {
	gate = "the interrupt stack pointer";
      }
    }
    if(bus.violation) bad = bus.why;
    else if(ref.halted()) bad = "halted";
    else if(not gate.empty()) bad = gate;
    else if(not construct and ref.pc() != at + static_cast<uint32_t>(ilen) and not longer) bad = "exception or control flow";
    if(bad.empty() and not construct) {
      for(int r = 0; r < 16; r++) {
	if(prot[r] and reg(r) != pre.r[r]) {
	  bad = "changes a protected register";
	}
      }
    }
    if(not bad.empty()) {
      rejects[bad]++;
      ref = saved;
      return false;
    }
    Machine m;
    setup(m, mm, op, pre);
    const uint32_t model_pc = exec_flow(m, fe);
    uisa_m68k_state post;
    for(int i = 0; i < 8; i++) {
      post.r[i] = ref.d(i);
      post.r[8 + i] = ref.a(i);
    }
    post.pc = ref.pc();
    post.sr = ref.sr();
    for(int i = 0; i < UISA_CTL_NUM; i++) post.ctl[i] = ref.ctl(i);

    fp_state(ref, post);
    if(mm.bad) {
      rejects[mm.why]++;
      ref = saved;
      return false;
    }
    if(longer and not construct and model_pc != ref.pc()) {
      rejects["exception or control flow"]++;
      ref = saved;
      return false;
    }
    {
      /* reads in the widened window past the instruction's final length (as
       * the straight-line mode's) */
      const uint32_t end = at + ((longer and not construct) ? rlen : static_cast<uint32_t>(ilen));
      if(bus.fetch_end > end or mm.load_end > end) {
	rejects["read of the code past the instruction"]++;
	ref = saved;
	return false;
      }
    }
    if(m.fail != R_MATCH) {
      bad = std::string("model: ") + R_NAMES[m.fail] + " " + m.why;
    }
    else {
      const int r = compare_regs(m, post, model_pc);
      if(r != R_MATCH) bad = std::string("flow vs 68040: ") + R_NAMES[r];
      else if(mm.st != bus.pend) bad = "flow vs 68040: stores";
    }
    if(not bad.empty()) {
      char ow[8];
      snprintf(ow, sizeof ow, "%04x", op);
      const std::string dis = saved.pc() == at ? m68k_ref(saved).disasm(at) : std::string("?");
      const std::string key = bad + " [" + dis.substr(0, dis.find(' ')) + "]";
      if(disagree[key]++ == 0) disagree_ex[key] = std::string(ow) + " " + dis;
      ref = saved;
      return false;
    }
    commit_pend0(bus, &g_undo);
    for(auto &kv : bus.pend) {
      g_undo.emplace_back(kv.first, g_mem[kv.first]);
      g_mem[kv.first] = kv.second;
    }
    if(s6()) {
      for(auto &kv : bus.pend) g_wt[kv.first] = g_t;
      mark_poison(ref);
    }
    dyn += 1 + af_steps;
    afaults += static_cast<uint64_t>(af_n);
    if(af_n != 0) {
      exc_made["vector 2 (access fault)" + std::string((pre.sr & 0x2000) ? "" : " (user)") +
	       (mc ? " millicode" : chunks > 1 ? " long flow" : "")] += static_cast<uint64_t>(af_n);
    }
    ++g_kept;
    if(cache_op(op)) g_last_cache = g_kept;
    if(mc) {
      const std::string dis = m68k_ref(saved).disasm(at);
      char e[32];
      snprintf(e, sizeof e, "%x", fe.mc_entry);
      mc_made[std::string(e) + " " + dis.substr(0, dis.find(' '))]++;
    }
    if(chunks > 1) {
      long_made[long_class(op, fe) + " in " + std::to_string(chunks) + " ICQ instructions"]++;
    }
    return true;
  }

  /* run on from the reference's pc until it reaches stop */
  bool replay_until(uint32_t stop, int cap) {
    while(ref.pc() != stop) {
      if(--cap < 0) {
	rejects["replay too long"]++;
	return false;
      }
      if(not exec_one(ctl.count(ref.pc()) != 0)) {
	return false;
      }
    }
    return true;
  }

  void put(uint32_t a, const std::vector<uint16_t> &w) {
    for(size_t i = 0; i < w.size(); i++) put16(a + 2 * static_cast<uint32_t>(i), w[i]);
  }
  /* a construct instruction at the frontier, run */
  bool emit_ctl(const std::vector<uint16_t> &w) {
    if(ref.pc() != pc) {
      std::cerr << "m68k_gen: internal: the reference is at " << std::hex << ref.pc() << " not the frontier " << pc
		<< std::dec << "\n";
      exit(1);
    }
    put(pc, w);
    ctl.insert(pc);
    pc += 2 * static_cast<uint32_t>(w.size());
    return exec_one(true);
  }
  std::vector<uint16_t> movel_imm(bool addr, int r, uint32_t v) {
    return {static_cast<uint16_t>((addr ? 0x207c : 0x203c) | (r << 9)), static_cast<uint16_t>(v >> 16),
	    static_cast<uint16_t>(v)};
  }
  void set_reg(bool addr, int r, uint32_t v) {
    if(g_misalign and addr and r == 7) v &= ~1u;   /* (an even stack pointer) */
    if(not emit_ctl(movel_imm(addr, r, v))) {
      std::cerr << "m68k_gen: setup instruction rejected at " << std::hex << pc << std::dec << "\n";
      exit(1);
    }
  }
  /* (--afault: on pages that could hold the stack, as main's) */
  uint32_t data_addr() {
    for(;;) {
      uint32_t a = (rnd(4) == 0) ? R1_LO + 0x400 + 4 * rnd((R1_HI - R1_LO - 0x800) / 4)
				 : R2_LO + 0x1000 + 4 * rnd((R2_HI - R2_LO - 0x2000) / 4);
      if(g_misalign) a = mis_addr(a, rng);
      if(stack_page_ok(a) and stack_page_ok(a - GUARD - 64)) return a;
    }
  }
  /* --afault: a page break (break_page) and its PFLUSHA, as constructs */
  bool page_break() {
    if(not g_afault or not(ref.sr() & 0x2000)) return false;
    std::vector<uint16_t> w;
    if(not break_page(ref, rng, w, pc)) return false;
    g_allow_tbl = true;
    const bool ok = emit_ctl(w);
    g_allow_tbl = false;
    if(not ok or not emit_ctl({0xf518})) {
      std::cerr << "m68k_gen: a page break rejected at " << std::hex << pc << std::dec << "\n";
      exit(1);
    }
    ++breaks;
    built["page break"]++;
    return true;
  }
  uint16_t ext_word() {
    switch(rnd(6)) {
    case 0: return static_cast<uint16_t>(rng());
    case 1: return static_cast<uint16_t>(static_cast<int16_t>(rnd(512)) - 256) & (g_misalign ? 0xffff : 0xfffe);
    case 2: return static_cast<uint16_t>(static_cast<int16_t>(rnd(64)) - 32) & (g_misalign ? 0xffff : 0xfffc);
    case 3: return static_cast<uint16_t>(R1_LO + 0x100 + 4 * rnd((R1_HI - R1_LO - 0x200) / 4));
    case 4: return static_cast<uint16_t>(R2_LO >> 16);
    default: return static_cast<uint16_t>(rnd(16));
    }
  }

  /* the address registers back into the data regions (not the protected) */
  void keep_regs() {
    for(int r = 0; r < 8; r++) {
      if(prot[8 + r]) continue;
      const uint32_t a = ref.a(r);
      const bool ok = (a >= R1_LO + 0x400 and a < R1_HI - 0x400) or (a >= R2_LO + 0x400 and a < R2_HI - 0x400);
      if(not ok) set_reg(true, r, data_addr());
    }
    if(rnd(64) == 0) {
      const int r = static_cast<int>(rnd(8));
      if(not prot[8 + r]) set_reg(true, r, data_addr());
    }
    /* S6: the interrupt mask down again now and then (as main's) */
    if(s6() and (++keeps % 256) == 0 and (ref.sr() & 0x2000) and (ref.sr() & 0x0700) and irq_safe_at(ref.a(7))) {
      emit_ctl({0x027c, 0xf8ff});
    }
  }
  uint64_t keeps = 0;

  void random_insn() {
    keep_regs();
    for(int t = 0; t < 2000; t++) {
      if(g_fp and rnd(2) == 0) {
	/* FP1: an FPU instruction, made */
	std::vector<uint16_t> w;
	if(not fpm.make(w, (ref.sr() & 0x2000) != 0)) continue;
	for(size_t k = w.size(); k < 11; k++) w.push_back(ext_word());
	put(pc, w);
	if(exec_one(false)) {
	  pc = ref.pc();
	  built["random"]++;
	  fp_made[fpm.last]++;
	  fpm.kept();
	  return;
	}
	continue;
      }
      if(not g_s4 and rnd(MOVEM_BIAS) == 0) {
	/* S5: a MOVEM, made */
	std::vector<uint16_t> w;
	if(not mvm.make(pc, w)) continue;
	put(pc, w);
	if(exec_one(false)) {
	  pc = ref.pc();
	  built["random"]++;
	  movem_made[mvm.last]++;
	  for(const std::string &k : im.last) idx_made[k]++;
	  return;
	}
	continue;
      }
      if(s6() and rnd(MOVE16_BIAS) == 0) {
	/* MOVE16, made (MOVE16_BIAS) */
	const uint32_t form = rnd(6), ax = rnd(7), ay = (rnd(4) == 0) ? ax : rnd(7);
	std::string what;
	std::vector<uint16_t> w = move16_words(form, ax, ay, ref.a(static_cast<int>(rnd(7))), &what);
	for(size_t k = w.size(); k < 11; k++) w.push_back(ext_word());
	put(pc, w);
	if(exec_one(false)) {
	  pc = ref.pc();
	  built["random"]++;
	  move16_made[what]++;
	  return;
	}
	continue;
      }
      if(s6() and not exc_cand.empty() and rnd(EXC_BIAS) == 0) {
	put16(pc, exc_cand[rnd(static_cast<uint32_t>(exc_cand.size()))]);
      }
      else if(not mc_cand.empty() and rnd(MC_BIAS) == 0) {
	put16(pc, mc_cand.draw(rng));
      }
      else {
	put16(pc, cand[rnd(static_cast<uint32_t>(cand.size()))]);
      }
      for(int k = 1; k < 11; k++) put16(pc + 2 * k, ext_word());
      const bool indexed = im.apply(pc);
      if(exec_one(false)) {
	pc = ref.pc();
	built["random"]++;
	if(indexed) {
	  for(const std::string &k : im.last) idx_made[k]++;
	}
	return;
      }
    }
    if(not emit_ctl({0x4e71})) {
      std::cerr << "m68k_gen: a nop rejected\n";
      exit(1);
    }
  }

  /* Bcc / BRA over a block */
  bool fwd_branch() {
    const snap s0 = save();
    const uint32_t at = pc;
    int cond = static_cast<int>(rnd(16));
    if(cond == 1) cond = 0;   /* (1 is BSR) */
    const bool w = rnd(2);
    const uint32_t len = w ? 4 : 2;
    for(uint32_t i = 0; i < len / 2; i++) {
      if(not emit_ctl({0x4e71})) { restore(s0); return false; }
    }
    const uint32_t blk = pc;
    const int k = 1 + static_cast<int>(rnd(6));
    for(int i = 0; i < k and pc - blk < 100; i++) random_insn();
    const uint32_t e = pc;
    const int32_t disp = static_cast<int32_t>(e - (at + 2));
    if(w) put(at, {static_cast<uint16_t>(0x6000 | (cond << 8)), static_cast<uint16_t>(disp)});
    else put(at, {static_cast<uint16_t>(0x6000 | (cond << 8) | (disp & 0xff))});
    ctl.insert(at);
    const snap s1 = save();
    ref = s0.ref;
    const size_t nop_undo = g_undo.size();
    (void)nop_undo;
    if(not exec_one(true)) { restore(s0); return false; }
    if(ref.pc() == e) {
      /* taken: the block did not run */
      undo_to(s0.undo);
      dyn = s0.dyn + 1;
      built[w ? "bcc.w taken" : "bcc.b taken"]++;
    }
    else if(ref.pc() == at + len) {
      ref = s1.ref;
      dyn = s1.dyn - len / 2 + 1;
      built[w ? "bcc.w not taken" : "bcc.b not taken"]++;
    }
    else {
      restore(s0);
      return false;
    }
    pc = e;
    return true;
  }

  bool item(int nest);

  /* DBF / SUBQ + BNE loops */
  bool loop() {
    if(loops >= 2) return false;
    int dn = -1;
    for(int t = 0; t < 8 and dn < 0; t++) {
      const int r = static_cast<int>(rnd(8));
      if(not prot[r]) dn = r;
    }
    if(dn < 0) return false;
    const snap s0 = save();
    const uint32_t iters = 1 + rnd(4);
    const bool dbf = rnd(2);
    /* DBcc: F (DBRA) half the time, else any condition (a true one exits
     * early: the loop is replayed whichever way it goes) */
    const uint32_t cc = rnd(2) ? 1 : rnd(16);
    if(not emit_ctl({static_cast<uint16_t>(0x7000 | (dn << 9) | (dbf ? iters - 1 : iters))})) {
      restore(s0);
      return false;
    }
    prot[dn]++;
    ++loops;
    const uint32_t top = pc;
    const int m = 1 + static_cast<int>(rnd(5));
    for(int i = 0; i < m; i++) item(1);
    bool ok;
    if(dbf) {
      ok = emit_ctl({static_cast<uint16_t>(0x50c8 | (cc << 8) | dn), static_cast<uint16_t>(top - (pc + 2))});
    }
    else {
      ok = emit_ctl({static_cast<uint16_t>(0x5380 | dn)});
      const int32_t disp = static_cast<int32_t>(top - (pc + 2));
      if(ok) {
	if(disp >= -128) ok = emit_ctl({static_cast<uint16_t>(0x6600 | (disp & 0xff))});
	else ok = emit_ctl({0x6600, static_cast<uint16_t>(disp)});
      }
    }
    if(not ok or not replay_until(pc, 20000)) {
      restore(s0);
      return false;
    }
    prot[dn]--;
    --loops;
    built[dbf ? (cc == 1 ? "dbf loop" : "dbcc loop") : "subq/bne loop"]++;
    return true;
  }

  /* depth 0: a7 aligned with room, and the return addresses' window */
  void enter_stack() {
    if(depth != 0) return;
    const uint32_t a7 = ref.a(7);
    /* S5: room for the prologues' saved registers too (MAXD frames of up to
     * 64 bytes), and they are protected as the return addresses are */
    const uint32_t room = g_s4 ? 0x200 : 0x600;
    if((a7 & (g_misalign ? 1 : 3)) or not(in_data(a7 - room, static_cast<int>(room)) and in_data(a7, 4))) set_reg(true, 7, data_addr());
    bus.prot_hi = ref.a(7);
    bus.prot_lo = ref.a(7) - 4 * (MAXD + 4) - (g_s4 ? 0 : 64 * (MAXD + 1));
  }
  void leave_stack() {
    if(depth == 0) bus.prot_lo = bus.prot_hi = 0;
  }
  int free_areg() {
    for(int t = 0; t < 8; t++) {
      const int r = static_cast<int>(rnd(7));
      if(not prot[8 + r]) return r;
    }
    return -1;
  }

  int free_dreg() {
    for(int t = 0; t < 8; t++) {
      const int r = static_cast<int>(rnd(8));
      if(not prot[r]) return r;
    }
    return -1;
  }
  /* an indexed JMP / JSR (opword base 0x4ec0 / 0x4e80) at j to t: the setup
   * (a register made so the EA is t) and the two words.  An base: the index
   * is any register as it is and An is set; PC base: a free Dn is set as the
   * index (.W with junk in its high half, or .L).  false: no register free */
  bool idx_jump(uint16_t base, bool pcb, uint32_t j, uint32_t t, bool &setup_a, int &sreg, uint32_t &sval,
		std::vector<uint16_t> &c) {
    const bool lng = rnd(2);
    const int s = static_cast<int>(rnd(4));
    if(not pcb) {
      const int an = free_areg();
      if(an < 0) return false;
      int x = static_cast<int>(rnd(16));
      if(x == 8 + an) x = static_cast<int>(rnd(8));
      const int32_t d8 = static_cast<int32_t>(rnd(256)) - 128;
      setup_a = true;
      sreg = an;
      sval = t - static_cast<uint32_t>(d8) - idx_maker::ival(reg(x), lng, s);
      c = {static_cast<uint16_t>(base | 0x30 | an),
	   static_cast<uint16_t>((x << 12) | (lng ? 0x800 : 0) | (s << 9) | (static_cast<uint32_t>(d8) & 0xff))};
      return true;
    }
    const int dn = free_dreg();
    if(dn < 0) return false;
    const uint32_t ext = j + 2;
    int32_t d8 = static_cast<int32_t>(rnd(256)) - 128;
    const uint32_t m = (1u << s) - 1;
    d8 -= static_cast<int32_t>((t - ext - static_cast<uint32_t>(d8)) & m);
    if(d8 < -128) d8 += static_cast<int32_t>(m + 1);
    const uint32_t v = static_cast<uint32_t>(static_cast<int32_t>(t - ext - static_cast<uint32_t>(d8)) >> s);
    bool l = lng;
    if(not l and not idx_maker::fits16(v)) l = true;
    setup_a = false;
    sreg = dn;
    sval = l ? v : ((static_cast<uint32_t>(rng()) & 0xffff0000u) | (v & 0xffff));
    c = {static_cast<uint16_t>(base | 0x3b),
	 static_cast<uint16_t>((dn << 12) | (l ? 0x800 : 0) | (s << 9) | (static_cast<uint32_t>(d8) & 0xff))};
    return true;
  }

  /* a call to a new subroutine; force: a chain this deep */
  bool call_new(int force) {
    if(depth >= MAXD) return false;
    const snap s0 = save();
    enter_stack();
    int kind = static_cast<int>(rnd(8));
    int an = -1;
    if(kind == 2 or kind == 3) {
      an = free_areg();
      if(an < 0) kind = 1;
    }
    static const uint32_t clen[8] = {2, 4, 2, 4, 6, 4, 4, 4};
    const uint32_t setup_len = (kind == 2 or kind == 3 or kind >= 6) ? 6 : 0;
    const uint32_t call_at = pc + setup_len;
    const uint32_t ret = call_at + clen[kind];
    const uint32_t entry = ret + 4;
    const int16_t d = static_cast<int16_t>((static_cast<int>(rnd(256)) - 128) * 2);
    std::vector<uint16_t> c;
    if(kind >= 6) {
      bool sa = false;
      int sr = 0;
      uint32_t sv = 0;
      if(not idx_jump(0x4e80, kind == 7, call_at, entry, sa, sr, sv, c)) {
	restore(s0);
	return false;
      }
      set_reg(sa, sr, sv);
    }
    else if(setup_len) set_reg(true, an, kind == 2 ? entry : entry - static_cast<uint32_t>(static_cast<int32_t>(d)));
    switch(kind) {
    case 6: case 7: break;
    case 0: c = {static_cast<uint16_t>(0x6100 | ((entry - (call_at + 2)) & 0xff))}; break;
    case 1: c = {0x6100, static_cast<uint16_t>(entry - (call_at + 2))}; break;
    case 2: c = {static_cast<uint16_t>(0x4e90 | an)}; break;
    case 3: c = {static_cast<uint16_t>(0x4ea8 | an), static_cast<uint16_t>(d)}; break;
    case 4: c = {0x4eb9, static_cast<uint16_t>(entry >> 16), static_cast<uint16_t>(entry)}; break;
    default: c = {0x4eba, static_cast<uint16_t>(entry - (call_at + 2))}; break;
    }
    if(not emit_ctl(c) or ref.pc() != entry) {
      restore(s0);
      return false;
    }
    pc = entry;
    ++depth;
    prot[15]++;
    /* S5: a MOVEM prologue / epilogue pair (movem.l <list>,-(sp) ...
     * movem.l (sp)+,<list>) around the body, one subroutine in
     * PROLOGUE_BIAS */
    uint16_t saved = 0;
    if(not g_s4 and rnd(PROLOGUE_BIAS) == 0) {
      static const uint16_t lists[] = {0x7cfc, 0x3cfc, 0x1cf8, 0x0404, 0x0c00, 0x001c, 0x7c00, 0x00fc};
      saved = lists[rnd(sizeof lists / sizeof lists[0])];
      if(rnd(3) == 0) saved &= static_cast<uint16_t>(rng() | 0x0004);
      if(not emit_ctl({0x48e7, movem_maker::rev16(saved)})) {
	restore(s0);
	return false;
      }
    }
    const int m = 1 + static_cast<int>(rnd(5));
    for(int i = 0; i < m; i++) {
      if(i == 0 and force > depth) call_new(force);
      else item(1);
    }
    if(saved != 0) {
      if(not emit_ctl({0x4cdf, saved})) {
	restore(s0);
	return false;
      }
      built["prologue/epilogue"]++;
    }
    if(not emit_ctl({0x4e75}) or ref.pc() != ret) {
      restore(s0);
      return false;
    }
    const uint32_t f = pc;
    put(ret, {0x6000, static_cast<uint16_t>(f - (ret + 2))});
    ctl.insert(ret);
    if(not exec_one(true) or ref.pc() != f) {
      restore(s0);
      return false;
    }
    --depth;
    prot[15]--;
    leave_stack();
    subs.push_back(entry);
    static const char *const names[8] = {"bsr.b", "bsr.w", "jsr (an)", "jsr d16(an)", "jsr abs.l", "jsr d16(pc)",
					 "jsr (d8,an,xn)", "jsr (d8,pc,xn)"};
    built[std::string("call ") + names[kind]]++;
    return true;
  }

  /* a call to a finished subroutine */
  bool call_old() {
    if(subs.empty() or depth >= MAXD) return false;
    const snap s0 = save();
    enter_stack();
    const uint32_t s = subs[rnd(static_cast<uint32_t>(subs.size()))];
    int kind = static_cast<int>(rnd(4));
    const int64_t rel = static_cast<int64_t>(s) - static_cast<int64_t>(pc + 6 + 2);
    if(kind < 2 and (rel < -32000 or rel > 32000)) kind = 2;
    int an = -1;
    if(kind == 3) {
      an = free_areg();
      if(an < 0) kind = 2;
    }
    if(kind == 3) set_reg(true, an, s);
    std::vector<uint16_t> c;
    switch(kind) {
    case 0: c = {0x6100, static_cast<uint16_t>(s - (pc + 2))}; break;
    case 1: c = {0x4eba, static_cast<uint16_t>(s - (pc + 2))}; break;
    case 2: c = {0x4eb9, static_cast<uint16_t>(s >> 16), static_cast<uint16_t>(s)}; break;
    default: c = {static_cast<uint16_t>(0x4e90 | an)}; break;
    }
    if(not emit_ctl(c) or ref.pc() != s) {
      restore(s0);
      return false;
    }
    ++depth;
    prot[15]++;
    const bool ok = replay_until(pc, 20000);
    --depth;
    prot[15]--;
    if(not ok) {
      restore(s0);
      return false;
    }
    leave_stack();
    built["recall"]++;
    return true;
  }

  /* A7 both the address and moved by the instruction (the z3 PLA proofs'
   * counterexamples were UNLK A7 and JSR (A7) / d16(A7)), at depth 0:
   *   unlk   MOVE.L A7,-(A7) + UNLK A7, or LINK A7,#0 + UNLK A7: A7 ends
   *          where it started (or 4 below, by MOVE's choice of the stored A7)
   *   pea    PEA (A7) / PEA d16(A7), then ADDQ.L #4,A7 */
  bool a7_stack() {
    if(depth != 0 or prot[15]) return false;
    const snap s0 = save();
    enter_stack();
    const int kind = static_cast<int>(rnd(3));
    bool ok;
    if(kind == 0) ok = emit_ctl({0x2f0f}) and emit_ctl({0x4e5f});
    else if(kind == 1) ok = emit_ctl({0x4e57, 0x0000}) and emit_ctl({0x4e5f});
    else {
      const bool d = rnd(2);
      const uint16_t dd = static_cast<uint16_t>(2 * (static_cast<int>(rnd(64)) - 32));
      ok = (d ? emit_ctl({0x486f, dd}) : emit_ctl({0x4857})) and emit_ctl({0x588f});
    }
    leave_stack();
    if(not ok) {
      restore(s0);
      return false;
    }
    built[kind == 0 ? "a7 move/unlk" : kind == 1 ? "a7 link/unlk" : "a7 pea"]++;
    return true;
  }

  /* JSR (A7) / JSR d16(A7): A7 saved in a free An, pointed at a routine in
   * the code; the push lands in junk words just before the routine (the
   * bus allows that window), and A7 is restored after the return (in
   * supervisor state under interrupt mask 7):
   *   movea.l a7,An; movea.l #entry-d,a7; jsr d(a7); bra.w f; [junk d+4]
   *   entry: rts; f: movea.l An,a7 */
  bool a7_jsr() {
    if(depth != 0 or prot[15] or g_mmu) return false;
    const int an = free_areg();
    if(an < 0) return false;
    const snap s0 = save();
    /* in supervisor state A7 is the interrupt stack: the mask goes to 7 while
     * it points at code (no interrupt frame lands there), then back */
    const bool sup = ref.sr() & 0x2000;
    const uint16_t mask0 = ref.sr() & 0x0700;
    if(sup and mask0 != 0x0700 and not emit_ctl({0x007c, 0x0700})) {
      restore(s0);
      return false;
    }
    const bool dk = rnd(2);
    const uint32_t d = dk ? 2 * (1 + rnd(8)) : 0;
    if(not emit_ctl({static_cast<uint16_t>(0x204f | (an << 9))})) {
      restore(s0);
      return false;
    }
    prot[8 + an]++;
    const uint32_t call_at = pc + 6, ret = call_at + (dk ? 4 : 2);
    uint32_t entry = ret + 4 + d + 4;
    if((entry - d) & 3) entry += 2;   /* A7 (entry - d) long-aligned: the push is aligned */
    bool ok = emit_ctl(movel_imm(true, 7, entry - d));
    if(ok) {
      g_jw_lo = ret + 4;
      g_jw_hi = entry;
      ok = emit_ctl(dk ? std::vector<uint16_t>{0x4eaf, static_cast<uint16_t>(d)} : std::vector<uint16_t>{0x4e97}) and
	   ref.pc() == entry;
    }
    if(ok) {
      pc = entry;
      ok = emit_ctl({0x4e75}) and ref.pc() == ret;
    }
    if(ok) {
      const uint32_t f = pc;
      put(ret, {0x6000, static_cast<uint16_t>(f - (ret + 2))});
      ctl.insert(ret);
      for(uint32_t a = ret + 4; a < entry; a += 2)   /* junk, past the pushed long */
	if(a + 2 <= entry - d - 4 or a >= entry - d) put(a, {0x4afc});
      ok = exec_one(true) and ref.pc() == f;
    }
    g_jw_lo = g_jw_hi = 0;
    if(ok) ok = emit_ctl({static_cast<uint16_t>(0x2e48 | an)});
    if(ok and sup and mask0 != 0x0700) ok = emit_ctl({0x027c, static_cast<uint16_t>(0xf8ff | mask0)});
    prot[8 + an]--;
    if(not ok) {
      restore(s0);
      return false;
    }
    built[dk ? "a7 jsr d16(a7)" : "a7 jsr (a7)"]++;
    return true;
  }

  /* a jump over junk */
  bool jmp_over() {
    const snap s0 = save();
    int kind = static_cast<int>(rnd(7));
    int an = -1;
    if(kind == 2 or kind == 3) {
      an = free_areg();
      if(an < 0) kind = 0;
    }
    static const uint32_t jlen[7] = {4, 6, 2, 4, 4, 4, 4};
    const uint32_t setup_len = (kind == 2 or kind == 3 or kind >= 5) ? 6 : 0;
    const uint32_t j = pc + setup_len;
    const uint32_t nj = 1 + rnd(12);
    const uint32_t t = j + jlen[kind] + 2 * nj;
    const int16_t d = static_cast<int16_t>((static_cast<int>(rnd(256)) - 128) * 2);
    std::vector<uint16_t> c;
    if(kind >= 5) {
      bool sa = false;
      int sr = 0;
      uint32_t sv = 0;
      if(not idx_jump(0x4ec0, kind == 6, j, t, sa, sr, sv, c)) {
	restore(s0);
	return false;
      }
      set_reg(sa, sr, sv);
    }
    else if(setup_len) set_reg(true, an, kind == 2 ? t : t - static_cast<uint32_t>(static_cast<int32_t>(d)));
    switch(kind) {
    case 5: case 6: break;
    case 0: c = {0x4efa, static_cast<uint16_t>(t - (j + 2))}; break;
    case 1: c = {0x4ef9, static_cast<uint16_t>(t >> 16), static_cast<uint16_t>(t)}; break;
    case 2: c = {static_cast<uint16_t>(0x4ed0 | an)}; break;
    case 3: c = {static_cast<uint16_t>(0x4ee8 | an), static_cast<uint16_t>(d)}; break;
    default: c = {0x6000, static_cast<uint16_t>(t - (j + 2))}; break;
    }
    if(not emit_ctl(c) or ref.pc() != t) {
      restore(s0);
      return false;
    }
    for(uint32_t i = 0; i < nj; i++) {
      put16(pc + 2 * i, rnd(2) ? cand[rnd(static_cast<uint32_t>(cand.size()))] : ext_word());
    }
    pc = t;
    static const char *const names[7] = {"jmp d16(pc)", "jmp abs.l", "jmp (an)", "jmp d16(an)", "bra.w",
					 "jmp (d8,an,xn)", "jmp (d8,pc,xn)"};
    built[std::string("jump ") + names[kind]]++;
    return true;
  }

  /* a constant pool */
  bool pool() {
    const snap s0 = save();
    const uint32_t n = 2 + rnd(14);
    if(not emit_ctl({0x6000, static_cast<uint16_t>(4 * n + 2)})) {
      restore(s0);
      return false;
    }
    for(uint32_t i = 0; i < 2 * n; i++) put16(pc + 2 * i, static_cast<uint16_t>(rng()));
    g_pools.emplace_back(pc, pc + 4 * n);
    pc += 4 * n;
    built["pool"]++;
    return true;
  }

  /* a d16(PC) load from the last pool */
  bool pool_load() {
    if(g_pools.empty()) return false;
    const auto p = g_pools.back();
    const int sz = static_cast<int>(rnd(3));   /* b w l */
    const uint32_t nb = 1u << sz;
    uint32_t a = p.first + rnd(p.second - p.first - nb + 1);
    a &= ~(nb - 1);
    if(a < p.first) a += nb;
    const int64_t disp = static_cast<int64_t>(a) - static_cast<int64_t>(pc + 2);
    if(disp < -32768 or disp > 32767) return false;
    const int dn = static_cast<int>(rnd(8));
    static const uint16_t move_sz[3] = {1, 3, 2};
    uint16_t op;
    switch(rnd(5)) {
    case 0: op = static_cast<uint16_t>((move_sz[sz] << 12) | (dn << 9) | 0x3a); break;
    case 1: {
      static const uint16_t base[5] = {0xd000, 0x9000, 0xc000, 0x8000, 0xb000};
      op = static_cast<uint16_t>(base[rnd(5)] | (dn << 9) | (sz << 6) | 0x3a);
      break;
    }
    case 2: op = static_cast<uint16_t>(0x4a3a | (sz << 6)); break;
    case 3: op = static_cast<uint16_t>(sz == 1 ? (0x307a | (dn << 9)) : (0x207a | (dn << 9))); break;   /* movea */
    default: op = static_cast<uint16_t>(0x41fa | (dn << 9)); break;   /* lea */
    }
    put(pc, {op, static_cast<uint16_t>(disp)});
    if(not exec_one(false)) return false;
    pc = ref.pc();
    built["pool load"]++;
    return true;
  }
};

bool cf_gen::item(int nest) {
  const uint32_t r = rnd(100);
  bool ok = false;
  if(r < 2) ok = a7_stack();
  else if(r < 4) ok = a7_jsr();
  else if(r < 52) ok = false;
  else if(r < 61) ok = fwd_branch();
  else if(r < 68) ok = loop();
  else if(r < 76) ok = call_new((depth == 0 and rnd(6) == 0) ? 9 + static_cast<int>(rnd(4)) : 0);
  else if(r < 82) ok = call_old();
  else if(r < 86) ok = jmp_over();
  else if(r < 89) ok = pool();
  else ok = pool_load();
  /* --afault: a page break before one item in BREAK_BIAS / 2 (an item is
   * about two instructions) */
  if(g_afault and rnd(BREAK_BIAS / 2) == 0) page_break();
  (void)nest;
  if(not ok) random_insn();
  return ok;
}

/* the image's bus for the generator's own check */
struct img_bus : m68k_bus {
  std::vector<uint8_t> *m = nullptr;
  bool read(uint32_t pa, int size, uint32_t &v) override {
    v = 0;
    for(int i = 0; i < size; i++) v = (v << 8) | ((pa + i < MEM_SZ) ? (*m)[pa + i] : 0);
    return true;
  }
  bool write(uint32_t pa, int size, uint32_t v) override {
    for(int i = 0; i < size; i++) {
      if(pa + i < MEM_SZ) (*m)[pa + i] = static_cast<uint8_t>(v >> (8 * (size - 1 - i)));
    }
    return true;
  }
};

int gen_cf(uint64_t seed, int n, const std::string &out_name, const std::string &stats_name) {
  cf_gen g(seed);
  g_probe_ref = &g.ref;
  for(uint32_t a = R1_LO; a < R1_HI; a++) g_mem[a] = static_cast<uint8_t>(g.rng());
  for(uint32_t a = R2_LO; a < R2_HI; a++) g_mem[a] = static_cast<uint8_t>(g.rng());
  if(g_mmu) mmu_tables(seed);
  const std::vector<uint8_t> init = g_mem;
  {
    zero_mem z;
    for(uint32_t op = 0; op < 65536; op++) {
      if(op == fe68k::HALT_OPWORD or cp1(op)) continue;
      const Flow f = select_flow(static_cast<uint16_t>(op), 0x2700, CODE, z);
      const Flow fu = select_flow(static_cast<uint16_t>(op), 0x0000, CODE, z);
      int cls = fe68k::BC_NONE;
      if(g_no_mc and fe68k::eff_flow(f, fu).kind == K_MILLICODE) continue;
      if(fe68k::scope(f, fu, true, nullptr, &cls, fe68k::idx_min(), nullptr, not g_s4, nullptr, s6(),
		      static_cast<int>(op)).empty() and
	 cls == fe68k::BC_NONE) {
	const Flow &e = fe68k::eff_flow(f, fu);
	if(s6() and fe68k::decode_exc_vector(static_cast<int>(op), e) != 0) {
	  g.exc_cand.push_back(static_cast<uint16_t>(op));
	  continue;
	}
	if(e.kind == K_MILLICODE) {
	  g.mc_cand.add(e.mc_entry, static_cast<uint16_t>(op));
	}
	if(s6() and e.kind == K_MILLICODE and not fe68k::mc_scope(e.mc_entry).exits) {
	  continue;
	}
	g.cand.push_back(static_cast<uint16_t>(op));
      }
    }
  }
  if(not g_no_mc) add_mc_ext_forms(g.mc_cand);
  if(g_mmu) {
    g_mmu_setup = true;
    for(const auto &w : mmu_prologue()) {
      if(not g.emit_ctl(w)) {
	std::cerr << "m68k_gen: the MMU prologue rejected at " << std::hex << g.pc << std::dec << "\n";
	return 1;
      }
    }
    g_mmu_setup = false;
  }
  for(int r = 0; r < 8; r++) g.set_reg(false, r, static_cast<uint32_t>(g.rng()));
  for(int r = 0; r < 8; r++) g.set_reg(true, r, g.data_addr());
  if(s6()) {
    /* S6: the interrupt mask down (as main's) */
    if(not g.emit_ctl({0x027c, 0xf8ff})) {
      std::cerr << "m68k_gen: the unmask rejected\n";
      return 1;
    }
  }
  while(g.dyn < static_cast<uint64_t>(n)) {
    if(g.pc + 0x1000 > R2_LO) {
      std::cerr << "m68k_gen: out of code space\n";
      return 1;
    }
    g.item(0);
  }
  const uint32_t halt_pc = g.pc;
  put16(g.pc, fe68k::HALT_OPWORD);
  put16(g.pc + 2, fe68k::HALT_OPWORD);
  const uint32_t code_end = (g.pc + 4 + 3) & ~3u;

  /* the check: the image run again on a fresh reference */
  std::vector<uint8_t> img = init;
  for(uint32_t a = CODE; a < code_end; a++) img[a] = g_mem[a];
  const std::vector<uint8_t> img0 = img;
  img_bus ib;
  ib.m = &img;
  m68k_ref r2(&ib, CODE);
  r2.set_cacr(CORE_CACR);
  uint64_t steps = 0;
  std::map<std::string, uint64_t> mnem, eas, classes;
  while(r2.pc() != halt_pc and steps <= g.dyn) {
    const uint32_t at = r2.pc();
    const std::string dis = r2.disasm(at);
    std::string mn = dis.substr(0, dis.find(' '));
    if(mn == "(bad)") mn = "(bad)";
    mnem[mn]++;
    for(const std::string &c : ea_classes(dis)) eas[c]++;
    zero_mem z;
    const uint16_t op = static_cast<uint16_t>((img[at] << 8) | img[at + 1]);
    const Flow f = select_flow(op, 0x2700, at, z);
    int cls = fe68k::BC_NONE;
    fe68k::scope(f, f, true, nullptr, &cls);
    r2.step();
    if(cls != fe68k::BC_NONE) {
      classes[std::string(fe68k::BC_NAMES[cls]) + ((r2.pc() == at + static_cast<uint32_t>(f.ilen)) ? " not taken" : " taken")]++;
    }
    ++steps;
  }
  bool same = (r2.pc() == halt_pc and steps == g.dyn and r2.sr() == g.ref.sr());
  for(int i = 0; i < 8; i++) same = same and r2.d(i) == g.ref.d(i) and r2.a(i) == g.ref.a(i);
  for(uint32_t a = 0; a < MEM_SZ and same; a++) {
    /* (past the end, g_mem keeps the tries' bytes) */
    if((a < code_end or a >= R2_LO) and not in_tbl(a, 1)) same = (img[a] == g_mem[a]);
  }
  if(not same) {
    std::cerr << "m68k_gen: the program does not replay: " << steps << " steps (generated " << g.dyn << "), pc "
	      << std::hex << r2.pc() << " (end " << halt_pc << ")" << std::dec << "\n";
    return 1;
  }

  std::ofstream o(out_name);
  o << "# m68k_gen --cf --seed " << seed << " --n " << n << ": " << g.dyn << " instructions executed\n";
  auto words = [&](uint32_t lo, uint32_t hi, const std::vector<uint8_t> &im) {
    char b[16];
    snprintf(b, sizeof b, "@%x\n", lo);
    o << b;
    for(uint32_t a = lo; a < hi; a += 4) {
      snprintf(b, sizeof b, "%02x%02x%02x%02x", im[a], im[a + 1], im[a + 2], im[a + 3]);
      o << b << (((a - lo) % 32 == 28) ? "\n" : " ");
    }
    o << "\n";
  };
  words(R1_LO, R1_HI, img0);
  words(R2_LO, R2_HI, img0);
  words(CODE, code_end, img0);
  if(s6()) {
    words(0, VEC_HI, img0);
    words(HCODE, (g_hcode_end + 3) & ~3u, img0);
  }
  if(g_mmu) words(TBL_LO, TBL_HI, img0);
  o << "entry " << std::hex << CODE << std::dec << "\n";
  if(not stats_name.empty()) {
    std::ofstream st(stats_name);
    st << "instructions " << g.dyn << " setup 0 tries 0\n";
    st << "code_bytes " << (code_end - CODE) << " rollbacks " << g.rollbacks << "\n";
    for(auto &kv : mnem) st << "mnem " << kv.first << " " << kv.second << "\n";
    for(auto &kv : eas) st << "ea " << kv.first << " " << kv.second << "\n";
    for(auto &kv : classes) st << "branch " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.built) st << "construct " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.idx_made) st << "index " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.mc_made) st << "millicode " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.movem_made) st << "movem " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.move16_made) st << "move16 " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.fp_made) st << "fp " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.long_made) st << "longflow " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.exc_made) st << "exception " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.rejects) st << "reject " << kv.second << " " << kv.first << "\n";
    for(auto &kv : g.disagree) st << "disagree " << kv.second << " " << kv.first << " e.g. " << g.disagree_ex[kv.first] << "\n";
    if(g_afault) st << "afault faults " << g.afaults << " breaks " << g.breaks << "\n";
  }
  return 0;
}

}  // namespace

int main(int argc, char **argv) {
  uint64_t seed = 1;
  int n = 1000;
  std::string out_name = "prog.hex", stats_name;
  bool cf = false;
  for(int i = 1; i < argc; i++) {
    std::string a = argv[i];
    if(a == "--cf") cf = true;
    else if(a == "--no-mc") g_no_mc = true;
    else if(a == "--s4") g_s4 = true;
    else if(a == "--s5") g_s5 = true;
    else if(a == "--mmu") g_mmu = true;
    else if(a == "--afault") g_mmu = g_afault = true;
    else if(a == "--unc") g_mmu = g_unc = true;
    else if(a == "--itlb") g_mmu = g_itlb = true;
    else if(a == "--misalign") g_misalign = true;
    else if(a == "--fp") g_fp = true;
    else if(a == "--seed" and i + 1 < argc) seed = std::stoull(argv[++i]);
    else if(a == "--n" and i + 1 < argc) n = std::stoi(argv[++i]);
    else if(a == "-o" and i + 1 < argc) out_name = argv[++i];
    else if(a == "--stats" and i + 1 < argc) stats_name = argv[++i];
    else {
      std::cerr << "usage: m68k_gen [--cf] [--no-mc] [--s4] [--s5] [--mmu] [--afault] [--unc] [--itlb] [--misalign] --seed S --n N -o prog.hex [--stats stats.txt]\n";
      return 2;
    }
  }
  if(g_afault and not s6()) {
    std::cerr << "m68k_gen: --afault needs the S6 programs (not --s4 / --s5)\n";
    return 2;
  }
  /* (--afault: h_acc's page shift; mmu_tables sets the same) */
  if(g_afault) g_mmu_tc = (seed & 1) ? 0xc000 : 0x8000;
  if(s6()) {
    install_handlers();
  }
  /* --misalign: every instruction's scope is its misaligned re-run's too (its
   * flow split into byte pieces must be deliverable: fe68k_scope.hh
   * scope_mis), whether or not its accesses turn out misaligned (the flow
   * model's and the reference's accesses differ: q800sim's bitfields are
   * byte-wise) */
  fe68k::scope_mis() = g_misalign;
  if(cf) {
    g_cf = true;
    return gen_cf(seed, n, out_name, stats_name);
  }
  std::mt19937_64 rng(seed);
  auto rnd = [&](uint32_t k) { return static_cast<uint32_t>(rng() % k); };

  /* the candidate opwords, by line (opword >> 12): in the slice with zero
   * extension words (rechecked with the real ones) */
  std::vector<uint16_t> lines[16];
  mc_pool mc_cands;   /* the millicode ones (S4), drawn 1 in MC_BIAS */
  /* S6: the opwords that always take an exception -- those decode raises
   * one for (illegal, unimplemented line F, MOVEM's illegal modes), drawn 1
   * in EXC_BIAS, and the routines that always raise one (TRAP, ILLEGAL,
   * line A), drawn only through the millicode pool */
  std::vector<uint16_t> exc_cands;
  {
    zero_mem z;
    for(uint32_t op = 0; op < 65536; op++) {
      if(op == fe68k::HALT_OPWORD or cp1(op)) continue;
      const Flow f = select_flow(static_cast<uint16_t>(op), 0x2700, CODE, z);
      const Flow fu = select_flow(static_cast<uint16_t>(op), 0x0000, CODE, z);
      if(g_no_mc and fe68k::eff_flow(f, fu).kind == K_MILLICODE) continue;
      if(fe68k::s1_scope(f, fu, nullptr, fe68k::idx_min(), not g_s4, s6(), static_cast<int>(op)).empty()) {
	const Flow &e = fe68k::eff_flow(f, fu);
	if(s6() and fe68k::decode_exc_vector(static_cast<int>(op), e) != 0) {
	  exc_cands.push_back(static_cast<uint16_t>(op));
	  continue;
	}
	if(e.kind == K_MILLICODE) {
	  mc_cands.add(e.mc_entry, static_cast<uint16_t>(op));
	}
	if(s6() and e.kind == K_MILLICODE and not fe68k::mc_scope(e.mc_entry).exits) {
	  continue;
	}
	lines[op >> 12].push_back(static_cast<uint16_t>(op));
      }
    }
  }
  if(not g_no_mc) add_mc_ext_forms(mc_cands);
  std::vector<int> line_ids;
  for(int l = 0; l < 16; l++) {
    if(not lines[l].empty()) line_ids.push_back(l);
  }

  for(uint32_t a = R1_LO; a < R1_HI; a++) g_mem[a] = static_cast<uint8_t>(rng());
  for(uint32_t a = R2_LO; a < R2_HI; a++) g_mem[a] = static_cast<uint8_t>(rng());
  if(g_mmu) mmu_tables(seed);

  gen_bus bus;
  g_pend0 = &bus.pend0;
  m68k_ref ref(&bus, CODE);
  ref.set_cacr(CORE_CACR);
  g_probe_ref = &ref;
  uint32_t pc = CODE;
  uint64_t n_afault = 0, n_afault_steps = 0, n_breaks = 0;
  std::map<std::string, uint64_t> rejects, disagree, mnem, eas, mc_made, long_made, movem_made, exc_made, move16_made;
  std::map<std::string, std::string> disagree_ex;
  uint64_t n_random = 0, n_setup = 0, tries = 0, n_hsteps = 0, n_user = 0;

  /* run the instruction at pc on the reference (and the model); keep it if it
   * is good.  forced: a setup instruction, which must be */
  /* S6: the generator's user-state construct sets this for its ANDI to SR */
  bool to_user = false;
  auto attempt = [&](bool forced) -> bool {
    const uint16_t op = static_cast<uint16_t>((g_mem[pc] << 8) | g_mem[pc + 1]);
    model_mem mm;
    const Flow f = select_flow(op, 0x2700, pc, mm);
    const Flow fu = select_flow(op, 0x0000, pc, mm);
    /* the flow the front end runs (an SR-dependent selection: its millicode) */
    const Flow &fe = fe68k::eff_flow(f, fu);
    const bool mc = (fe.kind == K_MILLICODE);
    int ilen = fe.ilen;
    int chunks = 1;
    int xvec = 0;   /* S6: an exception decode raises */
    const std::string scope = (g_no_mc and mc) ? std::string("flow kind millicode (S4)")
					       : fe68k::scope_at(f, fu, false, mm, pc, nullptr, nullptr, &ilen, not g_s4, &chunks,
								 s6(), &xvec);
    if(not scope.empty()) {
      rejects["out of slice: " + scope]++;
      return false;
    }
    /* a millicode instruction may be longer than its brief-format length
     * (full-format extension words; the routine corrects x4): up to MC_XLEN
     * more bytes, if the model's routine agrees */
    const int MC_XLEN = 20;
    /* the reference */
    const m68k_ref saved = ref;
    bus.pend.clear();
    bus.pend0.clear();
    bus.violation = false;
    bus.ilo = pc;
    bus.ihi = pc + static_cast<uint32_t>(ilen + (mc ? MC_XLEN : 0));
    bus.fetch_end = 0;
    mm.ilo = bus.ilo;
    mm.ihi = bus.ihi;
    uisa_m68k_state pre;
    for(int i = 0; i < 8; i++) {
      pre.r[i] = ref.d(i);
      pre.r[8 + i] = ref.a(i);
    }
    pre.pc = pc;
    pre.sr = ref.sr();
    for(int i = 0; i < UISA_CTL_NUM; i++) pre.ctl[i] = ref.ctl(i);

    fp_state(ref, pre);
    const uint16_t sr0 = ref.sr();
    const uint16_t ext1 = static_cast<uint16_t>((g_mem[pc + 2] << 8) | g_mem[pc + 3]);
    bus.exc_ok = s6();
    bus.mis.clear();
    ref.step();
    /* --afault: access faults first (h_acc, then the instruction again) */
    uint64_t af_steps = 0;
    int af_n = 0;
    if(g_afault) {
      const std::string w = afault_rounds(ref, bus, pc, af_steps, af_n, mc ? fe.mc_entry : -1);
      if(not w.empty()) {
	rejects[w]++;
	ref = saved;
	if(forced) {
	  std::cerr << "m68k_gen: setup instruction " << std::hex << op << " rejected at " << pc << std::dec << ": " << w << "\n";
	  exit(1);
	}
	return false;
      }
    }
    if(s6() and in_handler(ref.pc())) {
      /* S6: the instruction took an exception: the model (the instruction
       * and the exception entry, against the reference at the handler),
       * then the handler to its RTE, as one step of the generator */
      std::string why6 = bus.violation ? bus.why : ref.halted() ? std::string("halted") : check_mis(bus, true, ref.a(7));
      if(why6.empty() and not exc_routine_ok(fe)) why6 = "an exception from a routine with a gfault inside a call";
      const uint32_t fetch_end0 = bus.fetch_end;
      if(why6.empty() and xvec == 0 and (fe.kind == K_PLA or fe.kind == K_MILLICODE)) {
	Machine m;
	setup(m, mm, op, pre);
	const uint32_t model_pc = exec_flow(m, fe);
	uisa_m68k_state post;
	for(int i = 0; i < 8; i++) {
	  post.r[i] = ref.d(i);
	  post.r[8 + i] = ref.a(i);
	}
	post.pc = ref.pc();
	post.sr = ref.sr();
	for(int i = 0; i < UISA_CTL_NUM; i++) post.ctl[i] = ref.ctl(i);

	fp_state(ref, post);
	std::string bad;
	if(mm.bad) {
	  why6 = mm.why;
	}
	else if(m.fail != R_MATCH) {
	  bad = std::string("model: ") + R_NAMES[m.fail] + " " + m.why;
	}
	else {
	  const int r = compare_regs(m, post, model_pc);
	  if(r != R_MATCH) bad = std::string("flow vs 68040 (exception): ") + R_NAMES[r];
	  else if(mm.st != bus.pend) bad = "flow vs 68040 (exception): stores";
	}
	if(not bad.empty()) {
	  char ow[8];
	  snprintf(ow, sizeof ow, "%04x", op);
	  const std::string dis = m68k_ref(saved).disasm(pc);
	  const std::string key = bad + " [" + dis.substr(0, dis.find(' ')) + "]";
	  if(disagree[key]++ == 0) disagree_ex[key] = std::string(ow) + " " + dis;
	  why6 = "flow vs 68040";
	}
      }
      uint64_t hsteps = 0;
      int vec = -1;
      uint32_t cont = 0;
      if(why6.empty()) {
	cont = run_handler(ref, bus, hsteps, vec, why6);
      }
      if(why6.empty()) {
	const bool okc = fault_vec(vec) ? (cont == pc + 2)
					: (cont > pc and cont <= pc + static_cast<uint32_t>(ilen + (mc ? MC_XLEN : 0)) and
					   ((cont - pc) & 1) == 0);
	if(not okc) why6 = "an exception that returns elsewhere";
	/* a decode-time exception: the reference's vector must be the one the
	 * front end raises (both were never compared before seed 96243) */
	if(why6.empty() and xvec != 0 and vec != xvec) why6 = "a decode-time exception with another vector";
      }
      if(why6.empty()) why6 = machine_gate(op, ext1, ref.sr(), sr0, false);
      if(why6.empty() and (fetch_end0 > cont or mm.load_end > cont)) why6 = "read of the code past the instruction";
      if(why6.empty() and not irq_safe(ref)) why6 = "the interrupt stack pointer";
      if(not why6.empty()) {
	if(why6 != "flow vs 68040") rejects[why6]++;
	ref = saved;
	if(forced) {
	  std::cerr << "m68k_gen: setup instruction " << std::hex << op << " rejected at " << pc << std::dec << ": " << why6 << " (" << m68k_ref(saved).disasm(pc) << ")\n";
	  exit(1);
	}
	return false;
      }
      commit_pend0(bus, nullptr);
      for(auto &kv : bus.pend) {
	g_mem[kv.first] = kv.second;
	g_wt[kv.first] = g_t;
      }
      mark_poison(ref);
      ++g_kept;
      n_hsteps += hsteps + af_steps;
      n_afault += static_cast<uint64_t>(af_n);
      n_afault_steps += af_steps;
      {
	const std::string dis = m68k_ref(saved).disasm(pc);
	std::string mn = dis.substr(0, dis.find(' '));
	if(mn == "(bad)") {
	  char ow[16];
	  snprintf(ow, sizeof ow, "(bad:%04x)", op);
	  mn = ow;
	}
	mnem[mn]++;
	exc_made["vector " + std::to_string(vec) + (xvec ? " (decode)" : "") + ((sr0 & 0x2000) ? "" : " (user)")]++;
      }
      pc = cont;
      return true;
    }
    if(s6()) {
      const std::string m6 = check_mis(bus, false, 0);
      if(not m6.empty() and not bus.violation) {
	bus.violation = true;
	bus.why = m6;
      }
    }
    const uint32_t rlen = ref.pc() - pc;
    const bool longer = mc and rlen > static_cast<uint32_t>(ilen) and rlen <= static_cast<uint32_t>(ilen + MC_XLEN) and
      (rlen & 1) == 0;
    std::string gate = machine_gate(op, ext1, ref.sr(), sr0, to_user);
    if(gate.empty() and s6() and not irq_safe(ref)) {
      gate = "the interrupt stack pointer";
    }
    if(bus.violation or (ref.pc() != pc + static_cast<uint32_t>(ilen) and not longer) or ref.halted() or
       not gate.empty()) {
      rejects[bus.violation ? bus.why : not gate.empty() ? gate : "exception or control flow"]++;
      ref = saved;
      if(forced) {
	std::cerr << "m68k_gen: setup instruction rejected at " << std::hex << pc << std::dec << "\n";
	exit(1);
      }
      return false;
    }
    /* the uisa model of the flow */
    Machine m;
    setup(m, mm, op, pre);
    const uint32_t model_pc = exec_flow(m, fe);
    if(longer and model_pc != ref.pc()) {
      rejects["exception or control flow"]++;
      ref = saved;
      return false;
    }
    if(longer) {
      ilen = static_cast<int>(rlen);
    }
    /* reads in the widened window past the instruction's final length are
     * of code not yet written (e.g. a d16(PC) operand there): not its own */
    if(bus.fetch_end > pc + static_cast<uint32_t>(ilen) or mm.load_end > pc + static_cast<uint32_t>(ilen)) {
      rejects["read of the code past the instruction"]++;
      ref = saved;
      return false;
    }
    uisa_m68k_state post;
    for(int i = 0; i < 8; i++) {
      post.r[i] = ref.d(i);
      post.r[8 + i] = ref.a(i);
    }
    post.pc = ref.pc();
    post.sr = ref.sr();
    for(int i = 0; i < UISA_CTL_NUM; i++) post.ctl[i] = ref.ctl(i);

    fp_state(ref, post);
    std::string bad;
    if(mm.bad) {
      bad = mm.why;
      rejects[bad]++;
      ref = saved;
      return false;
    }
    if(m.fail != R_MATCH) {
      bad = std::string("model: ") + R_NAMES[m.fail] + " " + m.why;
    }
    else {
      const int r = compare_regs(m, post, model_pc);
      if(r != R_MATCH) bad = std::string("flow vs 68040: ") + R_NAMES[r];
      else if(mm.st != bus.pend) bad = "flow vs 68040: stores";
    }
    if(not bad.empty()) {
      char ow[8];
      snprintf(ow, sizeof ow, "%04x", op);
      const std::string key = bad + " [" + ref.disasm(pc).substr(0, ref.disasm(pc).find(' ')) + "]";
      if(disagree[key]++ == 0) disagree_ex[key] = std::string(ow) + " " + ref.disasm(pc);
      ref = saved;
      if(forced) {
	std::cerr << "m68k_gen: setup instruction disagrees at " << std::hex << pc << std::dec << ": " << bad << "\n";
	exit(1);
      }
      return false;
    }
    commit_pend0(bus, nullptr);
    for(auto &kv : bus.pend) g_mem[kv.first] = kv.second;
    if(s6()) {
      for(auto &kv : bus.pend) g_wt[kv.first] = g_t;
      mark_poison(ref);
    }
    ++g_kept;
    n_afault += static_cast<uint64_t>(af_n);
    n_afault_steps += af_steps;
    n_hsteps += af_steps;
    if(af_n != 0) {
      const std::string dis = ref.disasm(pc);
      exc_made["vector 2 (access fault)" + std::string((pre.sr & 0x2000) ? "" : " (user)") +
	       (mc ? " millicode" : chunks > 1 ? " long flow" : "")] += static_cast<uint64_t>(af_n);
    }
    if(cache_op(op)) g_last_cache = g_kept;
    if(not forced) {
      const std::string dis = ref.disasm(pc);
      std::string mn = dis.substr(0, dis.find(' '));
      if(mn == "(bad)") {
	/* capstone cannot disassemble it: name it by its opword */
	char ow[16];
	snprintf(ow, sizeof ow, "(bad:%04x)", op);
	mn = ow;
      }
      mnem[mn]++;
      for(const std::string &c : ea_classes(dis)) eas[c]++;
      if(mc) {
	char e[32];
	snprintf(e, sizeof e, "%x", fe.mc_entry);
	mc_made[std::string(e) + " " + mn]++;
      }
      if(chunks > 1) {
	long_made[long_class(op, fe) + " in " + std::to_string(chunks) + " ICQ instructions"]++;
      }
    }
    pc += static_cast<uint32_t>(ilen);
    return true;
  };

  auto set_reg = [&](bool addr, int r, uint32_t v) {
    if(g_misalign and addr and r == 7) v &= ~1u;   /* (an even stack pointer) */
    put16(pc, static_cast<uint16_t>((addr ? 0x207c : 0x203c) | (r << 9)));
    put16(pc + 2, static_cast<uint16_t>(v >> 16));
    put16(pc + 4, static_cast<uint16_t>(v));
    attempt(true);
    ++n_setup;
  };
  /* (--afault: on pages that could hold the stack: a7 may be set to it) */
  auto data_addr = [&]() -> uint32_t {
    for(;;) {
      uint32_t a = (rnd(4) == 0) ? R1_LO + 0x400 + 4 * rnd((R1_HI - R1_LO - 0x800) / 4)
				 : R2_LO + 0x1000 + 4 * rnd((R2_HI - R2_LO - 0x2000) / 4);
      if(g_misalign) a = mis_addr(a, rng);
      if(stack_page_ok(a) and stack_page_ok(a - GUARD - 64)) return a;
    }
  };
  auto ext_word = [&]() -> uint16_t {
    switch(rnd(6)) {
    case 0: return static_cast<uint16_t>(rng());
    case 1: return static_cast<uint16_t>(static_cast<int16_t>(rnd(512)) - 256) & (g_misalign ? 0xffff : 0xfffe);
    case 2: return static_cast<uint16_t>(static_cast<int16_t>(rnd(64)) - 32) & (g_misalign ? 0xffff : 0xfffc);
    case 3: return static_cast<uint16_t>(R1_LO + 0x100 + 4 * rnd((R1_HI - R1_LO - 0x200) / 4));
    case 4: return static_cast<uint16_t>(R2_LO >> 16);
    default: return static_cast<uint16_t>(rnd(16));
    }
  };

  if(g_mmu) {
    g_mmu_setup = true;
    for(const auto &w : mmu_prologue()) {
      for(size_t k = 0; k < w.size(); k++) put16(pc + 2 * static_cast<uint32_t>(k), w[k]);
      attempt(true);
      ++n_setup;
    }
    g_mmu_setup = false;
  }
  for(int r = 0; r < 8; r++) set_reg(false, r, static_cast<uint32_t>(rng()));
  for(int r = 0; r < 8; r++) set_reg(true, r, data_addr());
  /* S6: the interrupt mask down (ANDI #$F8FF,SR): interrupts may come from
   * here on; random SR writes move it, and every 256 instructions it comes
   * down again */
  auto unmask = [&]() {
    put16(pc, 0x027c);
    put16(pc + 2, 0xf8ff);
    attempt(true);
    ++n_setup;
  };
  if(s6()) {
    unmask();
  }

  std::map<std::string, uint64_t> idx_made;
  idx_maker im(rng);
  im.reg = [&](int r) { return r < 8 ? ref.d(r) : ref.a(r - 8); };
  im.readable = [&](uint32_t a, int nb) { return in_data(a, nb); };
  im.load32 = [&](uint32_t a) {
    return static_cast<uint32_t>((g_mem[a] << 24) | (g_mem[a + 1] << 16) | (g_mem[a + 2] << 8) | g_mem[a + 3]);
  };
  movem_maker mvm(rng);
  mvm.reg = im.reg;
  mvm.im = &im;
  fp_maker fpm(rng);
  fpm.reg = im.reg;
  fpm.data_addr = data_addr;
  std::map<std::string, uint64_t> fp_made;

  int user_left = 0;
  while(n_random < static_cast<uint64_t>(n)) {
    if(pc + 64 > R2_LO) {
      std::cerr << "m68k_gen: out of code space\n";
      return 1;
    }
    /* S6: user state.  Now and then (in supervisor state) the program sets
     * the USP and clears S (MOVE A6,USP; ANDI #$DFFF,SR); after USER_LEN
     * instructions it takes TRAP #15 (h_super) back.  Random instructions
     * may leave it sooner the same way */
    if(s6()) {
      const uint32_t USER_BIAS = 150;
      if((ref.sr() & 0x2000) and n_random > 16 and rnd(USER_BIAS) == 0) {
	/* (the ISP the user state leaves behind: TRAP #15's frame goes there) */
	set_reg(true, 7, data_addr());
	set_reg(true, 6, data_addr());
	put16(pc, 0x4e66);
	attempt(true);
	put16(pc, 0x027c);
	put16(pc + 2, 0xdfff);
	to_user = true;
	attempt(true);
	to_user = false;
	user_left = 20 + static_cast<int>(rnd(100));
	++n_user;
      }
      else if(not(ref.sr() & 0x2000) and --user_left <= 0) {
	put16(pc, 0x4e4f);
	attempt(true);
      }
    }
    /* keep the address registers in the data regions */
    for(int r = 0; r < 8; r++) {
      const uint32_t a = ref.a(r);
      const bool ok = (a >= R1_LO + 0x400 and a < R1_HI - 0x400) or (a >= R2_LO + 0x400 and a < R2_HI - 0x400);
      if(not ok) set_reg(true, r, data_addr());
    }
    if((n_random % 64) == 63) set_reg(true, static_cast<int>(rnd(8)), data_addr());
    if(s6() and (n_random % 256) == 255 and (ref.sr() & 0x2000) and (ref.sr() & 0x0700) and (ref.a(7) & 1) == 0 and
       (in_range(ref.a(7) - GUARD, static_cast<int>(GUARD), R1_LO, R1_HI) or
	in_range(ref.a(7) - GUARD, static_cast<int>(GUARD), R2_LO, R2_HI)) and irq_safe_at(ref.a(7))) {
      unmask();
    }
    /* --afault: break the page an address register points into now and
     * then (supervisor state, not the interrupt stack's pages) */
    if(g_afault and (ref.sr() & 0x2000) and n_random > 16 and rnd(BREAK_BIAS) == 0) {
      std::vector<uint16_t> w;
      if(break_page(ref, rng, w, pc)) {
	for(size_t k = 0; k < w.size(); k++) put16(pc + 2 * static_cast<uint32_t>(k), w[k]);
	g_allow_tbl = true;
	attempt(true);
	g_allow_tbl = false;
	put16(pc, 0xf518);
	attempt(true);
	++n_breaks;
      }
    }
    bool kept = false;
    for(int t = 0; t < 2000 and not kept; t++) {
      ++tries;
      if(g_fp and rnd(2) == 0) {
	/* FP1: an FPU instruction, made */
	std::vector<uint16_t> w;
	if(not fpm.make(w, (ref.sr() & 0x2000) != 0)) continue;
	for(size_t k = 0; k < w.size(); k++) put16(pc + 2 * static_cast<uint32_t>(k), w[k]);
	for(size_t k = w.size(); k < 11; k++) put16(pc + 2 * static_cast<uint32_t>(k), ext_word());
	kept = attempt(false);
	if(kept) {
	  fp_made[fpm.last]++;
	  fpm.kept();
	}
	continue;
      }
      if(not g_s4 and rnd(MOVEM_BIAS) == 0) {
	/* S5: a MOVEM, made */
	std::vector<uint16_t> w;
	if(not mvm.make(pc, w)) continue;
	for(size_t k = 0; k < w.size(); k++) put16(pc + 2 * static_cast<uint32_t>(k), w[k]);
	kept = attempt(false);
	if(kept) {
	  movem_made[mvm.last]++;
	  for(const std::string &k : im.last) idx_made[k]++;
	}
	continue;
      }
      if(s6() and rnd(CAS_BIAS) == 0) {
	/* CAS: a CAS / CAS2, made (CAS_BIAS) */
	const bool two = rnd(3) == 0;
	const uint32_t szc = two ? 2 + rnd(2) : 1 + rnd(3);   /* 1 B, 2 W, 3 L */
	const uint32_t nb = (szc == 1) ? 1 : (szc == 2) ? 2 : 4;
	const uint32_t r1 = rnd(7), r2 = rnd(7), dc1 = rnd(8), dc2 = rnd(8), du1 = rnd(8), du2 = rnd(8);
	const auto operand = [&](uint32_t a) {
	  uint32_t v = 0;
	  for(uint32_t k = 0; k < nb; k++) v = (v << 8) | bus.byte(a + k);
	  return v;
	};
	const auto set_d = [&](uint32_t d, uint32_t v) {
	  put16(pc, static_cast<uint16_t>(0x203c | (d << 9)));
	  put16(pc + 2, static_cast<uint16_t>(v >> 16));
	  put16(pc + 4, static_cast<uint16_t>(v));
	  attempt(true);
	};
	if(rnd(2) == 0) {
	  set_d(dc1, operand(ref.a(static_cast<int>(r1))));
	  if(two and dc2 != dc1) set_d(dc2, operand(ref.a(static_cast<int>(r2))));
	}
	if(two) {
	  put16(pc, static_cast<uint16_t>((szc == 2) ? 0x0cfc : 0x0efc));
	  put16(pc + 2, static_cast<uint16_t>(((8 + r1) << 12) | (du1 << 6) | dc1));
	  put16(pc + 4, static_cast<uint16_t>(((8 + r2) << 12) | (du2 << 6) | dc2));
	}
	else {
	  put16(pc, static_cast<uint16_t>(0x08d0 | (szc << 9) | r1));   /* CAS.sz Dc,Du,(An) */
	  put16(pc + 2, static_cast<uint16_t>((du1 << 6) | dc1));
	}
	for(int k = two ? 3 : 2; k < 11; k++) put16(pc + 2 * k, ext_word());
	kept = attempt(false);
	continue;
      }
      if(s6() and rnd(MOVE16_BIAS) == 0) {
	/* MOVE16: (Ax)+,(Ay)+ (Ay = Ax one time in four) or an absolute form */
	const uint32_t form = rnd(6), ax = rnd(7), ay = (rnd(4) == 0) ? ax : rnd(7);
	std::string what;
	const std::vector<uint16_t> w = move16_words(form, ax, ay, ref.a(static_cast<int>(rnd(7))), &what);
	for(size_t k = 0; k < w.size(); k++) put16(pc + 2 * static_cast<uint32_t>(k), w[k]);
	for(size_t k = w.size(); k < 11; k++) put16(pc + 2 * static_cast<uint32_t>(k), ext_word());
	kept = attempt(false);
	if(kept) move16_made[what]++;
	continue;
      }
      const int l = line_ids[rnd(static_cast<uint32_t>(line_ids.size()))];
      if(s6() and not exc_cands.empty() and rnd(EXC_BIAS) == 0) {
	put16(pc, exc_cands[rnd(static_cast<uint32_t>(exc_cands.size()))]);
      }
      else if(not mc_cands.empty() and rnd(MC_BIAS) == 0) {
	put16(pc, mc_cands.draw(rng));
      }
      else {
	put16(pc, lines[l][rnd(static_cast<uint32_t>(lines[l].size()))]);
      }
      for(int k = 1; k < 11; k++) put16(pc + 2 * k, ext_word());
      const bool indexed = im.apply(pc);
      kept = attempt(false);
      if(kept and indexed) {
	for(const std::string &k : im.last) idx_made[k]++;
      }
    }
    if(not kept) {
      std::cerr << "m68k_gen: no instruction kept in 2000 tries at " << std::hex << pc << std::dec << "\n";
      if(getenv("GENDBG")) for(const auto &kv : rejects) std::cerr << "  " << kv.first << ": " << kv.second << "\n";
      return 1;
    }
    ++n_random;
  }
  put16(pc, fe68k::HALT_OPWORD);
  put16(pc + 2, fe68k::HALT_OPWORD);
  const uint32_t code_end = (pc + 4 + 3) & ~3u;

  /* the image: the data regions as they started (regenerated from the seed
   * stream would be fragile: they are kept in a copy) */
  std::ofstream o(out_name);
  o << "# m68k_gen --seed " << seed << " --n " << n << ": " << n_random << " random + " << n_setup
    << " setup instructions\n";
  auto words = [&](uint32_t lo, uint32_t hi, const std::vector<uint8_t> &img) {
    char b[16];
    snprintf(b, sizeof b, "@%x\n", lo);
    o << b;
    for(uint32_t a = lo; a < hi; a += 4) {
      snprintf(b, sizeof b, "%02x%02x%02x%02x", img[a], img[a + 1], img[a + 2], img[a + 3]);
      o << b << (((a - lo) % 32 == 28) ? "\n" : " ");
    }
    o << "\n";
  };
  /* the initial data: replay the fill */
  std::vector<uint8_t> init(MEM_SZ, 0);
  {
    std::mt19937_64 r2(seed);
    for(uint32_t a = R1_LO; a < R1_HI; a++) init[a] = static_cast<uint8_t>(r2());
    for(uint32_t a = R2_LO; a < R2_HI; a++) init[a] = static_cast<uint8_t>(r2());
  }
  words(R1_LO, R1_HI, init);
  words(R2_LO, R2_HI, init);
  words(CODE, code_end, g_mem);
  if(s6()) {
    words(0, VEC_HI, g_mem);
    words(HCODE, (g_hcode_end + 3) & ~3u, g_mem);
  }
  if(g_mmu) {
    std::vector<uint8_t> t(MEM_SZ, 0);
    std::copy(g_tbl0.begin(), g_tbl0.end(), t.begin() + TBL_LO);
    words(TBL_LO, TBL_HI, t);
  }
  o << "entry " << std::hex << CODE << std::dec << "\n";

  if(not stats_name.empty()) {
    std::ofstream st(stats_name);
    st << "instructions " << n_random << " setup " << n_setup << " tries " << tries << "\n";
    for(auto &kv : mnem) st << "mnem " << kv.first << " " << kv.second << "\n";
    for(auto &kv : eas) st << "ea " << kv.first << " " << kv.second << "\n";
    for(auto &kv : idx_made) st << "index " << kv.second << " " << kv.first << "\n";
    for(auto &kv : mc_made) st << "millicode " << kv.second << " " << kv.first << "\n";
    for(auto &kv : movem_made) st << "movem " << kv.second << " " << kv.first << "\n";
    for(auto &kv : move16_made) st << "move16 " << kv.second << " " << kv.first << "\n";
    for(auto &kv : long_made) st << "longflow " << kv.second << " " << kv.first << "\n";
    for(auto &kv : exc_made) st << "exception " << kv.second << " " << kv.first << "\n";
    for(auto &kv : fp_made) st << "fp " << kv.second << " " << kv.first << "\n";
    if(s6()) st << "s6 handler_steps " << n_hsteps << " user_segments " << n_user << "\n";
    if(g_afault) st << "afault faults " << n_afault << " steps " << n_afault_steps << " breaks " << n_breaks << "\n";
    for(auto &kv : rejects) st << "reject " << kv.second << " " << kv.first << "\n";
    for(auto &kv : disagree) st << "disagree " << kv.second << " " << kv.first << " e.g. " << disagree_ex[kv.first] << "\n";
  }
  return 0;
}
