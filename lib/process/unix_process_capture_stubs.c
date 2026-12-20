/* Synchronous foreground I/O. Only descriptors and copied poll entries
   cross a blocking section. All parent pipe ends are nonblocking. */
#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>
#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>
#include <caml/unixsupport.h>

/* Wait for a reason to try I/O. The OCaml caller services each live end
   at most once before checking child state and its monotonic deadline.
   poll, unlike select, does not index a fixed bitmap by descriptor number. */
CAMLprim value masc_foreground_wait(value reads, value writes, value seconds)
{
  CAMLparam3(reads, writes, seconds);
  mlsize_t nr = Wosize_val(reads), nw = Wosize_val(writes);
  mlsize_t n = nr + nw;
  if ((nfds_t)n != n || n > SIZE_MAX / sizeof(struct pollfd))
    caml_invalid_argument("foreground descriptor count");
  double ms = Double_val(seconds) * 1000.0;
  int wait = ms < 0 ? -1 : ms >= INT_MAX ? INT_MAX : (int)ceil(ms);
  struct pollfd *fds = n ? caml_stat_alloc(n * sizeof(*fds)) : NULL;
  for (mlsize_t i = 0; i < n; ++i) {
    fds[i].fd = Int_val(i < nr ? Field(reads, i) : Field(writes, i - nr));
    fds[i].events = i < nr ? POLLIN : POLLOUT;
    fds[i].revents = 0;
  }
  caml_enter_blocking_section();
  int rc = poll(fds, (nfds_t)n, wait);
  int error = rc < 0 ? errno : 0;
  if (fds) caml_stat_free(fds);
  caml_leave_blocking_section();
  if (error != 0 && error != EINTR) caml_unix_error(error, "poll", Nothing);
  CAMLreturn(Val_unit);
}

/* Take a finite drain boundary after the group has been released. */
CAMLprim value masc_foreground_queued_bytes(value v_fd)
{
  CAMLparam1(v_fd);
  int bytes, rc;
  do {
    rc = ioctl(Int_val(v_fd), FIONREAD, &bytes);
  } while (rc < 0 && errno == EINTR);
  if (rc < 0) uerror("FIONREAD", Nothing);
  CAMLreturn(Val_int(bytes));
}

/* Only the writer feeding a literal input needs this protection. Changing
   SIGPIPE disposition for the whole process also changes unrelated children. */
CAMLprim value masc_foreground_prepare_input(value v_fd)
{
  CAMLparam1(v_fd);
#ifdef __APPLE__
  if (fcntl(Int_val(v_fd), F_SETNOSIGPIPE, 1) < 0)
    uerror("F_SETNOSIGPIPE", Nothing);
#endif
  CAMLreturn(Val_unit);
}

CAMLprim value masc_foreground_write_input(value v_fd, value data, value v_offset)
{
  CAMLparam3(v_fd, data, v_offset);
  mlsize_t offset = Long_val(v_offset), length = caml_string_length(data);
  if (offset > length) caml_invalid_argument("foreground input offset");
#ifndef __APPLE__
  sigset_t block, saved, pending;
  sigemptyset(&block);
  sigaddset(&block, SIGPIPE);
  int rc = pthread_sigmask(SIG_BLOCK, &block, &saved);
  if (rc != 0) caml_unix_error(rc, "pthread_sigmask", Nothing);
  if (sigpending(&pending) < 0) {
    int error = errno;
    pthread_sigmask(SIG_SETMASK, &saved, NULL);
    caml_unix_error(error, "sigpending", Nothing);
  }
#endif
  /* Never release the runtime with a pointer into the OCaml heap. */
  /* Darwin rejects a write count above INT_MAX even on a nonblocking pipe. */
  mlsize_t remaining = length - offset;
  size_t requested = remaining > INT_MAX ? INT_MAX : remaining;
  ssize_t n = write(Int_val(v_fd), String_val(data) + offset, requested);
  int error = n < 0 ? errno : 0;
#ifndef __APPLE__
  if (error == EPIPE && !sigismember(&pending, SIGPIPE)) {
    /* Consume only a newly pending signal in this thread. SIG_IGN may
       have discarded it, hence an immediate rather than blocking wait. */
    const struct timespec now = {0, 0};
    while (sigtimedwait(&block, NULL, &now) < 0 && errno == EINTR) {}
  }
  rc = pthread_sigmask(SIG_SETMASK, &saved, NULL);
  if (rc != 0) caml_unix_error(rc, "pthread_sigmask", Nothing);
#endif
  if (n < 0) caml_unix_error(error, "write", Nothing);
  CAMLreturn(Val_long(n));
}
