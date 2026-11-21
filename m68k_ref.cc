/* m68k_ref.hh: q800sim's interpreter behind a tree-neutral interface.  Built
 * with the Makefile's Q8_FLAGS, as q800sim's own objects (the renamed
 * state_t / bus_t). */
#include "m68k_ref.hh"
#include <cstring>
#include <type_traits>
#include <vector>
#include "cpu_int.hh"   /* q800sim (cpu.hh, and mmu_translate) */

namespace {
class bus_adapter : public bus_t {
public:
  m68k_bus *b = nullptr;
  bool read(uint32_t pa, int size, uint32_t &v) override { return b->read(pa, size, v); }
  bool write(uint32_t pa, int size, uint32_t v) override { return b->write(pa, size, v); }
  bool walk_write(uint32_t pa, int size, uint32_t v) override { return b->walk_write(pa, size, v); }
  int level = 0;
  int irq_level() override { return level; }
};
}  // namespace

struct m68k_ref::impl {
  state_t s;
  bus_adapter bus;
};

m68k_ref::m68k_ref(m68k_bus *bus, uint32_t pc) : p(new impl) {
  p->bus.b = bus;
  p->s.bus = &p->bus;
  p->s.sr = SR_S | SR_I;
  p->s.pc = pc;
}
m68k_ref::m68k_ref(const m68k_ref &o) : p(new impl(*o.p)) {
  p->s.bus = &p->bus;
}
m68k_ref &m68k_ref::operator=(const m68k_ref &o) {
  if(this != &o) {
    *p = *o.p;
    p->s.bus = &p->bus;
  }
  return *this;
}
m68k_ref::~m68k_ref() { delete p; }
void m68k_ref::set_bus(m68k_bus *bus) { p->bus.b = bus; }
void m68k_ref::step() { p->s.step(); }
uint32_t m68k_ref::d(int i) const { return p->s.d[i & 7]; }
uint32_t m68k_ref::a(int i) const { return p->s.a[i & 7]; }
uint32_t m68k_ref::pc() const { return p->s.pc; }
uint16_t m68k_ref::sr() const { return p->s.sr; }
bool m68k_ref::halted() const { return p->s.halted; }
uint32_t m68k_ref::ctl(int i) const {
  const state_t &s = p->s;
  switch(i) {
  case 0: return s.vbr;
  case 1: return s.sfc;
  case 2: return s.dfc;
  case 3: return s.cacr;
  case 4: return s.tc;
  case 5: return s.itt0;
  case 6: return s.itt1;
  case 7: return s.dtt0;
  case 8: return s.dtt1;
  case 9: return s.mmusr;
  case 10: return s.urp;
  case 11: return s.srp;
  case 12: return s.usp;
  case 13: return s.isp;
  case 14: return s.msp;
  default: return 0;
  }
}
void m68k_ref::set_cacr(uint32_t v) { p->s.cacr = v; }
void m68k_ref::set_d(int i, uint32_t v) { p->s.d[i & 7] = v; }
void m68k_ref::set_a(int i, uint32_t v) { p->s.a[i & 7] = v; }
void m68k_ref::set_irq(int level) { p->bus.level = level; }
void m68k_ref::set_ccr(uint32_t ccr) { p->s.sr = static_cast<uint16_t>((p->s.sr & 0xffe0u) | (ccr & 0x1fu)); }
std::string m68k_ref::disasm(uint32_t addr) { return p->s.disasm(addr); }
void *m68k_ref::q8_state() { return &p->s; }
uint64_t m68k_ref::icnt() const { return p->s.icnt; }
bool m68k_ref::translate(int fc, uint32_t va, bool write, bool probe, uint32_t &mmusr, uint32_t &pa) {
  mmusr = 0;
  pa = 0;
  return mmu_translate(p->s, va, write, fc & 7, pa, probe, &mmusr);
}
bool m68k_ref::walk(m68k_bus *bus, uint32_t tc, uint32_t urp, uint32_t srp, int fc, uint32_t va, bool write,
		    bool probe, uint32_t &mmusr, uint32_t &pa) {
  static impl *w = nullptr;
  if(w == nullptr) {
    w = new impl;
    w->s.bus = &w->bus;
  }
  w->bus.b = bus;
  w->s.tc = tc;
  w->s.urp = urp;
  w->s.srp = srp;
  w->s.itt0 = w->s.itt1 = w->s.dtt0 = w->s.dtt1 = 0;
  mmusr = 0;
  pa = 0;
  return mmu_translate(w->s, va, write, fc & 7, pa, probe, &mmusr);
}
/* B8: q800sim's checkpoint stream protocol (state_t::ckpt names each field
 * with io(x)) over a byte vector: out, then in */
namespace {
struct vec_out {
  std::vector<uint8_t> b;
  template <class T> void io(T &v) {
    static_assert(std::is_trivially_copyable<T>::value, "a plain field");
    const uint8_t *q = reinterpret_cast<const uint8_t *>(&v);
    b.insert(b.end(), q, q + sizeof v);
  }
};
struct vec_in {
  const std::vector<uint8_t> &b;
  size_t at = 0;
  template <class T> void io(T &v) {
    static_assert(std::is_trivially_copyable<T>::value, "a plain field");
    memcpy(&v, b.data() + at, sizeof v);
    at += sizeof v;
  }
};
}  // namespace
void m68k_ref::set_q8_state(const void *q8_state) {
  state_t &src = *const_cast<state_t *>(static_cast<const state_t *>(q8_state));
  vec_out o;
  src.ckpt(o);
  vec_in in{o.b};
  p->s.ckpt(in);
  p->s.tlb_flush();
}
bool m68k_ref::stopped() const { return p->s.stopped; }
uint32_t m68k_ref::fpcr() const { return p->s.fpcr; }
/* FP1: the FPU state (q800sim's 80-bit registers, FPSR, FPIAR, fpu_null) */
uint32_t m68k_ref::fpsr() const { return p->s.fpsr; }
uint32_t m68k_ref::fpiar() const { return p->s.fpiar; }
bool m68k_ref::fpu_null() const { return p->s.fpu_null; }
void m68k_ref::fp(int i, uint16_t &se, uint64_t &m) const {
  se = p->s.fp[i & 7].se;
  m = p->s.fp[i & 7].m;
}
void m68k_ref::set_fp(int i, uint16_t se, uint64_t m) {
  p->s.fp[i & 7].se = se;
  p->s.fp[i & 7].m = m;
}
void m68k_ref::set_fpu(uint32_t fpcr, uint32_t fpsr, uint32_t fpiar, bool fpu_null) {
  p->s.fpcr = fpcr;
  p->s.fpsr = fpsr;
  p->s.fpiar = fpiar;
  p->s.fpu_null = fpu_null;
}
