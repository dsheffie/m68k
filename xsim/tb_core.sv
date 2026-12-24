/* The core alone (core_l1d_l1i, the synthesis netlist: run.sh) with a memory
 * behind its port, for a four-state simulator: does an X reach anything that
 * matters, and does the core retire what it retires in Verilator.  The same
 * bench builds in both; run.sh compares the two retire streams.
 *
 *   +img=FILE     the program, a 16-byte line a row: "@line" then bytes 15..0
 *                 (img2lines.py, from m68k_tests' .hex)
 *   +entry=HEX    its first pc
 *   +out=FILE     the retire stream: a line per retired uop
 *   +maxcycle=N
 *   +regzero      the integer and FP registers start at 0, as the FPGA's do (a
 *                 program that reads one before it writes it)
 *   +vcd=FILE +vcdfrom=CYCLE +vcdto=CYCLE   waves (vcddiff.py compares two)
 *   +flush        run on through the stop's cache flush
 *
 * Nothing in the design is forced or preset: a memory the RTL reads before it
 * writes gives X here, and the FPGA's configured 0 on the board. */
module tb_core;
   localparam LG_LINES = 20;   /* 16 MB */
   localparam LAT = 4;
   logic clk = 1'b0;
   logic reset = 1'b1;
   logic resume = 1'b0;
   logic [31:0] entry;
   logic [127:0] mem [0:(1 << LG_LINES) - 1];
   logic 	 mem_rsp_valid = 1'b0;
   logic [127:0] mem_rsp_load_data = 128'd0;
   wire 	 mem_req_valid, mem_req_uncached, ready_for_resume, got_break, got_ud, got_bad_addr;
   wire [31:0] 	 mem_req_addr, epc, retire_pc, retire_two_pc;
   wire [127:0]  mem_req_store_data;
   wire [4:0] 	 mem_req_opcode, core_state;
   wire [15:0] 	 mem_req_mask;
   wire 	 retire_valid, retire_two_valid, retire_insn_end, retire_two_insn_end, retire_mc, retire_two_mc;
   wire 	 retire_reg_valid, retire_reg_two_valid;
   wire [31:0] 	 retire_reg_data, retire_reg_two_data;
   wire [8:0] 	 retire_op, retire_two_op;
   wire [3:0] 	 l1i_state, l1d_state, l2_state;

   core_l1d_l1i dut(.clk(clk), .reset(reset), .sys_reset(1'b0), .retire_allowed(1'b1), .single_step(1'b0),
		    .crack_mode(16'h8000), .pla_only(1'b0), .m68k_mode(1'b1), .m68k_ipl(3'd0), .bp_enable(1'b0),
		    .fault_clear(1'b0), .bp_pc(32'd0), .bp_wp_addr(32'd0), .bp_wp_val(32'd0), .bp_fault_only(1'b0),
		    .rt_oneshot(1'b0), .l2_nocache(1'b0), .step(1'b0), .resume(resume), .resume_pc(entry),
		    .ready_for_resume(ready_for_resume),
		    .mem_req_valid(mem_req_valid), .mem_req_addr(mem_req_addr), .mem_req_store_data(mem_req_store_data),
		    .mem_req_opcode(mem_req_opcode), .mem_req_mask(mem_req_mask), .mem_req_uncached(mem_req_uncached),
		    .mem_rsp_valid(mem_rsp_valid), .mem_rsp_bad(1'b0), .mem_rsp_retry(1'b0),
		    .mem_rsp_load_data(mem_rsp_load_data),
		    .retire_valid(retire_valid), .retire_two_valid(retire_two_valid), .retire_pc(retire_pc),
		    .retire_two_pc(retire_two_pc), .retire_insn_end(retire_insn_end), .retire_two_insn_end(retire_two_insn_end),
		    .retire_mc(retire_mc), .retire_two_mc(retire_two_mc), .retire_op(retire_op), .retire_two_op(retire_two_op),
		    .retire_reg_valid(retire_reg_valid), .retire_reg_data(retire_reg_data),
		    .retire_reg_two_valid(retire_reg_two_valid), .retire_reg_two_data(retire_reg_two_data),
		    .got_break(got_break), .got_ud(got_ud), .got_bad_addr(got_bad_addr), .epc(epc), .core_state(core_state),
		    .l1i_state(l1i_state), .l1d_state(l1d_state), .l2_state(l2_state),
		    .ext_flush_req(1'b0), .ext_flush_ppn(20'd0), .ext_flush_whole(1'b0), .ext_flush_drop(1'b0),
		    .dma_inval_req(1'b0), .dma_inval_addr(32'd0), .snoop_req_valid(1'b0), .snoop_req_addr(32'd0),
		    .snoop_req_wbinv(1'b0), .dbg_trace_index(20'd0));

   always
     begin
	#5 clk = ~clk;
     end

   int cycle = 0, n_insn = 0, n_uop = 0, n_x = 0, fd, maxcycle, wait_n = 0, idle = 0, n_wait = 0;
   logic flush, active = 1'b0;
   string img, outf;

   function automatic void saw_x(input string what);
      n_x = n_x + 1;
      if(n_x <= 40)
	begin
	   $display("X: cycle %0d, %s", cycle, what);
	end
   endfunction

   task retired(input logic [31:0] pc, input logic [8:0] op, input logic iend, input logic mc, input logic rv,
		input logic [31:0] rd);
      n_uop = n_uop + 1;
      n_insn = n_insn + ((iend === 1'b1) ? 1 : 0);
      if($isunknown({pc, op, iend, mc, rv}))
	begin
	   saw_x($sformatf("a retired uop: pc %h op %h end %b mc %b reg %b", pc, op, iend, mc, rv));
	end
      else if(rv && $isunknown(rd))
	begin
	   saw_x($sformatf("a retired register: pc %h op %h value %h", pc, op, rd));
	end
      $fdisplay(fd, "%0d %h %h %b%b %b %h", cycle, pc, op, iend, mc, rv, rv ? rd : 32'd0);
   endtask

   initial
     begin
	if(!$value$plusargs("img=%s", img) || !$value$plusargs("entry=%h", entry) || !$value$plusargs("out=%s", outf))
	  begin
	     $display("tb_core: +img +entry +out");
	     $finish;
	  end
	if(!$value$plusargs("maxcycle=%d", maxcycle))
	  begin
	     maxcycle = 200000;
	  end
	flush = $test$plusargs("flush");
	for(int i = 0; i < (1 << LG_LINES); i++)
	  begin
	     mem[i] = 128'd0;
	  end
	$readmemh(img, mem);
	if($test$plusargs("regzero"))
	  begin
	     for(int i = 0; i < 32; i++)
	       begin
		  dut.cpu.e.fpprf.r_ram_fpu[i] = 64'd0;
		  dut.cpu.e.fpprf.r_ram_mem[i] = 64'd0;
	       end
	     for(int i = 0; i < 128; i++)
	       begin
		  dut.cpu.e.intprf.r_ram_alu[i] = 32'd0;
		  dut.cpu.e.intprf.r_ram_mem[i] = 32'd0;
	       end
	  end
	fd = $fopen(outf, "w");
	repeat(2100)   /* bp68k sweeps its tables in reset: 2^11 rows */
	  begin
	     @(negedge clk);
	  end
	reset = 1'b0;
	@(negedge clk);
	while(ready_for_resume !== 1'b1)
	  begin
	     @(negedge clk);
	     n_wait = n_wait + 1;
	     if(n_wait > 200000)
	       begin
		  $display("TB: never ready_for_resume (%b), core_state %b", ready_for_resume, core_state);
		  $finish;
	       end
	  end
	$display("TB: ready after %0d cycles", n_wait);
	repeat(2)
	  begin
	     resume = 1'b1;
	     @(negedge clk);
	     resume = 1'b0;
	     @(negedge clk);
	  end
     end

   /* the memory: one request at a time, answered LAT cycles later */
   always@(negedge clk)
     begin
	mem_rsp_valid = 1'b0;
	if(!reset)
	  begin
	     if(mem_req_valid === 1'bx)
	       begin
		  saw_x("mem_req_valid");
	       end
	     if(mem_req_valid === 1'b1)
	       begin
		  wait_n = wait_n + 1;
		  if(wait_n == LAT)
		    begin
		       wait_n = 0;
		       if($isunknown({mem_req_addr, mem_req_opcode, mem_req_mask}))
			 begin
			    saw_x($sformatf("a memory request: addr %h op %h mask %h", mem_req_addr, mem_req_opcode, mem_req_mask));
			 end
		       mem_rsp_load_data = mem[mem_req_addr[LG_LINES+3:4]];
		       if((mem_req_opcode == 5'd7) || (mem_req_opcode == 5'd8) || (mem_req_opcode == 5'd9))
			 begin
			    for(int b = 0; b < 16; b++)
			      begin
				 if(mem_req_mask[b])
				   begin
				      if($isunknown(mem_req_store_data[8*b +: 8]))
					begin
					   saw_x($sformatf("store data: line %h byte %0d", mem_req_addr, b));
					end
				      mem[mem_req_addr[LG_LINES+3:4]][8*b +: 8] = mem_req_store_data[8*b +: 8];
				   end
			      end
			 end
		       mem_rsp_valid = 1'b1;
		    end
	       end
	  end
     end

   string vcdf;
   int vcdfrom = 0, vcdto = 0;
   initial
     begin
	if($value$plusargs("vcd=%s", vcdf) && $value$plusargs("vcdfrom=%d", vcdfrom) && $value$plusargs("vcdto=%d", vcdto))
	  begin
	     $dumpfile(vcdf);
	     $dumpvars(0, dut);
	     $dumpoff;
	     while(cycle < vcdfrom)
	       begin
		  @(negedge clk);
	       end
	     $dumpon;
	     while(cycle < vcdto)
	       begin
		  @(negedge clk);
	       end
	     $dumpoff;
	     $finish;
	  end
     end

   always@(posedge clk)
     begin
	cycle <= cycle + 1;
	if(!reset)
	  begin
	     if($isunknown({retire_valid, retire_two_valid, got_break, got_ud, got_bad_addr, core_state, l1i_state, l1d_state,
			    l2_state}))
	       begin
		  saw_x($sformatf("control: retire %b%b break %b ud %b bad %b states %b %b %b %b", retire_valid, retire_two_valid,
				  got_break, got_ud, got_bad_addr, core_state, l1i_state, l1d_state, l2_state));
	       end
	     idle <= (retire_valid === 1'b1) ? 0 : idle + 1;
	     if(retire_valid === 1'b1)
	       begin
		  retired(retire_pc, retire_op, retire_insn_end, retire_mc, retire_reg_valid, retire_reg_data);
	       end
	     if(retire_two_valid === 1'b1)
	       begin
		  retired(retire_two_pc, retire_two_op, retire_two_insn_end, retire_two_mc, retire_reg_two_valid, retire_reg_two_data);
	       end
	     /* a stop: the core flushes its caches (state 0) before got_break, 2^16
	      * cycles for the L2; +flush waits for it, and checks what it writes */
	     active <= active | (core_state == 5'd2);
	     if((got_break === 1'b1) || (active && (core_state === 5'd0) && !flush) || (cycle >= maxcycle) ||
		(idle > 70000) || (n_x > 2000))
	       begin
		  $display("TB: %s at epc %h: %0d instructions, %0d uops, %0d cycles, %0d X reports",
			   ((got_break === 1'b1) || (core_state === 5'd0)) ? "stop" : (cycle >= maxcycle) ? "cycle limit" : (n_x > 2000) ? "too many X" : "no retire",
			   epc, n_insn, n_uop, cycle, n_x);
		  $fclose(fd);
		  $finish;
	       end
	  end
     end
endmodule
