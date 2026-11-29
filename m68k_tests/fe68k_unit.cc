/* fe68k_unit: the C++ 68k front end (fe68k.cc) driven alone through its DPI
 * entry points, for the paths the core does not reach (m68k_tests/run_m68k.py
 * runs it):
 *   rewind   a decode-queue clear with no restart while an instruction is
 *            partly handed over: the model must offer that instruction again
 *            from its first uop, with the same fields (in the core every
 *            be_dq_clear comes with a restart, which flushes the model first)
 *   restart  a restart while an instruction is partly handed over: nothing of
 *            it is offered again, delivery resumes at the restart pc
 *   long     (S5) a long flow's ICQ instructions (eoi on each, insn_end on
 *            the last, the instruction's pc on all, at most
 *            FE68K_FLOW_STORES stores in each); a clear inside it re-offers
 *            the current ICQ instruction; a restart inside it drops the rest
 * The harness is the fe_cxx.sv side: a FETCH_LAT fetch-port pipe over a
 * memory image, the lanes the model offers (read after each tick) and the
 * acks it decides. */
#include <map>
#include <array>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <functional>
#include <vector>

#include "fe68k.hh"
#include "uisa.h"
#include "uisa_millicode.inc"   /* MC_BASE, MC_EP_* */
#include "fe68k_mcsym.inc"      /* MC_SYM_* */

extern "C" void fe68k_tick(int rst, int ack0, int ack1, int dq_clear, int dec_active, int dec_hold,
			   int restart_valid, int restart_pc, int restart_mc, int exc_req, int exc_pc, int exc_upc, int irq_level,
			   int inv_valid, int inv_op, int inv_addr, int rsp_valid, int rsp_tag,
			   int rsp_addr, int rsp_w0, int rsp_w1, int rsp_w2, int rsp_w3,
			   int br_valid, int br_pc, int br_target, int br_took, int br_type, int br_fault,
			   int br_bpu_idx);
extern "C" int fe68k_out(int idx);
/* F1: the L1I is the RTL's (l1i68k.sv); here every lookup misses, so each
 * line comes over the fill pipe below */
extern "C" void fe68k_bp_self();
extern "C" void fe68k_l1i_rsp(int hit, int w0, int w1, int w2, int w3, int evict, int inv_n, int drop_n, int tr, int pa);

namespace {

const int FETCH_LAT = 4;
std::vector<uint8_t> mem(1 << 20, 0);
int fails = 0;

void put16(uint32_t a, uint16_t v) {
  mem[a] = static_cast<uint8_t>(v >> 8);
  mem[a + 1] = static_cast<uint8_t>(v);
}
uint32_t word(uint32_t a) {
  return (static_cast<uint32_t>(mem[a]) << 24) | (mem[a + 1] << 16) | (mem[a + 2] << 8) | mem[a + 3];
}

struct lane {
  bool valid;
  int op, rd, rs1, rs2;
  uint32_t imm, pc, npc;
  bool eoi;
  bool mc = false, end = false, pred = false;
  uint32_t ptgt = 0;
  bool operator==(const lane &o) const {
    return valid == o.valid and op == o.op and rd == o.rd and rs1 == o.rs1 and rs2 == o.rs2 and imm == o.imm and
      pc == o.pc and npc == o.npc and eoi == o.eoi;
  }
};

struct harness {
  struct req {
    int tag;
    uint32_t addr;
    int due;
  };
  std::deque<req> pipe;
  int cyc = 0;
  lane l[2];
  /* S6 inputs, held: a trap at exc_pc (one tick), the interrupt level, an
   * I-cache invalidate request */
  int exc_req = 0, exc_pc = 0, irq_level = 0, inv_valid = 0, inv_op = 0;
  uint32_t inv_addr = 0;
  /* F1: a stand-in for the RTL L1I (l1i68k.sv): the lines fills brought
   * (their words then: a later store is not seen until an invalidate),
   * answering last tick's lookup; an invalidate drops lines (unbounded:
   * no replacement) */
  std::map<uint32_t, std::array<uint32_t, 4>> l1i;
  bool lk_valid = false;
  uint32_t lk_pa = 0;

