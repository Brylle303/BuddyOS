; =====================================================================
; kmem.asm - the kernel's own buddy pool (IPC table and task stacks)
; Assembles buddy.asm a second time with its own settings and names, so
; the user's 2 MB pool is left completely free for mode 1.
;   kmem_init, kmem_alloc, kmem_free, kmem_dump
; The user pool's public constants (POOL_BASE etc.) are not affected.
; =====================================================================
%define BUDDY_KERNEL
%define BP_BASE  0x00300000
%define BP_SIZE  0x00010000          ; 64 KB
%define BP_ORDER 10                  ; 64 << 10 = 64 KB
%define BP_MAP   0x0002C000          ; 1 KB
%define BP_FREED 0x0002C400          ; 128 bytes
%define BP_UNITS (BP_SIZE / 64)

%define buddy_init   kmem_init
%define buddy_alloc  kmem_alloc
%define buddy_free   kmem_free
%define buddy_dump   kmem_dump
%define addr_to_unit kmem_addr_to_unit
%define list_push    kmem_list_push
%define list_remove  kmem_list_remove
%define free_heads   kmem_free_heads

%include "buddy.asm"

%undef buddy_init
%undef buddy_alloc
%undef buddy_free
%undef buddy_dump
%undef addr_to_unit
%undef list_push
%undef list_remove
%undef free_heads
%undef BP_BASE
%undef BP_SIZE
%undef BP_ORDER
%undef BP_MAP
%undef BP_FREED
%undef BP_UNITS
%undef BUDDY_KERNEL
