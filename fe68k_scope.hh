/* The 68k front end's scope (docs/FE68K.md milestone 1), shared by the front
 * end model (fe68k.cc) and the random program generator (m68k_gen.cc), so a
 * generated program contains only what the front end delivers.
 *
 * Slice S3: PLA flows, guest control flow and indexed addressing included.
 * An instruction is in scope when its flow (uisa_model::select_flow, the uisa
 * tree's generated tables) is a PLA flow and
 *   - its selection does not depend on the SR (the front end has no SR yet),
 *   - no uop is a cas (a cas flow is serialized whole -- the first uop
 *     serializes, a flow-level property the per-uop field path does not
 *     carry yet -- and cas.8 / cas.16 are not in the core; a serialized flow
 *     must also fit in the core's 4-entry decode queue, machine.vh FLOW_MAX),
 *   - no uop names gpc or gsr (G_PC / G_SR: their values are millicode's, S4),
 *   - its lowered flow (lower() below: guest-pc ops and index expansion) has
 *     no load after a store (core.sv FLOW ORDER) and is at most FLOW_MAX core
 *     uops (machine.vh, 8 since S3: a writeback store (st.N.pre/.post) is
 *     two, decode_uisa.sv, every other uop one) -- or, since S5, it is cut
 *     into ICQ instructions that keep the point-of-no-return rule
 *     (chunk_flow, below).
 * S5 adds MOVEM (the sequencer flows of flows.yaml: lower_movem), legal
 * modes only.
 * Anything else is reported, by the first reason that applies.  S1's scope
 * (straight-line: no guest control flow and no guest-pc arithmetic) is the
 * same check with cf = false; the S1 generator mode keeps it.
 *
 * The guest-pc ops are lowered here, at decode (FE68K.md decision 3), to ops
 * the back end already has; pc is the 68k instruction's address and b the
 * uop's resolved immediate (uisa_sem.inc: GPC_INSN + b):
 *   gpcaddi rd, b      -> addi rd, x0, pc + b
 *   gpushr  a7, b      -> addi x31, x0, pc + b ; st.32.pre.gd x31, -4(a7)
 *                         (x31, flows.yaml t3, is the front end's: a pushing
 *                         flow that names it is out of scope; none does)
 *   gbcc.t  b          -> jal x0, b          (exec: pc + imm)
 *   gbcc.<c> b         -> bcc.<c> b          (on the renamed NZVC)
 *   gbnz / gbz rs1, b  -> b.ne / b.eq rs1, x0, b
 *   gjr rs1, b         -> gjr rs1, b         (uisa_uop GUEST_JR: rs1 + b,
 *                         not jalr's (rs1 + b) & ~3: 68k code is 2-aligned)
 *   and two folds: a gjr through a register a gpcaddi of the same flow set
 *   (JMP / JSR d16(PC)) is the direct jal x0, b1 + b2, and that gpcaddi goes
 *   when it wrote a flow temp (x27-x31) nothing else reads (so JSR d16(PC)
 *   is 4 core uops: FLOW_MAX); a gjr x0, b (JMP / JSR abs.W / abs.L) is the
 *   direct jal x0, b - pc.
 * A flow's only branch is its last uop.  Its class, for the predictor: a call
 * (the flow pushes: gpushr), a return (gjr through a register an ld from a7
 * loaded: RTS), an unconditional direct jump (jal), an indirect jump (gjr) or
 * a conditional branch (bcc / b.ne / b.eq). */
#ifndef __fe68k_scope_hh__
#define __fe68k_scope_hh__

#include <algorithm>
#include <cstdint>
#include <string>
#include <vector>
#include "uisa.h"
#include "uisa_machine.h"
#include "fe68k_mc.hh"

#ifndef FE68K_FLOW_MAX
#define FE68K_FLOW_MAX 8   /* machine.vh FLOW_MAX (the Makefile passes it) */
#endif

