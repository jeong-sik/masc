#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>
#include <caml/unixsupport.h>

/* Both Linux and Darwin expose OFD locks which conflict with traditional
 * fcntl/lockf peers. On Linux a BSD flock alone would miss those peers.
 * Keep the zero-to-EOF range independent of the descriptor's current offset,
 * including after an append, seek or rollback.
 * https://man7.org/linux/man-pages/man2/fcntl_locking.2.html
 * https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_descrip.c */
CAMLprim value masc_storage_record_lock(value handle, value writing,
                                       value blocking, value releasing) {
  CAMLparam4(handle, writing, blocking, releasing);
  int fd = Int_val(handle);
  int write_lock = Bool_val(writing);
  int wait = Bool_val(blocking);
  int release = Bool_val(releasing);
  int rc;
  caml_enter_blocking_section();
#if defined(F_OFD_SETLK) && defined(F_OFD_SETLKW)
  struct flock fl = {0};
  fl.l_whence = SEEK_SET;
  fl.l_type = release ? F_UNLCK : (write_lock ? F_WRLCK : F_RDLCK);
  int command = wait ? F_OFD_SETLKW : F_OFD_SETLK;
  do { rc = fcntl(fd, command, &fl); } while (rc < 0 && errno == EINTR);
#elif defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__)
  /* These BSDs share their flock and record lock tables. */
  int command = release ? LOCK_UN : (write_lock ? LOCK_EX : LOCK_SH);
  if (!wait && !release) command |= LOCK_NB;
  do { rc = flock(fd, command); } while (rc < 0 && errno == EINTR);
#else
  /* A silent fallback to F_SETLK would lose ownership on any close. */
  (void)fd; (void)write_lock; (void)wait; (void)release;
  rc = -1;
  errno = ENOTSUP;
#endif
  int failure = rc < 0 ? errno : 0;
  caml_leave_blocking_section();
  if (failure) { errno = failure; uerror("storage_record_lock", Nothing); }
  CAMLreturn(Val_unit);
}
