/* observe_stub.c — the box masc-exec-shim puts a payload in.
 *
 * ocaml_shim_observe_support : unit -> int
 *   The Landlock ABI version this kernel enforces (>= 1), or 0 when the
 *   shim cannot box a payload here: no Landlock, no seccomp, or not Linux.
 *   Read-only: LANDLOCK_CREATE_RULESET_VERSION creates nothing.
 *
 * ocaml_shim_restrict_self : string -> bool -> bool -> Exec_shim.box_outcome
 *   restrict_self scratch deny_fs deny_net, called in the child between
 *   chdir and execvpe. Every step is a raw syscall the kernel enforces on
 *   this process and everything it execs; none needs privilege beyond
 *   no_new_privs, which is set first. The answer names the step that
 *   refused, or that every requested step applied (enum shim_box_outcome
 *   below).
 *
 *   deny_fs: a Landlock ruleset handling every filesystem access right the
 *   running ABI knows. "/" is allowed EXECUTE | READ_FILE | READ_DIR only;
 *   [scratch] (when non-empty) is allowed everything the ruleset handles.
 *   The verified /dev/null character device also permits read/write, so
 *   ordinary discard redirections work without granting persistent writes.
 *
 *   deny_net: a seccomp filter that answers socket(2) with EPERM for every
 *   address family. Landlock ABI 4 restricts TCP only and leaves UDP (DNS)
 *   open until ABI 10; refusing the socket itself closes both on any
 *   kernel with seccomp filtering. io_uring_setup, io_uring_enter and
 *   io_uring_register get the same answer: IORING_OP_SOCKET makes a socket
 *   without calling socket(2). Foreign-architecture syscalls are killed,
 *   as every seccomp filter must.
 *
 *   Non-Linux: raises Unix.Unix_error ENOSYS, and the shim never gets here
 *   because support reads 0.
 *
 * ocaml_shim_user_notif_supported : unit -> bool
 *   Whether this kernel accepts SECCOMP_FILTER_FLAG_NEW_LISTENER (Linux
 *   >= 5.0): the flag [deny_sockets] would need to hand the supervisor a
 *   listener fd instead of answering socket(2) with EPERM straight out of
 *   the filter, so a refused observe can carry evidence of the attempt
 *   itself rather than only "the box applied" (task-1568, PR #36032
 *   review 5192723206). A capability probe only: it forks a throwaway
 *   child that tries to install an allow-all listener filter and reports
 *   whether the kernel accepted it, then exits without running a payload.
 *   The calling thread's own seccomp state is untouched either way — a
 *   filter, once installed on a thread, can only add restrictions, so this
 *   can never be probed in-process without side effects that outlive the
 *   probe. Nothing in this PR wires the fd this reports back to the
 *   parent yet: doing that needs SCM_RIGHTS across the existing boundary
 *   pipe (a plain pipe cannot carry a file descriptor), which is deferred
 *   to the PR that also adds the supervisor's read/decode/respond loop.
 *
 * --- Effect box: an allowlist (RFC effect-mode-stays-inside-the-keeper-root) ---
 *
 * The Observe box grants "/" and takes writes away. An Effect payload has to
 * write, so its box grants only what it names: every rule is one of the four
 * primitives below, and a path with no rule is refused by the kernel.
 *
 * ocaml_shim_effect_support : unit -> int
 *   The Landlock ABI this kernel enforces, or 0. Unlike
 *   ocaml_shim_observe_support this asks nothing of seccomp: the Effect box
 *   is a Landlock ruleset alone.
 *
 * ocaml_shim_effect_ruleset : unit -> Unix.file_descr
 *   An empty, close-on-exec ruleset that handles every filesystem right the
 *   ABI knows. Nothing is restricted yet: the descriptor is a box waiting to
 *   be put on. Below ABI 3 it is EOPNOTSUPP: ABI 3 added
 *   LANDLOCK_ACCESS_FS_TRUNCATE, without which one Keeper could empty
 *   another Keeper's token file through a direct truncate(2).
 *
 * ocaml_shim_effect_grant : Unix.file_descr -> string -> bool -> bool -> unit
 *   grant fd path writable nofollow: one LANDLOCK_RULE_PATH_BENEATH rule
 *   under [path]. [writable] allows every right the ruleset handles;
 *   otherwise execute, read and list only. [nofollow] refuses a link that
 *   stands at [path] itself and requires a directory there; it is for the
 *   roots a config or a request names, which a payload might otherwise
 *   re-point through a link. Without it links are followed, as the system
 *   roots need on a merged-/usr host.
 *
 * ocaml_shim_effect_grant_device : fd -> string -> bool -> major -> minor
 *   The same rule bound to the character device at [path], which must be
 *   exactly [major]:[minor]: O_PATH|O_NOFOLLOW plus fstat, as /dev/null
 *   below. [writable] adds WRITE_FILE to READ_FILE.
 *
 * ocaml_shim_restrict_self_fd : Unix.file_descr -> unit
 *   Puts a built ruleset on the calling process for good: no_new_privs, then
 *   landlock_restrict_self. Called in the forked child right before execvpe.
 *
 * The parent builds the box before forking (ruleset, grant, grant, ...), so a
 * path that cannot be granted is known while the request can still be refused
 * with its reason. The child only puts it on. All four raise Unix.Unix_error
 * naming the failing call. Non-Linux: ENOSYS, and effect_support reads 0 so
 * the shim never gets there.
 *
 * Constants are spelled here rather than taken from <linux/landlock.h> and
 * <linux/seccomp.h>: the static musl build (scripts/build-shim-static.sh)
 * has no linux-headers, and these are stable kernel ABI values.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <caml/mlvalues.h>
#include <caml/memory.h>
#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/unixsupport.h>

#ifdef __linux__
#include <fcntl.h>
#include <poll.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/uio.h>
#include <sys/types.h>
#include <sys/wait.h>

#ifndef SYS_landlock_create_ruleset
#define SYS_landlock_create_ruleset 444
#endif
#ifndef SYS_landlock_add_rule
#define SYS_landlock_add_rule 445
#endif
#ifndef SYS_landlock_restrict_self
#define SYS_landlock_restrict_self 446
#endif
/* io_uring shares the unified syscall numbers on aarch64 and x86_64, like
   landlock above. */
