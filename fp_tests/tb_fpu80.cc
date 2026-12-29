/* fpu80.sv against uisa's model of the FP ops: a random op every cycle */
#include <cstdio>
#include <cstdlib>
#include <deque>
#include "Vfpu80.h"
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

struct want_t { int fn; op_t op; fx80::num_t a, b, y; uint32_t fpcr, cc, exc; bool fd, sets; };
static const int LAT = 5;

int main(int argc, char **argv) {
  const long n = argc > 1 ? atol(argv[1]) : 1000000;
  g_seed = 0x9e3779b97f4a7c15ull * (argc > 2 ? strtoull(argv[2], nullptr, 0) + 1 : 1);
  static const op_t ops[] = {
    UISA_FADD_R, UISA_FADD_R, UISA_FADD_S, UISA_FADD_D, UISA_FSUB_R, UISA_FSUB_S, UISA_FSUB_D, UISA_FMUL_R, UISA_FMUL_R, UISA_FMUL_S, UISA_FMUL_D,
    UISA_FROUND_R, UISA_FROUND_S, UISA_FROUND_D, UISA_FNEG_R, UISA_FNEG_S, UISA_FNEG_D, UISA_FABS_R, UISA_FABS_S, UISA_FABS_D,
    UISA_FSCALE, UISA_FSCALE, UISA_FSGLMUL, UISA_FINT, UISA_FINTRZ, UISA_FGETEXP, UISA_FGETMAN, UISA_FCMP, UISA_FCMP, UISA_FTST, UISA_FMOVECR,
    UISA_FCVT_L_X, UISA_FCVT_W_X, UISA_FCVT_B_X, UISA_FCVT_S_X, UISA_FCVT_D_X, UISA_FCVT_X_X};
  Vfpu80 *t = new Vfpu80;
  Machine m;
  std::deque<want_t> q;
  long bad = 0, done = 0, cnt[UISA_NUM_OPS] = {0}, flag[6] = {0};
  t->dv_valid = 0;
  for(long i = 0; i < n + LAT && bad < 20; i++) {
    want_t w;
    w.op = ops[rnd() % (sizeof ops / sizeof ops[0])];
    w.fn = OPS[w.op].match & 0xff;
    w.a = value(nullptr);
    w.b = value(&w.a);
    if(w.op == UISA_FSCALE && (rnd() & 3)) {
      w.b = fx80::mk(rnd() & 1, 16383 + (int)(rnd() % 18) - 2, rnd() | 1ull << 63);
    }
    if(w.op == UISA_FMOVECR) {
      w.a.m = (w.a.m & ~0x7full) | (rnd() & 0x7f);
    }
    w.fpcr = rnd() & 0xf0;
    m.F[1] = w.a;
    m.F[2] = w.b;
    m.F[3] = fx80::num_t();
    m.csr[0x20] = w.fpcr;
    m.csr[0x21] = m.csr[0x23] = 0;
    uisa_fuop u = uisa_fuop();
    const opinfo &o = OPS[w.op];
    w.fd = o.fpregs & 1;
    u.op = w.op;
    u.rd = 3;
    u.rs1 = 1;
    u.rs2 = 2;
    m.fpop(u);
    w.y = m.F[3];
    w.sets = o.sets_fpsr;
    w.cc = (m.csr[0x21] >> 24) & 15;
    w.exc = ((m.csr[0x21] | m.csr[0x23]) >> 9) & 63;
    q.push_back(w);

    t->clk = 0;
    t->fn = w.fn;
    t->a[0] = (uint32_t)w.a.m;
    t->a[1] = (uint32_t)(w.a.m >> 32);
    t->a[2] = w.a.se;
    t->b[0] = (uint32_t)w.b.m;
    t->b[1] = (uint32_t)(w.b.m >> 32);
    t->b[2] = w.b.se;
    t->rm = (w.fpcr >> 4) & 3;
    t->prec = (w.fpcr >> 6) & 3;
    t->eval();
    t->clk = 1;
    t->eval();
    if(q.size() < (size_t)LAT) {
      continue;
    }
    w = q.front();
    q.pop_front();
    fx80::num_t y;
    y.m = ((uint64_t)t->y[1] << 32) | t->y[0];
    y.se = (uint16_t)t->y[2];
    cnt[w.op]++;
    done++;
    for(int k = 0; k < 6; k++) {
      flag[k] += (w.exc >> k) & 1;
    }
    if((w.fd && (y.se != w.y.se || y.m != w.y.m)) || (w.sets && t->cc != w.cc) || t->exc != w.exc) {
      printf("%-9s fpcr %02x a %04x.%016llx b %04x.%016llx: y %04x.%016llx/%04x.%016llx cc %x/%x exc %02x/%02x (rtl/model)\n",
             OPS[w.op].mnem, w.fpcr, w.a.se, (unsigned long long)w.a.m, w.b.se, (unsigned long long)w.b.m,
             y.se, (unsigned long long)y.m, w.y.se, (unsigned long long)w.y.m, t->cc, w.cc, t->exc, w.exc);
      bad++;
    }
  }
  long lo = done;
  for(op_t o : ops) {
    lo = cnt[o] < lo ? cnt[o] : lo;
  }
  printf("tb_fpu80: %ld ops (at least %ld of each), %ld failures; INEX2 %ld DZ %ld UNFL %ld OVFL %ld OPERR %ld SNAN %ld\n",
         done, lo, bad, flag[0], flag[1], flag[2], flag[3], flag[4], flag[5]);
  return bad != 0;
}
