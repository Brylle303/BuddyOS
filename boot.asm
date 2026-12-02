; Fixed boot sector for real hardware (legacy BIOS, USB stick)
[org 0x7C00]
[bits 16]
KERNEL_SECTORS equ 40   ; must match the pad at the end of kernel.asm
KERNEL_ADDR    equ 0x8000
    jmp short start
    nop
    
; --- BIOS Parameter Block (reserved space; some BIOSes patch these bytes
;     during USB floppy emulation, which would otherwise corrupt code) ---
    db "MYOS    "         ; OEM name
    dw 512                ; bytes/sector
    db 1                  ; sectors/cluster
    dw 1                  ; reserved sectors
    db 2                  ; FATs
    dw 224                ; root entries
    dw 2880               ; total sectors
    db 0xF0               ; media
    dw 9                  ; sectors/FAT
    dw 18                 ; sectors/track
    dw 2                  ; heads
    dd 0                  ; hidden
    dd 0                  ; large sectors
    db 0x80, 0, 0x29      ; drive, reserved, ext sig
    dd 0x12345678         ; serial
    db "MYOS       "      ; label
    db "FAT12   "         ; fs type

start:
    cli
    xor ax, ax
    mov ds, ax            ; set DS BEFORE using memory (original bug)
    mov es, ax
    mov ss, ax
    mov sp, 0x7C00
    sti
    cld
    jmp 0:.flush          ; normalize CS:IP (some BIOSes use 07C0:0000)
.flush:
    mov [boot_drive], dl

    mov si, msg_load
    call print

    ; --- try LBA extended read first (best for USB) ---
    mov ah, 0x41
    mov bx, 0x55AA
    mov dl, [boot_drive]
    int 0x13
    jc .chs
    cmp bx, 0xAA55
    jne .chs
    mov si, dap
    mov ah, 0x42
    mov dl, [boot_drive]
    int 0x13
    jnc .loaded

.chs:                     ; fallback: CHS, one sector at a time (no track-crossing issues)
    mov ah, 0x08          ; get geometry
    mov dl, [boot_drive]
    xor di, di
    int 0x13
    jc disk_err
    and cx, 0x3F
    mov [spt], cx
    movzx dx, dh
    inc dx
    mov [heads], dx

    mov word [lba], 1
    mov bx, KERNEL_ADDR
    mov bp, KERNEL_SECTORS
.next:
    mov ax, [lba]
    xor dx, dx
    div word [spt]        ; ax = lba/spt, dx = lba%spt
    inc dl
    mov cl, dl            ; sector
    xor dx, dx
    div word [heads]      ; ax = cyl, dx = head
    mov ch, al
    shl ah, 6
    or cl, ah
    mov dh, dl
    mov dl, [boot_drive]
    mov ax, 0x0201
    int 0x13
    jc disk_err
    add bx, 512
    inc word [lba]
    dec bp
    jnz .next

.loaded:
    ; enable A20 (BIOS, then fast A20)
    mov ax, 0x2401
    int 0x15
    in al, 0x92
    or al, 2
    and al, 0xFE
    out 0x92, al
    mov dl, [boot_drive]
    jmp 0:KERNEL_ADDR

disk_err:
    mov si, msg_err
    call print
    jmp $

print:
    mov ah, 0x0E
    xor bh, bh
.l: lodsb
    test al, al
    jz .d
    int 0x10
    jmp .l
.d: ret

boot_drive db 0
spt   dw 0
heads dw 0
lba   dw 0
dap:  db 0x10, 0
      dw KERNEL_SECTORS
      dw KERNEL_ADDR, 0
      dq 1
msg_load db "Bootloader: Loading kernel...", 13, 10, 0
msg_err  db "Disk read error!", 0

    times 0x1BE-($-$$) db 0
; --- Partition table: one active entry so laptop BIOSes treat the USB as bootable ---
    db 0x80               ; active
    db 0, 2, 0            ; CHS start (approx)
    db 0x0B               ; type
    db 0xFE, 0xFF, 0xFF   ; CHS end (approx)
    dd 1                  ; LBA start
    dd KERNEL_SECTORS     ; sectors
    times 16*3 db 0
    dw 0xAA55
