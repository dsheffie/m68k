// FP1 unit test driver (tb_fpu.sv): random operands aimed at denormals,
// the normal limits, NaNs and infinities, every rounding mode, single and
// double; results and flags against Berkeley SoftFloat-3 (q800sim's FPU: its
// softfloat submodule), with the uisa FP rules: the 68881's NaN order and
// default NaN, and UF for every tiny result (exact or not).
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include "Vtb_fpu.h"
#include "verilated.h"
extern "C" {
#include "softfloat.h"
}

// the units' rm (0 RN 1 RZ 2 RP 3 RM) as SoftFloat's
static const uint_fast8_t SFRM[4] = {softfloat_round_near_even, softfloat_round_minMag, softfloat_round_max,
                                     softfloat_round_min};
static unsigned sflags() {
  unsigned f = softfloat_exceptionFlags;
  return ((f & softfloat_flag_invalid) ? 16 : 0) | ((f & softfloat_flag_infinite) ? 8 : 0) |
         ((f & softfloat_flag_overflow) ? 4 : 0) | ((f & softfloat_flag_underflow) ? 2 : 0) |
         ((f & softfloat_flag_inexact) ? 1 : 0);
}
static float64_t D(uint64_t x) { float64_t f; f.v = x; return f; }
static float32_t S(uint32_t x) { float32_t f; f.v = x; return f; }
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
    // SoftFloat
    softfloat_exceptionFlags = 0;
    softfloat_roundingMode = SFRM[rm];
    softfloat_detectTininess = softfloat_tininess_beforeRounding;
    uint64_t want = 0;
    uint32_t a32 = (uint32_t)a, b32 = (uint32_t)b;
    if (fmt && op <= 4) {
      switch (op) { case 0: want = f64_add(D(a), D(b)).v; break; case 1: want = f64_sub(D(a), D(b)).v; break;
                    case 2: want = f64_mul(D(a), D(b)).v; break; case 3: want = f64_div(D(a), D(b)).v; break;
                    default: want = f64_sqrt(D(a)).v; break; }
    } else if (op <= 4) {
      switch (op) { case 0: want = f32_add(S(a32), S(b32)).v; break; case 1: want = f32_sub(S(a32), S(b32)).v; break;
                    case 2: want = f32_mul(S(a32), S(b32)).v; break; case 3: want = f32_div(S(a32), S(b32)).v; break;
                    default: want = f32_sqrt(S(a32)).v; break; }
    } else if (op == 5) {
      want = f64_to_f32(D(a)).v;
    } else {
      want = f32_to_f64(S(a32)).v;
    }
    unsigned wf = sflags();
    // UF for an exact tiny result too
    if (op <= 4 && fmt) { if (((want >> 52) & 0x7ff) == 0 && (want & 0xfffffffffffffull)) wf |= 2; }
    else if (op <= 5) { if (((want >> 23) & 0xff) == 0 && (want & 0x7fffff)) wf |= 2; }
    // NaN rules: a's NaN, else b's, quieted; the default NaN all ones
    if (op <= 4 && fmt) {
      bool an = nan64(a), bn = op != 4 && nan64(b);
      if (an || bn) want = (an ? a : b) | 0x0008000000000000ull;
      else if (nan64(want)) want = 0x7fffffffffffffffull;
    } else if (op <= 4) {
      bool an = nan32(a32), bn = op != 4 && nan32(b32);
      if (an || bn) want = (an ? a32 : b32) | 0x00400000u;
      else if (nan32((uint32_t)want)) want = 0x7fffffffu;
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
