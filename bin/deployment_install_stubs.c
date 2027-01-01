#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif
#include <errno.h>
#include <sys/file.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>
#include <caml/unixsupport.h>

/* Unix.lockf uses record locks, which do not conflict with flock on Linux.
   The installer keeps a duplicate of this open file description. An
   explicit unlock here would release the installer's lock as well. */
CAMLprim value masc_install_lock_directory(value descriptor)
{
  CAMLparam1(descriptor);
  int fd = Int_val(descriptor);
  int rc;
  caml_enter_blocking_section();
  do {
    rc = flock(fd, LOCK_EX);
  } while (rc < 0 && errno == EINTR);
  int error = errno;
  caml_leave_blocking_section();
  if (rc < 0) {
    errno = error;
    uerror("flock", Nothing);
  }
  CAMLreturn(Val_unit);
}
