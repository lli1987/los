OUTPUT_ARCH("riscv")
ENTRY(_entry)

SECTIONS
{
	/* QEMU (-bios none) jumps here on boot. */
	. = 0x80000000;

	.text : {
		*(.text.entry)		/* entry.S first, so _entry == 0x80000000 */
		*(.text .text.*)	/* then all other code */
	}

	/* Put data on its own page so code and data can get different
	   permissions once paging is on (M4). */
	. = ALIGN(0x1000);
	PROVIDE(etext = .);

	.rodata : {
		*(.srodata .srodata.*)	/* RISC-V "small" read-only data */
		*(.rodata .rodata.*)	/* string literals, const globals */
	}

	.data : {
		*(.sdata .sdata.*)	/* small initialized globals */
		*(.data .data.*)	/* initialized globals */
	}

	.bss : {
		*(.sbss .sbss.*)	/* small zero-initialized globals */
		*(.bss .bss.*)		/* zero-initialized globals (stack0) */
		*(COMMON)
	}

	/* First free address after the kernel; the page allocator (M3)
	   hands out memory from here up to the end of RAM. */
	. = ALIGN(0x1000);
	PROVIDE(end = .);
}
