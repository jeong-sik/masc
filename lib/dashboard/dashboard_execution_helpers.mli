(** Dashboard_execution_helpers — JSON envelope helpers,
    per-entity context records, the agent identity emoji,
    and tone/severity utilities for the execution
    dashboard pipeline.

    {b Runtime chain}: sister modules
    ({!Dashboard_execution_builders}, {!Dashboard_execution}) do
    [include Dashboard_execution_helpers] in their .ml +
    .mli, so this boundary's surface flows through to
    every dashboard execution consumer.  Plus dotted
    callers ({!agent_emoji} from [server_dashboard_http_core_entities]).

    External surface is limited to the records and helpers consumed by the
    current execution projection. *)

(** {1 Tone} *)

type tone = Dashboard_utils.tone =
  | Tone_ok
  | Tone_warn
  | Tone_bad
(** Severity tone re-export from {!Dashboard_utils.tone}.
    Type-equality preserves so every runtime consumer can use
    the same constructors regardless of which alias they reach
    them through. *)


(** {1 Per-entity context records} *)

type operation_context = {
  operation_id : string;
  severity : tone;
  last_seen_ts : float;
  json : Yojson.Safe.t;
}

type worker_context = {
  tone_rank : int;
  last_signal_ts : float;
  json : Yojson.Safe.t;
}

type continuity_context = {
  tone_rank : int;
  last_signal_ts : float;
  json : Yojson.Safe.t;
}

(** {1 Agent identity} *)

val agent_emoji : string
(** The identity emoji every agent shows on dashboard surfaces. *)

(** {1 JSON envelope helpers} *)

val member_assoc : string -> Yojson.Safe.t -> Yojson.Safe.t
val string_field : ?default:string -> string -> Yojson.Safe.t -> string
val string_list_of_field : string -> Yojson.Safe.t -> string list

(** {1 Misc helpers} *)

val option_or_else : (unit -> 'a option) -> 'a option -> 'a option
val take : int -> 'a list -> 'a list
val latest_iso_timestamp : string option list -> string option
val compact_text : ?max_len:int -> string -> string
val cap_string_list : ?limit:int -> string list -> string list

(** {1 Handoff envelope} *)

val handoff_json :
  surface:string ->
  ?command_surface:string ->
  ?operation_id:string ->
  label:string ->
  target_type:string ->
  target_id:string ->
  focus_kind:string ->
  unit ->
  Yojson.Safe.t
