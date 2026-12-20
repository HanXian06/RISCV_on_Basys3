.section .init,"ax"
.global _start
_start:
    li sp,0x4000
    la t0,kernel_fault
    csrw mtvec,t0
    csrw mstatus,zero
    la t0,__bss_start
    la t1,__bss_end
1:  bgeu t0,t1,2f
    sw zero,0(t0)
    addi t0,t0,4
    j 1b
2:  call boot
kernel_fault:
    li sp,0x4000
    tail fatal

// mscratch 在用户态始终指向当前进程的 Context。
// 直接存到进程表。内核只在调度开始时打开用户态中断，内核内不嵌套。
.align 2
trap:
    csrrw sp,mscratch,sp
    sw t0,20(sp)
    la t0,kernel_fault
    csrw mtvec,t0
    csrr t0,mscratch
    sw t0,8(sp)
    csrr t0,mepc
    sw t0,128(sp)
    .irp r,1,3,4,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    sw x\r,4*\r(sp)
    .endr
    mv a0,sp
    li sp,0x4000
    tail dispatch

.global enter_user
enter_user:
    mv sp,a0
    csrw mscratch,sp
    lw t0,128(sp)
    csrw mepc,t0
    csrw mstatus,zero
    la t0,trap
    csrw mtvec,t0
    .irp r,1,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31
    lw x\r,4*\r(sp)
    .endr
    lw sp,8(sp)
    mret
