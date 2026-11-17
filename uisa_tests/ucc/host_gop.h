// Host implementations of the guest-op and guest-condition intrinsics the ucc
// programs here use (compiler/tests/host.h has the base ones), on uisa.h's
// gop_eval / gop_writeback with the flags in host::CCR (rdccr layout), so a
// program compiled natively follows the same semantics as the uisa ISS.
#ifndef UISA_TESTS_HOST_GOP_H
#define UISA_TESTS_HOST_GOP_H

#include <cstring>
#include "uisa.h"

namespace host_gop {
static inline const uisa::opinfo &info(const char *mnem) {
  for (unsigned i = 1; i < uisa::UISA_NUM_OPS; i++)
    if (std::strcmp(uisa::OPS[i].mnem, mnem) == 0) return uisa::OPS[i];
  throw host::Exit{-100};
}
// one guest op: a = rs1 (the old rd for a two-address form), b = rs2 / imm
static inline u32 run(const char *mnem, u32 a, u32 b) {
  const uisa::opinfo &o = info(mnem);
  const u32 f = host::CCR;
  const uisa::gop_out g = uisa::gop_eval(o.gfn, o.gsize_bits, a, b, f & 16, f & 8, f & 4, f & 2, f & 1);
  if (g.T) throw host::Exit{(int)g.T};
  if (o.flags_on) {
    u32 n = f;
    if (o.writes_nzvc) n = (n & 16) | (g.N << 3) | (g.Z << 2) | (g.V << 1) | g.C;
    if (o.writes_x) n = (n & 15) | (g.X << 4);
    host::CCR = n;
  }
  return uisa::gop_writeback(o.gform, o.gsize_bits, a, g.r);
}
static inline bool cond(unsigned c) {
  const u32 f = host::CCR;
  return uisa::guest_cond(c, f & 8, f & 4, f & 2, f & 1);
}
}  // namespace host_gop

// three-address (a, b), two-address (old rd, b), unary (b), compare (a, b)
#define HG_AB(name, mnem) static inline u32 name(u32 a, u32 b) { return host_gop::run(mnem, a, b); }
#define HG_B(name, mnem) static inline u32 name(u32 b) { return host_gop::run(mnem, 0, b); }
#define HG_CMP(name, mnem) static inline void name(u32 a, u32 b) { host_gop::run(mnem, a, b); }
HG_AB(__add_32, "add.32") HG_AB(__add_32_nf, "add.32.nf") HG_AB(__addx_32, "addx.32")
HG_AB(__sub_32, "sub.32") HG_AB(__subx_32, "subx.32") HG_AB(__add_8, "add.8") HG_AB(__addx_16, "addx.16")
HG_AB(__sub_8z, "sub.8z") HG_B(__neg_16z, "neg.16z") HG_CMP(__cmp_16, "cmp.16") HG_CMP(__cmpi_8, "cmpi.8")
HG_AB(__lsl_32, "lsl.32") HG_AB(__roxl_32, "roxl.32") HG_AB(__roxr_16z, "roxr.16z") HG_AB(__asr_8z, "asr.8z")
HG_AB(__rol_16z, "rol.16z") HG_AB(__abcd_8, "abcd.8") HG_AB(__sbcd_8, "sbcd.8") HG_B(__nbcd_8z, "nbcd.8z")
HG_AB(__mulu_16, "mulu.16") HG_AB(__muls_32, "muls.32") HG_AB(__divu_16, "divu.16") HG_AB(__divs_32, "divs.32")
HG_CMP(__btst_32, "btst.32") HG_AB(__bchg_32, "bchg.32") HG_AB(__addx_8z, "addx.8z")
#undef HG_AB
#undef HG_B
#undef HG_CMP
// sel.<c> / s.<c> (guest condition codes, spec guest_conds)
static inline u32 __sel_lt(u32 a, u32 b) { return host_gop::cond(13) ? a : b; }
static inline u32 __sel_eq(u32 a, u32 b) { return host_gop::cond(7) ? a : b; }
static inline u32 __s_hi() { return host_gop::cond(2) ? 0xffffffffu : 0; }
static inline u32 __s_cs() { return host_gop::cond(5) ? 0xffffffffu : 0; }
static inline u32 __s_eq() { return host_gop::cond(7) ? 0xffffffffu : 0; }

#endif
