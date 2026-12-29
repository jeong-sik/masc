open Masc_tui_core
open Json_decode_fields
open Wire_common
open Result.Syntax

let dashboard_shell_path = Dashboard_shell_graphql_query.get_path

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

let decode_turns ~observed_at total (coverage : turn_coverage option) =
  let invalid = Error "dashboardShell.scorecard24h inconsistent turn coverage" in
  match coverage with
  | None -> if Option.is_none total then Ok Observed.absent else invalid
  | Some c ->
      let measured =
        match c.observed_turns, c.latest_known_since with
        | Some turns, Some since ->
            c.observed_keepers > 0 && turns >= 0 && Float.is_finite since
            && since <= c.as_of
            && Bool.equal (since <= c.window_start) (c.complete_keepers = c.observed_keepers)
        | None, None -> c.observed_keepers = 0
        | Some _, None | None, Some _ -> false
      in
      let expected =
        if c.target_keepers = c.complete_keepers then c.observed_turns else None
      in
      let series_agrees =
        match total, c.slot_turns with
        | None, None -> true
        | Some n, Some slots ->
            List.length slots = Wire_turn_pulse.pulse_window_slots_24h
            && List.for_all (fun v -> v >= 0 && v <= n) slots
            && List.fold_left (+) 0 slots = n
        | None, Some _ | Some _, None -> false
      in
      if Float.is_finite c.as_of && Float.is_finite c.window_start
         && c.window_start <= c.as_of && c.invalid_declarations >= 0
         && c.complete_keepers >= 0 && c.complete_keepers <= c.observed_keepers
         && c.observed_keepers + c.invalid_declarations <= c.target_keepers
         && measured && series_agrees && Option.equal Int.equal total expected
      then Ok (Observed.known ~observed_at c)
      else invalid

let decode_dashboard_shell_scorecard ~observed_at
    (sc : Dashboard_shell_graphql_t.dashboard_shell_scorecard) =
  let* turns_coverage = decode_turns ~observed_at sc.turns_24h sc.turns_24h_coverage in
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
      turns_coverage;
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
          Error "field \"dashboardShell.keeperDirectory.groups[].group\" must not be blank"
        else Ok (Some trimmed)
  in
  let* keeper_count =
    shell_nonneg_int ~field:"dashboardShell.keeperDirectory.groups[].keeperCount" g.keeper_count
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
    match shell.keeper_directory with
    | None when Observed.is_value scorecard_24h.turns_coverage ->
        Error "turn coverage requires a readable Keeper directory"
    | None -> Ok None
    | Some directory ->
        Result.map Option.some
          (decode_list "dashboardShell.keeperDirectory.groups" decode_dashboard_shell_group directory.groups)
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
