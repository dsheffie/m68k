/* m68k_ref.hh: q800sim's interpreter behind a tree-neutral interface.  Built
 * with the Makefile's Q8_FLAGS, as q800sim's own objects (the renamed
 * state_t / bus_t). */
#include "m68k_ref.hh"
#include "cpu.hh"   /* q800sim */

namespace {
class bus_adapter : public bus_t {
public:
  m68k_bus *b = nullptr;
  bool read(uint32_t pa, int size, uint32_t &v) override { return b->read(pa, size, v); }
  bool write(uint32_t pa, int size, uint32_t v) override { return b->write(pa, size, v); }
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
