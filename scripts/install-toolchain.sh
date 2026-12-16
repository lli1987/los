#!/usr/bin/env bash
# Install the RISC-V cross toolchain and QEMU on macOS via Homebrew.
set -euo pipefail

if ! command -v brew >/dev/null 2>&1; then
  echo "error: Homebrew not found. Install it from https://brew.sh first." >&2
  exit 1
fi

pkgs=(qemu riscv64-elf-gcc riscv64-elf-gdb)

for pkg in "${pkgs[@]}"; do
  if brew list --formula "$pkg" >/dev/null 2>&1; then
    echo "==> $pkg already installed"
  else
    echo "==> installing $pkg"
    brew install "$pkg"
  fi
done

echo
echo "==> verifying"
for tool in qemu-system-riscv64 riscv64-elf-gcc riscv64-elf-gdb; do
  if command -v "$tool" >/dev/null 2>&1; then
    printf '  %-22s %s\n' "$tool" "$("$tool" --version | head -n1)"
  else
    echo "  $tool: NOT FOUND on PATH" >&2
    exit 1
  fi
done

echo
echo "Toolchain ready."