  void tick(bool rst, bool ack0, bool ack1, bool clear, bool restart, uint32_t rpc, bool rmc = false) {
    int rv = 0, rtag = 0;
    uint32_t raddr = 0, w[4] = {0, 0, 0, 0};
    if(not pipe.empty() and pipe.front().due <= cyc) {
      rv = 1;
      rtag = pipe.front().tag;
      raddr = pipe.front().addr;
      for(int k = 0; k < 4; k++) w[k] = word(raddr + 4 * static_cast<uint32_t>(k));
      pipe.pop_front();
    }
    if(inv_valid) {
      for(auto it = l1i.begin(); it != l1i.end();) {
	const bool hit = (inv_op == 2) or (inv_op == 1 and (it->first >> 12) == (inv_addr >> 12)) or
			 (inv_op == 0 and it->first == (inv_addr & ~15u));
	it = hit ? l1i.erase(it) : std::next(it);
      }
    }
    {
      const auto it = lk_valid ? l1i.find(lk_pa) : l1i.end();
      const bool hit = it != l1i.end();
      fe68k_l1i_rsp(hit ? 1 : 0, hit ? static_cast<int>(it->second[0]) : 0, hit ? static_cast<int>(it->second[1]) : 0,
		    hit ? static_cast<int>(it->second[2]) : 0, hit ? static_cast<int>(it->second[3]) : 0, 0, 0, 0,
		    lk_valid ? 3 : 0, static_cast<int>(lk_pa));   /* (TC.E clear: untranslated, PA = VA) */
      fe68k_bp_self();   /* (F3c: no bp68k here: the model's shadow answers) */
    }
    if(rv) {
      l1i[raddr] = {w[0], w[1], w[2], w[3]};
    }
    fe68k_tick(rst, ack0, ack1, clear, 1, 0, restart, static_cast<int>(rpc), rmc ? 1 : 0, exc_req, exc_pc, 0, irq_level,
	       inv_valid, inv_op, static_cast<int>(inv_addr), rv, rtag, static_cast<int>(raddr),
	       static_cast<int>(w[0]), static_cast<int>(w[1]), static_cast<int>(w[2]), static_cast<int>(w[3]), 0, 0,
	       0, 0, 0, 0, 0);
    lk_valid = fe68k_out(44) != 0;
    lk_pa = static_cast<uint32_t>(fe68k_out(45));
    if(fe68k_out(34)) {
      pipe.push_back(req{fe68k_out(35), static_cast<uint32_t>(fe68k_out(36)), cyc + FETCH_LAT});
    }
    for(int i = 0; i < 2; i++) {
      l[i].valid = fe68k_out(16 * i + 0) != 0;
      l[i].op = fe68k_out(16 * i + 1);
      l[i].rd = fe68k_out(16 * i + 2);
      l[i].rs1 = fe68k_out(16 * i + 3);
      l[i].rs2 = fe68k_out(16 * i + 4);
      l[i].imm = static_cast<uint32_t>(fe68k_out(16 * i + 5));
      l[i].pc = static_cast<uint32_t>(fe68k_out(16 * i + 6));
      l[i].npc = static_cast<uint32_t>(fe68k_out(16 * i + 7));
      l[i].eoi = fe68k_out(16 * i + 8) != 0;
      l[i].pred = fe68k_out(16 * i + 9) != 0;
      l[i].ptgt = static_cast<uint32_t>(fe68k_out(16 * i + 10));
      l[i].mc = fe68k_out(16 * i + 12) != 0;
      l[i].end = fe68k_out(16 * i + 13) != 0;
    }
    ++cyc;
  }
  /* idle until lane 0 offers the first uop of the instruction at pc */
  bool wait_for(uint32_t pc, bool take_others) {
    for(int i = 0; i < 200; i++) {
      if(l[0].valid and l[0].pc == pc) {
	return true;
      }
      /* take whole earlier instructions, a lane at a time */
      tick(false, take_others and l[0].valid, false, false, false, 0);
    }
    return false;
  }
};

void check(bool c, const char *what) {
  printf("%s %s\n", c ? "ok  " : "FAIL", what);
  fails += c ? 0 : 1;
}

}  // namespace