#ifndef SYS_io_uring_setup
#define SYS_io_uring_setup 425
#endif
#ifndef SYS_io_uring_enter
#define SYS_io_uring_enter 426
#endif
#ifndef SYS_io_uring_register
#define SYS_io_uring_register 427
#endif

#define LL_CREATE_RULESET_VERSION (1U << 0)
#define LL_RULE_PATH_BENEATH 1

#define LL_FS_EXECUTE     (1ULL << 0)
#define LL_FS_WRITE_FILE  (1ULL << 1)
#define LL_FS_READ_FILE   (1ULL << 2)
#define LL_FS_READ_DIR    (1ULL << 3)
#define LL_FS_REMOVE_DIR  (1ULL << 4)
#define LL_FS_REMOVE_FILE (1ULL << 5)
#define LL_FS_MAKE_CHAR   (1ULL << 6)
#define LL_FS_MAKE_DIR    (1ULL << 7)
#define LL_FS_MAKE_REG    (1ULL << 8)
#define LL_FS_MAKE_SOCK   (1ULL << 9)
#define LL_FS_MAKE_FIFO   (1ULL << 10)
#define LL_FS_MAKE_BLOCK  (1ULL << 11)
#define LL_FS_MAKE_SYM    (1ULL << 12)
#define LL_FS_REFER       (1ULL << 13)  /* ABI 2 */
#define LL_FS_TRUNCATE    (1ULL << 14)  /* ABI 3 */
#define LL_FS_IOCTL_DEV   (1ULL << 15)  /* ABI 5 */

/* The first ABI with LL_FS_TRUNCATE: the oldest kernel the Effect box runs
 * on, since without it truncate(2) passes a ruleset that refuses writes. */
#define LL_ABI_TRUNCATE 3

/* What a read-only grant allows under its path. */
#define LL_FS_READ_ONLY (LL_FS_EXECUTE | LL_FS_READ_FILE | LL_FS_READ_DIR)

struct ll_ruleset_attr_v1 {
  uint64_t handled_access_fs;
};

struct ll_path_beneath_attr {
  uint64_t allowed_access;
  int32_t parent_fd;
} __attribute__((packed));

