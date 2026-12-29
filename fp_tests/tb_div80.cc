/* fpu80_div.sv and fpu80.sv's rounder against uisa's model */
#include <cstdio>
#include <cstdlib>
#include <deque>
#include "Vtb_div80.h"
#include "verilated.h"
#include "uisa_machine.h"
#include "uisa.h"
using namespace uisa;
using namespace uisa_model;

static uint64_t g_seed;
static uint64_t rnd() {
  g_seed ^= g_seed << 13;
  g_seed ^= g_seed >> 7;
  g_seed ^= g_seed << 17;
  return (g_seed * 0x2545f4914f6cdd1dull) >> 16 | (g_seed << 48);
}
static fx80::num_t value(const fx80::num_t *near) {
  static const int edge[] = {0, 0, 1, 63, 64, 0x3f81 - 24, 0x3f81, 0x407e, 0x3c01 - 53, 0x3c01, 0x43fe, 0x7ffe};
  int e = 0;
  uint32_t k = rnd() % 11;
  if(near && k < 4) {              /* close to the other operand: cancellation */
    fx80::num_t r = *near;
    r.se ^= (rnd() & 1) << 15;
    if(k == 1) {
      r.m ^= rnd() & 7;
    }
    if(k == 2) {
      r.se = (r.se & 0x8000) | (((r.se & 0x7fff) + rnd() % 5 - 2) & 0x7fff);
    }
    if(k == 3) {
      r.se = (r.se & 0x8000) | (((r.se & 0x7fff) + rnd() % 140 - 70) & 0x7fff);
      r.m = rnd() | (1ull << 63);
    }
    return r;
  }
  switch(rnd() % 8)
    {
    case 0: e = edge[rnd() % 12] + (int)(rnd() % 7) - 3; break;
    case 1: e = (int)(rnd() & 0x7fff); break;
    case 2: e = (rnd() & 1) ? 0x7fff : 0; break;
    case 3: e = 16383 + (int)(rnd() % 70) - 3; break;
    case 4: e = 8191 + (int)(rnd() % 80) - 40; break;      /* products at the bottom */
    default: e = 16383 + (int)(rnd() % 33) - 16; break;
    }
  e = e < 0 ? 0 : e > 0x7fff ? 0x7fff : e;
  uint64_t m = rnd();
  switch(rnd() % 10)
    {
    case 0: m = 1ull << 63; break;
    case 1: m = 0; break;
    case 2: m = ~0ull << (rnd() & 63); break;
    case 3: m = (m | 1ull << 63) & (~0ull << 40); break;
    case 4: m = (m | 1ull << 63) & (~0ull << 11); break;
    case 5: m = (1ull << 63) | (1ull << (rnd() & 63)); break;
    case 6: m >>= rnd() & 63; break;
    default: m |= 1ull << 63; break;
    }
  return fx80::mk(rnd() & 1, e, m);
}


int main(int argc, char **argv) {
  const long n = argc > 1 ? atol(argv[1]) : 200000;
  g_seed = 0x9e3779b97f4a7c15ull * (argc > 2 ? strtoull(argv[2], nullptr, 0) + 1 : 1);
  static const op_t ops[] = {UISA_FDIV_R, UISA_FDIV_S, UISA_FDIV_D, UISA_FSGLDIV, UISA_FSQRT_R, UISA_FSQRT_S, UISA_FSQRT_D};
  Vtb_div80 *t = new Vtb_div80;
  Machine m;
  long bad = 0, flag[6] = {0}, exact = 0;
  int most = 0;
  auto tick = [&]() { t->clk = 0; t->eval(); t->clk = 1; t->eval(); };
  t->reset = 1;
  t->start = t->flush = 0;
  tick(); tick();
  t->reset = 0;
  for(long i = 0; i < n && bad < 20; i++) {
    const op_t op = ops[rnd() % 7];
    fx80::num_t a = value(nullptr), b = value(&a);
    if((rnd() & 3) == 0) {         /* exact results, and near ones */
      fx80::num_t q = value(nullptr);
      uint32_t none = 0;
      if(!fx80::special(q) && !fx80::special(b)) {
        q.m &= ~0ull << 32;
        if(OPS[op].fpregs & 4) {
          b.m &= ~0ull << 32;
          a = fx80::mul(q, b, fx80::P_X, fx80::RN, none);
        }
        else {
          a = fx80::mul(q, q, fx80::P_X, fx80::RN, none);
        }
        if((rnd() & 3) == 0) {
          a.m ^= 1;
        }
      }
    }
    if(!(OPS[op].fpregs & 4) && (rnd() & 7)) {
      a.se &= 0x7fff;
    }
    const uint32_t fpcr = rnd() & 0xf0;
    m.F[1] = a;
    m.F[2] = b;
    m.csr[0x20] = fpcr;
    m.csr[0x21] = 0;
    uisa_fuop u = uisa_fuop();
    u.op = op;
    u.rd = 3;
    u.rs1 = 1;
    u.rs2 = 2;
    m.fpop(u);
    const uint32_t cc = (m.csr[0x21] >> 24) & 15, exc = (m.csr[0x21] >> 9) & 63;
    t->fn = OPS[op].match & 0xff;
    t->a[0] = (uint32_t)a.m; t->a[1] = (uint32_t)(a.m >> 32); t->a[2] = a.se;
    t->b[0] = (uint32_t)b.m; t->b[1] = (uint32_t)(b.m >> 32); t->b[2] = b.se;
    t->rm = (fpcr >> 4) & 3;
    t->prec = (fpcr >> 6) & 3;
    t->start = 1;
    if((rnd() & 63) == 0) {        /* started, then flushed */
      tick();
      t->start = 0;
      for(int k = rnd() % 38; k > 0 && !t->valid; k--) { tick(); }
      const bool late = t->ready;   /* it was done before the flush */
      t->flush = 1;
      tick();
      t->flush = 0;
      int k = 0;
      for(; k < 6 && !t->valid && !(t->ready && late); k++) { tick(); }
      if(k == 6) {
        printf("a flushed op did not finish\n");
        bad++;
      }
      while(!t->ready) { tick(); }
      for(k = 0; k < 6; k++) { tick(); }
      t->start = 1;
    }
    tick();
    t->start = 0;
    int c = 1;
    for(; c < 80 && !t->valid; c++) { tick(); }
    most = c > most ? c : most;
    fx80::num_t y;
    y.m = ((uint64_t)t->y[1] << 32) | t->y[0];
    y.se = (uint16_t)t->y[2];
    for(int k = 0; k < 6; k++) {
      flag[k] += (exc >> k) & 1;
    }
    exact += exc == 0;
    if(!t->valid || !t->ready || y.se != m.F[3].se || y.m != m.F[3].m || t->cc != cc || t->exc != exc) {
      printf("%-9s fpcr %02x a %04x.%016llx b %04x.%016llx: y %04x.%016llx/%04x.%016llx cc %x/%x exc %02x/%02x valid %d (rtl/model)\n", OPS[op].mnem, fpcr,
             a.se, (unsigned long long)a.m, b.se, (unsigned long long)b.m, y.se, (unsigned long long)y.m, m.F[3].se, (unsigned long long)m.F[3].m,
             t->cc, cc, t->exc, exc, t->valid);
      bad++;
    }
  }
  printf("tb_div80: %ld ops, %ld failures, %d cycles at most; exact %ld INEX2 %ld DZ %ld UNFL %ld OVFL %ld OPERR %ld SNAN %ld\n", n, bad, most, exact,
         flag[0], flag[1], flag[2], flag[3], flag[4], flag[5]);
  return bad != 0;
}
