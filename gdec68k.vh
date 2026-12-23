`ifndef __gdec68k_hdr__
`define __gdec68k_hdr__
`include "pla68k.vh"
/* gdec68k's answer for a window (the fields: gdec68k.sv) */
typedef struct packed {
   logic 	v;
   logic 	known;
   logic 	full;
   logic [4:0] 	len;
   logic [1:0] 	route;
   logic [3:0] 	cls;
   logic 	pla;
   logic 	inc;
   logic 	fixed;
   logic [4:0] 	blen;
   pla_map_t 	map;
   logic 	mce_v;
   logic [14:0] mce;
   logic 	xpla;
   logic [20:0] xmap;
   logic 	fpla;
} gd_t;
`endif