/* seccomp: classic BPF over struct seccomp_data { int nr; __u32 arch; ... } */
struct shim_sock_filter {
  uint16_t code;
  uint8_t jt;
  uint8_t jf;
  uint32_t k;
};
struct shim_sock_fprog {
  unsigned short len;
  struct shim_sock_filter *filter;
};
#define BPF_LD_W_ABS 0x20
#define BPF_JMP_JEQ_K 0x15
#define BPF_JMP_JGE_K 0x35
#define BPF_RET_K 0x06
#define SHIM_X32_SYSCALL_BIT 0x40000000U
#define SECCOMP_RET_KILL_PROCESS 0x80000000U
#define SECCOMP_RET_ERRNO 0x00050000U
#define SECCOMP_RET_ALLOW 0x7fff0000U
#ifndef PR_SET_SECCOMP
#define PR_SET_SECCOMP 22
#endif
#ifndef PR_GET_SECCOMP
#define PR_GET_SECCOMP 21
#endif
#ifndef SECCOMP_MODE_FILTER
#define SECCOMP_MODE_FILTER 2
#endif
#ifndef SYS_seccomp
#if defined(__aarch64__)
#define SYS_seccomp 277
#elif defined(__x86_64__)
#define SYS_seccomp 317
#else
#error "observe_stub: no SYS_seccomp for this architecture"
#endif
#endif
#define SECCOMP_SET_MODE_FILTER 1U
#define SECCOMP_FILTER_FLAG_NEW_LISTENER (1U << 3)
#define SECCOMP_RET_USER_NOTIF 0x7fc00000U
#define SECCOMP_USER_NOTIF_FLAG_CONTINUE (1UL << 0)

/* seccomp user-notif ABI, mirrored from include/uapi/linux/seccomp.h:
   native-endian structs at natural alignment (notif 80 bytes, notif_resp 24
   on both supported architectures). */
struct shim_seccomp_data {
  int32_t nr;
  uint32_t arch;
  uint64_t instruction_pointer;
  uint64_t args[6];
};
struct shim_seccomp_notif {
  uint64_t id;
  uint32_t pid;
  uint32_t flags;
  struct shim_seccomp_data data;
};
struct shim_seccomp_notif_resp {
  uint64_t id;
  int64_t val;
  int32_t error;
  uint32_t flags;
};

/* _IOWR from <asm-generic/ioctl.h>, spelled out because the static musl
   build has no linux-headers: dir<<30 | size<<16 | type<<8 | nr. */
#define SHIM_IOC_DIRSHIFT 30
#define SHIM_IOC_SIZESHIFT 16
#define SHIM_IOC_TYPESHIFT 8
#define SHIM_IOC_NRSHIFT 0
#define SHIM_IOC_READ 2U
#define SHIM_IOC_WRITE 1U
#define SHIM_IOWR(type, nr, size)                                          \
  ((((uint32_t) SHIM_IOC_READ | SHIM_IOC_WRITE) << SHIM_IOC_DIRSHIFT)       \
   | ((uint32_t) (size) << SHIM_IOC_SIZESHIFT)                             \
   | ((uint32_t) (type) << SHIM_IOC_TYPESHIFT)                             \
   | ((uint32_t) (nr) << SHIM_IOC_NRSHIFT))
#define SECCOMP_IOCTL_NOTIF_RECV SHIM_IOWR('!', 0, sizeof(struct shim_seccomp_notif))
#define SECCOMP_IOCTL_NOTIF_SEND SHIM_IOWR('!', 1, sizeof(struct shim_seccomp_notif_resp))
#if defined(__aarch64__)
#define SHIM_AUDIT_ARCH 0xC00000B7U
#elif defined(__x86_64__)
#define SHIM_AUDIT_ARCH 0xC000003EU
#else
#error "observe_stub: no AUDIT_ARCH for this architecture"
#endif

static long landlock_abi(void)
{
  return syscall(SYS_landlock_create_ruleset, NULL, 0, LL_CREATE_RULESET_VERSION);
}

static uint64_t handled_fs_for_abi(long abi)
{
  uint64_t handled =
    LL_FS_EXECUTE | LL_FS_WRITE_FILE | LL_FS_READ_FILE | LL_FS_READ_DIR
    | LL_FS_REMOVE_DIR | LL_FS_REMOVE_FILE | LL_FS_MAKE_CHAR | LL_FS_MAKE_DIR
    | LL_FS_MAKE_REG | LL_FS_MAKE_SOCK | LL_FS_MAKE_FIFO | LL_FS_MAKE_BLOCK
    | LL_FS_MAKE_SYM;
  if (abi >= 2) handled |= LL_FS_REFER;
  if (abi >= 3) handled |= LL_FS_TRUNCATE;
  if (abi >= 5) handled |= LL_FS_IOCTL_DEV;
  return handled;
}

