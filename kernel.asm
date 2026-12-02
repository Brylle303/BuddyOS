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

; --- Minimal Flat 32-Bit GDT (+ 16-bit descriptors for real-mode APM fallback) ---
gdt_start:
    dq 0x0000000000000000           ; Null descriptor (required)

gdt_code:                           ; Selector 0x08: Base=0, Limit=4GB, Executable/Readable (32-bit)
    dw 0xFFFF, 0x0000
    db 0x00, 10011010b, 11001111b, 0x00

gdt_data:                           ; Selector 0x10: Base=0, Limit=4GB, Read/Write (32-bit)
    dw 0xFFFF, 0x0000
    db 0x00, 10010010b, 11001111b, 0x00

gdt_code16:                         ; Selector 0x18: Base=0, Limit=64KB, Executable/Readable (16-bit)
    dw 0xFFFF, 0x0000
    db 0x00, 10011010b, 00000000b, 0x00

gdt_data16:                         ; Selector 0x20: Base=0, Limit=64KB, Read/Write (16-bit)
    dw 0xFFFF, 0x0000
    db 0x00, 10010010b, 00000000b, 0x00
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
    call idt_set_gate               ; INT 0x80 syscall gate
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
    call cursor_enable
    jmp update_cursor

; Make sure the hardware cursor is visible (underline, scanlines 14-15)
cursor_enable:
    push eax
    push edx
    call crtc_port                  ; dx = CRTC index port
    mov al, 0x0A                    ; cursor start (bit 5 = hide)
    out dx, al
    inc dx
    mov al, 14
    out dx, al
    dec dx
    mov al, 0x0B                    ; cursor end
    out dx, al
    inc dx
    mov al, 15
    out dx, al
    pop edx
    pop eax
    ret

; out: DX = CRTC index port (BIOS data area 0x463; 0x3D4 if unset)
crtc_port:
    movzx edx, word [0x463]
    test edx, edx
    jnz .ok
    mov dx, 0x3D4
.ok:
    ret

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
    call crtc_port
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
    mov esi, cmd_buf
    mov edi, cmd_exit_lit
    call str_eq_ci
    test al, al
    jnz do_shutdown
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

; shutdown: power off real hardware (ACPI S5 -> APM BIOS) and emulators
do_shutdown:
    mov esi, msg_shutdown
    call print_string
    cli

    mov esi, msg_sd1
    call print_string
    call acpi_shutdown              ; 1) ACPI FADT/DSDT S5 soft-off (real hardware + ACPI VMs)

    mov esi, msg_sd2
    call print_string
    mov dx, 0x604                   ; 2) QEMU / PIIX4 ACPI shutdown port
    mov ax, 0x2000
    out dx, ax
    mov dx, 0xB004                  ;    Bochs / older QEMU shutdown port
    mov ax, 0x2000
    out dx, ax
    mov dx, 0x4004                  ;    VirtualBox ACPI shutdown port
    mov ax, 0x3400
    out dx, ax
    mov dx, 0x600                   ;    Cloud Hypervisor / microvm shutdown port
    mov ax, 0x34
    out dx, ax

    mov esi, msg_sd3
    call print_string

    ; Restore PIC to standard BIOS vector offsets (IRQ0->0x08, IRQ8->0x70) before Real Mode
    mov al, 0x11
    out 0x20, al
    out 0xA0, al
    mov al, 0x08
    out 0x21, al
    mov al, 0x70
    out 0xA1, al
    mov al, 0x04
    out 0x21, al
    mov al, 0x02
    out 0xA1, al
    mov al, 0x01
    out 0x21, al
    out 0xA1, al
    mov al, 0xB8
    out 0x21, al
    mov al, 0x8F
    out 0xA1, al

    ; Switch back to 16-bit Real Mode to invoke BIOS APM power-off (INT 15h, AH=53h)
    mov ax, 0x20
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, 0x7C00
    jmp 0x18:pm16_shutdown

[BITS 16]
pm16_shutdown:
    mov eax, cr0
    and al, 0xFE                    ; clear PE bit -> Real Mode
    mov cr0, eax
    jmp 0x0000:rm_shutdown

rm_shutdown:
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov sp, 0x7C00
    lidt [real_idt]                 ; restore BIOS real-mode IVT at 0x0000:0x0000

    mov ax, 0x5300                  ; APM installation check
    xor bx, bx
    int 0x15
    jc .no_apm
    cmp bx, 0x504D                  ; 'PM'
    jne .no_apm

    mov ax, 0x5301                  ; connect real-mode APM interface
    xor bx, bx
    int 0x15
    jc .no_apm

    mov ax, 0x530E                  ; set APM driver version 1.2
    xor bx, bx
    mov cx, 0x0102
    int 0x15

    mov ax, 0x5307                  ; set power state
    mov bx, 0x0001                  ; all devices
    mov cx, 0x0003                  ; Off
    int 0x15

