open Masc_tui_core
open Json_decode_fields
open Wire_common

type path_rest_status =
  | Path_rest_resting
  | Path_rest_other of string

let classify_path_rest_status s =
  match String.lowercase_ascii (String.trim s) with
  | "resting" -> Path_rest_resting
  | other -> Path_rest_other other

type keeper_phase_kind =
  | Phase_paused
  | Phase_stopped
  | Phase_offline
  | Phase_other of string

let classify_keeper_phase s =
  match String.lowercase_ascii (String.trim s) with
  | "paused" -> Phase_paused
  | "stopped" -> Phase_stopped
  | "offline" -> Phase_offline
  | other -> Phase_other other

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

let operator_disposition_of_string raw =
  let trimmed = String.trim raw in
  match String.lowercase_ascii trimmed with
  | "" | "pass" -> Disp_pass
  | "skipped" -> Disp_skipped
  | "user_cancelled" -> Disp_user_cancelled
  | _ -> Disp_actionable trimmed

type next_action_kind =
  | Action_none
  | Action_direct_message
  | Action_other of string

let next_action_of_string raw =
  let trimmed = String.trim raw in
  match String.lowercase_ascii trimmed with
  | "" | "none" -> Action_none
  | "direct_message" -> Action_direct_message
  | _ -> Action_other trimmed

type turn_failure_streak = { count : int; since_unix : float option }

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
  runtime_path_rest : runtime_path_rest option;
  lane_failures : lane_walk_failure list;
  operator_disposition : operator_disposition option;
  operator_disposition_reason : string option;
}

let empty_keeper_diagnostics =
  {
    phase = None;
    failing_since_unix = None;
    turn_failure_streak = None;
    next_action = None;
    last_failure_cause = None;
    last_failure_at_unix = None;
    runtime_blocker_summary = None;
    runtime_blocker_signature = None;
    boot_refusal = None;
    runtime_path_rest = None;
    lane_failures = [];
    operator_disposition = None;
    operator_disposition_reason = None;
  }