static int add_path_rule(int ruleset_fd, const char *path, uint64_t allowed)
{
  struct ll_path_beneath_attr attr;
  int parent_fd = open(path, O_PATH | O_CLOEXEC);
  int rc;
  if (parent_fd < 0) return -1;
  attr.allowed_access = allowed;
  attr.parent_fd = parent_fd;
  rc = (int) syscall(SYS_landlock_add_rule, ruleset_fd, LL_RULE_PATH_BENEATH, &attr, 0);
  close(parent_fd);
  return rc;
}

static int add_discard_device_rule(int ruleset_fd)
{
  struct stat status;
  struct ll_path_beneath_attr attr;
  int device_fd = open("/dev/null", O_PATH | O_NOFOLLOW | O_CLOEXEC);
  int rc, saved;
  if (device_fd < 0) return -1;
  if (fstat(device_fd, &status) != 0) goto fail;
  /* Linux's device registry defines /dev/null as character major 1, minor 3:
   * Documentation/admin-guide/devices.txt. O_PATH|O_NOFOLLOW plus fstat
   * rejects symlinks, regular-file replacements and other character devices.
   * Bind the rule to this same fd, never a second path lookup. */
  if (!S_ISCHR(status.st_mode) || status.st_rdev != makedev(1, 3)) {
    errno = ENODEV;
    goto fail;
  }
  attr.allowed_access = LL_FS_READ_FILE | LL_FS_WRITE_FILE;
  attr.parent_fd = device_fd;
  rc = (int) syscall(SYS_landlock_add_rule, ruleset_fd, LL_RULE_PATH_BENEATH, &attr, 0);
  saved = errno;
  close(device_fd);
  errno = saved;
  return rc;
fail:
  saved = errno;
  close(device_fd);
  errno = saved;
  return -1;
}

static int deny_filesystem_writes(const char *scratch)
{
  long abi = landlock_abi();
  struct ll_ruleset_attr_v1 attr;
  int ruleset_fd;
  uint64_t handled;
  if (abi < 1) { errno = EOPNOTSUPP; return -1; }
  handled = handled_fs_for_abi(abi);
  attr.handled_access_fs = handled;
  ruleset_fd = (int) syscall(SYS_landlock_create_ruleset, &attr, sizeof attr, 0);
  if (ruleset_fd < 0) return -1;
  if (add_path_rule(ruleset_fd, "/", LL_FS_EXECUTE | LL_FS_READ_FILE | LL_FS_READ_DIR) != 0)
    goto fail;
  if (scratch[0] != '\0' && add_path_rule(ruleset_fd, scratch, handled) != 0)
    goto fail;
  if (add_discard_device_rule(ruleset_fd) != 0)
    goto fail;
  if (syscall(SYS_landlock_restrict_self, ruleset_fd, 0) != 0)
    goto fail;
  close(ruleset_fd);
  return 0;
fail:
  { int saved = errno; close(ruleset_fd); errno = saved; }
  return -1;
}

/* io_uring creates sockets with IORING_OP_SOCKET, which never reaches the
   socket(2) check below, so a box that refuses sockets refuses io_uring as
   well. Each jump below lands on the refusal at the end. */
static int deny_sockets(void)
{
  struct shim_sock_filter filter[] = {
    /* arch check first: a foreign ABI's syscall numbers mean nothing here */
    { BPF_LD_W_ABS, 0, 0, 4 },  /* seccomp_data.arch; nr is at 0 */
    { BPF_JMP_JEQ_K, 1, 0, SHIM_AUDIT_ARCH },
    { BPF_RET_K, 0, 0, SECCOMP_RET_KILL_PROCESS },
    { BPF_LD_W_ABS, 0, 0, 0 },
#if defined(__x86_64__)
    /* Reject x32 ABI syscalls: they share AUDIT_ARCH_X86_64 with __X32_SYSCALL_BIT set. */
    { BPF_JMP_JGE_K, 0, 1, SHIM_X32_SYSCALL_BIT },
    { BPF_RET_K, 0, 0, SECCOMP_RET_KILL_PROCESS },
#endif
    { BPF_JMP_JEQ_K, 4, 0, (uint32_t) SYS_socket },
    { BPF_JMP_JEQ_K, 3, 0, (uint32_t) SYS_io_uring_setup },
    { BPF_JMP_JEQ_K, 2, 0, (uint32_t) SYS_io_uring_enter },
    { BPF_JMP_JEQ_K, 1, 0, (uint32_t) SYS_io_uring_register },
    { BPF_RET_K, 0, 0, SECCOMP_RET_ALLOW },
    { BPF_RET_K, 0, 0, SECCOMP_RET_ERRNO | (EPERM & 0xffff) },
  };
  struct shim_sock_fprog prog = { sizeof filter / sizeof filter[0], filter };
  return (int) prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &prog, 0, 0);
}

