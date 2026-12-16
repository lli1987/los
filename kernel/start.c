#define NCPU 8

__attribute__((aligned(16))) char stack0[4096*NCPU];

static inline unsigned long r_mhartid(void) {
    unsigned long x;
    asm volatile("csrr %0, mhartid": "=r"(x));
    return x;
}

#define UART0 0x10000000L
#define UART_THR ((volatile unsigned char *)(UART0+0))

static void uart_putc(char c) {
    *UART_THR = c;
}

void start(void) {
    if (r_mhartid() != 0) {
        for(;;)
            asm volatile("wfi");
    }

    const char *msg = "hello\n";
    for (const char *p = msg; *p; p++)
        uart_putc(*p);

    for (;;)
        ;
}
