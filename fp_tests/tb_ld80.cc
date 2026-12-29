/* fpu80_ld.sv against uisa's model of fcvt.x.l/.s/.d */
#include <cstdio>
#include <cstdlib>
#include <random>
#include "Vfpu80_ld.h"
#include "verilated.h"
#include "uisa_machine.h"
#include "uisa.h"
using namespace uisa;
using namespace uisa_model;

int main(int argc, char **argv) {
  const long n = argc > 1 ? atol(argv[1]) : 1000000;
  std::mt19937_64 g(argc > 2 ? atol(argv[2]) : 1);
  static const op_t ops[4] = {UISA_FSETHI, UISA_FCVT_X_L, UISA_FCVT_X_S, UISA_FCVT_X_D};
  Vfpu80_ld *t = new Vfpu80_ld;
  Machine m;
  long bad = 0, denorm = 0;
  for(long i = 0; i < n && bad < 20; i++) {
    const int f = 1 + g() % 3;
    uint64_t v = g();
    const int eb = f == 2 ? 8 : 11;
    const uint64_t em = ((1ull << eb) - 1) << (63 - eb);
    switch(g() % 6)
      {
      case 0: v &= ~em; break;
      case 1: v |= em; break;
      case 2: v &= em | 1ull << 63; break;
      case 3: v = (v & ~em) & (~0ull >> (g() & 63)); break;
      case 4: v = (uint64_t)((int64_t)v >> (g() & 63)); break;
      default: break;
      }
    if(f != 3) {
      v &= ~0ull << 32;
    }
    denorm += (v & em) == 0;
    m.F[3] = fx80::num_t();
    m.R[41] = (uint32_t)(v >> 32);
    m.R[42] = (uint32_t)v;
    uisa_fuop u = uisa_fuop();
    u.op = ops[f];
    u.rd = 3;
    u.rs1 = 41;
    u.rs2 = 42;
    m.fpop(u);
    t->fmt = f;
    t->d[0] = (uint32_t)v;
    t->d[1] = (uint32_t)(v >> 32);
    t->d[2] = g() & 0xffff;
    t->eval();
    const uint64_t ym = ((uint64_t)t->y[1] << 32) | t->y[0];
    if(ym != m.F[3].m || t->y[2] != m.F[3].se) {
      printf("%s %016llx: %04x.%016llx/%04x.%016llx (rtl/model)\n", OPS[u.op].mnem, (unsigned long long)v, t->y[2], (unsigned long long)ym,
             m.F[3].se, (unsigned long long)m.F[3].m);
      bad++;
    }
  }
  printf("tb_ld: %ld ops, %ld failures; %ld with a zero exponent field\n", n, bad, denorm);
  return bad != 0;
}
