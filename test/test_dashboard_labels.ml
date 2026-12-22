module Types = Masc_domain

(** Dashboard Labels unit tests *)

module Lib = Masc

(* ===== Agent Status Translation ===== *)

let make_timestamp_pair seconds_ago =
  let observed = "2026-01-01T00:00:00Z" in
  let start = Option.get (Dashboard_labels.parse_iso_timestamp observed) in
  start +. seconds_ago, observed

let with_dashboard_label_thresholds ?quiet ?stuck f =
  let set_or_fail param value =
    match Runtime_params.set param value with
    | Ok () -> ()
    | Error msg -> Alcotest.fail msg
  in
  Fun.protect
    ~finally:(fun () ->
      Option.iter
        (fun _ ->
          Runtime_params.clear
            Lib.Runtime_settings.dashboard_agent_quiet_threshold_sec)
        quiet;
      Option.iter
        (fun _ ->
          Runtime_params.clear
            Lib.Runtime_settings.dashboard_agent_stuck_threshold_sec)
        stuck)
    (fun () ->
      Option.iter
        (set_or_fail Lib.Runtime_settings.dashboard_agent_quiet_threshold_sec)
        quiet;
      Option.iter
        (set_or_fail Lib.Runtime_settings.dashboard_agent_stuck_threshold_sec)
        stuck;
      f ())

let test_working_agent () =
  let (now, recent_iso) = make_timestamp_pair 60.0 in
  let result =
    Dashboard_labels.translate_agent_status ~now Masc_domain.Active recent_iso
  in
  Alcotest.(check string) "active+recent = working" "working" result

let test_quiet_threshold_override () =
  with_dashboard_label_thresholds ~quiet:30.0 ~stuck:900.0 @@ fun () ->
  let (now, quiet_iso) = make_timestamp_pair 60.0 in
  let result =
    Dashboard_labels.translate_agent_status ~now Masc_domain.Active quiet_iso
  in
  Alcotest.(check bool) "override surfaces quiet warning" true
    (try
       ignore (Str.search_forward (Str.regexp_string "quiet") result 0);
       true
     with Not_found -> false)

let test_stuck_agent () =
  let (now, old_iso) = make_timestamp_pair 1200.0 in (* 20 minutes ago *)
  let result =
    Dashboard_labels.translate_agent_status ~now Masc_domain.Active old_iso
  in
  Alcotest.(check bool) "stuck agent contains STUCK" true
    (try
       ignore (Str.search_forward (Str.regexp_string "STUCK") result 0);
       true
     with Not_found -> false)

let test_stuck_threshold_override () =
  with_dashboard_label_thresholds ~quiet:300.0 ~stuck:60.0 @@ fun () ->
  let (now, stuck_iso) = make_timestamp_pair 120.0 in
  let result =
    Dashboard_labels.translate_agent_status ~now Masc_domain.Busy stuck_iso
  in
  Alcotest.(check bool) "override surfaces stuck warning" true
    (try
       ignore (Str.search_forward (Str.regexp_string "STUCK") result 0);
       true
     with Not_found -> false)

let test_parse_iso_timestamp_matches_canonical_utc () =
  let ts = "2026-04-08T12:38:15Z" in
  match
    Dashboard_labels.parse_iso_timestamp ts,
    Masc_domain.parse_iso8601_opt ts
  with
  | Some actual, Some expected ->
      Alcotest.(check bool) "dashboard parser matches canonical UTC parser" true
        (abs_float (actual -. expected) < 0.001)
  | _ -> Alcotest.fail "expected both parsers to accept UTC timestamp"

let test_parse_iso_timestamp_fractional_utc_normalizes () =
  let ts = "2026-04-08T12:38:15.123Z" in
  match
    Dashboard_labels.parse_iso_timestamp ts,
    Masc_domain.parse_iso8601_opt "2026-04-08T12:38:15Z"
  with
  | Some actual, Some expected ->
      Alcotest.(check bool) "fractional UTC keeps sub-second precision" true
        (abs_float (actual -. (expected +. 0.123)) < 0.001)
  | _ ->
      Alcotest.fail
        "expected dashboard parser to preserve fractional UTC timestamp"

