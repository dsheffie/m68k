UNAME_S = $(shell uname -s)

# the sun4m devices (copied from ss10sim: keep in sync)
DEV_OBJ = sun4m.o esp.o scsi.o lance.o tcx.o cg14.o

OBJ = top.o verilated.o verilated_vcd_c.o loadelf.o interpret.o $(DEV_OBJ) disassemble.o helper.o sparse_mem.o ckpt.o

# ooo_core --m68k (docs/FE68K.md): the C++ 68k front end (fe68k.cc, behind
# fe.sv) takes its flows from the uisa tree's model (uisa_machine.cc and the
# generated tables in $(UISA_DIR)/build: run `make` there first), and the
# checker is q800sim's 68040 interpreter, built from that tree with its
# state_t / bus_t / ctx_t / ea_t renamed (they collide with this tree's names)
UISA_DIR ?= ../uisa
Q800SIM ?= ../q800sim
FLOW_MAX := $(shell grep -m1 'define FLOW_MAX' machine.vh | awk '{print $$3}')
# (B1: and the Quadra 800 board's devices, whose esp_t / escc_t / scsi_dev_t /
# scsi_req_t collide with the sun4m board's copies of ss10sim's)
Q8_FLAGS = -std=c++17 -O2 -g -I$(Q800SIM) -Dstate_t=q8_state_t -Dbus_t=q8_bus_t -Dctx_t=q8_ctx_t -Dea_t=q8_ea_t \
	-Desp_t=q8_esp_t -Descc_t=q8_escc_t -Dscsi_dev_t=q8_scsi_dev_t -Dscsi_req_t=q8_scsi_req_t
# q800sim's FPU is Berkeley SoftFloat-3 (its softfloat submodule)
Q8_SF_FLAGS = -I$(abspath $(Q800SIM))/softfloat/source/include -DSOFTFLOAT_FAST_INT64 -DLITTLEENDIAN=1
Q8_SF_LIB = $(Q800SIM)/softfloat/build/Linux-x86_64-GCC/softfloat.a
Q8_FLAGS += $(Q8_SF_FLAGS)
Q8_OBJ = q8_cpu.o q8_ops.o q8_fpu.o q8_disasm.o m68k_ref.o
# ooo_core --m68k --q800 (docs/FE68K.md B1): q800sim's q800_t and its devices
# behind m68k_board.hh, and a stand-in for its libslirp network (never enabled)
Q8_BOARD_OBJ = q8_q800.o q8_via.o q8_escc.o q8_esp.o q8_scsi.o q8_mode_page.o q8_sonic.o q8_asc.o q8_dafb.o m68k_board.o m68k_net_stub.o
UISA_MODEL_FLAGS = -std=c++17 -O2 -g -I$(UISA_DIR)/model -I$(UISA_DIR)/build -DFE68K_FLOW_MAX=$(FLOW_MAX)
FE68K_OBJ = fe68k.o uisa_machine.o
OBJ += $(Q8_OBJ) $(Q8_BOARD_OBJ) $(FE68K_OBJ)

SV_SRC = uisa_pkg.sv uisa_gop.sv core_l1d_l1i.sv core.sv fe_uisa.sv fe.sv dec68k.sv low68k.sv low68k_fn.vh lw68k.sv lf68k.sv lf68k_ref.sv lfe68k.sv lfe68k_tab.vh pla68k_frows.hex pla68k_xidx.hex pla68k_xdir.hex pla68k_xrows.hex pla68k_dvec.hex mc68k_sym.vh fe_seq.vh pla68k_crows.sv pla68k.vh pla68k_cf.vh pla68k_imm.vh pla68k_map.hex pla68k_crows_v.hex pla68k_crows_x.vh pla68k_crix.sv pla68k_crix.hex uisa_uop.sv free_fifo.sv mmu040.sv atc040.sv exec.sv decode_uisa.sv uisa_alu.sv uisa_csr.vh mul.sv fpu.sv fpu_add.sv fpu_mul.sv fpu_compare.sv fpu_f2i.sv fpu_i2f.sv fpu_f2f.sv fp_regfile.sv find_first_set.sv uni_divider.sv l1d.sv l1i.sv l1i68k.sv itlb68k.sv bp68k.sv fetch68k.sv fe68k_blk.vh gdec68k.sv gdec68k.vh align68k.sv ptr68k.sv len68k.v rec68k.sv trn68k.sv mc68k_rom.hex cmap68k.sv pla68k_cmap_l1.hex pla68k_cmap_l2.hex machine.vh rob.vh uop.vh fp_compare.vh fp_nan.vh ram1r1w.sv ram2r1w.sv popcount.sv count_leading_zeros.sv fair_sched.sv ppa32.sv rf4r2w.sv reg_ram1rw.sv l2.sv pla68k_frows_rom.sv pla68k_xrows_rom.sv rowbanks68k.py

