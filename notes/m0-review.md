# M0 review questions

Answers refer to this repo's actual build (`make`, then inspect with
`riscv64-elf-objdump` / `readelf`).

---

## 1. Why can't `start()` be the first code that runs?

Because compiled C code assumes a valid stack, and at reset there isn't one.

Look at the first instructions GCC generated for `start()`:

```
8000001c <start>:
    addi  sp,sp,-16      # make room for a stack frame
    sd    ra,8(sp)       # save return address onto the stack
    sd    s0,0(sp)       # save frame pointer onto the stack
```

Before any line of your C runs, the function writes to memory at `sp`. At reset
`sp` holds whatever value the hardware left there (on QEMU, 0), so those
stores go to a meaningless address and fault or corrupt memory. Nothing in C
can set `sp` first, because the compiler-generated prologue always runs before
your code.

Two smaller reasons:
- Each hart needs its **own** stack, chosen by `mhartid`. That calculation has
  to happen before any stack is used.
- The code at `0x80000000` must be a known instruction. You control the exact
  placement of an assembly label in its own section. You don't control where
  the compiler puts a C function or what its first instruction is.

So `entry.S` does the minimum (set `sp`) and then `call start`.

## 2. What would break if `entry.S` used `hartid` instead of `hartid + 1`?

The stack grows **down**, so `sp` must start at the **top** of each hart's
4 KB block. With `hartid`, every hart's `sp` would start at the **bottom** of
its block:

- **Hart 0:** `sp = stack0`, the very start of the array. Its first push
  writes *below* the array, into whatever the linker placed before it.
- **Hart k (k ≥ 1):** `sp` = the bottom of block k, which is the top of block
  k-1. So hart k uses hart k-1's stack. The last block is never used.

In this kernel the damage is easy to predict:

```
.rodata  0x80001000   "hello\n"
.bss     0x80001010   stack0
```

Hart 0's `sp` would be `0x80001010`. `start()`'s prologue (`addi sp,sp,-16`;
`sd ra,8(sp)`; `sd s0,0(sp)`) would then write 16 bytes at `0x80001000`,
**overwriting the "hello\n" string** before the loop prints it. You'd see
garbage or nothing.

The general lesson: a stack bug corrupts *some other* data, so the symptom
shows up somewhere that looks unrelated.

## 3. Why does `UART_THR` need `volatile`?

Without `volatile`, the compiler assumes `0x10000000` is ordinary memory, and
it's allowed to optimize ordinary memory accesses:

- **Merge or drop stores.** The loop writes `h`,`e`,`l`,`l`,`o`,`\n` to the
  same address, and nothing reads them back. To the compiler, only the last
  store matters, so it may emit just one store (`\n`), or none at all.
- **Reorder** accesses relative to other memory operations.
- **Cache a value in a register** instead of reading it again. This matters
  for *reads* such as polling the UART's status register in M1: without
  `volatile`, a loop that waits for a status bit could read it once and spin
  forever.

A store to a device register is an **action** (send a byte), not just a value
being saved. `volatile` tells the compiler that every access in the source must
happen, exactly as written and in program order.

`volatile` only constrains the **compiler**. It doesn't stop the **CPU** or
the bus from reordering memory accesses. For that you'll later need fence
instructions (`fence`, `__sync_synchronize()`), for example when talking to
virtio devices.

## 4. What does the linker script do that `ENTRY(_entry)` alone doesn't?

`ENTRY(_entry)` only writes `_entry`'s address into the **ELF header's entry
point field**. It doesn't move or place anything. gdb and some loaders read it.

The linker script controls the layout:

- **`. = 0x80000000;`** sets where the kernel lives. Without it, `ld`'s default
  script places code around `0x10000`, so nothing would be at `0x80000000`
  when QEMU's reset ROM jumps there.
- **`*(.text.entry)` first** puts `_entry`'s instruction at exactly
  `0x80000000`, regardless of the order of `.o` files on the command line.
- **Explicit `.rodata`/`.data`/`.bss` rules** (including RISC-V's `.s*`
  small-data variants) group every input section deliberately, so the linker
  doesn't guess where to put "orphan" sections like `.rodata.str1.8`.
- **`ALIGN(0x1000)`** keeps code and data on separate pages, so paging can
  give them different permissions (M4).
- **Symbols** like `etext` and `end` export layout facts to C code (`end` is
  where the page allocator in M3 starts).

In short: `ENTRY` names the starting address; the script makes sure the code
is actually there.

## 5. Why is `kernel/kernel` smaller on disk than in memory?

```
$ ls -l kernel/kernel
11992 bytes

$ riscv64-elf-readelf -lW kernel/kernel
  Type  Offset   VirtAddr           ...  FileSiz  MemSiz
  LOAD  0x001000 0x0000000080000000 ...  0x001007 0x009010
```

The loadable segment is **0x1007 bytes in the file** but **0x9010 bytes
(about 36 KB) in memory**. The difference is `.bss`:

```
.bss   size 0x8000   (stack0: 32 KB)
```

`.bss` holds variables that start as zero, like `stack0[]`. Storing 32 KB of
zeros in the file would be wasteful, so `.bss` is a `NOBITS` section: the ELF
file records only its **address and size**. The loader (here QEMU's `-kernel`)
reserves that memory and is supposed to zero it.

The whole file (11992 bytes) also contains things that are never loaded: the
ELF header, section headers, the symbol table, and `-g` debug info for gdb.

Watch out: nothing in your kernel zeroes `.bss` yet. QEMU starts with zeroed
RAM, so it works today. On real hardware, or after a soft reboot, `.bss` could
contain garbage, which is why many kernels clear `.bss` in `entry.S` before
calling C.
