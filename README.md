# BuddyOS

> A minimal x86 operating system built from scratch in NASM assembly, designed to
> implement the **buddy memory allocation algorithm**. Built for **CPE 3106**.

![Language](https://img.shields.io/badge/language-x86%20Assembly-blue)
![Assembler](https://img.shields.io/badge/assembler-NASM-orange)
![Emulator](https://img.shields.io/badge/emulator-QEMU-green)
![Mode](https://img.shields.io/badge/mode-32--bit%20Protected-lightgrey)
![License](https://img.shields.io/badge/license-MIT-brightgreen)

## Overview

BuddyOS is an educational operating system written entirely in x86 assembly. It
boots via the BIOS, switches the CPU into **32-bit protected mode**, and initializes
a **VGA text-mode** console. Beyond the **buddy memory allocator** (power-of-two
block splitting and coalescing), it now also provides IPC message passing,
preemptive tasking, and an INT 0x80 syscall gate.

## Features

- 16-bit real-mode BIOS bootloader that loads the kernel from disk
- Minimal flat GDT and transition to 32-bit protected mode
- A20 line enabled by the bootloader
- Buddy memory allocator: 2 MB pool, 64-byte minimum block, split and coalesce
- Interrupt-driven I/O: IDT, remapped PIC, 100 Hz PIT timer, keyboard driver with circular buffer, exception handlers
- Device I/O map table and command shell fed from the keyboard buffer
- IPC message passing: 8 processes, 8-message mailboxes, ISR posting, blocking receive
- Preemptive round-robin tasking with producer/consumer and preemption demos
- INT 0x80 syscall gate (alloc, free, send, recv, yield)
- VGA text-mode screen clear and power-on banner
- Simple, dependency-light build pipeline (NASM + QEMU)

## Tech Stack

| Layer        | Technology                                          |
|--------------|-----------------------------------------------------|
| Language     | x86 Assembly (NASM syntax)                          |
| Assembler    | NASM (`nasm -f bin`)                                |
| Emulator     | QEMU (`qemu-system-i386`)                           |
| Build script | Windows Batch (`build.bat`)                         |
| Target       | x86 BIOS, 32-bit protected mode, VGA text mode      |

## Project Structure

```
BuddyOS/
├── boot.asm        # 16-bit real-mode bootloader (loads kernel, jumps to 0x8000)
├── kernel.asm      # 32-bit protected-mode kernel entry (GDT, VGA, drivers, IPC/tasking glue)
├── buddy.asm       # Buddy memory allocator (2 MB user pool)
├── memcmd.asm      # Shell commands for the allocator
├── kmem.asm        # Kernel buddy pool (64 KB; IPC table + task stacks)
├── msgpassing.asm  # IPC: per-process mailboxes, blocking/non-blocking recv
├── tasking.asm     # Preemptive round-robin scheduler + demos
├── syscall.asm     # INT 0x80 gate (alloc/free/send/recv/yield)
├── constants.inc   # Interrupt constants (ports, vectors, frame offsets)
├── idt.asm         # IDT setup + LIDT
├── pic.asm         # 8259 PIC remap, mask/unmask, EOI
├── isr.asm         # Exception + IRQ stubs, dispatcher, exception diagnostics
├── pit.asm         # PIT timer driver (IRQ0, 100 Hz)
├── keyboard.asm    # Keyboard driver (IRQ1) + circular buffer
├── io_map.asm      # Device I/O map table
├── irq_ctl.asm     # CLI/STI save/restore helpers
├── iocmd.asm       # Shell commands for interrupt/IO (menu option 2)
├── build.bat       # Assembles both files, links image, launches QEMU
├── boot.bin        # Assembled bootloader (512 bytes)
├── kernel.bin      # Assembled kernel (18944 bytes)
├── os-image.bin    # Combined bootable disk image (boot.bin + kernel.bin)
└── README.md
```

## Boot Flow

1. BIOS loads the boot sector at `0x7C00`.
2. `boot.asm` reads 37 sectors (the kernel) to `0x0000:0x8000` via `INT 0x13` and enables A20.
3. `kernel.asm` loads the GDT, sets the `CR0` protection-enable bit, and far-jumps into 32-bit mode.
4. Segment registers and the stack (`0x90000`) are initialized.
5. The screen is cleared, the banner is printed, then the user/kernel allocators, IDT,
   PIC, PIT timer, keyboard, IPC and tasking subsystems are initialised, the INT 0x80
   gate is registered, and interrupts are enabled.
6. The kernel idles with `hlt`; each key press raises IRQ1, the ISR pushes the character
   into the key buffer, and the shell pops it and runs the command on Enter.

## Memory Commands

| Command | Action |
|---|---|
| `alloc NAME SIZE` | Allocate (bytes, or with K / M) |
| `free NAME` | Free a named block |
| `freeaddr HEX` | Free by address (tests pointer checks) |
| `list` / `dump` | Show named blocks / the whole pool |
| `reset` | Reinitialize the pool (frees **everything**) |
| `1` or `help` | Show these commands |

## Interrupt / IO Commands (menu option 2)

| Command | Action |
|---|---|
| `2` or `iohelp` | Show these commands |
| `ticks` | Timer ticks and uptime (PIT, IRQ0) |
| `iomap` | Device I/O map table |
| `irqstat` | Per-IRQ counters, spurious IRQs, keyboard buffer overflows |
| `int3` | Trigger a breakpoint exception (reported, system continues) |
| `div0` | Trigger a divide error (reported, system **halts**) |

### Interrupt Vector Table

| Vector | Purpose |
|---|---|
| 0-31 | CPU exceptions (diagnostics printed, then halt; #BP continues) |
| 32 | IRQ0 PIT timer |
| 33 | IRQ1 keyboard |
| 39 / 47 | IRQ7 / IRQ15, spurious detection via the PIC ISR register |
| 48-127, 129-255 | Default stub (counted as unhandled) |
| 128 (0x80) | Syscall gate (INT 0x80): alloc/free/send/recv/yield |

### Device I/O Map

| Device | Port | IRQ | Vector | Handler |
|---|---|---|---|---|
| PIT timer | 0x40 | 0 | 32 | `pit_irq_handler` |
| Keyboard | 0x60 | 1 | 33 | `kbd_irq_handler` |

Interrupt handlers run with interrupts off and must never call `buddy_alloc` / `buddy_free`.

### Allocator API

`buddy_alloc`: EAX = bytes, returns EAX = address. `buddy_free`: EAX = address.
CF set means error, with the code in EAX (1 zero size, 2 too big, 3 out of memory,
4 bad pointer, 5 double free). Do not call these from interrupt handlers.

### Memory Map

| Range | Use |
|---|---|
| `0x7C00` | Boot sector |
| `0x8000`-`0xDFFF` | Kernel |
| `0x20000`-`0x27FFF` | Allocator map |
| `0x28000`-`0x28FFF` | User pool freed map |
| `0x2C000`-`0x2C3FF` | Kernel pool map |
| below `0x90000` | Stack |
| `0x100000`-`0x2FFFFF` | Buddy pool (2 MB) |
| `0x300000`-`0x30FFFF` | Kernel pool (64 KB, IPC table + task stacks) |

## Prerequisites

- [NASM](https://www.nasm.us/) available on `PATH`
- [QEMU](https://www.qemu.org/) with `qemu-system-i386` available on `PATH`
- Windows (for `build.bat`) — or run the NASM commands manually on any OS

## Build & Run

**Windows (automated):**
```bat
build.bat
```

**Manual (cross-platform):**
```bash
nasm -f bin boot.asm   -o boot.bin
nasm -f bin kernel.asm -o kernel.bin
copy /b boot.bin + kernel.bin os-image.bin   # use `cat boot.bin kernel.bin > os-image.bin` on Unix
qemu-system-i386 -drive format=raw,file=os-image.bin
```

## IPC Commands (menu option 3)

| Command | Action |
|---|---|
| `3` or `ipc` | Show IPC help |
| `ipc status` | Processes and mailbox counts |
| `ipc new NAME` | Create a process (gets a mailbox) |
| `ipc send F T TEXT` | Send a message (pids 0-7) |
| `ipc recv PID` | Take the next message from a mailbox |
| `ipc free PID` | Remove a process |
| `ipc test` | Run the IPC self-test |

## Tasking Commands

| Command | Action |
|---|---|
| `task` | Show tasking help |
| `task demo` | Producer/consumer: blocking receive + wake-up |
| `task preempt` | Timer switching between non-yielding tasks |
| `task list` | Running tasks and their state |

## Roadmap

- [x] 16-bit bootloader
- [x] GDT + 32-bit protected mode
- [x] VGA text-mode output
- [x] A20 line enable
- [x] Buddy memory allocator (split / coalesce / alloc / free)
- [x] IDT + PIC + exception/IRQ handling
- [x] PIT timer driver (IRQ0)
- [x] Device I/O map table
- [x] Keyboard driver and shell
- [x] IPC message passing
- [x] Preemptive tasking
- [x] INT 0x80 syscall gate

## Team — Deadlockz

1. **Brylle Cortes** — Leader
2. **Aaron James Monte Siat**
3. **Reuel Matthew Arcilla**
4. **Vince Nino Colina**

*Course: CPE 3106*

## License

This project is licensed under the **MIT License**.
