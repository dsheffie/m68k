// FP1 unit test driver (tb_fpu.sv): random operands aimed at denormals,
// the normal limits, NaNs and infinities, every rounding mode, single and
// double; results and flags against the host (AArch64) arithmetic, with the
// uisa FP NaN rules (AArch64's).
#pragma STDC FENV_ACCESS ON
#include <cfenv>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include "Vtb_fpu.h"
#include "verilated.h"

static double u2d(uint64_t u) { double d; memcpy(&d, &u, 8); return d; }
static uint64_t d2u(double d) { uint64_t u; memcpy(&u, &d, 8); return u; }
static float u2f(uint32_t u) { float f; memcpy(&f, &u, 4); return f; }
static uint32_t f2u(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
// the units' rm (0 RN 1 RZ 2 RP 3 RM) as the host's
static const int HOSTRM[4] = {FE_TONEAREST, FE_TOWARDZERO, FE_UPWARD, FE_DOWNWARD};
static unsigned hflags() {
  int fe = std::fetestexcept(FE_ALL_EXCEPT);
  return ((fe & FE_INVALID) ? 16 : 0) | ((fe & FE_DIVBYZERO) ? 8 : 0) | ((fe & FE_OVERFLOW) ? 4 : 0) |
         ((fe & FE_UNDERFLOW) ? 2 : 0) | ((fe & FE_INEXACT) ? 1 : 0);
}
static std::mt19937_64 rng(1);
static uint64_t rnd_d() {
  uint64_t s = (rng() & 1) ? 0x8000000000000000ull : 0;
  switch (rng() % 12) {
  case 0: return s | (rng() & 0xfffffffffffffull);
  case 1: return s | ((uint64_t)(1 + rng() % 3) << 52) | (rng() & 0xfffffffffffffull);
  case 2: return s | ((uint64_t)(0x7fe - rng() % 3) << 52) | (rng() & 0xfffffffffffffull);
  case 3: return s | 0x7ff0000000000000ull | ((rng() % 3) ? (rng() & 0xfffffffffffffull) : 0);
  case 4: return s;
  case 5: return s | ((uint64_t)(rng() % 60) << 52) | (rng() & 0xfffffffffffffull);   // near the bottom
  case 6: return s | ((uint64_t)(0x3ff - 30 + rng() % 60) << 52) | (rng() & 0xfffffffffffffull);
  case 7: return s | ((uint64_t)(896 - 30 + rng() % 60) << 52) | (rng() & 0xfffffffffffffull);   // single limits
  case 8: return s | ((uint64_t)(1150 - 10 + rng() % 20) << 52) | (rng() & 0xfffffffffffffull);
  case 9: return s | ((uint64_t)(rng() % 0x7ff) << 52) | (rng() & 0xfff0000000000000ull >> 12);
  default: return rng();
  }
}
static uint32_t rnd_s() {
  uint32_t s = (rng() & 1) ? 0x80000000u : 0;
  switch (rng() % 8) {
  case 0: return s | (rng() & 0x7fffff);
  case 1: return s | ((uint32_t)(1 + rng() % 3) << 23) | (rng() & 0x7fffff);
  case 2: return s | ((uint32_t)(0xfe - rng() % 3) << 23) | (rng() & 0x7fffff);
  case 3: return s | 0x7f800000u | ((rng() % 3) ? (rng() & 0x7fffff) : 0);
  case 4: return s;
  case 5: return s | ((uint32_t)(rng() % 30) << 23) | (rng() & 0x7fffff);
  default: return (uint32_t)rng();
  }
}
// the uisa NaN rules
static bool nan64(uint64_t x) { return (x & 0x7fffffffffffffffull) > 0x7ff0000000000000ull; }
static bool snan64(uint64_t x) { return nan64(x) && !(x & 0x0008000000000000ull); }
static bool nan32(uint32_t x) { return (x & 0x7fffffffu) > 0x7f800000u; }
static bool snan32(uint32_t x) { return nan32(x) && !(x & 0x00400000u); }

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  long n = argc > 1 ? atol(argv[1]) : 100000;
  Vtb_fpu *t = new Vtb_fpu;
  auto tick = [&]() { t->clk = 0; t->eval(); t->clk = 1; t->eval(); };
  t->reset = 1; t->start = 0;
  for (int i = 0; i < 4; i++) tick();
  t->reset = 0;
  long fails = 0, cnt[7] = {0};
  for (long i = 0; i < n; i++) {
    int op = (int)(rng() % 7);
    int fmt = (op == 5 || op == 6) ? 1 : (int)(rng() & 1);
    int rm = (int)(rng() & 3);
    uint64_t a, b;
    if (fmt || op == 5) { a = rnd_d(); b = rnd_d(); }
    else { a = rnd_s(); b = rnd_s(); }
    if (op == 6) a = rnd_s();
    if (rng() % 8 == 0 && op < 4) b = a ^ (rng() & 0x8000000000000000ull) ^ (rng() % 4);   // cancellation
    // the host
    std::feclearexcept(FE_ALL_EXCEPT);
    std::fesetround(HOSTRM[rm]);
    uint64_t want = 0;
    if (fmt && op <= 4) {
      volatile double x = u2d(a), y = u2d(b), r;
      switch (op) { case 0: r = x + y; break; case 1: r = x - y; break; case 2: r = x * y; break;
                    case 3: r = x / y; break; default: r = std::sqrt((double)x); break; }
      want = d2u(r);
    } else if (op <= 4) {
      volatile float x = u2f((uint32_t)a), y = u2f((uint32_t)b), r;
      switch (op) { case 0: r = x + y; break; case 1: r = x - y; break; case 2: r = x * y; break;
                    case 3: r = x / y; break; default: r = std::sqrt((float)x); break; }
      want = f2u(r);
    } else if (op == 5) {
      volatile float r = (float)u2d(a);
      want = f2u(r);
    } else {
      volatile double r = (double)u2f((uint32_t)a);
      want = d2u(r);
    }
    unsigned wf = hflags();
    std::fesetround(FE_TONEAREST);
    // NaN rules
    if (op <= 4 && fmt) {
      bool an = nan64(a), bn = op != 4 && nan64(b);
      if (an || bn) want = snan64(a) ? (a | 0x0008000000000000ull) : (op != 4 && snan64(b)) ? (b | 0x0008000000000000ull) : an ? (a | 0x0008000000000000ull) : (b | 0x0008000000000000ull);
      else if (nan64(want)) want = 0x7ff8000000000000ull;
    } else if (op <= 4) {
      uint32_t a32 = (uint32_t)a, b32 = (uint32_t)b;
      bool an = nan32(a32), bn = op != 4 && nan32(b32);
      if (an || bn) want = snan32(a32) ? (a32 | 0x00400000u) : (op != 4 && snan32(b32)) ? (b32 | 0x00400000u) : an ? (a32 | 0x00400000u) : (b32 | 0x00400000u);
      else if (nan32((uint32_t)want)) want = 0x7fc00000u;
    }
    // the RTL
    t->op = op; t->fmt = fmt; t->rm = rm; t->a = a; t->b = b;
    uint64_t got = 0;
    unsigned gf = 0;
    if (op <= 2) {
      t->start = 1;
      tick();
      t->start = 0;
      for (int k = 0; k < 3; k++) tick();
      t->eval();
      got = op == 2 ? t->y_mul : t->y_add;
      gf = op == 2 ? t->f_mul : t->f_add;
      tick();
    } else if (op <= 4) {
      while (!t->div_ready) tick();
      t->start = 1;
      t->eval();
      tick();
      t->start = 0;
      int guard = 0;
      while (!t->div_done && guard++ < 200) { t->eval(); if (t->div_done) break; tick(); }
      t->eval();
      got = t->y_div;
      gf = t->f_div;
      tick();
    } else {
      t->eval();
      got = t->y_cvt;
      gf = t->f_cvt;
    }
    cnt[op]++;
    if (got != want || gf != wf) {
      if (fails++ < 30)
        printf("FAIL op %d fmt %d rm %d a %016llx b %016llx: got %016llx/%02x want %016llx/%02x\n", op, fmt, rm,
               (unsigned long long)a, (unsigned long long)b, (unsigned long long)got, gf, (unsigned long long)want, wf);
    }
  }
  printf("tb_fpu: %ld ops (add %ld sub %ld mul %ld div %ld sqrt %ld cvt.s.d %ld cvt.d.s %ld), %ld failures\n", n,
         cnt[0], cnt[1], cnt[2], cnt[3], cnt[4], cnt[5], cnt[6], fails);
  delete t;
  return fails != 0;
}
