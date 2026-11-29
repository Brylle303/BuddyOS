[BITS 16]
[ORG 0x8000]
%include "constants.inc"   ; Part 3: interrupt-driven I/O constants

kernel_entry_16:
    cli                     ; Disable interrupts before switching CPU modes
    lgdt [gdt_descriptor]   ; Load Global Descriptor Table

    ; Set PE (Protection Enable) bit in CR0
    mov eax, cr0
    or eax, 1
    mov cr0, eax

    ; Far jump flushes CPU pipeline and loads 32-bit code segment (0x08)
    jmp 0x08:init_32

; --- Minimal Flat 32-Bit GDT ---
gdt_start:
    dq 0x0000000000000000   ; Null descriptor (required)

gdt_code:                   ; Selector 0x08: Base=0, Limit=4GB, Executable/Readable
    dw 0xFFFF, 0x0000
    db 0x00, 10011010b, 11001111b, 0x00

gdt_data:                   ; Selector 0x10: Base=0, Limit=4GB, Read/Write
    dw 0xFFFF, 0x0000
    db 0x00, 10010010b, 11001111b, 0x00
gdt_end:

gdt_descriptor:
    dw gdt_end - gdt_start - 1
    dd gdt_start

; 32-Bit Protected Mode Kernel
[BITS 32]
init_32:
    mov ax, 0x10            ; Load data segment selector (0x10) into all data segments
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x90000        ; Set stack pointer at 576 KB mark

    cld                     ; Clear direction flag so string ops go forward

    call clear_screen

    mov esi, msg_kernel
    call print_string
    call newline

    mov esi, msg_os1
    call print_string
    call newline

    mov esi, msg_os2
    call print_string
    call newline

    call check_memory       ; halts if the BIOS map says the pool is unusable
    mov esi, msg_ok_mem
    call print_string
    call buddy_init         ; 2 MB user pool at 0x100000
    call kmem_init          ; 64 KB kernel pool at 0x300000

    ; --- Part 3: interrupt-driven I/O (order matters) ---
    call idt_init           ; 256 gates: exceptions, IRQs, default stub
    mov esi, msg_ok_idt
    call print_string
    call pic_remap          ; IRQ0-15 -> vectors 32-47, all masked
    mov esi, msg_ok_pic
    call print_string
    call pit_init           ; IRQ0, 100 Hz tick
    mov esi, msg_ok_pit
    call print_string
    call kbd_init           ; IRQ1, circular key buffer
    mov esi, msg_ok_kbd
    call print_string
    call ipc_boot           ; [IPC] mailboxes ready, pid 0 = shell
    call tasks_init         ; [TASKS] current code = task 0
    mov dword [kbd_msg_hook], kbd_to_ipc
    mov esi, msg_ok_ipc     ; [IPC]
    call print_string       ; [IPC]
    sti                     ; Enable interrupts

    call print_prompt
    jmp kernel_idle

; check_memory: one usable BIOS (E820) region must cover the whole pool.
; The boot sector stored the map at 0x500.
E820_COUNT   equ 0x0500
E820_ENTRIES equ 0x0504
RAM_NEEDED_END equ 0x00310000    ; end of the kernel pool

check_memory:
    mov ecx, [E820_COUNT]
    mov edi, E820_ENTRIES
.next:
    test ecx, ecx
    jz .fail
    cmp dword [edi + 16], 1         ; type 1 = usable RAM
    jne .skip
    cmp dword [edi + 4], 0          ; base above 4 GB
    jne .skip
    mov eax, [edi]                  ; base
    cmp eax, POOL_BASE
    ja .skip
    cmp dword [edi + 12], 0         ; length of 4 GB or more
    jne .ok
    add eax, [edi + 8]              ; end of region
    jc .ok
    cmp eax, RAM_NEEDED_END
    jae .ok
.skip:
    add edi, 24
    dec ecx
    jmp .next
.ok:
    ret
.fail:
    mov esi, msg_no_mem
    call print_string
.halt:
    cli
    hlt
    jmp .halt

; --- Console routines ---

