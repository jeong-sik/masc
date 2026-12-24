(** Detached (background) spawn primitives — P2 foundation

    Extracted from [process_eio.ml] during godfile decomposition.

    @since God file decomposition *)

type detached_devnull_handle = {
  devnull_pid : int;
      (** Child process PID (also the process-group leader). *)
  devnull_pgid : int;
      (** Process group ID; always equal to [pid] for tree-kill. *)
  devnull_started_at : float;
      (** [Unix.gettimeofday ()] at spawn time. *)
}

val spawn_detached_devnull :
  argv:string list ->
  env:string array ->
  cwd:string ->
  (detached_devnull_handle, string) result
(** Start a child with stdin, stdout and stderr on [/dev/null], in a session of
    its own and in [cwd] ([""] keeps the caller's), and return its PID and
    PGID. The child runs until it exits or is signaled — it does NOT die with
    the current Eio switch.

    Tree-kill: [Unix.kill (-handle.devnull_pgid) signal] reaches every
    descendant (grandchildren included). Use {!tree_kill} for the
    SIGTERM → grace → SIGKILL sequence.

    Bypasses the [proc_mgr] so the child is not tracked by Eio;
    callers are responsible for [Unix.waitpid] reaping.

    Started with posix_spawn(2), so a process that runs several domains can
    call it, where fork(2) is refused. A directory that cannot be opened and an
    executable that cannot be started are an [Error], and then there is no
    child. [Ok] does not promise that the application is healthy.

    The argv-only API is intentional: no shell interpolation,
    matching the rest of this module. *)

val spawn_detached_writing_to :
  argv:string list ->
  env:string array ->
  cwd:string ->
  output:Unix.file_descr ->
  (detached_devnull_handle, string) result
(** Like {!spawn_detached_devnull}, but the child's stdout and stderr both go
    to [output], so what a child says before it exits can be read after it
    is gone. stdin still reads [/dev/null], and no pipe is retained, so a
    child that outlives its parent is never blocked or broken by a reader
    that went away.

    The caller owns [output] and closes its copy once this returns. Open it
    with [O_CLOEXEC]: the child receives it as fds 1 and 2 only. *)

val tree_kill :
  pgid:int ->
  signal:int ->
  grace_sec:float ->
  unit
(** Escalating tree-kill. Signals the process group [-pgid] with
    [signal]; after [grace_sec], if any member survives, escalates to
    SIGKILL. Idempotent — safe to call on already-dead groups. *)

val is_pgid_alive : pgid:int -> bool
(** True when [-pgid] responds to signal 0, i.e. at least one member
    of the group is still alive. *)
