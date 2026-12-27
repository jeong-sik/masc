open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let dashboard_shell_path = Dashboard_shell_graphql_query.get_path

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
  groups : shell_group list;
}

let shell_nonneg_int ~field value =
  if value < 0 then
    Error (Printf.sprintf "field %S must be >= 0, got %d" field value)
  else Ok value

let shell_opt_nonblank = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let shell_opt_observed_int ~observed_at = function
  | None -> Observed.absent
  | Some n -> Observed.known ~observed_at n

let shell_opt_observed_float ~observed_at ~field = function
  | None -> Ok Observed.absent
  | Some f when Float.is_finite f -> Ok (Observed.known ~observed_at f)
  | Some _ -> Error (Printf.sprintf "field %S must be a finite number" field)

let decode_dashboard_shell_scorecard ~observed_at
    (sc : Dashboard_shell_graphql_t.dashboard_shell_scorecard) =
  let* cost_24h_usd =
    shell_opt_observed_float ~observed_at
      ~field:"dashboardShell.scorecard24h.cost24hUsd" sc.cost_24h_usd
  in
  Ok
    {
      tasks_done_24h = shell_opt_observed_int ~observed_at sc.tasks_done_24h;
      tasks_done_total = shell_opt_observed_int ~observed_at sc.tasks_done_total;
      tasks_in_progress = shell_opt_observed_int ~observed_at sc.tasks_in_progress;
      tasks_claimed = shell_opt_observed_int ~observed_at sc.tasks_claimed;
      tasks_awaiting_verification =
        shell_opt_observed_int ~observed_at sc.tasks_awaiting_verification;
      tasks_todo = shell_opt_observed_int ~observed_at sc.tasks_todo;
      tasks_cancelled = shell_opt_observed_int ~observed_at sc.tasks_cancelled;
      verifications_passed_24h =
        shell_opt_observed_int ~observed_at sc.verifications_passed_24h;
      verifications_rejected_24h =
        shell_opt_observed_int ~observed_at sc.verifications_rejected_24h;
      board_posts_24h = shell_opt_observed_int ~observed_at sc.board_posts_24h;
      turns_24h = shell_opt_observed_int ~observed_at sc.turns_24h;
      cost_24h_usd;
    }

let decode_dashboard_shell_group
    (g : Dashboard_shell_graphql_t.dashboard_shell_group) =
  let* group =
    match g.group with
    | None -> Ok None
    | Some raw ->
        let trimmed = String.trim raw in
        if String.equal trimmed "" then
          Error "field \"dashboardShell.groups[].group\" must not be blank"
        else Ok (Some trimmed)
  in
  let* keeper_count =
    shell_nonneg_int ~field:"dashboardShell.groups[].keeperCount" g.keeper_count
  in
  Ok { group; keeper_count; keepers = g.keepers }

let decode_dashboard_shell ~observed_at json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Dashboard_shell_graphql_t.query_root) =
    try
      Ok
        (Dashboard_shell_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("dashboardShell GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("dashboardShell GraphQL JSON error: " ^ msg)
  in
  let shell = root.Dashboard_shell_graphql_t.dashboard_shell in
  let* generated_at_ts = parse_rfc3339_unix shell.generated_at in
  let project = shell_opt_nonblank (Some shell.status.project) in
  let version = shell_opt_nonblank shell.status.version in
  let* scorecard_24h =
    decode_dashboard_shell_scorecard ~observed_at shell.scorecard_24h
  in
  let tasks_done_24h_by_assignee =
    Option.map
      (List.map
         (fun (row : Dashboard_shell_graphql_t.dashboard_shell_assignee_tasks) ->
           (row.assignee_name, row.done_24h)))
      shell.scorecard_24h.tasks_done_24h_by_assignee
  in
  let* groups =
    decode_list "dashboardShell.groups" decode_dashboard_shell_group shell.groups
  in
  Ok
    {
      generated_at_unix = Some generated_at_ts;
      project;
      version;
      scorecard_24h;
      tasks_done_24h_by_assignee;
      groups;
    }
