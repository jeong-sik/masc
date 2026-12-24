(** What the kernel says about a process group or a process, asked by number,
    and the SIGCHLD handler a reaper waits on. Nothing here starts or signals
    a process. *)

(** Installs the handler that broadcasts [Eio_unix.Process.sigchld] when
    SIGCHLD has no handler in this process, and writes nothing when it has
    one. A spawn whose reaper waits on that condition calls it before the
    child can exit. Calls from several domains install at most once. A
    handler that does not broadcast the condition is left in place, and a
    reaper then waits for one that does. *)
val ensure_sigchld_handler : unit -> unit

(** Whether a process is left in the group numbered [group]: a child's own
    children stay in its group unless they leave it. [false] for 0 and 1,
    which kill(2) reads as this process's own group and as every process, so
    neither is ever probed. A group whose processes another account owns is
    there, whether or not this process may signal it. Darwin answers EPERM for
    a group whose members are all exiting or zombies, which reads as none left
    (see {!Process_group_members}). *)
val group_id_has_members : int -> bool

(** When the process numbered [pid] started, as a token no later process
    given that number shares: Darwin's p_starttime to the microsecond, from
    the kernel's process table; Linux's boot id and /proc starttime. A child
    not yet reaped still reads. [None] when no such process is there, or
    the platform gives neither. It starts no process, so it never yields. *)
val process_start : int -> string option
