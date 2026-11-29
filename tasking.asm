; =====================================================================
; tasking.asm - BuddyOS preemptive tasking + producer/consumer demo
; (NASM, 32-bit). Needs msgpassing.asm included BEFORE this file.
;
; IDEA: a task is (1) its own stack and (2) a saved ESP. Switching
; tasks = save my ESP, load the other's ESP, 'ret'. The ret resumes the
; other task exactly where it stopped.
;
;   tasks_init()                 call once at boot, AFTER ipc_boot
;   task_create(entry, name)     -> task id | -1      (id == IPC pid)
;   task_yield()                 give the CPU to the next ready task
;   tasks_alive()                -> number of live tasks (incl. shell)
;   task_list()                  print the task table
;   task_command                 shell: task / task demo / task list
;
; Scheduling is PREEMPTIVE round-robin: the timer switches tasks every
; tick (10 ms), and a task can also give up the CPU with task_yield
; (directly, or inside msg_recv_wait when its mailbox is empty). The
; shell (kernel_idle loop) is task 0. The scheduler skips tasks whose
; IPC state is IPC_PROC_BLOCKED; msg_send wakes them.
; preempt_lock > 0 stops timer switching (voluntary yields still work);
; never call task_yield while holding it.
; Stacks are 4 KB blocks from the kernel buddy pool with a guard value at the bottom.
; Same convention as msgpassing.asm: cdecl, EAX result, caller cleans.
; =====================================================================

TASK_MAX        equ IPC_MAX_PROCS
TASK_STACK_SIZE equ 0x1000
STACK_GUARD     equ 0xDEADC0DE

TASK_FREE       equ 0
TASK_READY      equ 1
TASK_ZOMBIE     equ 2                ; exited, stack not yet freed
TCB_STATE       equ 0
TCB_ESP         equ 4
TCB_STACK       equ 8                ; stack block (0 for the shell)
TCB_SIZE        equ 12

task_current    dd 0
task_tcbs       times TASK_MAX * TCB_SIZE db 0
preempt_lock    dd 0

; ---- void tasks_init(void)   current code becomes task 0 ("shell")
tasks_init:
    push edi
    cld
    mov edi, task_tcbs
    mov ecx, (TASK_MAX * TCB_SIZE) / 4
    xor eax, eax
    rep stosd
    mov dword [task_tcbs + TCB_STATE], TASK_READY
    mov dword [task_current], 0
    push task_yield
    call ipc_set_yield               ; blocking receive now yields to others
    add esp, 4
    mov dword [preempt_lock], 0
    mov dword [sched_hook], sched_tick
    pop edi
    ret

; called by the timer interrupt, after the PIC has been acknowledged
sched_tick:
    cmp dword [preempt_lock], 0
    jne .done
    call task_yield
.done:
    ret

; free the stacks of exited tasks (never called from an interrupt)
tasks_reap:
    pushad
    inc dword [preempt_lock]
    xor ebx, ebx
.next:
    mov esi, ebx
    imul esi, TCB_SIZE
    add esi, task_tcbs
    cmp dword [esi + TCB_STATE], TASK_ZOMBIE
    jne .skip
    mov eax, [esi + TCB_STACK]
    call kmem_free
    mov dword [esi + TCB_STACK], 0
    mov dword [esi + TCB_STATE], TASK_FREE
.skip:
    inc ebx
    cmp ebx, TASK_MAX
    jb .next
    dec dword [preempt_lock]
    popad
    ret

