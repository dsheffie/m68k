// uisa_iss.hh: the co-sim checker's uisa ISS (top.cc), adapted from the uisa
// tree's compiler/tests/iss.h and built the same way, from the generated
// decoder and semantics (uisa.h, uisa_sem.inc; `make uisa-gen`).
//
// It models what the core implements: the base ops, the guest ops (gop_eval /
// gop_writeback, as the reference ISS in the uisa tree) with the 68k flags
// (N Z V C X; the base flag ops rdccr wrccr sel s bcc), plain loads and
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
// or a return-stack overflow / underflow.  cpush / cinv execute as no-ops (the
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
  default: return "unknown";
  }
}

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
  case UISA_ADDI: case UISA_ANDI: case UISA_ORI: case UISA_XORI: case UISA_SLTI: case UISA_SLTIU:
  case UISA_SLLI: case UISA_SRLI: case UISA_SRAI: case UISA_RORI: case UISA_LUI: case UISA_AUIPC:
  case UISA_JAL: case UISA_JALR: case UISA_CALL: case UISA_RET:
  case UISA_B_EQ: case UISA_B_NE: case UISA_B_LT: case UISA_B_GE: case UISA_B_LTU: case UISA_B_GEU:
  case UISA_BFEXTU: case UISA_BFEXTS: case UISA_BFFFO: case UISA_BFEXTUI: case UISA_BFEXTSI: case UISA_BFINSI:
  case UISA_BX:
  case UISA_CSRR: case UISA_CSRW: case UISA_CSRS: case UISA_CSRC:
  case UISA_FENCE:
  case UISA_CPUSH: case UISA_CINV:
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
  return (o.is_load or o.is_store) and o.gform == GF_NONE and (o.wb != 0 or not o.tied) and
    not o.lock_begin and not o.lock_end and not o.is_probe and op != UISA_GPUSHR;
}

/* "mnemonic rd, rs1, rs2/imm" from the decoded fields: enough to read a trace */
static inline std::string disasm(uint32_t w) {
  dec_t d = decode(w);
  const opinfo &o = OPS[d.op];
  char b[96];
  snprintf(b, sizeof b, "%-10s rd=%u rs1=%u rs2=%u imm=%#x", o.mnem, d.rd, d.rs1, d.rs2, d.imm);
  return std::string(b);
}

struct machine {
  sparse_mem &mem;
  uint32_t R[64] = {}, csr[256] = {};
  /* the 68k flags (two renamed resources in the RTL: NZVC and X) */
  bool N = false, Z = false, V = false, C = false, X = false;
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

  uint32_t fetch(uint32_t a) const { return load(a, 4); }
  uint32_t load(uint32_t a, int n) const {
    uint32_t v = 0;
    for(int i = 0; i < n; i++) {
      v = (v << 8) | mem.mem[static_cast<uint32_t>(a + i)];
    }
    return v;
  }
  void store(uint32_t a, int n, uint32_t v) {
    for(uint32_t w = a & ~3U; w <= ((a + n - 1) & ~3U); w += 4) {
      const uint32_t was = load(w, 4);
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
    if(o.wb != 0 and d.rs1 != d.rd) return STOP_ILLEGAL;
    if(o.gform != GF_NONE and
       gop_eval(o.gfn, o.gsize_bits, R[d.rs1], o.reads_rs2 ? R[d.rs2] : d.imm, X, N, Z, V, C).T != 0) {
      return STOP_GTRAP;
    }
    if(o.is_load or o.is_store) {
      /* a .post store's address is rs1 itself */
      const uint32_t ea = R[d.rs1] + ((o.wb == 2) ? 0 : d.imm);
      if(ea & (o.mem_bytes - 1)) return STOP_MISALIGN;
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
    if(is_cas(d.op)) {
      /* [rs1 + imm] == rs2: store rd; rd = the old value either way */
      const uint32_t old = load(a + d.imm, o.mem_bytes);
      if(old == (R[d.rs2] & MSK(8 * o.mem_bytes))) {
	store(a + d.imm, o.mem_bytes, R[d.rd]);
      }
      R[d.rd] = old;
    }
    else if(o.is_load) {
      uint32_t v = load(a + d.imm, o.mem_bytes);
      if(o.load_signed) v = static_cast<uint32_t>(SX(v, 8 * o.mem_bytes));
      R[d.rd] = v;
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
      store(a + d.imm, o.mem_bytes, R[d.rd]);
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
