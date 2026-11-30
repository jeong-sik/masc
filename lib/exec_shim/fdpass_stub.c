/* fdpass_stub.c — SCM_RIGHTS file-descriptor passing for masc-exec-shim.
 *
 * ocaml_shim_send_fd : Unix.file_descr -> Unix.file_descr -> unit
 *   Sends [fd] as SCM_RIGHTS ancillary data over the connected unix-domain
 *   socket [sock], with a one-byte payload.  Raises Unix.Unix_error on
 *   failure.
 *
 * ocaml_shim_recv_fd : Unix.file_descr -> Unix.file_descr
 *   Receives exactly one SCM_RIGHTS descriptor over [sock], close-on-exec.
 *   Raises Unix.Unix_error on failure, or Failure when the message carried
 *   anything but one descriptor in one SCM_RIGHTS block: none, more than
 *   one, or more than the control buffer holds (MSG_CTRUNC). On Linux
 *   every descriptor such a message delivered is closed before the
 *   Failure. XNU installs descriptors past the control buffer that
 *   recvmsg does not report, and those stay open; the shim's only
 *   receiver runs on Linux.
 *
 * Why a stub: OCaml's Unix module does not expose sendmsg/recvmsg ancillary
 * data, and a seccomp SECCOMP_FILTER_FLAG_NEW_LISTENER fd is created inside
 * the child — the filter must be installed there, not in the shim, so the
 * shim's own syscalls stay unrestricted.  The child hands that listener fd
 * to the shim over a unix-domain socket before exec; the shim then polls it
 * for SECCOMP_IOCTL_NOTIF_RECV.  See
 * docs/superpowers/specs/2026-09-14-refused-observe-observation-path-design.md
 * (task-1568 phase 2).
 */
#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/fail.h>
#include <caml/unixsupport.h>
#include <errno.h>
#include <string.h>
#include <unistd.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <fcntl.h>

/* Linux marks received descriptors close-on-exec as it installs them
   (MSG_CMSG_CLOEXEC). XNU has no such flag, so there the one descriptor
   kept gets FD_CLOEXEC right after recvmsg. The shim's only receiver runs
   on Linux; the macOS build compiles this file and never calls it. */
#ifdef MSG_CMSG_CLOEXEC
#define SHIM_RECV_FLAGS MSG_CMSG_CLOEXEC
#else
#define SHIM_RECV_FLAGS 0
#endif

/* Room for several descriptors, so the extra ones a sender attaches arrive
   where close_received can close them. Past this many Linux does not
   install the rest and sets MSG_CTRUNC. */
#define SHIM_RECV_FD_SLOTS 8

/* Closes every descriptor [msg] delivered, in every SCM_RIGHTS block. A
   truncated block can claim more than the buffer holds (XNU sets cmsg_len
   from what it installed), so only the descriptors inside msg_controllen
   are read. */
static void close_received(struct msghdr *msg)
{
  unsigned char *end = (unsigned char *)msg->msg_control + msg->msg_controllen;
  for (struct cmsghdr *cmsg = CMSG_FIRSTHDR(msg); cmsg != NULL;
       cmsg = CMSG_NXTHDR(msg, cmsg)) {
    if (cmsg->cmsg_level != SOL_SOCKET || cmsg->cmsg_type != SCM_RIGHTS
        || cmsg->cmsg_len < CMSG_LEN(0) || CMSG_DATA(cmsg) >= end)
      continue;
    size_t count = (cmsg->cmsg_len - CMSG_LEN(0)) / sizeof(int);
    size_t room = (size_t)(end - CMSG_DATA(cmsg)) / sizeof(int);
    if (count > room) count = room;
    for (size_t i = 0; i < count; i++) {
      int fd;
      memcpy(&fd, CMSG_DATA(cmsg) + i * sizeof(int), sizeof(int));
      close(fd);
    }
  }
}

CAMLprim value ocaml_shim_send_fd(value vsock, value vfd)
{
  CAMLparam2(vsock, vfd);
  int sock = Int_val(vsock);
  int fd = Int_val(vfd);
  char payload = 'F';
  struct iovec iov;
  struct msghdr msg;
  char control[CMSG_SPACE(sizeof(int))];
  struct cmsghdr *cmsg;
  ssize_t sent;

  iov.iov_base = &payload;
  iov.iov_len = 1;
  memset(&msg, 0, sizeof(msg));
  memset(control, 0, sizeof(control));
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control;
  msg.msg_controllen = sizeof(control);
  cmsg = CMSG_FIRSTHDR(&msg);
  cmsg->cmsg_level = SOL_SOCKET;
  cmsg->cmsg_type = SCM_RIGHTS;
  cmsg->cmsg_len = CMSG_LEN(sizeof(int));
  memcpy(CMSG_DATA(cmsg), &fd, sizeof(int));

  do {
    sent = sendmsg(sock, &msg, 0);
  } while (sent < 0 && errno == EINTR);
  if (sent < 0)
    uerror("sendmsg", Nothing);
  CAMLreturn(Val_unit);
}

CAMLprim value ocaml_shim_recv_fd(value vsock)
{
  CAMLparam1(vsock);
  int sock = Int_val(vsock);
  char payload;
  struct iovec iov;
  struct msghdr msg;
  char control[CMSG_SPACE(sizeof(int) * SHIM_RECV_FD_SLOTS)];
  struct cmsghdr *cmsg;
  ssize_t got;
  int fd;

  iov.iov_base = &payload;
  iov.iov_len = 1;
  memset(&msg, 0, sizeof(msg));
  memset(control, 0, sizeof(control));
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control;
  msg.msg_controllen = sizeof(control);

  /* Close-on-exec keeps the received descriptor out of anything the shim
     execs later. */
  do {
    got = recvmsg(sock, &msg, SHIM_RECV_FLAGS);
  } while (got < 0 && errno == EINTR);
  if (got < 0)
    uerror("recvmsg", Nothing);
  /* HIGH-RISK-UNREVIEWED: the listener fd that decides what an Observe
     payload may do crosses here. One message carries one descriptor; a
     message holding more, or one the kernel truncated, is refused whole
     rather than kept in part. */
  cmsg = CMSG_FIRSTHDR(&msg);
  if ((msg.msg_flags & MSG_CTRUNC) != 0 || cmsg == NULL
      || cmsg->cmsg_level != SOL_SOCKET || cmsg->cmsg_type != SCM_RIGHTS
      || cmsg->cmsg_len != CMSG_LEN(sizeof(int))
      || CMSG_NXTHDR(&msg, cmsg) != NULL) {
    close_received(&msg);
    caml_failwith("recvmsg: expected exactly one SCM_RIGHTS descriptor");
  }
  memcpy(&fd, CMSG_DATA(cmsg), sizeof(int));
#ifndef MSG_CMSG_CLOEXEC
  if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0) {
    int saved = errno;
    close(fd);
    errno = saved;
    uerror("fcntl", Nothing);
  }
#endif
  CAMLreturn(Val_int(fd));
}
