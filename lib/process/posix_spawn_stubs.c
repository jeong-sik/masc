/* posix_spawn(2) for masc's process manager.

   eio_posix spawns children with fork(): the parent runs every atfork
   handler, and on macOS libmalloc's handler locks each malloc zone
   (_malloc_fork_parent -> _xzm_foreach_lock). In a process with a 1-2 GB
   heap that lock held the main domain for about 141 ms per spawn
   (2026-09-05 stack samples, RFC main-domain-scheduler-latency §8.8).
   posix_spawn is a system call on macOS and a clone-based path in glibc;
   neither runs atfork handlers.

   The stub takes everything as plain C data before releasing the runtime
   lock, so no OCaml value is touched while other domains run. */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/wait.h>
#if defined(__linux__)
#include <sys/syscall.h>
#endif
#if defined(__APPLE__)
#include <libproc.h>
#include <sys/event.h>
#include <sys/sysctl.h>
#include <sys/proc.h>
#endif

#include <caml/alloc.h>
#include <caml/fail.h>
#include <caml/memory.h>
#include <caml/mlvalues.h>
#include <caml/signals.h>
#include <caml/unixsupport.h>

/* posix_spawn_file_actions_addclosefrom_np landed in glibc 2.34. It is the
   only descriptor-closing mechanism on the platforms that lack
   POSIX_SPAWN_CLOEXEC_DEFAULT and that this stub is built for: CI and the
   deployed server are glibc Linux, development is macOS. The musl target in
   this repo is the exec shim, which links exec_ssh_protocol and unix and
   never compiles this file. */
#if defined(__GLIBC__) \
  && (__GLIBC__ > 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ >= 34))
#define MASC_HAVE_ADDCLOSEFROM 1
#else
#define MASC_HAVE_ADDCLOSEFROM 0
#endif

extern char **environ;

/* posix_spawn_file_actions_addchdir_np is the portable spelling: glibc >= 2.29
   and macOS >= 10.15 both have it; macOS 14 marks it deprecated in favour of
   the POSIX name, which glibc lacks. */
#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
#endif

static int strings_are_c_safe(value v_array)
{
  mlsize_t n = Wosize_val(v_array);
  for (mlsize_t i = 0; i < n; i++)
    if (!caml_string_is_c_safe(Field(v_array, i))) return 0;
  return 1;
}

/* masc_posix_spawn executable argv env (cwd_opt, own_group) fds
   fds: (child_fd, parent_fd) list. Equal fds are inherited in place;
   others are dup2'd. Every other descriptor is closed in the child.
   The mappings are simultaneous: each child descriptor gets what its
   parent descriptor named when the call was made, in whatever order the
   list gives them (see promote_sources).

   exec closes only what is marked close-on-exec, so neither fork+exec nor
   posix_spawn closes a stray descriptor on its own -- measured 2026-09-07,
   eio_posix's own fork-based manager hands its child a raw Unix.pipe () and
   this one does not. What makes the difference is asked for explicitly, one
   mechanism per platform:

     macOS  POSIX_SPAWN_CLOEXEC_DEFAULT -- the kernel closes everything not
            named by an addinherit_np.
     glibc  posix_spawn_file_actions_addclosefrom_np (2.34+) plus an
            explicit close of anything below it that is not a dup2 target.

   The glibc line used to read "masc opens its descriptors close-on-exec",
   which made the guarantee a whole-process invariant that nothing enforces
   and any new Unix.pipe () silently breaks -- OCaml's ?cloexec defaults to
   false, and lib/exec_shim and bin/main_eio each open pipes that way.

   Measured 2026-09-07 on glibc 2.39: with a second child spawned while an
   unrelated pipe was open, that child inherited the pipe's write end, and
   the pipe's reader never saw EOF after its own child exited. With
   addclosefrom_np the EOF arrived. That is the shape the nightly lane hangs
   in -- four suites past the 90-minute deadline, each holding a defunct
   child (run 34049510985, issue #33782).

   macOS never showed it because its mechanism is enforced by the kernel,
   which is also why development does not see what CI does. This is not a
   parity fix: it makes the glibc branch as strict as the macOS one, and
   both stricter than the eio manager they otherwise match.

   Returns the child's pid or raises Unix.Unix_error with the errno
   posix_spawn reported, or EINVAL for a string that holds a NUL. */
