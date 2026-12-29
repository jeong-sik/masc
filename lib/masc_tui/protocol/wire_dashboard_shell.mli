(** Dashboard shell wire codecs: the workspace, its counts, and the last day's scorecard. *)

open Masc_tui_core

val dashboard_shell_path : string
(** [GET /graphql] path of [Query.dashboardShell]. *)

type turn_coverage = Dashboard_shell_graphql_t.dashboard_shell_turn_coverage = {
  as_of : float;
  window_start : float;
  target_keepers : int;
  invalid_declarations : int;
  observed_keepers : int;
  complete_keepers : int;
  latest_known_since : float option;
  observed_turns : int option;
  slot_turns : int list option;
}

type daily_scorecard = {
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  tasks_claimed : int Observed.t;
  tasks_awaiting_verification : int Observed.t;
  tasks_todo : int Observed.t;
  tasks_cancelled : int Observed.t;
  verifications_passed_24h : int Observed.t;
  verifications_rejected_24h : int Observed.t;
  board_posts_24h : int Observed.t;
  turns_24h : int Observed.t;
  turns_coverage : turn_coverage Observed.t;
  cost_24h_usd : float Observed.t;
}

type shell_group = {
  group : string option;
  keeper_count : int;
  keepers : string list;
}

type dashboard_shell = {
  generated_at_unix : float option;
  project : string option;
  version : string option;
  scorecard_24h : daily_scorecard;
  tasks_done_24h_by_assignee : (string * int) list option;
  groups : shell_group list option;
  (** [None] means the declaration directory could not be read. *)
}

val decode_dashboard_shell :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (dashboard_shell, string) result
(** Decode a GraphQL [Query.dashboardShell] response ([status],
    [scorecard24h], [keeperDirectory]) via {!Planning_graphql_normalize} and
    {!Dashboard_shell_graphql_j}. A number the server could not count is
    unreported. *)