; Fill the whole screen with blank cells using vga_attr and reset the cursor
clear_screen:
    mov edi, 0xB8000
    mov ecx, 80 * 25
    mov ah, [vga_attr]
    mov al, ' '
    rep stosw
    mov byte [vga_row], 0
    mov byte [vga_col], 0
    ret

; Print the null-terminated string at ESI at the current cursor
print_string:
    push eax
    push esi
.next:
    lodsb
    test al, al
    jz .done
    call putchar
    jmp .next
.done:
    pop esi
    pop eax
    ret

; Move the cursor to the start of the next line
newline:
    mov al, 10
    jmp putchar

; Print AL at the current cursor, handling '\n', '\r', wrap and scrolling.
; Interrupts are off while the cursor changes, so tasks cannot collide.
putchar:
    pushfd
    cli
    call putchar_raw
    popfd
    ret

putchar_raw:
    cmp al, 10              ; '\n'
    je .newline
    cmp al, 13              ; '\r'
    je .cr
    push ebx
    push ecx
    push edi
    mov cl, al              ; Save char
    movzx eax, byte [vga_row]
    imul eax, 80
    movzx ebx, byte [vga_col]
    add eax, ebx
    shl eax, 1              ; 2 bytes per cell
    add eax, 0xB8000
    mov edi, eax
    mov al, cl              ; Restore char
    mov ah, [vga_attr]
    mov [edi], ax
    inc byte [vga_col]
    cmp byte [vga_col], 80
    jb .done
    mov byte [vga_col], 0
    inc byte [vga_row]
    cmp byte [vga_row], 25
    jb .done
    call scroll
    mov byte [vga_row], 24
.done:
    pop edi
    pop ecx
    pop ebx
    ret
.newline:
    mov byte [vga_col], 0
    inc byte [vga_row]
    cmp byte [vga_row], 25
    jb .nl_done
    call scroll
    mov byte [vga_row], 24
.nl_done:
    ret
.cr:
    mov byte [vga_col], 0
    ret

; Scroll the screen up by one row and clear the last row
scroll:
    push eax
    push ecx
    push esi
    push edi
    mov esi, 0xB8000 + 160
    mov edi, 0xB8000
    mov ecx, 24 * 80
    rep movsw
    mov edi, 0xB8000 + 24 * 160
    mov ecx, 80
    mov ah, [vga_attr]
    mov al, ' '
    rep stosw
    pop edi
    pop esi
    pop ecx
    pop eax
    ret

; Print EAX as 8 uppercase hex digits
print_hex:
    push eax
    push ebx
    push ecx
    mov ebx, eax
    mov ecx, 8
.loop:
    rol ebx, 4
    mov eax, ebx
    and eax, 0x0F
    mov al, [hex_digits + eax]
    call putchar
    dec ecx
    jnz .loop
    pop ecx
    pop ebx
    pop eax
    ret

; Print EAX as an unsigned decimal number
print_dec:
    push eax
    push ebx
    push ecx
    push edx
    mov ebx, 10
    xor ecx, ecx
    test eax, eax
    jnz .convert
    mov al, '0'
    call putchar
    jmp .done
.convert:
    xor edx, edx
    div ebx
    push edx                ; Save digit
    inc ecx
    test eax, eax
    jnz .convert
.print:
    pop edx
    mov al, dl
    add al, '0'
    call putchar
    dec ecx
    jnz .print
.done:
    pop edx
    pop ecx
    pop ebx
    pop eax
    ret