/* Runs only in the throwaway child forked by user_notif_supported below.
   An allow-all filter: the probe cares whether the kernel accepts the
   NEW_LISTENER flag at all, not about filtering anything, and the child
   never runs a payload past this point. Exits 0 when the kernel handed
   back a listener fd, 1 otherwise (old kernel, or a seccomp policy that
   refuses the syscall outright).  no_new_privs is set first: without it
   SECCOMP_SET_MODE_FILTER reads EACCES on an unprivileged kernel that
   would otherwise accept the listener. */
static int probe_user_notif_child(void)
{
  struct shim_sock_filter filter[] = {
    { BPF_RET_K, 0, 0, SECCOMP_RET_ALLOW },
  };
  struct shim_sock_fprog prog = { sizeof filter / sizeof filter[0], filter };
  long fd;
  /* SECCOMP_SET_MODE_FILTER is allowed with CAP_SYS_ADMIN *or* the
     no_new_privs bit; the unprivileged case is the one that matters, and
     without this the probe reads EACCES on a kernel that would accept the
     listener. */
  if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) return 1;
  fd = syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER,
               (unsigned long) SECCOMP_FILTER_FLAG_NEW_LISTENER, &prog);
  if (fd < 0) return 1;
  close((int) fd);
  return 0;
}

static int user_notif_supported(void)
{
  pid_t pid = fork();
  if (pid < 0) return 0;
  if (pid == 0) _exit(probe_user_notif_child());
  {
    int status;
    pid_t waited;
    do { waited = waitpid(pid, &status, 0); }
    while (waited < 0 && errno == EINTR);
    if (waited != pid) return 0;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
  }
}

/* SCM_RIGHTS send usable from the forked exec child, where no OCaml
   runtime call is safe between fork and execvpe. Mirrors the OCaml-side
   primitive in fdpass_stub.c (shim_fdpass), which stays the parent-side
   receive path; the ten duplicated lines buy a child that only ever runs
   raw syscalls (task-1571). */
static int send_fd_raw(int sock, int fd)
{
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
  do { sent = sendmsg(sock, &msg, 0); } while (sent < 0 && errno == EINTR);
  return sent < 0 ? -1 : 0;
}
#endif /* __linux__ */

CAMLprim value ocaml_shim_observe_support(value vunit)
{
  CAMLparam1(vunit);
#ifdef __linux__
  {
    long abi = landlock_abi();
    if (abi < 1) CAMLreturn(Val_int(0));
    if (prctl(PR_GET_SECCOMP, 0, 0, 0, 0) < 0) CAMLreturn(Val_int(0));
    CAMLreturn(Val_int((int) abi));
  }
#else
  CAMLreturn(Val_int(0));
#endif
}

CAMLprim value ocaml_shim_user_notif_supported(value vunit)
{
  CAMLparam1(vunit);
#ifdef __linux__
  CAMLreturn(Val_bool(user_notif_supported()));
#else
  CAMLreturn(Val_bool(0));
#endif
}

/* --- task-1571: the observation filter and the supervisor drain --------- */

/* The observe variant of deny_sockets: socket(2) and the three io_uring
   calls are answered by the supervisor (SECCOMP_RET_USER_NOTIF) instead of
   the filter itself, so the supervisor can record the attempt and then
   answer EPERM.  The
   child calls this through install_user_notif below, which hands the
   listener fd back across [sock] before execvpe.  Linux only, like every
   helper above: the filter constants and prctl/syscall are Linux headers,
   and the macOS release build compiles this file. */
