# M0: how the boot code works

This explains every file involved in M0, from `make` to `hello` on the
screen. Addresses and disassembly are taken from the actual build
(`make`, then `riscv64-elf-nm -n` / `riscv64-elf-objdump -d kernel/kernel`).

Files:

| File | Role |
|---|---|
| `kernel/entry.S` | first instructions; sets up a stack per hart, calls C |
| `kernel/start.c` | first C code; parks extra harts, prints `hello` |
| `kernel/kernel.ld` | linker script; decides where everything goes in memory |
| `Makefile` | compiles, links, runs QEMU and gdb |

See also: [m0-review.md](m0-review.md) for review questions and answers.

---

## 1. The big picture

```
 BUILD (on your Mac)                          RUN (inside QEMU)
 ───────────────────                          ─────────────────
 entry.S ──gcc──► entry.o ─┐                  power on: every hart at pc = 0x1000
                           ├─ld + kernel.ld─►   │  QEMU reset ROM (a few instructions)
 start.c ──gcc──► start.o ─┘   kernel/kernel    ▼
                               (ELF file)     0x80000000  _entry      (entry.S)
                                  │             │  sp = stack0 + (hartid+1)*4096
                    qemu -kernel  │             ▼
                    loads it into ┘           start()                 (start.c)
                    RAM at 0x80000000           ├─ hart ≠ 0 → wfi forever
                                                └─ hart 0 → "hello\n" → UART → terminal
```

The hardware being emulated is QEMU's `virt` machine:

| Address | What's there |
|---|---|
| `0x00001000` | QEMU's reset ROM: the first code each hart runs; it jumps to `0x80000000` |
| `0x10000000` | UART (16550 serial port) registers |
| `0x80000000` | start of RAM; the kernel is loaded here |
| `0x80000000 + 128M` | end of RAM (`-m 128M`) |

`-bios none` tells QEMU not to load firmware (OpenSBI), so control goes
straight from the reset ROM to the kernel, in **machine mode** (M-mode), the
most privileged level.

---

## 2. `entry.S`: from reset to C

### Why it exists

C code assumes a valid stack pointer. The first thing almost any compiled
function does is push onto the stack (look at `start`'s first instructions:
`addi sp,sp,-16; sd ra,8(sp)`). At reset `sp` doesn't point anywhere useful,
so a few lines of assembly must set it before any C runs.

### Walkthrough

```asm
	.section .text.entry
	.global _entry
```
- `.section .text.entry` puts the following code in a section of its own,
  so `kernel.ld` can place it **first**, at exactly `0x80000000`.
- `.global _entry` makes the label visible to the linker, so the linker
  script's `ENTRY(_entry)` can refer to it.

```asm
_entry:
	la	sp, stack0		# sp = &stack0[0]
	li	a0, 4096		# a0 = stack size per hart
	csrr	a1, mhartid		# a1 = this hart's ID
	addi	a1, a1, 1		# a1 = hartid + 1
	mul	a0, a0, a1		# a0 = 4096 * (hartid + 1)
	add	sp, sp, a0		# sp = top of this hart's stack
```
Every hart runs this at the same time, so each one needs its **own** stack,
found by hart ID:

```
          sp = stack0 + (hartid + 1) * 4096

 stack0 + 12288 ◄─ hart 2 sp starts here   ┐
                   ↓ grows down            │ hart 2's 4 KB
 stack0 +  8192 ◄─ hart 1 sp starts here   ┐┘
                   ↓ grows down            │ hart 1's 4 KB
 stack0 +  4096 ◄─ hart 0 sp starts here   ┐┘
                   ↓ grows down            │ hart 0's 4 KB
 stack0         ───────────────────────────┘
```
The stack grows **down** (a push lowers `sp`), so `sp` starts at the **top**
of each block. That's why it's `hartid + 1`.

```asm
	call	start
spin:
	j	spin
```
`call` jumps to `start()` in C, saving the return address in `ra`. `start()`
never returns, but if it did, `spin` catches it in an infinite loop instead of
letting the CPU run into whatever bytes come next.

### What the assembler actually produced

Several of those instructions are **pseudo-instructions**, shorthand that the
assembler expands into real instructions:

```
80000000:  auipc  sp,0x1          ┐ la sp, stack0
80000004:  addi   sp,sp,16        ┘   (pc-relative: 0x80000000 + 0x1000 + 16 = 0x80001010)
80000008:  lui    a0,0x1          ← li a0, 4096   (0x1 << 12 = 4096)
8000000a:  csrr   a1,mhartid
8000000e:  addi   a1,a1,1
80000010:  mul    a0,a0,a1
80000014:  add    sp,sp,a0
80000016:  jal    8000001c <start>  ← call start  (the linker shortened it:
                                       start is close enough for one jal)
8000001a:  j      8000001a <spin>
```

