//go:build linux && !android && ohos

// The N-API module is loaded with dlopen, after appspawn created its threads.
// Resolve the per-thread Go g slot using the system's dynamic TLS descriptor.
// Both ABIs preserve all registers except the result and the runtime's scratch
// register. No Go or C runtime call is permitted while looking up g.
.section .tbss,"awT",@nobits
.p2align 3
.Lflow_g:
  .zero 8

.text
.p2align 4
.global flowlens_tls
.hidden flowlens_tls
.type flowlens_tls, @function
flowlens_tls:
#if defined(__aarch64__)
  stp x29, x30, [sp, #-16]!
  adrp x0, :tlsdesc:.Lflow_g
  ldr x27, [x0, :tlsdesc_lo12:.Lflow_g]
  add x0, x0, :tlsdesc_lo12:.Lflow_g
  .tlsdesccall .Lflow_g
  blr x27
  ldp x29, x30, [sp], #16
  ret
#elif defined(__x86_64__)
  leaq .Lflow_g@TLSDESC(%rip), %rax
  call *.Lflow_g@TLSCALL(%rax)
  ret
#else
#error Unsupported HarmonyOS ABI
#endif
.size flowlens_tls, .-flowlens_tls
.section .note.GNU-stack,"",@progbits
