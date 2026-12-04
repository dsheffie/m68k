/* The C++ 68k front end (fe_cxx.sv's model): the harness side of it.  The
 * DPI entry points (fe68k_tick, fe68k_out) are in fe68k.cc. */
#ifndef __fe68k_hh__
#define __fe68k_hh__

#include <cstdint>
#include <map>
#include <string>

namespace fe68k {

/* where the front end stopped delivering: an instruction outside the slice
 * (delivered as an illegal uop at its pc, so the core stops there), or the
 * end opword (a halt uop).  The last one delivered: a stop on a wrong path is
 * replaced by the right path's. */
struct stop_info {
  bool valid = false;
  bool halt = false;      /* the end opword */
  uint32_t pc = 0;
  bool mc = false;        /* pc is a millicode address (a stop in a routine: gfault, brk) */
  uint32_t insn_pc = 0;   /* the 68k instruction (pc, or the routine's instruction) */
  uint16_t opword = 0;
  std::string why;
};
const stop_info &last_stop();

struct stats_t {
  uint64_t insns = 0;        /* 68k instructions delivered (whole) */
  uint64_t fuops = 0;        /* field uops delivered */
  uint64_t restarts = 0;
  uint64_t fetches = 0;      /* fetch-port lines requested */
  uint64_t jret_preds = 0;   /* RTSes predicted as jumps (fe68k.cc jret_t) */
  /* H2: the RTL's take against the model's: both; the RTL's only, by the
   * model's decode (fe68k.cc H2_WHY_*, then another pc); the model's only,
   * by the RTL's first reason (no pc, a restart, unknown, the pla bit, the
   * model owns it -- h2_own by H2_OWN_* --, no room, other) */
  uint64_t h2_rs[3] = {0};   /* (a restart's: a queue clear, its first cycle, its second) */
  uint64_t h2_bytes_short = 0, h2_queue_room = 0;   /* (of those: the model's run under 4 bytes; the model's queue with room in the raw queue) */
  uint64_t h3_takes = 0, h3_leaves = 0, h3_leave_run = 0, e1_entries = 0;
  uint64_t e2_rtl = 0, e2_model = 0;
  std::map<std::string, uint64_t> mc_left;
  std::map<std::string, uint64_t> other_why;   /* N8: routine words the model decodes, by why */
  uint64_t e3_words = 0, e3_leaves = 0, e3_miss[7] = {0};   /* E3: plain routine words the RTL took; the model's leaves */   /* E2: routine words from the RTL ROM's read, from the model's */   /* H3: the RTL's takes; the model's leaves (and the longest run at one pc) */
  uint64_t h2_both = 0, h2_rtl_only[8] = {0}, h2_model_only[7] = {0}, h2_own[7] = {0};
  uint64_t h1_checked = 0, h1_pla = 0, h1_miss = 0, h1_wrong = 0, h1_off = 0;   /* H1: the length ROM's pla bit */
  uint64_t gd_checked = 0, gd_unknown = 0, gd_wrong = 0, gd_multi = 0, gd_full = 0, gd_skip = 0, gd_win_wrong = 0;
  uint64_t dp_checked = 0, dp_wrong = 0, dp_how[8] = {0}, dp_ev[8] = {0};   /* D1: the decode pc */
  uint64_t vf_checked = 0, vf_wrong = 0, r3_rs_used = 0, r3_rs_fb = 0, r3_note_used = 0, r3_note_fb = 0;   /* R3: rec68k.sv's verify stage */
  uint64_t trn_checked = 0, trn_wrong = 0, trn_model = 0;   /* R2: trn68k.sv's training */
  uint64_t fr_max = 0, fr_stalls = 0, fr_occ = 0, fr_cycles = 0, fr_bad = 0;   /* R1: fetch68k.sv's record table */
  uint64_t gd_recs = 0, gd_preds = 0, gd_dtgts = 0, gd_rec_wrong = 0;   /* G2c: rec68k.sv's records */   /* G2a: gdec68k.sv's answers */
  uint64_t itp_preds = 0;
  /* M1: the millicode predictor's lookups the shadow checked (bp68k.sv mbp), and the
   * control words the model decoded first or second in a tick, in the looked-up
   * line: on the RTL's right line and history (its answer compared), or not */
  uint64_t mbp_checks = 0, mbp_words = 0, mbp_ok = 0, mbp_stale = 0;
  uint64_t m2_ctl[8] = {0};
  uint64_t m3_bx_known = 0, m3_bx_unknown = 0, m3_bx_rtl[2] = {0};
  uint64_t model_dec[6] = {0}; uint64_t slow_why[6] = {0}; uint64_t e1_why[5] = {0}; std::map<int, uint64_t> e1_mce; std::map<uint32_t, uint64_t> xsel_left;   /* N: the model's own 68k decodes (fe68k.cc tick) */   /* M3: decode's bx by register (and the RTL's takes: [1] known) */   /* M2: the control words the RTL took, by class (fe68k.cc MCC_*) */   /* fetch's lookups the indirect-target predictor answered (bp68k.sv) */
  uint64_t linea_pushes = 0; /* line-A entries that pushed the RAS */
  uint64_t nc_fetches = 0;   /* of them uncached (a cache-inhibited ITT or page) */
  uint64_t nc_fetch_buserrs = 0;   /* uncached fills answered with a bus error */
  uint64_t rewinds = 0;      /* partial instructions put back after a queue clear */
  uint64_t rewound_acked = 0;   /* uops of a put-back instruction the queue then took again */
  uint64_t resteers = 0;     /* decode redirected fetch (a branch fetch did not predict taken) */
  uint64_t bogus = 0;        /* fetch predictions decode found wrong (not a branch, mid-instruction) */
  /* retired branches by class (fe68k_scope.hh BC_*), and those the back end
   * found mispredicted (branch_fault) */
  uint64_t br[8] = {0};
  uint64_t br_mis[8] = {0};
  uint64_t br_fetch_pred[8] = {0};   /* retired with a fetch-time prediction (a BTB hit) */
  /* millicode (S4): instructions entered, uops delivered, restarts into a
   * routine, and its retired branches by class */
  uint64_t mc_insns = 0, mc_uops = 0, mc_restarts = 0;
  /* the millicode switch latency (set_mc_lat): ROM starts (an entry, an
   * exception or interrupt entry, a restart into a routine), the cycles a
   * start waited for the older uops ahead of it to be written, the cycles
   * it waited for the ROM after that, and the taken redirects inside a
   * routine with the cycles they waited */
  uint64_t mc_starts = 0, mc_head_wait = 0, mc_start_stall = 0, mc_taken = 0, mc_taken_stall = 0;
  uint64_t mc_br[8] = {0};
  uint64_t mc_br_mis[8] = {0};
  /* S5: 68k instructions delivered as more than one ICQ instruction (a long
   * flow), those ICQ instructions, and MOVEMs decoded */
  uint64_t long_insns = 0, long_chunks = 0, movem_insns = 0;
  /* S6: exceptions raised at decode (an illegal opword, unimplemented line
   * F, MOVEM with an illegal mode), gfault / gfaultr lowered to the
   * exception entry, interrupts taken (entered at decode) and acknowledged
   * (their gexit retired), zero-divide assists (the back end's trap: the
   * instruction re-run through its routine), I-cache invalidates */
  uint64_t exc_decode = 0, exc_gfault = 0, irqs = 0, irq_acks = 0, assists = 0, ic_invals = 0;
  /* cycles an interrupt was pending while decode was inside a 68k
   * instruction (a millicode routine, or a long flow's sequencer), so it
   * waited for the boundary */
  uint64_t irq_waits = 0;
  /* B5: STOPs decoded, interrupts entered from the stop wait, restarts that
   * re-armed it, decode cycles spent in it */
  uint64_t stops = 0, stop_wakes = 0, stop_resets = 0;
  /* W5: access-fault assists entered (vector 2), of them faults in millicode; double faults stopped */
  uint64_t acc_faults = 0, acc_faults_mc = 0, acc_double = 0, acc_bf = 0;
  /* S6, the L1I: block lookups that hit / missed, lines filled (requests:
   * fetches above), evicted, invalidated; predecode: incomplete parcels
   * computed at fill, 68k instructions decode found with complete predecode
   * that agreed, with incomplete predecode, and disagreeing (a re-decode),
   * and fetch predictions made from the predecode (a BTB miss) */
  uint64_t l1i_hits = 0, l1i_misses = 0, l1i_fills = 0, l1i_evictions = 0, l1i_inv_lines = 0;
  uint64_t l1i_l2_drops = 0;
  uint64_t l1i_l2_drop_lines = 0;   /* F1: the valid lines those drops cleared (l1i68k.sv) */   /* FETCH-L2: lines the L2's L1I drops took */
  /* S7: base updates folded into their accesses at decode (fold_bwb) */
  uint64_t fold_post = 0, fold_pre = 0;
  /* MA: misaligned-access re-runs the core asked for (exc_req 4 / 5; of
   * them at a millicode pc), 68k instructions decoded with their accesses
   * split, millicode words split, byte pieces made, and split flows that
   * cannot run (a stop: a misaligned locked access, or the point-of-no-
   * return rule) */
  uint64_t mis_reruns = 0, mis_reruns_mc = 0, mis_insns = 0, mis_mc_words = 0, mis_pieces = 0, mis_stops = 0;
  /* U1 / U2 (FE68K.md "Uncached instructions in millicode"): B0 re-runs the
   * core reported (exc_req 6), uncached-predictor entries written (a new pc
   * or a replaced one), and uncached routines entered after a B0 re-run (an
   * opword with a routine; the rest re-run their PLA flow serialized) */
  uint64_t unc_reruns = 0, unc_trains = 0, unc_assists = 0;
  /* W6, the I side's MMU: block translations by an ITLB hit / a miss (a
   * walk asked for), by an ITT or with TC.E clear (untranslated), walks done
   * (of them faulting), ITLB fills, ITLB flushes (atc_flush), fetch cycles
   * held for a gsr write, fetch-fault uops delivered */
  uint64_t itlb_hits = 0, itlb_misses = 0, itlb_untranslated = 0, itlb_walks = 0, itlb_walk_faults = 0;
  uint64_t itlb_fills = 0, itlb_flushes = 0, ifetch_holds = 0, ifetch_faults = 0;
  /* RTL coverage: PLA decodes by what lowering (fe68k_scope.hh lower) does to
   * the template uops -- 0 nothing, 1 an opcode rename only, 2 a pc-relative
   * immediate (1:1 uops, same registers), 3 a reshape (uops added, dropped or
   * re-registered: GPUSHR, a folded GPCADDI), 4 a brief index word, 5 a
   * full-format index word; and of them, long flows, folded base updates,
   * misaligned splits */
  uint64_t cov[6] = {0};
  uint64_t cov_long = 0, cov_fold = 0, cov_mis = 0;
  uint64_t pla_recs = 0;   /* flows handed to the sequencer as PLA records */
  /* flows handed, by kind (0: C++ uops, 1: PLA record) and length in field
   * uops, and in core uops (a writeback store counts two) */
  uint64_t flen[2][9] = {{0}}, fclen[2][17] = {{0}};
};
const stats_t &stats();
/* the ICQ instructions the front end delivers the 68k instruction at pc as
 * (S5: more than one for a long flow it decoded; 1 otherwise; the harness's
 * count, not an interface signal) */
int icq_count(uint32_t pc);
/* S6, for the checker: the interrupt level the uop given tag took if it is
 * an interrupt routine's gexit (the reference takes that interrupt at the
 * step the gexit ends), else 0 */
int uop_irq(uint32_t tag);
/* the pipetrace text of the uop given tag (fe68k_out FO_TAG; the uop.raw_insn
 * top.cc reads back at retire): "?" for a tag no longer in the table */
std::string uop_text(uint32_t tag);
/* S7: base-update folding on / off (top.cc --no-fold) */
/* B8 (--q800-restore): the SR system byte the reset sequence writes to gsr
 * (default 0x2700, the 68040's reset SR) */
void set_reset_sr(uint32_t sr);
/* B5 (--q800-restore): the checkpoint was taken during STOP: the core starts
 * stopped at its pc (only an interrupt is decoded there) */
void set_reset_stopped(bool on);
/* FP1: whether a millicode address is an FPU routine's entry (FPU-gen, FScc /
 * FDBcc / FTRAPcc, FBcc, FSAVE, FRESTORE: millicode/fpd.c) */
bool fp_entry(uint32_t mpc);
void set_fold(bool on);
/* PLA slice: hand eligible instructions to the sequencer as PLA records */
void set_pla_hand(bool on);
/* MA: top.cc --crack 2 / 4 cracks millicode guest accesses (fe_cxx.sv
 * mc_crack): the split pieces of a millicode word go four to an ICQ
 * instruction */
void set_mc_crack(bool on);
/* the millicode switch latency: start, the cycles after a ROM start reaches
   decoder 0's head before the routine's first word decodes (-1: no head
   gating and no wait, the old timing); taken, the cycles a taken branch,
   call or return inside a routine waits for its target's word */
void set_mc_lat(int start, int taken);
bool fold_on();
/* the same uop's second core uop when it is a writeback store: its address
 * register update, as an addi */
std::string uop_wb_text(uint32_t tag);
/* a one-line summary of the predictor's counts */
std::string bp_summary();
std::string mcent_lines();

}  // namespace fe68k

#endif
