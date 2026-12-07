#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>

#if defined(__unix__) || defined(__APPLE__)
#include <sys/resource.h>
#endif

CAMLprim value masc_nofile_soft_limit(value unit)
{
  CAMLparam1(unit);
  CAMLlocal1(result);

#if defined(RLIMIT_NOFILE)
  struct rlimit limit;
  if (getrlimit(RLIMIT_NOFILE, &limit) != 0) {
    CAMLreturn(Val_int(0));
  }

  intnat soft_limit;
  if (limit.rlim_cur == RLIM_INFINITY || limit.rlim_cur > (rlim_t)Max_long) {
    soft_limit = Max_long;
  } else {
    soft_limit = (intnat)limit.rlim_cur;
  }

  result = caml_alloc(1, 0);
  Store_field(result, 0, Val_long(soft_limit));
  CAMLreturn(result);
#else
  CAMLreturn(Val_int(0));
#endif
}

#if defined(__APPLE__)
#include <sys/syslimits.h>
#include <caml/unixsupport.h>
#ifndef OPEN_MAX
#error "macOS headers did not define OPEN_MAX, the poll(2) nfds ceiling"
#endif
#endif

/* The constructors of [Nofile_poll_ceiling.outcome] in declaration order:
   [No_poll_ceiling] = 0 and [Within_poll_ceiling] = 1 are immediates,
   [Lowered_to_poll_ceiling { previous_soft; ceiling }] is block tag 0.

   macOS poll(2) returns EINVAL when nfds is above OPEN_MAX, whatever
   RLIMIT_NOFILE allows (xnu bsd/kern/sys_generic.c, poll_nocancel).
   eio_posix passes the highest waited descriptor number plus one as nfds.
   With the soft limit at OPEN_MAX the kernel hands out no descriptor
   number that poll(2) refuses; an open past it fails with EMFILE in the
   operation that asked. The hard limit stays, so a child process can
   raise its own soft limit again. */
CAMLprim value masc_nofile_lower_soft_to_poll_ceiling(value unit)
{
  CAMLparam1(unit);

#if defined(__APPLE__)
  CAMLlocal1(result);
  struct rlimit limit;
  if (getrlimit(RLIMIT_NOFILE, &limit) != 0) {
    uerror("getrlimit", Nothing);
  }
  if (limit.rlim_cur <= (rlim_t)OPEN_MAX) {
    CAMLreturn(Val_int(1));
  }

  intnat previous_soft = limit.rlim_cur > (rlim_t)Max_long
    ? Max_long
    : (intnat)limit.rlim_cur;
  limit.rlim_cur = (rlim_t)OPEN_MAX;
  if (setrlimit(RLIMIT_NOFILE, &limit) != 0) {
    uerror("setrlimit", Nothing);
  }

  result = caml_alloc(2, 0);
  Store_field(result, 0, Val_long(previous_soft));
  Store_field(result, 1, Val_long(OPEN_MAX));
  CAMLreturn(result);
#else
  CAMLreturn(Val_int(0));
#endif
}
