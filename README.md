# m68k
See https://dsheffie.github.io/m68k-project/ for more details

An out-of-order 68040-compatible core in SystemVerilog, with an FPU and an MMU.

It is part of a project that asks whether modern computer science ideas can make CISC
easier to build, starting with millicode compiled from a high-level language
(https://github.com/dsheffie/uisa).  The 68k front end is infrastructure for that, in an
area where the author has little to no experience or interest; the design is Henry Wong's
(see Acknowledgments).

## Building
The simulation needs clang 16, Verilator 5.052, Python 3 with PyYAML, Boost
(program_options, serialization), Capstone, libslirp, GLib, CMake, flex and bison.
Check out three repositories side by side:

    git clone https://github.com/dsheffie/uisa.git
    git clone --recurse-submodules https://github.com/dsheffie/q800sim.git
    git clone https://github.com/dsheffie/m68k.git

    cd uisa
    make gen gen-sv compiler        # the first time, this builds Z3: several minutes
    python3 tools/gen_millicode.py
    python3 tools/gen_model.py

    cd ../q800sim
    make                            # the reference simulator, for the tests

    cd ../m68k
    make ooo_core m68k_gen m68k_tests/fe68k_unit

Verilator is looked for in `~/local/verilator-5.052` (`~/local` on a Mac); if it is
elsewhere, add `VERILATOR_PREFIX=/its/prefix` to `make`.  Linking takes about 5 GB.

## Testing

    python3 m68k_tests/run_m68k.py      # 68k programs, each instruction checked against q800sim
    python3 uisa_tests/run_tests.py     # micro-op programs

Two tests are known to fail: `fe68k_unit`, and `csr` in `uisa_tests`.

`docs/FE68K.md` is the design log of the 68k front end, in the order things happened:
its early parts describe designs that were replaced later.

## Acknowledgments
Processors are well documented; whole machines are not, and we have few of the real
ones.  Thank you to the people whose work this core and its simulators learned from:

- Henry Wong.  The 68k front end is his design, from the thesis *A Superscalar
  Out-of-Order x86 Soft Processor for FPGA*, retargeted to the 68k and a narrower decode
  (one instruction a cycle).  The banked register files are his scheme too.
- **QEMU** and its authors, whose Quadra 800 machine was a reference for the
  simulators here.
- **Previous** (Andreas Grabher and contributors) and the UAE, WinUAE, Hatari and ARAnyM
  developers behind its 68040, a reference for what a 68040 does.
- Robert S. Boyer and Yuan Yu for their formal MC68020 specification, which the 68k
  micro-op flows are proved against.
- John R. Hauser for **Berkeley SoftFloat**, which the FPU was first checked against.
- The **Verilator**, **Yosys**, **Murphi**, **Z3** and **Capstone** developers.

The Quadra 800 models are q800sim's; its README thanks the people behind them.
