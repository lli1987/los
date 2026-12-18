//
// start.c -- the first C code the kernel runs.
//
// entry.S sets up a stack for each hart (CPU core), then calls start().
// For M0 we run in machine mode, pick one hart to do the work, and print
// "hello" by writing straight to the UART.
//

// Maximum number of harts we support. QEMU's -smp must not exceed this,
// or the extra harts would get stacks past the end of stack0.
#define NCPU 8

// One 4 KB stack per hart. Nothing in C uses this directly: entry.S
// refers to it by name and sets  sp = stack0 + (hartid + 1) * 4096.
// The RISC-V calling convention requires sp to be 16-byte aligned.
// It has no initializer, so it lives in .bss (zero-filled, not stored
// in the kernel file).
__attribute__((aligned(16))) char stack0[4096*NCPU];

// Read the mhartid CSR: which hart is running this code?
// C has no syntax for CSRs, so use inline assembly:
//   "csrr %0, mhartid"  the instruction; %0 is filled in by the compiler
//   "=r"(x)             %0 is any register (r), written (=), result -> x
// volatile keeps the compiler from deleting or moving the instruction.
static inline unsigned long r_mhartid(void) {
    unsigned long x;
    asm volatile("csrr %0, mhartid": "=r"(x));
    return x;
}

// QEMU's virt machine maps a 16550 UART (serial port) at this address.
// Reads and writes here go to the device's registers, not to RAM.
#define UART0 0x10000000L
// Register 0, THR (Transmit Holding Register): writing a byte here sends
// it out the serial port, which QEMU -nographic shows in your terminal.
// volatile: every write is a real device action, so the compiler must not
// merge, reorder, or drop any of them.
#define UART_THR ((volatile unsigned char *)(UART0+0))

// Send one character. This works on QEMU because its UART is always
// ready. Real hardware must first wait for the "transmit empty" bit in
// the Line Status Register (LSR) -- that comes in M1.
static void uart_putc(char c) {
    *UART_THR = c;
}

// Called from entry.S on every hart, in machine mode, with a valid stack.
// Must never return.
void start(void) {
    // Only hart 0 continues. The others sleep forever; otherwise every
    // hart would print at once and the output would be interleaved.
    // wfi ("wait for interrupt") sleeps cheaply. No interrupts are enabled
    // yet, but wfi may wake up spuriously, so loop.
    if (r_mhartid() != 0) {
        for(;;)
            asm volatile("wfi");
    }

    // The string literal is stored in .rodata. Walk it until the '\0'
    // terminator, sending one byte at a time.
    const char *msg = "hello\n";
    for (const char *p = msg; *p; p++)
        uart_putc(*p);

    // Nothing else to do yet. Returning would go back to entry.S's spin
    // loop; staying here makes the intent explicit.
    for (;;)
        ;
}
