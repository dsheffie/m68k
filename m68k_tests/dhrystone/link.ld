/* m68k Dhrystone image layout: code at 0x10000 (the m68k tests' code base),
 * data and .bss after it, a bump heap after .bss, the stack below 1 MB. */
ENTRY(_start)
SECTIONS
{
  . = 0x10000;
  .text : { *(.text.start) *(.text .text.*) }
  .rodata : { *(.rodata .rodata.*) }
  . = ALIGN(16);
  .data : { *(.data .data.*) *(.sdata .sdata.*) }
  . = ALIGN(4);
  __bss_start = .;
  .bss : { *(.bss .bss.*) *(COMMON) }
  . = ALIGN(4);
  __bss_end = .;
  __heap_start = .;
  __stack_top = 0x100000;
  /DISCARD/ : { *(.comment) *(.note .note.*) *(.eh_frame .eh_frame_hdr) }
}
