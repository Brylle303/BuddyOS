# Part 3 - Interrupt-Driven I/O: test plan and notes

Type `2` at `C:\User>` for tests 2-8, and `back` then `1` for tests 4 and 9.

| # | Feature | How to test | Expected | Actual | P/F |
|---|---|---|---|---|---|
| 1 | IDT/PIC/PIT/KBD init | boot | six `[ OK ]` lines (including the memory map), then prompt | | |
| 2 | Timer | `ticks`, wait, `ticks` again | ticks +100 per real second | | |
| 3 | Keyboard | type, use Shift and Backspace | echo, capitals/symbols, erase works | | |
| 4 | Buffer | mode `1`: type while running `alloc A 1M` | no lost keys | | |
| 5 | IRQ counters | `irqstat` | IRQ0 and IRQ1 counts increase | | |
| 6 | I/O map | `iomap` | PIT and Keyboard rows | | |
| 7 | #BP | `int3` | message, shell keeps working | | |
| 8 | #DE | `div0` | "Divide Error (#DE)" report, halt | | |
| 9 | Allocator unaffected | mode `1`: `alloc`/`free`/`dump` | splits and merges; 2048 KB free when nothing is allocated; `kdump` shows the IPC table | | |
| 10 | System call gate | mode `2`: `int80` | alloc OK, free OK, error 5 | | |
| 11 | Preemption | mode `3`: `task preempt` | both counts above 0, PASS | | |
| 12 | Keyboard to IPC | mode `3`: `ipc new keys`, `ipc recv PID` | message from pid 255 | | |
| 13 | Private test table | `ipc new bob`, `ipc test`, `ipc status` | test passes, bob still listed | | |

## Notes for the report
* EOI is sent after the handler returns. The timer-driven scheduler runs after the EOI.
* `sched_hook` (pit.asm, called from isr.asm) runs the scheduler; `kbd_msg_hook`
  (keyboard.asm) delivers keys to the `keys` process.
* Typical bugs worth journaling: missing PIC remap (IRQ0 lands on the #DF vector), missing
  EOI (timer stops after one tick), wrong code selector in a gate (#GP -> triple fault).