namespace fe68k {

/* the agreed end of a test program: BKPT #0 (the front end delivers a uisa
 * halt for it; a 68040 would take an illegal-instruction exception) */
static const uint16_t HALT_OPWORD = 0x4848;

/* the front end's temp: gpushr's return address */
static const int FE_TMP = 31;

/* the core uops a flow uop becomes */
static inline int core_uops(uint16_t op) {
  return (op != uisa_model::UISA_PSEUDO_IDX && uisa::OPS[op].wb != 0) ? 2 : 1;
}

/* branch classes (the predictor's) */
enum { BC_NONE = 0, BC_COND, BC_UNCOND, BC_CALL, BC_RET, BC_IND, BC_EXIT, BC_NUM };
/* BC_EXIT: a millicode routine's gexit (S4: an indirect jump to gpc, predicted
 * to the instruction's fall-through) */
static const char *const BC_NAMES[BC_NUM] = {"none", "cond", "uncond", "call", "ret", "ind", "exit"};

struct low_uop {
  uint16_t op;
  uint8_t rd, rs1, rs2;
  uint32_t imm;
  /* S7 (fold_bwb): a plain load / store that also writes rs1 + binc to rs1
   * (the field lanes' bwb attribute, fe.sv FO_BWB; uop.vh bdst) */
  bool bwb = false;
  int16_t binc = 0;
  /* MA (split_mis): a byte piece of a split misaligned access (uop.vh mis:
   * bit 3 piece, bit 2 not the first byte, bits 1:0 the whole access's SSW
   * SIZE) */
  uint8_t mis = 0;
  /* fold_idx: a load indexed by rs2: {valid, .L, scale[1:0]} (uop.vh idx) */
  uint8_t ix = 0;
  /* the idx (lowered::xs) this uop is of, or -1 */
  int8_t xid = -1;
};
/* an idx fold_idx may fold: temp t = b (0: none) + X, ix its .L / scale, + bd */
struct low_idx {
  uint8_t t, b, X, ix;
  uint32_t bd;
};

struct lowered {
  std::vector<low_uop> u;
  std::vector<low_idx> xs;
  int n_core = 0;
  int cls = BC_NONE;     /* the last uop's branch class */
  bool direct = false;   /* its target is pc + its imm (jal, bcc, b.ne / b.eq) */
  std::string why;       /* out of scope, or "" */
  /* S5: the ICQ instructions the flow is delivered as (chunk_flow): the index
   * in u of each one's last uop (eoi).  One entry for a flow of at most
   * FLOW_MAX core uops.  chunk_why: a long flow that cannot be chunked under
   * the point-of-no-return rule (chunk_flow), or "" */
  std::vector<size_t> ends;
  std::string chunk_why;
};

/* ---- long flows (slice S5) ----
 *
 * A flow of more than FLOW_MAX core uops (MOVEM, full-format index forms,
 * byte-wise bitfield read-modify-writes) is delivered as a run of ICQ
 * instructions ("chunks"), each at most FLOW_MAX core uops, all at the 68k
 * instruction's pc and npc, eoi on each chunk's last uop and insn_end on the
 * last chunk's (the millicode precedent: an ICQ instruction is not a 68k
 * instruction, S4).  The core needs nothing new: every chunk is an ordinary
 * flow, so FLOW LENGTH, the ICQ window, w_dq_head_whole and the second retire
 * slot hold as in S3.  A restart can land between two chunks (an xflush
 * replaces the next ICQ instruction; S6's faults and the table walker
 * restart at the faulting uop's pc); every such restart is at the 68k pc
 * (mc = 0), so the front end decodes the instruction again from its first
 * uop.  That is correct only under the point-of-no-return rule, checked here
 * for every chunked flow:
 *
 *   P1  no memory access (load or store) in a chunk after the first chunk
 *       that writes guest state (a guest register d0-a7 / gpc / gsr, the
 *       flags, a writeback store's base): every access that can fault comes
 *       before the first guest write retires (uisa doc/uisa.md millicode
 *       rule 2, "faults before commits"; a chunk is atomic, so the loads of
 *       the chunk that first writes guest state may write it directly);
 *   P2  guest state written in a chunk other than the last is state the
 *       flow does not read before writing it (a register's, or the flags',
 *       old value is dead): a restart from the first uop then reads every
 *       register and flag it reads unchanged, and rewrites the rest;
 *   P3  a store in a chunk other than the last only in a flow with no load
 *       at all (MOVEM registers-to-memory): the store is then a function of
 *       guest registers P2 keeps unchanged, so a restart rewrites the same
 *       bytes, and no load re-reads memory an earlier chunk changed (a
 *       memory-indirect pointer under the stored bytes);
 *   P4  the first chunk writes no guest state, so a cycle that retires an
 *       instruction's end never retires a guest write of the next (the
 *       second retire slot takes one more ICQ instruction at most): top.cc's
 *       compare at instruction ends stays exact.
 *
 * Cutting: the last chunk is the longest suffix of at most FLOW_MAX core
 * uops that satisfies the rule, the first ends before the first guest write
 * (P4), the rest are cut greedily.  A register a non-last chunk would read
 * and then write (an (An)+ / -(An) update ahead of more work) is first
 * renamed to a free x register from its write on and copied back at the end
 * (rename_from).  top.cc checks the rule's effect at every chunk boundary
 * (the PNR probe: restarting the instruction from the RTL's state there must
 * give the 68040's result). */
static inline bool low_flags_write(const low_uop &u) {
  const uisa::opinfo &o = uisa::OPS[u.op];
  return o.writes_nzvc or o.writes_x;
}
static inline bool low_guest_write(const low_uop &u) {
  const uisa::opinfo &o = uisa::OPS[u.op];
  return (o.writes_rd and u.rd >= uisa_model::G_D and u.rd <= uisa_model::G_SR) or low_flags_write(u) or o.wb != 0;
}
static inline bool low_reads(const low_uop &u, int r) {
  const uisa::opinfo &o = uisa::OPS[u.op];
  return (o.reads_rs1 and u.rs1 == r) or (o.reads_rs2 and u.rs2 == r) or (o.reads_rd and u.rd == r) or
    (o.wb != 0 and (u.rs1 == r or u.rs2 == r));
}
static inline bool low_writes(const low_uop &u, int r) {
  const uisa::opinfo &o = uisa::OPS[u.op];
  return r != 0 and ((o.writes_rd and u.rd == r) or (o.wb != 0 and u.rs1 == r));
}
/* the point-of-no-return rule (P1-P4 above) on L's chunks; "" or why not */
static inline std::string pnr_check(const lowered &L) {
  using namespace uisa;
  const size_t nc = L.ends.size();
  if(nc <= 1) {
    return "";
  }
  size_t lo = 0;
  int first_w = -1;   /* the first chunk writing guest state */
  bool any_load = false;
  for(const low_uop &u : L.u) {
    any_load |= OPS[u.op].is_load and not OPS[u.op].is_store;
  }
  for(size_t c = 0; c < nc; c++) {
    const bool last = (c + 1 == nc);
    for(size_t i = lo; i <= L.ends[c]; i++) {
      const low_uop &u = L.u[i];
      const opinfo &o = OPS[u.op];
      if((o.is_load or o.is_store) and first_w >= 0 and static_cast<int>(c) > first_w) {
	return "a memory access after a chunk that wrote guest state (P1)";
      }
      if(not last and o.is_store and any_load) {
	return "a store before the last chunk in a flow that loads (P3)";
      }
      if(c == 0 and low_guest_write(u)) {
	return "guest state written in the first chunk (P4)";
      }
      if(not last and low_flags_write(u)) {
	/* P2 for the flags: not read before (nor by the writer itself) */
	for(size_t j = 0; j <= i; j++) {
	  const opinfo &oj = OPS[L.u[j].op];
	  if((o.writes_nzvc and oj.reads_nzvc) or (o.writes_x and oj.reads_x)) {
	    return "flags read and then written before the last chunk (P2)";
	  }
	}
      }
      if(not last and ((o.writes_rd and u.rd >= uisa_model::G_D and u.rd <= uisa_model::G_SR) or o.wb != 0)) {
	/* P2: the register's first access in the flow must be a write */
	const int r = (o.wb != 0) ? u.rs1 : u.rd;
	for(size_t j = 0; j <= i; j++) {
	  if(low_reads(L.u[j], r)) {
	    return "guest register r" + std::to_string(r) + " read and then written before the last chunk (P2)";
	  }
	  if(j < i and low_writes(L.u[j], r)) {
	    break;
	  }
	}
      }
      if(first_w < 0 and low_guest_write(u)) {
	first_w = static_cast<int>(c);
      }
    }
    lo = L.ends[c] + 1;
  }
  return "";
}
/* At most FE68K_FLOW_STORES stores in one ICQ instruction: the LSU holds a
 * plain store in one of its MEM_SCHED_ENTRIES slots (machine.vh: 6) from
 * issue until it retires and is written, and an ICQ instruction retires
 * whole, so a flow with more stores than slots can never retire (found in
 * S5: a 7-store flow hangs the core; core.sv's FLOW STORES checker stops
 * on one).  No PLA flow has more than 3. */
#ifndef FE68K_FLOW_STORES
#define FE68K_FLOW_STORES 6
#endif
static inline int low_stores(const low_uop &u) { return uisa::OPS[u.op].is_store ? 1 : 0; }
/* cut L into ICQ instructions with the last chunk starting at s: the first
 * ends before the first guest write (P4), the rest greedily.  false: no such
 * cut (a guest write in the first uop) */
static inline bool cut_at(lowered &L, size_t s) {
  const size_t n = L.u.size();
  L.ends.clear();
  size_t g0 = n;
  for(size_t i = 0; i < n and g0 == n; i++) {
    if(low_guest_write(L.u[i])) {
      g0 = i;
    }
  }
  int cur = 0, nst = 0;
  bool first = true;
  for(size_t i = 0; i < s; i++) {
    if(first and i == g0) {
      if(i == 0) {
	return false;
      }
      L.ends.push_back(i - 1);
      first = false;
      cur = nst = 0;
    }
    if(cur + core_uops(L.u[i].op) > FE68K_FLOW_MAX or nst + low_stores(L.u[i]) > FE68K_FLOW_STORES) {
      L.ends.push_back(i - 1);
      first = false;
      cur = nst = 0;
    }
    cur += core_uops(L.u[i].op);
    nst += low_stores(L.u[i]);
  }
  if(s > 0) {
    L.ends.push_back(s - 1);
  }
  L.ends.push_back(n - 1);
  return true;
}
/* the longest last chunk's start */
static inline size_t last_chunk_start(const lowered &L) {
  size_t s = L.u.size();
  int acc = 0, nst = 0;
  while(s > 0 and acc + core_uops(L.u[s - 1].op) <= FE68K_FLOW_MAX and
	nst + low_stores(L.u[s - 1]) <= FE68K_FLOW_STORES) {
    nst += low_stores(L.u[s - 1]);
    acc += core_uops(L.u[--s].op);
  }
  return s;
}
static inline int n_stores(const lowered &L) {
  int n = 0;
  for(const low_uop &u : L.u) n += low_stores(u);
  return n;
}
static inline void cut_chunks(lowered &L) {
  if(L.n_core <= FE68K_FLOW_MAX and n_stores(L) <= FE68K_FLOW_STORES) {
    L.ends.assign(1, L.u.size() - 1);
    return;
  }
  /* the longest last chunk that satisfies the rule, else the longest */
  const size_t s0 = last_chunk_start(L);
  for(size_t s = s0; s < L.u.size(); s++) {
    if(cut_at(L, s) and pnr_check(L).empty()) {
      return;
    }
  }
  if(not cut_at(L, s0)) {
    L.ends.assign(1, L.u.size() - 1);   /* (pnr_check: the first chunk writes) */
  }
}
/* P2's repair: guest register r, written at uop i in a chunk other than the
 * last after the flow read it (an (An)+ / -(An) update ahead of more work:
 * DIVx.L -(An)), is renamed from there to a free x register (x1-x26, dead
 * outside a routine) and copied back at the end (before a final branch).
 * false: no free register */
static inline bool rename_from(lowered &L, size_t i, int r) {
  int t = -1;
  for(int c = 1; c <= 26 and t < 0; c++) {
    bool used = false;
    for(const low_uop &u : L.u) {
      used |= (u.rd == c or u.rs1 == c or u.rs2 == c);
    }
    if(not used) {
      t = c;
    }
  }
  if(t < 0) {
    return false;
  }
  /* the write at i (its own reads keep r: the old value), and every access
   * after it */
  L.u[i].rd = static_cast<uint8_t>(t);
  for(size_t j = i + 1; j < L.u.size(); j++) {
    low_uop &u = L.u[j];
    const uisa::opinfo &o = uisa::OPS[u.op];
    if(o.reads_rs1 and u.rs1 == r) u.rs1 = static_cast<uint8_t>(t);
    if(o.reads_rs2 and u.rs2 == r) u.rs2 = static_cast<uint8_t>(t);
    if((o.reads_rd or o.writes_rd) and u.rd == r) u.rd = static_cast<uint8_t>(t);
  }
  const low_uop mv{uisa::UISA_ADD, static_cast<uint8_t>(r), static_cast<uint8_t>(t), 0, 0};
  const bool br = uisa::OPS[L.u.back().op].cti != uisa::CTI_NONE;
  L.u.insert(br ? L.u.end() - 1 : L.u.end(), mv);
  L.n_core += core_uops(mv.op);
  return true;
}
/* the .nf twin of a flag-setting op (the same result, no flags), or 0 */
static inline uint16_t nf_op(uint16_t op) {
  const std::string want = std::string(uisa::OPS[op].mnem) + ".nf";
  for(int j = 0; j < uisa::UISA_NUM_OPS; j++) {
    if(want == uisa::OPS[j].mnem) {
      return static_cast<uint16_t>(j);
    }
  }
  return 0;
}
/* MA (found by the Linux run: DIVSL.L <ea>,Dr:Dq, a 12-uop flow): P2's repair
 * for the flags.  The first flag-setting op that reads the flags it writes,
 * or follows a read of them (a divide keeps N Z V on a zero divisor or an
 * overflow), would write them in a chunk before the last.  Its .nf twin
 * computes its register into a free x register (x1-x26, dead outside a
 * routine) where it stood, the later reads of the register take that, and
 * the op itself moves to the flow's end (before a final branch), where it
 * writes the register and the flags with the same inputs: nothing it passes
 * writes its sources or its register or uses the flags.  A flags-only op
 * (rd x0) just moves.  The twin traps as the op does (a zero divisor), at
 * the op's old place.  false: no such op, or it cannot move */
static inline bool flags_repair(lowered &L) {
  using namespace uisa;
  size_t end = L.u.size();
  if(end > 0 and OPS[L.u[end - 1].op].cti != CTI_NONE) {
    --end;
  }
  for(size_t i = 0; i < end; i++) {
    const low_uop m = L.u[i];
    const opinfo &o = OPS[m.op];
    if(not(o.writes_nzvc or o.writes_x) or o.is_load or o.is_store or o.cti != CTI_NONE or o.serialize) {
      continue;
    }
    bool rb = false;
    for(size_t j = 0; j <= i; j++) {
      const opinfo &oj = OPS[L.u[j].op];
      rb |= (o.writes_nzvc and oj.reads_nzvc) or (o.writes_x and oj.reads_x);
    }
    if(not rb) {
      continue;
    }
    const bool reg = o.writes_rd and m.rd != 0;
    if(reg and (o.reads_rd or nf_op(m.op) == 0)) {
      return false;
    }
    /* a source a later uop overwrites (DIVSL.L Dr,Dr:Dq: the remainder's
     * write to the divisor's register, found by the Linux run at 25.0M) is
     * copied to a free x register where the op stood, and the moved op reads
     * the copy */
    std::vector<int> cp;
    for(size_t k = i + 1; k < end; k++) {
      const low_uop &v = L.u[k];
      const opinfo &ov = OPS[v.op];
      for(int r = 1; r < 64; r++) {
	if(low_writes(v, r) and reg and r == m.rd) {
	  return false;
	}
	if(low_writes(v, r) and low_reads(m, r) and std::find(cp.begin(), cp.end(), r) == cp.end()) {
	  cp.push_back(r);
	}
      }
      if((o.writes_nzvc and (ov.reads_nzvc or ov.writes_nzvc)) or (o.writes_x and (ov.reads_x or ov.writes_x))) {
	return false;
      }
    }
    auto free_x = [&L]() {
      for(int c = 1; c <= 26; c++) {
	bool used = false;
	for(const low_uop &u : L.u) {
	  used |= (u.rd == c or u.rs1 == c or u.rs2 == c);
	}
	if(not used) {
	  return c;
	}
      }
      return -1;
    };
    std::vector<low_uop> copies;
    low_uop mm = m;
    for(int r : cp) {
      const int c = free_x();
      if(c < 0) {
	return false;
      }
      copies.push_back(low_uop{UISA_ADD, static_cast<uint8_t>(c), static_cast<uint8_t>(r), 0, 0});
      L.u.push_back(copies.back());   /* (reserve c for the next free_x; removed below) */
      if(o.reads_rs1 and mm.rs1 == r) mm.rs1 = static_cast<uint8_t>(c);
      if(o.reads_rs2 and mm.rs2 == r) mm.rs2 = static_cast<uint8_t>(c);
    }
    if(reg) {
      const int t = free_x();
      L.u.resize(L.u.size() - copies.size());
      if(t < 0) {
	return false;
      }
      low_uop tw = m;
      tw.op = nf_op(m.op);
      tw.rd = static_cast<uint8_t>(t);
      for(size_t k = i + 1; k < end; k++) {
	low_uop &v = L.u[k];
	const opinfo &ov = OPS[v.op];
	if(ov.reads_rs1 and v.rs1 == m.rd) v.rs1 = static_cast<uint8_t>(t);
	if(ov.reads_rs2 and v.rs2 == m.rd) v.rs2 = static_cast<uint8_t>(t);
	if(ov.reads_rd and v.rd == m.rd) v.rd = static_cast<uint8_t>(t);
	if(ov.wb != 0 and v.rs2 == m.rd) v.rs2 = static_cast<uint8_t>(t);
      }
      L.u[i] = tw;
      L.u.insert(L.u.begin() + static_cast<long>(end), mm);
      if(o.tied) {
	/* (a tied form -- rd is rs1, the divides -- takes its source in the
	 * twin's register first) */
	L.u[i].rs1 = static_cast<uint8_t>(t);
	L.u.insert(L.u.begin() + static_cast<long>(i), low_uop{UISA_ADD, static_cast<uint8_t>(t), m.rs1, 0, 0});
      }
    }
    else {
      L.u.resize(L.u.size() - copies.size());
      L.u.erase(L.u.begin() + static_cast<long>(i));
      L.u.insert(L.u.begin() + static_cast<long>(end) - 1, mm);
    }
    L.u.insert(L.u.begin() + static_cast<long>(i), copies.begin(), copies.end());
    L.n_core = 0;
    for(const low_uop &u : L.u) {
      L.n_core += core_uops(u.op);
    }
    return true;
  }
  return false;
}
/* cut L into ICQ instructions (L.ends) and check the rule (L.chunk_why) */
static inline void chunk_flow(lowered &L) {
  L.ends.clear();
  L.chunk_why.clear();
  const size_t n0 = L.u.size();
  if(n0 == 0) {
    return;
  }
  if(L.n_core <= FE68K_FLOW_MAX and n_stores(L) <= FE68K_FLOW_STORES) {
    L.ends.push_back(n0 - 1);
    return;
  }
  /* P2 repairs: a guest register read and then written before the last
   * chunk (not a writeback store's base) is renamed from its write on */
  for(int pass = 0; pass < 4; pass++) {
    const size_t last_lo = last_chunk_start(L);
    bool renamed = false;
    for(size_t i = 0; i < last_lo and not renamed; i++) {
      const low_uop &u = L.u[i];
      const uisa::opinfo &o = uisa::OPS[u.op];
      if(not(o.writes_rd and u.rd >= uisa_model::G_D and u.rd < uisa_model::G_PC and o.wb == 0)) {
	continue;
      }
      bool read_before = false;
      for(size_t j = 0; j <= i and not read_before; j++) {
	read_before = low_reads(L.u[j], u.rd);
	if(j < i and low_writes(L.u[j], u.rd)) {
	  break;
	}
      }
      if(read_before) {
	renamed = rename_from(L, i, u.rd);
	if(not renamed) {
	  break;
	}
      }
    }
    if(not renamed) {
      break;
    }
  }
  cut_chunks(L);
  L.chunk_why = (L.ends.size() > 1) ? pnr_check(L) : "guest state written by the first uop (P4)";
  if(L.chunk_why.find("flags read and then written") != std::string::npos and flags_repair(L)) {
    cut_chunks(L);
    L.chunk_why = (L.ends.size() > 1) ? pnr_check(L) : "guest state written by the first uop (P4)";
  }
  if(not L.chunk_why.empty()) {
    L.chunk_why = "a long flow of " + std::to_string(L.n_core) + " core uops breaks the point-of-no-return rule: " +
      L.chunk_why;
  }
}

/* ---- S7: base-update folding (docs/FE68K.md S7) ----
 *
 * After chunking, inside each ICQ instruction (chunk), an `addi b, b, k` that
 * is next to a plain load or store on base b is folded into it: the access
 * also writes b + k to b (uop.vh bdst, written at address generation):
 *
 *   post  ld/st x, d(b) ; addi b, b, k   ->  ld/st x, d(b)    [b += k]
 *   pre   addi b, b, k ; ld/st x, d(b)   ->  ld/st x, d+k(b)  [b += k]
 *
 * Conditions: b is a guest data / address register or an x register (1..47,
 * not x0, gpc, gsr or the return stack); the access is a plain one (not a
 * writeback store, which the core folds itself: uisa_uop.sv fold; not ld.c /
 * st.c, not cas); a load's rd is not b (post: the addi would read the loaded
 * value; pre: the load would overwrite b); a pre store's data (rd) is not b
 * (it would store the new b); k fits 16 bits signed.
 *
 * Folding never crosses a chunk boundary, so every chunk keeps its set of
 * accesses and of guest writes and reads: pnr_check's P1-P4, which are
 * statements about those sets per chunk, hold for the folded flow exactly
 * as for the unfolded one (and the base's read-before-write inside the
 * folded uop is the addi's).  The FLOW_MAX and FLOW STORES counts only
 * shrink.  The generator (m68k_gen) and scope() see the unfolded flow. */
static inline bool fold_reg_ok(int r) { return r >= 1 and r <= 47; }
static inline bool fold_mem_ok(const low_uop &u) {
  const uisa::opinfo &o = uisa::OPS[u.op];
  return (o.is_load != o.is_store) and o.wb == 0 and not o.reads_u and not o.writes_u and not u.bwb and
    not o.lock_begin and not o.lock_end and not o.is_probe and o.cti == uisa::CTI_NONE and u.op != uisa::UISA_GPUSHR;
}
static inline bool fold_addi(const low_uop &u, int b, int32_t *k) {
  if(u.op != uisa::UISA_ADDI or u.rd != b or u.rs1 != b) {
    return false;
  }
  const int32_t v = static_cast<int32_t>(u.imm);
  if(v < -32768 or v > 32767) {
    return false;
  }
  *k = v;
  return true;
}
/* an idx and the load after it at its temp, which nothing reads later: one
 * load, indexed (uop.vh idx).  A merging load (ld.8.f / ld.16.f) keeps its
 * index uops: its old register has the core's one extra operand */
static inline void fold_idx(lowered &L, int *n = nullptr) {
  std::vector<low_uop> out;
  std::vector<size_t> ends;
  size_t lo = 0;
  for(size_t c = 0; c < L.ends.size(); c++) {
    const size_t hi = L.ends[c];
    for(size_t i = lo; i <= hi; i++) {
      const int x = L.u[i].xid;
      size_t j = i;
      while(x >= 0 and j <= hi and L.u[j].xid == x) {
	++j;
      }
      bool ok = x >= 0 and j <= hi;
      if(ok) {
	const low_uop &l = L.u[j];
	const uisa::opinfo &o = uisa::OPS[l.op];
	const low_idx &I = L.xs[static_cast<size_t>(x)];
	ok = fold_mem_ok(l) and o.is_load and o.writes_rd and not o.reads_rd and l.rs1 == I.t and l.rs2 == 0 and I.t >= 27 and I.t <= 31;
	for(size_t k = j + 1; k < L.u.size() and ok and l.rd != I.t; k++) {
	  const uisa::opinfo &q = uisa::OPS[L.u[k].op];
	  if((q.reads_rs1 and L.u[k].rs1 == I.t) or ((q.reads_rs2 or q.wb != 0) and L.u[k].rs2 == I.t) or
	     (q.reads_rd and L.u[k].rd == I.t)) {
	    ok = false;
	  }
	  if(q.writes_rd and L.u[k].rd == I.t) {
	    break;
	  }
	}
      }
      if(ok) {
	const low_idx &I = L.xs[static_cast<size_t>(x)];
	low_uop m = L.u[j];
	m.rs1 = I.b;
	m.rs2 = I.X;
	m.ix = I.ix;
	m.imm += I.bd;
	out.push_back(m);
	i = j;
	if(n) ++*n;
	continue;
      }
      out.push_back(L.u[i]);
      if(x >= 0) {      /* (its other uops as they are) */
	for(++i; i < j; i++) {
	  out.push_back(L.u[i]);
	}
	--i;
      }
    }
    ends.push_back(out.size() - 1);
    lo = hi + 1;
  }
  L.u.swap(out);
  L.ends.swap(ends);
}
/* UNLK: addi b, s, k ; ld.32 rd, -k(b) with b another of A0-A7 than s and rd:
 * a load at 0(s) whose base update names b in rs2 (uisa_uop.sv) */
static inline bool fold_other(const low_uop &a, const low_uop &m) {
  return a.op == uisa::UISA_ADDI and m.op == uisa::UISA_LD_32_GD and not m.bwb and
    a.rd >= 40 and a.rd <= 47 and a.rs1 != a.rd and fold_reg_ok(a.rs1) and m.rs1 == a.rd and m.rd != a.rd and
    (a.imm + m.imm) == 0 and static_cast<int32_t>(a.imm) >= -32768 and static_cast<int32_t>(a.imm) <= 32767;
}
/* MULx.L #imm,Dh:Dl: addi t, x0, k ; mulh[u] x, l, t ; mul l, l, t ;
 * tstd.32 h, x, l, the flow's last uops: one multiply by k whose base update
 * is the product's high word, to h in rs2 (uisa_uop.sv; h = l: h's wins) */
static inline bool fold_mul64(const low_uop *u) {
  return u[0].op == uisa::UISA_ADDI and u[0].rs1 == 0 and u[0].rd >= 27 and u[0].rd <= 31 and
    (u[1].op == uisa::UISA_MULHU or u[1].op == uisa::UISA_MULH) and u[1].rd >= 27 and u[1].rd <= 31 and
    u[1].rd != u[0].rd and u[1].rs2 == u[0].rd and u[1].rs1 >= 32 and u[1].rs1 <= 39 and
    u[2].op == uisa::UISA_MUL and u[2].rd == u[1].rs1 and u[2].rs1 == u[1].rs1 and u[2].rs2 == u[0].rd and
    u[3].op == uisa::UISA_TSTD_32 and u[3].rs1 == u[1].rd and u[3].rs2 == u[2].rd and u[3].rd >= 32 and u[3].rd <= 39;
}
/* the register a uop's base update (bwb) writes */
static inline uint8_t bwb_reg(uint16_t op, uint8_t rs1, uint8_t rs2) {
  return (uisa::OPS[op].unit == uisa::UNIT_MUL or (uisa::OPS[op].is_load and rs2 != 0)) ? rs2 : rs1;
}
/* fold L's base updates (above); the number folded, by kind (post / pre) */
static inline void fold_bwb(lowered &L, int *n_post = nullptr, int *n_pre = nullptr) {
  std::vector<low_uop> out;
  std::vector<size_t> ends;
  size_t lo = 0;
  for(size_t c = 0; c < L.ends.size(); c++) {
    const size_t hi = L.ends[c];
    for(size_t i = lo; i <= hi; i++) {
      low_uop u = L.u[i];
      int32_t k = 0;
      if(i + 3 == hi and fold_mul64(&L.u[i])) {
	low_uop m = L.u[i + 2];
	m.op = (L.u[i + 1].op == uisa::UISA_MULH) ? uisa::UISA_MULSI_32 : uisa::UISA_MULUI_32;
	m.rs2 = L.u[i + 3].rd;
	m.imm = u.imm;
	m.bwb = true;
	out.push_back(m);
	i += 3;
	if(n_post) ++*n_post;
	continue;
      }
      if(i < hi and fold_other(u, L.u[i + 1])) {
	low_uop m = L.u[i + 1];
	m.rs1 = u.rs1;
	m.rs2 = u.rd;
	m.imm = 0;
	m.bwb = true;
	m.binc = static_cast<int16_t>(u.imm);
	out.push_back(m);
	++i;
	if(n_post) ++*n_post;
	continue;
      }
      if(i < hi and fold_mem_ok(u) and fold_reg_ok(u.rs1) and
	 not(uisa::OPS[u.op].is_load and u.rd == u.rs1) and fold_addi(L.u[i + 1], u.rs1, &k)) {
	u.bwb = true;
	u.binc = static_cast<int16_t>(k);
	out.push_back(u);
	++i;
	if(n_post) ++*n_post;
	continue;
      }
      if(i < hi and fold_mem_ok(L.u[i + 1]) and fold_reg_ok(L.u[i + 1].rs1) and
	 fold_addi(u, L.u[i + 1].rs1, &k) and L.u[i + 1].rd != L.u[i + 1].rs1) {
	low_uop m = L.u[i + 1];
	m.imm += static_cast<uint32_t>(k);
	m.bwb = true;
	m.binc = static_cast<int16_t>(k);
	out.push_back(m);
	++i;
	if(n_pre) ++*n_pre;
	continue;
      }
      out.push_back(u);
    }
    ends.push_back(out.size() - 1);
    lo = hi + 1;
  }
  L.u.swap(out);
  L.ends.swap(ends);
}

/* ---- MA: misaligned accesses (docs/FE68K.md, "MA") ----
 *
 * The core requires natural alignment.  A misaligned guest access reaches
 * the ROB head with mem_address_not_aligned (exec.sv bad_addr; the l1d makes
 * no access), and in m68k mode the core flushes and re-runs the ICQ
 * instruction serialized (B0's r_gflow_ser) at the faulting uop's pc,
 * telling the front end (core.sv be_exc_mis).  Decode then splits every
 * 2- or 4-byte access of that 68k instruction into byte pieces (the
 * re-run's mis_mode, fe68k.cc): a byte is naturally aligned whatever the
 * address, and decode does not know the address.  The pieces go in
 * ascending address order, which is q800sim's order for an access it splits
 * (a page-crossing one, byte by byte: cpu.cc mem_read / mem_write), so the
 * first piece to fault is the byte q800sim faults on, FA is its address,
 * and MA is set for a fault on any byte but the first (uop.vh mis; core.sv
 * w_afault_ssw).  A fault on a later piece leaves the earlier pieces'
 * stores written (W5's partial-store commit, and every earlier ICQ
 * instruction of the split flow has retired), as q800sim leaves the bytes
 * before its fault written.
 *
 *   ld.32 rd, d(b)   ->  ld.8u T0, d(b) ; ld.8u T1, d+1(b) ; slli T0, T0, 8 ;
 *                        or T0, T0, T1 ; ... ; or rd, T0, T1          (10)
 *                        (ld.32.f: then mov.32 x0, rd, MOVE.L's flags;
 *                        ld.16.f: the last or to T0, then mov.16 rd, T0)
 *   ld.16s rd, d(b)  ->  ld.8s T0, d(b) ; ld.8u T1, d+1(b) ; slli T0, T0, 8 ;
 *                        or rd, T0, T1                                (4)
 *   st.32 rd, d(b)   ->  srli T0, rd, 24 ; srli T1, rd, 16 ; srli T2, rd, 8 ;
 *                        st.8 T0, d(b) ; st.8 T1, d+1(b) ; st.8 T2, d+2(b) ;
 *                        st.8 rd, d+3(b)                              (7)
 *   st.N.pre / .post rs2, d(b): the pieces of rs2 at b + d / b, then
 *                        addi b, b, d (the old b is read throughout)
 * (a displacement whose last byte does not fit 16 bits signed first takes
 * addi TA, b, d).  ld.c / st.c become ld.c.8 / st.c.8 pieces (each reads
 * u).  The register is written by the last uop only, after every piece.
 * The temporaries are the reserved specifiers 55-63 (uop.vh: 50-53 the
 * return stack, 54 the crack modes' temporary), which no flow or routine
 * names.  Locked accesses (ldl / stu: CAS, CAS2, TAS millicode) split as
 * plain ones (the core has no lock to keep; q800sim splits them the same);
 * a cas uop is never delivered (eff_flow).  The split flow is cut into ICQ
 * instructions by chunk_flow (the point-of-no-return rule) as any long
 * flow. */
static const uint8_t MIS_TA = 55, MIS_T0 = 56, MIS_T1 = 57, MIS_T2 = 58;   /* (59-63: mis_sink's) */
static inline bool mis_splittable(uint16_t op) {
  const uisa::opinfo &o = uisa::OPS[op];
  return (o.is_load != o.is_store) and o.mem_bytes > 1 and not(o.lock_end and o.reads_u) and
    not o.is_probe and o.cti == uisa::CTI_NONE;
}
/* a cas uop of more than a byte (CAS's PLA flows: the front end runs the
 * millicode routine instead, eff_flow; ldl / stu are plain accesses in the
 * core and split like any other, as q800sim's CAS / CAS2 / TAS are a plain
 * read and write) */
static inline bool mis_locked(uint16_t op) {
  const uisa::opinfo &o = uisa::OPS[op];
  return o.is_load and o.is_store and o.mem_bytes > 1 and o.mem_bytes != 16;
}
/* mov16 (MOVE16's line copy, uisa mem_bytes 16): reads and writes memory
 * like cas, but is delivered (exec.sv S_MOV16, the l1d's two passes); it
 * ignores the low 4 address bits, so it is never misaligned */
static inline bool is_mov16(uint16_t op) {
  const uisa::opinfo &o = uisa::OPS[op];
  return o.is_load and o.is_store and o.mem_bytes == 16;
}
/* the byte op of op's form and space: ld[.c].8u / ld[.c].8s, st[.c].8 */
static inline uint16_t mis_byte_op(uint16_t op, bool sgn) {
  static std::vector<int> tab;
  if(tab.empty()) {
    tab.assign(uisa::UISA_NUM_OPS * 2, -1);
    for(int i = 0; i < uisa::UISA_NUM_OPS; i++) {
      if(not mis_splittable(static_cast<uint16_t>(i))) {
	continue;
      }
      std::string m = uisa::OPS[i].mnem;
      /* (CAS: ldl.N / stu.N split into the plain byte pieces) */
      if(m.compare(0, 4, "ldl.") == 0) m = "ld." + m.substr(4);
      if(m.compare(0, 4, "stu.") == 0) m = "st." + m.substr(4);
      if(m.compare(0, 3, "ld.") != 0 and m.compare(0, 3, "st.") != 0) {
	continue;   /* (gpushr: lowered to a st.32.pre before splitting) */
      }
      const std::string sp = m.substr(m.rfind('.'));   /* the space: .h .gd .gp .ga */
      const bool cond = (m.compare(0, 5, "ld.c.") == 0) or (m.compare(0, 5, "st.c.") == 0);
      const bool ld = uisa::OPS[i].is_load;
      for(int sg = 0; sg < 2; sg++) {
	const std::string want = std::string(ld ? "ld" : "st") + (cond ? ".c" : "") + ".8" +
	  (ld ? (sg ? "s" : "u") : "") + sp;
	for(int j = 0; j < uisa::UISA_NUM_OPS; j++) {
	  if(want == uisa::OPS[j].mnem) {
	    tab[static_cast<size_t>(i) * 2 + static_cast<size_t>(sg)] = j;
	  }
	}
      }
    }
  }
  const int r = tab[static_cast<size_t>(op) * 2 + (sgn ? 1 : 0)];
  if(r < 0) {
    abort();
  }
  return static_cast<uint16_t>(r);
}
/* the pieces of one access u (mis_splittable) appended to out */
static inline void mis_split_one(const low_uop &u, std::vector<low_uop> &out) {
  using namespace uisa;
  if(u.op == UISA_GPUSHR) {
    /* (the constant to the front end's temporary, then a writeback store) */
    out.push_back(low_uop{UISA_ADDI, static_cast<uint8_t>(FE_TMP), 0, 0, u.imm});
    mis_split_one(low_uop{UISA_ST_32_PRE_GD, u.rs1, u.rs1, static_cast<uint8_t>(FE_TMP), static_cast<uint32_t>(-4)}, out);
    return;
  }
  const opinfo &o = OPS[u.op];
  const int n = o.mem_bytes;
  const uint8_t sz = (n == 2) ? 2 : 0;   /* SSW SIZE: W 10, L 00 */
  uint8_t b = u.rs1;
  int32_t d = static_cast<int32_t>(u.imm);
  int32_t upd = 0;
  if(o.wb != 0) {
    upd = d;
    d = (o.wb == 1) ? d : 0;   /* pre: at b + d; post: at b */
  }
  if(d < -32768 or d + n - 1 > 32767) {
    out.push_back(low_uop{UISA_ADDI, MIS_TA, b, 0, static_cast<uint32_t>(d)});
    b = MIS_TA;
    d = 0;
  }
  auto piece = [&](uint16_t op, uint8_t rd, int i) {
    low_uop p{op, rd, b, 0, static_cast<uint32_t>(d + i)};
    p.mis = static_cast<uint8_t>(8 | (i > 0 ? 4 : 0) | sz);
    out.push_back(p);
  };
  if(o.is_load) {
    /* ld.N.f (writes NZVC): MOVE's flags from the value, by a flags-only
     * guest mov after the combine (ld.16.f: the merging mov.16), as the flow was before the fold
     * (mis_sink moves it past the flow's last access) */
    for(int i = 0; i < n; i++) {
      piece(mis_byte_op(u.op, i == 0 and o.load_signed), i == 0 ? MIS_T0 : MIS_T1, i);
      if(i > 0) {
	out.push_back(low_uop{UISA_SLLI, MIS_T0, MIS_T0, 0, 8});
	out.push_back(low_uop{UISA_OR, static_cast<uint8_t>((i + 1 == n and not o.reads_rd) ? u.rd : MIS_T0), MIS_T0, MIS_T1, 0});
      }
    }
    if(o.writes_nzvc) {
      if(o.reads_rd) {
	out.push_back(low_uop{UISA_MOV_16, u.rd, u.rd, MIS_T0, 0});
      }
      else {
	out.push_back(low_uop{static_cast<uint16_t>(n == 2 ? UISA_MOV_16Z : UISA_MOV_32), 0, 0, u.rd, 0});
      }
    }
    return;
  }
  /* the shifted bytes first (each its own temporary), then the stores:
   * the stores can then make a chunk of their own */
  const uint8_t data = (o.wb != 0) ? u.rs2 : u.rd;
  const uint8_t tb[3] = {MIS_T0, MIS_T1, MIS_T2};
  for(int i = 0; i + 1 < n; i++) {
    out.push_back(low_uop{UISA_SRLI, tb[i], data, 0, static_cast<uint32_t>(8 * (n - 1 - i))});
  }
  for(int i = 0; i < n; i++) {
    piece(mis_byte_op(u.op, false), (i + 1 < n) ? tb[i] : data, i);
  }
  if(o.writes_nzvc) {
    /* st.N.f: MOVE's flags, by a flags-only guest mov after the pieces */
    out.push_back(low_uop{static_cast<uint16_t>(n == 2 ? UISA_MOV_16Z : UISA_MOV_32), 0, 0, u.rd, 0});
  }
  if(o.wb != 0) {
    out.push_back(low_uop{UISA_ADDI, u.rs1, u.rs1, 0, static_cast<uint32_t>(upd)});
  }
}
/* the split flow is longer than an ICQ instruction more often than not, and
 * the point-of-no-return rule wants every access before the first guest
 * write (P1, P4).  A uop that writes guest state (a flags-only op such as
 * MOVE's flag setting, an (An)+ / -(An) update) ahead of the last access is
 * moved to just after it when nothing it passes reads what it writes, writes
 * what it reads or writes, and it is no access itself; the moved uops keep
 * their order.  The flow computes the same thing (the accesses' addresses
 * and data never depended on it), and a fault on a piece then finds the
 * guest state untouched, as q800sim's restore does */
static inline uint16_t mis_nf_op(uint16_t op) { return nf_op(op); }
static inline void mis_sink(lowered &L, bool pla) {
  using namespace uisa;
  /* fresh temporaries for the .nf twins and the renames below */
  static const uint8_t pool[5] = {59, 60, 61, 62, 63};
  int next = 0;
  auto flags_dep = [](const low_uop &a, const low_uop &b) {
    /* a and b conflict on nzvc / x / u (either writes one the other uses) */
    const opinfo &x = OPS[a.op], &y = OPS[b.op];
    const bool n = (x.writes_nzvc and (y.reads_nzvc or y.writes_nzvc)) or (y.writes_nzvc and x.reads_nzvc);
    const bool xx = (x.writes_x and (y.reads_x or y.writes_x)) or (y.writes_x and x.reads_x);
    const bool uu = (x.writes_u and (y.reads_u or y.writes_u)) or (y.writes_u and x.reads_u);
    return n or xx or uu;
  };
  auto is_acc = [](const low_uop &u) { return OPS[u.op].is_load or OPS[u.op].is_store; };
  auto is_temp = [](int r) { return r >= 1 and r < uisa_model::G_D; };
  /* rename the register uop j writes (r, a temporary) to F from j on: every
   * later read of r up to and including the next write's own reads */
  auto rename_dst = [&](size_t j, uint8_t F) {
    const uint8_t r = L.u[j].rd;
    L.u[j].rd = F;
    for(size_t k = j + 1; k < L.u.size(); k++) {
      low_uop &v = L.u[k];
      const opinfo &ov = OPS[v.op];
      if(ov.reads_rs1 and v.rs1 == r) v.rs1 = F;
      if(ov.reads_rs2 and v.rs2 == r) v.rs2 = F;
      if(ov.wb != 0 and v.rs2 == r) v.rs2 = F;
      if(ov.reads_rd and v.rd == r) {
	v.rd = F;   /* (a merge form: it reads and writes rd) */
	continue;
      }
      if(low_writes(v, r)) {
	break;
      }
    }
  };
  int la = -1;
  for(size_t i = 0; i < L.u.size(); i++) {
    if(is_acc(L.u[i])) la = static_cast<int>(i);
  }
  for(int i = la - 1; i >= 0; i--) {
    const opinfo &o = OPS[L.u[static_cast<size_t>(i)].op];
    if(is_acc(L.u[static_cast<size_t>(i)]) or not low_guest_write(L.u[static_cast<size_t>(i)]) or
       o.cti != CTI_NONE or o.serialize) {
      continue;
    }
    bool sunk = false;
    for(int tries = 0; tries < 4 and not sunk; tries++) {
      const low_uop m = L.u[static_cast<size_t>(i)];
      int block = -1, war = -1;
      for(int j = i + 1; j <= la and block < 0; j++) {
	const low_uop &v = L.u[static_cast<size_t>(j)];
	for(int r = 1; r < 64 and block < 0; r++) {
	  const bool mw = low_writes(m, r), mr = low_reads(m, r), vw = low_writes(v, r), vr = low_reads(v, r);
	  if((mw and (vr or vw)) or (mr and vw)) {
	    block = j;
	    /* only m reading a temporary v overwrites: v can write another */
	    war = (pla and mr and vw and not mw and is_temp(r) and not OPS[v.op].reads_rd and OPS[v.op].wb == 0 and
		   v.rd == r) ? r : -1;
	  }
	}
	if(block < 0 and flags_dep(m, v)) {
	  block = j;
	}
      }
      if(block < 0) {
	L.u.erase(L.u.begin() + i);
	L.u.insert(L.u.begin() + la, m);   /* (la now indexes the uop after the last access) */
	--la;
	sunk = true;
      }
      else if(war >= 0 and next < 5) {
	rename_dst(static_cast<size_t>(block), pool[next++]);
      }
      else {
	break;
      }
    }
    if(sunk) {
      continue;
    }
    const low_uop m = L.u[static_cast<size_t>(i)];
    /* a flag-setting op whose result the accesses need (a read-modify-
     * write's data: ADD.L Dn,(An)): its .nf twin computes the value into a
     * fresh temporary for them, and the op itself moves past the last
     * access, where it writes its register and the flags.  Only when nothing
     * it passes writes its sources or its register, or uses the flags, and
     * it is not a merge form (those read rd: the twin could not write
     * another register) */
    const int t = m.rd;
    if((o.writes_nzvc or o.writes_x) and o.writes_rd and not o.reads_rd and t != 0 and t <= uisa_model::G_SR and
       next < 5 and mis_nf_op(m.op) != 0) {
      bool dok = true;
      for(int j = i + 1; j <= la and dok; j++) {
	const low_uop &v = L.u[static_cast<size_t>(j)];
	for(int r = 1; r < 64 and dok; r++) {
	  dok = not(low_writes(v, r) and (low_reads(m, r) or r == t));
	}
	dok = dok and not flags_dep(m, v);
      }
      if(dok) {
	const uint8_t T = pool[next++];
	low_uop tw = m;
	tw.op = mis_nf_op(m.op);
	tw.rd = T;
	for(int j = i + 1; j <= la; j++) {
	  low_uop &v = L.u[static_cast<size_t>(j)];
	  const opinfo &ov = OPS[v.op];
	  if(ov.reads_rs1 and v.rs1 == t) v.rs1 = T;
	  if(ov.reads_rs2 and v.rs2 == t) v.rs2 = T;
	  if(ov.reads_rd and v.rd == t) v.rd = T;
	  if(ov.wb != 0 and v.rs2 == t) v.rs2 = T;
	}
	L.u[static_cast<size_t>(i)] = tw;
	L.u.insert(L.u.begin() + la + 1, m);
	if(o.tied) {
	  /* (a tied form -- rd is rs1 -- takes its source in T first) */
	  L.u[static_cast<size_t>(i)].rs1 = T;
	  L.u.insert(L.u.begin() + i, low_uop{UISA_ADD, T, m.rs1, 0, 0});
	  ++la;
	}
	continue;
      }
    }
    /* a guest register written ahead of an access that reads it (UNLK's
     * a7, an address computed into An): in a PLA flow, renamed to a free x
     * register from there on and copied back at the end (rename_from) */
    if(pla and o.writes_rd and not(o.writes_nzvc or o.writes_x) and o.wb == 0 and m.rd >= uisa_model::G_D and
       m.rd < uisa_model::G_PC) {
      (void)rename_from(L, static_cast<size_t>(i), m.rd);
    }
  }
}
/* split L's accesses (above) and cut it again; "" or why it cannot run
 * (a misaligned locked access, or a split flow the point-of-no-return rule
 * cannot cut) */
static inline std::string split_mis(lowered &L, int *n_pieces = nullptr, bool pla = true) {
  using namespace uisa;
  std::vector<low_uop> out;
  for(const low_uop &u : L.u) {
    if(mis_locked(u.op)) {
      return "a misaligned locked access (CAS / CAS2: the core does not split one)";
    }
    if(mis_splittable(u.op) and not u.bwb) {
      const size_t k = out.size();
      mis_split_one(u, out);
      if(n_pieces) {
	for(size_t j = k; j < out.size(); j++) *n_pieces += out[j].mis ? 1 : 0;
      }
    }
    else {
      out.push_back(u);
    }
  }
  L.u.swap(out);
  mis_sink(L, pla);
  L.n_core = 0;
  for(const low_uop &u : L.u) {
    L.n_core += core_uops(u.op);
  }
  chunk_flow(L);
  if(not L.chunk_why.empty()) {
    return "a misaligned access whose split flow " + L.chunk_why;
  }
  return "";
}

static inline bool is_flow_temp(int r) { return r >= 27 and r <= 31; }

static inline bool is_guest_cf(uint16_t op) {
  const uisa::opinfo &o = uisa::OPS[op];
  return o.cti == uisa::CTI_GBRANCH or o.cti == uisa::CTI_GJUMP or op == uisa::UISA_GPUSHR or
    op == uisa::UISA_GPCADDI;
}

/* ---- indexed addressing (UISA_PSEUDO_IDX, slice S3) ----
 *
 * A flow's "idx rd, rs1" uop is rd = rs1 + the index of the extension word at
 * its ioff (uisa_model::Machine::step: brief format Xn.W / .L * 1 / 2 / 4 / 8,
 * d8 separately -- the consumer's IK_D8 immediate for an An base, the
 * gpcaddi's IK_PC8 for a PC base; full format: Machine::full_ea).  The
 * decoder reads the word (and a full-format word's bd / od) and expands the
 * idx into core ops.  Xn is d0-d7 / a0-a7 (x32-x47); s the scale's shift:
 *
 * brief, An base (rs1 a register):
 *   .L       add rd, rs1, Xn  /  shSadd rd, rs1, Xn          (1)
 *   .W       sext16 rd, Xn ; add / shSadd rd, rs1, rd        (2)
 * brief, PC base: rs1 is a temp a gpcaddi of the flow set to the constant
 * C = pc + b (b = the word's offset + d8), so the idx folds C in; the gpcaddi
 * goes when nothing else reads its temp (as the gjr fold):
 *   .L       [slli rd, Xn, s ;] addi rd, (rd | Xn), C        (1 / 2)
 *   .W       sext16 rd, Xn ; [slli rd, rd, s ;] addi rd, rd, C   (2 / 3)
 * full format (68020+; bd, od sign-extended constants; BS / IS suppress the
 * base / the index; a suppressed or PC base is the constant C, 0 for BS):
 *   no memory indirection: as brief, with bd added (into C, or an
 *            addi rd, rd, bd after a register base); IS: addi rd, rs1, bd
 *            or addi rd, x0, C + bd
 *   pre-indexed  ([bd, base, Xn], od): rd = base + Xn as above, then
 *            ld.32.gd rd, bd(rd) (bd in the load's displacement) and
 *            addi rd, rd, od when od != 0; IS: ld.32.gd rd, bd(rs1)
 *            (or C + bd(x0))
 *   post-indexed ([bd, base], Xn, od): ld.32.gd rd, bd(rs1) (or
 *            C + bd(x0)), then rd += Xn * scale (add / shSadd, a .W index
 *            through sext16 into a free temp, below), then the od addi; an
 *            Xn that is rd itself (LEA ([bd,PC],An..),An) is copied to the
 *            free temp before the load
 * The memory-indirect load is a guest data access (Machine::full_ea: data
 * space): the flow then has a load in the middle, so it must not follow a
 * store of the flow (core.sv FLOW ORDER; checked for every flow here).
 *
 * Temps: the expansion writes only the idx's own rd (it is the flow's: the
 * expansion writes it a uop or two early, before anything reads it), except
 * a post-indexed .W index (or one that is rd), which needs a second register: the lowest of the
 * flow temps x27-x30 that no uop of the flow names (x31 is the front end's
 * in a pushing flow: gpushr), else out of scope.  The register-base forms
 * need rd != rs1 (true of every flow: rd is x30 / x31, rs1 an An) and rd not
 * a register a later idx of the flow names as its index; scope() rejects
 * anything else. */
struct idx_word {
  bool full = false;
  uint16_t w = 0;
  uint32_t bd = 0, od = 0;   /* full format: base and outer displacement */
};

/* a representative brief word for counting without the extension words
 * (scope() with no idx): Xn.W * 4, the longest brief expansion */
static const uint16_t IDX_REP_WORD = 0x0400;

/* the shortest index words (Xn.L * 1, brief), for a candidate list that is
 * rechecked with the real words: a flow is a candidate if it fits with these */
static inline const idx_word *idx_min() {
  static idx_word w[4];
  for(idx_word &x : w) {
    x.w = 0x0800;
  }
  return w;
}

/* the extension words of the flow's idx uops, in order, read by m (its mem
 * and gpc_insn set; the length decoder's scan_full is done here, so m.imm()
 * and m.full_extra are right afterwards).  false: a reserved full-format
 * word or bytes not available (m.fail) */
static inline bool read_idx(uisa_model::Machine &m, const uisa_model::Flow &f, std::vector<idx_word> &out) {
  using namespace uisa_model;
  out.clear();
  for(int k = 0; k < f.len; k++) {
    if(f.uops[k].op == UISA_PSEUDO_IDX) {
      m.scan_full(f.uops[k].ioff);
    }
  }
  for(int k = 0; k < f.len and m.fail == R_MATCH; k++) {
    if(f.uops[k].op != UISA_PSEUDO_IDX) {
      continue;
    }
    idx_word I;
    const int off = m.adj(f.uops[k].ioff);
    I.w = static_cast<uint16_t>(m.ext16(off));
    I.full = m.is_full(f.uops[k].ioff);
    if(I.full) {
      int p = off + 2;
      switch((I.w >> 4) & 3) {
      case 2: I.bd = static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(m.ext16(p)))); p += 2; break;
      case 3: I.bd = m.ext32(p); p += 4; break;
      default: break;
      }
      if((I.w & 7) != 0) {
	switch(I.w & 3) {
	case 2: I.od = static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(m.ext16(p)))); break;
	case 3: I.od = m.ext32(p); break;
	default: break;
	}
      }
    }
    out.push_back(I);
  }
  return m.fail == R_MATCH;
}

