// uisa_iss.hh: the co-sim checker's uisa ISS (top.cc), adapted from the uisa
// tree's compiler/tests/iss.h and built the same way, from the generated
// decoder and semantics (uisa.h, uisa_sem.inc; `make uisa-gen`).
//
// It models what the core implements: the base ops, the guest ops (gop_eval /
// gop_writeback, as the reference ISS in the uisa tree) with the 68k flags
// (N Z V C X; the base flag ops rdccr wrccr sel s bcc), the millicode
// predicate u and its ops (the probes, every um form, from the TTRs as the
// RTL's exec.sv w_pr_*, or with TC.E and no TTR match q800sim's table walk
// as the RTL's mmu040.sv: probe(); ld.c.N / st.c.N, which with u false make no
// access at all; b.u / b.nu -- not stu.c.N: locked sequences are not built),
// plain loads and
// stores and the writeback stores (st.N.pre / st.N.post) on one flat
// big-endian memory (every address space identity-mapped),
// all 64 registers, the CSRs, and the 4-deep millicode return stack, which
// this core keeps in the reserved registers r50..r53 (entry i in r50 + i; the
// RTL renames them, decode_uisa.sv), so rdg / wrg of g[18..21] see it.  The run
// ends at an instruction that stops it, which does not execute (the core does
// not retire it either): gexit, halt, an op the core does not implement
// (decode_uisa.sv makes them illegal; so is a two-address guest op whose rs1
// is not its rd, as is a writeback store whose rd is not its rs1), a guest
// op's trap (the zero divide), a misaligned access,
// a return-stack overflow / underflow, or a guest-space access the 68040 MMU
// stops (guest_xlate: a write through a write-protected transparent translation
// register, or TC.E set with no TTR match -- the table walker is not built;
// otherwise every address space is still identity-mapped), or an uncached guest
// access by an instruction the RTL runs as a multi-uop flow (would_be_flow:
// the RTL makes no access and traps for millicode, which is not built).  The side-effect
// test device (testdev, below) is at TESTDEV_BASE in every space; each
// architectural load of it is one device read.  cpush / cinv execute as no-ops (the
// ISS has no caches); top.cc makes the checker follow the RTL for stale fetches
// of unflushed self-modifying code and for the dirty lines a cinv discards
// (old_words, top.cc g_discards).
#ifndef __uisa_iss_hh__
#define __uisa_iss_hh__

#include <cstdint>
#include <cstdio>
#include <string>
#include <unordered_map>
#include <vector>

#include "sparse_mem.hh"
#include "uisa.h"

