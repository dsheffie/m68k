/* m68k_board.hh: q800sim's q800_t behind a tree-neutral interface.  Built
 * with the Makefile's Q8_FLAGS, as q800sim's own objects (the renamed
 * state_t / bus_t / esp_t / escc_t / scsi_dev_t). */
#include "m68k_board.hh"
#include "m68k_ref.hh"
#include "q800.hh"   /* q800sim */

struct m68k_board::impl {
  /* q800_t reads cpu->icnt (its clock) and cpu->pc (its logs); until the
   * reference is attached it points at a stand-in at instruction 0 */
  state_t idle_cpu;
  q800_t m;
  impl(uint32_t ram_mb, uint32_t rtc) : m(&idle_cpu, ram_mb, rtc) {}
};

m68k_board::m68k_board(uint32_t ram_mb, uint32_t rtc_seconds) : p(new impl(ram_mb, rtc_seconds)) {}
m68k_board::~m68k_board() { delete p; }
void m68k_board::set_cpu(m68k_ref *ref) { p->m.cpu = static_cast<state_t *>(ref->q8_state()); }
bool m68k_board::load_linux(const std::string &kernel, const std::string &initrd, const std::string &append) {
  return p->m.load_linux(kernel, initrd, append);
}
uint32_t m68k_board::ram_size() const { return p->m.ram_size; }
const uint8_t *m68k_board::ram() const { return p->m.ram; }
static uint32_t be32(const uint8_t *b) {
  return (static_cast<uint32_t>(b[0]) << 24) | (static_cast<uint32_t>(b[1]) << 16) | (static_cast<uint32_t>(b[2]) << 8) | b[3];
}
uint32_t m68k_board::reset_pc() const { return be32(p->m.ram + 4); }
uint32_t m68k_board::reset_sp() const { return be32(p->m.ram); }
bool m68k_board::is_rom(uint32_t pa) {
  return (pa >= ROM_BASE and pa - ROM_BASE < ROM_SIZE) or (pa >= ROM_ALIAS and pa - ROM_ALIAS < ROM_SIZE);
}
bool m68k_board::is_device(uint32_t pa) {
  if(pa < 0x40000000u or is_rom(pa)) {
    return false;
  }
  if(pa >= VRAM_BASE and pa - VRAM_BASE < VRAM_SIZE) {
    return false;
  }
  return true;
}
bool m68k_board::bytewise(uint32_t pa) {
  if(pa >= 0x50000000u and pa < 0x54000000u) {   /* q800.cc IO_BASE / IO_END, IO_SLICE 0x40000 */
    const uint32_t off = pa & 0x3ffffu;
    return not(off >= 0xa000 and off < 0xa100) and not(off >= 0x10100 and off < 0x10200);
  }
  return false;
}
bool m68k_board::read(uint32_t pa, int size, uint32_t &v) { return p->m.read(pa, size, v); }
bool m68k_board::write(uint32_t pa, int size, uint32_t v) { return p->m.write(pa, size, v); }
int m68k_board::irq_level() { return p->m.irq_level(); }
void m68k_board::idle_until_event() { p->m.idle_until_event(); }
void m68k_board::set_dma(std::function<void(uint32_t, void *, uint32_t, bool)> f) { p->m.sonic.dma = std::move(f); }
void m68k_board::set_trace_unmapped(bool on) { p->m.trace_unmapped = on; }
void m68k_board::set_on_tx(std::function<void(uint8_t)> f) { p->m.scc.on_tx = std::move(f); }
void m68k_board::console_in(const std::string &keys) {
  for(char ch : keys) {
    p->m.scc.console_in.push_back(static_cast<uint8_t>(ch));
  }
}
size_t m68k_board::console_pending() const { return p->m.scc.console_in.size(); }
bool m68k_board::restore(const std::string &path) {
  p->m.cpu = &p->idle_cpu;
  return p->m.restore_checkpoint(path);
}
void m68k_board::copy_cpu_to(m68k_ref *ref) { ref->set_q8_state(&p->idle_cpu); }
bool m68k_board::attach_scsi(int id, bool cdrom, const std::string &path) { return p->m.attach_scsi(id, cdrom, path); }
const uint8_t *m68k_board::vram() const { return p->m.vram.data(); }
/* (q800_t::dafb: a dafb_t with lut[768] in the Mac q800sim, a plain register
 * array in the Linux one) */
template <class D> static const uint8_t *clut_of(const D &d) { return d.lut; }
static const uint8_t *clut_of(const uint32_t (&)[0x400]) { return nullptr; }
const uint8_t *m68k_board::clut() const { return clut_of(p->m.dafb); }
const std::vector<uint8_t> &m68k_board::rom() const { return p->m.rom; }
bool m68k_board::set_rom(const std::vector<uint8_t> &image) {
  if(image.empty() or image.size() > ROM_SIZE) {
    return false;
  }
  p->m.rom = image;
  return true;
}
static_assert(m68k_board::VRAM_BASE == q800_t::VRAM_BASE and m68k_board::VRAM_SIZE == q800_t::VRAM_SIZE, "the VRAM window");
/* (q800.cc's ROM_BASE / ROM_ALIAS / ROM_SIZE are file-static there) */
