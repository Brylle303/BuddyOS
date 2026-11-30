; =====================================================================
; irq_ctl.asm - turn interrupts off and back on around critical code
; Saves EFLAGS so nested sections restore the right state.
; =====================================================================
; IRQ_SAVE: save EFLAGS and disable interrupts
%macro IRQ_SAVE 0
    pushfd
    cli
%endmacro

; IRQ_RESTORE: restore the saved EFLAGS (interrupts return to their old state)
%macro IRQ_RESTORE 0
    popfd
%endmacro

irq_save:                           ; out: EAX = old EFLAGS, interrupts off
    pushfd
    pop eax
    cli
    ret

irq_restore:                        ; in: EAX = value from irq_save
    push eax
    popfd
    ret