/* posix_spawn applies its file actions one at a time in the child, so an
   action that writes child descriptor N destroys whatever a later action
   meant to read from N. A parent descriptor numbered inside the target range
   is such a source: a process whose fd 0 was closed gets 0 for the next file
   it opens, and with [0 <- null; 1 <- that file] the child's stdout became
   /dev/null and it still exited 0 (#47475). A swap [1 <- 2; 2 <- 1] sent
   both streams to one file the same way.

   Every source at or below the highest target is copied above the highest
   target first, so no action's target can be another action's source and the
   order of the list stops mattering. F_DUPFD_CLOEXEC picks the number and
   sets the flag in one step and never takes a number at or below the
   minimum, so a concurrent spawn cannot see a temporary standard descriptor
   and a concurrent exec cannot inherit the copy. The child loses the copies
   too: they are close-on-exec, and they sit above every target, where
   POSIX_SPAWN_CLOEXEC_DEFAULT or addclosefrom_np closes them.

   An identity mapping is left alone: it is no dup2 source, and the only
   action that could overwrite it is a second mapping to the same child
   descriptor, which no caller writes.

   copies[j] starts at -1 and becomes the copy made for mapping j. The
   caller closes them once the spawn has returned. Returns 0 or the errno of the failed copy. */
static int promote_sources(int fd_count, const int *child_fds, int *parent_fds,
                           int *copies)
{
  int highest_target = -1;
  for (int j = 0; j < fd_count; j++) {
    if (child_fds[j] > highest_target) highest_target = child_fds[j];
  }
  for (int j = 0; j < fd_count; j++) {
    if (parent_fds[j] == child_fds[j] || parent_fds[j] > highest_target) continue;
    copies[j] = fcntl(parent_fds[j], F_DUPFD_CLOEXEC, highest_target + 1);
    if (copies[j] < 0) return errno;
    parent_fds[j] = copies[j];
  }
  return 0;
}

enum child_group { CALLERS_GROUP, OWN_GROUP, OWN_SESSION };

