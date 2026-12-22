(** A single keeper's completed captures. The collector serializes access.
    The latest metadata and the counters are immutable snapshots. *)

val task_limit : int
val stream_limit : int

type 'a t

type 'a summary = {
  latest : 'a option;
  task_count : int;
  since_stdout : int;
  since_stderr : int;
  bytes_dropped_stdout : int;
  bytes_dropped_stderr : int;
}

val empty : 'a summary
val create : unit -> 'a t
val append : 'a t -> latest:'a -> stdout:string -> stderr:string -> unit
val summary : 'a t -> 'a summary
