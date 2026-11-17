// Loops, nested loops, a switch in a loop, gcd, collatz in 64 bits.
u32 gcd(u32 a, u32 b) {
  while (b != 0) {
    u32 t = a % b;
    a = b;
    b = t;
  }
  return a;
}

u32 collatz(u64 n) {
  u32 steps = 0;
  while (n != 1 && steps < 500) {
    if (n & 1) n = 3 * n + 1;
    else n = n >> 1;
    steps++;
  }
  return steps;
}

entry void u_loops(void) {
  u32 a = __rdg(D0), b = __rdg(D1), c = __rdg(D2);
  u32 s = 0;
  for (u32 i = 0; i < 12; i++)
    for (u32 j = i; j < 12; j++)
      s += (i * j) ^ (a >> (j & 7));
  __wrg(D3, s);
  u32 h = 5381;
  u32 x = b;
  for (u32 i = 0; i < 64; i++) {
    switch ((x >> 3) & 7) {
      case 0: h = h * 33 + i; break;
      case 1: h ^= x; break;
      case 2: h = (h << 5) | (h >> 27); break;
      case 3: h -= c;
      case 4: h += 7; break;
      case 5: h = ~h; break;
      default: h = h * 31; break;
    }
    x = x * 1103515245 + 12345;
  }
  __wrg(D4, h);
  __wrg(D5, gcd(a | 1, (b & 0xffff) | 1) + gcd(1071, 462));
  __wrg(D6, collatz((u64)(c & 0xffff) + 27) + collatz(97));
  u32 n = 0;
  u32 y = a ^ b;
  do { n += y & 1; y >>= 1; } while (y != 0);
  __wrg(D7, n);
  __wrg(GPC, __next_pc());
  __gexit();
}
