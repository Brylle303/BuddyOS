# BuddyOS

> A minimal x86 operating system built from scratch in NASM assembly, built around three features: **buddy memory allocation**, **interrupt-driven I/O** and **message-passing IPC**. Built for **CPE 3106**.

![Language](https://img.shields.io/badge/language-x86%20Assembly-blue)
![Assembler](https://img.shields.io/badge/assembler-NASM-orange)
![Emulator](https://img.shields.io/badge/emulator-QEMU-green)
![Mode](https://img.shields.io/badge/mode-32--bit%20Protected-lightgrey)
![License](https://img.shields.io/badge/license-MIT-brightgreen)

## Overview

BuddyOS is an educational operating system written entirely in x86 assembly. It
boots through the BIOS, switches the CPU into **32-bit protected mode** and starts
a command shell on a VGA text console. It is built around three features:

- **Buddy memory allocation:** blocks are split and merged in powers of two
- **Interrupt-driven I/O:** the timer and keyboard are handled through interrupts
- **Message-passing IPC:** processes exchange messages through mailboxes

Each feature has its own shell mode, so it can be tested and demonstrated
separately. A timer-scheduled producer/consumer demo shows blocking and wake-up.

## Features
- 16-bit real-mode BIOS bootloader that loads the kernel from disk
- Minimal flat GDT and transition to 32-bit protected mode
- A20 line enabled by the bootloader
- VGA text console and a command shell with a separate mode for each feature
- Buddy memory allocator: 2 MB pool, 64-byte minimum block, split and coalesce
- Interrupt-driven I/O: IDT, remapped PIC, 100 Hz PIT timer, keyboard driver with circular buffer, exception handlers
- Device I/O map table and command shell fed from the keyboard buffer
- Message passing: 8 processes, one mailbox each, blocking and non-blocking receive
- VGA text-mode screen clear and power-on banner
- Simple, dependency-light build pipeline (NASM + QEMU)
- BIOS memory map (E820) check before the buddy pool is used
- Timer-driven (preemptive) round-robin task scheduling
- Task stacks and IPC table allocated from a separate kernel buddy pool, with stack guard values
- Key presses delivered as messages to a process named `keys`
- `INT 0x80` system call gate

## Build and Run

Needs [NASM](https://www.nasm.us/) and [QEMU](https://www.qemu.org/) (`qemu-system-i386`) on `PATH`.

**Windows:**
```bat
build.bat
```

**Linux:**
```bash
nasm -f bin boot.asm   -o boot.bin
nasm -f bin kernel.asm -o kernel.bin
cat boot.bin kernel.bin > os-image.bin
qemu-system-i386 -drive format=raw,file=os-image.bin
```

## Using the Shell

At `C:\User>`, type `1`, `2` or `3` to open a feature. Each mode accepts only its
own commands. Modes filter what the shell accepts; they do **not** isolate the
features from each other, and their state is kept when you switch.

| Mode | Prompt | Open with |
|---|---|---|
| Main | `C:\User>` | `back` or `menu` |
| Buddy memory | `C:\Memory>` | `1` |
| Interrupt-driven I/O | `C:\IO>` | `2` |
| IPC and tasking | `C:\IPC>` | `3` |

`back`, `menu`, `version` and `credits` work everywhere. `help` shows the current
mode's commands. `back` and `menu` both return to the main menu.

### Memory commands (mode 1)

| Command | Action |
|---|---|
| `alloc NAME SIZE` | Allocate (bytes, or with `K` / `M`) |
| `free NAME` | Free a named block |
| `freeaddr HEX` | Free by address (tests pointer checks) |
| `list` | Show named blocks |
| `dump` | Show the whole pool |
| `kdump` | Show the kernel's pool (view only) |
| `reset` | Free all your named blocks (system blocks stay) |

Up to 16 named blocks, names up to 8 characters. All 2048 KB is free after boot,
because the kernel allocates from its own pool. `freeaddr` refuses blocks that have
no name (such as ones allocated through `INT 0x80`).

### I/O commands (mode 2)

| Command | Action |
|---|---|
| `ticks` | Timer ticks and uptime |
| `iomap` | Device I/O map table |
| `irqstat` | IRQ counters, spurious IRQs, keyboard buffer overflows |
| `int3` | Breakpoint exception (reported, system continues) |
| `int80` | Allocate, free and double free through `INT 0x80` |
| `div0` | Divide error (reported, system **halts**; restart QEMU) |

`iohelp` also shows this list.

### IPC and tasking commands (mode 3)

| Command | Action |
|---|---|
| `ipc status` | Processes and mailbox counts |
| `ipc new NAME` | Create a process (gets a mailbox) |
| `ipc send FROM TO TEXT` | Send a message (process IDs 0-7) |
| `ipc recv PID` | Take the next message (non-blocking) |
| `ipc free PID` | Remove a process |
| `ipc test` | Self-test on a temporary table; your processes are unchanged |
| `task demo` | Producer/consumer showing blocking and wake-up |
| `task preempt` | Two tasks that never yield, switched by the timer |
| `task list` | Running tasks and their state |

To receive key presses as messages, type `ipc new keys`, then use `ipc recv PID`
with the ID it reports.

## Design

### Tech stack

| Layer        | Technology                                          |
|--------------|-----------------------------------------------------|
| Language     | x86 Assembly (NASM syntax)                          |
| Assembler    | NASM (`nasm -f bin`)                                |
| Emulator     | QEMU (`qemu-system-i386`)                           |
| Build script | Windows Batch (`build.bat`)                         |
| Target       | x86 BIOS, 32-bit protected mode, VGA text mode      |

### Boot flow

1. BIOS loads `boot.asm` at `0x7C00`, which sets up segments and the stack.
2. It reads 48 sectors (the kernel) to `0x8000` with an LBA read (`INT 13h`, `AH=42h`),
   enables A20 and stores the BIOS memory map (E820) at `0x500`.
3. `kernel.asm` loads the GDT, enters protected mode and sets the stack to `0x90000`.
4. It checks that both pools are in usable RAM (halting if not), then initializes, in order:
   user and kernel buddy pools, IDT, PIC, timer, keyboard, IPC, tasking, keyboard-to-IPC hook.
5. Interrupts are enabled. The shell halts the CPU until a key arrives; IRQ1 puts
   the character in a buffer and the shell runs the command on Enter.

### Memory map

| Range | Use |
|---|---|
| `0x500`-`0x803` | BIOS memory map saved by the boot sector |
| `0x7C00`-`0x7DFF` | Boot sector |
| `0x8000`-`0xDFFF` | Kernel (24 KB) |
| `0x20000`-`0x27FFF` | Buddy allocator map (32 KB) |
| `0x28000`-`0x28FFF` | Buddy allocator record of freed addresses (4 KB) |
| `0x2C000`-`0x2C47F` | Kernel pool map and freed record |
| below `0x90000` | Kernel stack |
| `0xB8000` | VGA text buffer |
| `0x100000`-`0x2FFFFF` | Buddy pool (2 MB), for mode 1 and `INT 0x80` |
| `0x300000`-`0x30FFFF` | Kernel buddy pool (64 KB): IPC table and task stacks |

Check this table before reserving any fixed address.

### Buddy allocator

`buddy_alloc`: EAX = bytes, returns EAX = address. `buddy_free`: EAX = address.
CF set means error, with the code in EAX: 1 zero size, 2 too big, 3 out of memory,
4 bad pointer, 5 double free. Sizes round up to a power of two. A repeated free
reports 5 even after the block has merged, until that memory is allocated again.
The same source (`buddy.asm`) is also assembled as a 64 KB kernel pool
(`kmem_alloc`, `kmem_free`) for the IPC table and one 4 KB stack per task.
Do not call the allocator from interrupt handlers.

### Interrupts

| Vector | Purpose |
|---|---|
| 0-31 | CPU exceptions (diagnostics, then halt; breakpoint continues) |
| 32 | IRQ0, timer |
| 33 | IRQ1, keyboard |
| 39 / 47 | IRQ7 / IRQ15, spurious interrupt detection |
| 48-255 | Default stub, except 0x80 |
| 128 (0x80) | System call gate |

| Device | Port | IRQ | Vector | Handler |
|---|---|---|---|---|
| PIT timer | 0x40 | 0 | 32 | `pit_irq_handler` |
| Keyboard | 0x60 | 1 | 33 | `kbd_irq_handler` |

`INT 0x80` takes the function number in EAX: 1 alloc (EBX size), 2 free (EBX
address), 3 send (EBX from, ECX to, ESI data, EDX length, EDI type), 4 receive
(EBX process ID, ECX 44-byte buffer, non-blocking), 5 yield. The result is in EAX,
and CF is set on error. All code runs in ring 0, so the gate adds no protection.

### IPC

Each mailbox holds 8 messages of up to 32 bytes (31 characters of text plus the
terminator). Functions use the cdecl convention; see the header of `msgpassing.asm`.
Errors: -1 bad process ID, -2 mailbox full, -3 empty, -4 no free slot, -5 message
too large. The timer switches tasks every 10 ms, and a task can also yield or block.

If a process named `keys` exists, each key press is sent to it with sender 255 and
type 2. Keys are dropped while its mailbox is full.

## Project Structure

| File | Contents |
|---|---|
| `boot.asm` | Boot sector |
| `kernel.asm` | Kernel entry, console, shell and modes |
| `constants.inc` | Shared constants |
| `buddy.asm`, `kmem.asm`, `memcmd.asm` | Allocator, kernel pool and commands |
| `idt.asm`, `pic.asm`, `isr.asm` | Interrupt setup and handlers |
| `pit.asm`, `keyboard.asm` | Timer and keyboard drivers |
| `irq_ctl.asm`, `io_map.asm`, `iocmd.asm` | Interrupt helpers, I/O map, I/O commands |
| `msgpassing.asm`, `tasking.asm` | IPC and tasking |
| `syscall.asm` | `INT 0x80` system call gate |
| `build.bat` | Windows build and run |
| `docs/` | Test plan and notes |
| `*.bin` | Build output |

## Status and Limitations

Done: boot, protected mode, console, memory map check, buddy allocator, interrupts,
timer, keyboard, shell, message passing, preemptive tasking, `INT 0x80`.

### Known issues and proposed solutions

| Known issue | Proposed solution (not implemented) |
|---|---|
| No memory protection. Guard values detect a stack overflow only at the next task switch, after the damage | Set up paging with guard pages |
| Tested in QEMU only; USB boot on real hardware is untested | Test on a PC with Legacy/CSM boot |
| UEFI-only PCs are unsupported, and the boot sector needs BIOS LBA support | Add a UEFI loader, or a fallback disk read |
| The pool addresses are fixed; the OS halts if that RAM is unusable | Choose the pool locations from the memory map |
| MIT license is stated, but there is no `LICENSE` file | Add the file if the whole team agrees |

Single-core operation is a design limit. `div0` halting the system is intentional.

## Team: Deadlockz

1. **Brylle Cortes** (Leader)
2. **Aaron James Monte Siat**
3. **Reuel Matthew Arcilla**
4. **Vince Nino Colina**

*Course: CPE 3106*

## License

This project is licensed under the **MIT License**.