/* registers a flow uop reads / writes (idx: rs1 and its index register, which
 * the caller passes; rd) */
static inline bool fu_reads(const uisa_model::uisa_fuop &u, int r, int idx_x = -1) {
  if(u.op == uisa_model::UISA_PSEUDO_IDX) {
    return u.rs1 == r or idx_x == r;
  }
  const uisa::opinfo &o = uisa::OPS[u.op];
  return (o.reads_rs1 and u.rs1 == r) or (o.reads_rs2 and u.rs2 == r) or (o.reads_rd and u.rd == r) or
    (o.wb != 0 and u.rs2 == r);
}
static inline bool fu_writes(const uisa_model::uisa_fuop &u, int r) {
  if(u.op == uisa_model::UISA_PSEUDO_IDX) {
    return u.rd == r;
  }
  return uisa::OPS[u.op].writes_rd and u.rd == r and r != 0;
}
static inline int idx_xreg(uint16_t w) {
  return uisa_model::G_D + ((w & 0x8000) ? 8 : 0) + ((w >> 12) & 7);
}

/* idx uop k of flow f, word I, appended to L's uops; "" or why it is out.
 * konst: rs1 holds the constant C (a gpcaddi's pc + b), so the base is C */
static inline std::string lower_idx(struct lowered &L, const uisa_model::uisa_fuop *f, int len, int k,
				    const idx_word &I, bool konst, uint32_t C, bool pushes,
				    const std::vector<int> &ix) {
  using namespace uisa;
  const uisa_model::uisa_fuop &u = f[k];
  const uint8_t rd = u.rd, rs1 = u.rs1;
  const uint8_t X = static_cast<uint8_t>(idx_xreg(I.w));
  const bool lng = (I.w & 0x800) != 0;
  const int sh = (I.w >> 9) & 3;
  static const uint16_t shadd[2][4] = {{UISA_ADD_W, UISA_SH1ADD_W, UISA_SH2ADD_W, UISA_SH3ADD_W},
				       {UISA_ADD, UISA_SH1ADD, UISA_SH2ADD, UISA_SH3ADD}};
  const uint16_t sa = shadd[lng][sh];
  auto emit = [&](uint16_t op, uint8_t d, uint8_t a, uint8_t bb, uint32_t im) {
    L.u.push_back(low_uop{op, d, a, bb, im});
  };
  /* rd is written early: nothing of the flow may read it between ... (it is
   * the idx's own destination, so no uop reads it before the idx; and a later
   * idx must not name it as its index) */
  for(int i = k + 1; i < len; i++) {
    if(ix[static_cast<size_t>(i)] == rd) {
      return "an idx destination that a later idx indexes by";
    }
  }
  bool full = I.full;
  bool bs = full and (I.w & 0x80);
  bool is = full and (I.w & 0x40);
  int iis = full ? (I.w & 7) : 0;
  if(bs or not konst) {
    C = 0;
  }
  konst |= bs;
  if(not konst and rd == rs1) {
    return "an idx with rd == rs1 on a register base";
  }
  /* rd = (a constant | a register base) + Xn * scale + cadd: one shNadd (its
   * .w form extends a .W index), and an addi when there is a constant */
  const size_t u0 = L.u.size();
  auto base_plus_x = [&](uint32_t cadd) {
    emit(sa, rd, konst ? 0 : rs1, X, 0);
    if(konst or cadd != 0) {
      emit(UISA_ADDI, rd, rd, 0, C + cadd);
    }
  };
  /* fold_idx's record, of the words the core rows index loads by
   * (gen_cf.cc xk 4 / 5) */
  auto note = [&](uint8_t b, uint32_t bd) {
    for(size_t i = u0; i < L.u.size(); i++) {
      L.u[i].xid = static_cast<int8_t>(L.xs.size());
    }
    L.xs.push_back(low_idx{rd, b, X, static_cast<uint8_t>(8 | (lng ? 4 : 0) | sh), bd});
  };
  if(not full) {
    base_plus_x(0);
    note(konst ? 0 : rs1, C);
    return "";
  }
  if(iis == 0) {
    /* no memory indirection: base + bd + index */
    if(is) {
      emit(UISA_ADDI, rd, konst ? 0 : rs1, 0, konst ? C + I.bd : I.bd);
    }
    else {
      base_plus_x(I.bd);
      note(konst ? 0 : rs1, C + I.bd);
    }
    return "";
  }
  if(iis < 4) {
    /* pre-indexed: [base + bd + index] + od */
    if(is) {
      emit(UISA_LD_32_GD, rd, konst ? 0 : rs1, 0, konst ? C + I.bd : I.bd);
    }
    else {
      base_plus_x(0);
      emit(UISA_LD_32_GD, rd, rd, 0, I.bd);
    }
  }
  else {
    /* post-indexed: [base + bd] + index + od.  The load writes rd first, so
     * an index that is rd itself (LEA ([bd,PC],An...),An: rd is the An) is
     * copied to a free temp before it */
    int t = -1;
    if(X == rd) {
      for(int r = 27; r <= 30 and t < 0; r++) {
	bool used = (r == rd);
	for(int i = 0; i < len and not used; i++) {
	  used = (f[i].rd == r or f[i].rs1 == r or f[i].rs2 == r);
	}
	if(not used) {
	  t = r;
	}
      }
      (void)pushes;   /* x31 is never a candidate: the front end's in a pushing flow */
      if(t < 0) {
	return "no free temp for a post-indexed index";
      }
    }
    if(X == rd) {
      emit(UISA_ADDI, static_cast<uint8_t>(t), X, 0, 0);
    }
    emit(UISA_LD_32_GD, rd, konst ? 0 : rs1, 0, konst ? C + I.bd : I.bd);
    emit(sa, rd, rd, (X == rd) ? static_cast<uint8_t>(t) : X, 0);
  }
  if(I.od != 0) {
    emit(UISA_ADDI, rd, rd, 0, I.od);
  }
  return "";
}

