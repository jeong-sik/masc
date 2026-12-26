(** Keeper diagnostics wire codecs: why a Keeper fails, rests, or waits for a person. *)

type path_rest_status =
  | Path_rest_resting
  | Path_rest_other of string

val classify_path_rest_status : string -> path_rest_status

type keeper_phase_kind =
  | Phase_paused
  | Phase_stopped
  | Phase_offline
  | Phase_other of string

val classify_keeper_phase : string -> keeper_phase_kind

type runtime_path_rest = {
  status : string;
  runtime_id : string;
  release_at_unix : float option;
  release_basis : string option;
}

type lane_walk_failure = {
  attempt : int;
  runtime_id : string;
  dispatch : string;
  summary : string;
  api_candidate_fault : string option;
}

type operator_disposition =
  | Disp_pass
  | Disp_skipped
  | Disp_user_cancelled
  | Disp_actionable of string

val operator_disposition_of_string : string -> operator_disposition

type next_action_kind =
  | Action_none
  | Action_direct_message
  | Action_other of string

val next_action_of_string : string -> next_action_kind

type turn_failure_streak = { count : int; since_unix : float option }
(** The run of failed turns behind a failing keeper. The server's durable
    store keeps [count] and not the start, so [since_unix] is [None] for a
    streak restored when the keeper was registered again, after a server or
    keeper restart. [failing_since] is a different reading: it also takes a
    heartbeat failure's start. *)

type keeper_diagnostics = {
  phase : string option;
  failing_since_unix : float option;
  turn_failure_streak : turn_failure_streak option;
  next_action : next_action_kind option;
  last_failure_cause : string option;
  last_failure_at_unix : float option;
  runtime_blocker_summary : string option;
  runtime_blocker_signature : string option;
  boot_refusal : string option;
      (** Why the server refused to start the keeper. [None] while it runs and
          while it is off on purpose. *)
  runtime_path_rest : runtime_path_rest option;
  lane_failures : lane_walk_failure list;
  operator_disposition : operator_disposition option;
  operator_disposition_reason : string option;
}

val empty_keeper_diagnostics : keeper_diagnostics

val parse_lane_observation_opt : string option -> [> `Assoc of (string * Yojson.Safe.t) list ] option

val decode_lane_turn_count_from_obs : observed_at:Masc_tui_core.Clock.Mono.t -> Yojson.Safe.t option -> int Masc_tui_core.Observed.t

val extract_gql_keeper_diagnostics : Keepers_roster_graphql_t.keeper_roster_ready -> keeper_diagnostics option
