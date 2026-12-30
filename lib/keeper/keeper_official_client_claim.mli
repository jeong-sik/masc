(** The stored session one official-client turn holds, from its claim to its
    end.

    A turn reads what the store has ({!find}), claims it before its client
    runs ({!take}), and runs holding the claim ({!run}). The steps the client
    reports move the record on, and {!settle} ends it. A turn that ends any
    other way gives the claim up in {!run}, so the next turn finds a record it
    can plan from.

    Each change is one durable write of
    {!Keeper_official_client_session_store}, which refuses it when its record
    is not the one this claim wrote last. Codex, Claude Code and the ACP hosts
    all claim here
    (RFC official-clients-share-one-type-and-the-host-runs-their-turn §3, S4a
    and S4c). *)

module Store := Keeper_official_client_session_store

type found = private
  { base_path : string
  ; keeper_name : string
  ; client_kind : Store.client_kind
  ; runtime_id : string
  ; stored : Store.t option
  ; plan : Store.claim_plan
  }
(** What the store has for a Keeper on one client and runtime, and the turn
    that record allows next. *)

val find :
  base_path:string ->
  keeper_name:string ->
  client_kind:Store.client_kind ->
  runtime_id:string ->
  (found, Agent_core.Error.t) result
(** A claim an earlier process left open is marked for recovery first. The
    error is a record that cannot be read or allows no turn. *)

val admit_continuation :
  found ->
  tool_surface_sha256:Agent_core_sha256.t ->
  Keeper_semantic_execution.official_client_checkpoint ->
  (unit, Agent_core.Error.t) result
(** Whether a turn that must go on in the checkpoint's session finds it here
    as it was left, with the same tools. *)

type t

(** Whether the client keeps the session where a later turn can resume it. *)
type session =
  | Saved
  | Unsaved
      (** Settling it, or a failure that needs no recovery, puts the record
          back as {!find} read it: naming this session would send the next
          turn to resume one the client never wrote. *)

val take :
  found ->
  session:session ->
  tool_surface_sha256:Agent_core_sha256.t ->
  context_frontier:Store.context_frontier ->
  raw_trace_run:Agent_core.Raw_trace.active_run option ->
  (t, Agent_core.Error.t) result
(** Claims the session for the turn about to run. [raw_trace_run] is the
    turn's open trace. A refused claim closes it with the error, and so does
    {!run} when the turn fails. *)

val held : t -> Store.t
(** The record as this claim last wrote it. *)

val records : t -> Store.t list
(** Every record the claim found or wrote, oldest first. *)

(** {1 While the client runs}

    The steps {!Store} gives the same names. *)

val mark_active : t -> session_id:string -> (unit, string) result
val mark_turn_starting : t -> session_id:string -> (unit, string) result

val mark_turn_started :
  t -> session_id:string -> turn_id:string -> (unit, string) result

val model_answered : t -> turn_id:string -> unit
(** The model began to answer, so the client's session holds the turn's input.
    The first call names the turn. When the owner stops the first turn of a
    session after this, {!run} keeps the session for the next turn
    ({!Store.release_answered_start}); before it, nothing says the session
    holds anything, and the next turn starts another. *)

val kept_session : t -> string option
(** The session of the turn in flight, when the client saves it. *)

(** {1 How it ends} *)

val settle :
  ?holding:Store.held_context list ->
  t ->
  session_id:string ->
  turn_id:string ->
  (Store.t option, Agent_core.Error.t) result
(** Ends the claim with the turn the client completed and returns the settled
    record, or [None] for an [Unsaved] session. [holding] replaces what the
    record says the session holds, as {!Store.settle_holding} does. *)

val fails_as : t -> Store.failure -> unit
(** What a failure from here on is recorded as, until another call says
    otherwise. A new claim fails as [Transport_interrupted]. A write the store
    refused stays [State_persistence_failed]: the client returns the refusal
    as an error of its own, and the name of that error would hide it. *)

val untouched : t -> unit
(** The client failed before it asked for the session. A failure that needs
    no recovery then puts the record back as {!find} read it. A release would
    drop what the session is known to hold. *)

val before_dispatch : t -> ('a, 'e) result -> ('a, 'e) result
(** The result. An [Error] here comes before any of the turn's input was sent,
    so the turn {!fails_as} [Transient Pre_dispatch_failed]. The client may
    have answered a setup request by then. *)

val run :
  t ->
  (unit -> ('a, Agent_core.Error.t) result) ->
  ('a, Agent_core.Error.t) result
(** Runs the turn that holds the claim. A turn that returns an error or raises
    before the claim has ended gives it up: a {!Store.Transient} failure is
    released, and a {!Store.Recovery} waits for the next claim to start over.
    A returned error gives it up as {!fails_as} last said. An owner's stop
    counts as [Owner_stopped_turn], also when another exception carries it,
    and any other [Cancelled] as [Transport_interrupted]. Any other exception
    keeps what {!fails_as} said when that needs recovery, and is
    [Transport_interrupted] when it does not.

    A claim that the store refuses to release waits for recovery instead.
    Whenever a write is refused, the returned error names both failures.
    For an exception, that is logged and the exception is raised again.
    [Out_of_memory], [Stack_overflow] and [Sys.Break] pass through with the
    claim open; the next process marks it. *)

val released_unsent : t -> bool
(** After {!run} failed: the claim was released because nothing of the turn
    had been sent. *)

val restart_after_size_refusal :
  base_path:string ->
  keeper_name:string ->
  client_kind:Store.client_kind ->
  runtime_id:string ->
  unit
(** For a smaller retry in the same run. The attempt that was refused for its
    size left a recovery. A Codex or Claude Code turn that finds one starts
    over with the least it can send
    ({!Store.Superseding_bootstrap_floor_exceeded}). {!Store.restart_fresh}
    first lets the retry start over with the range it was cut to. When that
    cannot be written, the retry sends the least. A refusal
    after a tool effect ([Effect_fenced]) is not retried in the same run and
    is left as it is. *)
