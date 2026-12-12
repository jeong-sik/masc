#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>

#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#include <stdint.h>
#endif

/* Only Agent_core_sha256 calls this primitive. Its range has already been
   checked. The context and output belong to this call, including when a
   signal handler hashes another message on the same domain. */
CAMLprim value caml_masc_sha256_string(value src, value offset, value length,
                                      value slice_bytes)
{
  CAMLparam4(src, offset, length, slice_bytes);
#ifdef __APPLE__
  CAMLlocal1(raw);
  CC_SHA256_CTX ctx;
  unsigned char digest[CC_SHA256_DIGEST_LENGTH];
  uintnat pos = Long_val(offset);
  uintnat remaining = Long_val(length);
  uintnat step = Long_val(slice_bytes);

  /* Keep the C boundary safe even if a caller bypasses the OCaml wrapper. */
  uintnat size = caml_string_length(src);
  if (pos > size || remaining > size - pos || step == 0 || step > UINT32_MAX)
    CAMLreturn(Val_none);

  if (!CC_SHA256_Init(&ctx)) CAMLreturn(Val_none);
  while (remaining != 0) {
    uintnat n = remaining < step ? remaining : step;
    /* Only the bounded length narrows to CC_LONG. A collection may move
       src, so borrow its address for the duration of this update only. */
    if (!CC_SHA256_Update(&ctx, String_val(src) + pos, (CC_LONG)n))
      CAMLreturn(Val_none);
    pos += n;
    remaining -= n;
    if (remaining != 0) caml_process_pending_actions();
  }
  if (!CC_SHA256_Final(digest, &ctx)) CAMLreturn(Val_none);
  raw = caml_alloc_initialized_string(sizeof digest, (const char *)digest);
  CAMLreturn(caml_alloc_some(raw));
#else
  CAMLreturn(Val_none);
#endif
}
