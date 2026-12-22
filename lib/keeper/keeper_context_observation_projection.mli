(** Current Keeper context-observation wire projection. *)

type context_provenance =
  | Provenance_measured
  | Provenance_estimated
  | Provenance_unavailable

val context_provenance_to_string : context_provenance -> string
(** Wire string for {!context_provenance}: ["measured"], ["estimated"], or
    ["unavailable"]. *)

val missing_context_fields :
  unit ->
  (string * Yojson.Safe.t) list
(** Null context fields plus the typed missing-measurement reason. Checkpoint inventory
    is a separate endpoint and is not loaded by fleet context observation. *)

(** The newest TurnRecord read as a measurement, or as the typed absence its
    diagnostic writes (the closed reason set listed at {!context_fields}). *)
type unobserved = {
  provenance : context_provenance;
  estimated_ratio : Finite_float.t option;
  reason : string;
  usage_scope : string option;
  raw_input_tokens : int option;
  context_window : int option;
}

type reading =
  | Context_unobserved of unobserved
  | Context_observed of Turn_record.t

val fields_of_reading : reading -> (string * Yojson.Safe.t) list
(** The row fields {!context_fields} describes, written from one reading. *)

(** The top-level values of {!fields_of_reading} and the [observed_at] and
    [absolute_turn] of its nested ["context"] object. *)
type view = {
  ratio : float option;
  tokens : int option;
  maximum : int option;
  source : string option;
  view_provenance : context_provenance;
  view_estimated_ratio : float option;
  unavailable_reason : string option;
  observed_at : string option;
  absolute_turn : int option;
}

val view : reading -> view

type context_observation = {
  reading : reading;
  completeness : Dashboard_projection_read.completeness;
}

val context_observation :
  config:Workspace.config -> keeper_name:string -> current_trace_id:string ->
  context_observation
(** One strict TurnRecord tail read supplies both the original context fields
    and its typed completeness. A storage/listing read failure is [Partial];
    the other typed non-measurements retain their original absence semantics.
    No elapsed-time deadline or second store read is introduced. *)

val context_fields :
  config:Workspace.config ->
  keeper_name:string ->
  current_trace_id:string ->
  (string * Yojson.Safe.t) list
(** The fields of {!context_observation}, for display consumers. Context
    occupancy is projected from the keeper's newest TurnRecord,
    the measurement SSOT: [context_tokens] is the
    provider-reported prompt total of the last completed turn with explicit
    [Measured_request] provenance, or the context an ACP agent counted its
    session holding after that turn ([Agent_held_context]). Estimates and
    absent provenance keep their
    raw count only in the typed unavailability diagnostic,
    [context_max] its provider-reported usable window (or the configured
    request window if the provider did not report one), and
    the nested ["context"] object carries provenance ([turn_ref],
    [observed_at], [request_body_bytes]).

    Observation-only: no runtime consumer may derive request-admission
    decisions from these fields; dashboard triage surfaces
    (bands, ordering, health counts) render them. It reads only the
    dated-JSONL tail (one strict line), never checkpoints. Absence stays
    typed via [context_metrics_unavailable] with a closed reason set:
    [context_measurement_missing] (no record),
    [turn_record_undecodable] (newest line is not valid JSON or rejects
    the strict codec, warn-logged),
    [turn_record_read_failed] (store IO or listing failed, warn-logged),
    [turn_record_without_usage] (turn completed without provider usage),
    [turn_record_trace_mismatch] (newest row belongs to a previous trace
    identity — a reseeded keeper stays typed-absent until its first
    completed turn),
    [conversation_cumulative_usage] (only conversation-wide usage is available),
    [turn_total_usage] (usage is summed across a client turn),
    [usage_scope_unavailable] (the recorded usage has no known scope),
    [context_input_estimate] (the count estimates the context, not a dispatched request),
    [input_provenance_unavailable] (the record does not say what the count measured),
    [context_tokens_exceed_window] (reported per-request input exceeds the
    reported/configured window). These usage diagnostics carry [usage_scope] and any
    available [raw_input_tokens]/[context_window] evidence; no occupancy is
    inferred from that evidence. *)

val last_turn_usage_json_of_meta :
  Keeper_meta_contract.keeper_meta -> Yojson.Safe.t
(** Provider-reported usage from the latest successful usage observation.
    Its timestamp is independent from [last_turn_ts], which also advances on
    failed turns. *)


val last_turn_usage_json :
  base_path:string ->
  Keeper_meta_contract.keeper_meta ->
  Yojson.Safe.t
(** Process-local provider usage for the same persisted Keeper identity.
    Persisted token counters are never promoted when the live registry has no
    typed observation. *)