/* the field uops of a flow with resolved immediates (imm[k]: uop k's b),
 * lowered at pc.  G_XREG / G_XREG2 must already be substituted.  idx: the
 * extension words of its idx uops in order (nullptr: IDX_REP_WORD for each) */
static inline lowered lower(const uisa_model::uisa_fuop *f, const uint32_t *imm, int len, uint32_t pc,
			    const idx_word *idx = nullptr) {
  using namespace uisa;
  lowered L;
  bool pushes = false;
  for(int k = 0; k < len; k++) {
    pushes |= (f[k].op == UISA_GPUSHR);
  }
  /* each idx uop's word */
  std::vector<idx_word> iw(static_cast<size_t>(len));
  std::vector<int> ix(static_cast<size_t>(len), -1);   /* its index register */
  {
    int j = 0;
    for(int k = 0; k < len; k++) {
      if(f[k].op == uisa_model::UISA_PSEUDO_IDX) {
	idx_word I;
	if(idx) {
	  I = idx[j];
	}
	else {
	  I.w = IDX_REP_WORD;
	}
	++j;
	iw[static_cast<size_t>(k)] = I;
	ix[static_cast<size_t>(k)] = idx_xreg(I.w);
      }
    }
  }
  /* registers a gpcaddi of this flow set (that uop's index), and registers an
   * ld from a7 loaded */
  int konst[64];
  bool from_sp[64];
  for(int r = 0; r < 64; r++) {
    konst[r] = -1;
    from_sp[r] = false;
  }
  std::vector<int> fold_src(static_cast<size_t>(len), -1);   /* gjr / idx k through gpcaddi fold_src[k] */
  for(int k = 0; k < len; k++) {
    const uisa_model::uisa_fuop &u = f[k];
    if(pushes and (u.rd == FE_TMP or u.rs1 == FE_TMP or u.rs2 == FE_TMP)) {
      L.why = "the front end's temp x31 in a pushing flow";
      return L;
    }
    if(u.op == uisa_model::UISA_PSEUDO_IDX) {
      if(konst[u.rs1] >= 0) {
	fold_src[static_cast<size_t>(k)] = konst[u.rs1];
      }
      konst[u.rd] = -1;
      from_sp[u.rd] = false;
      continue;
    }
    const opinfo &o = OPS[u.op];
    const bool br = (o.cti == CTI_GBRANCH or o.cti == CTI_GJUMP or o.cti != CTI_NONE);
    if(br and k != len - 1) {
      L.why = std::string("a branch that is not the flow's last uop (") + o.mnem + ")";
      return L;
    }
    if(u.op == UISA_GJR and konst[u.rs1] >= 0) {
      fold_src[static_cast<size_t>(k)] = konst[u.rs1];
    }
    if(u.op == UISA_GPCADDI) {
      konst[u.rd] = k;
      from_sp[u.rd] = false;
    }
    else if(o.writes_rd and u.rd != 0) {
      konst[u.rd] = -1;
      from_sp[u.rd] = o.is_load and not o.is_store and u.rs1 == uisa_model::G_A + 7;
    }
  }
  /* a folded gpcaddi of a temp nothing else reads is dropped */
  std::vector<bool> drop(static_cast<size_t>(len), false);
  for(int k = 0; k < len; k++) {
    const int j = fold_src[static_cast<size_t>(k)];
    if(j < 0 or not is_flow_temp(f[j].rd)) {
      continue;
    }
    const int t = f[j].rd;
    bool read = false;
    for(int i = j + 1; i < len and not read; i++) {
      if(i == k) {
	/* the folding uop's own read of t is the fold */
	if(fu_writes(f[i], t)) {
	  break;
	}
	continue;
      }
      if(fu_reads(f[i], t, ix[static_cast<size_t>(i)])) {
	read = true;
      }
      if(fu_writes(f[i], t)) {
	break;
      }
    }
    drop[static_cast<size_t>(j)] = not read;
  }
  for(int k = 0; k < len; k++) {
    if(drop[static_cast<size_t>(k)]) {
      continue;
    }
    const uisa_model::uisa_fuop &u = f[k];
    const uint32_t b = imm[k];
    if(u.op == uisa_model::UISA_PSEUDO_IDX) {
      const std::string why = lower_idx(L, f, len, k, iw[static_cast<size_t>(k)], fold_src[static_cast<size_t>(k)] >= 0,
					fold_src[static_cast<size_t>(k)] >= 0 ? pc + imm[fold_src[static_cast<size_t>(k)]] : 0,
					pushes, ix);
      if(not why.empty()) {
	L.why = why;
	return L;
      }
      continue;
    }
    switch(u.op) {
    case UISA_GPCADDI:
      L.u.push_back(low_uop{UISA_ADDI, u.rd, 0, 0, pc + b});
      break;
    case UISA_GPUSHR:
      if(u.rd != u.rs1) {
	L.why = "gpushr with rd != rs1";
	return L;
      }
      /* one core uop: the store's data is the immediate, the return address,
       * its address and the base's update rs1 - 4 (uisa_uop.sv st_const) */
      L.u.push_back(low_uop{UISA_GPUSHR, u.rs1, u.rs1, 0, pc + b});
      break;
    case UISA_GBCC_T:
      L.u.push_back(low_uop{UISA_JAL, 0, 0, 0, b});
      L.cls = BC_UNCOND;
      L.direct = true;
      break;
    case UISA_GBZ:
    case UISA_GBNZ:
      L.u.push_back(low_uop{static_cast<uint16_t>(u.op == UISA_GBNZ ? UISA_B_NE : UISA_B_EQ), 0, u.rs1, 0, b});
      L.cls = BC_COND;
      L.direct = true;
      break;
    case UISA_GB_U:
      L.u.push_back(low_uop{UISA_B_U, 0, 0, 0, b});
      L.cls = BC_COND;
      L.direct = true;
      break;
    case UISA_GJR:
      if(fold_src[static_cast<size_t>(k)] >= 0) {
	/* the gpcaddi's pc + b1, plus b: pc-relative b1 + b */
	L.u.push_back(low_uop{UISA_JAL, 0, 0, 0, imm[fold_src[static_cast<size_t>(k)]] + b});
	L.cls = BC_UNCOND;
	L.direct = true;
      }
      else if(u.rs1 == 0) {
	/* through x0 (JMP / JSR abs.W / abs.L): the absolute b, pc-relative */
	L.u.push_back(low_uop{UISA_JAL, 0, 0, 0, b - pc});
	L.cls = BC_UNCOND;
	L.direct = true;
      }
      else {
	L.u.push_back(low_uop{UISA_GJR, 0, u.rs1, 0, b});
	L.cls = from_sp[u.rs1] ? BC_RET : BC_IND;
	L.direct = false;
      }
      break;
    default:
      if(u.op >= UISA_GBCC_T and u.op <= UISA_GBCC_LE) {
	L.u.push_back(low_uop{static_cast<uint16_t>(UISA_BCC_T + (u.op - UISA_GBCC_T)), 0, 0, 0, b});
	L.cls = BC_COND;
	L.direct = true;
      }
      else if(u.op >= UISA_GDB_T and u.op <= UISA_GDB_LE) {
	L.u.push_back(low_uop{u.op, u.rd, 0, 0, b});
	L.cls = BC_COND;
	L.direct = true;
      }
      else if(OPS[u.op].cti != CTI_NONE) {
	L.why = std::string("a uisa control transfer in a flow (") + OPS[u.op].mnem + ")";
	return L;
      }
      else {
	L.u.push_back(low_uop{u.op, u.rd, u.rs1, u.rs2, b});
      }
      break;
    }
  }
  if(pushes) {
    if(L.cls != BC_UNCOND and L.cls != BC_IND) {
      L.why = "a push without a jump";
      return L;
    }
    L.cls = BC_CALL;
  }
  bool stored = false;
  for(const low_uop &u : L.u) {
    L.n_core += core_uops(u.op);
    if(OPS[u.op].is_load and not OPS[u.op].is_store and stored) {
      L.why = "a load after a store in one flow (core.sv FLOW ORDER)";
      return L;
    }
    stored |= OPS[u.op].is_store;
  }
  chunk_flow(L);
  return L;
}