ifeq ($(UNAME_S),Linux)
	CXX = clang++-16 -flto
	MAKE = make
	VERILATOR_SRC = /home/dsheffie/local/verilator-5.052/share/verilator/include/verilated.cpp
	VERILATOR_VCD = /home/dsheffie/local/verilator-5.052/share/verilator/include/verilated_vcd_c.cpp
	VERILATOR_INC = /home/dsheffie/local/verilator-5.052/share/verilator/include
	VERILATOR_DPI_INC = /home/dsheffie/local/verilator-5.052/share/verilator/include/vltstd/
	VERILATOR = /home/dsheffie/local/verilator-5.052/bin/verilator
	EXTRA_LD = -lcapstone -lboost_program_options  -lboost_serialization -latomic
endif

ifeq ($(UNAME_S),FreeBSD)
	CXX = CC -march=native
	VERILATOR_SRC = /opt/local/share/verilator/include/verilated.cpp
	VERILATOR_INC = /opt/local/share/verilator/include
	VERILATOR_VCD = /opt/local/share/verilator/include/verilated_vcd_c.cpp
        EXTRA_LD = -L/usr/local/lib -lcapstone -lboost_program_options  -lboost_serialization
	MAKE = gmake
endif

ifeq ($(UNAME_S),Darwin)
	CXX = clang++ -I/opt/local/include -flto
	VERILATOR_SRC = /Users/dsheffie/local/share/verilator/include/verilated.cpp
	VERILATOR_INC = /Users/dsheffie/local/share/verilator/include
	VERILATOR_VCD = /Users/dsheffie/local/share/verilator/include/verilated_vcd_c.cpp
	VERILATOR_DPI_INC = /Users/dsheffie/local/share/verilator/include/vltstd/
	VERILATOR = /Users/dsheffie/local/bin/verilator
	EXTRA_LD = -L/opt/local/lib -lboost_program_options-mt -lboost_serialization-mt -lcapstone
endif


OPT = -O3 -g -std=c++14 #-fomit-frame-pointer
CXXFLAGS = -std=c++11 -g  $(OPT) -I$(VERILATOR_INC) -I$(VERILATOR_DPI_INC) #-DLINUX_SYSCALL_EMULATION=1
LIBS =  $(Q8_SF_LIB) $(EXTRA_LD) -lpthread

# keep the C++ ISS/checker in step with machine.vh's CPU-model and MIPS IV knobs
# (ENABLE_R10000 implies ENABLE_MIPS4; interpret.hh derives N_TLB_ENTRIES from it)
ifneq ($(shell grep -c '^`define ENABLE_R10000' machine.vh),0)
CXXFLAGS += -DENABLE_R10000 -DENABLE_MIPS4
else ifneq ($(shell grep -c '^`define ENABLE_MIPS4' machine.vh),0)
CXXFLAGS += -DENABLE_MIPS4
endif
ifneq ($(shell grep -c '^`define FP_FLUSH_TO_ZERO' machine.vh),0)
CXXFLAGS += -DFP_FLUSH_TO_ZERO
endif
# those flags come from a grep, not an #include, and they change state_t's layout: every
# C++ object that uses state_t must rebuild when machine.vh does
$(filter-out verilated.o verilated_vcd_c.o,$(OBJ)): machine.vh

# STORE_CHECK=1: the co-sim store check (l1d.sv wr_log vs the ISS's store stream, top.cc)
ifeq ($(STORE_CHECK),1)
CXXFLAGS += -DSTORE_CHECK
VFLAGS_EXTRA += +define+ENABLE_STORE_CHECK
endif

