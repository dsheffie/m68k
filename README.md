# r9999
See https://dsheffie.github.io/henry-the-wannabe-ip22-soc/r9999-microarchitecture/#walking-the-pipeline for more details

## Acknowledgments
Processors are well documented; whole machines are not, and we have few of the real
ones.  Thank you to the people whose work this core and its simulators learned from:

- Henry Wong, whose thesis *A Superscalar Out-of-Order x86 Soft Processor for FPGA*
  shaped the 68k front end.
- **QEMU** and its authors: Fabrice Bellard, Hervé Poussineau, Mark Cave-Ayland, Antony
  T Curtis, Paul Brook (CodeSourcery) and others.  The SPARCstation device models here
  follow QEMU's, and it was the reference machine for them.
- **Previous** (Andreas Grabher and contributors) and the UAE, WinUAE, Hatari and ARAnyM
  developers behind its 68040, a reference for what a 68040 does.
- Robert S. Boyer and Yuan Yu for their formal MC68020 specification, which the 68k
  micro-op flows are proved against.
- John R. Hauser for **Berkeley SoftFloat**, which the FPU is checked against.
- The **Verilator**, **Yosys**, **Murphi**, **Z3** and **Capstone** developers.

The Quadra 800 models are q800sim's; its README thanks the people behind them.
