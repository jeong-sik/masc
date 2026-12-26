(** A child that outlives the switch it was started on.

    It is started with posix_spawn(2), as {!Posix_spawn_process_mgr} starts
    its children, so a server running several domains can start it (fork(2)
    is refused there). It runs in a
    process group of its own (not a session of its own) with the three
    standard descriptors it is given, or [/dev/null] for an absent [stdin]. Nothing stops it on its
    own: when [sw] is released this process only stops waiting for it, and
    once this process has exited the child is reaped by whoever adopts it. *)

external posix_spawn
  :  string
  -> string array
  -> string array
  -> (string option * bool)
  -> (int * Unix.file_descr) list
  -> int
  = "masc_posix_spawn"
(** [posix_spawn executable argv env (cwd, own_group) descriptors] is the pid
    of a child whose descriptor [n] is the one paired with it. [own_group]
    makes the child the leader of a process group of its own. Raises
    [Unix.Unix_error]. *)

type t = {
  pid : int;  (** Also the child's process group. *)
  started : string option;
      (** When the child started ({!process_start}), read before anything
          here could reap it, so the number was still the child's. *)
  exited : Unix.process_status option Eio.Promise.t;
      (** Resolved when the child is reaped while [sw] is still on; never
          resolved after [sw] is released. [None] when another waiter in this
          process reaped it first, so its status is not known here. *)
}

(** [argv]'s first element is the executable's path, used as given: no PATH
    lookup. A descriptor may be any, standard ones included, and may be given twice. [Error]
    names the call that failed, what it failed on and why: posix_spawn and
    the executable, or openfile and [/dev/null]. This process
    keeps its own copies of the descriptors. *)
val spawn :
  sw:Eio.Switch.t ->
  argv:string list ->
  env:string array ->
  stdin:Unix.file_descr option ->
  stdout:Unix.file_descr ->
  stderr:Unix.file_descr ->
  (t, string) result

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

(** What the kernel records as a process's parent. *)
type parent =
  | Parent of int
      (** The pid its exit status goes to. A process whose parent ended has
          been adopted and names the adopter. *)
  | No_process
      (** No process this can see holds the number: never started, already
          reaped, or hidden from this process -- Linux's /proc mounted with
          [hidepid=invisible] hides other users' processes, and /proc of
          another pid namespace numbers them apart. A number that is no pid
          -- 0 or less, or past pid_t -- reads this on every platform. *)
  | Unreadable
      (** The platform gives no process table this reads -- neither Darwin
          nor Linux with /proc -- or the table refused. *)

(** The parent of the process numbered [pid]: Darwin's e_ppid from the
    kernel's process table; Linux's ppid from /proc. A child that exited but
    is not yet reaped is still in the table and reads {!Parent}. It starts no
    process, so it never yields. *)
val parent_pid : int -> parent