static value spawn_process(value v_executable, value v_argv, value v_env,
                           value v_cwd, value v_fds, enum child_group group,
                           int search_path)
{
  CAMLparam5(v_executable, v_argv, v_env, v_cwd, v_fds);
  const char *call = search_path ? "posix_spawnp" : "posix_spawn";
  /* Native Eio spawning supplies a path; synchronous PATH spawning supplies
     an already-open directory. Opening separately keeps cwd failures distinct
     from exec failures and fixes the directory identity before child setup. */
  int cwd_is_path = !search_path && Is_some(v_cwd);
  /* Every command a Keeper runs on this host crosses
     here. An OCaml string is length-delimited; the C strings posix_spawn
     reads end at the first NUL, so "a\0b" would run "a" or hand the child
     "a". Every string is checked before the first copy, so a refused
     request leaks no copy. The answers are the ones Unix.create_process
     gives. A path that holds a NUL names no file: caml_unix_check_path
     answers ENOENT for the executable and the cwd. An argument or
     environment entry that holds a NUL answers
     Unix_error (EINVAL, call, executable); naming the executable rather
     than the string keeps an environment value out of the message. */
  caml_unix_check_path(v_executable, call);
  if (cwd_is_path) caml_unix_check_path(Some_val(v_cwd), call);
  if (!strings_are_c_safe(v_argv) || !strings_are_c_safe(v_env))
    caml_unix_error(EINVAL, call, v_executable);
  char *executable = caml_stat_strdup(String_val(v_executable));
  /* caml_unix_cstringvect checks every element again. That check fails only
     if another domain replaces an element of the same array between the two
     reads; the copies made before it would then leak. */
  char **argv = caml_unix_cstringvect(v_argv, call);
  char **env = caml_unix_cstringvect(v_env, call);
  char *cwd = cwd_is_path ? caml_stat_strdup(String_val(Some_val(v_cwd))) : NULL;
  int cwd_fd = search_path && Is_some(v_cwd) ? Int_val(Some_val(v_cwd)) : -1;

  int fd_count = 0;
  for (value l = v_fds; l != Val_emptylist; l = Field(l, 1)) fd_count++;
  int *child_fds = caml_stat_alloc((fd_count + 1) * sizeof(int));
  int *parent_fds = caml_stat_alloc((fd_count + 1) * sizeof(int));
  int i = 0;
  for (value l = v_fds; l != Val_emptylist; l = Field(l, 1), i++) {
    value pair = Field(l, 0);
    child_fds[i] = Int_val(Field(pair, 0));
    parent_fds[i] = Int_val(Field(pair, 1));
  }
  int *copies = caml_stat_alloc((fd_count + 1) * sizeof(int));
  for (int j = 0; j < fd_count; j++) copies[j] = -1;

  posix_spawn_file_actions_t actions;
  posix_spawnattr_t attr;
  /* Destroying an uninitialised handle is undefined, so destroy is gated on
     the init that created it. */
  int actions_ready = 0, attr_ready = 0;
  int rc = posix_spawn_file_actions_init(&actions);
  if (rc == 0) actions_ready = 1;
  if (rc == 0) {
    rc = posix_spawnattr_init(&attr);
    if (rc == 0) attr_ready = 1;
  }
  /* A failed copy is reported like every other failure of this call, under
     the spawn's name with its errno (EMFILE when the table is full). */
  if (rc == 0) rc = promote_sources(fd_count, child_fds, parent_fds, copies);
  if (rc == 0) {
    short flags = POSIX_SPAWN_SETSIGMASK;
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
    flags |= POSIX_SPAWN_CLOEXEC_DEFAULT;
#endif
    sigset_t empty;
    sigemptyset(&empty);
    rc = posix_spawnattr_setsigmask(&attr, &empty);
    if (rc == 0 && group == OWN_GROUP) {
      flags |= POSIX_SPAWN_SETPGROUP;
      rc = posix_spawnattr_setpgroup(&attr, 0);
    }
    /* Never with SETPGROUP: setsid(2) already makes the child the leader of
       its own group, and glibc calls setpgid(2) after it, which a session
       leader is refused. */
    if (group == OWN_SESSION) flags |= POSIX_SPAWN_SETSID;
    if (rc == 0) rc = posix_spawnattr_setflags(&attr, flags);
  }
  if (rc == 0 && cwd != NULL) rc = posix_spawn_file_actions_addchdir_np(&actions, cwd);
  if (rc == 0 && cwd_fd >= 0) rc = posix_spawn_file_actions_addfchdir_np(&actions, cwd_fd);
  for (int j = 0; rc == 0 && j < fd_count; j++) {
    if (child_fds[j] == STDIN_FILENO && isatty(parent_fds[j])) {
      /* No child of this stub reads a terminal it is handed as stdin: it
         reads /dev/null. A pipe or file passed as stdin is not a terminal
         and is kept.
         - A child in its own process group is a background job of that
           terminal, and its first read stops it with SIGTTIN. `masc setup`
           run in a terminal lost every Claude Code verification this way;
           the group owner SIGKILLed the stopped leader before it wrote its
           report (2026-09-15).
         - A child left in the parent's group takes input typed for the
           terminal's foreground job when the parent is that job. When the
           parent is a background job, the read can stop the parent's whole
           group. A child that opens /dev/tty itself is outside this rule.
         A child that must read the terminal is started with
         Unix.create_process in the foreground group, as the installer's
         prerequisite runner does. */
      rc = posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    } else if (child_fds[j] == parent_fds[j]) {
#ifdef POSIX_SPAWN_CLOEXEC_DEFAULT
      rc = posix_spawn_file_actions_addinherit_np(&actions, child_fds[j]);
#else
      rc = posix_spawn_file_actions_adddup2(&actions, parent_fds[j], child_fds[j]);
#endif
    } else {
      rc = posix_spawn_file_actions_adddup2(&actions, parent_fds[j], child_fds[j]);
    }
  }

#ifndef POSIX_SPAWN_CLOEXEC_DEFAULT
#if MASC_HAVE_ADDCLOSEFROM
  /* After every dup2, never before: a parent descriptor can be the source of
     a dup2 that has not run yet, and closing it early would break it. Once
     they have run the child holds its own copies, so closing the originals
     is both safe and the point.

     addclosefrom_np closes from lowfd up, so lowfd has to clear the highest
     target. Anything below that which is not itself a target is closed one
     by one; glibc does not fail the spawn when such a descriptor was not
     open (measured 2026-09-07), so this needs no test for that. Today every
     caller passes 0/1/2 and the loop finds nothing, but a caller that
     passes a sparse set gets the same guarantee instead of a quiet gap. */
  if (rc == 0) {
    int lowfd = 0;
    for (int j = 0; j < fd_count; j++) {
      if (child_fds[j] >= lowfd) lowfd = child_fds[j] + 1;
    }
    for (int fd = 0; rc == 0 && fd < lowfd; fd++) {
      int is_target = 0;
      for (int j = 0; j < fd_count; j++) {
        if (child_fds[j] == fd) { is_target = 1; break; }
      }
      if (!is_target) rc = posix_spawn_file_actions_addclose(&actions, fd);
    }
    if (rc == 0) rc = posix_spawn_file_actions_addclosefrom_np(&actions, lowfd);
  }
#else
#warning "no posix_spawn descriptor-closing mechanism: children inherit every non-CLOEXEC descriptor"
#endif
#endif

  pid_t pid = 0;
  if (rc == 0) {
    caml_enter_blocking_section();
    rc = search_path
      ? posix_spawnp(&pid, executable, &actions, &attr, argv, env)
      : posix_spawn(&pid, executable, &actions, &attr, argv, env);
    caml_leave_blocking_section();
  }
  if (actions_ready) posix_spawn_file_actions_destroy(&actions);
  if (attr_ready) posix_spawnattr_destroy(&attr);
  caml_unix_cstringvect_free(argv);
  caml_unix_cstringvect_free(env);
  for (int j = 0; j < fd_count; j++) {
    if (copies[j] >= 0) close(copies[j]);
  }
  caml_stat_free(copies);
  caml_stat_free(child_fds);
  caml_stat_free(parent_fds);
  if (cwd != NULL) caml_stat_free(cwd);

  if (rc != 0) {
    caml_stat_free(executable);
    errno = rc;
    uerror(call, v_executable);
  }
  caml_stat_free(executable);
  CAMLreturn(Val_int(pid));
}

