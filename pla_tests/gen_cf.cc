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
#include <memory>
#include <random>
#include <string>
#include <vector>
#include "Vcf_probe.h"
#include "verilated.h"

static const int ROW_W = 61;
static const int ROW_A = 12;
static const int NREG = 6;   // srcA srcB srcC srcD dst bdst
static const char *REG_N[NREG] = {"srcA", "srcB", "srcC", "srcD", "dst", "bdst"};
static const char *IMM_N[3] = {"imm", "jmp_imm", "binc"};

static std::vector<uint64_t> read_hex(const char *path) {
  std::ifstream f(path);
  if (!f) {
    fprintf(stderr, "gen_cf: cannot read %s\n", path);
    exit(1);
  }
  std::vector<uint64_t> v;
  std::string l;
  while (std::getline(f, l)) {
    if (!l.empty()) v.push_back(std::stoull(l, nullptr, 16));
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
  struct tmpl {
    int len = 0, clen = 0;
    std::vector<int> ops;
  };
  std::map<int, tmpl> tm;
  for (int op = 0; op < 65536; op++) {
    const uint64_t m = fmap[op];
    if ((m >> 23) != 1) continue;
    tmpl &t = tm[static_cast<int>(m & 0xfff)];
    t.len = static_cast<int>((m >> 16) & 7);
    t.clen = static_cast<int>((m >> 19) & 15);
    t.ops.push_back(op);
  }
  std::mt19937_64 rng(1);
  const int trials = (argc > 1 && argv[1][0] != '+') ? atoi(argv[1]) : 6;
  // extension words: the sign edges first, then random
  auto ext = [&](int k, int pd) -> uint64_t {
    static const uint64_t edge[4] = {0ull, ~0ull, 0x8000800080008000ull, 0x7fff7fff7fff7fffull};
    return (k < 2) ? edge[2 * k + pd] : rng();
  };
  auto run = [&](uint64_t row, int op, uint64_t w, bool pred, int keep, sample &s) {
    pr->row = row;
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
  int nroute[NREG + 3] = {}, npser = 0, nwb = 0;
  for (auto &kv : tm) {
    const int base = kv.first;
    const tmpl &t = kv.second;
    std::vector<std::string> crow;
    for (int j = 0; j < t.len; j++) {
      const uint64_t row = rows[base + j];
      std::vector<sample> ss;
      for (int op : t.ops) {
        for (int k = 0; k < trials; k++) {
          for (int pd = 0; pd < 2; pd++) {
            sample s;
            run(row, op, ext(k, pd), pd != 0, 0, s);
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
              run(row, op, ext(k, pd), pd != 0, keep, s);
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
            run(row, op, w, true, keep, s);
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
        c += T;
        crow.push_back(c);
        uniq[c]++;
      }
    }
    if (static_cast<int>(crow.size()) != t.clen) {
      fprintf(stderr, "gen_cf: template at %d: %zu core uops, the map's clen %d\n", base, crow.size(), t.clen);
      return 1;
    }
    seq[base] = crow;
  }
  // lay the templates out: longest first, reusing a matching run or the tail
  std::vector<int> order;
  for (auto &kv : seq) order.push_back(kv.first);
  std::stable_sort(order.begin(), order.end(),
                   [&](int a, int b) { return seq[a].size() > seq[b].size(); });
  std::vector<std::string> rom;
  std::map<int, int> cbase;
  for (int b : order) {
    const auto &s = seq[b];
    const int n = static_cast<int>(s.size());
    int at = -1;
    for (int i = 0; at < 0 && i + n <= static_cast<int>(rom.size()); i++) {
      bool ok = true;
      for (int k = 0; ok && k < n; k++) ok = rom[i + k] == s[k];
      if (ok) at = i;
    }
    if (at < 0) {
      int ov = 0;
      for (int o = std::min(n, static_cast<int>(rom.size())) - 1; o > 0 && !ov; o--) {
        bool ok = true;
        for (int k = 0; ok && k < o; k++) ok = rom[rom.size() - o + k] == s[k];
        if (ok) ov = o;
      }
      at = static_cast<int>(rom.size()) - ov;
      for (int k = ov; k < n; k++) rom.push_back(s[k]);
    }
    cbase[b] = at;
  }
  if (rom.size() > (1u << ROW_A)) {
    fprintf(stderr, "gen_cf: %zu core rows, more than the %d-bit address\n", rom.size(), ROW_A);
    return 1;
  }
  const int cw = static_cast<int>(rom[0].size());
  {
    std::ofstream fs("pla68k_crows.hex"), fy("pla68k_crows_syn.hex");
    for (int i = 0; i < (1 << ROW_A); i++) {
      const std::string c = i < static_cast<int>(rom.size()) ? rom[i] : std::string(cw, '0');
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
      if ((m >> 23) == 1) m = (m & ~0xfffull) | static_cast<uint64_t>(cbase[static_cast<int>(m & 0xfff)]);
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
  int core_total = 0;
  for (auto &kv : seq) core_total += static_cast<int>(kv.second.size());
  printf("gen_cf: %d millicode opwords' routines in the map\n", nmce);
  printf("gen_cf: %zu templates, %d core uops (%d writeback halves, %d serialize on a false hit), "
         "%zu distinct, %zu core rows of %d bits (%d in synthesis)\n",
         seq.size(), core_total, nwb, npser, uniq.size(), rom.size(), cw, cw - sim_only);
  printf("gen_cf: routed fields:");
  for (int f = 0; f < NREG; f++) printf(" %s %d", REG_N[f], nroute[f]);
  for (int f = 0; f < 3; f++) printf(" %s %d", IMM_N[f], nroute[NREG + f]);
  printf("\n");
  return 0;
}
