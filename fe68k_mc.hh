/* The 68k front end's millicode (docs/FE68K.md slice S4): the millicode ROM
 * the front end owns, and which routines are in the slice.  Shared by the
 * front end model (fe68k.cc) and the random program generator (m68k_gen.cc).
 *
 * The ROM is the uisa tree's millicode image (build/uisa_millicode.inc:
 * MC_IMAGE at MC_BASE, the opword -> routine table MC_ENTRY that select_flow
 * already applies).  The front end fetches its words, decodes each to fields
 * with the generated decoder (uisa.h decode) and delivers the fields like any
 * other uop: pc = the word's address, npc = pc + 4, mc set (uop.vh).
 *
 * Entry (uisa_model::Machine::run_millicode / setup): x1 = the opword, x2 =
 * the extension words at +2 / +4 (word +2 in bits 31:16), x3 = those at +6 /
 * +8 (the 8 bytes after the opword, whatever the instruction's length), x4 =
 * pc + ilen (FLOW_ILEN: the length with brief-format extension words; the
 * routines correct x4 for full-format ones), gpc (x48) = the instruction's
 * pc.  gsr (x49), the guest registers, the flags and the CSRs are the
 * machine's.  The routine leaves through gexit, to gpc.
 *
 * A routine is in the slice (mc_scope) when every millicode word reachable
 * from its entry -- following branches both ways, jal, call (and its
 * return), bx tables, and stopping at ret, gexit, gfault and brk -- is one
 * the core takes (rtl_accepts: uisa_uop.sv's decode of fields), and
 *   - no word is a hidden-space access (the model runs none),
 *   - no jalr other than ret (an unbounded indirect target),
 *   - every bx table is bounded and inside the ROM,
 *   - the return stack stays within 4 (UISA_TT_RS_OVF / _UNF) and is empty
 *     at every gexit (the next routine starts at depth 0),
 *   - no register outside the entry convention (x1-x4, gpc, gsr, the guest
 *     registers 32-47) and not the predicate u is read before the routine
 *     writes it on every path to the read (the model starts every routine
 *     with the others 0 and u clear; the core's are whatever the last
 *     routine left).  Paths are told apart by the constants the routine
 *     puts in registers (addi rd, x0, k; lui): a b.eq / b.ne of a known
 *     constant against x0 goes one way (commit_an's x26 guard).
 * brk (a form the routine does not handle) is a dynamic stop: the front end
 * delivers an illegal uop there, so a run that reaches one on its correct
 * path stops ("M68K NOT IN SLICE").  S6: gfault / gfaultr enter the
 * exception routine (fe68k.cc lower_gfault), when reached with an empty
 * return stack (fault_depth below; otherwise a stop too). */
#ifndef __fe68k_mc_hh__
#define __fe68k_mc_hh__

#include <algorithm>
#include <cstdint>
#include <map>
#include <set>
#include <string>
#include <vector>
#include "uisa.h"
#include "uisa_millicode.inc"