let parse_lane_observation_opt raw_opt =
  match Option.bind raw_opt gql_nonblank_opt with
  | None -> None
  | Some s -> (
      match Yojson.Safe.from_string s with
      | `Assoc _ as obj -> Some obj
      | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
          None
      | exception Yojson.Json_error _ -> None)

let decode_lane_turn_count_from_obs ~observed_at obs_opt =
  match obs_opt with
  | None -> Observed.unreported
  | Some obs -> (
      match optional_object_field obs "turn" with
      | Error _ | Ok None -> Observed.unreported
      | Ok (Some turn_obj) -> (
          match optional_int_field turn_obj "turn_count" with
          | Ok (Some n) when n >= 0 -> Observed.known ~observed_at n
          | Ok (Some _) | Ok None | Error _ -> Observed.unreported))

let opt_str obj field =
  match optional_nonblank_string obj field with
  | Ok s -> s
  | Error _ -> None

let finite_float_opt = function
  | Some f when Float.is_finite f -> Some f
  | Some _ | None -> None

let extract_lane_failures_from_obs obs_opt =
  let fault_of_json = function
    | `Assoc _ as f -> (
        match (opt_str f "kind", opt_str f "fact") with
        | Some "binding", Some fact -> Some fact
        | Some kind, _ -> Some kind
        | None, _ -> None)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        None
  in
  let decode_one fobj =
    match opt_str fobj "runtime_id" with
    | None -> None
    | Some runtime_id ->
        let attempt =
          match optional_int_field fobj "attempt" with
          | Ok (Some n) -> n
          | Ok None | Error _ -> 0
        in
        let dispatch = Option.value (opt_str fobj "dispatch") ~default:"" in
        let summary =
          match opt_str fobj "summary" with
          | Some s -> s
          | None -> (
              match optional_object_field fobj "failure" with
              | Ok (Some fail_obj) ->
                  Option.value (opt_str fail_obj "summary")
                    ~default:
                      (Option.value (opt_str fail_obj "kind")
                         ~default:"candidate failed")
              | Ok None | Error _ -> "candidate failed")
        in
        let api_candidate_fault =
          fault_of_json (member "api_candidate_fault" fobj)
        in
        Some { attempt; runtime_id; dispatch; summary; api_candidate_fault }
  in
  match obs_opt with
  | Some obs ->
      let ev =
        match optional_object_field obs "evidence" with
        | Ok (Some ev) -> ev
        | Ok None | Error _ -> obs
      in
      let from_failures =
        match optional_list_field ev "failures" with
        | Ok xs -> List.filter_map decode_one xs
        | Error _ -> []
      in
      let from_terminal =
        match optional_object_field ev "terminal" with
        | Ok (Some term)
          when Option.equal String.equal (opt_str term "kind") (Some "candidate") -> (
            match decode_one term with
            | Some t ->
                let dup =
                  List.exists
                    (fun (x : lane_walk_failure) ->
                      String.equal x.runtime_id t.runtime_id
                      && Int.equal x.attempt t.attempt)
                    from_failures
                in
                if dup then [] else [ t ]
            | None -> [])
        | Ok (Some _) | Ok None | Error _ -> []
      in
      from_failures @ from_terminal
  | None -> []

let extract_gql_keeper_diagnostics
    (row : Keepers_roster_graphql_t.keeper_roster_ready) =
  let last_failure_cause, last_failure_at_unix =
    match row.last_failure with
    | Some lf ->
        (gql_nonblank_opt lf.failure_cause, finite_float_opt lf.failure_at_unix)
    | None -> (None, None)
  in
  let turn_failure_streak =
    match row.turn_failure_streak with
    | Some { streak_count; streak_since } when streak_count > 0 ->
        Some { count = streak_count; since_unix = finite_float_opt streak_since }
    | Some _ | None -> None
  in
  let runtime_path_rest =
    match Option.bind row.runtime_path_rest.path_rest_runtime_id gql_nonblank_opt with
    | None -> None
    | Some runtime_id ->
        let shown status =
          Some
            {
              status;
              runtime_id;
              release_at_unix = finite_float_opt row.runtime_path_rest.release_at;
              release_basis =
                Option.bind row.runtime_path_rest.release_basis gql_nonblank_opt;
            }
        in
        (match row.runtime_path_rest.path_rest_status with
         | Keepers_roster_graphql_t.Path_rest_serving -> shown "serving"
         | Keepers_roster_graphql_t.Path_rest_resting -> shown "resting"
         | Keepers_roster_graphql_t.Path_rest_unassigned
         | Keepers_roster_graphql_t.Path_rest_not_loaded -> None)
  in
  let obs_opt = parse_lane_observation_opt row.runtime_lane_observation_json in
  let d =
    {
      phase = gql_nonblank_opt row.phase;
      failing_since_unix = finite_float_opt row.failing_since;
      turn_failure_streak;
      next_action =
        Option.map next_action_of_string
          (Option.bind row.next_action gql_nonblank_opt);
      last_failure_cause;
      last_failure_at_unix;
      runtime_blocker_summary =
        Option.bind row.runtime_blocker_summary gql_nonblank_opt;
      runtime_blocker_signature =
        Option.bind row.runtime_blocker_signature gql_nonblank_opt;
      boot_refusal = Option.bind row.boot_refusal gql_nonblank_opt;
      runtime_path_rest;
      lane_failures = extract_lane_failures_from_obs obs_opt;
      operator_disposition =
        Option.map operator_disposition_of_string
          (Option.bind row.operator_disposition gql_nonblank_opt);
      operator_disposition_reason =
        Option.bind row.operator_disposition_reason gql_nonblank_opt;
    }
  in
  if
    Option.is_some d.phase
    || Option.is_some d.failing_since_unix
    || Option.is_some d.turn_failure_streak
    || Option.is_some d.next_action
    || Option.is_some d.last_failure_cause
    || Option.is_some d.runtime_blocker_summary
    || Option.is_some d.boot_refusal
    || Option.is_some d.runtime_path_rest
    || d.lane_failures <> []
    || Option.is_some d.operator_disposition
  then Some d
  else None
