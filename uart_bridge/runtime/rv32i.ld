OUTPUT_ARCH(riscv)
ENTRY(_start)

MEMORY
{
    IMEM   (rx) : ORIGIN = 0x0000, LENGTH = 0x0FFC
    FINISH (rx) : ORIGIN = 0x0FFC, LENGTH = 0x0004
    DMEM   (rw) : ORIGIN = 0x1000, LENGTH = 0x5800
    STACK  (rw) : ORIGIN = 0x6800, LENGTH = 0x1000
    RESULT (rw) : ORIGIN = 0x7800, LENGTH = 0x0800
}

PHDRS
{
    code   PT_LOAD FLAGS(5);
    data   PT_LOAD FLAGS(6);
    result PT_LOAD FLAGS(6);
}

SECTIONS
{
    .text ORIGIN(IMEM) :
    {
        KEEP(*(.text.bridge_start))
        *(.text .text.* .gnu.linkonce.t.*)
    } > IMEM :code

    .finish ORIGIN(FINISH) :
    {
        KEEP(*(.finish))
    } > FINISH :code

    .rodata : ALIGN(4)
    {
        *(.rodata .rodata.* .srodata .srodata.* .gnu.linkonce.r.*)
    } > DMEM :data

    .data : ALIGN(4)
    {
        *(.data .data.* .sdata .sdata.* .gnu.linkonce.d.* .gnu.linkonce.s.*)
    } > DMEM :data

    .bss (NOLOAD) : ALIGN(4)
    {
        *(.bss .bss.* .sbss .sbss.* .scommon .gnu.linkonce.b.* .gnu.linkonce.sb.*)
        *(COMMON)
    } > DMEM :data

    .result ORIGIN(RESULT) :
    {
        KEEP(*(.result .result.*))
    } > RESULT :result

    /* Fail explicitly for features needing startup, thread or dynamic-linking support. */
    .unsupported :
    {
        KEEP(*(.preinit_array* .init_array* .fini_array* .ctors* .dtors* .init .fini))
        KEEP(*(.tdata* .tbss* .tcommon))
        *(.got .got.* .igot.* .plt .plt.* .iplt .interp .dynamic)
    } > DMEM :NONE

    .riscv.attributes 0 : { *(.riscv.attributes) } :NONE

    /DISCARD/ :
    {
        *(.comment .note.GNU-stack .eh_frame .eh_frame.* .gcc_except_table*)
    }

    __global_pointer$ = ORIGIN(DMEM) + 0x800;
    __stack_top = ORIGIN(STACK) + LENGTH(STACK);

    ASSERT(_start == ORIGIN(IMEM), "_start must be at byte address 0x0")
    ASSERT(SIZEOF(.text) <= LENGTH(IMEM), "IMEM overflow: program exceeds 4092 bytes")
    ASSERT(ADDR(.finish) == ORIGIN(FINISH) && SIZEOF(.finish) == 4,
           "The finish instruction must occupy byte address 0x0FFC")
    ASSERT(ADDR(.bss) + SIZEOF(.bss) <= ORIGIN(STACK), "Static DMEM overlaps the stack")
    ASSERT((__stack_top & 15) == 0 && __stack_top == ORIGIN(RESULT), "Invalid ABI stack bounds")
    ASSERT(SIZEOF(.result) <= LENGTH(RESULT), "Result exceeds 2048 bytes")
    ASSERT(SIZEOF(.unsupported) == 0, "Unsupported global initialization, TLS, or dynamic linking")
}
