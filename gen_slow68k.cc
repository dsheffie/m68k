/* gen_slow68k: N5 (docs/FE68K.md "Milestone 4") -- the 68k flows the C++
 * model lowers itself (K_PLA flows that are not PLA records: indexed
 * addressing, pc-relative operands, reshaped and long flows), as templates
 * over the PLA rows' field uops.
 *
 * Analysis mode (now): for every opword whose flow is K_PLA, and for each
 * index-word shape it can take, lower it (fe68k_scope.hh lower) on two
 * random draws of its extension words and pc, and describe each lowered uop
 * by where its fields come from -- an input uop's register field, an index
 * word's register, a constant; an input immediate and / or the pc plus a
 * constant -- then count the distinct templates.  A template is what an RTL
 * lowering ROM would hold for that shape. */
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <random>
#include <set>
#include <string>
#include <vector>
#include "uisa.h"
#include "uisa_machine.h"
#include "fe68k_scope.hh"

using namespace uisa_model;
using namespace fe68k;

struct bmem : Mem {
  uint32_t pc = 0;
  uint8_t b[32] = {0};
  bool ifetch(uint32_t addr, int n, uint32_t &v) override {
    v = 0;
    for(int i = 0; i < n; i++) {
      const uint32_t off = addr + static_cast<uint32_t>(i) - pc;
      v = (v << 8) | ((off < 32) ? b[off] : 0);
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

/* fe68k.cc pla_uops */
static int pla_uops(const Flow &f, Machine &mach, std::vector<uisa_fuop> &us, std::vector<uint32_t> &imms) {
  us.clear();
  imms.clear();
  for(int k = 0; k < f.len; k++) {
    uisa_fuop u = f.uops[k];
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

/* one lowering: the inputs and the result */
struct sample {
  bool ok = false;
  std::string why;
  uint32_t pc = 0;
  Flow f{};
  std::vector<uisa_fuop> us;
  std::vector<uint32_t> imms;
  std::vector<idx_word> iw;
  lowered L;
  int ilen = 0;
};

/* shape: -1 no index words; else bit 0 = long index, bit 1 = full format
 * (full: bits 4.. its BS / IS / I/IS and BD / OD sizes) */
static sample run(uint16_t op, int shape, std::mt19937 &rng) {
  sample s;
  bmem m;
  s.pc = 0x10000 + 2 * (rng() & 0xffff);
  m.pc = s.pc;
  m.b[0] = static_cast<uint8_t>(op >> 8);
  m.b[1] = static_cast<uint8_t>(op);
  for(int i = 2; i < 32; i++) {
    m.b[i] = static_cast<uint8_t>(rng());
  }
  Flow f = eff_flow(select_flow(op, 0x2700, s.pc, m), select_flow(op, 0x0000, s.pc, m));
  if(f.kind != K_PLA) {
    s.why = "not pla";
    return s;
  }
  /* the index words: brief or full at their offsets (in order: an earlier
   * full word moves the later ones, Machine::adj) */
  for(int pass = 0; pass < 2; pass++) {
    Machine mach;
    mach.mem = &m;
    mach.gpc_insn = s.pc;
    mach.fail = R_MATCH;
    for(int k = 0; k < f.len; k++) {
      if(f.uops[k].op == UISA_PSEUDO_IDX) {
	mach.scan_full(f.uops[k].ioff);
      }
    }
    for(int k = 0; k < f.len; k++) {
      if(f.uops[k].op != UISA_PSEUDO_IDX) {
	continue;
      }
      if(shape < 0) {
	s.why = "has an index word";
	return s;
      }
      const int off = mach.adj(f.uops[k].ioff);
      uint16_t w = static_cast<uint16_t>(rng()) & 0xfeff;   /* brief: bit 8 clear */
      w = static_cast<uint16_t>((w & ~0x0800) | ((shape & 1) ? 0x0800 : 0));
      if(shape & 2) {
	/* full: bit 8 set, bit 3 clear; BS / IS / I/IS and BD size from the shape */
	const int bs = (shape >> 4) & 1, is = (shape >> 5) & 1, iis = (shape >> 6) & 7, bds = (shape >> 9) & 3;
	w = static_cast<uint16_t>((w & 0xfe00) | 0x0100 | (bs << 7) | (is << 6) | ((bds == 0 ? 1 : bds) << 4) | iis);
      }
      if(off + 1 < 32) {
	m.b[off] = static_cast<uint8_t>(w >> 8);
	m.b[off + 1] = static_cast<uint8_t>(w);
      }
    }
    if(pass == 0 and shape < 0) {
      break;
    }
  }
  if(shape < 0) {
    for(int k = 0; k < f.len; k++) {
      if(f.uops[k].op == UISA_PSEUDO_IDX) {
	s.why = "has an index word";
	return s;
      }
    }
  }
  else {
    bool any = false;
    for(int k = 0; k < f.len; k++) {
      any |= (f.uops[k].op == UISA_PSEUDO_IDX);
    }
    if(not any) {
      s.why = "no index word";
      return s;
    }
  }
  Machine mach;
  mach.mem = &m;
  mach.gpc_insn = s.pc;
  mach.fail = R_MATCH;
  if(not read_idx(mach, f, s.iw)) {
    s.why = "read_idx";
    return s;
  }
  if(pla_uops(f, mach, s.us, s.imms) >= 0) {
    s.why = "imm";
    return s;
  }
  s.f = f;
  s.ilen = f.ilen + mach.full_extra;
  s.L = lower(s.us.data(), s.imms.data(), f.len, s.pc, s.iw.data());
  if(not s.L.why.empty()) {
    s.why = "lower: " + s.L.why;
    return s;
  }
  if(not s.L.chunk_why.empty()) {
    s.why = "chunk: " + s.L.chunk_why;
    return s;
  }
  s.ok = true;
  return s;
}

/* a PLA record already (fe68k.cc pla_shape with pla_cov 0 / 1) */
static bool is_record(const sample &s) {
  if(s.L.ends.size() != 1 or s.ilen > 10 or s.L.u.size() != s.us.size()) {
    return false;
  }
  for(const uisa_fuop &u : s.us) {
    if(u.op == UISA_PSEUDO_IDX) {
      return false;
    }
  }
  size_t cl = 0;
  for(size_t k = 0; k < s.us.size(); k++) {
    const low_uop &l = s.L.u[k];
    if(l.rd != s.us[k].rd or l.rs1 != s.us[k].rs1 or l.rs2 != s.us[k].rs2 or l.imm != s.imms[k]) {
      return false;
    }
    cl += (l.op >= uisa::UISA_ST_8_PRE_H and l.op <= uisa::UISA_ST_32_POST_GA) ? 2 : 1;
  }
  return cl <= 4;
}

/* where a lowered register field comes from, given two samples */
static std::string reg_src(const sample &a, const sample &b, uint8_t va, uint8_t vb) {
  for(size_t k = 0; k < a.us.size(); k++) {
    const uint8_t fa[3] = {a.us[k].rd, a.us[k].rs1, a.us[k].rs2}, fb[3] = {b.us[k].rd, b.us[k].rs1, b.us[k].rs2};
    for(int j = 0; j < 3; j++) {
      if(fa[j] == va and fb[j] == vb and va >= 32) {
	return "u" + std::to_string(k) + "rd12"[j] + std::string("");
      }
    }
  }
  for(size_t j = 0; j < a.iw.size(); j++) {
    if(idx_xreg(a.iw[j].w) == va and idx_xreg(b.iw[j].w) == vb) {
      return "x" + std::to_string(j);
    }
  }
  if(va == vb) {
    return std::to_string(va);
  }
  return "?";
}

/* where a lowered immediate comes from: c + imm_k (or - imm_k) + pc */
static std::string imm_src(const sample &a, const sample &b, uint32_t va, uint32_t vb) {
  const uint32_t dv = vb - va, dpc = b.pc - a.pc;
  for(int usepc = 0; usepc < 2; usepc++) {
    if(dv == (usepc ? dpc : 0u)) {
      const uint32_t c = va - (usepc ? a.pc : 0u);
      return std::string(usepc ? "pc+" : "") + "c";
      (void)c;
    }
  }
  for(size_t k = 0; k < a.imms.size(); k++) {
    for(int sg = -1; sg <= 1; sg += 2) {
      for(int usepc = 0; usepc < 2; usepc++) {
	const uint32_t di = b.imms[k] - a.imms[k];
	if(dv == static_cast<uint32_t>(sg) * di + (usepc ? dpc : 0u) and di != 0) {
	  return std::string(sg < 0 ? "-" : "") + "i" + std::to_string(k) + (usepc ? "+pc" : "") + "+c";
	}
      }
    }
  }
  for(size_t j = 0; j < a.iw.size(); j++) {
    const uint32_t dbd = b.iw[j].bd - a.iw[j].bd, dod = b.iw[j].od - a.iw[j].od;
    for(int usepc = 0; usepc < 2; usepc++) {
      if(dbd != 0 and dv == dbd + (usepc ? dpc : 0u)) return "bd" + std::to_string(j) + (usepc ? "+pc" : "") + "+c";
      if(dod != 0 and dv == dod + (usepc ? dpc : 0u)) return "od" + std::to_string(j) + (usepc ? "+pc" : "") + "+c";
      if(dbd != 0 and dod != 0 and dv == dbd + dod + (usepc ? dpc : 0u)) return "bod" + std::to_string(j) + "+c";
    }
  }
  return "?";
}

static std::string signature(const sample &a, const sample &b, bool &stable) {
  stable = a.L.u.size() == b.L.u.size() and a.L.ends == b.L.ends;
  std::string s;
  for(size_t i = 0; stable and i < a.L.u.size(); i++) {
    const low_uop &x = a.L.u[i], &y = b.L.u[i];
    if(x.op != y.op or x.bwb != y.bwb or x.binc != y.binc) {
      stable = false;
      break;
    }
    s += std::string(uisa::OPS[x.op].mnem) + "(" + reg_src(a, b, x.rd, y.rd) + "," + reg_src(a, b, x.rs1, y.rs1) + "," +
	 reg_src(a, b, x.rs2, y.rs2) + "," + imm_src(a, b, x.imm, y.imm) + (x.bwb ? ",bwb" : "") + ")";
    bool e = false;
    for(size_t c : a.L.ends) {
      e |= (c == i);
    }
    s += e ? ";" : " ";
  }
  return s;
}

int main(int argc, char **argv) {
  (void)argc;
  (void)argv;
  std::mt19937 rng(1);
  std::map<std::string, int> sigs;
  std::map<std::string, int> whys;
  int n_rec = 0, n_slow = 0, n_unstable = 0, n_q = 0;
  std::vector<int> shapes = {-1, 0, 1};
  for(int fl = 0; fl < 2; fl++) {
    for(int bs = 0; bs < 2; bs++) {
      for(int is = 0; is < 2; is++) {
	for(int iis = 0; iis < 8; iis++) {
	  if(iis == 4 or (is and iis > 4)) continue;
	  shapes.push_back(2 | fl | (bs << 4) | (is << 5) | (iis << 6) | (2 << 9));
	}
      }
    }
  }
  for(int op = 0; op < 65536; op++) {
    if(op == 0x4e72) continue;
    for(int shape : shapes) {
      sample a = run(static_cast<uint16_t>(op), shape, rng);
      if(not a.ok) {
	if(a.why != "not pla" and a.why != "has an index word" and a.why != "no index word") {
	  ++whys[a.why.substr(0, 60)];
	}
	continue;
      }
      if(shape < 0 and is_record(a)) {
	++n_rec;
	continue;
      }
      sample b = run(static_cast<uint16_t>(op), shape, rng);
      if(not b.ok) {
	continue;
      }
      bool stable = false;
      const std::string s = signature(a, b, stable);
      if(not stable) {
	++n_unstable;
	continue;
      }
      n_q += (s.find('?') != std::string::npos) ? 1 : 0;
      ++n_slow;
      ++sigs[s];
    }
  }
  printf("opword shapes: %d PLA records, %d lowered (%zu distinct templates), %d unstable, %d with an unexplained field\n",
	 n_rec, n_slow, sigs.size(), n_unstable, n_q);
  size_t rows = 0;
  for(const auto &kv : sigs) {
    rows += static_cast<size_t>(std::count(kv.first.begin(), kv.first.end(), ')'));
  }
  printf("template rows: %zu\n", rows);
  std::vector<std::pair<int, std::string>> top;
  for(const auto &kv : sigs) top.push_back({kv.second, kv.first});
  std::sort(top.rbegin(), top.rend());
  for(size_t i = 0; i < top.size() and i < 15; i++) printf("%6d %s\n", top[i].first, top[i].second.c_str());
  printf("not lowered:\n");
  for(const auto &kv : whys) printf("%6d %s\n", kv.second, kv.first.c_str());
  int qshown = 0;
  for(const auto &kv : sigs) if(kv.first.find('?') != std::string::npos and qshown++ < 8) printf("? %s\n", kv.first.c_str());
  return 0;
}
