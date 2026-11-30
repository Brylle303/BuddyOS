; irq_ctl.asm - save/restore EFLAGS to disable and re-enable interrupts around critical code.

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
