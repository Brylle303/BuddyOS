; =====================================================================
; syscall.asm - INT 0x80 system call gate
;   EAX = number               result in EAX, CF=1 on error
;   1 alloc  EBX=size                          -> address
;   2 free   EBX=address
;   3 send   EBX=from ECX=to ESI=data EDX=len EDI=type
;   4 recv   EBX=pid  ECX=44-byte buffer        (non-blocking)
;   5 yield
; Errors: alloc/free return the allocator codes 1-5, send/recv the IPC
; codes -1..-5, unknown numbers -100. Other registers are preserved.
; All code runs in ring 0, so this is an interface, not protection.
; Do not use it from interrupt handlers.
; =====================================================================
syscall_stub:
    cld
    push ebx
    push ecx
    push edx
    cmp eax, 1
    je .alloc
    cmp eax, 2
    je .free
    cmp eax, 3
    je .send
    cmp eax, 4
    je .recv
    cmp eax, 5
    je .yield
    mov eax, -100
    jmp .fail
.alloc:
    mov eax, ebx
    call buddy_alloc
    jc .fail
    jmp .ok
.free:
    mov eax, ebx
    call buddy_free
    jc .fail
    jmp .ok
.send:
    push edx                        ; len
    push esi                        ; data
    push edi                        ; type
    push ecx                        ; to
    push ebx                        ; from
    call msg_send
    add esp, 20
    jmp .ipc_result
.recv:
    push ecx                        ; out
    push ebx                        ; pid
    call msg_recv
    add esp, 8
.ipc_result:
    test eax, eax
    js .fail
    jmp .ok
.yield:
    call task_yield
    xor eax, eax
.ok:
    pop edx
    pop ecx
    pop ebx
    and dword [esp + 8], 0xFFFFFFFE ; CF=0 in the saved EFLAGS
    iretd
.fail:
    pop edx
    pop ecx
    pop ebx
    or dword [esp + 8], 1           ; CF=1
    iretd