/* ---- MOVEM (slice S5) ----
 *
 * The 68040's MOVEM (M68000 PRM section 4, MOVEM, p. 4-128, and q800sim
 * ops.cc movem(), which agree; so does uisa model/uisa_machine.cc
 * run_movem):
 *   - registers to memory: control modes and -(An); memory to registers:
 *     control modes and (An)+.  Other modes are illegal (an exception: S6).
 *   - the mask's bit i is D0..D7, A0..A7 (i = 0..15), transferred in that
 *     order at ascending addresses; for -(An) bit i is A7..A0, D7..D0, stored
 *     at An - size, An - 2 size, ... in that order, and An ends at the last.
 *   - .W to registers sign-extends into all 32 bits (data and address).
 *   - -(An) with An in the list stores An's initial value minus the size
 *     (68020 and later; the 68000 / 010 store the initial value).
 *   - (An)+ with An in the list: the memory value is read and ignored, An
 *     gets the incremented address.
 *   - a control-mode base (or index) register in the list is loaded with
 *     the memory value; the addresses are those of its initial value.
 *   - an empty mask transfers nothing (the EA, and a memory-indirect
 *     pointer, are still evaluated); An is unchanged.
 * The front end lowers it as the sequencer of flows.yaml: an address setup,
 * one load / store per mask bit (ld.32.gd / ld.16s.gd, st.32.gd / st.16.gd,
 * each one core uop at a constant displacement from the base), and the An
 * update; then chunk_flow cuts it into ICQ instructions.  Registers:
 *   x30     the EA of an indexed mode (lower_idx's rd; a post-indexed .W
 *           index takes x27, its free temp)
 *   x29     -(An) with An in the list: An - size, the value it stores
 *   x1-x16  loaded values held for the point-of-no-return rule (x registers
 *           are dead outside a routine: uisa millicode rule 3)
 * Memory to registers, n registers loaded, R of them "readers" (the base An
 * of (An) / d16(An) / (d8,An,Xn), and the index Xn of an indexed mode: the
 * address computation reads them), u = 1 for (An)+'s update:
 *   n + R + u <= FLOW_MAX: the loads go straight to their registers in one
 *       last chunk (behind the setup, which may be a chunk of its own), a
 *       reader's through a temp moved after the last load;
 *   else: every load to a temp, then the moves, the readers' last, then the
 *       update: no load after the first chunk with a move (P1), and the
 *       readers are written in the last chunk (P2).
 * Registers to memory: the stores, then -(An)'s update; earlier chunks
 * store (P3: no loads, unless the flow is one chunk). */
