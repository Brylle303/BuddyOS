[BITS 16]
[ORG 0x7C00]
KERNEL_SECTORS equ 48       ; 24576 bytes, must match the padding in kernel.asm
E820_COUNT     equ 0x0500   ; dword: number of memory map entries
E820_ENTRIES   equ 0x0504   ; 24 bytes each (read by kernel.asm)
E820_MAX       equ 32

start:
cli                         ; No interrupts while segments/stack are unset
xor ax, ax
mov ds, ax
mov es, ax
mov ss, ax
mov sp, 0x7C00
jmp 0x0000:.flush           ; Some BIOSes start with CS=0x07C0
.flush:
cld                         ; String instructions go forward
sti
mov [BOOT_DRIVE], dl        ; BIOS passed the boot drive in DL (DS is now set)

mov si, msg_boot
call print_string

; Load the kernel with the LBA (extended) read
mov ah, 0x41                ; Are INT 13h extensions available?
mov bx, 0x55AA
mov dl, [BOOT_DRIVE]
int 0x13
jc disk_error
cmp bx, 0xAA55
jne disk_error
mov ah, 0x42
mov dl, [BOOT_DRIVE]
mov si, disk_packet
int 0x13
jc disk_error

; Enable the A20 line so memory above 1 MB (the buddy pool) is usable
mov ax, 0x2401 ; BIOS "enable A20"
int 0x15
in al, 0x92 ; Fast A20 gate, in case the BIOS call is unsupported
or al, 2
and al, 0xFE ; Never set bit 0 (it resets the machine)
out 0x92, al

; Ask the BIOS for the memory map (INT 15h, EAX=E820h)
xor ebx, ebx                ; continuation value, 0 = start
xor bp, bp                  ; entries stored
mov di, E820_ENTRIES
.e820:
mov eax, 0xE820
mov edx, 0x534D4150         ; 'SMAP'
mov ecx, 24
mov dword [di + 20], 1      ; default for 20-byte replies
int 0x15
jc .e820_done
cmp eax, 0x534D4150
jne .e820_done
inc bp
add di, 24
test ebx, ebx
jz .e820_done
cmp bp, E820_MAX
jb .e820
.e820_done:
movzx eax, bp
mov [E820_COUNT], eax

; Hand off control to the kernel
cld
jmp 0x0000:0x8000
disk_error:
mov si, msg_err
call print_string
jmp $ ; Halt on error
print_string:
mov ah, 0x0E ; BIOS teletype output
mov bx, 0x0007
.loop:
lodsb ; Load next char from [DS:SI] into AL
test al, al ; Check for null terminator (0)
jz .done
int 0x10 ; Print character
jmp .loop
.done:
ret
BOOT_DRIVE db 0
align 4
disk_packet:
db 16, 0                    ; packet size, reserved
dw KERNEL_SECTORS
dw 0x8000, 0x0000           ; destination offset, segment
dq 1                        ; first sector (LBA 0 is this bootloader)
msg_boot db "Bootloader: Loading kernel...", 13, 10, 0
msg_err db "Disk read error!", 0

; Pad bootloader to 510 bytes and append the 2-byte BIOS boot signature
times 510 - ($ - $$) db 0
dw 0xAA55
