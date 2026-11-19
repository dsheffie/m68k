/* The 68k reference CPU for the --m68k co-sim and the 68k program generator:
 * q800sim's 68040 interpreter (~/code/q800sim cpu.cc, ops.cc, fpu.cc,
 * disasm.cc, built from that tree by the Makefile).  Its state_t / bus_t
 * names collide with this tree's, so they stay behind this interface (the
 * q800sim objects are compiled with those names renamed, Makefile Q8_FLAGS).
 *
 * Memory is the harness's, through m68k_bus (physical addresses: the
 * reference runs with translation off and no TTRs, as the core). */
#ifndef __m68k_ref_hh__
#define __m68k_ref_hh__

#include <cstdint>
#include <string>

class m68k_bus {
public:
  virtual ~m68k_bus() {}
  /* size 1, 2 or 4, any alignment; false = bus error */
  virtual bool read(uint32_t pa, int size, uint32_t &v) = 0;
  virtual bool write(uint32_t pa, int size, uint32_t v) = 0;
};

class m68k_ref {
public:
  /* reset state but for the pc: supervisor, interrupts masked (SR 0x2700),
   * VBR 0, TC / TTRs 0, every data and address register 0 */
  m68k_ref(m68k_bus *bus, uint32_t pc);
  m68k_ref(const m68k_ref &o);
  m68k_ref &operator=(const m68k_ref &o);
  ~m68k_ref();
  void set_bus(m68k_bus *bus);
  /* one instruction (or exception) */
  void step();
  uint32_t d(int i) const;
  uint32_t a(int i) const;
  uint32_t pc() const;
  uint16_t sr() const;
  bool halted() const;
  /* the uisa CSR copies of the control registers (uisa_shadow.h UISA_CTL_*
   * order: VBR SFC DFC CACR TC ITT0 ITT1 DTT0 DTT1 MMUSR URP SRP USP ISP MSP) */
  uint32_t ctl(int i) const;
  /* the CACR (the core's reset value is ooo_core --cacr: its data cache on) */
  void set_cacr(uint32_t v);
  /* S5, the checker's point-of-no-return probe (top.cc): the registers and
   * the CCR of a copy set from the RTL's mid-instruction state */
  void set_d(int i, uint32_t v);
  void set_a(int i, uint32_t v);
  void set_ccr(uint32_t ccr);
  /* S6, the checker's interrupts (top.cc): the level the bus presents
   * (q800sim's irq_level: autovectored), 0 for none */
  void set_irq(int level);
  std::string disasm(uint32_t addr);
private:
  struct impl;
  impl *p;
};

#endif