let test_parse_iso_timestamp_offset_matches_utc () =
  let ts = "2026-04-08T21:38:15+09:00" in
  match
    Dashboard_labels.parse_iso_timestamp ts,
    Masc_domain.parse_iso8601_opt "2026-04-08T12:38:15Z"
  with
  | Some actual, Some expected ->
      Alcotest.(check bool) "numeric offset normalizes to UTC" true
        (abs_float (actual -. expected) < 0.001)
  | _ -> Alcotest.fail "expected dashboard parser to accept timezone offsets"

let test_parse_iso_timestamp_fractional_offset_matches_utc () =
  let ts = "2026-04-08T21:38:15.250+09:00" in
  match
    Dashboard_labels.parse_iso_timestamp ts,
    Masc_domain.parse_iso8601_opt "2026-04-08T12:38:15Z"
  with
  | Some actual, Some expected ->
      Alcotest.(check bool) "fractional offset keeps sub-second precision" true
        (abs_float (actual -. (expected +. 0.250)) < 0.001)
  | _ ->
      Alcotest.fail
        "expected dashboard parser to preserve fractional timezone offsets"

let test_parse_iso_timestamp_local_without_timezone_is_rejected () =
  let ts = "2026-04-08T12:38:15.125" in
  Alcotest.(check (option (float 0.001)))
    "bare local timestamps have no UTC meaning"
    None
    (Dashboard_labels.parse_iso_timestamp ts)

let test_parse_iso_timestamp_empty_rejected () =
  Alcotest.(check (option (float 0.001))) "empty timestamps are rejected" None
    (Dashboard_labels.parse_iso_timestamp "")

let test_parse_iso_timestamp_garbage_rejected () =
  Alcotest.(check (option (float 0.001))) "garbage timestamps are rejected" None
    (Dashboard_labels.parse_iso_timestamp "garbage")

let test_parse_iso_timestamp_partial_rejected () =
  Alcotest.(check (option (float 0.001))) "partial timestamps are rejected" None
    (Dashboard_labels.parse_iso_timestamp "2026-04-08")

let test_idle_agent () =
  let now = Unix.gettimeofday () in
  let result =
    Dashboard_labels.translate_agent_status ~now Masc_domain.Listening
      "2026-01-01T00:00:00Z"
  in
  Alcotest.(check string) "listening = idle" "idle" result

let test_offline_agent () =
  let now = Unix.gettimeofday () in
  let result =
    Dashboard_labels.translate_agent_status ~now Masc_domain.Inactive
      "2026-01-01T00:00:00Z"
  in
  Alcotest.(check string) "inactive = offline" "offline" result

(* ===== Agent Classification ===== *)

let test_classify_inactive_is_offline () =
  let now = Unix.gettimeofday () in
  let agent : Masc_domain.agent =
    {
      id = None;
      name = "test-agent";
      agent_type = "test";
      status = Masc_domain.Inactive;
      capabilities = [];
      current_task = None;
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = "2026-01-01T00:00:00Z";
      meta = None;
    }
  in
  let group = Dashboard_labels.classify_agent ~now agent in
  Alcotest.(check bool) "inactive = Offline, not Idle" true
    (Dashboard_labels.equal_agent_group group Dashboard_labels.Offline)

let test_classify_listening_is_idle () =
  let now = Unix.gettimeofday () in
  let agent : Masc_domain.agent =
    {
      id = None;
      name = "test-agent";
      agent_type = "test";
      status = Masc_domain.Listening;
      capabilities = [];
      current_task = None;
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = "2026-01-01T00:00:00Z";
      meta = None;
    }
  in
  let group = Dashboard_labels.classify_agent ~now agent in
  Alcotest.(check bool) "listening = Idle" true
    (Dashboard_labels.equal_agent_group group Dashboard_labels.Idle)

let test_classify_uses_stuck_threshold_override () =
  with_dashboard_label_thresholds ~stuck:60.0 @@ fun () ->
  let (now, stuck_iso) = make_timestamp_pair 120.0 in
  let agent : Masc_domain.agent =
    {
      id = None;
      name = "test-agent";
      agent_type = "test";
      status = Masc_domain.Active;
      capabilities = [];
      current_task = None;
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = stuck_iso;
      meta = None;
    }
  in
  let group = Dashboard_labels.classify_agent ~now agent in
  Alcotest.(check bool) "active can classify as Stuck via override" true
    (Dashboard_labels.equal_agent_group group Dashboard_labels.Stuck)