; --- Shell input (characters come from the keyboard driver's buffer) ---

; shell_input_char: AL = character popped from the key buffer
shell_input_char:
    cmp al, 10              ; Enter
    je .enter
    cmp al, 8               ; Backspace
    je .backspace
    mov bl, [cmd_len]
    cmp bl, 63
    jae .done
    movzx ecx, bl
    mov [cmd_buf + ecx], al
    inc byte [cmd_len]
    call putchar
.done:
    ret
.enter:
    call newline
    movzx ecx, byte [cmd_len]
    mov byte [cmd_buf + ecx], 0
    call process_command    ; runs here, with interrupts enabled
    mov byte [cmd_len], 0
    call print_prompt
    ret
.backspace:
    cmp byte [cmd_len], 0
    je .done
    dec byte [cmd_len]
    call erase_last_char
    ret

; Erase the character before the cursor
erase_last_char:
    cmp byte [vga_col], 0
    jne .same_row
    cmp byte [vga_row], 0
    je .done
    dec byte [vga_row]
    mov byte [vga_col], 79
    jmp .write
.same_row:
    dec byte [vga_col]
.write:
    movzx eax, byte [vga_row]
    imul eax, 80
    movzx ebx, byte [vga_col]
    add eax, ebx
    shl eax, 1
    add eax, 0xB8000
    mov edi, eax
    mov ah, [vga_attr]
    mov al, ' '
    mov [edi], ax
.done:
    ret

; Print the command prompt, always after 2 blank lines
print_prompt:
    cmp byte [vga_col], 0   ; finish a half-written line first
    je .gap
    call newline
.gap:
    call newline            ; blank line 1
    call newline            ; blank line 2
    movzx eax, byte [mode]
    mov esi, [prompt_table + eax*4]
    jmp print_string

; Dispatch the command in cmd_buf according to the current mode
;   MODE_MAIN: menu, version, credits, and 1/2/3 to open a feature
;   MODE_MEM / MODE_IO / MODE_IPC: only that feature's commands
; "back", "menu", "version" and "credits" work in every mode.
MODE_MAIN equ 0
MODE_MEM  equ 1
MODE_IO   equ 2
MODE_IPC  equ 3

%macro ON_CMD 2                     ; literal, label to jump to on a match
    mov esi, cmd_buf
    mov edi, %1
    call str_eq_ci
    test al, al
    jnz %2
%endmacro

process_command:
    cmp byte [cmd_len], 0
    je .done
    ON_CMD cmd_back_lit, .back
    ON_CMD cmd_menu_lit, .menu
    ON_CMD cmd_version_lit, .version
    ON_CMD cmd_credits_lit, .credits

    cmp byte [mode], MODE_MEM
    je .memory
    cmp byte [mode], MODE_IO
    je .io
    cmp byte [mode], MODE_IPC
    je .ipc

    ; --- main menu: a single digit 1-3 opens that feature ---
    ON_CMD cmd_help_lit, .menu
    cmp byte [cmd_len], 1
    jne .need_mode
    mov al, [cmd_buf]
    sub al, '0'
    cmp al, MODE_MEM
    jb .need_mode
    cmp al, MODE_IPC
    ja .need_mode
    mov [mode], al                  ; then fall into that mode, which
    jmp process_command             ; prints its help for "1"/"2"/"3"

.memory:
    call mem_command                ; handles "help" and "1" itself
    jc .wrong
    ret

.io:
    ON_CMD cmd_help_lit, .io_help
    call io_command
    jc .wrong
    ret
.io_help:
    mov word [cmd_buf], '2'         ; "2" + terminator = show I/O help
    call io_command
    ret

.ipc:
    ON_CMD cmd_help_lit, .ipc_help
    ON_CMD cmd_three_lit, .ipc_help
    call ipc_command
    jnc .done
    call task_command
    jc .wrong
    ret
.ipc_help:
    mov word [cmd_buf], '3'
    call ipc_command
    mov esi, tk_help
    call print_string
    mov esi, msg_back_hint
    jmp print_string

.back:
    mov byte [mode], MODE_MAIN
.menu:
    mov byte [mode], MODE_MAIN
    mov esi, msg_menu
    jmp print_string
.version:
    mov esi, msg_version
    jmp print_string
.credits:
    mov esi, msg_credits
    jmp print_string
.need_mode:
    mov esi, msg_need_mode
    jmp print_string
.wrong:
    mov esi, msg_wrong_mode
    jmp print_string
.done:
    ret

; Compare ESI and EDI ignoring ASCII case; AL = 1 if equal, else 0
str_eq_ci:
.loop:
    mov al, [esi]
    mov bl, [edi]
    cmp al, 'A'
    jb .l1
    cmp al, 'Z'
    ja .l1
    add al, 32
.l1:
    cmp bl, 'A'
    jb .l2
    cmp bl, 'Z'
    ja .l2
    add bl, 32
.l2:
    cmp al, bl
    jne .no
    test al, al
    jz .yes
    inc esi
    inc edi
    jmp .loop
.yes:
    mov al, 1
    ret
.no:
    xor al, al
    ret

kernel_idle:
    cli                     ; check the buffer without racing the ISR
    mov eax, [kbd_head]
    cmp eax, [kbd_tail]
    jne .input
    sti                     ; STI takes effect after HLT starts,
    hlt                     ; so a key press cannot be missed
    jmp kernel_idle
.input:
    sti
    call kbd_getc           ; EAX = character from the IRQ1 buffer
    call shell_input_char
    jmp kernel_idle

; Console state and strings
vga_row    db 0
vga_col    db 0
vga_attr   db 0x0F          ; White text on black background
hex_digits db "0123456789ABCDEF"

cmd_buf     times 64 db 0
cmd_len     db 0
mode        db 0            ; MODE_MAIN at boot

; --- Messages ---
msg_kernel db "[Kernel Online: 32-bit Protected Mode]", 0
msg_os1 db "Buddysoft BuddyOS [Version 1.000]", 0
msg_os2 db "Buddysoft Corporation. All rights reserved.", 0

msg_ok_mem db "[ OK ] BIOS memory map: buddy pools are usable", 10, 0
msg_no_mem db "[FAIL] Not enough usable RAM for the buddy pools. Halted.", 10, 0
msg_ok_idt db "[ OK ] IDT loaded (256 gates)", 10, 0
msg_ok_pic db "[ OK ] PIC remapped: IRQ0-15 -> vectors 32-47", 10, 0
msg_ok_pit db "[ OK ] PIT timer running at 100 Hz (IRQ0)", 10, 0
msg_ok_kbd db "[ OK ] Keyboard driver ready (IRQ1)", 10, 0
msg_ok_ipc db "[ OK ] IPC mailboxes ready (8 processes)", 10, 0   ; [IPC]

prompt_table dd msg_prompt, msg_prompt_mem, msg_prompt_io, msg_prompt_ipc
msg_prompt     db "C:\User> ", 0
msg_prompt_mem db "C:\Memory> ", 0
msg_prompt_io  db "C:\IO> ", 0
msg_prompt_ipc db "C:\IPC> ", 0
msg_need_mode  db "Unknown command. Type 1, 2 or 3 to open a feature, or menu", 10, 0
msg_wrong_mode db "Unknown command in this mode. Type help, or back", 10, 0
msg_back_hint  db "Type back to return to the main menu", 10, 0
cmd_back_lit  db "back", 0
cmd_help_lit  db "help", 0
cmd_three_lit db "3", 0

cmd_menu_lit db "menu", 0
cmd_version_lit db "version", 0
cmd_credits_lit db "credits", 0

msg_menu db "=== MENU ===", 10
         db "1. Buddy Memory Management", 10
         db "2. Interrupt Driven IO Management", 10
         db "3. IPC Message Passing", 10
         db "Type 1, 2 or 3 to open a feature. Type back to return here.", 10, 0

msg_version db "Version 1.000 (build 2026)", 10, 0

msg_credits db "=== CREDITS ===", 10
            db "Brylle Cortes (Leader)", 10
            db "Aaron James Monte Siat", 10
            db "Reuel Matthew Arcilla", 10
            db "Vince Nino Colina", 10
            db "CPE 3106", 10, 0

; --- Buddy memory management ---
%include "kmem.asm"      ; kernel pool
%include "buddy.asm"
%include "memcmd.asm"

; --- Interrupt-driven I/O management (Part 3) ---
%include "irq_ctl.asm"
%include "idt.asm"
%include "pic.asm"
%include "isr.asm"
%include "pit.asm"
%include "syscall.asm"
%include "keyboard.asm"
%include "io_map.asm"
%include "iocmd.asm"

; --- IPC message passing ---                                   ; [IPC]
%include "msgpassing.asm"                                        ; [IPC]
%include "tasking.asm"                                           ; [TASKS]

; Pad kernel to exactly 24576 bytes (48 sectors) so INT 13h reads cleanly
times 24576 - ($ - $$) db 0