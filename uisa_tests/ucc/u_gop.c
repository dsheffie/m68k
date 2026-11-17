// Guest-op intrinsics end to end (ucc -> the core): multi-precision add and
// subtract through X with sticky Z, sized merges and zero-fills, compares
// feeding sel / s, shifts and rotates through X, packed BCD, the guest
// multiplies and divides (no zero divisors), bit tests, rdccr / wrccr, and
// .nf ops between a flag writer and its reader.  Checked against the program
// compiled natively (ucc_prog.py, ucc/host_gop.h) and by the co-sim checker.
entry void u_gop(void) {
  u32 a = __rdg(D0), b = __rdg(D1), c = __rdg(D2), d = __rdg(D3);
  u32 acc = 0, ccrs = 0, bcd = 0;
  for (u32 i = 0; i < 48; i++) {
    // 64-bit {a, b} + {c, d} and {a, b} - {c, d}
    u32 lo = __add_32(b, d);
    u32 t = __add_32_nf(lo, i);          // no flags: X still the add's
    u32 hi = __addx_32(a, c);
    acc = acc ^ lo ^ (hi * 3) ^ t;
    u32 slo = __sub_32(b, d);
    u32 shi = __subx_32(a, c);
    ccrs = ccrs * 7 + __rdccr();
    acc = acc + (slo ^ shi);
    // sized forms: the merge keeps the upper bits, the zero-fill clears them
    u32 m = __add_8(a, b);
    m = __addx_16(m, c);
    u32 z = __sub_8z(m, d);
    u32 nz = __neg_16z(z);
    acc = acc ^ m ^ (z << 3) ^ nz;
    // compare and the guest conditions
    __cmp_16(a, b);
    u32 s1 = __sel_lt(a, b);
    u32 s2 = __s_hi();
    u32 s3 = __sel_eq(c, d);
    __cmpi_8(c, 7);
    acc = acc + s1 + (s2 & 0x55) + s3 + __s_cs();
    // shifts and rotates (X through roxl / roxr), counts from the data
    u32 k = i & 31;
    u32 sh = __lsl_32(a, k);
    u32 r1 = __roxl_32(sh, 3);
    u32 r2 = __roxr_16z(b, k);
    u32 r3 = __asr_8z(c, i & 7);
    u32 r4 = __rol_16z(d, k + 1);
    acc = acc ^ sh ^ r1 ^ r2 ^ r3 ^ r4;
    ccrs = ccrs * 7 + __rdccr();
    // packed BCD with X: two digit pairs
    u32 p = __abcd_8(bcd, (i * 0x11) & 0x99);
    u32 q = __sbcd_8(p, 0x19);
    bcd = __nbcd_8z(q);
    acc = acc + p + q;
    // multiply / divide: divisors made nonzero
    u32 mu = __mulu_16(a, b);
    u32 ms = __muls_32(c, i + 1);
    u32 dv = __divu_16(mu, (d & 0xff) | 1);
    u32 ds = __divs_32(ms, (s32)(i | 2) - 9);
    acc = acc ^ mu ^ ms ^ dv ^ ds;
    ccrs = ccrs * 7 + __rdccr();
    // bit ops
    __btst_32(a, k);
    u32 bz = __s_eq();
    u32 bc = __bchg_32(b, k);
    acc = acc + bz + bc;
    // flags round trip
    __wrccr((ccrs ^ i) & 31);
    u32 x = __addx_8z(a, b);
    acc = acc ^ x ^ __rdccr();
    a = a * 1103515245 + 12345 + (acc >> 7);
    b = b ^ (a >> 3) ^ hi;
    c = c + (acc << 1);
    d = d ^ (c >> 5) ^ shi;
  }
  __wrg(D4, acc);
  __wrg(D5, ccrs);
  __wrg(D6, bcd);
  __wrg(D7, __rdccr());
  __wrg(GPC, __next_pc());
  __gexit();
}
