(** Receipt outcome classification. Refines [receipt_outcome] in
    [proofs/turn_fsm/TurnFsmLaws.v] ([Ro_unset | Ro_done | Ro_failed |
    Ro_cancelled]) modulo [Ro_unset] (initial-state-only marker, which
    cannot appear on a terminal receipt). The four terminal variants here
    cover every reachable outcome of a finished turn: Rocq maps both
    normal completion and [Act_phase_gate_skip] to [Ro_done], while OCaml
    splits that into [`Ok] (dispatched) and [`Skipped] (reached terminal
    [Done] via [Turn_fsm.PhaseGateSkip] without dispatching to a provider,
    so it is a successful no-op rather than a failure or cancellation).
    See [proofs/turn_fsm/TurnFsmLaws.v] invariants
    [every_turn_has_terminal_receipt] and [receipt_matches_state]. *)
type outcome_kind =
  [ `Ok
  | `Skipped
  | `Error
  | `Cancelled
  ]

(** Short labels for logs and metrics. *)
val outcome_kind_to_string : outcome_kind -> string

(** The stored JSON [outcome] and operator broadcasts use these tags.
    [`Ok] uses ["receipt_done"] and [`Skipped] uses ["receipt_skipped"].
    Both correspond to [Ro_done], with a distinct tag for [Act_phase_gate_skip].
    [`Error] uses ["receipt_failed"] and [`Cancelled] uses ["receipt_cancelled"]. *)
val outcome_kind_to_receipt_tag : outcome_kind -> string

type error_kind = private Error_kind of string

val error_kind_of_string : string -> error_kind
val error_kind_to_string : error_kind -> string

type tool_surface = Keeper_execution_receipt_types.tool_surface =
  { turn_lane : Keeper_agent_tool_surface.turn_lane }

(** Receipt-level summary of how the in-turn runtime attempt sequence
    ended. Closed set; wire form is [runtime_outcome_to_string]. *)
type runtime_outcome =
  | Runtime_passed_to_next_model
  | Runtime_completed
  | Runtime_failed
  | Runtime_not_observed
  | Runtime_not_dispatched

val runtime_outcome_to_string : runtime_outcome -> string

(** Receipt-level observation of visible completion evidence. This field is
    telemetry only and cannot affect failure, lifecycle, authorization, or
    operator disposition. *)
type completion_contract_result =
  | Completion_observation_unknown
  | Completion_not_dispatched
  | Completion_no_visible_output
  | Completion_response_observed
  | Completion_tool_execution_observed

val completion_contract_result_to_string : completion_contract_result -> string