int main() {
  const uint32_t base = 0x10000;
  /* moveq #1,d0 ; add.l d0,(a0) (ld, add, st: three uops) ; moveq #2,d1 ;
   * bsr.b +2 (addi x31, st.32.pre.gd, jal) ; nop ; moveq #3,d2 ; bkpt #0 */
  const uint16_t prog[] = {0x7001, 0xd190, 0x7202, 0x6102, 0x4e71, 0x7403, 0x4848, 0x4848};
  for(size_t i = 0; i < sizeof prog / 2; i++) put16(base + 2 * static_cast<uint32_t>(i), prog[i]);

  for(int scenario = 0; scenario < 2; scenario++) {
    harness h;
    h.tick(true, false, false, false, false, 0);
    h.tick(false, false, false, false, true, base);   /* the reset restart */
    /* the three-uop add.l at base + 2 */
    if(not h.wait_for(base + 2, true)) {
      check(false, "the add.l reaches lane 0");
      continue;
    }
    const lane first = h.l[0], second = h.l[1];
    check(not first.eoi and first.op != 0, "lane 0 holds the add.l's first uop");
    /* the queue takes lane 0 only: one uop of three handed over */
    h.tick(false, true, false, false, false, 0);
    check(h.l[0].pc == base + 2 and h.l[0] == second, "its second uop follows");
    if(scenario == 0) {
      /* the queue is cleared with no restart: the add.l comes again, whole */
      const uint64_t rw = fe68k::stats().rewinds;
      h.tick(false, false, false, true, false, 0);
      check(fe68k::stats().rewinds == rw + 1, "rewind counted");
      check(h.l[0] == first, "after the clear lane 0 offers the add.l's first uop again");
      check(h.l[1] == second, "and lane 1 its second");
      /* take the rest a lane at a time and collect what goes */
      std::vector<lane> got;
      for(int i = 0; i < 60 and (got.empty() or got.back().pc != base + 12); i++) {
	if(h.l[0].valid) {
	  got.push_back(h.l[0]);
	}
	h.tick(false, h.l[0].valid, false, false, false, 0);
      }
      int n_add = 0;
      for(const lane &x : got) n_add += (x.pc == base + 2) ? 1 : 0;
      check(n_add == 3 and got[0] == first, "the add.l's three uops are handed over once each, in order");
      bool bsr_ok = false;
      for(size_t i = 0; i + 2 < got.size(); i++) {
	if(got[i].pc == base + 6 and got[i].op == uisa::UISA_ADDI and got[i].rd == 31 and got[i].imm == base + 8 and
	   got[i + 1].op == uisa::UISA_ST_32_PRE_GD and got[i + 1].rs2 == 31 and got[i + 2].op == uisa::UISA_JAL and
	   got[i + 2].imm == 4 and got[i + 2].eoi) {
	  bsr_ok = true;
	}
      }
      check(bsr_ok, "bsr.b lowers to addi x31, x0, pc + 2 ; st.32.pre.gd x31, -4(a7) ; jal x0, 4");
      check(fe68k::stats().rewound_acked == 1, "the re-offered uop was taken again (rewound_acked)");
    }
    else {
      /* a restart at the moveq #2: nothing of the add.l comes again */
      h.tick(false, false, false, true, true, base + 4);
      bool ok = h.wait_for(base + 4, false);
      check(ok and h.l[0].pc == base + 4, "after a restart lane 0 offers the restart pc's instruction");
    }
  }
  /* millicode (S4): moveq #1,d0 ; move #4,ccr (millicode move_sr: to_ccr) ;
   * moveq #2,d1 ; bkpt */
  {
    const uint32_t mb = 0x20000;
    const uint16_t mp[] = {0x7001, 0x44fc, 0x0004, 0x7202, 0x4848, 0x4848};
    for(size_t i = 0; i < sizeof mp / 2; i++) put16(mb + 2 * static_cast<uint32_t>(i), mp[i]);
    harness h;
    h.tick(true, false, false, false, false, 0);
    h.tick(false, false, false, false, true, mb);
    h.tick(false, false, false, false, false, 0);
    bool ok = h.wait_for(mb + 2, true);
    /* the entry sequence: five addi at the instruction's pc, eoi on the last */
    std::vector<lane> entry;
    for(int i = 0; i < 40 and entry.size() < 5; i++) {
      if(h.l[0].valid) entry.push_back(h.l[0]);
      h.tick(false, h.l[0].valid, false, false, false, 0);
    }
    const uint32_t want[5] = {0x44fc, 0x00047202, 0x48484848, mb + 6, mb + 2};
    const int regs[5] = {1, 2, 3, 4, 48};
    for(int k = 0; k < 5 and ok; k++) {
      ok = entry[k].pc == mb + 2 and entry[k].op == uisa::UISA_ADDI and entry[k].rd == regs[k] and
	entry[k].imm == want[k] and entry[k].eoi == (k == 4) and not entry[k].mc and not entry[k].end;
    }
    check(ok, "a millicode instruction's entry sequence: x1-x4 and gpc, one ICQ flow at its pc");
    check(h.l[0].valid and h.l[0].mc and h.l[0].pc == 0 /* move_sr, MC_ENTRY */, "then the routine's first word, mc set");
    /* a restart into the routine (mc), held for three cycles: taken once */
    const uint32_t rp = h.l[0].pc + 4;
    h.tick(false, false, false, true, true, rp, true);
    h.tick(false, false, false, false, true, rp, true);
    const lane first = h.l[0];
    h.tick(false, first.valid, false, false, true, rp, true);   /* still held: the queue takes the first uop */
    check(first.valid and first.mc and first.pc == rp, "a millicode restart resumes the routine at its pc");
    check(not(h.l[0].valid and h.l[0].pc == rp), "a restart held past its ack is taken once");
    /* run to the gexit: an indirect jump through gpc, insn_end, predicted to the fall-through */
    lane gx{};
    for(int i = 0; i < 100; i++) {
      if(h.l[0].valid and h.l[0].end) {
	gx = h.l[0];
	break;
      }
      h.tick(false, h.l[0].valid, false, false, false, 0);
    }
    check(gx.valid and gx.mc and gx.op == uisa::UISA_GJR and gx.rs1 == 48 and gx.pred and gx.ptgt == mb + 6,
	  "gexit: gjr gpc with insn_end, predicted to the instruction's fall-through");
    h.tick(false, true, false, false, false, 0);
    check(h.wait_for(mb + 6, false) and not h.l[0].mc, "then the 68k stream at the fall-through");
  }
  /* a long flow (S5): moveq #1,d0 ; movem.l d0-d7/a0-a7,(a0) (16 stores,
   * cut at FE68K_FLOW_STORES) ; moveq #2,d1 ; bkpt */
  {
    const uint32_t lb = 0x30000;
    const uint16_t lp[] = {0x7001, 0x48d0, 0xffff, 0x7202, 0x4848, 0x4848};
    for(size_t i = 0; i < sizeof lp / 2; i++) put16(lb + 2 * static_cast<uint32_t>(i), lp[i]);
    for(int scenario = 0; scenario < 3; scenario++) {
      harness h;
      h.tick(true, false, false, false, false, 0);
      h.tick(false, false, false, false, true, lb);
      bool ok = h.wait_for(lb + 2, true);
      std::vector<lane> got;
      int chunks = 0;
      for(int i = 0; i < 200 and ok and (got.empty() or not got.back().end); i++) {
	if(h.l[0].valid) {
	  got.push_back(h.l[0]);
	  chunks += h.l[0].eoi ? 1 : 0;
	}
	if(scenario == 1 and chunks == 1 and got.back().eoi) {
	  /* a clear with no restart after the first ICQ instruction went and
	   * one uop of the second: the second is offered again from its first */
	  h.tick(false, true, false, false, false, 0);
	  const lane second_first = got.back();
	  h.tick(false, true, false, false, false, 0);
	  h.tick(false, false, false, true, false, 0);
	  (void)second_first;
	  check(h.l[0].valid and h.l[0].pc == lb + 2 and h.l[0].op == uisa::UISA_ST_32_GD and h.l[0].imm == 4 * 6,
		"a clear inside a long flow re-offers its current ICQ instruction from its first uop");
	  break;
	}
	if(scenario == 2 and chunks == 1 and got.back().eoi) {
	  /* a restart inside the long flow: the sequencer's rest is dropped */
	  h.tick(false, true, false, true, true, lb + 6);
	  check(h.wait_for(lb + 6, false) and h.l[0].pc == lb + 6, "a restart inside a long flow drops the rest of it");
	  break;
	}
	h.tick(false, h.l[0].valid, false, false, false, 0);
      }
      if(scenario == 0) {
	bool same_pc = true, no_end = true, eoi_ok = true;
	int stores = 0, run = 0;
	for(size_t k = 0; k < got.size(); k++) {
	  same_pc = same_pc and got[k].pc == lb + 2 and got[k].npc == lb + 6 and not got[k].mc;
	  no_end = no_end and (got[k].end == (k + 1 == got.size()));
	  stores += (got[k].op == uisa::UISA_ST_32_GD) ? 1 : 0;
	  run += (got[k].op == uisa::UISA_ST_32_GD) ? 1 : 0;
	  eoi_ok = eoi_ok and run <= 6;
	  if(got[k].eoi) run = 0;
	}
	check(ok and stores == 16 and chunks == 3, "movem.l of 16 registers: 16 stores in 3 ICQ instructions");
	check(same_pc and no_end, "every uop at the instruction's pc / npc, insn_end on the last only");
	check(eoi_ok, "at most FE68K_FLOW_STORES stores in one ICQ instruction");
	check(fe68k::icq_count(lb + 2) == 3, "icq_count reports the instruction's ICQ instructions");
	check(h.wait_for(lb + 6, false), "then the next instruction");
      }
    }
  }
  /* ---- S6 ---- */
  /* collect lane 0's uops (taking each) until pred(lane) or n ticks */
  auto collect = [](harness &h, int n, const std::function<bool(const lane &)> &until) {
    std::vector<lane> got;
    for(int i = 0; i < n; i++) {
      if(h.l[0].valid) {
	got.push_back(h.l[0]);
	if(until(h.l[0])) {
	  break;
	}
      }
      h.tick(false, h.l[0].valid, false, false, false, 0);
    }
    return got;
  };
  const uint32_t exc_ep = MC_BASE + static_cast<uint32_t>(MC_EP_EXCEPTION);
  /* TRAP #3: the trap routine's gfaultr lowered to the exception entry */
  {
    const uint32_t tb = 0x40000;
    const uint16_t tp[] = {0x7001, 0x4e43, 0x7202, 0x4848, 0x4848, 0x4848};
    for(size_t i = 0; i < sizeof tp / 2; i++) put16(tb + 2 * static_cast<uint32_t>(i), tp[i]);
    harness h;
    h.tick(true, false, false, false, false, 0);
    h.tick(false, false, false, false, true, tb);
    h.wait_for(tb + 2, true);
    const std::vector<lane> got = collect(h, 200, [&](const lane &x) { return x.mc and x.pc == exc_ep; });
    bool lowered = false;
    for(size_t k = 0; k + 4 < got.size(); k++) {
      const lane *u = &got[k];
      if(u[0].mc and u[0].op == uisa::UISA_ADD and u[0].rd == 1 and u[0].rs2 == 0 and not u[0].eoi and
	 u[1].op == uisa::UISA_ADD and u[1].rd == 2 and u[1].rs1 == 48 and not u[1].eoi and
	 u[2].op == uisa::UISA_ADDI and u[2].rd == 3 and u[2].imm == tb + 2 and not u[2].eoi and
	 u[3].op == uisa::UISA_JAL and u[3].rd == 0 and u[3].pc + u[3].imm == exc_ep and u[3].eoi and u[3].pred and
	 u[3].ptgt == exc_ep and u[0].pc == u[3].pc and u[4].mc and u[4].pc == exc_ep) {
	lowered = true;
      }
    }
    check(lowered, "gfaultr x5 lowers to add x1, x5 ; add x2, gpc ; addi x3, <pc> ; jal <exception>, one ICQ instruction");
  }
  /* an illegal opword: the exception entry at decode */
  {
    const uint32_t ib = 0x50000;
    const uint16_t ip[] = {0x7001, 0x0a3b, 0x7202, 0x4848, 0x4848, 0x4848};
    for(size_t i = 0; i < sizeof ip / 2; i++) put16(ib + 2 * static_cast<uint32_t>(i), ip[i]);
    harness h;
    h.tick(true, false, false, false, false, 0);
    h.tick(false, false, false, false, true, ib);
    h.wait_for(ib + 2, true);
    const std::vector<lane> got = collect(h, 60, [&](const lane &x) { return x.mc; });
    const bool ok = got.size() == 5 and got[0].op == uisa::UISA_ADDI and got[0].rd == 1 and got[0].imm == 4 and
		    got[1].rd == 2 and got[1].imm == ib + 2 and got[2].rd == 3 and got[2].imm == ib + 2 and
		    got[3].rd == 48 and got[3].imm == ib + 2 and got[3].eoi and not got[2].eoi and not got[3].end and
		    not got[0].mc and got[4].mc and got[4].pc == exc_ep;
    check(ok, "an illegal opword: x1 = 4, x2 = x3 = gpc = its pc (one ICQ instruction, not an instruction end), then the exception routine");
  }
  /* an interrupt pending while a long flow goes out: taken after it, never inside */
  {
    const uint32_t lb = 0x60000;
    const uint16_t lp[] = {0x7001, 0x48d0, 0xffff, 0x7202, 0x4848, 0x4848};
    for(size_t i = 0; i < sizeof lp / 2; i++) put16(lb + 2 * static_cast<uint32_t>(i), lp[i]);
    harness h;
    h.tick(true, false, false, false, false, 0);
    h.tick(false, false, false, false, true, lb);
    h.wait_for(lb + 2, true);
    h.tick(false, true, false, false, false, 0);   /* the movem's first uop goes */
    h.irq_level = 3;
    const std::vector<lane> got = collect(h, 200, [&](const lane &x) { return x.mc; });
    bool inside = false, after = false;
    for(size_t k = 0; k < got.size(); k++) {
      if(got[k].op == uisa::UISA_ADDI and got[k].rd == 1 and got[k].imm == 3) {
	after = (k > 0 and got[k - 1].end and got[k - 1].pc == lb + 2 and got[k].pc == lb + 6 and k + 3 < got.size() and
		 got[k + 1].rd == 2 and got[k + 1].imm == 24 + 3 and got[k + 2].rd == 48 and got[k + 2].imm == lb + 6 and
		 got[k + 2].eoi and got[k + 3].mc and got[k + 3].pc == MC_BASE + static_cast<uint32_t>(MC_EP_INTERRUPT));
      }
      if(got[k].pc == lb + 2 and k > 0 and got[k - 1].pc != lb + 2 and got[k - 1].pc != lb) {
	inside = true;
      }
    }
    h.irq_level = 0;
    check(after and not inside, "a pending interrupt (level 3) enters after the long flow's last ICQ instruction: x1 = 3, x2 = 27, gpc = the next pc");
  }
  /* the zero-divide assist: a trap reported at a DIVU.W runs it again as divw */
  {
    const uint32_t db = 0x70000;
    const uint16_t dp[] = {0x7001, 0x82c2, 0x7202, 0x4848, 0x4848, 0x4848};
    for(size_t i = 0; i < sizeof dp / 2; i++) put16(db + 2 * static_cast<uint32_t>(i), dp[i]);
    harness h;
    h.tick(true, false, false, false, false, 0);
    h.tick(false, false, false, false, true, db);
    h.wait_for(db + 2, true);
    const lane pla = h.l[0];
    h.exc_req = 1;
    h.exc_pc = static_cast<int>(db + 2);
    h.tick(false, false, false, false, false, 0);
    h.exc_req = 0;
    h.tick(false, false, false, true, true, db + 2);
    h.wait_for(db + 2, false);
    const std::vector<lane> got = collect(h, 60, [&](const lane &x) { return x.mc; });
    check(not pla.mc and pla.op != uisa::UISA_ADDI and got.size() == 6 and got[0].op == uisa::UISA_ADDI and
	  got[0].rd == 1 and got[0].imm == 0x82c2 and got.back().mc and got.back().pc == MC_SYM_divw,
	  "a trap at a PLA divide: the restart at it enters divw (the entry sequence, then the routine)");
  }
  /* the L1I: a line changed in memory runs stale until CINV of its line */
  {
    const uint32_t cb = 0x80100;
    const uint16_t cp[] = {0x7001, 0x7202, 0x7403, 0x4848, 0x4848, 0x4848};
    for(size_t i = 0; i < sizeof cp / 2; i++) put16(cb + 2 * static_cast<uint32_t>(i), cp[i]);
    harness h;
    h.tick(true, false, false, false, false, 0);
    h.tick(false, false, false, false, true, cb);
    h.wait_for(cb + 2, true);
    const uint32_t imm_old = h.l[0].imm;
    put16(cb + 2, 0x7277);   /* moveq #$77,d1: a store the L1I does not see */
    h.tick(false, false, false, true, true, cb + 2);
    h.wait_for(cb + 2, false);
    const bool stale = h.l[0].imm == imm_old;
    h.inv_valid = 1;
    h.inv_op = 0;
    h.inv_addr = cb + 2;
    bool acked = false;
    for(int i = 0; i < 4 and not acked; i++) {
      h.tick(false, false, false, false, false, 0);
      acked = fe68k_out(39) != 0;
    }
    h.inv_valid = 0;
    h.tick(false, false, false, false, false, 0);
    h.tick(false, false, false, true, true, cb + 2);
    h.wait_for(cb + 2, false);
    check(stale and acked and h.l[0].imm == 0x77, "a store to code is not seen until CINV of the line (then refetched with new predecode)");
  }
  printf("%s\n", fails ? "FE68K UNIT: FAIL" : "FE68K UNIT: PASS");
  return fails ? 1 : 0;
}
