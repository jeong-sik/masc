#include <stddef.h>
#if defined(__APPLE__)
#include <sys/types.h>
#include <sys/sysctl.h>
#endif

#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>

/* Observe only: the UUID Darwin draws at each boot, as text. None when the
   sysctl does not answer, and on every other platform. */
CAMLprim value masc_darwin_boot_session(value unit)
{
  CAMLparam1(unit);
  CAMLlocal2(result, text);
  result = Val_none;
#if defined(__APPLE__)
  char uuid[64];
  size_t size = sizeof(uuid);
  /* The size that comes back counts the terminating zero. */
  if (sysctlbyname("kern.bootsessionuuid", uuid, &size, NULL, 0) == 0
      && size > 1 && size <= sizeof(uuid) && uuid[size - 1] == '\0') {
    text = caml_copy_string(uuid);
    result = caml_alloc_some(text);
  }
#endif
  CAMLreturn(result);
}