namespace fe68k {

/* the ROM's labels (MC_SYM_<label>: the Makefile's fe68k_mcsym.inc, from the
 * uisa tree's map): S6 enters the exception and interrupt routines and the
 * zero-divide assist's divw by name */
#include "fe68k_mcsym.inc"

static const uint32_t MC_WORDS = sizeof MC_IMAGE / sizeof MC_IMAGE[0];
static const int MC_GPC = 48, MC_GSR = 49;

static inline bool mc_in_rom(uint32_t a) {
  return a >= MC_BASE and ((a - MC_BASE) & 3) == 0 and (a - MC_BASE) / 4 < MC_WORDS;
}
/* the ROM: false outside it */
static inline bool mc_read(uint32_t a, uint32_t &w) {
  if(not mc_in_rom(a)) {
    return false;
  }
  w = MC_IMAGE[(a - MC_BASE) / 4];
  return true;
}

/* whether the core takes op (uisa_uop.sv: everything else decodes as an
 * illegal instruction).  The field path has GUEST_JR; gexit and halt are
 * decode stops there (the front end lowers gexit: fe68k.cc). */
static inline bool rtl_accepts(const uisa::dec_t &d, std::string *why = nullptr) {
  using namespace uisa;
  const opinfo &o = OPS[d.op];
  auto no = [&](const char *w) {
    if(why) *why = std::string(w) + " (" + o.mnem + ")";
    return false;
  };
  if(d.op == UISA_ILLEGAL) return no("illegal word");
  if(o.gform != GF_NONE) {
    if(o.tied and d.rs1 != d.rd) return no("tie violation");
    return true;
  }
  switch(d.op) {
  case UISA_ADD: case UISA_SUB: case UISA_AND: case UISA_OR: case UISA_XOR: case UISA_ANDN: case UISA_ORN:
  case UISA_SLL: case UISA_SRL: case UISA_SRA: case UISA_ROL: case UISA_ROR: case UISA_SLT: case UISA_SLTU:
  case UISA_MIN: case UISA_MAX: case UISA_MINU: case UISA_MAXU:
  case UISA_CLZ: case UISA_CTZ: case UISA_CPOP: case UISA_REV8: case UISA_SEXT8: case UISA_SEXT16:
  case UISA_ZEXT8: case UISA_ZEXT16: case UISA_CZEQZ: case UISA_CZNEZ: case UISA_MRG8: case UISA_MRG16:
  case UISA_SH1ADD: case UISA_SH2ADD: case UISA_SH3ADD: case UISA_BFMASK:
  case UISA_ADDI: case UISA_ANDI: case UISA_ORI: case UISA_XORI: case UISA_SLTI: case UISA_SLTIU:
  case UISA_SLLI: case UISA_SRLI: case UISA_SRAI: case UISA_RORI: case UISA_LUI: case UISA_AUIPC:
  case UISA_BFEXTU: case UISA_BFEXTS: case UISA_BFFFO: case UISA_BFEXTUI: case UISA_BFEXTSI: case UISA_BFINSI:
  case UISA_MUL: case UISA_MULH: case UISA_MULHU: case UISA_DIV: case UISA_DIVU: case UISA_REM: case UISA_REMU:
  case UISA_RDCCR: case UISA_WRCCR:
  case UISA_JAL: case UISA_JALR: case UISA_BX: case UISA_CALL: case UISA_RET:
  case UISA_B_EQ: case UISA_B_NE: case UISA_B_LT: case UISA_B_GE: case UISA_B_LTU: case UISA_B_GEU:
  case UISA_B_U: case UISA_B_NU:
  case UISA_RDG: case UISA_WRG:
  case UISA_CSRR: case UISA_CSRW: case UISA_CSRS: case UISA_CSRC:
  case UISA_FENCE: case UISA_CPUSH: case UISA_CINV: case UISA_TLBFLUSH:
  case UISA_CAS_32_GD: case UISA_CAS_32_GP: case UISA_CAS_32_GA:
  case UISA_GEXIT:
  /* FP1: the FP ops (uisa_uop.sv: the FP queue, its sign ops, the mem pipe's
   * integer <-> FP moves) */
  case UISA_FADD_D: case UISA_FSUB_D: case UISA_FMUL_D: case UISA_FDIV_D: case UISA_FSQRT_D:
  case UISA_FMUL_S: case UISA_FDIV_S: case UISA_FCVT_S_D: case UISA_FCVT_D_S:
  case UISA_FMOV_D: case UISA_FNEG_D: case UISA_FABS_D:
  case UISA_FSETHI: case UISA_FSETLO: case UISA_FGETHI: case UISA_FGETLO:
    return true;
  default:
    break;
  }
  if(d.op >= UISA_SEL_T and d.op <= UISA_S_LE) return true;    /* sel.<c> / s.<c> */
  if(d.op >= UISA_BCC_T and d.op <= UISA_BCC_LE) return true;  /* bcc.<c> */
  if((o.is_load or o.is_store or o.is_probe) and d.sp == 0) return no("hidden-space access");
  if(o.is_probe) return true;
  /* CAS: ldl.N / stu.N are plain accesses in the core, unlock a NOP
   * (uisa_uop.sv mem_op); stu.c is not decoded */
  if(d.op == UISA_UNLOCK) return true;
  if(o.lock_end and o.reads_u) return no("stu.c");
  if(o.is_load and o.is_store) return no("cas.8 / cas.16");
  if(o.reads_u and (o.is_load or o.is_store)) return true;        /* ld.c / st.c */
  if(o.is_store and o.wb != 0) return true;                       /* st.N.pre / .post */
  if(o.is_load or o.is_store) return true;                        /* plain, any guest space */
  return no("not in the core");
}

/* the static scope of the routine at entry (a byte offset: Flow::mc_entry);
 * "" = in the slice.  stops: the dynamic stops it can reach (gfault / brk) */
struct mc_scope_t {
  std::string why;
  std::set<std::string> stops;
  int words = 0;   /* reachable words */
  int max_depth = 0;
  bool exits = false;   /* a gexit is reachable (else it always takes an exception) */
  /* S6: the return stack depths each gfault / gfaultr word is reached at
   * (by its millicode pc) */
  std::map<uint32_t, std::set<int>> fault_depth;
};

/* for each ROM word, the registers whose known constant a later b.eq / b.ne
 * against x0 may still test before they are written again (a return reaches
 * every call's return): the only constants mc_scope_calc keeps.  Forgetting
 * one is safe -- it takes both ways of the branch -- and keeping them all
 * made more states than it could visit (fpd_gen, 2026-12-26) */
static inline const std::vector<uint64_t> &mc_const_live() {
  using namespace uisa;
  static std::vector<uint64_t> live;
  if(not live.empty()) {
    return live;
  }
  std::vector<dec_t> ds;
  uint32_t w;
  for(uint32_t pc = MC_BASE; mc_read(pc, w); pc += 4) {
    ds.push_back(decode(w));
  }
  const int n = static_cast<int>(ds.size());
  live.assign(n, 0);
  uint64_t rets = 0;   /* live at some call's return */
  for(bool again = true; again;) {
    again = false;
    for(int i = n - 1; i >= 0; i--) {
      const dec_t &d = ds[i];
      const opinfo &o = OPS[d.op];
      auto at = [&](int k) { return (k >= 0 and k < n) ? live[k] : 0; };
      const int to = i + static_cast<int32_t>(d.imm) / 4;
      uint64_t l = 0;
      if(d.op == UISA_RET) {
	l = rets;
      }
      else if(d.op == UISA_BX) {
	for(int k = 0; k < (1 << std::min((d.imm >> 5) & 31, 8u)); k++) {
	  l |= at(i + 1 + k);
	}
      }
      else if(d.op == UISA_JAL) {
	l = at(to);
      }
      else if(d.op != UISA_GEXIT and d.op != UISA_GFAULT and d.op != UISA_GFAULTR and d.op != UISA_BRK) {
	l = at(i + 1);
	if(d.op == UISA_CALL or o.cti == CTI_BRANCH) {
	  l |= at(to);
	}
      }
      if((o.writes_rd and !(o.fpregs & 1)) or d.op == UISA_WRG or d.op == UISA_RDG) {
	l &= ~(1ull << d.rd);
      }
      if((d.op == UISA_B_EQ or d.op == UISA_B_NE) and d.rs2 == 0) {
	l |= 1ull << d.rs1;
      }
      if(d.op == UISA_CALL) {
	rets |= at(i + 1);
      }
      if(l != live[i]) {
	live[i] = l;
	again = true;
      }
    }
  }
  return live;
}

static inline mc_scope_t mc_scope_calc(int32_t entry) {
  using namespace uisa;
  mc_scope_t r;
  if(entry < 0) {
    r.why = "no millicode routine (runs natively in the uisa model)";
    return r;
  }
  /* a state: the pc and the return stack (return addresses); written: the
   * registers (bit 0-63) and u (bit 64) every path to here has written --
   * the must-write intersection at a revisit */
  struct key {
    uint32_t pc;
    std::vector<uint32_t> stk;
    std::map<int, uint32_t> kc;   /* registers holding a known constant */
    bool operator<(const key &o) const {
      if(pc != o.pc) return pc < o.pc;
      if(stk != o.stk) return stk < o.stk;
      return kc < o.kc;
    }
  };
  struct wset {
    uint64_t r;
    bool u;
  };
  std::map<key, wset> seen;
  std::vector<std::pair<key, wset>> work;
  wset w0{0, false};
  /* defined at entry */
  w0.r |= 1ull << 0;
  for(int i = 1; i <= 4; i++) w0.r |= 1ull << i;
  for(int i = 32; i <= 49; i++) w0.r |= 1ull << i;
  work.push_back({key{MC_BASE + static_cast<uint32_t>(entry), {}, {}}, w0});
  std::set<uint32_t> words;
  int steps = 0;
  while(not work.empty() and r.why.empty()) {
    auto kw = work.back();
    work.pop_back();
    key k = kw.first;
    wset ws = kw.second;
    auto it = seen.find(k);
    if(it != seen.end()) {
      const uint64_t nr = it->second.r & ws.r;
      const bool nu = it->second.u and ws.u;
      if(nr == it->second.r and nu == it->second.u) {
	continue;
      }
      it->second.r = nr;
      it->second.u = nu;
      ws = it->second;
    }
    else {
      seen[k] = ws;
    }
    if(++steps > 5000000) {   /* FP1: fpd_gen (5500 words, compiled C) needs ~0.2M */
      r.why = "millicode analysis did not converge";
      break;
    }
    uint32_t w;
    char at[48];
    snprintf(at, sizeof at, " at millicode %04x", k.pc);
    if(not mc_read(k.pc, w)) {
      r.why = std::string("runs out of the ROM") + at;
      break;
    }
    words.insert(k.pc);
    const dec_t d = decode(w);
    const opinfo &o = OPS[d.op];
    if(d.op == UISA_GFAULT or d.op == UISA_GFAULTR) {
      r.stops.insert(d.op == UISA_GFAULT ? "gfault " + std::to_string(d.imm) : "gfaultr");
      r.fault_depth[k.pc].insert(static_cast<int>(k.stk.size()));
      continue;
    }
    if(d.op == UISA_BRK) {
      r.stops.insert("brk " + std::to_string(d.imm));
      continue;
    }
    std::string bad;
    if(not rtl_accepts(d, &bad)) {
      r.why = bad + at;
      break;
    }
    /* reads before writes */
    auto rd_reg = [&](int x) {
      if(x != 0 and not((ws.r >> x) & 1) and r.why.empty()) {
	r.why = "reads x" + std::to_string(x) + " before writing it" + at + " (" + o.mnem + ")";
      }
    };
    const bool is_b = (o.fmt == FMT_B);
    /* (FP1: FP register fields name the FP namespace, not tracked here) */
    if((o.reads_rs1 and !(o.fpregs & 2)) or (is_b and d.op != UISA_B_U and d.op != UISA_B_NU)) rd_reg(d.rs1);
    if((o.reads_rs2 and !(o.fpregs & 4)) or (is_b and d.op != UISA_B_U and d.op != UISA_B_NU)) rd_reg(d.rs2);
    if((o.reads_rd and !(o.fpregs & 1)) or (o.is_store and not o.is_load)) rd_reg(d.rd);
    if(d.op == UISA_WRG or d.op == UISA_RDG) rd_reg(d.rs1);
    if(d.op == UISA_WRG) rd_reg(d.rs2);
    if(o.reads_u and not ws.u and r.why.empty()) {
      r.why = std::string("reads u before writing it") + at + " (" + o.mnem + ")";
    }
    if(not r.why.empty()) {
      break;
    }
    wset nw = ws;
    const bool wr_x = o.writes_rd and !(o.fpregs & 1);
    if(wr_x and d.rd != 0) nw.r |= 1ull << d.rd;
    if(o.writes_u) nw.u = true;
    const uint32_t npc = k.pc + 4;
    std::map<int, uint32_t> kc = k.kc;
    if(wr_x and d.rd != 0) {
      kc.erase(d.rd);
      if(d.op == UISA_ADDI and d.rs1 == 0) kc[d.rd] = d.imm;
      else if(d.op == UISA_ADD and d.rs1 == 0 and d.rs2 == 0) kc[d.rd] = 0;
      else if(d.op == UISA_LUI) kc[d.rd] = d.imm;
    }
    if(d.op == UISA_WRG or d.op == UISA_RDG) {
      kc.erase(d.rd);
    }
    auto go = [&](uint32_t pc, const std::vector<uint32_t> &stk) {
      const std::vector<uint64_t> &live = mc_const_live();
      const size_t i = (pc - MC_BASE) / 4;
      std::map<int, uint32_t> lc;
      for(const auto &c : kc) {
	if(i < live.size() and ((live[i] >> c.first) & 1)) {
	  lc.insert(c);
	}
      }
      work.push_back({key{pc, stk, lc}, nw});
    };
    if(d.op == UISA_GEXIT) {
      r.exits = true;
      if(not k.stk.empty()) {
	r.why = std::string("gexit with a nonempty return stack") + at;
      }
      continue;
    }
    switch(o.cti) {
    case CTI_NONE:
      go(npc, k.stk);
      break;
    default:
      if(d.op == UISA_JAL) {
	if(d.rd != 0) nw.r |= 1ull << d.rd;
	go(k.pc + d.imm, k.stk);
      }
      else if(d.op == UISA_CALL) {
	if(k.stk.size() >= 4) {
	  r.why = std::string("return stack overflow") + at;
	  break;
	}
	std::vector<uint32_t> s = k.stk;
	s.push_back(npc);
	if(static_cast<int>(s.size()) > r.max_depth) r.max_depth = static_cast<int>(s.size());
	go(k.pc + d.imm, s);
      }
      else if(d.op == UISA_RET) {
	if(k.stk.empty()) {
	  r.why = std::string("return stack underflow") + at;
	  break;
	}
	std::vector<uint32_t> s = k.stk;
	const uint32_t to = s.back();
	s.pop_back();
	go(to, s);
      }
      else if(d.op == UISA_BX) {
	const uint32_t wid = (d.imm >> 5) & 31;
	if(wid == 0 or wid > 8) {
	  r.why = std::string("unbounded bx table") + at;
	  break;
	}
	for(uint32_t i = 0; i < (1u << wid); i++) {
	  go(npc + 4 * i, k.stk);
	}
      }
      else if(d.op == UISA_JALR) {
	r.why = std::string("indirect jump (jalr)") + at;
      }
      else if(o.cti == CTI_BRANCH) {
	/* b.eq / b.ne of a known constant against x0 goes one way */
	auto c = kc.find(d.rs1);
	if((d.op == UISA_B_EQ or d.op == UISA_B_NE) and d.rs2 == 0 and c != kc.end()) {
	  const bool t = (c->second == 0) == (d.op == UISA_B_EQ);
	  go(t ? k.pc + d.imm : npc, k.stk);
	}
	else {
	  go(npc, k.stk);
	  go(k.pc + d.imm, k.stk);
	}
      }
      else {
	r.why = std::string("control transfer ") + o.mnem + at;
      }
      break;
    }
  }
  r.words = static_cast<int>(words.size());
  return r;
}

/* cached per entry */
static inline const mc_scope_t &mc_scope(int32_t entry) {
  static std::map<int32_t, mc_scope_t> cache;
  auto it = cache.find(entry);
  if(it == cache.end()) {
    it = cache.emplace(entry, mc_scope_calc(entry)).first;
  }
  return it->second;
}

}  // namespace fe68k

#endif
