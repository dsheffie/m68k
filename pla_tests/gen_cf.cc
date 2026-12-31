// gen_cf: the core-row ROM (pla68k_cf.vh) from the field-row PLA
// (gen_pla68k.py's pla68k_rows.hex and pla68k_fmap.hex).  Every field row of
// every template runs through uisa_uop (cf_probe.sv) for every opword of the
// template's class, with random extension words, pcs and predictions, both
// predicted and not.  Each core uop must be one template (cf_strip) plus the
// instruction's parts: register fields that are the substituted rd / rs1 /
// rs2, immediate fields that are the resolved immediate, the pc and
// prediction, and at most a BTB false hit's serialization -- anything else
// that varies is an error, and the row cannot be core-form.
//
// Writes pla68k_crows.hex (Verilator's uop_t), pla68k_crows_syn.hex
// (synthesis's: without raw_insn, clear_id and fetch_cycle) and pla68k_map.hex
// (the map with each template's base in the core-row ROM).  Templates are
// laid end to end, longest first, reusing an existing run of rows or the
// ROM's tail where they match.
//
// make pla-gen (after gen_pla68k.py), in the directory with the hex files.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <algorithm>
#include <map>
#include <set>
#include <memory>
#include <random>
#include <string>
#include <vector>
#include "Vcf_probe.h"
#include "verilated.h"
#include "../uisa.h"

static const int ROW_W = 61;
static const int ROW_A = 12;    // an opword's template base (pla_map_t)
static const int CROW_A = 13;   // T3: the core-row ROM (fe_seq.vh PLA_CROW_A): XSEL templates above 4096
static const size_t CLEN_MAX = 4;  // fe68k.cc ENTRY_CORE_MAX
static const int NREG = 6;   // srcA srcB srcC srcD dst bdst
static const char *REG_N[NREG] = {"srcA", "srcB", "srcC", "srcD", "dst", "bdst"};
static const char *IMM_N[3] = {"imm", "jmp_imm", "binc"};
static const uint64_t OP_ADD = 1, OP_SEXT16 = 31;   // uisa_pkg.sv UISA_ADD, UISA_SEXT16

// T3 (FE68K.md "T"): an XSEL opword's key {cls, ea} (gen_xpla68k.py xce,
// pla68k_cf.vh pla_xkey), or -1
static int xce(int op) {
  int cls;
  if ((op >> 11) == 0x1d && ((op >> 6) & 3) == 3) {
    cls = (op >> 8) & 7;
  } else if ((op & 0xffc0) == 0x4c00) {
    cls = 8;
  } else if ((op & 0xffc0) == 0x4c40) {
    cls = 9;
  } else {
    return -1;
  }
  const int m = (op >> 3) & 7, r = op & 7;
  const int ea = m < 7 ? m : r <= 4 ? 7 + r : -1;
  return ea < 0 ? -1 : (cls << 4) | ea;
}

static std::vector<uint64_t> read_hex(const char *path) {
  std::ifstream f(path);
  if (!f) {
    fprintf(stderr, "gen_cf: cannot read %s\n", path);
    exit(1);
  }
  std::vector<uint64_t> v;
  std::string l;
  while (std::getline(f, l)) {
    if (!l.empty() && l[0] != '/') v.push_back(std::stoull(l, nullptr, 16));
  }
  return v;
}

// a wide output as a bit string, MSB first
template <typename W>
static std::string bits_of(const W &w, int n) {
  std::string s(n, '0');
  for (int i = 0; i < n; i++) {
    if ((w[i / 32] >> (i % 32)) & 1) s[n - 1 - i] = '1';
  }
  return s;
}

static std::string bits_u(uint64_t v, int n) {
  std::string s(n, '0');
  for (int i = 0; i < n; i++) {
    if ((v >> i) & 1) s[n - 1 - i] = '1';
  }
  return s;
}

static std::string to_hex(const std::string &b) {
  std::string p = std::string((4 - b.size() % 4) % 4, '0') + b;
  std::string h;
  for (size_t i = 0; i < p.size(); i += 4) {
    int d = 0;
    for (int k = 0; k < 4; k++) d = (d << 1) | (p[i + k] - '0');
    h += "0123456789abcdef"[d];
  }
  return h;
}

