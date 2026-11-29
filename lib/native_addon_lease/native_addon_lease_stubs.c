#define _GNU_SOURCE
#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/unixsupport.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdatomic.h>
#include <string.h>
#include <unistd.h>

/* These open without following a final symlink. The caller decides the
   returned descriptor's kind, owner, mode and link count with fstat and
   closes it on refusal, so the refusal can name what it found.

   Each stub that touches the filesystem copies what it will read off the
   OCaml heap, releases the runtime lock around those calls and raises the
   saved errno once the lock is held again, so the other threads of the
   domain run while the calls wait.

   A copy that cannot be made is raised as Unix_error(ENOMEM) like a failed
   call, because the module reports a Unix error from these stubs as a
   value. caml_enter_blocking_section runs pending signal handlers before
   it releases the lock. A handler that raises there skips the frees, and
   the copies of that call stay allocated. */
CAMLprim value masc_native_lease_directory(value path) {
  CAMLparam1(path);
  char *text = caml_stat_strdup_noexc(String_val(path));
  if (text == NULL) { errno = ENOMEM; caml_uerror("native lease directory", path); }
  caml_enter_blocking_section();
  int fd = open(text, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  int saved = fd < 0 ? errno : 0;
  caml_leave_blocking_section();
  caml_stat_free(text);
  if (fd < 0) { errno = saved; caml_uerror("native lease directory", path); }
  CAMLreturn(Val_int(fd));
}
CAMLprim value masc_native_lease_file(value directory, value name, value create) {
  CAMLparam3(directory, name, create);
  const char *text = String_val(name);
  if (caml_string_length(name) != strlen(text) || strchr(text, '/') ||
      !strcmp(text, ".") || !strcmp(text, "..") || !*text) {
    errno = EINVAL; caml_uerror("native lease filename", name);
  }
  int flags = O_RDWR | O_NOFOLLOW | O_CLOEXEC;
  if (Bool_val(create)) flags |= O_CREAT;
  int root = Int_val(directory);
  char *copy = caml_stat_strdup_noexc(text);
  if (copy == NULL) { errno = ENOMEM; caml_uerror("native lease openat", name); }
  caml_enter_blocking_section();
  int fd = openat(root, copy, flags, 0600);
  int saved = fd < 0 ? errno : 0;
  caml_leave_blocking_section();
  caml_stat_free(copy);
  if (fd < 0) { errno = saved; caml_uerror("native lease openat", name); }
  CAMLreturn(Val_int(fd));
}
CAMLprim value masc_native_lease_holder(value descriptor) {
  CAMLparam1(descriptor);
  int fd = Int_val(descriptor);
  struct flock lock;
  memset(&lock, 0, sizeof(lock));
  lock.l_type = F_WRLCK; lock.l_whence = SEEK_SET;
  caml_enter_blocking_section();
  int code = fcntl(fd, F_GETLK, &lock);
  int saved = code < 0 ? errno : 0;
  caml_leave_blocking_section();
  if (code < 0) { errno = saved; caml_uerror("native lease F_GETLK", Nothing); }
  CAMLreturn(Val_int(lock.l_type == F_UNLCK ? 0 : lock.l_pid));
}
CAMLprim value masc_native_lease_replace(value directory, value name, value bytes) {
  CAMLparam3(directory, name, bytes);
  static _Atomic unsigned long sequence = 0;
  char temporary[96];
  int root = Int_val(directory), fd;
  mlsize_t length = caml_string_length(bytes);
  char *target = caml_stat_strdup_noexc(String_val(name));
  /* One byte more than the payload: an empty payload would otherwise ask
     malloc for zero bytes, and NULL from that request is not a failure. */
  char *payload = caml_stat_alloc_noexc(length + 1);
  if (target == NULL || payload == NULL) {
    caml_stat_free(payload);
    caml_stat_free(target);
    errno = ENOMEM; caml_uerror("native metadata copy", name);
  }
  memcpy(payload, String_val(bytes), length);
  /* [step] names the syscall that failed and [failure] keeps its errno: the
     cleanup calls run first and would overwrite errno. */
  const char *step = NULL;
  int failure = 0;
  caml_enter_blocking_section();
  do {
    unsigned long next = atomic_fetch_add_explicit(&sequence, 1, memory_order_relaxed) + 1;
    snprintf(temporary, sizeof(temporary), ".pending-%ld-%lu", (long)getpid(), next);
    fd = openat(root, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
  } while (fd < 0 && errno == EEXIST);
  if (fd < 0) { step = "native metadata temporary"; failure = errno; }
  else {
    mlsize_t offset = 0;
    while (offset < length) {
      ssize_t written = write(fd, payload + offset, length - offset);
      if (written < 0 && errno == EINTR) continue;
      if (written <= 0) {
        step = "native metadata write"; failure = written == 0 ? EIO : errno; break;
      }
      offset += written;
    }
    if (step == NULL && fsync(fd) < 0) {
      step = "native metadata fsync"; failure = errno;
    }
    if (step != NULL) close(fd);
    else if (close(fd) < 0) { step = "native metadata close"; failure = errno; }
    if (step != NULL) unlinkat(root, temporary, 0);
    else if (renameat(root, temporary, root, target) < 0) {
      step = "native metadata publish"; failure = errno; unlinkat(root, temporary, 0);
    } else if (fsync(root) < 0) {
      step = "native metadata directory fsync"; failure = errno;
    }
  }
  caml_leave_blocking_section();
  caml_stat_free(payload);
  caml_stat_free(target);
  if (step != NULL) { errno = failure; caml_uerror(step, name); }
  CAMLreturn(Val_unit);
}
CAMLprim value masc_native_lease_group_leader(value unit) {
  (void)unit;
  return Val_bool(getpid() > 1 && getpid() == getpgrp());
}