Some addresses step by 2 instead of 4: those are **compressed** (16-bit)
instructions from the `C` extension in `rv64gc`.

Useful terms:
- **register names:** `sp` stack pointer, `ra` return address, `a0`–`a7`
  arguments/return values, `t0`–`t6` temporaries, `s0`–`s11` saved registers.
- **CSR** (Control and Status Register): special registers that control the
  CPU, such as `mhartid`, `mstatus`, `satp`. Read with `csrr`, write with
  `csrw`.

---

## 3. `start.c`: the first C code

### `stack0`: memory for the stacks

```c
#define NCPU 8
__attribute__((aligned(16))) char stack0[4096*NCPU];
```
- 8 × 4 KB = 32 KB, one stack per possible hart. `-smp` must be ≤ `NCPU`.
- Only `entry.S` uses it, by name. The linker connects the two.
- `aligned(16)`: the RISC-V calling convention requires `sp` to be a
  multiple of 16. Because 4096 is too, every hart's `sp` stays aligned.
- It has no initializer, so it goes in **`.bss`**, which takes no space in
  the kernel file (see §5).

### `r_mhartid()`: reading a CSR from C

```c
static inline unsigned long r_mhartid(void) {
    unsigned long x;
    asm volatile("csrr %0, mhartid": "=r"(x));
    return x;
}
```
GCC inline assembly has the form `asm("template" : outputs : inputs)`:
- `"csrr %0, mhartid"` is the instruction; `%0` stands for operand 0.
- `"=r"(x)`: operand 0 is any general register (`r`), the instruction writes
  it (`=`), and its value ends up in the C variable `x`.
- `volatile` stops the compiler from deleting or moving the instruction.
- `static inline`: private to this file and inlined, so in the final kernel
  it's a single `csrr` instruction inside `start` with no function of its own.
  That's why `nm` doesn't list it.

### The UART: memory-mapped I/O

```c
#define UART0 0x10000000L
#define UART_THR ((volatile unsigned char *)(UART0+0))

static void uart_putc(char c) {
    *UART_THR = c;
}
```
- On `virt`, the 16550 UART's registers are **memory-mapped** at
  `0x10000000`. A store to that address goes to the device, not to RAM.
- Register 0 is **THR** (Transmit Holding Register): writing a byte sends
  it out the serial port. QEMU `-nographic` connects the serial port to
  your terminal.
- `volatile` makes every store actually happen, in order. Without it the
  compiler could keep only the last of the six stores (they all go to the
  same address and are never read back).
- `*UART_THR = c` compiles to one `sb` (store byte) instruction. At this
  stage, that one store is the whole device driver.
- This works only because QEMU's UART is always ready. A real UART must be
  polled (LSR "transmit empty" bit) before each write. That's part of M1.

### `start()`

```c
void start(void) {
    if (r_mhartid() != 0) {
        for(;;)
            asm volatile("wfi");
    }
```
All harts arrive here. Every hart except 0 **parks**: `wfi` (wait for
interrupt) puts the core into a low-power sleep. The loop is needed because
`wfi` may return without any interrupt (the spec allows it). Without parking,
all three harts would print at once and the output would be interleaved.

```c
    const char *msg = "hello\n";
    for (const char *p = msg; *p; p++)
        uart_putc(*p);
```
The string literal is 7 bytes (`h e l l o \n \0`) in `.rodata`. The loop walks
a pointer through it and stops at the `\0`.

```c
    for (;;)
        ;
}
```
Nothing else to do yet. `start()` must not return. In M2, this is where the
kernel will switch from M-mode to supervisor mode with `mret`.

### Freestanding C

There's no OS and no C library underneath, so:
- no `printf`, `malloc`, `memcpy`, … unless you write them;
- the compiler flags `-ffreestanding -nostdlib` say so;
- headers provided by the **compiler** itself (`<stdarg.h>`, `<stdint.h>`,
  `<stddef.h>`) still work. You'll use `<stdarg.h>` for `kprintf` in M1.

---

## 4. `kernel.ld`: where everything goes

### What the linker does

Each `.o` file starts its sections at address 0 and contains
**relocations**: placeholders such as "put the address of `start` here" or
"put the address of `stack0` here". The linker:

1. **lays out** all input sections at final addresses (following `kernel.ld`),
2. records where every **symbol** ended up,
3. **patches** every relocation with the real address.

### Walkthrough

```ld
OUTPUT_ARCH("riscv")
ENTRY(_entry)
```
`ENTRY` writes `_entry`'s address into the ELF header's entry-point field.
It doesn't place any code; the rules below do.