struct sample {
  bool pred;
  int eoi0;
  uint64_t regs[2], imms[2];
  uint32_t ins[2][3];  // pc npc pred_target
  int br_pred[2], bpu[2];
  uint32_t pc, npc, ptgt;
  int bpu_in;
  int rd, rs1, rs2;
  uint32_t imm;
  std::string t[2], p[2];
};

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  const auto rows = read_hex("pla68k_rows.hex");
  const auto fmap = read_hex("pla68k_fmap.hex");
  if (fmap.size() != 65536) {
    fprintf(stderr, "gen_cf: pla68k_fmap.hex has %zu entries\n", fmap.size());
    return 1;
  }
  auto pr = std::make_unique<Vcf_probe>();
  pr->eval();
  const int uw = static_cast<int>(pr->ubits);
  // the simulation-only fields must be uop_t's low bits (the synthesis layout
  // is the Verilator one without them)
  const std::string mk = bits_of(pr->marker, uw);
  int sim_only = 0;
  while (sim_only < uw && mk[uw - 1 - sim_only] == '1') sim_only++;
  for (int i = sim_only; i < uw; i++) {
    if (mk[uw - 1 - i] != '0') {
      fprintf(stderr, "gen_cf: uop_t's simulation-only fields are not its low bits\n");
      return 1;
    }
  }
  // the templates: field base -> (len, clen, opwords)
  // (T3: and the XSEL templates, XB + their base in pla68k_xfrows.hex,
  // gen_xpla68k.py: probed with every opword of their keys)
  struct tmpl {
    int len = 0, clen = 0;
    std::vector<int> ops;
  };
  const int XB = 1 << 20;
  // T4 (FE68K.md "T"): an opword template's full-format variant, FB + its
  // base, for a .L index: the idx's second row (the .L nop) is addi rd, rd,
  // bd (pla68k_cf.vh xk 3), so it has its brief template's rows.  Laid out
  // at that one's core base + FOFF, so gdec68k finds it without another
  // table
  const int FB = 1 << 21;
  const int FOFF = 1 << ROW_A;
  const auto xrows = read_hex("pla68k_xfrows.hex");
  const auto xfmap = read_hex("pla68k_xfmap.hex");
  if (xfmap.size() != 2048) {
    fprintf(stderr, "gen_cf: pla68k_xfmap.hex has %zu entries\n", xfmap.size());
    return 1;
  }
  std::map<int, tmpl> tm;
  for (int op = 0; op < 65536; op++) {
    const uint64_t m = fmap[op];
    if ((m >> 23) != 1) continue;
    tmpl &t = tm[static_cast<int>(m & 0xfff)];
    t.len = static_cast<int>((m >> 16) & 7);
    t.clen = static_cast<int>((m >> 19) & 15);
    t.ops.push_back(op);
  }
  {
    std::vector<std::vector<int>> by_ce(256);
    for (int op = 0; op < 65536; op++) {
      if (xce(op) >= 0) by_ce[xce(op)].push_back(op);
    }
    for (int key = 0; key < 2048; key++) {
      const uint64_t m = xfmap[key];
      if ((m >> 23) != 1) continue;
      tmpl &t = tm[XB + static_cast<int>(m & 0xfff)];
      t.len = static_cast<int>((m >> 16) & 7);
      for (int op : by_ce[key >> 3]) t.ops.push_back(op);
    }
    for (auto &kv : tm) {
      if (kv.first < XB) continue;
      std::sort(kv.second.ops.begin(), kv.second.ops.end());
      kv.second.ops.erase(std::unique(kv.second.ops.begin(), kv.second.ops.end()), kv.second.ops.end());
    }
    // (T4: every opword template with one idx row gets a full variant; the
    // others are dropped below)
    std::vector<std::pair<int, tmpl>> fv;
    for (auto &kv : tm) {
      if (kv.first >= XB) continue;
      int nidx = 0;
      for (int k = 0; k < kv.second.len; k++) nidx += static_cast<int>((rows[kv.first + k] >> 60) & 1);
      if (nidx == 1) fv.push_back({FB + kv.first, kv.second});
    }
    for (auto &f : fv) tm[f.first] = f.second;
  }
  std::mt19937_64 rng(1);
  const int trials = (argc > 1 && argv[1][0] != '+') ? atoi(argv[1]) : 6;
  // extension words: the sign edges first, then random
  auto ext = [&](int k, int pd) -> uint64_t {
    static const uint64_t edge[4] = {0ull, ~0ull, 0x8000800080008000ull, 0x7fff7fff7fff7fffull};
    return (k < 2) ? edge[2 * k + pd] : rng();
  };
  auto run = [&](uint64_t row, int op, uint64_t w, bool pred, int keep, sample &s, int fmode = 0) {
    pr->row = row;
    pr->fmode = fmode;
    pr->op = op;
    pr->w = w;
    s.pc = static_cast<uint32_t>(rng()) & ~1u;
    s.npc = static_cast<uint32_t>(rng()) & ~1u;
    s.ptgt = static_cast<uint32_t>(rng()) & ~1u;
    s.bpu_in = static_cast<int>(rng() & 63);
    s.pred = pred;
    pr->pc = s.pc;
    pr->npc = s.npc;
    pr->ptgt = s.ptgt;
    pr->pred = pred;
    pr->bpu = s.bpu_in;
    pr->keep = keep;
    pr->eval();
    s.eoi0 = pr->eoi0;
    s.regs[0] = pr->regs0;
    s.regs[1] = pr->regs1;
    s.imms[0] = pr->imms0;
    s.imms[1] = pr->imms1;
    for (int k = 0; k < 3; k++) {
      s.ins[0][k] = pr->ins0[2 - k];
      s.ins[1][k] = pr->ins1[2 - k];
    }
    s.br_pred[0] = pr->br_pred0;
    s.br_pred[1] = pr->br_pred1;
    s.bpu[0] = pr->bpu0;
    s.bpu[1] = pr->bpu1;
    s.rd = pr->s_rd;
    s.rs1 = pr->s_rs1;
    s.rs2 = pr->s_rs2;
    s.imm = pr->s_imm;
    s.t[0] = bits_of(pr->t0, uw);
    s.t[1] = bits_of(pr->t1, uw);
    s.p[0] = bits_of(pr->p0, uw);
    s.p[1] = bits_of(pr->p1, uw);
  };
  const int lgprf = static_cast<int>(pr->lgprf);
  std::map<std::string, int> uniq;         // core row -> count
  std::map<int, std::vector<std::string>> seq;  // field base -> its core rows
  std::set<int> hasx;                            // T2: the templates with transformed rows
  std::map<int, std::vector<uint64_t>> ffr;      // field base -> its field rows
  int ntx = 0;
  int nidxld = 0;
  int nfold[3] = {}, nalias = 0;   // S7: folded updates by kind; templates' updates an opword's registers rule out
  int nroute[NREG + 3] = {}, npser = 0, nwb = 0;
  for (auto &kv : tm) {
    const int base = kv.first;
    const tmpl &t = kv.second;
    std::vector<std::string> crow;
    // T2 (FE68K.md "T"): the template's core rows do what lowering does
    // (fe68k.cc pla_low_shape, fe68k_scope.hh lower), so a flow whose
    // lowering is these is a PLA record:
    //  - an idx field row (bit 60) is two core rows, xk 1 and 2
    //    (pla68k_cf.vh): sext16 rd, rs1 (the fill puts Xn in srcA, or makes
    //    a .L index shNadd rd, rs1, Xn) and add rd, rs1, rd (the fill makes
    //    it shNadd by the scale, or a .L index's nop).  Probed as those field
    //    uops: the idx row's rd / rs1 functions and ioff, no immediate;
    //  - gpcaddi rd, b: addi rd, x0, b with ipc 1 (the fill adds the pc), or
    //    no row when a gjr folds it and nothing else reads its temp;
    //  - gpushr rs1, b (rd = rs1): one row, its immediate the data (ipc 1);
    //  - gjr through a gpcaddi's register (its own immediate 0): jal x0 with
    //    the gpcaddi's immediate; gjr x0, b: jal x0, b with ipc 2 (the fill
    //    subtracts the pc).
    // An ipc row is probed with its immediate an imm.L from the extension
    // words (so its routes are found whatever its own immediate is); the
    // core row keeps the real field row.
    struct frow {
      uint64_t row, probe;
      int xk, ipc;
      int fmode = 0;   // S7: 1 post, 2 pre (cf_probe.sv)
    };
    std::vector<frow> frs;
    auto fld = [](uint64_t r, int lo, int n) { return static_cast<int>((r >> lo) & ((1ull << n) - 1)); };
    auto op_of = [&](uint64_t r) { return ((r >> 60) & 1) ? -1 : fld(r, 50, 10); };
    auto rdk = [&](uint64_t r) { return fld(r, 30, 9); };
    auto rs1k = [&](uint64_t r) { return fld(r, 21, 9); };
    auto rs2k = [&](uint64_t r) { return fld(r, 12, 9); };
    auto creg = [](int c) { return static_cast<uint64_t>(c & 63); };   // a constant register's {sel 0, c}
    const uint64_t M_OP = 0x3ffull << 50, M_IMMS = (0xffull << 42) | (7ull << 39) | 0xfffull;
    const uint64_t M_RD = 0x1ffull << 30, M_RS1 = 0x1ffull << 21, M_RS2 = 0x1ffull << 12;
    auto with_op = [&](uint64_t r, uint64_t o) { return (r & ~M_OP) | (o << 50); };
    auto probe_of = [&](uint64_t r) { return (r & ~M_IMMS) | (7ull << 42) | (2ull << 39); };
    auto reads = [&](uint64_t r, int key) {
      const int o = op_of(r);
      if (o < 0) return rs1k(r) == key;
      const uisa::opinfo &oi = uisa::OPS[o];
      return (oi.reads_rs1 && rs1k(r) == key) || ((oi.reads_rs2 || oi.wb != 0) && rs2k(r) == key) ||
             (oi.reads_rd && rdk(r) == key);
    };
    auto writes = [&](uint64_t r, int key) {
      const int o = op_of(r);
      if (o < 0) return rdk(r) == key;
      return uisa::OPS[o].writes_rd && rdk(r) == key && key != 0;
    };
    const bool isf = base >= FB;
    const bool isx = base >= XB && !isf;
    const auto &R = isx ? xrows : rows;
    const int fb = isf ? base - FB : isx ? base - XB : base;
    std::vector<uint64_t> fr(R.begin() + fb, R.begin() + fb + t.len);
    std::vector<int> fold(t.len, -1);
    std::vector<bool> drop(t.len, false);
    {
      std::map<int, int> konst;
      for (int k = 0; k < t.len; k++) {
        const int o = op_of(fr[k]);
        if (o == uisa::UISA_GJR && konst.count(rs1k(fr[k]))) fold[k] = konst[rs1k(fr[k])];
        if (o == uisa::UISA_GPCADDI) {
          konst[rdk(fr[k])] = k;
        } else if ((o < 0 || uisa::OPS[o].writes_rd) && rdk(fr[k]) != 0) {
          konst.erase(rdk(fr[k]));
        }
      }
      for (int k = 0; k < t.len; k++) {
        const int j = fold[k];
        if (j < 0) continue;
        const int tk = rdk(fr[j]);
        if (!((tk >> 6) == 0 && (tk & 63) >= 27 && (tk & 63) <= 31)) continue;   // a flow temp
        bool rd_ = false;
        for (int i = j + 1; i < t.len && !rd_; i++) {
          if (i == k) {
            if (writes(fr[i], tk)) break;
            continue;
          }
          if (reads(fr[i], tk)) rd_ = true;
          if (writes(fr[i], tk)) break;
        }
        drop[j] = !rd_;
      }
    }
    bool xbad = false;   // (T3: an XSEL template the PLA cannot expand)
    for (int j = 0; j < t.len; j++) {
      const uint64_t r = fr[j];
      const int o = op_of(r);
      if (o < 0) {
        // (T3: an idx whose base is its own rd -- a PC base, idx t, t, Xn --
        // would lose the base to the .W sext16 row: low68k's constant fold;
        // T2a's pla_low_shape rejects a PC base for the opwords' records)
        if (isx && rdk(r) == rs1k(r)) xbad = true;
        // an indexed load (fold_idx, fe68k_scope.hh): the next row, a load at
        // the idx's temp, which nothing reads after it
        if (pr->fold_en && j + 1 < t.len && rdk(r) != rs1k(r)) {
          const uint64_t l = fr[j + 1];
          const int lo = op_of(l), tk = rdk(r);
          bool ok = lo >= 0 && uisa::OPS[lo].is_load && !uisa::OPS[lo].is_store && uisa::OPS[lo].writes_rd &&
                    !uisa::OPS[lo].reads_rd && !uisa::OPS[lo].reads_u && !uisa::OPS[lo].writes_u &&
                    !uisa::OPS[lo].lock_begin && !uisa::OPS[lo].is_probe && uisa::OPS[lo].wb == 0 &&
                    uisa::OPS[lo].cti == uisa::CTI_NONE && rs1k(l) == tk && (tk >> 6) == 0 && (tk & 63) >= 27 &&
                    (tk & 63) <= 31 && fld(l, 39, 3) == fld(r, 39, 3);
          for (int i = j + 2; i < t.len && ok && !writes(fr[j + 1], tk); i++) {
            if (reads(fr[i], tk)) ok = false;
            if (writes(fr[i], tk)) break;
          }
          if (ok) {
            const uint64_t m = (l & ~M_RS1 & ~M_RS2) | (r & M_RS1);
            frs.push_back({m, isf ? probe_of(m) : m, isf ? 5 : 4, 0});
            nidxld++;
            j++;
            continue;
          }
        }
        const uint64_t keep = (7ull << 39) | M_RD | M_RS1;   // ioff, rd, rs1
        const uint64_t a = (r & keep) | (static_cast<uint64_t>(OP_SEXT16) << 50);
        const uint64_t b = (r & keep) | (static_cast<uint64_t>(OP_ADD) << 50) | (static_cast<uint64_t>(rdk(r)) << 12);
        frs.push_back({a, a, 1, 0});
        if (isf) {
          // (T4: a .L index's nop row becomes addi rd, rd, bd: no immediate
          // of its own, the idx's ioff; probed with an imm.L)
          const uint64_t c = (r & ((7ull << 39) | M_RD)) | (static_cast<uint64_t>(rdk(r)) << 21) |
                             (static_cast<uint64_t>(uisa::UISA_ADDI) << 50);
          frs.push_back({c, probe_of(c), 3, 0});
        } else {
          frs.push_back({b, b, 2, 0});
        }
        continue;
      }
      if (o == uisa::UISA_GPCADDI) {
        if (drop[j]) continue;
        const uint64_t a = with_op(r & ~M_RS1 & ~M_RS2, uisa::UISA_ADDI);
        frs.push_back({a, probe_of(a), 0, 1});
        continue;
      }
      if (o == uisa::UISA_GPUSHR && rdk(r) == rs1k(r)) {
        frs.push_back({r, probe_of(r), 0, 1});
        continue;
      }
      if (o == uisa::UISA_GJR && fold[j] >= 0 && fld(r, 42, 8) == 0 && fld(r, 0, 12) == 0) {
        const uint64_t g = fr[fold[j]];
        const uint64_t a = with_op((r & ~M_IMMS & ~M_RD & ~M_RS1 & ~M_RS2) | (g & M_IMMS), uisa::UISA_JAL);
        frs.push_back({a, a, 0, 0});
        continue;
      }
      if (o == uisa::UISA_GJR && rs1k(r) == 0) {
        const uint64_t a = with_op(r & ~M_RD & ~M_RS1 & ~M_RS2, uisa::UISA_JAL);
        frs.push_back({a, probe_of(a), 0, 2});
        continue;
      }
      frs.push_back({r, r, 0, 0});
    }
    // S7 (FE68K.md): a plain access and its base's addi are one row, the
    // access with the addi's immediate -- fold_bwb's rule (fe68k_scope.hh),
    // but the addi may be anywhere after (post) or before (pre) the access
    // when no row between touches the base: an instruction commits whole.
    // For every opword of the template, by its own registers.
    // UNLK: addi b, s, k ; ld.32 rd, -k(b), b not s or rd: one row, the load
    // at 0(s) with b in rs2 (fold_other)
    for (int i = 0; pr->fold_en && i + 1 < static_cast<int>(frs.size()); i++) {
      const uint64_t a = frs[i].row, m = frs[i + 1].row;
      if (frs[i].xk || frs[i].ipc || frs[i + 1].xk || frs[i + 1].ipc || op_of(a) != uisa::UISA_ADDI ||
          op_of(m) != uisa::UISA_LD_32_GD || rdk(a) == rs1k(a) || rdk(a) != rs1k(m)) {
        continue;
      }
      bool ok = true;
      for (int op : t.ops) {
        sample s, q;
        run(a, op, 0, false, 0, s);
        run(m, op, 0, false, 0, q);
        ok &= s.rd >= 40 && s.rd <= 47 && s.rs1 != s.rd && s.rs1 != 0 && q.rd != s.rd && s.imm + q.imm == 0 &&
              (m & M_IMMS) != 0 && fld(a, 42, 8) == 0;
      }
      if (!ok) continue;
      const uint64_t r = (m & ~M_IMMS & ~M_RS1 & ~M_RS2) | (a & M_IMMS) | (a & M_RS1) | (static_cast<uint64_t>(rdk(a)) << 12);
      frs[i] = {r, r, 0, 0, 1};
      frs.erase(frs.begin() + i + 1);
      nfold[1]++;
    }
    for (int i = 0; pr->fold_en && i < static_cast<int>(frs.size()); i++) {
      auto plain = [&](const frow &f) { return f.xk == 0 && f.ipc == 0 && f.fmode == 0; };
      if (!plain(frs[i]) || op_of(frs[i].row) != uisa::UISA_ADDI || fld(frs[i].row, 42, 8) != 0 ||
          rdk(frs[i].row) != rs1k(frs[i].row)) {
        continue;
      }
      int at = -1, mode = 0;
      bool alias = false;
      for (int m = 0; m < static_cast<int>(frs.size()) && at < 0; m++) {
        if (m == i || !plain(frs[m])) continue;
        const uint64_t mr = frs[m].row;
        const uisa::opinfo &o = uisa::OPS[op_of(mr)];
        if (o.is_load == o.is_store || o.wb != 0 || o.reads_u || o.writes_u || o.lock_begin || o.lock_end ||
            o.is_probe || o.cti != uisa::CTI_NONE || rs1k(mr) != rs1k(frs[i].row) || (mr & M_IMMS) != 0) {
          continue;
        }
        bool ok = true;
        for (int op : t.ops) {
          sample s;
          run(frs[i].row, op, 0, false, 0, s);
          const int b = s.rs1;
          ok &= b >= 40 && b <= 47;   // (core.sv's RATs: a base update writes a0-a7)
          run(mr, op, 0, false, 0, s);
          if (o.is_load && s.rd == b) ok = false;
          if (m > i && o.reads_rs2 && s.rs2 == b) ok = false;   // (a pre store's data is the new base)
          for (int k = std::min(i, m) + 1; k < std::max(i, m); k++) {
            const int ko = op_of(frs[k].row);
            const uisa::opinfo &x = uisa::OPS[ko];
            if (frs[k].xk != 0) {
              ok = false;   // (an index word's register may be the base)
              continue;
            }
            run(frs[k].row, op, 0, false, 0, s);
            if (s.rd == b || s.rs1 == b || s.rs2 == b || x.cti != uisa::CTI_NONE || x.serialize) ok = false;
          }
        }
        if (ok) {
          at = m;
          mode = (m < i) ? 1 : 2;
        } else {
          alias = true;
        }
      }
      if (at < 0) {
        nalias += alias;
        continue;
      }
      frs[at].row |= frs[i].row & M_IMMS;
      frs[at].probe = frs[at].row;
      frs[at].fmode = mode;
      nfold[mode]++;
      frs.erase(frs.begin() + i);
      i--;
    }
    bool xf = static_cast<int>(frs.size()) != t.len;
    for (int j = 0; j < static_cast<int>(frs.size()) && !xf; j++) xf = frs[j].row != fr[j] || frs[j].xk || frs[j].ipc;
    for (int j = 0; j < static_cast<int>(frs.size()); j++) {
      const uint64_t row = frs[j].row, prow = frs[j].probe;
      const int xk = frs[j].xk, ipc = frs[j].ipc;
      std::vector<sample> ss;
      for (int op : t.ops) {
        for (int k = 0; k < trials; k++) {
          for (int pd = 0; pd < 2; pd++) {
            sample s;
            run(prow, op, ext(k, pd), pd != 0, 0, s, frs[j].fmode);
            ss.push_back(s);
          }
        }
      }
      const int parts = ss[0].eoi0 ? 1 : 2;
      for (auto &s : ss) {
        if ((s.eoi0 ? 1 : 2) != parts) {
          fprintf(stderr, "gen_cf: row %d: the core uop count varies\n", base + j);
          return 1;
        }
      }
      for (int p = 0; p < parts; p++) {
        int route[NREG] = {}, iroute[3] = {};
        int keep = 0;
        for (auto &s : ss) {
          if (s.ins[p][0] != s.pc || s.ins[p][1] != s.npc || s.ins[p][2] != (s.pred ? s.ptgt : s.npc) ||
              s.br_pred[p] != (s.pred ? 1 : 0) || s.bpu[p] != s.bpu_in) {
            fprintf(stderr, "gen_cf: row %d part %d: pc / prediction not the instruction's\n", base + j, p);
            return 1;
          }
        }
        for (int f = 0; f < NREG; f++) {
          const int sh = (NREG - 1 - f) * lgprf;
          auto val = [&](const sample &s) { return static_cast<int>((s.regs[p] >> sh) & ((1 << lgprf) - 1)); };
          bool cst = true;
          for (auto &s : ss) cst &= val(s) == val(ss[0]);
          if (cst) {
            keep |= 1 << f;
            continue;
          }
          int r = 0;
          for (int c = 1; c <= 3 && !r; c++) {
            bool ok = true;
            for (auto &s : ss) ok &= val(s) == (c == 1 ? s.rd : c == 2 ? s.rs1 : s.rs2);
            if (ok) r = c;
          }
          if (!r) {
            fprintf(stderr, "gen_cf: row %d part %d: %s is no register of the instruction\n", base + j, p, REG_N[f]);
            return 1;
          }
          route[f] = r;
          nroute[f]++;
        }
        for (int f = 0; f < 3; f++) {
          const int sh = (2 - f) * 16;
          auto val = [&](const sample &s) { return static_cast<uint32_t>((s.imms[p] >> sh) & 0xffff); };
          auto want = [&](const sample &s) { return f == 1 ? (s.imm >> 16) : (s.imm & 0xffff); };
          bool cst = true, rt = true;
          for (auto &s : ss) {
            cst &= val(s) == val(ss[0]);
            rt &= val(s) == want(s);
          }
          if (cst) {
            keep |= 1 << (NREG + f);
          } else if (rt) {
            iroute[f] = 1;
            nroute[NREG + f]++;
          } else {
            fprintf(stderr, "gen_cf: row %d part %d: %s is not the immediate\n", base + j, p, IMM_N[f]);
            return 1;
          }
        }
        // the template, with the constant fields kept
        std::string T, P;
        int pser = -1;
        for (int op : t.ops) {
          for (int k = 0; k < trials; k++) {
            for (int pd = 0; pd < 2; pd++) {
              sample s;
              run(prow, op, ext(k, pd), pd != 0, keep, s, frs[j].fmode);
              if (!pd) {
                if (T.empty()) {
                  T = s.t[p];
                  P = s.p[p];
                } else if (s.t[p] != T) {
                  fprintf(stderr, "gen_cf: row %d part %d: opword %04x: the core uop is not one template\n",
                          base + j, p, op);
                  for (int i = 0; i < uw; i++)
                    if (s.t[p][i] != T[i]) fprintf(stderr, "  bit %d (from the msb)\n", i);
                  return 1;
                }
              }
            }
          }
        }
        for (int op : t.ops) {
          for (int k = 0; k < trials; k++) {
            uint64_t w = rng();
            sample s;
            run(prow, op, w, true, keep, s, frs[j].fmode);
            int ps = (s.t[p] == T) ? 0 : (s.t[p] == P) ? 1 : -2;
            if (ps == -2 || (pser >= 0 && ps != pser)) {
              fprintf(stderr, "gen_cf: row %d part %d: opword %04x: the prediction changes more than serialization\n",
                      base + j, p, op);
              return 1;
            }
            pser = ps;
          }
        }
        if (T == P) pser = 0;
        npser += pser;
        nwb += p;
        std::string c = bits_u(row, ROW_W) + (p ? "1" : "0") + (pser ? "1" : "0");
        for (int f = 0; f < NREG; f++) c += bits_u(static_cast<uint64_t>(route[f]), 2);
        for (int f = 0; f < 3; f++) c += iroute[f] ? "1" : "0";
        c += bits_u(static_cast<uint64_t>(xk), 3);
        c += bits_u(static_cast<uint64_t>(ipc), 2);
        c += T;
        crow.push_back(c);
        uniq[c]++;
      }
    }
    // (T2: the core rows are the transformed field rows' -- the field map's
    // clen counts the untransformed ones; gen_cf writes its own)
    if (isx && (xbad || crow.size() > CLEN_MAX)) {
      continue;   // (T3: more core uops than a PLA record: its keys stay low68k's)
    }
    if (isf && crow.size() > CLEN_MAX) {
      continue;   // (T4: its full-format words stay low68k's)
    }
    seq[base] = crow;
    if (xf && !isx && !isf) {
      hasx.insert(base);
      ntx++;
    }
    ffr[base] = fr;
  }
  // lay the templates out: longest first, reusing a matching run or the tail
  std::vector<int> order;
  for (auto &kv : seq) {
    if (kv.first < FB) order.push_back(kv.first);   // (T4: the full variants after, at their places)
  }
  // (T3: the XSEL templates after them, anywhere a run matches: no field
  // rows at their core addresses, and their base may be past 4096)
  auto grp = [&](int b) { return b >= XB; };
  std::stable_sort(order.begin(), order.end(), [&](int a, int b) {
    if (grp(a) != grp(b)) return grp(a) < grp(b);
    return seq[a].size() > seq[b].size();
  });
  std::vector<std::string> rom;
  std::map<int, int> cbase;
  std::map<int, uint64_t> fat[2];   // core address -> the field row there, by bank
  std::map<int, std::string> full;   // core address -> the full variants' row at it + FOFF
  bool fplaced = false;
  int nfv = 0;
  // (T4: once the opwords' templates are laid out, each full variant at its
  // brief template's base + FOFF; a slot two variants share must agree.  The
  // XSEL templates then go where a run matches or the slots are free:
  // empty strings)
  auto place_full = [&]() -> bool {
    for (auto &kv : seq) {
      if (kv.first < FB) continue;
      const int bb = kv.first - FB;
      if (!cbase.count(bb) || seq[bb].size() != kv.second.size()) {
        fprintf(stderr, "gen_cf: template %d's full variant has no brief template of its rows\n", bb);
        return false;
      }
      const int at = cbase[bb] + FOFF;
      const int n = static_cast<int>(kv.second.size());
      if (static_cast<int>(rom.size()) < at + n) rom.resize(at + n);
      for (int k = 0; k < n; k++) {
        if (!rom[at + k].empty() && rom[at + k] != kv.second[k]) {
          fprintf(stderr, "gen_cf: template %d's full variant conflicts at core row %d\n", bb, at + k);
          return false;
        }
        rom[at + k] = kv.second[k];
      }
      cbase[kv.first] = at;
      nfv++;
    }
    return true;
  };
  int nlow = 0;   // the opwords' rows: the XSEL templates go after
  for (int b : order) {
    const auto &s = seq[b];
    const int n = static_cast<int>(s.size());
    int at = -1;
    if (b >= XB && !fplaced) {
      nlow = static_cast<int>(rom.size());
      if (!place_full()) return 1;
      fplaced = true;
    }
    if (b >= XB) {
      for (int i = 0; at < 0 && i + n <= static_cast<int>(rom.size()) + n; i++) {
        bool ok = i >= nlow || i + n <= nlow;
        for (int k = 0; ok && k < n; k++) {
          ok = i + k >= static_cast<int>(rom.size()) || rom[i + k].empty() || rom[i + k] == s[k];
          if (ok && i + k < nlow && rom[i + k] != s[k]) ok = false;
        }
        if (ok) at = i;
      }
      if (static_cast<int>(rom.size()) < at + n) rom.resize(at + n);
      for (int k = 0; k < n; k++) rom[at + k] = s[k];
      cbase[b] = at;
      continue;
    }
    // where its core rows, its full variant's (T4: at the same place + FOFF)
    // and its field rows (gen_frows68k.py: at the core addresses, in the
    // second bank when there are more of them than core rows) agree with
    // what is there, adding the fewest rows
    const auto &g = ffr[b];
    auto &fa = fat[static_cast<int>(g.size()) > n];
    const auto *fv = seq.count(FB + b) ? &seq[FB + b] : nullptr;
    const int end = static_cast<int>(rom.size());
    int best = 1 << 30;
    for (int i = 0; best > 0 && i <= end + 8; i++) {
      bool ok = true;
      for (int k = 0; ok && k < n; k++) ok = i + k >= end || rom[i + k].empty() || rom[i + k] == s[k];
      for (int k = 0; ok && fv && k < n; k++) {
        const auto it = full.find(i + k);
        ok = it == full.end() || it->second == (*fv)[k];
      }
      for (int k = 0; ok && k < static_cast<int>(g.size()); k++) {
        const auto it = fa.find(i + k);
        ok = it == fa.end() || it->second == g[k];
      }
      const int add = std::max(0, i + n - end);
      if (ok && add < best) {
        best = add;
        at = i;
      }
    }
    if (static_cast<int>(rom.size()) < at + n) rom.resize(at + n);
    for (int k = 0; k < n; k++) rom[at + k] = s[k];
    for (int k = 0; fv && k < n; k++) full.emplace(at + k, (*fv)[k]);
    for (int k = 0; k < static_cast<int>(g.size()); k++) fa.emplace(at + k, g[k]);
    cbase[b] = at;
    if (b < XB && at + n > (1 << ROW_A)) {
      fprintf(stderr, "gen_cf: opword template %d at core row %d, past the map's %d-bit base\n", b, at, ROW_A);
      return 1;
    }
  }
  if (!fplaced) {
    nlow = static_cast<int>(rom.size());
    if (!place_full()) return 1;
  }
  if (nlow > FOFF) {
    fprintf(stderr, "gen_cf: the opwords' templates take %d core rows, past %d\n", nlow, FOFF);
    return 1;
  }
  if (rom.size() > (1u << CROW_A)) {
    fprintf(stderr, "gen_cf: %zu core rows, more than the %d-bit address\n", rom.size(), CROW_A);
    return 1;
  }
  // every template reads back
  for (auto &kv : seq) {
    for (int k = 0; k < static_cast<int>(kv.second.size()); k++) {
      if (rom[cbase[kv.first] + k] != kv.second[k]) {
        fprintf(stderr, "gen_cf: template %d's core row %d was overwritten\n", kv.first, k);
        return 1;
      }
    }
  }
  const int cw = static_cast<int>(rom[0].size());
  for (auto &r : rom) {
    if (r.empty()) r = std::string(cw, '0');
  }
  {
    std::ofstream fs("pla68k_crows.hex"), fy("pla68k_crows_syn.hex");
    for (int i = 0; i < (1 << CROW_A); i++) {
      const std::string c = (i < static_cast<int>(rom.size()) && !rom[i].empty()) ? rom[i] : std::string(cw, '0');
      fs << to_hex(c) << "\n";
      fy << to_hex(c.substr(0, cw - sim_only)) << "\n";
    }
  }
  // E1 (FE68K.md "E"): the millicode routine the RTL enters itself, in a
  // millicode opword's (kind 3) unused fields: clen[3] (bit 22) set, the
  // routine's word index in {len[0], base} (bits 16, 11:0).  From
  // gen_ild68k's mc68k_entry.hex ([15] valid, [14:0] the routine's byte
  // address; the model's selection, fe68k.cc mce_rom)
  std::vector<uint32_t> mce;
  {
    std::ifstream f("mc68k_entry.hex");
    if (!f) {
      fprintf(stderr, "gen_cf: cannot read mc68k_entry.hex (make mc68k_entry.hex: gen_ild68k)\n");
      return 1;
    }
    std::string l;
    while (std::getline(f, l)) {
      if (!l.empty() && l[0] != '/') mce.push_back(static_cast<uint32_t>(std::stoul(l, nullptr, 16)));
    }
    if (mce.size() != 65536) {
      fprintf(stderr, "gen_cf: mc68k_entry.hex has %zu entries\n", mce.size());
      return 1;
    }
  }
  // the length ROM's word (gen_ild68k's ild68k_map.hex) in the map's top
  // 14 bits (pla_map_t.ild): one opword-indexed ROM for the general decoder
  std::vector<uint32_t> ild;
  {
    std::ifstream f("ild68k_map.hex");
    if (!f) {
      fprintf(stderr, "gen_cf: cannot read ild68k_map.hex (make ild68k_map.hex: gen_ild68k)\n");
      return 1;
    }
    std::string l;
    while (std::getline(f, l)) {
      if (!l.empty() && l[0] != '/') ild.push_back(static_cast<uint32_t>(std::stoul(l, nullptr, 16)));
    }
    if (ild.size() != 65536) {
      fprintf(stderr, "gen_cf: ild68k_map.hex has %zu entries\n", ild.size());
      return 1;
    }
  }
  int nmce = 0;
  {
    std::ofstream fm("pla68k_map.hex");
    char buf[16];
    for (int op = 0; op < 65536; op++) {
      uint64_t m = fmap[op];
      if ((m >> 23) == 1) {
        // (T2: clen is the core rows, an idx's two)
        const size_t cl = seq[static_cast<int>(m & 0xfff)].size();
        if (cl > 15) {
          fprintf(stderr, "gen_cf: opword %04x: %zu core uops, more than clen holds\n", op, cl);
          return 1;
        }
        // (the length ROM's pla bit is the flow's shape: an entry is at most
        // CLEN_MAX core uops)
        if (cl > CLEN_MAX) ild[op] &= ~(1u << 13);
        m = (m & ~(0xfull << 19) & ~0xfffull) | (static_cast<uint64_t>(cl) << 19) |
            static_cast<uint64_t>(cbase[static_cast<int>(m & 0xfff)]);
      }
      if (mce[op] & 0x8000) {
        const uint64_t w = (mce[op] & 0x7fff) >> 2;
        if ((m >> 23) != 3 || (m & 0x7f0fffull) != 0 || w >= (1u << 13)) {
          fprintf(stderr, "gen_cf: opword %04x's millicode routine does not fit its map entry %07llx\n", op,
                  static_cast<unsigned long long>(m));
          return 1;
        }
        m |= (1ull << 22) | ((w >> 12) << 16) | (w & 0xfff);
        ++nmce;
      }
      m |= static_cast<uint64_t>(ild[op] & 0x3fff) << 26;
      snprintf(buf, sizeof buf, "%010llx", static_cast<unsigned long long>(m));
      fm << buf << "\n";
    }
  }
  // T3: the XSEL key map (gdec68k): {v [20], clen [19:16], len [15:13],
  // base [12:0]}, 0 for a key whose flow is not a PLA record
  int nxk = 0;
  {
    std::ofstream fx("pla68k_xmap.hex");
    char buf[16];
    fx << "// Generated by pla_tests/gen_cf.cc: XSEL key -> {v, clen, len, core base} (pla68k_cf.vh pla_xkey). Do not edit.\n";
    for (int key = 0; key < 2048; key++) {
      const uint64_t m = xfmap[key];
      uint64_t x = 0;
      const int b = XB + static_cast<int>(m & 0xfff);
      if ((m >> 23) == 1 && seq.count(b)) {
        x = (1ull << 20) | (static_cast<uint64_t>(seq[b].size()) << 16) | (((m >> 16) & 7) << 13) |
            static_cast<uint64_t>(cbase[b]);
        nxk++;
      }
      snprintf(buf, sizeof buf, "%06llx", static_cast<unsigned long long>(x));
      fx << buf << "\n";
    }
  }
  // T4: gdec68k takes an opword's full variant (out_fpla) when it is a PLA
  // record with the length ROM's ix bit and one indexed EA: every such
  // opword's template must have one
  int nfop = 0;
  for (int op = 0; op < 65536; op++) {
    const uint64_t m = fmap[op];
    if ((m >> 23) != 1) continue;
    const bool pla = (ild[op] >> 13) & 1, ix = (ild[op] >> 12) & 1;
    const bool mv = ((op >> 14) & 3) == 0 && ((op >> 12) & 3) != 0;
    const bool sx = ix && (((op >> 3) & 7) == 6 || (op & 63) == 0x3b);
    const bool dx = ix && mv && (((op >> 6) & 7) == 6 || (((op >> 6) & 7) == 7 && ((op >> 9) & 7) == 3));
    const int b = static_cast<int>(m & 0xfff);
    if (!pla || sx == dx) continue;
    if (!seq.count(FB + b)) {
      fprintf(stderr, "gen_cf: opword %04x (template %d, %zu core rows) has no full variant\n", op, b, seq[b].size());
      return 1;
    }
    nfop++;
  }
  int core_total = 0;
  for (auto &kv : seq) core_total += static_cast<int>(kv.second.size());
  printf("gen_cf: %d millicode opwords' routines in the map\n", nmce);
  printf("gen_cf: %zu templates, %d core uops (%d writeback halves, %d serialize on a false hit), "
         "%zu distinct, %zu core rows of %d bits (%d in synthesis)\n",
         seq.size(), core_total, nwb, npser, uniq.size(), rom.size(), cw, cw - sim_only);
  printf("gen_cf: %d templates with T2's transformed rows\n", ntx);
  printf("gen_cf: %d indexed loads folded\n", nidxld);
  printf("gen_cf: %d post and %d pre base updates folded, %d not (an opword's registers)\n", nfold[1], nfold[2], nalias);
  printf("gen_cf: %d XSEL keys are PLA records (T3)\n", nxk);
  printf("gen_cf: %d full-format variants, %d opwords' full-format index words (T4)\n", nfv, nfop);
  printf("gen_cf: routed fields:");
  for (int f = 0; f < NREG; f++) printf(" %s %d", REG_N[f], nroute[f]);
  for (int f = 0; f < 3; f++) printf(" %s %d", IMM_N[f], nroute[NREG + f]);
  printf("\n");
  return 0;
}
