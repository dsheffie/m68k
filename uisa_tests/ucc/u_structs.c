// Structs by value through called and inline functions, 64-bit arithmetic,
// a run-time guest register index (rdg/wrg).
struct pt { u32 x; u32 y; };
struct box { pt lo; pt hi; };

pt padd(pt a, pt b) {
  pt r;
  r.x = a.x + b.x;
  r.y = a.y + b.y;
  return r;
}
inline u32 area(box b) { return (b.hi.x - b.lo.x) * (b.hi.y - b.lo.y); }
inline box grow(box b, u32 d) {
  b.lo.x -= d; b.lo.y -= d; b.hi.x += d; b.hi.y += d;
  return b;
}
u64 mac(u64 acc, u32 a, u32 b) { return acc + (u64)a * b; }
s64 smix(s64 a, s64 b) { return (a >> 7) - b * 3; }

entry void u_structs(void) {
  u32 a = __rdg(D0), b = __rdg(D1), c = __rdg(D2), d = __rdg(D3);
  pt p; p.x = a; p.y = b;
  pt q; q.x = c; q.y = d;
  pt s = padd(p, q);
  box bx; bx.lo = p; bx.hi = s;
  box g = grow(bx, 3);
  __wrg(D4, area(g) ^ area(bx));
  u64 acc = 0;
  for (u32 i = 0; i < 10; i++) acc = mac(acc, a + i, b ^ i);
  __wrg(D5, (u32)acc);
  __wrg(D6, (u32)(acc >> 32));
  s64 m = smix((s64)acc, (s64)(s32)c);
  __wrg(D7, (u32)m ^ (u32)(m >> 32));
  u64 q64 = acc / ((u64)(d | 1));
  __wrg(A3, (u32)q64 + (u32)(acc % 1000003));
  // a run-time index: the guest register named by the low bits of c
  u32 k = (c & 3) + 4;
  __wrg(k, __rdg(k) + s.x);
  __wrg(GPC, __next_pc());
  __gexit();
}