static enum child_group group_of(value options)
{
  return Bool_val(Field(options, 1)) ? OWN_GROUP : CALLERS_GROUP;
}

CAMLprim value masc_posix_spawn(value executable, value argv, value env,
                                value options, value fds)
{
  return spawn_process(executable, argv, env, Field(options, 0), fds,
                       group_of(options), 0);
}

/* Unix fallback retains libc's PATH lookup semantics and supplies cwd as a
   directory descriptor, without duplicating setup or process-group creation. */
CAMLprim value masc_posix_spawnp(value executable, value argv, value env,
                                 value options, value fds)
{
  return spawn_process(executable, argv, env, Field(options, 0), fds,
                       group_of(options), 1);
}

/* The child leads a session of its own, so it has no controlling terminal
   (RFC-0470). cwd is a directory descriptor, as for masc_posix_spawnp. */
CAMLprim value masc_posix_spawnp_session(value executable, value argv, value env,
                                         value cwd, value fds)
{
  return spawn_process(executable, argv, env, cwd, fds, OWN_SESSION, 1);
}

CAMLprim value masc_open_process_directory(value v_path)
{
  CAMLparam1(v_path);
  /* Refuses a path that holds a NUL (ENOENT) before the copy below. */
  caml_unix_check_path(v_path, "open process cwd");
  char *path = caml_stat_strdup(String_val(v_path));
  /* Directory traversal needs search permission, not read/list permission. */
#if defined(O_PATH)
  int flags = O_PATH | O_DIRECTORY | O_CLOEXEC;
#elif defined(O_SEARCH)
  int flags = O_SEARCH | O_DIRECTORY | O_CLOEXEC;
#else
#error "process cwd acquisition requires O_PATH or O_SEARCH"
#endif
  caml_enter_blocking_section();
  int fd;
  do { fd = open(path, flags); } while (fd < 0 && errno == EINTR);
  int error = errno;
#if defined(O_PATH)
  /* O_PATH does not check the final directory's search permission. Check
     the acquired directory with the credentials the child will inherit.
     fchdir still enforces permission if it changes after this check. */
  if (fd >= 0) {
    int rc;
    do { rc = faccessat(fd, ".", X_OK, AT_EACCESS); }
    while (rc < 0 && errno == EINTR);
    if (rc < 0) {
      error = errno;
      close(fd);
      fd = -1;
    }
  }
#endif
  caml_leave_blocking_section();
  caml_stat_free(path);
  if (fd < 0) {
    errno = error;
    uerror("open process cwd", v_path);
  }
  CAMLreturn(Val_int(fd));
}

#if defined(__clang__)
#pragma clang diagnostic pop
#endif

/* The descriptor only wakes poll. waitid(WNOWAIT) remains the sole
   observation before the last process-group signal and waitpid. Older
   kernels and restricted runtimes can still use the synchronous poll. */