# CPUSH_TO_DRAM=1: machine.vh's CPUSH_TO_DRAM without editing it (a CPUSH
# pushes through the L2 to DRAM; top.cc then checks DRAM after each push)
ifeq ($(CPUSH_TO_DRAM),1)
VFLAGS_EXTRA += +define+CPUSH_TO_DRAM
endif
# The 68k front end is its RTL alone (FE68K.md "W0"): the synthesis view in
# Verilator, the C++ model (fe68k.cc) never ticked; retirement is checked
# against m68k_ref.  FE_MODEL=1 builds the earlier lockstep simulation, the
# model deciding beside the RTL through DPI (fe.sv FE_MODEL) -- it no
# longer agrees with the RTL's W0 paths (indexed MOVEM, full-format XSEL)
ifneq ($(FE_MODEL),1)
VFLAGS_EXTRA += +define+FE_RTL_ONLY
CXXFLAGS += -DFE_RTL_ONLY
endif
# SMALL_CONFIG=1: the area-diet configuration (machine.vh SMALL_CONFIG)
ifeq ($(SMALL_CONFIG),1)
VFLAGS_EXTRA += +define+SMALL_CONFIG
endif
# the guest D-ATC's entries and the second-level ATC's log2 entries (machine.vh)
ifneq ($(N_GATC_ENTRIES),)
VFLAGS_EXTRA += +define+N_GATC_ENTRIES=$(N_GATC_ENTRIES)
endif
ifneq ($(LG_L2ATC_ENTRIES),)
VFLAGS_EXTRA += +define+LG_L2ATC_ENTRIES=$(LG_L2ATC_ENTRIES)
endif

# R1 (docs/FE68K_RTL.md): the uop sequencer's lanes are checked against the
# C++ model's every cycle (fe.sv FE_SHADOW); FE_SHADOW=0 turns it off
ifneq ($(FE_SHADOW),0)
VFLAGS_EXTRA += +define+FE_SHADOW
endif

# the PLA slice's ROM images ($readmemh): absolute, as runs start elsewhere
VFLAGS_EXTRA += +define+PLA_MAP_HEX=\"$(abspath pla68k_map.hex)\" +define+PLA_CROWS_HEX=\"$(abspath pla68k_crows_v.hex)\" +define+PLA_CRIX_HEX=\"$(abspath pla68k_crix.hex)\" +define+PLA_FROWS_HEX=\"$(abspath pla68k_frows.hex)\" +define+PLA_XIDX_HEX=\"$(abspath pla68k_xidx.hex)\" +define+PLA_XDIR_HEX=\"$(abspath pla68k_xdir.hex)\" +define+PLA_XROWS_HEX=\"$(abspath pla68k_xrows.hex)\" +define+PLA_DVEC_HEX=\"$(abspath pla68k_dvec.hex)\" +define+PLA_XMAP_HEX=\"$(abspath pla68k_xmap.hex)\"
VFLAGS_EXTRA += +define+CMAP_L1_HEX=\"$(abspath pla68k_cmap_l1.hex)\" +define+CMAP_L2_HEX=\"$(abspath pla68k_cmap_l2.hex)\" +define+MC_ROM_HEX=\"$(abspath mc68k_rom.hex)\"

DEP = $(OBJ:.o=.d)

EXE = ooo_core

.PHONY : all clean

all: $(EXE)

