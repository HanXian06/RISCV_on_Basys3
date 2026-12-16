OUTPUT_ARCH(riscv)
ENTRY(_start)
PHDRS { code PT_LOAD FLAGS(5); rw PT_LOAD FLAGS(6); }
SECTIONS {
  . = 0;
  .text : { KEEP(*(.init)) *(.text*) __instructions_end = .; *(.rodata*) *(.srodata*) } :code
  .data : { *(.data*) *(.sdata*) } :rw
  .bss (NOLOAD) : ALIGN(4) {
    __bss_start = .;
    *(.bss*) *(.sbss*) *(COMMON)
    . = ALIGN(4);
    __bss_end = .;
  }
  __stack_free = 0x4000 - __bss_end;
  ASSERT(__bss_end <= 0x3c00, "OS needs more than 4 pages including minimum 1 KiB stack")
  /DISCARD/ : { *(.comment*) *(.eh_frame*) *(.riscv.attributes*) }
}