static inline uint32_t sext16_(uint32_t v) { return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int16_t>(v))); }
static inline uint32_t sext8_(uint32_t v) { return static_cast<uint32_t>(static_cast<int32_t>(static_cast<int8_t>(v))); }

/* MOVEM's words: the mask (at +2) and the first EA words (e16 / e32 at +4) */
struct seq_words {
  uint16_t op = 0, mask = 0xffff;
  uint32_t pc = 0, e16 = 0, e32 = 0;
};
static inline bool movem_legal(uint16_t op) {
  const int mode = (op >> 3) & 7, reg = op & 7;
  const bool ctl = (mode == 2 or mode == 5 or mode == 6 or (mode == 7 and reg <= 1));
  if(op & 0x400) {
    return ctl or mode == 3 or (mode == 7 and (reg == 2 or reg == 3));
  }
  return ctl or mode == 4;
}
static inline bool movem_indexed(uint16_t op) {
  const int mode = (op >> 3) & 7, reg = op & 7;
  return mode == 6 or (mode == 7 and reg == 3);
}
/* the synthetic idx uop of an indexed MOVEM (its EA word at +4), for
 * read_idx and lower_idx */
static inline uisa_model::uisa_fuop movem_idx_uop(uint16_t op) {
  const int mode = (op >> 3) & 7;
  return uisa_model::uisa_fuop{uisa_model::UISA_PSEUDO_IDX, 30,
			       static_cast<uint8_t>(mode == 6 ? uisa_model::G_A + (op & 7) : 30), 0, 0, 4, 0};
}