; ---- int task_create(void (*entry)(void), const char *name)
task_create:
    push ebp
    mov ebp, esp
    push ebx
    push edi
    ; [ebp+8]=entry  [ebp+12]=name
    call tasks_reap
    inc dword [preempt_lock]         ; build the task without being switched
    push dword [ebp + 12]
    call ipc_register                ; mailbox first: its pid IS the task id
    add esp, 4
    test eax, eax
    js .full
    mov ebx, eax                     ; ebx = task id
    mov eax, TASK_STACK_SIZE
    call kmem_alloc
    jc .nomem
    mov dword [eax], STACK_GUARD     ; lowest address: hit by an overflow
    mov edi, ebx
    imul edi, TCB_SIZE
    mov [task_tcbs + edi + TCB_STACK], eax
    ; fake stack frame, as if the task had just been switched out:
    ;   top-4 : task_exit    (entry's 'ret' lands here)
    ;   top-8 : entry        (task_start's 'ret' lands here)
    ;   top-12: task_start   (switch_to's 'ret' lands here: does STI)
    ;   top-16..28: ebp, edi, esi, ebx  (switch_to pops these)
    lea edi, [eax + TASK_STACK_SIZE] ; edi = top of this task's stack
    mov dword [edi - 4], task_exit
    mov eax, [ebp + 8]
    mov dword [edi - 8], eax
    mov dword [edi - 12], task_start
    mov dword [edi - 16], 0
    mov dword [edi - 20], 0
    mov dword [edi - 24], 0
    mov dword [edi - 28], 0
    sub edi, 28
    mov eax, ebx
    imul eax, TCB_SIZE
    mov [task_tcbs + eax + TCB_ESP], edi
    mov dword [task_tcbs + eax + TCB_STATE], TASK_READY
    mov eax, ebx
    jmp .out
.nomem:
    push ebx
    call ipc_unregister
    add esp, 4
.full:
    mov eax, -1
.out:
    dec dword [preempt_lock]
    pop edi
    pop ebx
    pop ebp
    ret

; first thing a brand-new task runs: switching happened with IF=0
task_start:
    sti
    ret                              ; -> entry

; ---- void task_switch_to(tcb *old, tcb *new)      THE context switch
task_switch_to:
    mov eax, [esp + 4]
    mov edx, [esp + 8]
    push ebp                         ; save callee-saved registers
    push edi
    push esi
    push ebx
    mov [eax + TCB_ESP], esp         ; remember where the old task stopped
    mov esp, [edx + TCB_ESP]         ; <<< now on the NEW task's stack
    pop ebx
    pop esi
    pop edi
    pop ebp
    ret                              ; resumes the new task

; ---- void task_yield(void)   round-robin; skips FREE and IPC-BLOCKED tasks
; Runs with interrupts off from start to finish; flags are per task.
task_yield:
    pushfd
    cli
    push ebx
    mov ebx, [task_current]
    mov eax, ebx
    imul eax, TCB_SIZE
    mov edx, [task_tcbs + eax + TCB_STACK]
    test edx, edx
    jz .guard_ok                     ; the shell uses the kernel stack
    cmp dword [edx], STACK_GUARD
    jne stack_overflow
.guard_ok:
    mov ecx, ebx
.search:
    inc ecx
    cmp ecx, TASK_MAX
    jb .check
    xor ecx, ecx
.check:
    cmp ecx, ebx
    je .none                         ; full circle: nobody else wants the CPU
    mov eax, ecx
    imul eax, TCB_SIZE
    cmp dword [task_tcbs + eax + TCB_STATE], TASK_READY
    jne .search
    mov edx, ecx
    imul edx, IPC_P_SIZE
    add edx, [ipc_table]
    cmp dword [edx + IPC_P_STATE], IPC_PROC_BLOCKED
    je .search
    mov [task_current], ecx          ; found: switch ebx -> ecx
    imul ebx, TCB_SIZE
    add ebx, task_tcbs               ; old tcb
    imul ecx, TCB_SIZE
    add ecx, task_tcbs               ; new tcb
    push ecx
    push ebx
    call task_switch_to
    add esp, 8                       ; (runs when we are switched back in)
.none:
    pop ebx
    popfd
    ret

stack_overflow:
    cli
    mov esi, tk_s_overflow
    call print_string
    mov eax, [task_current]
    call print_dec
    call newline
.halt:
    hlt
    jmp .halt
tk_s_overflow db "*** STACK OVERFLOW in task ", 0

; ---- runs when a task's entry function returns
task_exit:
    cli
    mov eax, [task_current]
    imul eax, TCB_SIZE
    mov dword [task_tcbs + eax + TCB_STATE], TASK_ZOMBIE
    push dword [task_current]
    call ipc_unregister
    add esp, 4
.forever:
    call task_yield                  ; interrupts stay off until we are gone
    jmp .forever

; ---- int tasks_alive(void)
tasks_alive:
    xor eax, eax
    xor ecx, ecx
.count:
    cmp ecx, TASK_MAX
    jae .done
    mov edx, ecx
    imul edx, TCB_SIZE
    cmp dword [task_tcbs + edx + TCB_STATE], TASK_READY
    jne .next
    inc eax
.next:
    inc ecx
    jmp .count
.done:
    ret

; ---- void task_list(void)
task_list:
    pushad
    xor ebx, ebx
.loop:
    cmp ebx, TASK_MAX
    jae .done
    mov eax, ebx
    imul eax, TCB_SIZE
    cmp dword [task_tcbs + eax + TCB_STATE], TASK_READY
    jne .next
    mov esi, tk_s_id
    call print_string
    mov eax, ebx
    call print_dec
    mov esi, tk_s_name
    call print_string
    mov eax, ebx
    imul eax, IPC_P_SIZE
    add eax, [ipc_table]
    lea esi, [eax + IPC_P_NAME]
    call print_string
    mov esi, tk_s_state
    call print_string
    mov esi, tk_s_ready
    cmp ebx, [task_current]
    jne .not_cur
    mov esi, tk_s_running
    jmp .show
.not_cur:
    mov eax, ebx
    imul eax, IPC_P_SIZE
    add eax, [ipc_table]
    cmp dword [eax + IPC_P_STATE], IPC_PROC_BLOCKED
    jne .show
    mov esi, tk_s_blocked
.show:
    call print_string
    call newline
.next:
    inc ebx
    jmp .loop
.done:
    popad
    ret

; =====================================================================
; Demo: producer sends 5 messages, consumer blocks waiting for them.
; =====================================================================
tk_prod_pid  dd 0
tk_cons_pid  dd 0

tk_n_cons    db "consumer", 0
tk_n_prod    db "producer", 0
tk_msgs      db "msg 1", 0, 0, 0
             db "msg 2", 0, 0, 0
             db "msg 3", 0, 0, 0
             db "msg 4", 0, 0, 0
             db "msg 5", 0, 0, 0

tk_s_id      db "  id=", 0
tk_s_name    db " name=", 0
tk_s_state   db " state=", 0
tk_s_ready   db "READY", 0
tk_s_running db "RUNNING", 0
tk_s_blocked db "BLOCKED", 0

tk_c_wait    db "[consumer] mailbox empty -> blocking...", 10, 0
tk_c_got     db "[consumer] woke up, got: ", 0
tk_c_from    db "  (from pid ", 0
tk_c_close   db ")", 10, 0
tk_p_table   db "[producer] task table right now:", 10, 0
tk_p_sent    db "[producer] sent: ", 0

tk_consumer:
    sub esp, IPC_MSG_SIZE            ; message buffer on this task's stack
    inc dword [preempt_lock]
    mov esi, tk_c_wait
    call print_string
    dec dword [preempt_lock]
    mov ebx, 5                       ; messages to receive (survives yields)
.loop:
    mov eax, esp
    push eax                         ; out
    push dword [tk_cons_pid]
    call msg_recv_wait               ; empty -> BLOCKED -> yield
    add esp, 8
    test eax, eax
    jnz .done
    mov byte [esp + IPC_M_DATA + IPC_MSG_DATA - 1], 0
    inc dword [preempt_lock]
    mov esi, tk_c_got
    call print_string
    lea esi, [esp + IPC_M_DATA]
    call print_string
    mov esi, tk_c_from
    call print_string
    mov eax, [esp + IPC_M_SENDER]
    call print_dec
    mov esi, tk_c_close
    call print_string
    dec dword [preempt_lock]
    dec ebx
    jnz .loop
.done:
    add esp, IPC_MSG_SIZE
    ret                              ; -> task_exit

tk_producer:
    inc dword [preempt_lock]
    mov esi, tk_p_table              ; show the consumer is really BLOCKED
    call print_string
    call task_list
    dec dword [preempt_lock]
    mov ebx, 0                       ; message index 0..4
.loop:
    mov eax, ebx
    shl eax, 3                       ; * 8 bytes per message string
    lea edi, [tk_msgs + eax]
    inc dword [preempt_lock]         ; send and report before the reply
    push dword 6                     ; len ("msg N" + 0)
    push edi
    push dword 1                     ; type
    push dword [tk_cons_pid]
    push dword [tk_prod_pid]
    call msg_send
    add esp, 20
    mov esi, tk_p_sent
    call print_string
    mov esi, edi
    call print_string
    call newline
    dec dword [preempt_lock]
    call task_yield                  ; let the consumer run
    inc ebx
    cmp ebx, 5
    jb .loop
    ret                              ; -> task_exit

task_demo:
    inc dword [preempt_lock]         ; start neither task until both exist
    push tk_n_cons                   ; consumer first, so it blocks first
    push tk_consumer
    call task_create
    add esp, 8
    test eax, eax
    js .nofree
    mov [tk_cons_pid], eax
    push tk_n_prod
    push tk_producer
    call task_create
    add esp, 8
    test eax, eax
    js .nopartner
    mov [tk_prod_pid], eax
    mov esi, tk_d_start
    call print_string
    dec dword [preempt_lock]
.wait:
    call task_yield                  ; the shell is task 0: take turns
    call tasks_alive
    cmp eax, 1
    ja .wait
    call tasks_reap
    mov esi, tk_d_done
    jmp print_string
.nopartner:                          ; remove the consumer again
    push dword [tk_cons_pid]
    call ipc_unregister
    add esp, 4
    mov eax, [tk_cons_pid]
    imul eax, TCB_SIZE
    mov dword [task_tcbs + eax + TCB_STATE], TASK_ZOMBIE
    call tasks_reap
.nofree:
    dec dword [preempt_lock]
    mov esi, tk_d_nofree
    jmp print_string

; ---- "task preempt": two tasks that never yield. Their counters can
; only advance if the timer takes the CPU away from them.
tk_spin_count dd 0, 0
tk_spin_stop  dd 0
tk_n_spin_a   db "spin_a", 0
tk_n_spin_b   db "spin_b", 0

tk_spin_a:
    inc dword [tk_spin_count]
    cmp dword [tk_spin_stop], 0
    je tk_spin_a
    ret
tk_spin_b:
    inc dword [tk_spin_count + 4]
    cmp dword [tk_spin_stop], 0
    je tk_spin_b
    ret

task_preempt:
    mov dword [tk_spin_count], 0
    mov dword [tk_spin_count + 4], 0
    mov dword [tk_spin_stop], 0
    inc dword [preempt_lock]
    push tk_n_spin_a
    push tk_spin_a
    call task_create
    add esp, 8
    mov ebx, eax
    push tk_n_spin_b
    push tk_spin_b
    call task_create
    add esp, 8
    dec dword [preempt_lock]
    or ebx, eax                      ; negative if either one failed
    js .fail
    mov ebx, [tick_count]
.run:                                ; the shell does not yield either
    mov eax, [tick_count]
    sub eax, ebx
    cmp eax, 50
    jb .run
    mov dword [tk_spin_stop], 1
    call .drain
    mov esi, tk_s_spin_a
    call print_string
    mov eax, [tk_spin_count]
    call print_dec
    mov esi, tk_s_spin_b
    call print_string
    mov eax, [tk_spin_count + 4]
    call print_dec
    call newline
    mov esi, tk_s_spin_fail
    cmp dword [tk_spin_count], 0
    je print_string
    cmp dword [tk_spin_count + 4], 0
    je print_string
    mov esi, tk_s_spin_ok
    jmp print_string
.fail:
    mov dword [tk_spin_stop], 1
    call .drain
    mov esi, tk_d_nofree
    jmp print_string
.drain:                              ; wait for the spinners to exit
    call task_yield
    call tasks_alive
    cmp eax, 1
    ja .drain
    jmp tasks_reap

tk_s_spin_a    db "spin_a count: ", 0
tk_s_spin_b    db "   spin_b count: ", 0
tk_s_spin_ok   db "PASS: the timer switched between tasks that never yield", 10, 0
tk_s_spin_fail db "FAIL: a task never ran", 10, 0

tk_d_start   db "Started consumer and producer. Running...", 10, 0
tk_d_done    db "Demo finished: both tasks exited.", 10, 0
tk_d_nofree  db "Cannot start: no free process slots (see 'ipc status')", 10, 0

; =====================================================================
; Shell command: CF=0 handled, CF=1 not mine (same as ipc_command)
; =====================================================================
tk_k_task    db "task", 0
tk_k_demo    db "demo", 0
tk_k_list    db "list", 0
tk_k_preempt db "preempt", 0
tk_help      db "=== TASKING ===", 10
             db "task demo      producer/consumer: shows blocking receive + wake-up", 10
             db "task preempt   timer switching between tasks that never yield", 10
             db "task list      show running tasks and their state", 10, 0

task_command:
    pushad
    mov esi, cmd_buf
    mov edi, tk_k_task
    call ic_word                     ; helper from msgpassing.asm
    test al, al
    jz .not_mine
    cmp byte [esi], 0
    je .help
    mov edi, tk_k_demo
    call ic_word
    test al, al
    jnz .demo
    mov edi, tk_k_preempt
    call ic_word
    test al, al
    jnz .preempt
    mov edi, tk_k_list
    call ic_word
    test al, al
    jnz .list
.help:
    mov esi, tk_help
    call print_string
    jmp .handled
.demo:
    call task_demo
    jmp .handled
.list:
    call task_list
    jmp .handled
.preempt:
    call task_preempt
.handled:
    popad
    clc
    ret
.not_mine:
    popad
    stc
    ret