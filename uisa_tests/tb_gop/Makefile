# the generated guest-op SystemVerilog (../../uisa_gop.sv) against uisa.h
VERILATOR ?= verilator
OBJ ?= obj_tb_gop
tb_gop: tb_gop.sv tb_gop.cc ../../uisa_gop.sv ../../uisa.h
	$(VERILATOR) --cc --exe --build -O2 -Wno-fatal --Mdir $(OBJ) --top-module tb_gop \
		../../uisa_gop.sv tb_gop.sv tb_gop.cc -CFLAGS -std=c++17 -o tb_gop >/dev/null
	cp $(OBJ)/tb_gop .
run: tb_gop
	./tb_gop
.PHONY: run