#ifdef __linux__
static int install_observe_sockets(int sock)
{
  struct shim_sock_filter filter[] = {
    { BPF_LD_W_ABS, 0, 0, 4 },
    { BPF_JMP_JEQ_K, 1, 0, SHIM_AUDIT_ARCH },
    { BPF_RET_K, 0, 0, SECCOMP_RET_KILL_PROCESS },
    { BPF_LD_W_ABS, 0, 0, 0 },
#if defined(__x86_64__)
    /* Reject x32 ABI syscalls: they share AUDIT_ARCH_X86_64 with __X32_SYSCALL_BIT set. */
    { BPF_JMP_JGE_K, 0, 1, SHIM_X32_SYSCALL_BIT },
    { BPF_RET_K, 0, 0, SECCOMP_RET_KILL_PROCESS },
#endif
    { BPF_JMP_JEQ_K, 4, 0, (uint32_t) SYS_socket },
    { BPF_JMP_JEQ_K, 3, 0, (uint32_t) SYS_io_uring_setup },
    { BPF_JMP_JEQ_K, 2, 0, (uint32_t) SYS_io_uring_enter },
    { BPF_JMP_JEQ_K, 1, 0, (uint32_t) SYS_io_uring_register },
    { BPF_RET_K, 0, 0, SECCOMP_RET_ALLOW },
    { BPF_RET_K, 0, 0, SECCOMP_RET_USER_NOTIF },
  };
  struct shim_sock_fprog prog = { sizeof filter / sizeof filter[0], filter };
  long fd;
  int rc;

  if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) return -1;
  fd = syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER,
               (unsigned long) SECCOMP_FILTER_FLAG_NEW_LISTENER, &prog);
  if (fd < 0) return -1;
  rc = send_fd_raw(sock, (int) fd);
  {
    int saved = errno;
    close((int) fd);
    errno = saved;
  }
  return rc;
}
#endif /* __linux__ */

/* Child-side entry: install the observe filter and hand the listener fd to
   the shim over [sock].  Returns true when the filter applied and the fd
   was sent.  Runs in the forked exec child, so it touches no OCaml runtime
   state beyond the argument. */
CAMLprim value ocaml_shim_observe_install(value vsock)
{
  CAMLparam1(vsock);
#ifdef __linux__
  CAMLreturn(Val_bool(install_observe_sockets(Int_val(vsock)) == 0));
#else
  CAMLreturn(Val_bool(0));
#endif
}

/* HIGH-RISK-UNREVIEWED: restrict_self's answer, which tells the parent
   whether the sandbox applied. OCaml reads it as Exec_shim.box_outcome, whose
   constant constructors are the integers 0, 1, 2, 3 in declaration order,
   so this enum and that type list the same four answers in the same order.
   Change both together. */
enum shim_box_outcome {
  SHIM_BOX_APPLIED = 0,
  SHIM_BOX_REFUSED_NO_NEW_PRIVS = 1,
  SHIM_BOX_REFUSED_WRITE = 2,
  SHIM_BOX_REFUSED_SOCKET = 3,
};

/* Applies the box and names the step that refused it, so the refusal
   travels typed instead of being guessed back out of stderr. The steps run
   in the order below and the first refusal ends the call: nothing after it
   applies. */
CAMLprim value ocaml_shim_restrict_self(value vscratch, value vdeny_fs,
                                        value vdeny_net)
{
  CAMLparam3(vscratch, vdeny_fs, vdeny_net);
#ifdef __linux__
  if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0)
    CAMLreturn(Val_int(SHIM_BOX_REFUSED_NO_NEW_PRIVS));
  if (Bool_val(vdeny_fs) && deny_filesystem_writes(String_val(vscratch)) != 0)
    CAMLreturn(Val_int(SHIM_BOX_REFUSED_WRITE));
  if (Bool_val(vdeny_net) && deny_sockets() != 0)
    CAMLreturn(Val_int(SHIM_BOX_REFUSED_SOCKET));
  CAMLreturn(Val_int(SHIM_BOX_APPLIED));
#else
  (void) vscratch; (void) vdeny_fs; (void) vdeny_net;
  unix_error(ENOSYS, "restrict_self", Nothing);
  CAMLreturn(Val_unit);
#endif
}

/* One readiness-backed receive, then EPERM for that exact notification id.
   The supervisor is this listener's sole receiver. NOTIF_RECV ignores
   O_NONBLOCK: never call it speculatively to find an empty queue.

   Linux kernel/seccomp.c increments notif->requests before publishing INIT;
   withdrawing that notification removes it from the list without consuming
   this receive token. recv_wait_event consumes the token, and notify_recv
   returns ENOENT if the target withdrew before it acquired notify_lock.
   Thus readiness plus sole-reader ownership permits ONE receive, not a loop.
   Source: kernel seccomp.c, seccomp_do_user_notification, recv_wait_event,
   seccomp_notify_recv and seccomp_notify_poll (blob
   3eecba5ccdef3d1f6f353ff77c2e51e2f3c99fae).

   -2 means no ready notification, interruption, or a withdrawn id: return
   to multiplexing and keep the listener. -1 is an unusable listener/reply
   failure. A successful return records only an actual EPERM reply. SEND
   validates the received id itself; no target memory is read, so a separate
   ID_VALID check would not remove the withdrawal race or grant authority. */
