// tb_pla68k: every opword through the generated PLA (pla68k_*.sv), against
// the C++ model's flow table (the uisa tree's build/uisa_flows.inc): kind,
// length and instruction length for all 65,536 opwords, and each PLA uop of
// each PLA opword (both lanes).  Each uop's immediate (pla68k_imm.vh) is
// checked against the model's own Machine::imm (uisa_machine.o) over
// extension words: edge values and random ones (argv[1] random trials per
// uop pair, 8 by default).  Run from the directory with pla68k_*.hex.
// make pla-unit && obj_pla/tb_pla68k
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <memory>
#include <random>
#include "Vtb_pla68k.h"
#include "verilated.h"
#include "uisa.h"
#include "uisa_machine.h"

// the ROM holds lowered opcodes (gen_pla68k.py lowerer): the guest branches
// renamed as fe68k_scope.hh lower does
static uint32_t lowered(uint32_t o) {
  if (o == uisa::UISA_GBCC_T) return uisa::UISA_JAL;
  if (o == uisa::UISA_GBZ) return uisa::UISA_B_EQ;
  if (o == uisa::UISA_GBNZ) return uisa::UISA_B_NE;
  if (o > uisa::UISA_GBCC_T && o <= uisa::UISA_GBCC_LE) return uisa::UISA_BCC_T + (o - uisa::UISA_GBCC_T);
  return o;
}

namespace t {
using uisa_model::uisa_fuop;
using uisa_model::UISA_PSEUDO_IDX;
#include "uisa_flows.inc"
}  // namespace t

/* the instruction's bytes: the opword at base, the extension words after it */
struct tb_mem : uisa_model::Mem {
  uint32_t base = 0x10000;
  uint8_t b[16] = {};
  bool ifetch(uint32_t addr, int n, uint32_t &v) override {
    v = 0;
    for (int i = 0; i < n; i++) {
      const uint32_t off = addr + static_cast<uint32_t>(i) - base;
      if (off >= sizeof b) {
        return false;
      }
      v = (v << 8) | b[off];
    }
    return true;
  }
  bool load(int, uint32_t, int, uint32_t &) override { return false; }
  void store(int, uint32_t, int, uint32_t) override {}
  uint32_t probe(int, uint32_t, bool) override { return 0; }
};

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  const int trials = (argc > 1 && argv[1][0] != '+') ? atoi(argv[1]) : 8;
  auto tb = std::make_unique<Vtb_pla68k>();
  auto tick = [&]() { tb->clk = 0; tb->eval(); tb->clk = 1; tb->eval(); };
  std::mt19937_64 rng(1);
  static const uint16_t EDGE[] = {0x0000, 0xffff, 0x7fff, 0x8000, 0x007f, 0x0080, 0x00ff, 0xff80};
  tb_mem mem;
  uisa_model::Machine mach;
  mach.mem = &mem;
  uint64_t uops = 0, imms = 0, bad = 0;
  for (uint32_t op = 0; op < 65536; op++) {
    const int n = (t::FLOW_KIND[op] == 1) ? t::FLOW_LEN[op] : 0;
    for (int s = 0; s == 0 || s < n; s += 2) {
      const int nt = n ? 8 + trials : 1;
      for (int tr = 0; tr < nt; tr++) {
        /* the extension words: one edge value in every word, then random */
        uint16_t w[4];
        for (int k = 0; k < 4; k++) {
          w[k] = (tr < 8) ? EDGE[(tr + k) % 8] : static_cast<uint16_t>(rng());
        }
        mem.b[0] = op >> 8;
        mem.b[1] = op & 0xff;
        uint64_t wv = 0;
        for (int k = 0; k < 4; k++) {
          mem.b[2 + 2 * k] = w[k] >> 8;
          mem.b[3 + 2 * k] = w[k] & 0xff;
          wv |= static_cast<uint64_t>(w[k]) << (16 * k);
        }
        tb->op = op;
        tb->step = s;
        tb->w = wv;
        tick();
        tick();
        tb->clk = 0;
        tb->eval();
        if (tr == 0 && (tb->kind != t::FLOW_KIND[op] || tb->len != n || tb->ilen != t::FLOW_ILEN[op])) {
          if (bad++ < 20) {
            printf("opword %04x: kind %d len %d ilen %d, the table has %d %d %d\n", op, tb->kind, tb->len, tb->ilen,
                   t::FLOW_KIND[op], n, t::FLOW_ILEN[op]);
          }
        }
        for (int l = 0; l < 2 && s + l < n; l++) {
          const t::uisa_fuop &u = t::FLOW_UOPS[t::FLOW_START[op] + s + l];
          if (tr == 0) {
            const uint32_t idx = l ? tb->idx1 : tb->idx0, o = l ? tb->op1 : tb->op0, rd = l ? tb->rd1 : tb->rd0,
                           rs1 = l ? tb->rs1_1 : tb->rs1_0, rs2 = l ? tb->rs2_1 : tb->rs2_0,
                           ik = l ? tb->ik1 : tb->ik0, ioff = l ? tb->ioff1 : tb->ioff0,
                           imm = l ? tb->imm1 : tb->imm0;
            const uint32_t gop = idx ? 0xffff : o;
            ++uops;
            if (gop != lowered(u.op) || rd != u.rd || rs1 != u.rs1 || rs2 != u.rs2 || ik != u.ik ||
                ioff != static_cast<uint32_t>(u.ioff) || imm != static_cast<uint32_t>(u.imm)) {
              if (bad++ < 20) {
                printf("opword %04x uop %d: op %u rd %u rs1 %u rs2 %u ik %u ioff %u imm %08x, the table has "
                       "op %u rd %u rs1 %u rs2 %u ik %u ioff %d imm %08x\n",
                       op, s + l, gop, rd, rs1, rs2, ik, ioff, imm, u.op, u.rd, u.rs1, u.rs2, u.ik, u.ioff,
                       static_cast<uint32_t>(u.imm));
              }
            }
          }
          /* the immediate, as fe68k.cc forms it (decode_one: brief formats) */
          mach.gpc_insn = mem.base;
          mach.full_n = 0;
          mach.full_extra = 0;
          mach.fail = uisa_model::R_MATCH;
          const uint32_t want = (u.op == t::UISA_PSEUDO_IDX) ? 0 : mach.imm(u);
          const uint32_t got = l ? tb->res1 : tb->res0;
          ++imms;
          if (mach.fail != uisa_model::R_MATCH || got != want) {
            if (bad++ < 20) {
              printf("opword %04x uop %d words %04x %04x %04x %04x (ik %d ioff %d imm %d): immediate %08x, "
                     "Machine::imm %08x%s\n", op, s + l, w[0], w[1], w[2], w[3], u.ik, u.ioff, u.imm, got, want,
                     mach.fail != uisa_model::R_MATCH ? " (it failed)" : "");
            }
          }
        }
      }
    }
  }
  printf("PLA68K UNIT: 65536 opwords, %llu uops, %llu immediates, %llu mismatches: %s\n",
         static_cast<unsigned long long>(uops), static_cast<unsigned long long>(imms),
         static_cast<unsigned long long>(bad), bad ? "FAIL" : "PASS");
  return bad ? 1 : 0;
}
