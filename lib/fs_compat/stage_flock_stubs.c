#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#if defined(__APPLE__) && !defined(_DARWIN_C_SOURCE)
#define _DARWIN_C_SOURCE
#endif
#include <errno.h>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>
#include <caml/unixsupport.h>

/* flock(2) is tied to the open-file description, never the process inode table,
   so probing from a fresh descriptor cannot drop a live writer's stage lock. */
CAMLprim value caml_masc_stage_flock_try_lock_ex(value v_fd)
{
  CAMLparam1(v_fd);
  int fd = Int_val(v_fd);
  int rc;
  do {
    rc = flock(fd, LOCK_EX | LOCK_NB);
  } while (rc < 0 && errno == EINTR);
  CAMLreturn(Val_bool(rc == 0));
}

CAMLprim value caml_masc_stage_flock_lock_ex(value v_fd, value v_path)
{
  CAMLparam2(v_fd, v_path);
  int fd = Int_val(v_fd);
  int rc;
  do {
    rc = flock(fd, LOCK_EX | LOCK_NB);
  } while (rc < 0 && errno == EINTR);
  if (rc < 0) {
    uerror("flock", v_path);
  }
  CAMLreturn(Val_unit);
}

static value probe_flock(value v_path, int mode)
{
  CAMLparam1(v_path);
  char *path = caml_stat_strdup(String_val(v_path));
  int fd = -1, held = 0;
  struct stat st;
  caml_enter_blocking_section();
  do {
    fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
  } while (fd < 0 && errno == EINTR);
  if (fd >= 0) {
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode)) {
      int rc;
      do {
        rc = flock(fd, mode | LOCK_NB);
      } while (rc < 0 && errno == EINTR);
      if (rc < 0 && (errno == EWOULDBLOCK || errno == EAGAIN)) {
        held = 1;
      } else if (rc == 0) {
        (void)flock(fd, LOCK_UN);
      }
    }
    (void)close(fd);
  }
  caml_leave_blocking_section();
  caml_stat_free(path);
  CAMLreturn(Val_bool(held));
}

CAMLprim value caml_masc_stage_flock_is_held(value v_path)
{
  return probe_flock(v_path, LOCK_EX);
}

CAMLprim value caml_masc_stage_flock_is_exclusive(value v_path)
{
  return probe_flock(v_path, LOCK_SH);
}
