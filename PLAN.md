# los — a small xv6-style OS for RISC-V

Goal: build a small Unix-like kernel for RISC-V (rv64, QEMU `virt` machine) by hand, one
milestone at a time. Each milestone ends with something you can **run and see**, and
each one builds on the one before it.

Reference material:
- OSTEP (the book you're reading). Chapters are listed for each milestone.
- xv6-riscv source + the *xv6 book* (https://pdos.csail.mit.edu/6.1810/). Read the
  matching chapter **after** you try a milestone yourself, not before.
- RISC-V Privileged Spec (sections on `mstatus`, `sstatus`, `satp`, `stvec`, `scause`, Sv39).

Ground rules:
- Write the code yourself. Compare with xv6 only when you're stuck or after it works.
- Keep a `NOTES.md` with what surprised you at each milestone.
- Commit at the end of every milestone (`git tag m3` etc.) so you can diff your progress.

---

## M0 — Toolchain & "hello from bare metal"

**Build:** Install the cross toolchain and QEMU. Write `entry.S` (set up a stack, jump
to C), `start.c`, and a linker script that loads the kernel at `0x80000000`. Print one
character by writing directly to the UART at `0x10000000`.

**Learn:** how a machine boots, what a linker script does, M-mode, and why C needs a
stack before it can run.

**Done when:** `make qemu` prints `hello` and halts. `make qemu-gdb` lets you step
through `entry.S` in gdb.

```sh
brew install qemu riscv64-elf-gcc riscv64-elf-gdb   # or riscv-software-src/riscv/riscv-tools
```

## M1 — Kernel console & printf

**Build:** Initialize the UART (16550) properly. Add a `kprintf` that supports `%d %x %p %s`,
and a `panic()`.

**Learn:** memory-mapped I/O, varargs.

**Done when:** `kprintf("x=%d p=%p\n", 42, &x)` works, and `panic("boom")` prints a
message and spins.

## M2 — Traps & timer interrupts (M-mode → S-mode)

**Build:** In `start.c`, delegate exceptions and interrupts to S-mode, program the timer
(CLINT, or the `sstc` extension), and `mret` into S-mode `main()`. Write `kernelvec.S`
to save and restore registers, plus `kerneltrap()` to decode `scause`.

**Learn:** privilege levels, trap vectors, saving and restoring context. This is the
mechanism behind *limited direct execution*.

**OSTEP:** Ch. 6 (Limited Direct Execution).

**Done when:** A tick counter prints every ~100ms. Dividing by zero or loading a bad
address gives a clean "unexpected scause=… sepc=…" panic.

## M3 — Physical memory allocator

**Build:** A free-list page allocator (`kalloc` / `kfree`) over the RAM between the end
of the kernel and `PHYSTOP`.

**Learn:** free-space management, why page-sized allocation keeps things simple.

**OSTEP:** Ch. 17 (Free-Space Management).

**Done when:** A self-test allocates every page, frees them all, and gets the same count
back. Freed pages are filled with junk (`0x01`) to catch use-after-free.

## M4 — Paging (kernel page table)

**Build:** Sv39 three-level page tables: `walk()`, `mappages()`. Build a kernel page table
that direct-maps RAM and devices (UART, PLIC, virtio). Write `satp` and `sfence.vma`.

**Learn:** multi-level page tables, PTE bits (R/W/X/U/V), and the TLB.

**OSTEP:** Ch. 18–20 (Paging, TLBs, Smaller Tables).

**Done when:** The kernel keeps running after paging is on. A deliberately unmapped access
causes a page fault that your trap handler reports with `stval`.

## M5 — The first user process

**Build:** `struct proc`, a per-process user page table, a trampoline page mapped at the
same virtual address in both kernel and user space, a trapframe, and `usertrap()` /
`usertrapret()`. Embed a tiny hand-written user program (`initcode`) and `sret` into it.

**Learn:** the process abstraction, address spaces, and the kernel↔user boundary. This is
the hardest milestone, so budget the most time for it.

**OSTEP:** Ch. 4 (Processes), 13 (Address Spaces).

**Done when:** A user program executes `ecall`, the kernel catches it, prints
"syscall from user", and returns to the user program.

## M6 — System calls

**Build:** A syscall table and argument fetching (`argint`, `argaddr`, `copyin`,
`copyout`, `copyinstr`). First syscalls: `write` (console only), `getpid`, `exit`.
Add a user-space `usys.S` and a minimal `ulib.c` with `printf`.

**Learn:** the syscall ABI, and why the kernel must never trust user pointers.

**OSTEP:** Ch. 5 (Process API).

**Done when:** A user program written in C calls `printf("hello from pid %d\n", getpid())`.

## M7 — Multiple processes & scheduler

**Build:** A process table, `swtch.S` (context switch), a per-CPU `scheduler()` loop,
and `yield()` on timer interrupts. Start with round-robin.

**Learn:** context switching and preemption.

**OSTEP:** Ch. 7 (Scheduling), 8 (MLFQ).

**Done when:** Two user processes printing `A` and `B` in loops interleave on screen.
**Stretch:** implement MLFQ or lottery scheduling and add a `getpinfo` syscall to observe it.

## M8 — fork / exec / wait / exit + sbrk

**Build:** `fork` (copy the page table), `exit`/`wait` with zombies and reparenting,
`sleep`/`wakeup`, `sbrk` with `uvmalloc`/`uvmdealloc`. `exec` from an ELF image embedded
in the kernel (there's no file system yet).

**Learn:** the Unix process lifecycle. This is the payoff for the Virtualization part.

**OSTEP:** Ch. 5 again, Ch. 14 (Memory API).

**Done when:** `init` forks a child that execs another program. The parent waits and
prints the exit status. `malloc` works in user space.
**Stretch:** copy-on-write fork (Ch. 21–23 ideas), lazy `sbrk` allocation.

---

> The milestones above cover **Virtualization**, which you've finished. The ones below
> line up with OSTEP's **Concurrency** and **Persistence** parts. Reading those chapters
> as you reach each milestone works well.

## M9 — Locks & multicore

**Build:** `spinlock` (with `push_off`/`pop_off` to disable interrupts), `sleeplock`.
Boot every hart (`-smp 3`), give each CPU its own scheduler, and add locks to the proc
table, the allocator, and the console. Add the PLIC so UART input works via interrupts.

**Learn:** races, atomics (`amoswap`), the interrupt/lock interaction, deadlock.

**OSTEP:** Ch. 26–32 (Concurrency).

**Done when:** It boots on 3 harts, and a stress test with many forks and exits runs
for minutes without crashing. Typing on the keyboard echoes.

## M10 — Disk driver & buffer cache

**Build:** A virtio-blk driver (descriptor rings, interrupt completion), and a buffer
cache with LRU (`bread` / `bwrite` / `brelse`).

**Learn:** device drivers, DMA, I/O and interrupts.

**OSTEP:** Ch. 36 (I/O Devices), 37 (Hard Disks).

**Done when:** You can write a block, reboot, and read the same data back.

## M11 — File system

**Build:** In layers, the way xv6 does it: write-ahead **log** → **inodes** (with direct
and indirect blocks) → **directories** → **path names** → **file descriptors**. Write an
`mkfs` tool that runs on your Mac to build the disk image. Syscalls: `open read write
close dup link unlink mkdir chdir fstat`. Then change `exec` to load programs from disk.

**Learn:** on-disk data structures and crash consistency.

**OSTEP:** Ch. 39–42 (Files & Directories, FS Implementation, FFS, Journaling).

**Done when:** You can create a file, write to it, reboot, and the file is still there.
Killing QEMU in the middle of a write never corrupts the file system.

## M12 — Pipes & a shell

**Build:** `pipe` syscall, console as a device file, and a user-space `sh` with `|`,
`<`, `>`, `&`, `;`. User programs: `ls cat echo grep wc mkdir rm kill`.

**Done when:** `ls | grep README | wc` works in your shell. 🎉 You have a small Unix.

---

## Optional extensions (pick any after M12)
- Copy-on-write fork, lazy allocation, `mmap`
- Signals (`sigalarm`) and user-level threads
- Large files (doubly-indirect blocks), symlinks
- A network driver (e1000) and a tiny UDP stack
- Port it to real hardware (VisionFive 2, Milk-V)

## Suggested layout
```
los/
  Makefile
  kernel/   entry.S start.c main.c uart.c printf.c trap.c kernelvec.S
            kalloc.c vm.c proc.c swtch.S trampoline.S syscall.c ...
  user/     usys.pl ulib.c printf.c init.c sh.c ...
  mkfs/     mkfs.c
```

## Rough time budget (part-time)
M0–M2: 1–2 weeks · M3–M4: 1 week · **M5: 1–2 weeks** · M6–M8: 2 weeks ·
M9: 1 week · M10–M11: 2–3 weeks · M12: 1 week
