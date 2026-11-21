/* The 68k reference CPU for the --m68k co-sim and the 68k program generator:
 * q800sim's 68040 interpreter (~/code/q800sim cpu.cc, ops.cc, fpu.cc,
 * disasm.cc, built from that tree by the Makefile).  Its state_t / bus_t
 * names collide with this tree's, so they stay behind this interface (the
 * q800sim objects are compiled with those names renamed, Makefile Q8_FLAGS).
 *
 * Memory is the harness's, through m68k_bus (physical addresses).  The
 * reference's MMU is live (W1, FE68K.md "Milestone 2"): it resets with
 * translation off (TC 0) and no TTRs, as the core's CSRs, and translates as
 * soon as the program enables it; its table walks read through the bus and
 * write their U / M updates through m68k_bus::walk_write. */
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
  /* a used / modified bit update by the reference's table walk (q800sim's
   * bus_t::walk_write): an instruction's own stores never come here */
  virtual bool walk_write(uint32_t pa, int size, uint32_t v) { return write(pa, size, v); }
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
  /* W1: the reference's translation of va (q800sim cpu.cc mmu_translate):
   * fc the function code (1 user data, 2 user program, 5 supervisor data, 6
   * supervisor program), write / probe as there.  Returns false on a fault
   * (invalid, write-protected, supervisor-only, or a bus error in the walk).
   * mmusr gets the 68040 MMUSR mmu_translate computes (set before the S / WP
   * checks, so it describes a faulting page too: 0 for an invalid one), pa the
   * physical address when it succeeds.  probe = false sets U / M in the
   * tables (through m68k_bus::walk_write) as an access does; probe = true
   * (PTEST) writes nothing.  The reference's own ATC (q800sim's tlb) is not
   * consulted or filled. */
  bool translate(int fc, uint32_t va, bool write, bool probe, uint32_t &mmusr, uint32_t &pa);
  /* W3: the same table walk (q800sim's mmu_translate) on any bus with the
   * given TC / URP / SRP and no TTRs (the caller has found none matching):
   * the uisa ISS's walked probes (uisa_iss.hh) and the --walk-um checks
   * (top.cc).  probe = false writes U / M through bus->walk_write. */
  static bool walk(m68k_bus *bus, uint32_t tc, uint32_t urp, uint32_t srp, int fc, uint32_t va, bool write,
		   bool probe, uint32_t &mmusr, uint32_t &pa);
  /* B1: q800sim's CPU state (a q8_state_t *, opaque here), for the Quadra
   * 800 board (m68k_board.cc), whose time base is this CPU's instruction
   * count */
  void *q8_state();
  /* the instructions this CPU has completed (q800sim's icnt) */
  uint64_t icnt() const;
  /* B8 (--q800-restore): this CPU's state from q800sim's (a q8_state_t *, the
   * Quadra 800 board's stand-in CPU after q800_t::restore_checkpoint): every
   * field q800sim checkpoints (state_t::ckpt: the registers, SR, the control
   * and MMU registers, the FPU, stopped / halted, icnt, last_ipl), so the
   * instruction count continues; the reference's TLB starts empty */
  void set_q8_state(const void *q8_state);
  bool stopped() const;
  uint32_t fpcr() const;
  /* FP1: the FPU: FPSR, FPIAR, q800sim's fpu_null (FSAVE makes a null frame),
   * and FP register i's 80-bit image (sign and exponent se, explicit-integer
   * significand m) */
  uint32_t fpsr() const;
  uint32_t fpiar() const;
  bool fpu_null() const;
  void fp(int i, uint16_t &se, uint64_t &m) const;
  void set_fp(int i, uint16_t se, uint64_t m);
  void set_fpu(uint32_t fpcr, uint32_t fpsr, uint32_t fpiar, bool fpu_null);
private:
  struct impl;
  impl *p;
};

#endif