CAMLprim value ocaml_shim_user_notif_drain_one(value vlistener)
{
  CAMLparam1(vlistener);
#ifdef __linux__
  int fd = Int_val(vlistener);
  struct pollfd ready = { .fd = fd, .events = POLLIN, .revents = 0 };
  struct shim_seccomp_notif req;
  struct shim_seccomp_notif_resp resp;
  int polled = poll(&ready, 1, 0);
  if (polled < 0)
    CAMLreturn(Val_int(errno == EINTR ? -2 : -1));
  if (polled == 0) CAMLreturn(Val_int(-2));
  if (!(ready.revents & POLLIN))
    CAMLreturn(Val_int((ready.revents & (POLLHUP | POLLERR | POLLNVAL)) ? -1 : -2));
  memset(&req, 0, sizeof(req));
  if (ioctl(fd, SECCOMP_IOCTL_NOTIF_RECV, &req) != 0)
  {
    int e = errno;
    CAMLreturn(Val_int((e == EAGAIN || e == EWOULDBLOCK || e == EINTR || e == ENOENT) ? -2 : -1));
  }
  memset(&resp, 0, sizeof(resp));
  resp.id = req.id;
  resp.error = -EPERM;
  resp.flags = 0;
  int sent;
  do { sent = ioctl(fd, SECCOMP_IOCTL_NOTIF_SEND, &resp); }
  while (sent != 0 && errno == EINTR);
  if (sent != 0)
    CAMLreturn(Val_int(errno == ENOENT ? -2 : -1));
  CAMLreturn(Val_int((int) req.data.nr));
#else
  CAMLreturn(Val_int(-1));
#endif
}

/* --- Effect box (RFC effect-mode-stays-inside-the-keeper-root) ------------ */

#ifdef __linux__
/* One LANDLOCK_RULE_PATH_BENEATH rule. [failed] names the call that failed,
   so the OCaml side reports it rather than guessing it back from errno. The
   descriptor is closed with errno preserved: the rule keeps its own
   reference.

   [nofollow] is for a root the endpoint's config names or the request
   names: a link standing at that path is refused, and the entry must be a
   directory. A payload that can write the link's directory could otherwise
   point a granted root at another Keeper's root, and the rule would follow
   it there. The system roots follow links, as a merged-/usr host needs. */
static int grant_path(int ruleset_fd, const char *path, uint64_t allowed,
                      int nofollow, const char **failed)
{
  struct ll_path_beneath_attr attr;
  struct stat status;
  int parent_fd = open(path, O_PATH | O_CLOEXEC | (nofollow ? O_NOFOLLOW : 0));
  int rc, saved;
  if (parent_fd < 0) { *failed = "open"; return -1; }
  if (nofollow) {
    if (fstat(parent_fd, &status) != 0) { *failed = "fstat"; goto fail; }
    if (!S_ISDIR(status.st_mode)) { errno = ENOTDIR; *failed = "kind"; goto fail; }
  }
  attr.allowed_access = allowed;
  attr.parent_fd = parent_fd;
  rc = (int) syscall(SYS_landlock_add_rule, ruleset_fd, LL_RULE_PATH_BENEATH, &attr, 0);
  saved = errno;
  close(parent_fd);
  errno = saved;
  if (rc != 0) { *failed = "landlock_add_rule"; return -1; }
  return 0;
fail:
  saved = errno;
  close(parent_fd);
  errno = saved;
  return -1;
}

/* The same rule bound to one character device, identified by major:minor the
   way /dev/null is above: what stands at [path] must be that device and not a
   symlink or a file put there in its place. */
static int grant_char_device(int ruleset_fd, const char *path, uint64_t allowed,
                             dev_t device, const char **failed)
{
  struct stat status;
  struct ll_path_beneath_attr attr;
  int device_fd = open(path, O_PATH | O_NOFOLLOW | O_CLOEXEC);
  int rc, saved;
  if (device_fd < 0) { *failed = "open"; return -1; }
  if (fstat(device_fd, &status) != 0) { *failed = "fstat"; goto fail; }
  if (!S_ISCHR(status.st_mode) || status.st_rdev != device) {
    errno = ENODEV;
    *failed = "device";
    goto fail;
  }
  attr.allowed_access = allowed;
  attr.parent_fd = device_fd;
  rc = (int) syscall(SYS_landlock_add_rule, ruleset_fd, LL_RULE_PATH_BENEATH, &attr, 0);
  saved = errno;
  close(device_fd);
  errno = saved;
  if (rc != 0) { *failed = "landlock_add_rule"; return -1; }
  return 0;
fail:
  saved = errno;
  close(device_fd);
  errno = saved;
  return -1;
}
#endif /* __linux__ */

