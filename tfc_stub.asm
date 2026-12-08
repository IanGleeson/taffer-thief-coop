; Detour stub for the co-op experiment (see dxgi_proxy.c).
; Game code at RVA 0x4ABE9C (network loop handler, per-frame branch) originally does:
;     cmp dword ptr [synching], 0
;     je  <skip synch work>
; The proxy replaces those 13 bytes with a jump (via a near trampoline) to TfcStub. TfcStub saves the
; volatile state, calls TfcHook(rcx = rdi = netman object) on the game thread, restores everything and
; then performs the original compare/branch using g_synch (set by TfcHook from the live synching flag).

EXTERN TfcHook:PROC
PUBLIC TfcStub
PUBLIC g_synch
PUBLIC g_jmpZero
PUBLIC g_jmpNonZero

.data
ALIGN 8
g_jmpZero     DQ 0      ; game address when synching == 0 (original je target, RVA 0x4ABE17)
g_jmpNonZero  DQ 0      ; game address when synching != 0 (fall-through, RVA 0x4ABEA9)
g_synch       DB 0

.code
TfcStub PROC
    pushfq
    push rbp
    mov  rbp, rsp
    and  rsp, -16
    push rax
    push rcx
    push rdx
    push r8
    push r9
    push r10
    push r11
    sub  rsp, 88h                ; 7 pushes (56) + 88h keeps 16-byte alignment; 20h shadow + 60h xmm
    movdqu [rsp+20h], xmm0
    movdqu [rsp+30h], xmm1
    movdqu [rsp+40h], xmm2
    movdqu [rsp+50h], xmm3
    movdqu [rsp+60h], xmm4
    movdqu [rsp+70h], xmm5
    mov  rcx, rdi
    call TfcHook
    movdqu xmm0, [rsp+20h]
    movdqu xmm1, [rsp+30h]
    movdqu xmm2, [rsp+40h]
    movdqu xmm3, [rsp+50h]
    movdqu xmm4, [rsp+60h]
    movdqu xmm5, [rsp+70h]
    add  rsp, 88h
    pop  r11
    pop  r10
    pop  r9
    pop  r8
    pop  rdx
    pop  rcx
    pop  rax
    mov  rsp, rbp
    pop  rbp
    popfq
    cmp  byte ptr [g_synch], 0
    je   synch_zero
    jmp  qword ptr [g_jmpNonZero]
synch_zero:
    jmp  qword ptr [g_jmpZero]
TfcStub ENDP

END