type t =
  { keeper_name : string
  ; trace_id : string
  ; turn_count : int option
      (** Absolute Keeper turn identity, shared with runtime manifest rows. *)
  ; agent_core_turn_count : int option
      (** Internal agent loop iterations within this Keeper turn. *)
  ; current_task_id : string option
  ; outcome : outcome_kind
  ; terminal_reason : Keeper_terminal_reason.t
    (** Why the turn ended, as its producer held it. The receipt JSON writes
        [Keeper_terminal_reason.to_wire] of it as [terminal_reason_code]. *)
  ; response_text_present : bool
  ; completion_contract_result : completion_contract_result
  ; actionable_signal : Keeper_contract_classifier.actionable_signal option
    (** World-observation signal captured at turn time. It is independent of
        completion evidence and does not authorize or block the turn. *)
  ; tool_surface : tool_surface
  ; sandbox_kind : Keeper_types_profile_sandbox.sandbox_profile
  ; sandbox_root : string option
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; runtime_id : string
  ; runtime_selected_model : string option
  ; runtime_attempt_count : int
  ; runtime_lane_attempt_count : int
  ; runtime_lane_evidence : Keeper_runtime_walk_evidence.t option
    (** Candidate failure facts from the actual walk, or [None] when not
        captured. The last turn's evidence does not describe a live blocker. *)
  ; runtime_fallback_applied : bool
  ; runtime_outcome : runtime_outcome
  ; agent_core_internal_runtime_allowed : bool
  ; degraded_retry_applied : Keeper_error_classify.degraded_retry option
    (** The lane an earlier turn deferred to and that this turn dispatched on.
        Empty when no lane was deferred, when this turn started somewhere
        else, or when it never reached a provider. *)
  ; degraded_retry_deferred : Keeper_error_classify.degraded_retry option
    (** The lane this turn leaves for a later turn. Independent of the field
        above: a turn can take up a deferred lane, fail there, and defer
        again, and both facts belong on its receipt. *)
  ; stop_reason : Runtime_agent.stop_reason option
  ; error_kind : error_kind option
  ; error_message : string option
  ; started_at : string
  ; ended_at : string
  ; extra_system_context_digest : string option
  ; extra_system_context_injected_size : int option
  ; extra_system_context_computed_size : int option
  }

val stop_reason_to_string : Runtime_agent.stop_reason -> string

(** Shared operator projection of the typed runtime stop. Only [InputRequired]
    requests human input; yields are continuation checkpoints. *)
val disposition_of_stop_reason : Runtime_agent.stop_reason -> Keeper_turn_disposition.t

(** The terminal reason of a turn that stopped without an error. The
    independent [stop_reason] field preserves the precise yield cause and
    counts. *)
val terminal_reason_of_stop_reason : Runtime_agent.stop_reason -> Keeper_terminal_reason.t

val sandbox_kind_of_meta : Keeper_meta_contract.keeper_meta -> Keeper_types_profile_sandbox.sandbox_profile
val to_json : t -> Yojson.Safe.t

(** One deferred lane as [{"runtime": _, "reason": _}], or [`Null]. Re-exported
    from [Keeper_execution_receipt_types] so the decision record writes the two
    lanes in the shape the receipt writes them. *)
val degraded_retry_json :
  Keeper_error_classify.degraded_retry option -> Yojson.Safe.t

(** Operator-facing classification of a finished turn. Closed set.

    Producer is [operator_disposition]; consumers
    ([needs_operator_broadcast], dashboard JSON, broadcast payload)
    pattern-match exhaustively. The wire form is byte-compatible with the
    pre-typing string ([operator_disposition_kind_to_string]). *)
type operator_disposition_kind =
  | Disp_pass
  | Disp_fail_open_next_runtime
  (** Returned on two grounds only. A degraded-retry lane is on the receipt:
      the turn took up one an earlier turn deferred, or deferred one itself.
      Or the terminal reason is a fact of one runtime alone, which another
      runtime does not share: [Reason_runtime_exhausted], and the
      official-client refusals bound to one candidate. A receipt with neither
      does not use this kind. *)
  | Disp_retry_later
  (** The turn failed; the Keeper remains live and may retry on a later
      keepalive cycle. A provider failure, an internal error and an accept
      rejection read this kind only with no degraded-retry lane on the
      receipt. For client admission, walk evidence identifies a checked or
      uncalled alternative on a provider hold. An attempt count alone never suffices. *)
  | Disp_pass_next_model
  | Disp_operator_action_required
  (** The turn is terminal and names a known operator-only repair. No runtime
      continuation or fallback is claimed. *)
  | Disp_effect_review_required
  (** The cause is known and the Keeper keeps running, but the turn may have
      changed something outside the process and nothing proves whether it
      did. The turn is not replayed; a person checks the effect. *)
  | Disp_user_cancelled
  | Disp_skipped
  | Disp_unknown
  (** The classifier found no arm for this receipt: a classifier gap to fix,
      not a turn whose cause is known. Only the last arm of
      [operator_disposition] returns it, and that arm pairs it with
      [Reason_unmapped_runtime_state] and counts
      [ReceiptUnmappedDisposition]. *)

val all_of_operator_disposition_kind : operator_disposition_kind list
val operator_disposition_kind_to_string : operator_disposition_kind -> string
val operator_disposition_kind_of_string : string -> operator_disposition_kind option

(** Reason paired with [operator_disposition_kind]. Closed set. *)
type operator_disposition_reason =
  | Reason_healthy
  | Reason_runtime_exhausted
  | Reason_config_invalid
  (** A setting the runtime rejected before provider dispatch
      ({!Keeper_terminal_reason.Config_invalid}). Paired with
      [Disp_operator_action_required] when no observed alternative can
      resolve it. A client-local refusal with another candidate on a
      provider-stated hold uses [Reason_provider_runtime_error] or, with
      a degraded-retry lane on the receipt, [Reason_degraded_retry]. *)
  | Reason_authorization_refused
  (** The provider refused the request under authorization before the turn
      could proceed ({!Keeper_terminal_reason.Authorization_refused}). Paired
      with [Disp_operator_action_required] for the same reason as before the
      split: the wire carries weekly and five-hour usage limits, which hold
      that runtime for days, so the operator moves the slot rather than
      waiting. Kept apart from [Reason_config_invalid] because the operator
      does a different thing for each. *)
  | Reason_degraded_retry
  | Reason_runtime_fallback
  | Reason_transient_runtime_retry
  (** A retry-recoverable transient provider-runtime failure
      ([api_error_timeout] / [api_error_network]) that terminally failed this
      turn after neither a degraded retry nor cross-runtime fallback occurred.
      Paired with [Disp_retry_later]: a later keepalive cycle may retry, but the
      receipt does not claim same-turn continuation. *)
  | Reason_provider_runtime_error
  (** A terminal provider rejection or parse/runtime failure after neither a
      degraded retry nor cross-runtime fallback occurred. Paired with
      [Disp_retry_later]: a later keepalive cycle may retry, but the receipt
      does not claim same-turn lane continuation. *)
  | Reason_internal_error
  (** An internal error without a MASC envelope, an unhandled or bridge
      exception, a contract rejection, or a host stop
      ({!Keeper_terminal_reason.Internal_error}). Paired with
      [Disp_retry_later], or with [Disp_fail_open_next_runtime] when a
      degraded-retry lane is on the receipt. No operator broadcast in either
      case. *)
  | Reason_input_required
  | Reason_cancelled
  | Reason_phase_skipped
  | Reason_transcript_corruption
  (** Admission refused the stored history before provider dispatch
      ({!Keeper_terminal_reason.Transcript_corruption}), because it broke in a
      way no synthesized tool result repairs. Paired with
      [Disp_operator_action_required]: every later turn fails at the same
      message until an operator repairs the history with a checkpoint
      purge. *)
  | Reason_official_client_session_refused
  (** An official-client runtime refused the turn before provider dispatch
      because of its vendor session's state
      ({!Keeper_terminal_reason.Official_client_session_refused}), not a
      setting. The terminal reason code names which refusal. A Gate
      continuation or task reference bound to a session that no longer
      matches pairs with [Disp_operator_action_required]; a claim another
      turn of this process holds pairs with [Disp_retry_later]; a task
      reference this client cannot carry, or a continuation bound to another
      candidate's runtime, pairs with [Disp_fail_open_next_runtime]. *)
  | Reason_provider_attempt_effect_fenced
  (** The provider attempt did not prove whether an effect occurred. Paired
      with [Disp_effect_review_required]: the Keeper keeps running and a
      person checks the effect. *)
  | Reason_tool_correction_lost
  (** The fenced turn also recorded typed pre_tool_use rejections
      (masc#28885). Same [Disp_effect_review_required] pairing as
      [Reason_provider_attempt_effect_fenced]; the label separates a lost
      correction from an ordinary fenced provider failure. *)
  | Reason_accept_rejected
  (** The provider answered and MASC's own accept contract found nothing
      usable in the response. Paired with [Disp_retry_later]: no operator
      broadcast, because the keeper carries on and the action this points at
      is a lane's output budget, not an incident. Reached only when no
      degraded retry or runtime fallback claimed the receipt first — those say
      what the system did about it, which is the more specific fact. *)
  | Reason_terminal_effect_failed
  (** The tool that ends the turn by producing an external artifact failed, or
      returned no typed receipt for what it did. Paired with
      [Disp_effect_review_required]: whether the artifact reached the outside
      world is unknown, the turn is never replayed and the stimulus is
      retired, so a human decides. Same
      pairing as [Reason_provider_attempt_effect_fenced] and
      [Reason_tool_correction_lost]; only the label differs. *)
  | Reason_unmapped_runtime_state

val all_of_operator_disposition_reason : operator_disposition_reason list
val operator_disposition_reason_to_string : operator_disposition_reason -> string
(** The [operator_disposition_reason] field of the receipt JSON. *)

val operator_disposition_reason_of_string : string -> operator_disposition_reason option
(** [None] for a string {!operator_disposition_reason_to_string} never
    writes. *)

val receipt_operator_disposition :
  Yojson.Safe.t ->
  (operator_disposition_kind * operator_disposition_reason) option
(** Parse the typed disposition and reason from a receipt JSON record.
    Each field must occur exactly once. Only pairs that the writer can
    produce are recognized. Missing, malformed and contradictory evidence
    has no authority over the next turn. *)

type intervention =
  | Review_effect of Keeper_terminal_reason.effect_review_reason
  | Repair_configuration

val intervention_disposition :
  intervention -> operator_disposition_kind * operator_disposition_reason
(** The action a live failure establishes on its own. The receipt writer
    and the roster use the same mapping even when the append failed. *)

val effect_review_of_disposition :
  operator_disposition_kind * operator_disposition_reason ->
  Keeper_terminal_reason.effect_review_reason option
(** Invert the writer's decision for effect reviews. The terminal code is
    diagnostic data, never evidence for a review. *)

(** Derived display pair (disposition, reason) computed from receipt fields.
    Exposed for test access; the runtime path consumes it via [append]. *)
val operator_disposition : t -> operator_disposition_kind * operator_disposition_reason

(** [needs_operator_broadcast disposition] is true for the three kinds a person
    has to act on: [Disp_operator_action_required],
    [Disp_effect_review_required] and [Disp_unknown]. *)
val needs_operator_broadcast : operator_disposition_kind -> bool

val append : Workspace.config -> t -> unit

(** [on_committed] runs under the writer lock with the exact UTC day path
    after the row is written, before retention. The callback must not block,
    perform I/O or raise. A guard that refuses the write raises
    [Dated_jsonl.Append_guard_skipped]. An explicit [ts] selects the same
    UTC partition for the row and the callback. *)
val append_notifying_commit :
  ?ts:float -> Workspace.config -> t -> on_committed:(string -> unit) -> unit

(** The Keeper's newest receipt row that is JSON; rows that are not JSON are
    passed over, and [None] is a store without such a row. The value is the
    receipt store's kept fact ({!Dated_jsonl.newest_parsed_row}): in the
    server no file is read once the store holds it, and {!append} moves it to
    the row it wrote. A store the strict read refuses is read leniently on
    each call, which is what this function did before there was a fact. *)
val latest_json : Workspace.config -> string -> Yojson.Safe.t option

(** Historical evidence is bound only to the receipt that supplied it, never
    to the Keeper's current runtime or a newer decision. *)
type receipt_turn =
  { receipt_trace_id : string
  ; receipt_turn_count : int option
  ; receipt_ended_at : string
  }

type runtime_lane_observation =
  | Runtime_lane_observed of
      { turn : receipt_turn; evidence : Keeper_runtime_walk_evidence.t }
  | Runtime_lane_not_observed of receipt_turn
  | Runtime_lane_unreadable of { turn : receipt_turn option; field : string }

val runtime_lane_observation_of_receipt_json :
  Yojson.Safe.t -> runtime_lane_observation
(** Read fields from the supplied receipt only. Explicit null means no capture;
    missing, duplicate or malformed fields are unreadable. This does not read
    the store or diagnose errors that the caller's store reader discarded. *)

val runtime_lane_observation_to_yojson : runtime_lane_observation -> Yojson.Safe.t
(** Operator projection with derived failure summaries. The evidence's source
    failure payloads and ordering remain intact; this is not the storage codec. *)

val runtime_lane_observation_of_yojson :
  Yojson.Safe.t -> runtime_lane_observation option
(** Decode the operator projection. Only explicit null means no receipt.
    Invalid, missing, extra or duplicate observation fields become unreadable;
    a separately valid source turn is retained. No current state is inferred. *)

(** The newest receipt's terminal fields, read back from the store. Labels are
    prefixed so they do not collide with {!t}'s. *)
type latest_receipt_summary =
  { latest_outcome : outcome_kind
  ; latest_terminal_reason_code : string
  ; latest_error_message : string option
    (** [error.message]; [to_json] writes the error as a nested object. *)
  ; latest_ended_at : string
  ; latest_runtime_lane : runtime_lane_observation
    (** The same row's candidate walk, read by
        {!runtime_lane_observation_of_receipt_json}. *)
  }

(** What the receipt store says about a Keeper's newest turn. The store being
    empty, its newest row lacking a terminal field, and the store failing to
    read are separate answers, so a reader never presents one as another. *)
type latest_receipt_reading =
  | No_receipt
  | Latest_receipt of latest_receipt_summary
  | Latest_receipt_undecodable of { field : string }
  | Receipt_store_unreadable of Dated_jsonl.read_error

type operator_disposition = operator_disposition_kind * operator_disposition_reason

type observed_row =
  { json : Yojson.Safe.t
  ; lane : runtime_lane_observation Lazy.t
  ; decision : operator_disposition option Lazy.t
  }

val observe_row : Yojson.Safe.t -> observed_row
(** Share the receipt decoder and lane evidence for an already read row. *)

type latest_observation =
  { row : observed_row option
  ; diagnosis : (latest_receipt_reading Lazy.t, Dated_jsonl.read_error) result
  }

type reference_turn = Keeper_row_facts.reference_turn =
  | Other_trace  (** The registered name belongs to another trace. *)
  | During of { number : int; started_at : float }
  | After of { number : int; ended_at : float }

type intervention_state =
  | Unreported
  | Active_report of intervention
  | Superseded_by_receipt
  | Decision_review

type operator_actions = private
  { recorded : operator_disposition option
  ; effective : operator_disposition option
  ; reference : reference_turn option
  ; receipt_current : bool
  ; report : intervention_state
  }

val operator_actions :
  ?turn:reference_turn ->
  ?failure_precedes_turn:(Keeper_id.Trace_id.t * int) ->
  trace_id:string -> intervention:intervention option -> latest_observation -> operator_actions
(** Only a verified intervention on the same trace and turn can replace
    an intervention inherited at turn start. An effect review survives
    until a new effect review or the registry commits a reset. A missing
    or null turn number may use timing, but never to replace a report. *)

type failure_standing =
  | No_live_failure
  | Current_failure
  | Inherited_by of (Keeper_id.Trace_id.t * int)

val select_turn_actions :
  operator_actions ->
  failure:failure_standing ->
  receipt_selected:bool ->
  decision_review:(Yojson.Safe.t * Keeper_terminal_reason.effect_review_reason) option ->
  operator_actions
(** Retain the recorded wire pair for inspection. An effect decision can
    replace an inherited failure only on an exact trace and turn match.
    A subsequent live failure keeps priority. *)

val recorded_at : Yojson.Safe.t -> float option

val diagnosis : latest_observation -> latest_receipt_reading
(** Preserve a failed strict read even when history contains a lenient row. *)

val diagnosis_for_trace :
  ?turn:reference_turn -> trace_id:string -> latest_observation -> latest_receipt_reading
(** Ignore retired receipts when explaining a live failure. Report strict
    store errors even when a lenient row was available. *)

(** Capture the store once. [row] has the same lenient fallback as
    {!latest_json}. [diagnosis] preserves a strict read failure, even if
    the fallback found a row. Only strict reads can establish a current
    operator action. Checking the result does not force the lane decoder. *)
val observe_latest : Workspace.config -> string -> latest_observation

(** Newest parsed receipt row of [keeper_name]. Malformed JSON rows are
    skipped, as {!latest_json} skips them: both take the store's kept fact, so
    they answer from one row. A store the strict read refuses is
    [Receipt_store_unreadable]. *)
val read_latest_receipt : Workspace.config -> string -> latest_receipt_reading
val latest_json_by_keeper : Workspace.config -> string list -> (string * Yojson.Safe.t) list
