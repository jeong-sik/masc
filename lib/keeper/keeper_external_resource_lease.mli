(** Process-local exclusion for concrete external resources.

    Keeper Owners remain independent. Only operations carrying the same
    resolved resource key wait for one another; unrelated paths and working
    directories continue concurrently. *)

type t =
  | File_path of string
      (** A path in this host's namespace. A file in a keeper's tree is named
          by its host bookkeeping path, wherever the tree is. *)
  | Endpoint_path of { host : string; port : int; path : string }
      (** A path on the machine whose SSH server answers there. [/tmp/x] on two
          machines is two files. Registry entries that spell the same host and
          port share one file, whatever their names and accounts; the host's
          case is ignored. A machine that is spelled two ways counts as two. *)
  | Host_cwd of string

val with_lease : t -> (unit -> 'a) -> 'a option
(** Run [f] while exclusively owning the exact resource. Waiting applies
    backpressure. [None] if the client withdrew the call before its turn came
    ({!Runtime_tool_withdrawal}): [f] does not start. Cancellation and
    exceptions always release the registry reference and the mutex. *)
