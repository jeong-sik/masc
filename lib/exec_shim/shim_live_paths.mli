(** The paths below a directory that live processes of this account use.

    A payload cannot find this out: inside a Landlock box the kernel shows it
    the links of no process but its own (ptrace access is refused to a process
    outside the box). The shim's parent is in no box, so it reads [/proc] and
    hands the answer over in the payload's environment. *)

type links =
  | Links of string list
      (** Where cwd, exe and the open descriptors lead. *)
  | Closed of string  (** The kernel refused to say, with its error. *)
  | Exited

type proc =
  { pids : unit -> int list
  ; owner : int -> int option  (** The user it runs as. [None]: it exited. *)
  ; parent_and_session : int -> (int * int) option
  ; links : int -> links
  }
(** What is read of [/proc]. Every answer is asked for when it is needed. *)

val linux : proc

val below :
  proc:proc -> me:int -> self:int -> root:string -> root_mode:int -> (string list, string) result
(** The paths strictly below [root], sorted, without duplicates.

    When [root_mode] gives no search permission to group or others, only
    [me]'s processes can be inside [root], and other users' are passed over.
    That leaves out root's own processes and those of a container that mounts
    [root] elsewhere: both are the endpoint operator's doing, and [me] can
    read neither.

    A process of [me] that is [Closed] is passed over in two cases, both the
    connection's own: it is in a session that a root process leads (sshd's
    side that dropped to the user), or its parent is such a process of [me]
    (a shim, which closes itself). sshd starts every command in a session of
    its own, and a process can leave its session but never enter another, so
    nothing a Keeper runs is in a session root leads. An orphan's parent is
    the first process, which is not [me]'s.

    Any other [Closed] process is an [Error] that names it: it may be using
    any of the paths. *)

val environment : root:string -> string * string
(** {!Exec_ssh_protocol.live_paths_env_name} and {!below}'s answer for [root]
    as it is now: [{"paths": [...]}], or [{"unreadable": "<why>"}]. *)