CAMLprim value masc_process_exit_notification(value v_pid)
{
  CAMLparam1(v_pid);
  CAMLlocal1(result);
  result = caml_alloc_small(1, 0);
  int fd = -1;
#if defined(__APPLE__)
  fd = kqueue();
  if (fd >= 0) {
    struct kevent change;
    EV_SET(&change, (uintptr_t)Int_val(v_pid), EVFILT_PROC,
           EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        kevent(fd, &change, 1, NULL, 0, NULL) < 0) {
      close(fd);
      CAMLreturn(Val_none);
    }
  }
#elif defined(__linux__) && defined(SYS_pidfd_open)
  fd = (int)syscall(SYS_pidfd_open, Int_val(v_pid), 0);
#endif
  if (fd < 0) CAMLreturn(Val_none);
  Field(result, 0) = Val_int(fd);
  CAMLreturn(result);
}

/* Observe only. The OCaml owner serializes this with group signalling and
   final waitpid; no PID can be reused between the last signal and reap. */
CAMLprim value masc_process_exited_without_reaping(value v_pid)
{
  CAMLparam1(v_pid);
  siginfo_t info;
  memset(&info, 0, sizeof(info));
  int rc;
  do {
    rc = waitid(P_PID, (id_t)Int_val(v_pid), &info, WEXITED | WNOWAIT | WNOHANG);
  } while (rc < 0 && errno == EINTR);
  if (rc < 0) uerror("waitid", Nothing);
  CAMLreturn(Val_bool(info.si_pid != 0));
}

/* Observe only: whether SIGCHLD has a handler, read from the kernel's
   disposition. The runtime installs its own C handler for every OCaml
   handler and restores SIG_DFL or SIG_IGN for the other two behaviours, so
   the disposition says which of the three is set without touching the
   runtime's handler table. */
CAMLprim value masc_process_sigchld_has_handler(value v_unit)
{
  CAMLparam1(v_unit);
  struct sigaction current;
  memset(&current, 0, sizeof(current));
  if (sigaction(SIGCHLD, NULL, &current) < 0) uerror("sigaction", Nothing);
  CAMLreturn(Val_bool(current.sa_handler != SIG_DFL && current.sa_handler != SIG_IGN));
}

#if defined(__APPLE__)
/* The pids in process group [pgid], zombies included, as a malloc'd list the
   caller frees. Returns how many, or 0 and no list when the kernel named none
   or did not answer. */
static int masc_group_pids(pid_t pgid, pid_t **pids)
{
  for (int capacity = 64;; capacity *= 2) {
    pid_t *list = malloc((size_t)capacity * sizeof(*list));
    if (list == NULL) return 0;
    int count = proc_listpgrppids(pgid, list, capacity * (int)sizeof(*list));
    if (count > 0 && count < capacity) {
      *pids = list;
      return count;
    }
    free(list);
    if (count <= 0) return 0;
    /* The kernel fills the list and stops: a full one may be cut. */
  }
}
#endif

/* Observe only: the members of process group [pgid] as
   (pid, parent pid, zombie, exiting) rows. [exiting] is PROC_FLAG_INEXIT,
   which the kernel reports for a member whose exit has begun (P_LEXIT); a
   zombie carries it too. Process_group_members decides what the rows mean.

   Every foreground child that ends asks this once. The group sysctl
   (KERN_PROC_PGRP) visits every process of the machine, once to say how many
   rows there are and once more to fill them; listing the group's pids walks
   the kernel's list once, and each member is then looked up by its pid.

   None when there is no snapshot -- an unavailable or incomplete one is not
   evidence of an empty group -- and on every platform but Darwin. */
