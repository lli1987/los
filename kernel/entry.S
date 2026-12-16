#
# entry.S -- the very first code the kernel runs.
#
# QEMU (-bios none) starts every hart (CPU core) at 0x80000000 in
# machine mode, with all registers holding garbage. C code needs a
# valid stack pointer (sp), so set one up here, then jump to C.
#

	# Use a dedicated section so the linker script can place _entry
	# first, exactly at 0x80000000 (see *(.text.entry) in kernel.ld).
	.section .text.entry
	# Export the symbol so the linker (and ENTRY(_entry)) can see it.
	.global _entry

_entry:
	# Give each hart its own 4 KB stack inside the stack0 array
	# (defined in start.c):
	#
	#	sp = stack0 + (hartid + 1) * 4096
	#
	# The stack grows DOWN, so sp must start at the TOP (highest
	# address) of this hart's block -- hence hartid + 1, not hartid.
	la	sp, stack0		# sp = &stack0[0]
	li	a0, 4096		# a0 = stack size per hart
	csrr	a1, mhartid		# a1 = this hart's ID (0, 1, 2, ...)
	addi    a1, a1, 1		# a1 = hartid + 1
	mul     a0, a0, a1		# a0 = 4096 * (hartid + 1)
	add     sp, sp, a0		# sp = top of this hart's stack

	# Stack is ready -- jump into C: void start(void) in start.c.
	call    start

	# start() should never return. If it does, loop here forever
	# instead of running off into whatever bytes come next.
spin:
	j   spin
