(** Explicit, evidence-bearing observations of a Goal's declared metric.
    Observations never advance the Goal phase or certify its success. *)

type t = private {
  id : string;
  goal_id : string;
  criterion_revision : string;
  observed_value : string;
  evidence : string;
      (** An Evidence Reference that
          {!Workspace_verification_store.classify_evidence_reference} resolves
          ([artifact:], [note:], [board:] or [task:]), trimmed; an
          [artifact:] path also passes
          {!Workspace_verification_store.valid_producer_relative_path}. A row
          is built only after that check, on record and on load. *)
  actor : string;
      (** The id of the {!Goal_event_row.caller} the recording credential
          acted for; the ledger's [measured] row names it with its kind. *)
  recorded_at : string;
}

type observation = (t option, string) result
(** [Ok None] means that the exact Goal and its current criterion revision
    have no recorded measurement. [Error reason] means the measurement source
    was unavailable, not that a measurement was absent or a target unmet. *)

type receipt = private {
  measurement : t;
  changed_content : bool;
  goal_at_recording : Goal_store.goal;
}
(** The observation and immutable Goal returned by the same locked
    transaction. The Goal is the lifecycle state at recording, not a later
    read or a completion judgment. The measurement is committed in the Goal event outbox. *)

type error =
  | Invalid_request of string
  | Conflict of string
  | Store_error of string

val error_to_string : error -> string

val to_yojson : t -> Yojson.Safe.t

val receipt_fields : receipt -> (string * Yojson.Safe.t) list
(** Shared MCP/HTTP success fields: [measurement_status = reported_only],
    [measurement], [goal_at_recording], and [completion_effect = unchanged].
    Transport success envelopes are supplied by their existing callers.
    Recording certifies no target, verifier proof, or human confirmation. *)

val path : Workspace_utils.config -> string
(** The measurement snapshot; its recovery mirror is this path with
    [.last-good] appended. *)

val load : Workspace_utils.config -> (t list, string) result
(** An unreadable primary is an error. A missing primary with an existing
    recovery mirror is an error, rather than an empty snapshot. There is at
    most one observation per Goal; a new one replaces its previous revision.
    A measurement still in the Goal event outbox counts. Waits for no lock. *)

val latest_for_goal : (t list, string) result -> Goal_store.goal -> observation
(** Select from an already-read source by exact Goal ID and current criterion
    revision. A failed authoritative read stays [Error], independently of the
    Goal store. This pure observation performs no source read or state change. *)

val observation_to_yojson : observation -> Yojson.Safe.t
(** The existing reported, not_recorded, or unavailable wire projection of
    an observation. A reported value does not certify target attainment. *)

val observation_of_yojson : Yojson.Safe.t -> (observation, string) result
(** Strict inverse of {!observation_to_yojson}: the state and its exact field
    set must match, a reported row passes the checks a stored row does, and
    the decoded observation must project back to exactly [json]. *)

val projection :
  (t list, string) result -> Goal_store.goal -> Yojson.Safe.t
(** Observe a Goal and serialize that observation with
    {!observation_to_yojson}; the wire states and fields are unchanged. *)

type work_notice = Preparing of Patchbay_causes.Measurement.t | Committed of Patchbay_causes.Measurement.t | Uncommitted of Patchbay_causes.Measurement.t
val set_work_observer : (work_notice -> unit) -> unit
(** These notifications are synchronous, inside the primary Goal transaction.
    The receiver may freeze the original witness in memory and must perform no I/O. *)

val resolve_work : Workspace_utils.config -> Patchbay_causes.Measurement.t list ->
  (Patchbay_causes.Measurement.t * Patchbay_causes.Measurement.resolution) list * string option
(** Resolve exact committed observations and proven nonwrites using the primary outbox
    and the ledger. An exclusion needs complete evidence consistent with the original
    receipt. A conflicting witness stays pending. Independent confirmations survive a
    damaged later row. Only the primary snapshot holds the Goal lock. *)

val set_turn_capture : (keeper:string -> Goal_event_row.writing_turn option) -> unit
(** Resolve the authenticated Keeper against the invocation currently writing. *)

val content_revision : t -> string
(** Digest of the Goal, criterion revision, observed value and evidence. *)

val record :
  ?observe_commit:(receipt -> unit) ->
  Workspace_utils.config ->
  goal_id:string ->
  criterion_revision:string ->
  observed_value:string ->
  evidence:string ->
  actor:Goal_event_row.caller ->
  (receipt, error) result
(** Bind an explicit value and evidence to the exact current criterion under
    the Goal lock. The value is displayed verbatim; no numeric comparison or
    completion inference is performed. Evidence that is not a resolvable
    Evidence Reference is [Invalid_request]. The Goal phase is not consulted:
    a Completed or Dropped Goal still takes an observation, since recording
    one never moves the phase. The receipt names that unchanged Goal from
    the transaction that recorded the observation.

    The Goal write commits the complete measured row before either view is
    updated. Reads include committed rows awaiting delivery. The latest
    snapshot and the ledger must both be durable before the outbox is
    acknowledged. Restarting the drain reuses the original event identity. *)

val remove_goal : Workspace_utils.config -> goal_id:string -> (unit, string) result
(** Drop the observation of a deleted Goal, so the snapshot stays bounded by
    the Goals that exist. [Ok ()] without a write when the Goal has none. *)

val record_json :
  ?observe_commit:(receipt -> unit) ->
  Workspace_utils.config -> actor:Goal_event_row.caller -> Yojson.Safe.t ->
  (receipt, error) result
(** Decode the four measurement fields after [masc_goal_measure] has checked
    and removed the optional workspace precondition. The caller supplies the
    actor its credential acts for. *)

val filename : string
(** The measurement snapshot below [<base>/.masc]. *)
