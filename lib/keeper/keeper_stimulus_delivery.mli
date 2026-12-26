(** Stimuli for a Keeper whose event queue another process holds.

    {!Keeper_registry_event_queue} writes the queue of a Keeper this process
    holds. While a Keeper's own process holds it ({!Keeper_own_process}), the
    stimulus goes there and comes back as that queue's answer. *)

(** Which stimuli the queue leaves out beside one that waits in it now. *)
type admission =
  | Any
  | Never_delivered_since of float  (** One a turn has had since then. *)
  | Board_event of string  (** One of this Board event that a turn has had. *)
  | External_decision
      (** The same identity with another content is a conflict, not a repeat. *)
  | Verdict
      (** One whose verdict a turn has had. Its sender holds the backlog and asks
          again later, so this one is refused rather than kept waiting while the
          process is away. *)

type answer =
  | Queued
  | Already_present
  | Already_retired
  | Shutdown_reserved of Keeper_shutdown_types.Operation_id.t
  | Receipt_unavailable of string
  | Identity_conflict of string
  | Storage_error of string

type t = admission -> Keeper_event_queue.stimulus -> answer option
(** Returns when the queue holds the stimulus on disk, or refused it. [None] when
    the process ended for good without it: this process holds the queue again. *)

val find : base_path:string -> keeper_name:string -> t option
val hold : base_path:string -> keeper_name:string -> t -> unit
val release : base_path:string -> keeper_name:string -> unit