CAMLprim value ocaml_shim_effect_support(value vunit)
{
  CAMLparam1(vunit);
#ifdef __linux__
  {
    long abi = landlock_abi();
    CAMLreturn(Val_int(abi < 1 ? 0 : (int) abi));
  }
#else
  CAMLreturn(Val_int(0));
#endif
}

CAMLprim value ocaml_shim_effect_ruleset(value vunit)
{
  CAMLparam1(vunit);
#ifdef __linux__
  {
    long abi = landlock_abi();
    struct ll_ruleset_attr_v1 attr;
    int ruleset_fd;
    if (abi < LL_ABI_TRUNCATE) unix_error(EOPNOTSUPP, "landlock_create_ruleset", Nothing);
    attr.handled_access_fs = handled_fs_for_abi(abi);
    ruleset_fd = (int) syscall(SYS_landlock_create_ruleset, &attr, sizeof attr, 0);
    if (ruleset_fd < 0) uerror("landlock_create_ruleset", Nothing);
    /* The child needs the descriptor only until execvpe: a payload must not
       inherit a handle on its own box. */
    caml_enter_blocking_section();
    int cloexec_rc = fcntl(ruleset_fd, F_SETFD, FD_CLOEXEC);
    int cloexec_saved = errno;
    caml_leave_blocking_section();
    if (cloexec_rc != 0) {
      close(ruleset_fd);
      errno = cloexec_saved;
      uerror("fcntl", Nothing);
    }
    CAMLreturn(Val_int(ruleset_fd));
  }
#else
  unix_error(ENOSYS, "landlock_create_ruleset", Nothing);
  CAMLreturn(Val_unit);
#endif
}

CAMLprim value ocaml_shim_effect_grant(value vfd, value vpath, value vwritable,
                                        value vnofollow)
{
  CAMLparam4(vfd, vpath, vwritable, vnofollow);
#ifdef __linux__
  {
    long abi = landlock_abi();
    uint64_t allowed = Bool_val(vwritable) ? handled_fs_for_abi(abi) : LL_FS_READ_ONLY;
    const char *failed = "landlock_add_rule";
    if (grant_path(Int_val(vfd), String_val(vpath), allowed, Bool_val(vnofollow), &failed) != 0)
      uerror(failed, Nothing);
  }
#else
  (void) vfd; (void) vpath; (void) vwritable; (void) vnofollow;
  unix_error(ENOSYS, "landlock_add_rule", Nothing);
#endif
  CAMLreturn(Val_unit);
}

CAMLprim value ocaml_shim_effect_grant_device(value vfd, value vpath, value vwritable,
                                              value vmajor, value vminor)
{
  CAMLparam5(vfd, vpath, vwritable, vmajor, vminor);
#ifdef __linux__
  {
    uint64_t allowed =
      LL_FS_READ_FILE | (Bool_val(vwritable) ? LL_FS_WRITE_FILE : 0);
    const char *failed = "landlock_add_rule";
    dev_t device = makedev((unsigned int) Int_val(vmajor), (unsigned int) Int_val(vminor));
    if (grant_char_device(Int_val(vfd), String_val(vpath), allowed, device, &failed) != 0)
      uerror(failed, Nothing);
  }
#else
  (void) vfd; (void) vpath; (void) vwritable; (void) vmajor; (void) vminor;
  unix_error(ENOSYS, "landlock_add_rule", Nothing);
#endif
  CAMLreturn(Val_unit);
}

CAMLprim value ocaml_shim_restrict_self_fd(value vfd)
{
  CAMLparam1(vfd);
#ifdef __linux__
  if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) uerror("prctl", Nothing);
  if (syscall(SYS_landlock_restrict_self, Int_val(vfd), 0) != 0)
    uerror("landlock_restrict_self", Nothing);
#else
  (void) vfd;
  unix_error(ENOSYS, "landlock_restrict_self", Nothing);
#endif
  CAMLreturn(Val_unit);
}