```ld
SECTIONS
{
	. = 0x80000000;
```
`.` is the **location counter**, the current address. The linker works from top
to bottom, placing things at `.` and moving it forward. Without this line
it would start at a default address, and nothing would be at `0x80000000`.

```ld
	.text : {
		*(.text.entry)
		*(.text .text.*)
	}
```
Creates the output section `.text`. Patterns are matched **in order**, and
each input section is used once:
- `*(.text.entry)`: the `.text.entry` section from every file (`*`), which
  is only `entry.o`. It's placed first, so `_entry` is at `0x80000000`.
- `*(.text .text.*)`: all other code. Both forms are needed: `.text.*` does
  **not** match a section named exactly `.text`.

```ld
	. = ALIGN(0x1000);
	PROVIDE(etext = .);
```
Round up to the next 4 KB page and define the symbol `etext` there. In M4,
paging maps everything below `etext` as read+execute and everything above as
read+write, which only works if code and data are on separate pages.

```ld
	.rodata : { *(.srodata .srodata.*) *(.rodata .rodata.*) }
	.data   : { *(.sdata .sdata.*)     *(.data .data.*)     }
	.bss    : { *(.sbss .sbss.*)       *(.bss .bss.*)  *(COMMON) }
```
| Section | Contains | In this kernel |
|---|---|---|
| `.rodata` | read-only data, string literals | `"hello\n"` (GCC names it `.rodata.str1.8`) |
| `.data` | initialized globals | nothing yet |
| `.bss` | zero-initialized globals | `stack0` |

The `.s*` names are RISC-V "small data" sections: GCC may put small globals
there. Any section the script doesn't mention becomes an **orphan**, and the
linker places it by guessing, so list them explicitly.

```ld
	. = ALIGN(0x1000);
	PROVIDE(end = .);
}
```
`end` marks the first free page after the kernel. In M3, the page allocator
uses all memory from `end` up to the end of RAM.

`PROVIDE` defines a symbol only if some code uses it. That's why `etext`
and `end` don't show up in `nm` yet. C code will use them like this:
`extern char end[];`.

### The result

```
0x80000000  .text    _entry (entry.S), spin, start (start.c)
0x80001000  .rodata  "hello\n"              ← new page (ALIGN)
0x80001010  .bss     stack0 (32 KB)
0x8000a000  end      first free page
```

### Memory map in detail

Higher addresses are at the top. Ranges are inclusive. Taken from
`riscv64-elf-nm -nS`, `objdump -h` and `objdump -s -j .rodata`.

```
  address                contents                                 from
 ─────────────────────┬──────────────────────────────────────────┬───────────
 0x88000000           │  (end of RAM, -m 128M)                   │
                      ├──────────────────────────────────────────┤
 0x8000a000           │                                          │
   ...                │  free memory (~128 MB)                   │  M3: kalloc
 0x87ffffff           │  handed out by the page allocator later  │  hands this out
 0x8000a000  ◄── end  ├──────────────────────────────────────────┤
 0x80009010 -         │  padding (ALIGN 0x1000)                  │  kernel.ld
 0x80009fff           │                                          │
                      ├══════════════ .bss ══════════════════════┤
 0x80004010 -         │  stack0 blocks 3-7 (harts 3-7, unused    │
 0x8000900f           │  with -smp 3)                            │
                      ├──────────────────────────────────────────┤
 0x80003010 -         │  hart 2 stack       sp starts 0x80004010 │
 0x8000400f           │                     ↓ grows down         │  start.c
                      ├──────────────────────────────────────────┤  stack0[32768]
 0x80002010 -         │  hart 1 stack       sp starts 0x80003010 │
 0x8000300f           │                     ↓ grows down         │
                      ├──────────────────────────────────────────┤
 0x80001010 -         │  hart 0 stack       sp starts 0x80002010 │
 0x8000200f           │                     ↓ grows down         │
 0x80001010  ◄─stack0 ├══════════════════════════════════════════┤
 0x80001007 -         │  padding (stack0 needs 16-byte align)    │
 0x8000100f           │                                          │
                      ├════════════ .rodata ═════════════════════┤
 0x80001000 -         │  68 65 6c 6c 6f 0a 00                    │  start.c
 0x80001006           │   h  e  l  l  o \n \0                    │  string literal
 0x80001000 ◄─ etext  ├══════════════════════════════════════════┤
 0x80000058 -         │  padding (ALIGN 0x1000: data starts on   │  kernel.ld
 0x80000fff           │  a new page)                             │
                      ├═════════════ .text ══════════════════════┤
 0x8000001c -         │  start()          (0x3c = 60 bytes)      │  start.c
 0x80000057           │                                          │
 0x8000001a -         │  spin: j spin                            │  entry.S
 0x8000001b           │                                          │
 0x80000000 -         │  _entry: set sp, call start              │  entry.S
 0x80000019           │  (.text.entry, placed first)             │
 0x80000000 ◄─ _entry ├══════════════════════════════════════════┤ ◄─ start of RAM;
                      │                                          │    reset ROM jumps here
   ...                │  (other devices: PLIC, virtio, ...)      │
                      ├──────────────────────────────────────────┤
 0x10000000           │  UART 16550 registers                    │  QEMU device
                      │  +0 = THR: a byte stored here is printed │  (start.c writes
                      ├──────────────────────────────────────────┤   to it)
   ...                │                                          │
                      ├──────────────────────────────────────────┤
 0x00001000           │  QEMU reset ROM: first code each hart    │  QEMU
                      │  runs; jumps to 0x80000000               │
 ─────────────────────┴──────────────────────────────────────────┴───────────
```