(* An agent that claims to be Active or Busy while carrying a last_seen the
   codec cannot parse has produced no liveness evidence. #9751 settled the
   direction for the missing-field case ("a corrupt record read as 'seen just
   now' satisfied every downstream liveness check"), and
   keeper_status_runtime.ml applies the same rule to the derived age. These
   pin it for the classifier: unparseable is infinitely stale, not fresh. *)
let unparseable_last_seen = "not-a-timestamp"

let test_classify_unparseable_last_seen_is_stuck () =
  let now = Unix.gettimeofday () in
  let agent : Masc_domain.agent =
    {
      id = None;
      name = "test-agent";
      agent_type = "test";
      status = Masc_domain.Active;
      capabilities = [];
      current_task = None;
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = unparseable_last_seen;
      meta = None;
    }
  in
  let group = Dashboard_labels.classify_agent ~now agent in
  Alcotest.(check bool) "active with unparseable last_seen = Stuck" true
    (Dashboard_labels.equal_agent_group group Dashboard_labels.Stuck)

let test_classify_unparseable_last_seen_busy_is_stuck () =
  let now = Unix.gettimeofday () in
  let agent : Masc_domain.agent =
    {
      id = None;
      name = "test-agent";
      agent_type = "test";
      status = Masc_domain.Busy;
      capabilities = [];
      current_task = None;
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = unparseable_last_seen;
      meta = None;
    }
  in
  let group = Dashboard_labels.classify_agent ~now agent in
  Alcotest.(check bool) "busy with unparseable last_seen = Stuck" true
    (Dashboard_labels.equal_agent_group group Dashboard_labels.Stuck)

(* Offline and Idle do not claim liveness, so an unparseable timestamp must
   not promote them out of their status-derived group. *)
let test_classify_unparseable_last_seen_keeps_offline () =
  let now = Unix.gettimeofday () in
  let agent : Masc_domain.agent =
    {
      id = None;
      name = "test-agent";
      agent_type = "test";
      status = Masc_domain.Inactive;
      capabilities = [];
      current_task = None;
      session_bound_at = "2026-01-01T00:00:00Z";
      last_seen = unparseable_last_seen;
      meta = None;
    }
  in
  let group = Dashboard_labels.classify_agent ~now agent in
  Alcotest.(check bool) "inactive stays Offline" true
    (Dashboard_labels.equal_agent_group group Dashboard_labels.Offline)

let test_translate_unparseable_last_seen_does_not_read_working () =
  let now = Unix.gettimeofday () in
  let label =
    Dashboard_labels.translate_agent_status ~now Masc_domain.Active
      unparseable_last_seen
  in
  Alcotest.(check bool) "label must not claim the agent is working" false
    (label = "working");
  Alcotest.(check bool) "label names the missing evidence" true
    (label = "STUCK (no liveness evidence)")

(* ===== Attention Items ===== *)

let test_liveness_sources () =
  with_dashboard_label_thresholds ~stuck:60. @@ fun () ->
  let now, last_seen = make_timestamp_pair 61. in
  let agent name status : Masc_domain.agent =
    { id = None; name; agent_type = "test"; status; capabilities = []; current_task = None
    ; session_bound_at = last_seen; last_seen; meta = None }
  in
  let rows =
    [ agent "member" Active, Lib.Workspace.Workspace_state
    ; agent "keeper" Listening, Lib.Workspace.Keeper_registry
    ; agent "worker" Busy, Lib.Workspace.Agent_record
    ]
  in
  let roster = Dashboard_labels.roster ~now rows in
  Alcotest.(check (list string)) "name-only sources keep their order"
    ["member"; "keeper"] roster.listed;
  Alcotest.(check (list string)) "only the recorded worker is overdue"
    ["worker"] (List.map (fun (o : Dashboard_labels.observation) -> o.agent.name) roster.stuck);
  let attention incomplete_roster =
    Dashboard_attention.collect_work ~roster ~incomplete_roster
      ~tasks:(Dashboard_attention.Current { pending_count = 1; operator_tasks = [] })
    |> List.map (fun (i : Dashboard_attention.attention_item) -> i.severity)
  in
  Alcotest.(check bool) "a roster entry does not imply idle capacity" true
    (attention false = [Dashboard_attention.Critical]);
  Alcotest.(check bool) "a missing source is visible alongside real alerts" true
    (attention true = [Dashboard_attention.Critical; Dashboard_attention.Warning])

let test_liveness_boundary () =
  with_dashboard_label_thresholds ~stuck:60. @@ fun () ->
  let now, last_seen = make_timestamp_pair 60. in
  let agent : Masc_domain.agent =
    { id = None; name = "working"; agent_type = "test"; status = Active
    ; capabilities = []; current_task = None; session_bound_at = last_seen; last_seen; meta = None }
  in
  let roster = Dashboard_labels.roster ~now [agent, Lib.Workspace.Agent_record] in
  Alcotest.(check int) "the threshold itself is not overdue" 1 (List.length roster.working);
  Alcotest.(check bool) "same classification for the individual record" true
    (Dashboard_labels.classify_agent ~now agent = Dashboard_labels.Working)

let test_attention_empty () =
  let now = Unix.gettimeofday () in
  let items =
    Dashboard_attention.collect ~now ~operator_tasks:[] []
  in
  Alcotest.(check int) "no items" 0 (List.length items)

(* A missing Keeper route does not prove that the task owner has stopped. *)
let test_attention_grades_the_operators_tasks () =
  let items =
    Dashboard_attention.detect_operator_tasks
      [ Masc.Operator_task_attention.Held_without_keeper_route
          { task_id = "task-1486"
          ; title = "abandoned browser upload"
          ; assignee = "codex-mcp-client"
          ; since = "2026-09-04T00:00:00Z"
          }
      ; Masc.Operator_task_attention.Producer_identity_ambiguous
          { task_id = "task-901"
          ; title = "verify earlier route"
          ; producer = " previous-owner "
          ; since = "2026-09-05T00:00:00Z"
          }
      ; Masc.Operator_task_attention.Producer_record_unreadable
          { task_id = "task-900"
          ; title = "keeper repair task"
          ; producer = "half-written-keeper"
          ; since = "2026-09-05T00:00:00Z"
          ; detail = "this binary does not decode it"
          }
      ]
  in
  let severity =
    Alcotest.testable
      (fun ppf (severity : Dashboard_attention.severity) ->
         Format.pp_print_string ppf
           (match severity with
            | Critical -> "Critical"
            | Warning -> "Warning"
            | Info -> "Info"))
      ( = )
  in
  Alcotest.(check (list severity)) "route observations do not prove a critical abandoned task"
    [ Dashboard_attention.Warning; Dashboard_attention.Warning; Dashboard_attention.Warning ]
    (List.map (fun (item : Dashboard_attention.attention_item) -> item.severity) items)

(* Neighbouring items that share a suggested action list it once, after the run. *)
let test_attention_lists_a_shared_action_once () =
  let item severity summary suggested_tool : Dashboard_attention.attention_item =
    { severity; summary; suggested_tool }
  in
  Alcotest.(check (list string)) "runs, a single item and a repeated action after another"
    [ "[!] stuck a"
    ; "[!] stuck b"
    ; "    -> masc_agent_timeline (2 items above)"
    ; "[~] held 1"
    ; "[~] held 2"
    ; "[~] held 3"
    ; "    -> inspect (3 items above)"
    ; "[~] lone"
    ; "    -> recover"
    ; "[!] stuck c"
    ; "    -> masc_agent_timeline"
    ]
    (Dashboard_attention.format_items
       [ item Critical "stuck a" "masc_agent_timeline"
       ; item Critical "stuck b" "masc_agent_timeline"
       ; item Warning "held 1" "inspect"
       ; item Warning "held 2" "inspect"
       ; item Warning "held 3" "inspect"
       ; item Warning "lone" "recover"
       ; item Critical "stuck c" "masc_agent_timeline"
       ])

let test_attention_compact_empty () =
  let result = Dashboard_attention.compact_summary [] in
  Alcotest.(check string) "no action" "No action needed" result

(* Every severity that has an item is named, so the counts in parentheses add
   up to the total. Items graded [Info] alone used to leave them empty. *)
let test_attention_compact_names_every_severity () =
  let item severity : Dashboard_attention.attention_item =
    { severity; summary = "row"; suggested_tool = "step" }
  in
  Alcotest.(check string) "info items alone" "2 items (2 info)"
    (Dashboard_attention.compact_summary [ item Info; item Info ]);
  Alcotest.(check string) "one of each, most severe first"
    "3 items (1 critical, 1 warning, 1 info)"
    (Dashboard_attention.compact_summary [ item Info; item Critical; item Warning ]);
  Alcotest.(check string) "a single item" "1 item (1 warning)"
    (Dashboard_attention.compact_summary [ item Warning ])

(* The list does not know whether the review of a submission is running, so
   the row is not graded as a warning. *)
let test_attention_grades_a_submission_awaiting_a_verdict_as_info () =
  match
    Dashboard_attention.detect_operator_tasks
      [ Masc.Operator_task_attention.Awaiting_verdict
          { task_id = "task-77"
          ; title = "work submitted as finished"
          ; producer = "edgar.a.poe"
          ; since = "2026-09-06T00:00:00Z"
          }
      ]
  with
  | [ ({ severity = Info; _ } : Dashboard_attention.attention_item) ] -> ()
  | _ -> Alcotest.fail "a submission awaiting a verdict is one Info item"

(* ===== Test Suite ===== *)

let () =
  Alcotest.run "Dashboard Labels"
    [
      ( "Agent Status",
        [
          ("working agent", `Quick, test_working_agent);
          ("agent liveness sources", `Quick, test_liveness_sources);
          ("agent liveness threshold", `Quick, test_liveness_boundary);
          ("quiet threshold override", `Quick, test_quiet_threshold_override);
          ("stuck agent", `Quick, test_stuck_agent);
          ("stuck threshold override", `Quick, test_stuck_threshold_override);
          ("utc parser matches canonical", `Quick, test_parse_iso_timestamp_matches_canonical_utc);
          ("fractional utc normalizes", `Quick, test_parse_iso_timestamp_fractional_utc_normalizes);
          ("numeric offset normalizes", `Quick, test_parse_iso_timestamp_offset_matches_utc);
          ("fractional offset normalizes", `Quick,
            test_parse_iso_timestamp_fractional_offset_matches_utc);
          ("bare local timestamp rejected", `Quick,
            test_parse_iso_timestamp_local_without_timezone_is_rejected);
          ("empty timestamp rejected", `Quick,
            test_parse_iso_timestamp_empty_rejected);
          ("garbage timestamp rejected", `Quick,
            test_parse_iso_timestamp_garbage_rejected);
          ("partial timestamp rejected", `Quick,
            test_parse_iso_timestamp_partial_rejected);
          ("idle agent", `Quick, test_idle_agent);
          ("offline agent", `Quick, test_offline_agent);
        ] );
      ( "Agent Classification",
        [
          ("inactive is Offline", `Quick, test_classify_inactive_is_offline);
          ("listening is Idle", `Quick, test_classify_listening_is_idle);
          ("stuck override applied", `Quick, test_classify_uses_stuck_threshold_override);
          ( "unparseable last_seen (active) is Stuck"
          , `Quick, test_classify_unparseable_last_seen_is_stuck );
          ( "unparseable last_seen (busy) is Stuck"
          , `Quick, test_classify_unparseable_last_seen_busy_is_stuck );
          ( "unparseable last_seen keeps Offline"
          , `Quick, test_classify_unparseable_last_seen_keeps_offline );
          ( "unparseable last_seen label does not read working"
          , `Quick, test_translate_unparseable_last_seen_does_not_read_working );
        ] );
      ( "Attention",
        [
          ("empty attention", `Quick, test_attention_empty);
          ("attention grades the operator's tasks", `Quick,
           test_attention_grades_the_operators_tasks);
          ("a shared action is listed once", `Quick, test_attention_lists_a_shared_action_once);
          ("compact empty", `Quick, test_attention_compact_empty);
          ("compact names every severity", `Quick, test_attention_compact_names_every_severity);
          ("a submission awaiting a verdict is info", `Quick,
           test_attention_grades_a_submission_awaiting_a_verdict_as_info);
        ] );
    ]
