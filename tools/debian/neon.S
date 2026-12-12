// Linux arm64 regression test for lane addressing and unsigned variable shifts.
// Run using the guest interpreter. Exit status 1 means a mismatched vector.
.global _start
_start:
    sub sp, sp, #32
    mov x0, sp
    movi v0.16b, #0
    str q0, [x0]
    mov w1, #0x1234
    mov v31.h[7], w1
    st1 {v31.h}[7], [x0]
    ldrh w2, [x0]
    cmp w1, w2
    b.ne fail
    ld1 {v0.h}[5], [x0], #2
    umov w2, v0.h[5]
    cmp w1, w2
    b.ne fail
    st1 {v0.h}[5], [x0], #2
    ldurh w2, [x0, #-2]
    cmp w1, w2
    b.ne fail
    ld1 {v0.h}[3], [x0]
    umov w2, v0.h[3]
    cbnz w2, fail
    movi v29.16b, #255
    smov w0, v29.h[7]
    mov w1, #-1
    cmp x0, x1
    b.ne fail
    smov x0, v29.b[15]
    cmn x0, #1
    b.ne fail
    smov x0, v29.s[3]
    cmn x0, #1
    b.ne fail
    movi v1.4s, #0x80, lsl #24
    mov w2, #0x1ff
    dup v2.4s, w2
    ushl v1.4s, v1.4s, v2.4s
    umov w2, v1.s[3]
    mov w3, #0x40000000
    cmp w2, w3
    b.ne fail
    movi v2.16b, #32
    ushl v1.4s, v1.4s, v2.4s
    umaxv s1, v1.4s
    fmov w0, s1
    cbz w0, done
fail:
    mov w0, #1
done:
    mov x8, #93
    svc #0
