    .option norvc
    .option norelax

    .section .text.bridge_start, "ax", @progbits
    .balign 4
    .globl _start
    .type _start, @function
_start:
    la sp, __stack_top
    la gp, __global_pointer$
    /* The host already loaded data and cleared BSS before applying inputs. */
    li a0, 0
    li a1, 0
    call main
    j __bridge_finish
    .size _start, . - _start

    .section .finish, "ax", @progbits
    .balign 4
    .globl __bridge_finish
    .type __bridge_finish, @function
__bridge_finish:
    jal zero, __bridge_finish
    .size __bridge_finish, . - __bridge_finish

    .section .note.GNU-stack, "", @progbits