static inline lowered lower_movem(const seq_words &sw, const idx_word *idx = nullptr) {
  using namespace uisa;
  lowered L;
  const uint16_t op = sw.op;
  if(not movem_legal(op)) {
    L.why = "MOVEM with an illegal addressing mode (an exception: S6)";
    return L;
  }
  const bool to_regs = (op & 0x400) != 0;
  const uint32_t size = (op & 0x40) ? 4 : 2;
  const int mode = (op >> 3) & 7, reg = op & 7;
  const uint8_t An = static_cast<uint8_t>(uisa_model::G_A + reg);
  auto emit = [&](uint16_t o, uint8_t d, uint8_t a, uint8_t b, uint32_t im) {
    L.u.push_back(low_uop{o, d, a, b, im});
  };
  /* the address: base register B plus the constant D */
  uint8_t B = An;
  uint32_t D = 0;
  int readers[2] = {-1, -1};   /* registers the address computation reads */
  if(movem_indexed(op)) {
    idx_word I;
    if(idx) {
      I = idx[0];
    }
    else {
      I.w = IDX_REP_WORD;
    }
    const uisa_model::uisa_fuop f = movem_idx_uop(op);
    const std::vector<int> ix = {idx_xreg(I.w)};
    const bool pcb = (mode == 7);
    /* a PC base is the extension word's address (+ d8 for brief) */
    const uint32_t C = sw.pc + 4 + ((pcb and not I.full) ? sext8_(I.w) : 0);
    const std::string why = lower_idx(L, &f, 1, 0, I, pcb, C, false, ix);
    if(not why.empty()) {
      L.why = why;
      return L;
    }
    B = 30;
    D = (not pcb and not I.full) ? sext8_(I.w) : 0;
    if(not pcb and not(I.full and (I.w & 0x80))) {
      readers[0] = An;
    }
    if(not(I.full and (I.w & 0x40))) {
      readers[1] = idx_xreg(I.w);
    }
  }
  else if(mode == 7) {
    B = 0;
    switch(reg) {
    case 0: D = sext16_(sw.e16); break;
    case 1: D = sw.e32; break;
    default: D = sw.pc + 4 + sext16_(sw.e16); break;   /* d16(PC): the extension word's address */
    }
  }
  else {
    D = (mode == 5) ? sext16_(sw.e16) : 0;
    readers[0] = An;
  }
  /* the registers in transfer order */
  std::vector<int> regs;
  for(int i = 0; i < 16; i++) {
    if(sw.mask & (1u << i)) {
      regs.push_back(uisa_model::G_D + ((mode == 4) ? 15 - i : i));
    }
  }
  const size_t n = regs.size();
  if(not to_regs) {
    const uint16_t st = (size == 4) ? UISA_ST_32_GD : UISA_ST_16_GD;
    bool self = false;
    for(int r : regs) {
      self |= (mode == 4 and r == An);
    }
    if(self) {
      emit(UISA_ADDI, 29, An, 0, 0u - size);
    }
    for(size_t k = 0; k < n; k++) {
      const uint32_t a = (mode == 4) ? 0u - static_cast<uint32_t>(k + 1) * size : D + static_cast<uint32_t>(k) * size;
      const uint8_t data = (mode == 4 and regs[k] == An) ? 29 : static_cast<uint8_t>(regs[k]);
      emit(st, data, B, 0, a);
    }
    if(mode == 4 and n > 0) {
      emit(UISA_ADDI, An, An, 0, 0u - static_cast<uint32_t>(n) * size);
    }
  }
  else {
    const uint16_t ld = (size == 4) ? UISA_LD_32_GD : UISA_LD_16S_GD;
    const int upd = (mode == 3 and n > 0) ? 1 : 0;
    auto is_reader = [&](int r) { return r == readers[0] or r == readers[1]; };
    /* (An)+'s An in the list: loaded (the access happens) and ignored */
    auto ignored = [&](int r) { return mode == 3 and r == An; };
    size_t R = 0;
    for(int r : regs) {
      R += (is_reader(r) and not ignored(r)) ? 1 : 0;
    }
    std::vector<std::pair<uint8_t, uint8_t>> moves;   /* (guest register, temp) */
    if(n + R + static_cast<size_t>(upd) <= static_cast<size_t>(FE68K_FLOW_MAX)) {
      for(size_t k = 0; k < n; k++) {
	const int r = regs[k];
	const uint8_t t = static_cast<uint8_t>(1 + k);
	const bool via = is_reader(r) or ignored(r);
	emit(ld, via ? t : static_cast<uint8_t>(r), B, 0, D + static_cast<uint32_t>(k) * size);
	if(via and not ignored(r)) {
	  moves.emplace_back(static_cast<uint8_t>(r), t);
	}
      }
    }
    else {
      std::vector<std::pair<uint8_t, uint8_t>> rd_moves;
      for(size_t k = 0; k < n; k++) {
	const int r = regs[k];
	const uint8_t t = static_cast<uint8_t>(1 + k);
	emit(ld, t, B, 0, D + static_cast<uint32_t>(k) * size);
	if(ignored(r)) {
	  continue;
	}
	(is_reader(r) ? rd_moves : moves).emplace_back(static_cast<uint8_t>(r), t);
      }
      moves.insert(moves.end(), rd_moves.begin(), rd_moves.end());
    }
    for(const auto &mv : moves) {
      emit(UISA_ADD, mv.first, mv.second, 0, 0);
    }
    if(upd) {
      emit(UISA_ADDI, An, An, 0, static_cast<uint32_t>(n) * size);
    }
  }
  if(L.u.empty()) {
    emit(UISA_ADDI, 0, 0, 0, 0);   /* an empty mask on a plain EA: a nop carries the instruction */
  }
  bool stored = false;
  for(const low_uop &u : L.u) {
    L.n_core += core_uops(u.op);
    if(OPS[u.op].is_load and not OPS[u.op].is_store and stored) {
      L.why = "a load after a store in one flow (core.sv FLOW ORDER)";
      return L;
    }
    stored |= OPS[u.op].is_store;
  }
  chunk_flow(L);
  return L;
}

/* MOVEM's words at pc through m (its mem and gpc_insn set): the mask, the EA
 * words, and an indexed mode's index word (read_idx: the length decoder's
 * scan_full, so m.full_extra is right afterwards).  false: not readable */
static inline bool movem_words(uisa_model::Machine &m, uint16_t op, uint32_t pc, const uisa_model::Flow &f,
			       seq_words &sw, std::vector<idx_word> &iw) {
  using namespace uisa_model;
  sw.op = op;
  sw.pc = pc;
  iw.clear();
  if(movem_indexed(op)) {
    const uisa_fuop u = movem_idx_uop(op);
    Flow fs = f;
    fs.uops = &u;
    fs.len = 1;
    if(not read_idx(m, fs, iw)) {
      return false;
    }
  }
  sw.mask = static_cast<uint16_t>(m.ext16(2));
  /* only the words the instruction has (a read past it would wait for, or
   * depend on, bytes that are not its own) */
  const int mode = (op >> 3) & 7, reg = op & 7;
  sw.e16 = (mode == 5 or (mode == 7 and (reg == 0 or reg == 2))) ? m.ext16(4) : 0;
  sw.e32 = (mode == 7 and reg == 1) ? m.ext32(4) : 0;
  return m.fail == R_MATCH;
}

/* the scope check; "" when in scope.  f is the flow for opword op at pc
 * (select_flow with sr), f_user the flow select_flow picks with SR = 0.  cf:
 * guest control flow and guest-pc arithmetic are in (S2), else out (S1).
 * idx: the flow's index extension words (read_idx; nullptr: the
 * representative IDX_REP_WORD for each, for counting).  n_core: the lowered
 * flow's core uops; cls: its branch class */
/* the flow the front end runs for an opword: select_flow's in supervisor
 * state (f) and in user state (f_user) when they agree.  The front end has
 * no SR (it is the back end's gsr), so where the selection depends on it
 * (MOVE to / from SR, MOVEC, MOVES: a PLA flow in supervisor state, the
 * privilege-checking millicode routine in user state) it runs the millicode
 * routine, which reads gsr itself and is right in both states (S4) */
static inline bool sr_dependent(const uisa_model::Flow &f, const uisa_model::Flow &f_user) {
  return f_user.kind != f.kind or f_user.uops != f.uops or f_user.len != f.len or f_user.xreg != f.xreg or
    f_user.xreg2 != f.xreg2 or f_user.fop != f.fop or f_user.mc_entry != f.mc_entry;
}
/* CAS: CAS.B / .W / .L's PLA flow (one cas.N uop, flows.yaml cas) runs as the
 * millicode `cas` routine instead: the core has cas.32 only, and a flow with a
 * cas must be allocated whole and serialized, which the front end's lanes do
 * not carry.  The routine's locked sequence (ldl / stu / unlock: plain
 * accesses and a NOP in the core) is q800sim's read, compare and write; CAS
 * is rare, so its routine costs nothing that matters.  Its length is the
 * flow's (the same EA words). */
