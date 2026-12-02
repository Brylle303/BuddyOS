; kernel.asm - kernel entry: switches to 32-bit protected mode and initializes drivers and the shell.
[BITS 16]
[ORG 0x8000]
%include "constants.inc"            ; interrupt/IO constants

kernel_entry_16:
    cli
    lgdt [gdt_descriptor]

    ; Set PE (Protection Enable) bit in CR0
    mov eax, cr0
    or eax, 1
    mov cr0, eax

    ; Far jump flushes CPU pipeline and loads 32-bit code segment (0x08)
    jmp 0x08:init_32

; --- Minimal Flat 32-Bit GDT ---
gdt_start:
    dq 0x0000000000000000           ; Null descriptor (required)

gdt_code:                           ; Selector 0x08: Base=0, Limit=4GB, Executable/Readable
    dw 0xFFFF, 0x0000
    db 0x00, 10011010b, 11001111b, 0x00

gdt_data:                           ; Selector 0x10: Base=0, Limit=4GB, Read/Write
    dw 0xFFFF, 0x0000
    db 0x00, 10010010b, 11001111b, 0x00
gdt_end:

gdt_descriptor:
    dw gdt_end - gdt_start - 1
    dd gdt_start

[BITS 32]
init_32:
    mov ax, 0x10                    ; Load data segment selector (0x10) into all data segments
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x90000                ; Set stack pointer at 576 KB mark

    cld                             ; Clear direction flag so string ops go forward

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

    call buddy_init                 ; 2 MB pool at 0x100000
    call kmem_init                 ; 64 KB kernel pool at 0x300000

    ; --- Interrupt setup (order matters) ---
    call idt_init                   ; 256 gates: exceptions, IRQs, default stub
    mov esi, msg_ok_idt
    call print_string
    call pic_remap                  ; IRQ0-15 -> vectors 32-47, all masked
    mov esi, msg_ok_pic
    call print_string
    call pit_init                   ; IRQ0, 100 Hz tick
    mov esi, msg_ok_pit
    call print_string
    call kbd_init                   ; IRQ1, circular key buffer
    mov esi, msg_ok_kbd
    call print_string
    call ipc_boot                   ; IPC table + pid 0 "shell"
    call tasks_init                 ; task 0 + scheduler hook
    mov eax, 0x80
    mov ebx, syscall_stub
    mov dl, IDT_INT_GATE
    call idt_set_gate              ; INT 0x80 syscall gate
    sti

    call print_prompt
    jmp kernel_idle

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
    jmp update_cursor

; Move the blinking hardware cursor to (vga_row, vga_col). Preserves all registers.
update_cursor:
    pushfd
    push eax
    push ebx
    push edx
    cli                             ; the 0x3D4/0x3D5 index+data pair must not be interleaved
    movzx eax, byte [vga_row]
    imul eax, 80
    movzx ebx, byte [vga_col]
    add ebx, eax                    ; ebx = cell index
    mov dx, 0x3D4
    mov al, 0x0F                    ; cursor location low
    out dx, al
    inc dx
    mov al, bl
    out dx, al
    dec dx
    mov al, 0x0E                    ; cursor location high
    out dx, al
    inc dx
    mov al, bh
    out dx, al
    pop edx
    pop ebx
    pop eax
    popfd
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

newline:
    mov al, 10
    jmp putchar

; Print AL at the current cursor, then move the hardware cursor
putchar:
    call putchar_raw
    jmp update_cursor

; Draw AL at the current cursor, handling '\n', '\r', wrap and scrolling
putchar_raw:
    cmp al, 10                      ; '\n'
    je .newline
    cmp al, 13                      ; '\r'
    je .cr
    push ebx
    push ecx
    push edi
    mov cl, al
    movzx eax, byte [vga_row]
    imul eax, 80
    movzx ebx, byte [vga_col]
    add eax, ebx
    shl eax, 1                      ; 2 bytes per cell
    add eax, 0xB8000
    mov edi, eax
    mov al, cl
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
    push edx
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
    cmp al, 10                      ; Enter
    je .enter
    cmp al, 8                       ; Backspace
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
    call process_command            ; runs here, with interrupts enabled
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
    jmp update_cursor

print_prompt:
    mov esi, msg_prompt
    jmp print_string