# (Verilator 5 also leaves its own verilated.o in obj_dir: the top-level one is used)
$(EXE) : $(OBJ) obj_dir/Vcore_l1d_l1i__ALL.a
	$(CXX) $(CXXFLAGS) $(OBJ) $(filter-out obj_dir/verilated.o,$(wildcard obj_dir/*.o)) $(LIBS) -o $(EXE)

top.o: top.cc obj_dir/Vcore_l1d_l1i__ALL.a
	$(CXX) -MMD $(CXXFLAGS) -Iobj_dir -c $< 

verilated.o: $(VERILATOR_SRC)
	$(CXX) -MMD $(CXXFLAGS) -c $< 

verilated_vcd_c.o: $(VERILATOR_VCD)
	$(CXX) -MMD $(CXXFLAGS) -c $< 

%.o: %.cc
	$(CXX) -MMD $(CXXFLAGS) -c $< 

q8_%.o: $(Q800SIM)/%.cc
	$(CXX) $(Q8_FLAGS) -w -c $< -o $@

m68k_ref.o: m68k_ref.cc m68k_ref.hh
	$(CXX) -MMD $(Q8_FLAGS) -c $<

m68k_board.o: m68k_board.cc m68k_board.hh m68k_ref.hh
	$(CXX) -MMD $(Q8_FLAGS) -c $<

m68k_net_stub.o: m68k_net_stub.cc
	$(CXX) -MMD $(Q8_FLAGS) -c $<

uisa_machine.o: $(UISA_DIR)/model/uisa_machine.cc $(UISA_DIR)/build/uisa_flows.inc $(UISA_DIR)/build/uisa_millicode.inc
	$(CXX) $(UISA_MODEL_FLAGS) -w -c $< -o $@

# the millicode ROM's labels as constants (MC_SYM_<label>, from the uisa tree's
# map): the routines the front end enters by name rather than through the
# opword table (S6: the exception and interrupt entries' code bounds, the
# zero-divide assist's divw)
fe68k_mcsym.inc: $(UISA_DIR)/build/uisa_millicode.map
	awk 'BEGIN { print "// generated from $(UISA_DIR)/build/uisa_millicode.map by the Makefile: do not edit" } \
	     { if ($$2 !~ /[.]/ && !($$2 in s)) { s[$$2] = 1; printf "static const uint32_t MC_SYM_%s = 0x%s;\n", $$2, $$1 } }' $< > $@

fe68k.o: fe68k.cc fe68k.hh fe68k_scope.hh fe68k_mc.hh fe68k_mcsym.inc machine.vh $(UISA_DIR)/build/uisa_millicode.inc
	$(CXX) -MMD $(UISA_MODEL_FLAGS) -c $<

# the random straight-line 68k program generator (m68k_tests/run_m68k.py)
m68k_gen.o: m68k_gen.cc fe68k_scope.hh fe68k_mc.hh fe68k_mcsym.inc m68k_ref.hh machine.vh $(UISA_DIR)/build/uisa_millicode.inc
	$(CXX) -MMD $(UISA_MODEL_FLAGS) -c $<

m68k_gen: m68k_gen.o $(Q8_OBJ) uisa_machine.o
	$(CXX) $(UISA_MODEL_FLAGS) m68k_gen.o $(Q8_OBJ) uisa_machine.o $(LIBS) -o $@

# the C++ 68k front end alone, through its DPI entry points (m68k_tests/run_m68k.py)
m68k_tests/fe68k_unit: m68k_tests/fe68k_unit.cc fe68k.o uisa_machine.o fe68k_mc.hh fe68k_mcsym.inc
	$(CXX) $(UISA_MODEL_FLAGS) -I. m68k_tests/fe68k_unit.cc fe68k.o uisa_machine.o -o $@

# F5a: the length decoder's ROM, from the model's predecode
gen_ild68k: gen_ild68k.cc fe68k.o uisa_machine.o fe68k_mc.hh fe68k_mcsym.inc
	$(CXX) $(UISA_MODEL_FLAGS) -I. gen_ild68k.cc fe68k.o uisa_machine.o -o $@
gen_lfe68k: gen_lfe68k.cc fe68k_scope.hh uisa_machine.o
	$(CXX) $(UISA_MODEL_FLAGS) -I. gen_lfe68k.cc uisa_machine.o -o $@
lfe68k_tab.vh: gen_lfe68k
	./gen_lfe68k lfe68k_tab.vh
ild68k_map.hex mc68k_entry.hex mc68k_rom.hex pla68k_dvec.hex mc68k_sym.vh: gen_ild68k
	./gen_ild68k ild68k_map.hex mc68k_entry.hex mc68k_rom.hex pla68k_dvec.hex mc68k_sym.vh

obj_dir/Vcore_l1d_l1i__ALL.a : $(SV_SRC)
	$(VERILATOR) -cc uisa_pkg.sv uisa_gop.sv core_l1d_l1i.sv --top-module core_l1d_l1i +define+PIPETRACE $(VFLAGS_EXTRA)
	$(MAKE) CXX="$(CXX)" LINK="$(CXX)" OPT_FAST="-O3 -flto" -C obj_dir -f Vcore_l1d_l1i.mk

$(Q8_SF_LIB):
	$(MAKE) -C $(Q800SIM)/softfloat/build/Linux-x86_64-GCC

# uisa: the generated decoder (uisa_pkg.sv), guest-op semantics in
# SystemVerilog (uisa_gop.sv, tools/gen_sv.py), ISS op table (uisa.h) and
# semantics (uisa_sem.inc) are copies of the uisa tree's build/ outputs (from
# spec/uisa.yaml), checked in so the core builds on its own, as is uisa_csr.vh
# (the CSRs' write masks and which CSRs exist).  `make uisa-gen` refreshes them all.
.PHONY : uisa-gen
uisa-gen :
	$(MAKE) -C $(UISA_DIR) gen gen-sv
	cp $(UISA_DIR)/build/uisa_pkg.sv $(UISA_DIR)/build/uisa_gop.sv $(UISA_DIR)/build/uisa.h $(UISA_DIR)/build/uisa_sem.inc \
	   $(UISA_DIR)/build/uisa_csr.vh .

# the generated 68k PLA (gen_pla68k.py: pla68k.vh, pla68k_map.sv, pla68k_rows.sv)
# from the uisa tree's flow table, and its exhaustive check against that table
# (pla_tests/tb_pla68k.{sv,cc}): make pla-gen; make pla-unit && obj_pla/tb_pla68k
.PHONY : pla-gen pla-unit
# pla-gen: the field rows (gen_pla68k.py), then the core rows and the map the
# RTL reads (pla_tests/gen_cf.cc: every row through uisa_uop.sv)
# (T3: gen_xpla68k.py's XSEL templates too: the key map, pla68k_xmap.hex)
# (gen_cf folds gen_ild68k's millicode entries, mc68k_entry.hex, and length
# ROM, ild68k_map.hex, into the map: the general decoder's one opword ROM)
pla-gen : mc68k_entry.hex ild68k_map.hex
	python3 gen_pla68k.py $(UISA_DIR)/build .
	python3 gen_xpla68k.py $(UISA_DIR)/build .
	rm -rf obj_cf
	$(MAKE) obj_cf/gen_cf
	obj_cf/gen_cf
	python3 gen_cmap68k.py .
	python3 gen_len68k.py .
	python3 gen_crows68k.py .
	python3 gen_frows68k.py .
	python3 gen_xsel68k.py $(UISA_DIR)/build .
obj_cf/gen_cf : pla_tests/cf_probe.sv pla_tests/gen_cf.cc pla68k.vh pla68k_cf.vh pla68k_imm.vh fe_seq.vh uisa_uop.sv uisa_pkg.sv uisa_gop.sv machine.vh uop.vh rob.vh
	$(VERILATOR) -cc -Wno-fatal -Wno-lint -I. uisa_pkg.sv uisa_gop.sv pla_tests/cf_probe.sv uisa_uop.sv \
		--top-module cf_probe --Mdir obj_cf --exe pla_tests/gen_cf.cc -CFLAGS "-O1 -std=c++17" -o gen_cf
	$(MAKE) -C obj_cf -f Vcf_probe.mk
pla-unit : obj_pla/tb_pla68k
obj_pla/tb_pla68k : pla_tests/tb_pla68k.sv pla_tests/tb_pla68k.cc pla68k.vh pla68k_imm.vh pla68k_map.sv pla68k_rows.sv uisa_machine.o
	$(VERILATOR) -cc -Wno-fatal -Wno-lint -I. +define+PLA_MAP_HEX=\"pla68k_fmap.hex\" pla_tests/tb_pla68k.sv pla68k_map.sv pla68k_rows.sv \
		--top-module tb_pla68k --Mdir obj_pla --exe pla_tests/tb_pla68k.cc \
		-CFLAGS "-O1 -std=c++17 -I$(abspath .) -I$(abspath $(UISA_DIR)/build) -I$(abspath $(UISA_DIR)/model)" \
		-LDFLAGS "$(abspath uisa_machine.o)" -o tb_pla68k
	$(MAKE) -C obj_pla -f Vtb_pla68k.mk

# FP1: the FP datapath units against the host's double arithmetic (an AArch64
# host: q800sim's), fp_tests/tb_fpu.{sv,cc}: make fp-unit && obj_fpu/tb_fpu 400000
obj_fpu/tb_fpu : fp_tests/tb_fpu.sv fp_tests/tb_fpu.cc fpu_add.sv fpu_mul.sv fpu_f2f.sv uni_divider.sv fp_nan.vh uop.vh machine.vh
	$(VERILATOR) -cc -Wno-fatal -Wno-lint -I. uisa_pkg.sv fp_tests/tb_fpu.sv fpu_add.sv fpu_mul.sv fpu_f2f.sv uni_divider.sv \
		count_leading_zeros.sv --top-module tb_fpu --Mdir obj_fpu --exe fp_tests/tb_fpu.cc \
		-CFLAGS "-O1 -std=c++17 $(Q8_SF_FLAGS)" -LDFLAGS "$(abspath $(Q8_SF_LIB))" -o tb_fpu
	$(MAKE) -C obj_fpu -f Vtb_fpu.mk

.PHONY : fp-unit
fp-unit : obj_fpu/tb_fpu

gen_html : gen_html.cc pipeline_record.hh
	$(CXX) -MMD $(CXXFLAGS) gen_html.cc $(LIBS) -o gen_html

-include $(DEP)



clean:
	rm -rf $(EXE) $(OBJ) $(DEP) fe68k_mcsym.inc m68k_gen m68k_gen.o m68k_tests/fe68k_unit obj_dir obj_fpu

# standalone SPARC V8 ISS (no verilator)
ISS_OBJ = iss_main.o interpret.o $(DEV_OBJ) disassemble.o loadelf.o helper.o sparse_mem.o
sparc_iss : $(ISS_OBJ)
	$(CXX) -o $@ $(ISS_OBJ) $(LIBS)
-include $(ISS_OBJ:.o=.d)