static inline bool cas_pla(const uisa_model::Flow &f) {
  if(f.kind != uisa_model::K_PLA) return false;
  for(int k = 0; k < f.len; k++) {
    const uint16_t op = f.uops[k].op;
    if(op != uisa_model::UISA_PSEUDO_IDX and uisa::OPS[op].is_load and uisa::OPS[op].is_store and not is_mov16(op))
      return true;
  }
  return false;
}
static inline uisa_model::Flow eff_flow(const uisa_model::Flow &f, const uisa_model::Flow &f_user) {
  if(cas_pla(f)) {
    uisa_model::Flow m = f;
    m.kind = uisa_model::K_MILLICODE;
    m.uops = nullptr;
    m.len = 0;
    m.mc_entry = static_cast<int32_t>(MC_SYM_cas);
    return m;
  }
  return (sr_dependent(f, f_user) and f_user.kind == uisa_model::K_MILLICODE) ? f_user : f;
}
/* the core uops of a millicode instruction's entry sequence (fe68k.cc) */
static const int MC_ENTRY_UOPS = 5;
/* S6: the core uops of an exception entry the front end raises at decode
 * (x1 = vector, x2 = x3 = gpc = the instruction's pc: fe68k.cc) */
static const int EXC_ENTRY_UOPS = 4;

/* S6: the exception the front end raises at decode for opword op (the uisa
 * `exception` entry's "decode-time condition"), or 0.  f: its flow (eff_flow)
 *   - a flow that is one gfault k: vector k.  These are the tables' ILLEGAL,
 *     LINE-A and LINE-F flows, and ILLEGAL covers every encoding the uisa
 *     decoder rejects (undefined, or an addressing mode outside the
 *     operation's category, MOVEM's included).  The cases below predate
 *     those flows and match nothing in current tables;
 *   - an opword the flow tables call illegal (K_ILLEGAL): the illegal
 *     instruction (4), format 0, the stacked pc the instruction's;
 *   - a line-F opword with no millicode routine whose coprocessor id is not
 *     the FPU's (1), the cache / MMU ops' (2) or MOVE16's (3): the line-F
 *     emulator trap (11), format 0, as the 68040 (q800sim: lineF).  The FPU's
 *     own opwords stay out: the core has no FPU and q800sim implements the
 *     whole FPU natively, where a 68040 traps its unimplemented operations
 *     to the FPSP (vector 11, a format 4 frame the exception routine does
 *     not build);
 *   - MOVEM with an illegal addressing mode (4).
 * Line A (10), ILLEGAL (0x4afc), TRAP, TRAPV, TRAPcc and the privilege
 * violations are millicode's (gfault / gfaultr: fe68k.cc lowers them). */
static inline int decode_exc_vector(int op, const uisa_model::Flow &f) {
  using namespace uisa_model;
  if(op < 0) {
    return 0;
  }
  const uint16_t w = static_cast<uint16_t>(op);
  if(f.kind == K_PLA and f.len == 1 and f.uops[0].op == uisa::UISA_GFAULT and f.uops[0].ik == 0) {
    return static_cast<int>(f.uops[0].imm);
  }
  if(f.kind == K_ILLEGAL) {
    return 4;
  }
  if(f.kind == K_MILLICODE and f.mc_entry < 0 and (w >> 12) == 0xf) {
    const int cpid = (w >> 9) & 7;
    return (cpid == 1 or cpid == 2 or cpid == 3) ? 0 : 11;
  }
  if(f.kind == K_SEQUENCER and not movem_legal(w)) {
    return 4;
  }
  return 0;
}

/* S5 additions (trailing, defaulted): sw, a MOVEM's words (scope_at reads
 * them; a sequencer flow without them is out); s5 = false keeps the S4 scope
 * (no MOVEM, no flow over FLOW_MAX: m68k_gen --s4, the S4 programs byte for
 * byte); chunks: the ICQ instructions the flow is delivered as */
/* S6 additions (trailing, defaulted): s6 = false keeps the S5 scope (no
 * decode-time exception, no routine that always takes one: m68k_gen --s5,
 * the S5 programs byte for byte); op: the opword (-1: unknown, no
 * decode-time exception); exc_vec: the vector of a decode-time exception
 * (decode_exc_vector), or 0 */
/* MA: scope() as for the re-run of a misaligned access (the generator's
 * --misalign, for an instruction the reference made a misaligned access in):
 * the flow split into byte pieces must be deliverable (split_mis) */
static inline bool &scope_mis() {
  static bool b = false;
  return b;
}
static inline std::string scope(const uisa_model::Flow &f0, const uisa_model::Flow &f_user, bool cf,
				int *n_core = nullptr, int *cls = nullptr, const idx_word *idx = nullptr,
				const seq_words *sw = nullptr, bool s5 = true, int *chunks = nullptr, bool s6 = true,
				int op = -1, int *exc_vec = nullptr) {
  using namespace uisa_model;
  static const char *const kinds[K_NUM] = {"illegal", "PLA", "sequencer (MOVEM: S5)", "millicode", "unmapped"};
  const Flow &f = eff_flow(f0, f_user);
  if(chunks) {
    *chunks = 1;
  }
  if(exc_vec) {
    *exc_vec = 0;
  }
  if(s6) {
    const int v = decode_exc_vector(op, f);
    if(v != 0) {
      if(exc_vec) {
	*exc_vec = v;
      }
      if(n_core) {
	*n_core = EXC_ENTRY_UOPS;
      }
      if(cls) {
	*cls = BC_NONE;
      }
      return "";
    }
  }
  if(f.kind == K_SEQUENCER and s5) {
    /* MOVEM (S5): lower_movem on its words */
    if(sw == nullptr) {
      return "MOVEM without its words";
    }
    lowered L = lower_movem(*sw, idx);
    if(not L.why.empty()) {
      return L.why;
    }
    if(scope_mis() and L.chunk_why.empty()) {
      const std::string mw = split_mis(L);
      if(not mw.empty()) {
	return mw;
      }
    }
    if(cls) {
      *cls = BC_NONE;
    }
    if(n_core) {
      *n_core = L.n_core;
    }
    if(chunks) {
      *chunks = static_cast<int>(L.ends.size());
    }
    return L.chunk_why;
  }
  if(f.kind == K_MILLICODE) {
    /* millicode (S4): the routine's static scope (fe68k_mc.hh) */
    const mc_scope_t &m = mc_scope(f.mc_entry);
    if(not m.why.empty()) {
      return "millicode: " + m.why;
    }
    /* (S6: a routine that always raises an exception -- TRAP, ILLEGAL,
     * line A -- is in: its gfault enters the exception routine) */
    if(not m.exits and not s6) {
      return "millicode: always an exception (S6)";
    }
    if(n_core) {
      *n_core = MC_ENTRY_UOPS;
    }
    if(cls) {
      *cls = BC_NONE;
    }
    return "";
  }
  if(f.kind != K_PLA) {
    return std::string("flow kind ") + kinds[f.kind];
  }
  if(sr_dependent(f, f_user)) {
    return "SR-dependent flow selection";
  }
  std::vector<uisa_fuop> us;
  for(int k = 0; k < f.len; k++) {
    uisa_fuop u = f.uops[k];
    if(u.op != UISA_PSEUDO_IDX) {
      const uisa::opinfo &o = uisa::OPS[u.op];
      if(not cf and is_guest_cf(u.op)) {
	return std::string("guest control flow (") + o.mnem + ": S2)";
      }
      if(o.is_load and o.is_store and not is_mov16(u.op)) {
	return std::string("cas (") + o.mnem + ")";
      }
      const int regs[3] = {u.rd, u.rs1, u.rs2};
      for(int r : regs) {
	if(r == G_PC or r == G_SR) {
	  return std::string("gpc / gsr operand (") + o.mnem + ")";
	}
      }
    }
    if(u.rd == G_XREG) u.rd = static_cast<uint8_t>(f.xreg);
    if(u.rs1 == G_XREG) u.rs1 = static_cast<uint8_t>(f.xreg);
    if(u.rs2 == G_XREG) u.rs2 = static_cast<uint8_t>(f.xreg);
    if(u.rd == G_XREG2) u.rd = static_cast<uint8_t>(f.xreg2);
    if(u.rs1 == G_XREG2) u.rs1 = static_cast<uint8_t>(f.xreg2);
    if(u.rs2 == G_XREG2) u.rs2 = static_cast<uint8_t>(f.xreg2);
    if(f.fop and u.op == uisa::UISA_FADD_R) {   /* (an FPU flow's op) */
      u.op = f.fop;
      u.rs1 = (uisa::OPS[u.op].fpregs & 4) ? u.rs1 : u.rs2;
    }
    us.push_back(u);
  }
  std::vector<uint32_t> zero(us.size(), 0);
  lowered L = lower(us.data(), zero.data(), static_cast<int>(us.size()), 0, idx);
  if(not L.why.empty()) {
    return L.why;
  }
  if(scope_mis() and L.chunk_why.empty()) {
    const std::string mw = split_mis(L);
    if(not mw.empty()) {
      return mw;
    }
  }
  if(cls) {
    *cls = L.cls;
  }
  if(n_core) {
    *n_core = L.n_core;
  }
  if(chunks) {
    *chunks = static_cast<int>(L.ends.size());
  }
  if(not s5 and L.n_core > FE68K_FLOW_MAX) {
    return "flow of " + std::to_string(L.n_core) + " core uops > FLOW_MAX " + std::to_string(FE68K_FLOW_MAX);
  }
  /* S5: a long flow is delivered in chunks under the point-of-no-return rule */
  return L.chunk_why;
}

/* scope() on the instruction at pc in mem (its index extension words read
 * there); ilen: its length with any full-format extension words */
static inline std::string scope_at(const uisa_model::Flow &f, const uisa_model::Flow &f_user, bool cf,
				   uisa_model::Mem &mem, uint32_t pc, int *n_core = nullptr, int *cls = nullptr,
				   int *ilen = nullptr, bool s5 = true, int *chunks = nullptr, bool s6 = true,
				   int *exc_vec = nullptr) {
  uisa_model::Machine m;
  m.mem = &mem;
  m.gpc_insn = pc;
  std::vector<idx_word> iw;
  seq_words sw;
  uint32_t opw = 0;
  const int op = mem.ifetch(pc, 2, opw) ? static_cast<int>(opw & 0xffff) : -1;
  if(exc_vec) {
    *exc_vec = 0;
  }
  if(s6 and decode_exc_vector(op, eff_flow(f, f_user)) != 0) {
    /* a decode-time exception: no extension word matters */
    if(ilen) {
      *ilen = 2;
    }
    return scope(f, f_user, cf, n_core, cls, nullptr, nullptr, s5, chunks, s6, op, exc_vec);
  }
  const bool seq = s5 and eff_flow(f, f_user).kind == uisa_model::K_SEQUENCER;
  if(seq) {
    if(op < 0 or not movem_words(m, static_cast<uint16_t>(op), pc, f, sw, iw)) {
      return "MOVEM extension words: " + std::string(uisa_model::R_NAMES[m.fail]) + " " + m.why;
    }
  }
  else if(not read_idx(m, eff_flow(f, f_user), iw)) {
    return "index extension word: " + std::string(uisa_model::R_NAMES[m.fail]) + " " + m.why;
  }
  if(ilen) {
    *ilen = f.ilen + m.full_extra;
  }
  return scope(f, f_user, cf, n_core, cls, iw.data(), seq ? &sw : nullptr, s5, chunks, s6, op, exc_vec);
}

/* S1's scope (the straight-line generator mode) */
static inline std::string s1_scope(const uisa_model::Flow &f, const uisa_model::Flow &f_user, int *n_core = nullptr,
				   const idx_word *idx = nullptr, bool s5 = true, bool s6 = true, int op = -1) {
  return scope(f, f_user, false, n_core, nullptr, idx, nullptr, s5, nullptr, s6, op);
}

}  // namespace fe68k

#endif
