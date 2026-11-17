// tb_gop: the generated SystemVerilog guest-op semantics (uisa_gop.sv) against
// uisa.h's gop_eval and guest_cond, every family and width, over edge values
// and random operands, every flag input; and the generated flag-read sets
// against an empirical dependence test (a flag input that changes a result
// the variant commits must be in its read set).
#include <cstdio>
#include <cstdlib>
#include <random>
#include <set>
#include "Vtb_gop.h"
#include "verilated.h"
#include "../../uisa.h"

using namespace uisa;

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  Vtb_gop *tb = new Vtb_gop;
  const uint32_t edge[] = {0, 1, 2, 3, 7, 8, 9, 15, 16, 17, 31, 32, 33, 63, 64, 65, 0x7f, 0x80, 0x81, 0xff,
                           0x100, 0x7fff, 0x8000, 0x8001, 0xffff, 0x10000, 0x99, 0x09, 0x90, 0x9a,
                           0x7fffffff, 0x80000000, 0x80000001, 0xfffffffe, 0xffffffff, 0x12345678,
                           0xdeadbeef, 0xffff8000, 0xffffff80, 0x00010000};
  std::vector<uint32_t> vals(std::begin(edge), std::end(edge));
  std::mt19937 rng(1234);
  for (int i = 0; i < 40; i++) vals.push_back(rng());
  // the (fn, n) pairs the spec defines: the guest variants
  std::set<std::pair<unsigned, unsigned>> fam;
  std::set<std::tuple<unsigned, unsigned, bool>> var;   // (fn, n, flags_on) with its writes_x
  std::map<std::tuple<unsigned, unsigned, bool>, std::pair<bool, bool>> wr;   // writes_nzvc, writes_x
  std::map<std::tuple<unsigned, unsigned, bool>, gform_t> form;
  for (int op = 1; op < UISA_NUM_OPS; op++) {
    const opinfo &o = OPS[op];
    if (o.gform == GF_NONE) continue;
    fam.insert({o.gfn, o.gsize_bits});
    auto k = std::make_tuple((unsigned)o.gfn, (unsigned)o.gsize_bits, (bool)o.flags_on);
    var.insert(k);
    wr[k] = {o.writes_nzvc, o.writes_x};
    form[k] = o.gform;
  }
  uint64_t checks = 0, bad = 0, overread = 0;
  std::set<std::tuple<unsigned, unsigned, bool, int>> needed;   // empirically read: 0 nzvc, 1 x
  for (auto [fn, n] : fam) {
    const unsigned szc = n == 8 ? 0 : n == 16 ? 1 : 2;
    for (uint32_t a : vals)
      for (uint32_t b : vals)
        for (unsigned fl = 0; fl < 32; fl++) {
          const bool X = fl & 16, N = fl & 8, Z = fl & 4, V = fl & 2, C = fl & 1;
          gop_out g = gop_eval(fn, n, a, b, X, N, Z, V, C);
          tb->fn = fn; tb->sz = szc; tb->a = a; tb->b = b; tb->fl = fl; tb->cond = 0; tb->flags_on = 0;
          tb->eval();
          const unsigned flo = (g.X << 4) | (g.N << 3) | (g.Z << 2) | (g.V << 1) | g.C;
          ++checks;
          if (tb->r != g.r or tb->t != g.T or tb->flo != flo) {
            if (++bad < 20)
              printf("MISMATCH fn %u n %u a %08x b %08x fl %02x: sv r %08x T %u fl %02x, C r %08x T %u fl %02x\n",
                     fn, n, a, b, fl, tb->r, tb->t, tb->flo, g.r, g.T, flo);
          }
          // dependence: flip each flag input
          for (int which = 0; which < 5; which++) {
            const unsigned fl2 = fl ^ (1u << which);
            gop_out h = gop_eval(fn, n, a, b, fl2 & 16, fl2 & 8, fl2 & 4, fl2 & 2, fl2 & 1);
            const int res = which == 4 ? 1 : 0;
            for (bool on : {false, true}) {
              auto k = std::make_tuple(fn, n, on);
              if (!var.count(k)) continue;
              bool differs = (g.r != h.r && form[k] != GF_COMPARE) || g.T != h.T;
              if (on) {
                if (wr[k].first) differs |= g.N != h.N || g.Z != h.Z || g.V != h.V || g.C != h.C;
                if (wr[k].second) differs |= g.X != h.X;
              }
              if (differs) needed.insert({fn, n, on, res});
            }
          }
        }
  }
  for (auto k : var) {
    auto [fn, n, on] = k;
    tb->fn = fn; tb->sz = n == 8 ? 0 : n == 16 ? 1 : 2; tb->flags_on = on;
    tb->eval();
    const bool need_nzvc = needed.count({fn, n, on, 0}), need_x = needed.count({fn, n, on, 1});
    if ((need_nzvc && !tb->rd_nzvc) || (need_x && !tb->rd_x)) {
      ++bad;
      printf("READ SET fn %u n %u flags_on %d: reads nzvc %d x %d, needs nzvc %d x %d\n",
             fn, n, on, tb->rd_nzvc, tb->rd_x, need_nzvc, need_x);
    }
    if ((tb->rd_nzvc && !need_nzvc) || (tb->rd_x && !need_x)) {
      ++overread;
      printf("note: fn %u n %u flags_on %d reads nzvc %d x %d, observed dependence nzvc %d x %d\n",
             fn, n, on, tb->rd_nzvc, tb->rd_x, need_nzvc, need_x);
    }
  }
  for (unsigned c = 0; c < 16; c++)
    for (unsigned fl = 0; fl < 16; fl++) {
      tb->cond = c; tb->fl = fl; tb->eval();
      ++checks;
      if (tb->gcond != guest_cond(c, fl & 8, fl & 4, fl & 2, fl & 1)) {
        ++bad;
        printf("COND %u fl %x: sv %d\n", c, fl, tb->gcond);
      }
    }
  printf("tb_gop: %lu checks over %zu family/width pairs, %zu variants, %lu mismatches, %lu over-approximated read sets\n",
         (unsigned long)checks, fam.size(), var.size(), (unsigned long)bad, (unsigned long)overread);
  delete tb;
  return bad ? 1 : 0;
}