.no_apm:
    mov si, msg_safe_off
    call bios_print_16
.halt:
    cli
    hlt
    jmp .halt

bios_print_16:
    mov ah, 0x0E
    xor bh, bh
.loop:
    lodsb
    test al, al
    jz .done
    int 0x10
    jmp .loop
.done:
    ret

real_idt:
    dw 0x03FF
    dd 0x00000000

[BITS 32]

; reboot: pulse the CPU reset line through the 8042 keyboard controller
do_reboot:
    mov esi, msg_reboot
    call print_string
    cli

    mov esi, msg_rb1
    call print_string
    call acpi_reset                 ; 1) ACPI FADT reset register (returns if unsupported)
    call reboot_delay

    mov esi, msg_rb2
    call print_string
    mov dx, 0xCF9                   ; 2) chipset reset control: Linux's sequence
    mov al, 0x02
    out dx, al
    call reboot_delay
    mov al, 0x0E                    ;    cold reset (RST_CPU rising edge + FULL_RST)
    out dx, al
    call reboot_delay
    mov al, 0x06                    ;    hard reset
    out dx, al
    call reboot_delay

    mov esi, msg_rb3
    call print_string
    lidt [null_idt]                 ; 3) triple fault resets the CPU
    int3

    mov esi, msg_rb4                ; 4) last resort: 8042 reset pulse (can be very slow
    call print_string               ;    or hang on laptops that emulate it in firmware)
    mov ecx, 0x1000
.wait:
    in al, 0x64
    test al, 2
    jz .send
    loop .wait
.send:
    mov al, 0xFE
    out 0x64, al
    call reboot_delay
    jmp halt_forever

reboot_delay:
    mov ecx, 0x100000
.d:
    pause
    loop .d
    ret

; acpi_shutdown: power off via ACPI FADT PM1a_CNT_BLK / PM1b_CNT_BLK (S5).
; Returns if ACPI shutdown is not supported or fails.
acpi_shutdown:
    pushad
    call acpi_find_fadt             ; out: CF=0, EDI = FADT ('FACP'); CF=1 not found
    jc .out

    mov eax, [edi + 4]              ; FADT length
    cmp eax, 68                     ; must reach PM1a_CNT_BLK (offset 64..67)
    jb .out

    mov edx, [edi + 64]             ; PM1a_CNT_BLK
    mov ebx, [edi + 68]             ; PM1b_CNT_BLK (0 if unused)
    cmp eax, 232
    jb .check_pm1a
    test edx, edx
    jnz .check_pm1b_ext
    cmp byte [edi + 208], 1         ; X_PM1a_CNT_BLK space ID == System I/O (1)
    jne .out
    mov edx, [edi + 212]
.check_pm1b_ext:
    test ebx, ebx
    jnz .check_pm1a
    cmp byte [edi + 220], 1         ; X_PM1b_CNT_BLK space ID == System I/O (1)
    jne .check_pm1a
    mov ebx, [edi + 224]
.check_pm1a:
    test edx, edx
    jz .out
    cmp edx, 0xFFFF
    ja .out
    mov [acpi_pm1a], dx
    mov [acpi_pm1b], bx

    ; Locate DSDT
    mov esi, [edi + 40]             ; DSDT 32-bit physical address
    cmp dword [edi + 4], 148
    jb .check_dsdt
    test esi, esi
    jnz .check_dsdt
    cmp dword [edi + 144], 0        ; X_DSDT high dword must be 0 in 32-bit mode
    jne .out
    mov esi, [edi + 140]            ; X_DSDT low dword