namespace uisa_iss {

using namespace uisa;

/* W3: a walked probe's MMUSR (TC.E set, no TTR match): q800sim's table walk
 * (m68k_ref::walk, cpu.cc mmu_translate) of va in memory m with TC / URP /
 * SRP, function code fc, probe.w (write).  commit: the probe executes (not
 * only stop_at's look) -- under top.cc --walk-um it then sets U / M as an
 * access's walk does.  Defined in top.cc (the ISS is header-only). */
bool walk_probe(sparse_mem &m, uint32_t tc, uint32_t urp, uint32_t srp, uint32_t fc, uint32_t va, bool write,
		bool commit, uint32_t &mmusr);

/* the stop codes (uop.vh `UISA_TT_*: the core reports them as the ROB head's
 * fault code) */
enum stop_t : int {
  STOP_NONE = 0,
  STOP_IACCESS = 0x01,
  STOP_ILLEGAL = 0x02,
  STOP_MISALIGN = 0x07,
  STOP_GEXIT = 0xe0,
  STOP_HALT = 0xe1,
  STOP_RS_OVF = 0xe2,
  STOP_RS_UNF = 0xe3,
  STOP_GREG = 0xe4,   /* rdg/wrg index 18-31: not a guest register */
  STOP_GTRAP = 0xe5,  /* a guest op's trap (gop_eval T != 0: the zero divide) */
  STOP_GACCESS = 0xe6,  /* guest access fault: a write to a TTR W (write-protected) region */
  STOP_GWALK = 0xe7,    /* guest MMU: TC.E set, no TTR match: the table walker is not built */
  STOP_GFLOW = 0xe8,    /* an uncached guest access by an instruction the RTL runs as a flow */
  STOP_PLAONLY = 0xe9,  /* PLA-only mode: not a fast-path instruction (dec68k.sv) */
};

static inline const char *stop_name(int s) {
  switch(s) {
  case STOP_NONE: return "none";
  case STOP_IACCESS: return "fetch fault";
  case STOP_ILLEGAL: return "illegal instruction";
  case STOP_MISALIGN: return "misaligned access";
  case STOP_GEXIT: return "gexit";
  case STOP_HALT: return "halt";
  case STOP_RS_OVF: return "mfault: return stack overflow";
  case STOP_RS_UNF: return "mfault: return stack underflow";
  case STOP_GREG: return "mfault: rdg/wrg index out of range";
  case STOP_GTRAP: return "guest trap";
  case STOP_GACCESS: return "guest access fault";
  case STOP_GWALK: return "guest MMU: table walk not implemented";
  case STOP_GFLOW: return "uncached access in a flow (millicode assist)";
  case STOP_PLAONLY: return "PLA-only: not a fast-path instruction";
  default: return "unknown";
  }
}

/* The side-effect test device: four 32-bit big-endian registers at TESTDEV_BASE,
 * outside RAM (machine.vh RAM_PA: hidden accesses to it are uncached; a
 * guest access is uncached when its TTR says CM noncachable).  Each bus read
 * reads one register, whatever its size (a byte or half takes those bytes of it):
 *   +0x0 TICK   a read counts itself and returns the number of TICK reads so far
 *   +0x4 COUNT  the number of side-effecting reads (TICK and FIFO) so far; no side effect
 *   +0x8 FIFO   successive values, TESTDEV_FIFO0 + 0, + 1, ...: a read pops one
 *   +0xc ID     reads TESTDEV_ID; a store to it resets the device (stores to the
 *               other registers are ignored)
 * top.cc keeps one for the RTL's memory port and the ISS one for its loads, so an
 * RTL that reads it more (or less) often than the program does reads different
 * values, which the register compare catches. */
static constexpr uint32_t TESTDEV_BASE = 0x50f00000;
static constexpr uint32_t TESTDEV_SIZE = 16;
static constexpr uint32_t TESTDEV_FIFO0 = 0xf1f00000;
static constexpr uint32_t TESTDEV_ID = 0x7e57de00;
static inline bool testdev_hit(uint32_t a) {
  return (a - TESTDEV_BASE) < TESTDEV_SIZE;
}
struct testdev {
  uint32_t ticks = 0, count = 0, fifo = 0;
  /* one bus read of n bytes at a (within one register) */
  uint32_t read(uint32_t a, int n) {
    const uint32_t off = (a - TESTDEV_BASE) & 15, reg = off >> 2;
    uint32_t v = 0;
    switch(reg) {
    case 0: ++count; v = ++ticks; break;
    case 1: v = count; break;
    case 2: ++count; v = TESTDEV_FIFO0 + fifo++; break;
    default: v = TESTDEV_ID; break;
    }
    /* the bytes off .. off + n - 1 of the big-endian register */
    const uint32_t sh = 8 * (4 - (off & 3) - static_cast<uint32_t>(n));
    return (n == 4) ? v : ((v >> sh) & MSK(8 * n));
  }
  void write(uint32_t a, int n, uint32_t v) {
    (void)n; (void)v;
    if((((a - TESTDEV_BASE) & 15) >> 2) == 3) {
      ticks = count = fifo = 0;
    }
  }
};

/* cas.N: the spec's compare-and-swap (both a load and a store) */
static inline bool is_cas(op_t op) {
  return std::string(OPS[op].mnem).compare(0, 4, "cas.") == 0;
}

/* the ops the core implements (decode_uisa.sv applies the same list) */
static inline bool implemented(op_t op) {
  /* every guest op, all forms (unit alu, mul and div) */
  if(OPS[op].gform != GF_NONE) {
    return true;
  }
  switch(op) {
  case UISA_RDCCR: case UISA_WRCCR:
  case UISA_SEL_T: case UISA_SEL_F: case UISA_SEL_HI: case UISA_SEL_LS: case UISA_SEL_CC: case UISA_SEL_CS:
  case UISA_SEL_NE: case UISA_SEL_EQ: case UISA_SEL_VC: case UISA_SEL_VS: case UISA_SEL_PL: case UISA_SEL_MI:
  case UISA_SEL_GE: case UISA_SEL_LT: case UISA_SEL_GT: case UISA_SEL_LE:
  case UISA_S_T: case UISA_S_F: case UISA_S_HI: case UISA_S_LS: case UISA_S_CC: case UISA_S_CS:
  case UISA_S_NE: case UISA_S_EQ: case UISA_S_VC: case UISA_S_VS: case UISA_S_PL: case UISA_S_MI:
  case UISA_S_GE: case UISA_S_LT: case UISA_S_GT: case UISA_S_LE:
  case UISA_BCC_T: case UISA_BCC_F: case UISA_BCC_HI: case UISA_BCC_LS: case UISA_BCC_CC: case UISA_BCC_CS:
  case UISA_BCC_NE: case UISA_BCC_EQ: case UISA_BCC_VC: case UISA_BCC_VS: case UISA_BCC_PL: case UISA_BCC_MI:
  case UISA_BCC_GE: case UISA_BCC_LT: case UISA_BCC_GT: case UISA_BCC_LE:
  case UISA_ADD: case UISA_SUB: case UISA_AND: case UISA_OR: case UISA_XOR: case UISA_ANDN: case UISA_ORN:
  case UISA_SLL: case UISA_SRL: case UISA_SRA: case UISA_ROL: case UISA_ROR: case UISA_SLT: case UISA_SLTU:
  case UISA_MIN: case UISA_MAX: case UISA_MINU: case UISA_MAXU:
  case UISA_MUL: case UISA_MULH: case UISA_MULHU: case UISA_DIV: case UISA_DIVU: case UISA_REM: case UISA_REMU:
  case UISA_CLZ: case UISA_CTZ: case UISA_CPOP: case UISA_REV8: case UISA_SEXT8: case UISA_SEXT16:
  case UISA_ZEXT8: case UISA_ZEXT16: case UISA_CZEQZ: case UISA_CZNEZ: case UISA_MRG8: case UISA_MRG16:
  case UISA_RDG: case UISA_WRG:
  case UISA_SH1ADD: case UISA_SH2ADD: case UISA_SH3ADD: case UISA_BFMASK:
  case UISA_ADD_W: case UISA_SUB_W: case UISA_SH1ADD_W: case UISA_SH2ADD_W: case UISA_SH3ADD_W:
  case UISA_ADDI: case UISA_ANDI: case UISA_ORI: case UISA_XORI: case UISA_SLTI: case UISA_SLTIU:
  case UISA_SLLI: case UISA_SRLI: case UISA_SRAI: case UISA_RORI: case UISA_LUI: case UISA_AUIPC:
  case UISA_JAL: case UISA_JALR: case UISA_CALL: case UISA_RET:
  case UISA_B_EQ: case UISA_B_NE: case UISA_B_LT: case UISA_B_GE: case UISA_B_LTU: case UISA_B_GEU:
  case UISA_BFEXTU: case UISA_BFEXTS: case UISA_BFFFO: case UISA_BFEXTUI: case UISA_BFEXTSI: case UISA_BFINSI:
  case UISA_BX:
  case UISA_CSRR: case UISA_CSRW: case UISA_CSRS: case UISA_CSRC:
  case UISA_FENCE:
  case UISA_CPUSH: case UISA_CINV:
  case UISA_TLBFLUSH:   /* W2: serializing; no ATC yet (MMU_FLUSH below is a no-op) */
    return true;
  default:
    break;
  }
  /* the plain loads and stores and the writeback stores (wb: .pre / .post),
   * every address space; cas.32 (cas.8 / cas.16 are not implemented) */
  const opinfo &o = OPS[op];
  if(is_cas(op)) {
    return o.mem_bytes == 4;
  }
  /* the millicode predicate u: every probe form (um 3 does not decode), b.u /
   * b.nu, ld.c.N / st.c.N -- not stu.c.N (lock_end: locked sequences, ldl.N /
   * stu.N / stu.c.N, are not built) */
  if(o.is_probe or op == UISA_B_U or op == UISA_B_NU) {
    return true;
  }
  return (o.is_load or o.is_store) and o.gform == GF_NONE and (o.wb != 0 or not o.tied) and
    not o.lock_begin and not o.lock_end and not o.is_probe and op != UISA_GPUSHR and
    not o.writes_u;
}

/* a register's name in uisa's single namespace: x0-x31, the guest's d0-d7
 * (32-39), a0-a7 (40-47), gpc (48), gsr (49), the hidden r50-r63 */
static inline std::string reg_name(unsigned r) {
  static const char *g[] = {"d0", "d1", "d2", "d3", "d4", "d5", "d6", "d7",
			    "a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "gpc", "gsr"};
  if(r < 32) {
    return "x" + std::to_string(r);
  }
  if(r < 50) {
    return g[r - 32];
  }
  return "r" + std::to_string(r);
}

/* a uop as text, from its fields (an encoded word's, or a field uop the 68k
 * front end delivers): "ld.32.gd x28, 0(a3)", "addi.32 d3, d3, 1", "gexit".
 * The pipetrace's uop rows (gen_html) */
static inline std::string disasm_fields(unsigned op, unsigned rd, unsigned rs1, unsigned rs2, uint32_t imm) {
  if(op >= UISA_NUM_OPS) {
    return "op" + std::to_string(op) + "?";
  }
  const opinfo &o = OPS[op];
  char ib[24];
  const int32_t si = static_cast<int32_t>(imm);
  if(si > -10 and si < 10) {
    snprintf(ib, sizeof ib, "%d", si);
  }
  else if(o.imm_signed and si < 0) {
    snprintf(ib, sizeof ib, "-%#x", static_cast<uint32_t>(-static_cast<int64_t>(si)));
  }
  else {
    snprintf(ib, sizeof ib, "%#x", imm);
  }
  std::vector<std::string> a;
  if(o.is_store and o.wb != 0) {
    /* st.N.pre / st.N.post: the data is rs2; rd is the address register the
     * writeback updates (rd = rs1 + imm), so as the spec writes it:
     * st.32.pre.gd d0, -4(a7) */
    a.push_back(reg_name(rs2));
    a.push_back(std::string(ib) + "(" + reg_name(rs1) + ")");
  }
  else if(o.is_load or o.is_store) {
    /* the data register is rd (a store reads it); the address is imm(rs1) */
    if(o.writes_rd or o.reads_rd) {
      a.push_back(reg_name(rd));
    }
    a.push_back(std::string(ib) + "(" + reg_name(rs1) + ")");
    if(o.reads_rs2) {
      a.push_back(reg_name(rs2));
    }
  }
  else {
    if(o.writes_rd or o.reads_rd) {
      a.push_back(reg_name(rd));
    }
    if(o.reads_rs1) {
      a.push_back(reg_name(rs1));
    }
    if(o.reads_rs2) {
      a.push_back(reg_name(rs2));
    }
    if(o.fmt != FMT_R and o.fmt != FMT_G and o.fmt != FMT_S) {
      a.push_back(ib);
    }
  }
  std::string s = o.mnem;
  for(size_t k = 0; k < a.size(); k++) {
    s += (k == 0 ? " " : ", ") + a[k];
  }
  return s;
}

/* an encoded word as text (disasm_fields of its decode) */
static inline std::string disasm(uint32_t w) {
  dec_t d = decode(w);
  return disasm_fields(d.op, d.rd, d.rs1, d.rs2, d.imm);
}

struct machine {
  sparse_mem &mem;
  uint32_t R[64] = {}, csr[256] = {};
  /* the 68k flags (two renamed resources in the RTL: NZVC and X) */
  bool N = false, Z = false, V = false, C = false, X = false;
  /* the millicode predicate u (spec flags: u): written by probe .us/.ua, read
   * by probe .ua, ld.c / st.c and b.u / b.nu (stu.c is illegal).  Not
   * guest-visible; it starts clear (the uisa model's Machine::U), and top.cc
   * compares the RTL's committed u with it */
  bool U = false;
  /* the millicode return stack, as the reference ISS keeps it (the RTL holds
   * it in the hidden registers r50..r53; top.cc compares the live entries) */
  std::vector<uint32_t> rstack;
  uint32_t pc = 0;
  uint64_t icnt = 0;
  /* self-modifying code (top.cc's stale-fetch rule): for each aligned word a store
   * has written since a cpush / cinv of the I-cache last covered it, the values it
   * held before (the first, then the most recent, at most OLD_MAX) -- what a stale
   * L1I, FTQ or fetch-queue copy of it may legitimately hold */
  static constexpr size_t OLD_MAX = 16;
  std::unordered_map<uint32_t, std::vector<uint32_t>> old_words;
  explicit machine(sparse_mem &m) : mem(m) {}

  testdev dev;
  uint32_t fetch(uint32_t a) const { return mem_read(a, 4); }
  uint32_t mem_read(uint32_t a, int n) const {
    uint32_t v = 0;
    for(int i = 0; i < n; i++) {
      v = (v << 8) | mem.mem[static_cast<uint32_t>(a + i)];
    }
    return v;
  }
  /* an architectural load: the test device, or memory */
  uint32_t load(uint32_t a, int n) {
    if(testdev_hit(a)) {
      return dev.read(a, n);
    }
    return mem_read(a, n);
  }
  void store(uint32_t a, int n, uint32_t v) {
    if(testdev_hit(a)) {
      dev.write(a, n, v);
      return;
    }
    for(uint32_t w = a & ~3U; w <= ((a + n - 1) & ~3U); w += 4) {
      const uint32_t was = mem_read(w, 4);
      std::vector<uint32_t> &h = old_words[w];
      bool seen = false;
      for(uint32_t x : h) {
	seen |= (x == was);
      }
      if(not seen) {
	if(h.size() == OLD_MAX) {
	  h.erase(h.begin() + 1);   /* keep the first */
	}
	h.push_back(was);
      }
    }
    for(int i = 0; i < n; i++) {
      mem.mem[static_cast<uint32_t>(a + i)] = static_cast<uint8_t>(v >> (8 * (n - 1 - i)));
    }
  }

  /* a word's bytes, written around the store hook (top.cc's stale-fetch patch) */
  void poke(uint32_t a, uint32_t v) {
    for(int i = 0; i < 4; i++) {
      mem.mem[static_cast<uint32_t>(a + i)] = static_cast<uint8_t>(v >> (8 * (3 - i)));
    }
  }
  /* may the word at a legitimately be fetched as v (a stale copy of an older value)? */
  bool stale_ok(uint32_t a, uint32_t v) const {
    auto it = old_words.find(a & ~3U);
    if(it == old_words.end()) {
      return false;
    }
    for(uint32_t x : it->second) {
      if(x == v) {
	return true;
      }
    }
    return false;
  }
  /* a cpush / cinv of the I-cache retired: the covered words must now be fetched
   * as memory holds them.  scope 0 the 16-byte line, 1 the 4 KB page, else all */
  void icache_flushed(uint32_t a, uint32_t scope) {
    if(scope >= 2) {
      old_words.clear();
      return;
    }
    const uint32_t lo = a & ((scope == 0) ? ~15U : ~4095U), n = (scope == 0) ? 16 : 4096;
    for(uint32_t w = lo; w < lo + n; w += 4) {
      old_words.erase(w);
    }
  }

  uint32_t rstack_pop() {
    uint32_t v = rstack.back();
    rstack.pop_back();
    return v;
  }

  /* The 68040 MMU for a guest-space access (sp 1 gd, 2 gp, 3 ga) at ea: the
   * stop it takes, if any (exec.sv w_g_*, which follows q800sim cpu.cc
   * mmu_translate / tt_match and the uisa model's fc_space).  FC: gd S ? 5 : 1,
   * gp S ? 6 : 2 (S: gsr bit 13), ga SFC for a load, DFC for a store or cas.  A
   * program FC (FC & 3 == 2) checks ITT0/1, any other DTT0/1, TT0 first: a TTR
   * matches when E (bit 15), VA[31:24] == base (31:24) outside the mask (23:16),
   * and its S field (14:13: 0 user, 1 supervisor, 2/3 both) allows FC bit 2.  A
   * match is PA = VA; with its W (bit 2) a write is a guest access fault.  No
   * match: PA = VA with TC.E clear, else the table walk (not built: a stop).  The
   * cache mode is not visible here (no caches), except through the test device. */
  int guest_xlate(unsigned sp, bool write, uint32_t ea) const {
    unsigned cm;
    return guest_xlate(sp, write, ea, cm);
  }
  /* ... and its 68040 cache mode (cm): the matching TTR's CM (6:5), 00 (write-
   * through) with no match */
  int guest_xlate(unsigned sp, bool write, uint32_t ea, unsigned &cm) const {
    cm = 0;
    if(sp == 0) {
      return STOP_NONE;
    }
    const bool S = (R[49] >> 13) & 1;
    const uint32_t fc = (sp == 1) ? (S ? 5 : 1) : (sp == 2) ? (S ? 6 : 2) : (csr[write ? 2 : 1] & 7);
    const bool sup = (fc & 4) != 0, prog = (fc & 3) == 2;
    const uint32_t tts[2] = {csr[prog ? 5 : 7], csr[prog ? 6 : 8]};
    for(uint32_t tt : tts) {
      const uint32_t base = tt >> 24, mask = (tt >> 16) & 0xff, sf = (tt >> 13) & 3;
      if(not (tt & 0x8000) or ((((ea >> 24) ^ base) & ~mask & 0xff) != 0) or
	 (sf == 0 and sup) or (sf == 1 and not sup)) {
	continue;
      }
      cm = (tt >> 5) & 3;
      return (write and (tt & 4)) ? STOP_GACCESS : STOP_NONE;
    }
    return (csr[4] & 0x8000) ? STOP_GWALK : STOP_NONE;
  }
  /* A probe (probe.r / probe.w, any um form) of rs1 + imm: its 68040 MMUSR
   * (mmusr) and success (ok, spec probe_ok), or the stop it takes.  The RTL's
   * exec.sv w_pr_*.  FC: the uisa model's fc_space(sp, write) -- .gd and .h
   * S ? 5 : 1, .gp S ? 6 : 2, .ga DFC.  A TTR match (as guest_xlate; TT0 first)
   * gives q800sim cpu.cc mmu_translate's MMUSR, (va & 0xfffff000) | T | R |
   * (tt & 4) | (tt & 0x60) | (tt & 0x300); a write-protecting TTR is no
   * stop for a probe (only its ok).  No match: MMUSR 0 with TC.E clear, else
   * (W3) the table walk, q800sim's (walk_probe: the RTL's mmu040.sv), never
   * a stop.  commit: step()'s, which may write U / M (--walk-um) */
  int probe(const dec_t &d, uint32_t &mmusr, bool &ok, bool commit = false) const {
    const opinfo &o = OPS[d.op];
    const bool w = std::string(o.mnem).compare(0, 7, "probe.w") == 0;
    const uint32_t va = R[d.rs1] + d.imm;
    const bool S = (R[49] >> 13) & 1;
    const uint32_t fc = (d.sp == 3) ? (csr[2] & 7) : (d.sp == 2) ? (S ? 6 : 2) : (S ? 5 : 1);
    const bool sup = (fc & 4) != 0, prog = (fc & 3) == 2, tce = (csr[4] & 0x8000) != 0;
    const uint32_t tts[2] = {csr[prog ? 5 : 7], csr[prog ? 6 : 8]};
    mmusr = 0;
    ok = false;
    bool hit = false;
    for(uint32_t tt : tts) {
      const uint32_t base = tt >> 24, mask = (tt >> 16) & 0xff, sf = (tt >> 13) & 3;
      if(not (tt & 0x8000) or ((((va >> 24) ^ base) & ~mask & 0xff) != 0) or
	 (sf == 0 and sup) or (sf == 1 and not sup)) {
	continue;
      }
      mmusr = (va & 0xfffff000) | 0x2 | 0x1 | (tt & 0x4) | (tt & 0x60) | (tt & 0x300);
      hit = true;
      break;
    }
    if(not hit and tce) {
      (void)walk_probe(mem, csr[4], csr[10], csr[11], fc, va, w, commit, mmusr);
    }
    ok = PROBE_OK(mmusr, w, not sup, tce);
    return STOP_NONE;
  }
  /* a conditional access (ld.c / st.c) that u turns off: no access at all */
  bool cond_off(const dec_t &d) const {
    const opinfo &o = OPS[d.op];
    return (o.is_load or o.is_store) and o.reads_u and not U;
  }

  /* a guest access with cache mode cm is cached: CACR.DE (bit 31) and CM 0x */
  bool guest_cached(unsigned cm) const {
    return ((csr[3] >> 31) & 1) and not (cm & 2);
  }

  /* The RTL's test-only uop cracking (top.cc --crack; uop.vh CRACK_*), which
   * decides which instructions run as multi-uop flows (would_be_flow). */
  uint32_t crack = 0;
  static constexpr uint32_t CRACK_LD = 2, CRACK_ST = 4, CRACK_CASRD = 16, CRACK_CASEA = 32;
  /* does the RTL run this instruction as a flow of more than one uop
   * (decode_uisa.sv)?  A writeback store always; with --crack, a load with
   * rd != x0 (CRACK_LD), a plain store (CRACK_ST), a cas (CRACK_CASRD,
   * CRACK_CASEA).  (CRACK_WB3 only lengthens the writeback stores, CRACK_ALU
   * touches no memory.)  A guest access by a flow that translates uncached
   * is STOP_GFLOW: the RTL makes no access and traps (exec.sv GFAULT_FLOW). */
  /* S7 (top.cc --fold-uisa): a writeback store is one uop with its base
   * update folded in (uisa_uop.sv fold), not a flow, unless rd is x0 or gsr */
  bool fold = false;
  bool would_be_flow(const dec_t &d) const {
    const opinfo &o = OPS[d.op];
    if(o.wb != 0 and o.is_store) {
      return not(fold and (d.rd >> 4) == 2);
    }
    /* a conditional access (ld.c / st.c) is never cracked (decode_uisa.sv) */
    if(o.reads_u) {
      return false;
    }
    if(is_cas(d.op)) {
      return (crack & (CRACK_CASRD | CRACK_CASEA)) != 0;
    }
    if(o.is_load) {
      return (crack & CRACK_LD) and d.rd != 0;
    }
    if(o.is_store) {
      return (crack & CRACK_ST) != 0;
    }
    return false;
  }

  /* would the instruction at pc stop the run (without executing)? */
  int stop_at() const {
    const dec_t d = decode(fetch(pc));
    const opinfo &o = OPS[d.op];
    if(d.op == UISA_GEXIT) return STOP_GEXIT;
    if(d.op == UISA_HALT) return STOP_HALT;
    if(d.op == UISA_ILLEGAL or not implemented(d.op)) return STOP_ILLEGAL;
    /* a two-address guest op (merge, tiedfull) names its rd in rs1 too */
    if(o.gform != GF_NONE and o.tied and d.rs1 != d.rd) return STOP_ILLEGAL;
    /* so does a writeback store (rd receives the updated base) */
    if(o.wb != 0 and o.is_store and d.rs1 != d.rd) return STOP_ILLEGAL;
    /* ld.N.post: the base is d0-a7 and not rd */
    if(o.wb != 0 and o.is_load and ((d.rs1 >> 4) != 2 or d.rs1 == d.rd)) return STOP_ILLEGAL;
    if(o.gform != GF_NONE and
       gop_eval(o.gfn, o.gsize_bits, R[d.rs1], o.reads_rs2 ? R[d.rs2] : d.imm, X, N, Z, V, C).T != 0) {
      return STOP_GTRAP;
    }
    if(o.is_probe) {
      uint32_t mmusr;
      bool ok;
      const int g = probe(d, mmusr, ok);
      if(g != STOP_NONE) return g;
    }
    /* ld.c / st.c with u false: no access, so no misalignment, MMU or flow stop */
    if((o.is_load or o.is_store) and not cond_off(d)) {
      /* a .post store's address is rs1 itself */
      const uint32_t ea = R[d.rs1] + ((o.wb == 2) ? 0 : d.imm);
      /* a guest access may have any alignment, unless it is locked, uncached or
       * crosses a page under translation (the core doesn't split it) */
      const bool mis = (ea & (o.mem_bytes - 1)) != 0;
      const uint32_t pg = (csr[4] & 0x4000) ? 0x1fff : 0xfff;
      if(mis and (d.sp == 0 or is_cas(d.op) or ((csr[4] & 0x8000) and (ea & pg) + o.mem_bytes > pg + 1))) return STOP_MISALIGN;
      const bool flow = (d.sp != 0) and would_be_flow(d);
      unsigned cm;
      if(flow and is_cas(d.op) and (crack & CRACK_CASRD)) {
	/* CRACK_CASRD's read (uop 2, a load: SFC for .ga) goes ahead of the cas */
	const int g = guest_xlate(d.sp, false, ea, cm);
	if(g != STOP_NONE) return g;
	if(not guest_cached(cm)) return STOP_GFLOW;
      }
      /* a store or cas writes (DFC for .ga) */
      const int g = guest_xlate(d.sp, o.is_store, ea, cm);
      if(g != STOP_NONE) return g;
      /* after the MMU's own faults, as exec.sv w_g_fault */
      if(flow and not guest_cached(cm)) return STOP_GFLOW;
      if(mis and not guest_cached(cm)) return STOP_MISALIGN;
    }
    if(d.op == UISA_CALL and rstack.size() == 4) return STOP_RS_OVF;
    if(d.op == UISA_RET and rstack.empty()) return STOP_RS_UNF;
    /* rdg/wrg reach only the guest registers, indices 0-17 */
    if((d.op == UISA_RDG or d.op == UISA_WRG) and ((R[d.rs1] & 31) > 17)) return STOP_GREG;
    return STOP_NONE;
  }

  /* execute the instruction at pc; returns false (and does nothing) when it
   * stops the run (stop_at) */
  bool step() {
    if(stop_at() != STOP_NONE) {
      return false;
    }
    const dec_t d = decode(fetch(pc));
    const opinfo &o = OPS[d.op];
    const uint32_t a = R[d.rs1];
    const uint32_t b = o.reads_rs2 ? R[d.rs2] : d.imm;
    uint32_t next_pc = pc + 4;
    if(o.is_probe) {
      /* rd = the MMUSR; .us: u = ok, .ua: u = u && ok */
      uint32_t mmusr;
      bool ok;
      (void)probe(d, mmusr, ok, true);
      R[d.rd] = mmusr;
      if(o.writes_u) {
	U = o.reads_u ? (U and ok) : ok;
      }
    }
    else if(cond_off(d)) {
      /* ld.c / st.c with u false: rd = 0 for a load, nothing for a store */
      if(o.is_load) R[d.rd] = 0;
    }
    else if(is_cas(d.op)) {
      /* [rs1 + imm] == rs2: store rd; rd = the old value either way */
      const uint32_t old = load(a + d.imm, o.mem_bytes);
      if(old == (R[d.rs2] & MSK(8 * o.mem_bytes))) {
	store(a + d.imm, o.mem_bytes, R[d.rd]);
      }
      R[d.rd] = old;
    }
    else if(o.is_load) {
      uint32_t v = load(a + ((o.wb == 2) ? 0 : d.imm), o.mem_bytes);
      if(o.load_signed) v = static_cast<uint32_t>(SX(v, 8 * o.mem_bytes));
      const uint32_t keep = o.reads_rd ? ~MSK(8 * o.mem_bytes) : 0;   /* ld.8.f, ld.16.f */
      R[d.rd] = (R[d.rd] & keep) | v;
      if(o.wb == 2) R[d.rs1] = a + d.imm;   /* ld.N.post */
      if(o.writes_nzvc) {
	N = (v >> (8 * o.mem_bytes - 1)) & 1;
	Z = (v == 0);
	V = false;
	C = false;
      }
    }
    else if(o.is_store and o.wb == 1) {
      /* st.N.pre: [rs1 + imm] = rs2; rd = rs1 + imm (the uisa model's step()) */
      store(a + d.imm, o.mem_bytes, R[d.rs2]);
      R[d.rd] = a + d.imm;
    }
    else if(o.is_store and o.wb == 2) {
      /* st.N.post: [rs1] = rs2; rd = rs1 + imm */
      store(a, o.mem_bytes, R[d.rs2]);
      R[d.rd] = a + d.imm;
    }
    else if(o.is_store) {
      const uint32_t v = R[d.rd] & MSK(8 * o.mem_bytes);
      store(a + d.imm, o.mem_bytes, R[d.rd]);
      if(o.writes_nzvc) {   /* st.N.f */
	N = (v >> (8 * o.mem_bytes - 1)) & 1;
	Z = (v == 0);
	V = false;
	C = false;
      }
    }
    else if(o.gform != GF_NONE) {
      /* a guest op: the reference ISS's (the uisa tree's compiler/tests/iss.h) */
      const gop_out g = gop_eval(o.gfn, o.gsize_bits, a, b, X, N, Z, V, C);
      if(o.writes_rd) R[d.rd] = gop_writeback(o.gform, o.gsize_bits, R[d.rd], g.r);
      if(o.flags_on) {
	if(o.writes_nzvc) { N = g.N; Z = g.Z; V = g.V; C = g.C; }
	if(o.writes_x) X = g.X;
      }
    }
    else {
      next_pc = base(d, a, b);
    }
    R[0] = 0;
    pc = next_pc;
    ++icnt;
    return true;
  }

  uint32_t base(const dec_t &d, uint32_t a, uint32_t b) {
    const opinfo &o = OPS[d.op];
    uint32_t r = 0, pc = this->pc, npc = this->pc + 4;
    const uint32_t OLD = R[d.rd], IMM = d.imm;
    /* the flags in, and out (the base flag ops: rdccr reads, wrccr writes) */
    const bool xin = this->X, nin = this->N, zin = this->Z, vin = this->V, cin = this->C;
    const bool uin = this->U;
    (void)uin;
    bool X = xin, N = nin, Z = zin, V = vin, C = cin;
    (void)OLD; (void)IMM; (void)xin; (void)nin; (void)zin; (void)vin; (void)cin; (void)pc;
    (void)X; (void)N; (void)Z; (void)V; (void)C;
#define GPC_INSN R[48]
#define GNPC_SET(v) (void)(v)
#define GREG_READ(i) R[32 + (i)]
#define GREG_WRITE(i, v) (R[32 + (i)] = (v))
#define CSR_READ(i) csr[(i) & 0xff]
#define CSR_WRITE(i, v) (csr[(i) & 0xff] = (v))
#define CSTACK_PUSH(v) rstack.push_back(v)
#define CSTACK_POP() rstack_pop()
#define GSTORE(sp, addr, n, v) (void)0
#define GDATA 1
#define MMU_FLUSH(addr, how) ((void)(addr))
#define CACHE_OP(addr, how, push) ((void)(addr))
    switch(d.op) {
#include "uisa_sem.inc"
    default:
      break;
    }
#undef GPC_INSN
#undef GNPC_SET
#undef GREG_READ
#undef GREG_WRITE
#undef CSR_READ
#undef CSR_WRITE
#undef CSTACK_PUSH
#undef CSTACK_POP
#undef GSTORE
#undef GDATA
#undef MMU_FLUSH
#undef CACHE_OP
    if(o.writes_rd) R[d.rd] = r;
    if(o.writes_nzvc) { this->N = N; this->Z = Z; this->V = V; this->C = C; }
    if(o.writes_x) this->X = X;
    return npc;
  }
};

} // namespace uisa_iss

#endif