CAMLprim value masc_process_group_members(value v_pgid)
{
  CAMLparam1(v_pgid);
  CAMLlocal3(result, rows, row);
  result = Val_none;
#if defined(__APPLE__)
  pid_t pgid = (pid_t)Int_val(v_pgid);
  pid_t *pids = NULL;
  struct proc_bsdshortinfo *members = NULL;
  size_t count = 0;
  caml_enter_blocking_section();
  int listed = masc_group_pids(pgid, &pids);
  if (listed > 0) members = malloc((size_t)listed * sizeof(*members));
  for (int i = 0; members != NULL && i < listed; i++) {
    struct proc_bsdshortinfo *member = &members[count];
    /* The 1 asks for zombies too. */
    if (proc_pidinfo(pids[i], PROC_PIDT_SHORTBSDINFO, 1, member, sizeof(*member))
        == (int)sizeof(*member)) {
      if (member->pbsi_pgid == (uint32_t)pgid) count++;
    } else if (errno != ESRCH) {
      /* A member that cannot be read leaves no whole snapshot. One that is
         gone (ESRCH) was reaped after the list was made. */
      free(members);
      members = NULL;
    }
  }
  free(pids);
  if (count == 0) {
    free(members);
    members = NULL;
  }
  caml_leave_blocking_section();
  if (members != NULL) {
    rows = caml_alloc((mlsize_t)count, 0);
    for (size_t i = 0; i < count; i++) {
      row = caml_alloc_tuple(4);
      Store_field(row, 0, Val_int(members[i].pbsi_pid));
      Store_field(row, 1, Val_int(members[i].pbsi_ppid));
      Store_field(row, 2, Val_bool(members[i].pbsi_status == SZOMB));
      Store_field(row, 3, Val_bool((members[i].pbsi_flags & PROC_FLAG_INEXIT) != 0));
      Store_field(rows, i, row);
    }
    free(members);
    result = caml_alloc_some(rows);
  }
#endif
  CAMLreturn(result);
}

#if defined(__APPLE__)
/* The kernel's process table row for the process numbered [number]. A
   number that is no pid (0 or less, or past pid_t) has no row; without this
   check the cast would read another process's row. For a pid nobody holds
   the sysctl still answers 0, with no row (size 0). Any other answer is a
   table that did not say. */
enum masc_process_row_answer { MASC_ROW_FOUND, MASC_ROW_ABSENT, MASC_ROW_UNREADABLE };

static enum masc_process_row_answer masc_process_row(intnat number, struct kinfo_proc *info)
{
  pid_t pid = (pid_t)number;
  if (number <= 0 || (intnat)pid != number) return MASC_ROW_ABSENT;
  size_t size = sizeof(*info);
  int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
  memset(info, 0, sizeof(*info));
  if (sysctl(mib, 4, info, &size, NULL, 0) != 0) return MASC_ROW_UNREADABLE;
  if (size == 0) return MASC_ROW_ABSENT;
  if (size == sizeof(*info) && info->kp_proc.p_pid == pid) return MASC_ROW_FOUND;
  return MASC_ROW_UNREADABLE;
}
#endif

/* Observe only: when process [pid] started, from the kernel's process
   table, without starting another process (ps) and so without yielding to
   a reaper. A zombie is still in the table, so a child not yet reaped
   reads too. Some "darwin:<seconds>.<microseconds>" on Darwin; None when
   no such process is there, and on every other platform. */
CAMLprim value masc_process_start_time(value v_pid)
{
  CAMLparam1(v_pid);
  CAMLlocal2(result, text);
  result = Val_none;
#if defined(__APPLE__)
  intnat number = Long_val(v_pid);
  struct kinfo_proc info;
  caml_enter_blocking_section();
  enum masc_process_row_answer ans = masc_process_row(number, &info);
  caml_leave_blocking_section();
  if (ans == MASC_ROW_FOUND) {
    char buffer[64];
    snprintf(buffer, sizeof(buffer), "darwin:%ld.%06ld",
             (long)info.kp_proc.p_starttime.tv_sec, (long)info.kp_proc.p_starttime.tv_usec);
    text = caml_copy_string(buffer);
    result = caml_alloc_some(text);
  }
#endif
  CAMLreturn(result);
}

/* Observe only: the parent the kernel records for process [pid], from the
   kernel's process table, without starting another process. A zombie is
   still in the table, so a child not yet reaped reads too. On Darwin,
   Some (Some ppid) for a row, and Some None when the table holds no such
   process. None when the table did not answer, and on every other
   platform. */
CAMLprim value masc_process_parent_pid(value v_pid)
{
  CAMLparam1(v_pid);
  CAMLlocal2(result, parent);
  result = Val_none;
#if defined(__APPLE__)
  intnat number = Long_val(v_pid);
  struct kinfo_proc info;
  caml_enter_blocking_section();
  enum masc_process_row_answer ans = masc_process_row(number, &info);
  caml_leave_blocking_section();
  switch (ans) {
  case MASC_ROW_FOUND:
    parent = caml_alloc_some(Val_int(info.kp_eproc.e_ppid));
    result = caml_alloc_some(parent);
    break;
  case MASC_ROW_ABSENT:
    result = caml_alloc_some(Val_none);
    break;
  case MASC_ROW_UNREADABLE:
    break;
  }
#endif
  CAMLreturn(result);
}
