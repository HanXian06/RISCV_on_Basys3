OUTPUT_ARCH(riscv)
ENTRY(_start)
SECTIONS {
 . = 0;
 .text : { KEEP(*(.init)) *(.text*) __instructions_end = .; *(.rodata*) *(.srodata*) }
 . = ALIGN(4096);
 __code_end = .;
 .data : { *(.data*) *(.sdata*) }
 .bss : { *(.bss*) *(.sbss*) *(COMMON) }
 __image_end = .;
 ASSERT(__image_end <= 0x1f000, "user image overlaps reserved page")
 /DISCARD/ : { *(.comment*) *(.eh_frame*) *(.riscv.attributes*) }
}
