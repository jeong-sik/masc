(** Where a scheduled wake is now, and what its Keeper did with it.

    A dispatch enqueues a wake under one Keeper and keeps a receipt. From then
    on the wake lives in that Keeper's durable queue, moves with a transfer to
    another's, and leaves an exact receipt when it is retired. The dispatcher
    asks here before it enqueues again; every schedule page asks here for the
    wakes on it. *)

type disposition =
  | Pending_at of
      { owner : string
      ; source : Keeper_event_queue.stimulus
      ; source_incarnation : int64
      }
  | Transfer_projecting_at of
      string * string * Keeper_event_queue_state.schedule_occurrence_source
      (** The queue that still holds the wake, then the queue it goes to. *)
  | Terminal_completed_at of
      string
      * Keeper_event_queue_state.schedule_occurrence_source
      * Keeper_event_queue_state.occurrence_terminal_evidence
  | Terminal_cancelled_at of
      string
      * Keeper_event_queue_state.schedule_occurrence_source
      * string
      * Keeper_event_queue_state.occurrence_terminal_evidence
  | Absent_at of string

val owner : disposition -> string
(** The Keeper whose queue the disposition was read from. *)

val resolve :
  base_path:string ->
  keeper_name:string ->
  stimulus_id:string ->
  (disposition, string) result
(** Resolves where one wake lives now, following transfers. A retired wake is
    answered from its exact-id receipt; a damaged receipt is an [Error], never
    absence. *)

val resolve_with :
  ?check:(unit -> unit) ->
  read_state:(base_path:string -> string -> (Keeper_event_queue_state.t, string) result) ->
  base_path:string ->
  (string * string) list ->
  (string * string * (disposition, string) result) list
(** {!resolve} for many wakes in one request, over queue observations the
    caller supplies. Each owner's index is shared across the request; a transfer
    target observed before its source is read again. A cycle or conflicting
    observations trigger one fresh read of that path, so [read_state] must
    answer a repeated call with a fresh observation. [check] is the caller's
    cancellation checkpoint before each wake and each transfer hop. *)

(** {1 The evidence one page shows} *)

type t

val capture : config:Workspace.config -> Schedule_domain.wake_record list -> t
(** Reads the queues and reaction ledgers of the wakes given. The queue of each
    Keeper named by a wake comes first, without its lock; following a transfer
    can read a queue again ({!resolve_with}). Then the ledger of each Keeper
    that holds a wake now is read once. The stores are read one after another,
    not in one transaction. *)

val queue : t -> keeper_name:string -> Keeper_event_queue_persistence.snapshot_with_errors
val disposition : t -> keeper_name:string -> stimulus_id:string -> (disposition, string) result

type reaction =
  | Observed of Keeper_reaction_ledger.event_queue_reaction_evidence_outcome
  | Failed of Keeper_reaction_ledger.event_queue_reaction_evidence_error
  | Not_captured

val reaction : t -> keeper_name:string -> stimulus_id:string -> string * reaction
(** The Keeper that holds the wake now, and what its ledger says. *)

val reaction_for_wake : t -> Schedule_domain.wake_record -> reaction option
(** [None] when the wake has no receipt that names a stimulus. *)