Things to notice:
- **Only about 36 KB of RAM is used**, and most of it is `stack0`. The
  kernel's code is 88 bytes (`0x58`) and its data is 7 bytes.
- **The padding is deliberate.** `ALIGN(0x1000)` puts code and data on
  separate pages (for M4 permissions), and puts `end` on a page boundary
  (for the M3 allocator). The 9 bytes before `stack0` are there because
  `aligned(16)` requires it.
- **Each hart's `sp` starts just past its own block**, the first address of the
  next block, and the first push moves it down into its own block. These are
  the same `sp` values gdb shows after `entry.S` runs (e.g. hart 2:
  `0x80004010`).
- **The UART and the reset ROM aren't RAM.** They're part of the
  `virt` machine's address space, but they aren't loaded from `kernel/kernel`.

---

## 5. The ELF file vs. memory

```
$ riscv64-elf-readelf -lW kernel/kernel
  Type  Offset   VirtAddr           FileSiz  MemSiz   Flg
  LOAD  0x001000 0x0000000080000000 0x001007 0x009010 RWE
```
- QEMU's `-kernel` reads this **program header**: "copy `FileSiz` bytes from
  the file to `0x80000000`, and reserve `MemSiz` bytes in memory."
- `MemSiz` > `FileSiz` because of `.bss`: the file records only its size,
  and memory is supposed to be zeroed. Nothing in the kernel clears `.bss` yet;
  it works because QEMU starts with zeroed RAM.
- `RWE`: code and data share one segment that is readable, writable and
  executable. That doesn't matter until paging (M4). The linker warning is
  silenced with `--no-warn-rwx-segments` in the Makefile.

---

## 6. The Makefile

```
make           → gcc -c entry.S → entry.o
                 gcc -c start.c → start.o
                 ld -T kernel.ld entry.o start.o → kernel/kernel
make qemu      → qemu-system-riscv64 -machine virt -bios none -kernel kernel/kernel
                                     -m 128M -smp 3 -nographic
make qemu-gdb  → same, plus -S (freeze at start) -gdb tcp::26000
make gdb       → riscv64-elf-gdb kernel/kernel, connected to :26000
```

Key compiler flags:

| Flag | Why |
|---|---|
| `-march=rv64gc -mabi=lp64d` | 64-bit RISC-V with the standard extensions (G = IMAFD, C = compressed) |
| `-mcmodel=medany` | code that can sit at any address, such as `0x80000000`. Without it you get "relocation truncated to fit" |
| `-ffreestanding -nostdlib` | no OS, no C library |
| `-fno-pie -fno-stack-protector` | plain absolute code; no stack canaries (they need runtime support) |
| `-Wall -Werror -O -g` | strict warnings; some optimization; debug info for gdb |
| `-MD` | writes `.d` files listing headers, so editing a header rebuilds what uses it |

Linker flags: `-T kernel.ld` (use our script), `-z max-page-size=4096` (no
64 KB padding).

Quitting QEMU: **Ctrl-A, then X** (with `-nographic`, Ctrl-C goes to the
guest).

---

## 7. Seeing it for yourself

```sh
riscv64-elf-objdump -dr kernel/entry.o    # before linking: addresses from 0, relocations
riscv64-elf-objdump -d  kernel/kernel     # after linking: real addresses
riscv64-elf-nm -n kernel/kernel           # symbols sorted by address
riscv64-elf-objdump -h kernel/kernel      # sections, addresses, sizes
riscv64-elf-readelf -lW kernel/kernel     # program headers (what QEMU loads)
```

In gdb (`make qemu-gdb`, then `make gdb` in a second terminal):

```
(gdb) x/5i $pc          # you're in QEMU's reset ROM at 0x1000
(gdb) b _entry
(gdb) c
(gdb) layout regs       # watch registers change
(gdb) si                # step one instruction; press Enter to repeat
(gdb) b start
(gdb) c
(gdb) info threads      # one thread per hart
```