.check_dsdt:
    test esi, esi
    jz .out
    cmp dword [esi], 'DSDT'
    jne .out

    mov ecx, [esi + 4]              ; DSDT total length
    cmp ecx, 44                     ; header (36) + minimal _S5_ package
    jb .out
    lea ebp, [esi + ecx]            ; EBP = end of DSDT
    add esi, 36                     ; ESI = start of DSDT AML bytecode

    ; Scan DSDT AML for NameOp (0x08) + [optional '\' 0x5C] + "_S5_" + PackageOp (0x12)
.scan:
    lea eax, [esi + 8]
    cmp eax, ebp
    jae .out
    cmp byte [esi], 0x08            ; NameOp
    jne .next_byte
    lea ebx, [esi + 1]
    cmp byte [ebx], 0x5C            ; optional RootChar '\'
    jne .check_sig
    inc ebx
.check_sig:
    cmp dword [ebx], '_S5_'
    jne .next_byte
    cmp byte [ebx + 4], 0x12        ; PackageOp
    je .found_s5
.next_byte:
    inc esi
    jmp .scan

.found_s5:
    lea esi, [ebx + 5]              ; point to PkgLength byte after PackageOp
    cmp esi, ebp
    jae .out
    movzx eax, byte [esi]
    shr eax, 6                      ; extra PkgLength follow-bytes (0..3)
    lea esi, [esi + eax + 1]        ; skip PkgLength -> point to NumElements
    cmp esi, ebp
    jae .out
    movzx ecx, byte [esi]           ; NumElements
    test ecx, ecx
    jz .out
    inc esi                         ; point to Element 0 (SLP_TYPa)

    call acpi_parse_int
    jc .out
    and eax, 0x07
    shl eax, 10
    or eax, 0x2000                  ; SLP_TYPa | SLP_EN
    mov [acpi_slp_a], ax
    mov [acpi_slp_b], ax            ; default SLP_TYPb = SLP_TYPa if only 1 element

    cmp ecx, 2
    jb .enable_acpi
    call acpi_parse_int             ; Element 1 (SLP_TYPb)
    jc .out
    and eax, 0x07
    shl eax, 10
    or eax, 0x2000                  ; SLP_TYPb | SLP_EN
    mov [acpi_slp_b], ax

.enable_acpi:
    ; Enable ACPI mode via SMI_CMD if SCI_EN (bit 0 of PM1a_CNT_BLK) is currently 0
    mov dx, [acpi_pm1a]
    in ax, dx
    test ax, 0x0001                 ; SCI_EN
    jnz .write_s5

    mov edx, [edi + 48]             ; SMI_CMD
    mov al, [edi + 52]              ; ACPI_ENABLE
    test edx, edx
    jz .write_s5
    cmp edx, 0xFFFF
    ja .write_s5
    test al, al
    jz .write_s5
    out dx, al

    mov ecx, 0x100000
    mov dx, [acpi_pm1a]
.wait_sci:
    in ax, dx
    test ax, 0x0001
    jnz .write_s5
    pause
    loop .wait_sci

.write_s5:
    mov dx, [acpi_pm1a]
    in ax, dx
    and ax, 0xE3FF                  ; clear SLP_TYP (bits 12:10)
    or ax, [acpi_slp_a]             ; set SLP_TYPa | SLP_EN
    out dx, ax

    mov dx, [acpi_pm1b]
    test dx, dx
    jz .wait_off
    in ax, dx
    and ax, 0xE3FF
    or ax, [acpi_slp_b]             ; set SLP_TYPb | SLP_EN
    out dx, ax

.wait_off:
    mov ecx, 0x2000000              ; allow physical power supply time to cut off
.spin:
    pause
    loop .spin

.out:
    popad
    ret

; acpi_parse_int: parse an AML integer at ESI (bounded by EBP).
; out: CF=0, EAX = value, ESI updated; CF=1 invalid/truncated
acpi_parse_int:
    cmp esi, ebp
    jae .bad
    movzx eax, byte [esi]
    inc esi
    cmp al, 0x00                    ; ZeroOp
    je .zero
    cmp al, 0x01                    ; OneOp
    je .one
    cmp al, 0x0A                    ; BytePrefix
    je .byte
    cmp al, 0x0B                    ; WordPrefix
    je .word
    cmp al, 0x0C                    ; DWordPrefix
    je .dword
    cmp al, 0x0E                    ; QWordPrefix
    je .qword
    cmp al, 0x0A                    ; raw byte < 0x0A
    jb .ok
.bad:
    stc
    ret
.zero:
    xor eax, eax
    jmp .ok
.one:
    mov eax, 1
    jmp .ok
.byte:
    cmp esi, ebp
    jae .bad
    movzx eax, byte [esi]
    inc esi
    jmp .ok
.word:
    lea edx, [esi + 2]
    cmp edx, ebp
    ja .bad
    movzx eax, word [esi]
    add esi, 2
    jmp .ok
.dword:
    lea edx, [esi + 4]
    cmp edx, ebp
    ja .bad
    mov eax, [esi]
    add esi, 4
    jmp .ok
.qword:
    lea edx, [esi + 8]
    cmp edx, ebp
    ja .bad
    mov eax, [esi]
    add esi, 8
.ok:
    clc
    ret

; acpi_reset: write the FADT RESET_VALUE to RESET_REG. Returns if not supported.
acpi_reset:
    pushad
    call acpi_find_fadt
    jc .out
    cmp dword [edi + 4], 129        ; table must reach RESET_VALUE
    jb .out
    test dword [edi + 112], 1 << 10 ; RESET_REG_SUP flag
    jz .out
    mov edx, [edi + 120]            ; RESET_REG address (low dword)
    mov al, [edi + 128]             ; RESET_VALUE
    cmp byte [edi + 116], 1         ; address space: 1 = system I/O
    je .io
    cmp byte [edi + 116], 0         ; 0 = system memory
    jne .out
    mov [edx], al
    jmp .out
.io:
    out dx, al
.out:
    popad
    ret

; acpi_find_fadt: locate the ACPI FADT ('FACP') table via RSDT or XSDT.
; out: CF=0, EDI = FADT address; CF=1 not found
acpi_find_fadt:
    movzx esi, word [0x40E]         ; EBDA
    shl esi, 4
    cmp esi, 0x80000
    jb .bios_area
    cmp esi, 0x9FC00
    ja .bios_area
    mov ecx, 64
    call acpi_find_rsdp
    jnc .have_rsdp
.bios_area:
    mov esi, 0xE0000
    mov ecx, 0x2000
    call acpi_find_rsdp
    jc .not_found
.have_rsdp:
    mov edx, esi                    ; preserve RSDP pointer in EDX
    mov ebx, [edx + 16]             ; RSDT
    test ebx, ebx
    jz .try_xsdt
    cmp dword [ebx], 'RSDT'
    jne .try_xsdt
    mov ecx, [ebx + 4]
    cmp ecx, 40
    jb .try_xsdt
    sub ecx, 36
    shr ecx, 2
    lea esi, [ebx + 36]
.find_rsdt:
    mov edi, [esi]
    test edi, edi
    jz .next_rsdt
    cmp dword [edi], 'FACP'
    je .found
.next_rsdt:
    add esi, 4
    loop .find_rsdt

.try_xsdt:
    cmp byte [edx + 15], 2          ; ACPI 2.0+ RSDP revision
    jb .not_found
    cmp dword [edx + 28], 0         ; XSDT must be below 4 GB
    jne .not_found
    mov ebx, [edx + 24]             ; XSDT low dword
    test ebx, ebx
    jz .not_found
    cmp dword [ebx], 'XSDT'
    jne .not_found
    mov ecx, [ebx + 4]
    cmp ecx, 44
    jb .not_found
    sub ecx, 36
    shr ecx, 3
    lea esi, [ebx + 36]
.find_xsdt:
    cmp dword [esi + 4], 0          ; table entry must be below 4 GB
    jne .next_xsdt
    mov edi, [esi]
    test edi, edi
    jz .next_xsdt
    cmp dword [edi], 'FACP'
    je .found
.next_xsdt:
    add esi, 8
    loop .find_xsdt

.not_found:
    stc
    ret
.found:
    clc
    ret

; in: esi = start, ecx = number of 16-byte paragraphs   out: CF=0, esi = RSDP; CF=1 none
acpi_find_rsdp:
.l:
    cmp dword [esi], 'RSD '
    jne .n
    cmp dword [esi + 4], 'PTR '
    jne .n
    push ecx
    mov ecx, 20
    call acpi_checksum
    pop ecx
    je .ok
.n:
    add esi, 16
    loop .l
    stc
    ret
.ok:
    clc
    ret

; in: esi = buffer, ecx = length   out: ZF=1 if the byte sum is zero
acpi_checksum:
    push esi
    push ecx
    xor eax, eax
.c:
    add al, [esi]
    inc esi
    loop .c
    test al, al
    pop ecx
    pop esi
    ret

null_idt:
    dw 0
    dd 0

acpi_pm1a  dw 0
acpi_pm1b  dw 0
acpi_slp_a dw 0
acpi_slp_b dw 0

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
cmd_exit_lit db "exit", 0

msg_shutdown db "Shutting down...", 10, 0
msg_sd1 db "  [1] ACPI S5 soft-off", 10, 0
msg_sd2 db "  [2] emulator power ports", 10, 0
msg_sd3 db "  [3] APM BIOS power-off", 10, 0
msg_safe_off db 13, 10, "It is now safe to turn off your computer.", 13, 10, 0

msg_reboot db "Rebooting...", 10, 0
msg_rb1 db "  [1] ACPI reset register", 10, 0
msg_rb2 db "  [2] chipset reset (0xCF9)", 10, 0
msg_rb3 db "  [3] triple fault", 10, 0
msg_rb4 db "  [4] keyboard controller", 10, 0

msg_menu db "=== MENU ===", 10
         db "1. Buddy Memory Management", 10
         db "2. Interrupt Driven IO Management", 10
         db "3. IPC Message Passing", 10
         db "Type 'reboot' to restart or 'exit' to shut down", 10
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