; Dispatch the command in cmd_buf
process_command:
    cmp byte [cmd_len], 0
    je .done
    call mem_command                ; CF=0 if it was a memory command
    jnc .done
    call io_command                 ; CF=0 if it was an interrupt/IO command
    jnc .done
    call ipc_command                ; CF=0 if it was an IPC command
    jnc .done
    call task_command               ; CF=0 if it was a tasking command
    jnc .done
    mov esi, cmd_buf
    mov edi, cmd_menu_lit
    call str_eq_ci
    test al, al
    jnz .menu
    mov esi, cmd_buf
    mov edi, cmd_version_lit
    call str_eq_ci
    test al, al
    jnz .version
    mov esi, cmd_buf
    mov edi, cmd_credits_lit
    call str_eq_ci
    test al, al
    jnz .credits
    mov esi, cmd_buf
    mov edi, cmd_reboot_lit
    call str_eq_ci
    test al, al
    jnz do_reboot
    mov esi, msg_unknown
    call print_string
    jmp .done
.menu:
    mov esi, msg_menu
    call print_string
    jmp .done
.version:
    mov esi, msg_version
    call print_string
    jmp .done
.credits:
    mov esi, msg_credits
    call print_string
.done:
    ret

; halt forever (used if the reboot attempt fails)
halt_forever:
    cli
    hlt
    jmp halt_forever

; reboot: pulse the CPU reset line through the 8042 keyboard controller
do_reboot:
    mov esi, msg_reboot
    call print_string
    cli
.wait:
    in al, 0x64
    test al, 2                      ; wait until the input buffer is empty
    jnz .wait
    mov al, 0xFE                    ; reset command
    out 0x64, al
    lidt [null_idt]                 ; fallback: triple fault resets the CPU
    int3
    jmp halt_forever

null_idt:
    dw 0
    dd 0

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
    call tasks_reap                 ; free stacks of exited tasks
    cli                             ; check the buffer without racing the ISR
    mov eax, [kbd_head]
    cmp eax, [kbd_tail]
    jne .input
    sti                             ; STI takes effect after HLT starts,
    hlt                             ; so a key press cannot be missed
    jmp kernel_idle
.input:
    sti
    call kbd_getc
    call shell_input_char
    jmp kernel_idle

; Console state and strings
vga_row    db 0
vga_col    db 0
vga_attr   db 0x0F                  ; White text on black background
hex_digits db "0123456789ABCDEF"

cmd_buf     times 64 db 0
cmd_len     db 0

; --- Messages ---
msg_kernel db "[Kernel Online: 32-bit Protected Mode]", 0
msg_os1 db "Buddysoft BuddyOS [Version 1.000]", 0
msg_os2 db "Buddysoft Corporation. All rights reserved.", 0

msg_ok_idt db "[ OK ] IDT loaded (256 gates)", 10, 0
msg_ok_pic db "[ OK ] PIC remapped: IRQ0-15 -> vectors 32-47", 10, 0
msg_ok_pit db "[ OK ] PIT timer running at 100 Hz (IRQ0)", 10, 0
msg_ok_kbd db "[ OK ] Keyboard driver ready (IRQ1)", 10, 0

msg_prompt db "C:\User> ", 0
msg_unknown db "Unknown command", 10, 0

cmd_menu_lit db "menu", 0
cmd_version_lit db "version", 0
cmd_credits_lit db "credits", 0
cmd_reboot_lit db "reboot", 0

msg_reboot db "Rebooting...", 10, 0

msg_menu db "=== MENU ===", 10
         db "1. Buddy Memory Management", 10
         db "2. Interrupt Driven IO Management", 10
         db "3. IPC Message Passing", 10
         db "Type 'reboot' to restart", 10
         db "Type 1/2 for those, or 'ipc'/'task' for IPC and tasking commands", 10, 0

msg_version db "Version 1.000 (build 2026)", 10, 0

msg_credits db "=== CREDITS ===", 10
            db "Brylle Cortes (Leader)", 10
            db "Aaron James Monte Siat", 10
            db "Reuel Matthew Arcilla", 10
            db "Vince Nino Colina", 10
            db "CPE 3106", 10, 0

; --- Buddy memory management ---
%include "buddy.asm"
%include "memcmd.asm"
%include "kmem.asm"                ; kernel buddy pool (IPC table, task stacks)

; --- IPC and tasking ---
%include "msgpassing.asm"
%include "tasking.asm"
%include "syscall.asm"             ; INT 0x80 gate

; --- Interrupt and I/O drivers ---
%include "irq_ctl.asm"
%include "idt.asm"
%include "pic.asm"
%include "isr.asm"
%include "pit.asm"
%include "keyboard.asm"
%include "io_map.asm"
%include "iocmd.asm"

; Pad kernel to exactly 20480 bytes (40 sectors) so INT 13h reads cleanly
%if ($ - $$) > 40 * 512
%error "kernel exceeds 40 sectors; update boot.asm read count and this pad"
%endif
times 40 * 512 - ($ - $$) db 0
