module Lib = Masc

open Alcotest

(* Activity_graph may namespace an entity as [keeper:<name>]. Chat rows
   belong to the Keeper name used by the chat store. *)

let test_dir () =
  let tmp = Filename.temp_file "masc_timeline_build" "" in
  Sys.remove tmp;
  Unix.mkdir tmp 0o755;
  tmp

let with_config f =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () -> f (Lib.Workspace.default_config dir))

let read = function
  | Ok json -> json
  | Error error -> fail (Dated_jsonl.read_error_to_string error)

let build ?(limit = 50) config ~agent_name =
  Lib.Tool_agent_timeline.build_timeline config ~agent_name ~since_hours:24.0
    ~limit ~include_tasks:true ~include_tool_calls:true
  |> read

let summary_int json key =
  let open Yojson.Safe.Util in
  json |> member "summary" |> member key |> to_int

(* A keeper's activity is recorded under its keeper_name, and the
   timeline queried by that same name surfaces it. *)
let test_surfaces_turn_completed_for_the_keeper_name () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"agent" "testkeeper")
           ~subject:(Activity_graph.entity ~kind:"log" "turn-1")
           ~payload:(`Assoc [ ("model_used", `String "test-model") ])
           ());
      let json = build config ~agent_name:"testkeeper" in
      check int "turns_completed counts the keeper's turn" 1
        (summary_int json "turns_completed");
      check bool "total_events is non-zero" true
        (summary_int json "total_events" >= 1))

(* A turn whose actor id belongs to a different keeper must not surface for
   the queried handle. No identity field in the payload, so exclusion rests
   on the actor.id mismatch alone. *)
let test_excludes_other_keeper () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"agent" "otherkeeper")
           ~payload:(`Assoc [ ("model_used", `String "test-model") ])
           ());
      let json = build config ~agent_name:"testkeeper" in
      check int "other keeper's turn is excluded" 0
        (summary_int json "turns_completed");
      check int "no events for the queried handle" 0
        (summary_int json "total_events"))

let usage_turn config payload =
  ignore
    (Activity_graph.emit config ~kind:"keeper.turn_completed"
       ~actor:(Activity_graph.entity ~kind:"agent" "testkeeper")
       ~payload:(`Assoc payload) ())
;;

let measure summary key = Yojson.Safe.Util.(summary |> member "usage_coverage" |> member key)

let test_sums_turn_usage () =
  with_config (fun config ->
      let open Yojson.Safe.Util in
      let snapshot () = build config ~agent_name:"testkeeper" |> member "summary" in
      check bool "no readings is not a free turn" true
        (member "total_cost_usd" (snapshot ()) = `Null);
      let turn = usage_turn config in
      turn [ "input_tokens", `Int 0; "output_tokens", `Int 0; "cost_usd", `Float 0. ];
      let zero = snapshot () in
      check int "reported zero" 0 (member "total_output_tokens" zero |> to_int);
      check (float 0.) "reported zero charge" 0. (member "total_cost_usd" zero |> to_number);
      turn [ "input_tokens", `Int 10; "output_tokens", `Int 3; "cost_usd", `Float 0.5 ];
      let complete = snapshot () in
      check int "two reported outputs" 3 (member "total_output_tokens" complete |> to_int);
      check bool "complete pricing" true (measure complete "cost_usd" |> member "complete" |> to_bool);
      turn [ "input_tokens", `Int 5; "cost_usd", `Null ];
      let partial = snapshot () in
      check int "three turns counted" 3 (member "turns_completed" partial |> to_int);
      check int "input of all three turns" 15 (member "total_input_tokens" partial |> to_int);
      check bool "output subtotal is not the total" true (member "total_output_tokens" partial = `Null);
      check bool "cost subtotal is not the total" true (member "total_cost_usd" partial = `Null);
      let outputs = measure partial "output_tokens" and costs = measure partial "cost_usd" in
      check int "observed output subtotal" 3 (member "observed_sum" outputs |> to_int);
      check (float 0.) "observed cost subtotal" 0.5 (member "observed_sum" costs |> to_number);
      check int "reported cost turns" 2 (member "reported_turns" costs |> to_int);
      check int "missing cost turns" 1 (member "missing_turns" costs |> to_int);
      check bool "partial pricing" false (member "complete" costs |> to_bool);
      let newest = build ~limit:1 config ~agent_name:"testkeeper" |> member "summary" in
      check int "only the returned turn contributes" 5 (member "total_input_tokens" newest |> to_int);
      check bool "no priced turn on this page" true
        (member "observed_sum" (measure newest "cost_usd") = `Null);
      check int "one missing output" 1 (measure newest "output_tokens" |> member "missing_turns" |> to_int))
;;

let test_unusable_readings () =
  with_config (fun config ->
      let open Yojson.Safe.Util in
      let turn = usage_turn config in
      turn [ "input_tokens", `Int (-2); "output_tokens", `Float 1.5; "cost_usd", `String "free" ];
      turn [ "input_tokens", `Int 0; "output_tokens", `Int 0; "cost_usd", `Int 0
           ; "usage_trust", `String "missing" ];
      turn [ "input_tokens", `Int 9; "cost_usd", `Float 2.; "usage_trust", `String "untrusted" ];
      let summary = build config ~agent_name:"testkeeper" |> member "summary" in
      let count field key = measure summary field |> member key |> to_int in
      check int "fractional output never truncated" 1 (count "output_tokens" "invalid_turns");
      check int "negative and untrusted tokens" 2 (count "input_tokens" "invalid_turns");
      check int "missing report can't assert zero price" 1 (count "cost_usd" "missing_turns");
      check int "malformed charge" 1 (count "cost_usd" "invalid_turns");
      check int "reported independently of tokens" 1 (count "cost_usd" "reported_turns");
      check (float 0.) "known charge preserved" 2.
        (measure summary "cost_usd" |> member "observed_sum" |> to_number);
      check bool "sum still incomplete" true (member "total_cost_usd" summary = `Null);
      let latest = build ~limit:1 config ~agent_name:"testkeeper" |> member "summary" in
      check (float 0.) "complete charge" 2. (member "total_cost_usd" latest |> to_number);
      check bool "unknown input" true (member "total_input_tokens" latest = `Null));
  with_config (fun config ->
      let open Yojson.Safe.Util in
      for _ = 1 to 2 do
        usage_turn config [ "input_tokens", `Int max_int; "cost_usd", `Float 1.e308 ]
      done;
      let summary = build config ~agent_name:"testkeeper" |> member "summary" in
      List.iter (fun key ->
        let evidence = measure summary key in
        check bool "overflow reported" true (member "overflow" evidence |> to_bool);
        check int "both readings counted" 2 (member "reported_turns" evidence |> to_int);
        check bool "no wrapped subtotal" true (member "observed_sum" evidence = `Null);
        check bool "no wrapped total" true (member ("total_" ^ key) summary = `Null))
        [ "input_tokens"; "cost_usd" ])
;;

(* Exposes [dir] as well as [config] so a test can drive the chat store,
   which is keyed by [base_dir] (= dir) rather than by the config. *)
let with_dir_config f =
  let dir = test_dir () in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () -> f dir (Lib.Workspace.default_config dir))

let events_list json = Yojson.Safe.Util.(json |> member "events" |> to_list)
let ev_type e = Yojson.Safe.Util.(e |> member "type" |> to_string)

let ev_detail_str e key =
  Yojson.Safe.Util.(e |> member "detail" |> member key |> to_string)

let ev_detail_int e key =
  Yojson.Safe.Util.(e |> member "detail" |> member key |> to_int)

let with_task f =
  with_dir_config (fun dir config ->
    Masc_test_deps.with_workspace dir @@ fun () ->
    let agent_name = "alice" in
    ignore (Lib.Workspace.init config ~agent_name:(Some agent_name));
    let created = Masc_test_deps.add_task config ~title:"Timeline" ~description:"" ~priority:1 in
    f config ~agent_name ~task_id:created.task_id)
;;

let task_ok = function
  | Ok value -> value
  | Error error -> fail (Masc_domain.masc_error_to_string error)
;;

let task_rows json =
  events_list json
  |> List.filter (fun e -> String.starts_with ~prefix:"task_" (ev_type e))
;;

let task_field name json = Yojson.Safe.Util.(json |> member "task_observation" |> member name)

(* The production persistence boundary, without starting any verifier or
   notifier. Restore both callbacks even if a ledger assertion fails. *)
let with_submission_store f =
  let prepare config ~task_id ~assignee ~verification_id ~claim =
    Lib.Verification_protocol.prepare_submit_request ~config ~task_id ~assignee
      ~verification_id ~claim
  in
  let delete config ~verification_id =
    Lib.Verification_protocol.delete_verification_request ~config ~verification_id
  in
  let writer = Atomic.exchange Workspace_hooks.verification_prepare_request_fn prepare in
  let rollback = Atomic.exchange Workspace_hooks.verification_delete_request_fn delete in
  Fun.protect f ~finally:(fun () ->
    Atomic.set Workspace_hooks.verification_prepare_request_fn writer;
    Atomic.set Workspace_hooks.verification_delete_request_fn rollback)
;;

let test_task_receipts () =
  let module W = Lib.Workspace in
  with_submission_store @@ fun () ->
  with_task @@ fun config ~agent_name ~task_id ->
  let verify expected =
    let json = build config ~agent_name in
    let rows = task_rows json in
    check (list string) "retained changes" expected (List.map ev_type rows);
    check int "one claim" 1 (summary_int json "tasks_claimed");
    check int "all snapshot states have a record" 0
      (Yojson.Safe.Util.to_int (task_field "snapshot_only_count" json));
    rows
  in
  ignore (task_ok (W.claim_task_r config ~agent_name ~task_id ~auto_start:false ()));
  ignore (verify ["task_claimed"]);
  let move ?notes action =
    task_ok (W.transition_task_r config ~agent_name ~task_id ~action ?notes ()) |> ignore
  in
  move Start;
  let started = ["task_claimed"; "task_started"] in
  ignore (verify started);
  let submit notes =
    move ~notes Submit_for_verification;
    let task = List.find (fun (t : Masc_domain.task) -> String.equal t.id task_id) (W.get_tasks_raw config) in
    match task.task_status with
    | AwaitingVerification { verification_id; _ } ->
        (match Lib.Verification.load_request config.base_path verification_id with
         | Error detail -> fail detail
         | Ok request ->
             check string "stored request names this task" task_id request.task_id;
             check string "stored request names its producer" agent_name request.worker;
             request.id)
    | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ -> fail "no pending verification"
  in
  let decide verification_id verdict =
    task_ok (W.commit_verdict_r config ~task_id ~verification_id ~verdict
      ~authority:(Masc_domain.Human_operator { operator_id = "reviewer" }) ()) |> ignore
  in
  let first = submit "note:first draft" in
  let pending = started @ ["task_submitted_for_verification"] in
  check string "verified submission" first (ev_detail_str (List.nth (verify pending) 2) "verification_id");
  decide first (Verdict_rejected { reason = "missing result"; flaws = None });
  let rejected = pending @ ["task_rejected"] in
  check string "rejected the same submission" first
    (ev_detail_str (List.nth (verify rejected) 3) "verification_id");
  let next = submit "note:including the result" in
  check bool "new submission" false (String.equal first next);
  let submitted = rejected @ ["task_submitted_for_verification"] in
  let revision = List.nth (verify submitted) 4 in
  check string "revision" next (ev_detail_str revision "verification_id");
  check string "predecessor" first (ev_detail_str revision "follows_rejected_verification_id");
  decide next Verdict_approved;
  let receipt = List.nth (verify (submitted @ ["task_completed"])) 5 in
  check string "approved revision" next (ev_detail_str receipt "verification_id");
  check string "operator" "reviewer" (ev_detail_str receipt "actor");
  check string "producer" agent_name (ev_detail_str receipt "assignee");
  check int "count approval only" 1 (summary_int (build config ~agent_name) "tasks_completed");
  check int "no work attributed to same-named agent" 0
    (List.length (task_rows (build config ~agent_name:"reviewer")));
  let small = build ~limit:1 config ~agent_name in
  check int "old claim outside returned page" 0 (summary_int small "tasks_claimed");
  check bool "more available" true Yojson.Safe.Util.(small |> member "limit_exceeded" |> to_bool);
  (* Archive the metadata without editing any of the ledger. *)
  let backlog = W.read_backlog config in
  W.write_backlog config { backlog with tasks = [] };
  let after = task_rows (build config ~agent_name) in
  check int "all receipts survive" 6 (List.length after);
  check bool "no invented title" true Yojson.Safe.Util.(List.hd after |> member "detail" |> member "title" = `Null)
;;

let test_system_verdict_and_release () =
  let module W = Lib.Workspace in
  with_submission_store @@ fun () ->
  with_task @@ fun config ~agent_name ~task_id ->
  ignore (task_ok (W.claim_task_r config ~agent_name ~task_id ~auto_start:true ()));
  ignore (task_ok (W.transition_task_r config ~agent_name ~task_id
    ~action:Submit_for_verification ~notes:"note:submission for review" ()));
  let verification_id =
    match (List.hd (W.get_tasks_raw config)).task_status with
    | AwaitingVerification { verification_id; _ } -> verification_id
    | Todo | Claimed _ | InProgress _ | Done _ | Cancelled _ -> fail "expected request"
  in
  let judge = "system-reviewer" in
  let authority = Masc_domain.System_llm_agent { agent_run_id = judge } in
  let verdict = Masc_domain.Verdict_rejected { reason = "missing proof"; flaws = None } in
  ignore (task_ok (W.commit_verdict_r config ~task_id ~verification_id ~authority ~verdict ()));
  let item =
    match Workspace_task_rejection_outbox.pending config with
    | Ok [item] -> item
    | Ok ([] | _ :: _ :: _) -> fail "expected a pending rejection"
    | Error detail -> fail detail
  in
  (match task_ok (W.release_unroutable_rejected_task_r config ~item
            ~still_unroutable:(fun () -> Ok true) ()) with
   | Released _ -> ()
   | Producer_became_routable | Producer_route_unread _ | Rejection_superseded ->
       fail "the rejected work is still assigned");
  let rows = task_rows (build config ~agent_name) in
  check (list string) "release after rejection"
    ["task_claimed"; "task_started"; "task_submitted_for_verification"; "task_rejected"; "task_released"]
    (List.map ev_type rows);
  check string "judge" judge (ev_detail_str (List.nth rows 3) "actor");
  check string "system released the work" "system" (ev_detail_str (List.nth rows 4) "actor_kind");
  check int "neither change counts as the judge's work" 0
    (List.length (task_rows (build config ~agent_name:judge)))
;;

let test_task_midnight () =
  with_task @@ fun config ~agent_name:_ ~task_id:_ ->
  let module Loop = Workspace_task_loop_event in
  let midnight = Option.get (Masc_domain.parse_iso8601_opt "2026-12-01T00:00:00Z") in
  let write offset task_id =
    let at = midnight +. offset in
    Workspace_utils_ops.log_event_at config ~at
      (`Assoc [ Loop.Key.recorded_at, `String (Masc_domain.iso8601_of_unix_seconds at)
              ; Loop.Key.event_type, `String Loop.claim_type
              ; Loop.Key.transition_task, `String task_id
              ; "agent", `String "worker"; "actor_kind", `String "agent" ])
  in
  List.iter (fun (offset, id) -> write offset id)
    [ -2., "early"; -1., "before"; 0., "after"; 1., "late" ];
  let read = Lib.Agent_timeline_task.read config ~matches:(String.equal "worker")
    ~since:(midnight -. 1.) ~until:midnight ~limit:2 in
  check (list string) "inclusive range across monthly logs"
    ["before"; "after"]
    (List.map (fun (event : Lib.Agent_timeline_task.event) ->
       Yojson.Safe.Util.(event.detail |> member "task_id" |> to_string)) read.events)
;;

let test_task_history_coverage () =
  let module W = Lib.Workspace in
  let open Yojson.Safe.Util in
  with_task @@ fun config ~agent_name ~task_id ->
  (match W.claim_next_r config ~agent_name ~auto_start:true () with
   | Claim_next_claimed chosen -> check string "own" task_id chosen.task_id
   | Claim_next_no_unclaimed -> fail "expected task"
   | Claim_next_error error -> fail (Masc_domain.masc_error_to_string error));
  let own () = build config ~agent_name in
  let started = ["task_claimed"; "task_started"] in
  check (list string) "two real rows" started (List.map ev_type (task_rows (own ())));
  let dir = Dated_jsonl.Store.dir (W.task_ledger config) in
  let saved = dir ^ "-held" in
  Unix.rename dir saved;
  let absent = own () in
  check int "no rows created from the snapshot" 0 (List.length (task_rows absent));
  check string "separate snapshot" "in_progress"
    (absent |> task_field "snapshot_only" |> to_list |> List.hd |> member "status" |> to_string);
  let backlog = W.read_backlog config in
  let old =
    { (List.hd backlog.tasks) with id = "task-000";
      task_status = Done { assignee = agent_name; completed_at = "2026-01-01T00:00:00Z"; notes = None } }
  in
  W.write_backlog config { backlog with tasks = old :: backlog.tasks };
  let limited = build ~limit:1 config ~agent_name in
  check int "both states are known" 2 (to_int (task_field "snapshot_only_count" limited));
  check string "active work before older completion" task_id
    (limited |> task_field "snapshot_only" |> to_list |> List.hd |> member "task_id" |> to_string);
  check bool "snapshot list truncated" true (to_bool (task_field "snapshot_truncated" limited));
  Fs_compat.save_file dir "broken directory";
  let broken = own () in
  check string "read broken" "unreadable" (to_string (task_field "status" broken));
  check bool "no zero match claim" true (task_field "matched_events" broken = `Null);
  check bool "coverage not known" true (member "limit_exceeded" broken = `Null);
  let disabled =
    Lib.Tool_agent_timeline.build_timeline config ~agent_name ~since_hours:24.
      ~limit:50 ~include_tasks:false ~include_tool_calls:false |> read
  in
  check string "no read requested" "disabled" (to_string (task_field "status" disabled));
  Sys.remove dir;
  Unix.rename saved dir;
  ignore (task_ok (W.release_task_r config ~agent_name ~task_id ()));
  ignore (task_ok (W.transition_task_r config ~agent_name ~task_id ~action:Claim ()));
  ignore (task_ok (W.cancel_task_as_operator_r config ~operator_id:"ops" ~task_id ~reason:"stop" ()));
  W.log_event config (`Assoc ["type", `String "task_transition"; "agent", `String agent_name]);
  W.log_event config (`Assoc [
    "type", `String "task_transition"; "agent", `String agent_name;
    "task", `String task_id; "ts", `String (Masc_domain.now_iso ());
    "from_status", `String "in_progress"; "to_status", `String "done";
    "action", `String "complete"
  ]);
  let partial = own () in
  check string "damaged event" "partial" (to_string (task_field "status" partial));
  check int "one damaged" 1 (to_int (task_field "unreadable_rows" partial));
  check int "one unsupported, no invented verdict" 1 (to_int (task_field "unsupported_rows" partial));
  check (list string) "unaffected rows survive"
    (started @ ["task_released"; "task_claimed"; "task_cancelled"])
    (List.map ev_type (task_rows partial));
  check int "operator action not the agent's" 0 (List.length (task_rows (build config ~agent_name:"ops")))
;;

let test_session_observation () =
  with_config (fun config ->
      let module W = Lib.Workspace in
      let open Yojson.Safe.Util in
      ignore (W.init config ~agent_name:None);
      let name = "registry-only" in
      let record time : Masc_domain.agent =
        { id = None; name; agent_type = "test"; status = Listening; capabilities = []
        ; current_task = None; session_bound_at = time; last_seen = time; meta = None }
      in
      let time = Time_compat.now () and source = Workspace_hooks.runtime_agents_fn in
      let stamp ago = Masc_domain.iso8601_of_unix_seconds (time -. ago) in
      let registry_at ago _ = [ record (stamp ago) ] in
      let previous = Atomic.exchange source (registry_at 120.) in
      Fun.protect ~finally:(fun () -> Atomic.set source previous) @@ fun () ->
      let snapshot () = build ~limit:1 config ~agent_name:name in
      let source_of json =
        json |> member "session_observation" |> member "sources" |> to_list |> List.map to_string
      in
      let no_session expected =
        let json = snapshot () in
        check (list string) "observed source" [expected] (source_of json);
        check int "no synthetic binding" 0 (List.length (events_list json));
        check (float 0.) "no synthetic duration" 0.
          (json |> member "summary" |> member "active_duration_minutes" |> to_number)
      in
      no_session "keeper_registry";
      Atomic.set source (registry_at 1.);
      no_session "keeper_registry";
      let state = W.read_state config in
      W.write_state config { state with active_agents = [name] };
      no_session "workspace_state";
      let dir = W.agents_dir config in
      W.mkdir_p dir;
      let write time =
        W.write_json config (Filename.concat dir (name ^ ".json"))
          (Masc_domain.agent_to_yojson (record time))
      in
      write (stamp 60.);
      let json = snapshot () in
      check (list string) "record outranks membership and registry" ["agent_record"] (source_of json);
      let bound = events_list json in
      check (list string) "single recorded session" ["session_bound"] (List.map ev_type bound);
      check string "recorded time" (stamp 60.) (List.hd bound |> member "ts" |> to_string);
      check bool "no invented workspace id" true
        (List.hd bound |> member "detail" |> member "workspace" = `Null);
      Atomic.set source (fun _ -> failwith "private roster detail");
      let degraded = snapshot () in
      check (list string) "safe source failure" ["runtime agent roster unavailable"]
        (degraded |> member "session_observation" |> member "read_failures" |> to_list |> List.map to_string);
      check (list string) "independent record remains" ["session_bound"] (List.map ev_type (events_list degraded)))
;;

let chat_field key json =
  events_list json
  |> List.filter (fun e -> String.equal (ev_type e) "chat")
  |> List.map (fun e -> ev_detail_str e key)

let append_chat dir ~user ~assistant =
  Lib.Keeper_chat_store.append_turn ~base_dir:dir ~keeper_name:"testkeeper"
    ~user_content:user ~user_attachments:[] ~assistant_content:assistant ()

let append_chat_for dir ~keeper_name ~user ~assistant =
  Lib.Keeper_chat_store.append_turn ~base_dir:dir ~keeper_name ~user_content:user
    ~user_attachments:[] ~assistant_content:assistant ()

(* Build the timeline with the keeper-aware chat reader wired, the way the
   production dispatch sites do. Exercises the tool -> keeper boundary
   inversion end to end: [build_timeline] takes only neutral chat lines,
   [Keeper_chat_timeline_source] supplies them from the chat store. *)
let build_with_chat ?(limit = 50) dir config ~agent_name =
  Lib.Tool_agent_timeline.build_timeline
    ~load_chat:(fun ~agent_name ->
      Lib.Keeper_chat_timeline_source.lines_for ~base_dir:dir
        ~keeper_name:agent_name)
    config ~agent_name ~since_hours:24.0 ~limit ~include_tasks:true
    ~include_tool_calls:true
  |> read

(* A chat turn persisted to .masc/keeper_chat/ must surface as timeline
   "chat" events — the gap task-1647 identified. One event per user /
   assistant line, in structural order (user before assistant) even though
   both share one persisted timestamp. *)
let test_chat_turn_surfaces () =
  with_dir_config (fun dir config ->
      append_chat dir ~user:"ping" ~assistant:"pong";
      let json = build_with_chat dir config ~agent_name:"testkeeper" in
      check (list string) "user then assistant, structural order preserved"
        [ "user"; "assistant" ]
        (chat_field "role" json);
      check (list string) "chat contents preserved"
        [ "ping"; "pong" ]
        (chat_field "content" json);
      check int "summary counts both chat lines" 2
        (summary_int json "chat_messages"))

let chat_observation json key =
  Yojson.Safe.Util.(json |> member "chat_observation" |> member key)
;;

let test_chat_physical_pages () =
  with_dir_config (fun dir config ->
    let open Yojson.Safe.Util in
    let agent_name = "testkeeper" in
    let path = Lib.Keeper_chat_store.chat_path ~base_dir:dir ~keeper_name:agent_name in
    let read limit = build_with_chat ~limit dir config ~agent_name in
    let status json = chat_observation json "status" |> to_string in
    check string "missing file is a successful empty history" "complete" (status (read 8));
    Fs_compat.mkdir_p (Filename.dirname path);
    let stamp = Time_compat.now () -. 30. in
    let row ?(role = "user") ?(ts = stamp) n =
      Yojson.Safe.to_string
        (`Assoc [ "id", `String ("id-" ^ string_of_int n); "role", `String role
                ; "content", `String (string_of_int n); "ts", `Float ts ]) ^ "\n"
    in
    let many = List.init 402 (fun n -> row n) |> String.concat "" in
    Fs_compat.save_file path many;
    let all = read 500 in
    check string "strict pages exhausted" "complete" (status all);
    check bool "more than one physical page" true (to_int (chat_observation all "pages_read") > 1);
    check (list string) "ties across a page boundary keep append order"
      (List.init 402 string_of_int) (chat_field "content" all);
    let limited = read 3 in
    check (list string) "latest three tied rows" [ "399"; "400"; "401" ] (chat_field "content" limited);
    check string "uninspected prefix" "limited" (status limited);
    check bool "earlier rows may be outside the period" true (member "limit_exceeded" limited = `Null);
    Fs_compat.save_file path
      (row 1 ^ row 2 ^ row ~ts:(stamp -. 100000.) 3 ^ row ~role:"system" 4);
    let filtered = read 2 in
    check (list string) "an earlier timestamp and a system row cannot hide older matches"
      [ "1"; "2" ] (chat_field "content" filtered);
    check string "filtered rows still advance the cursor" "complete" (status filtered);
    Fs_compat.save_file path ("not-json\n" ^ many);
    let partial = read 500 in
    check string "an older page failed" "partial" (status partial);
    check string "safe error tag" "invalid_row" (chat_observation partial "read_failure" |> to_string);
    check int "only the confirmed newer page" 400 (summary_int partial "chat_messages");
    check (list string) "a short read does not touch old corruption" [ "400"; "401" ]
      (chat_field "content" (read 2));
    Fs_compat.save_file path (row 1 ^ "{");
    usage_turn config [ "input_tokens", `Int 5 ];
    let broken = read 5 in
    check string "torn newest row distinguished from absence" "unreadable" (status broken);
    check int "turns stay available" 1 (summary_int broken "turns_completed");
    check int "no messages made up" 0 (summary_int broken "chat_messages"))
;;

(* Two turns keep their append order and their intra-turn order; nothing is
   re-sorted by timestamp in a way that scrambles the trace. *)
let test_chat_ordering_across_turns () =
  with_dir_config (fun dir config ->
      append_chat dir ~user:"Q1" ~assistant:"A1";
      append_chat dir ~user:"Q2" ~assistant:"A2";
      let json = build_with_chat dir config ~agent_name:"testkeeper" in
      check (list string) "turns stay in structural trace order"
        [ "Q1"; "A1"; "Q2"; "A2" ]
        (chat_field "content" json))

(* Chat turns merge into the same chronological stream as autonomous
   keeper.turn_completed turns, and the existing turn source is unaffected. *)
let test_chat_interleaves_with_autonomous () =
  with_dir_config (fun dir config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"agent" "testkeeper")
           ~payload:(`Assoc [ ("model_used", `String "test-model") ])
           ());
      append_chat dir ~user:"hi" ~assistant:"hello";
      let json = build_with_chat dir config ~agent_name:"testkeeper" in
      let types =
        events_list json |> List.map ev_type |> List.sort_uniq String.compare
      in
      check bool "chat and autonomous turn both present" true
        (List.mem "chat" types && List.mem "turn_completed" types);
      check int "existing turn_completed source intact" 1
        (summary_int json "turns_completed"))

(* A keeper with no chat store yields zero chat events and leaves the six
   existing sources unchanged — the new source is purely additive. *)
let test_no_chat_no_regression () =
  with_dir_config (fun dir config ->
      ignore
        (Activity_graph.emit config ~kind:"keeper.turn_completed"
           ~actor:(Activity_graph.entity ~kind:"agent" "testkeeper")
           ~payload:(`Assoc [ ("model_used", `String "test-model") ])
           ());
      let json = build_with_chat dir config ~agent_name:"testkeeper" in
      check int "no chat store -> zero chat messages" 0
        (summary_int json "chat_messages");
      check int "turn_completed still surfaces" 1
        (summary_int json "turns_completed"))

(* Keeper-runtime dispatch must not let a keeper read another keeper's
   direct chat by passing a different [agent_name] to masc_agent_timeline.
   The dashboard/operator paths still use [lines_for] when they deliberately
   inspect arbitrary keeper history; the scoped reader is for keeper callers. *)
let test_self_scoped_chat_reader_blocks_cross_keeper () =
  with_dir_config (fun dir config ->
      append_chat_for dir ~keeper_name:"testkeeper" ~user:"own-q"
        ~assistant:"own-a";
      append_chat_for dir ~keeper_name:"keeper-testkeeper-agent" ~user:"other-q"
        ~assistant:"other-a";
      let build_for requested =
        Lib.Tool_agent_timeline.build_timeline
          ~load_chat:(fun ~agent_name ->
            Lib.Keeper_chat_timeline_source.lines_for_self ~base_dir:dir
              ~caller_keeper_name:"testkeeper" ~agent_name)
          config ~agent_name:requested ~since_hours:24.0 ~limit:50
          ~include_tasks:true ~include_tool_calls:true
        |> read
      in
      check (list string) "own chat remains visible"
        [ "own-q"; "own-a" ]
        (chat_field "content" (build_for "testkeeper"));
      check (list string) "own chat remains visible with surrounding whitespace"
        [ "own-q"; "own-a" ]
        (chat_field "content" (build_for "  testkeeper\t"));
      let other = build_for "keeper-testkeeper-agent" in
      check (list string) "the other keeper's decorated name stays distinct" []
        (chat_field "content" other);
      check bool "a denied reader reveals no file status or counts" true
        (Yojson.Safe.Util.member "chat_observation" other =
           `Assoc [ "status", `String "out_of_scope" ]))

(* [limit] counts this agent's events of every kind together, newest first,
   behind any number of another agent's. *)
let test_limit_keeps_the_agents_newest () =
  with_config (fun config ->
      let emit ~agent ~kind field value =
        ignore
          (Activity_graph.emit config ~kind
             ~actor:(Activity_graph.entity ~kind:"agent" agent)
             ~payload:(`Assoc [ (field, `String value) ])
             ())
      in
      let tool = emit ~agent:"testkeeper" ~kind:"tool.called" "tool_name" in
      let turn = emit ~agent:"testkeeper" ~kind:"keeper.turn_completed" "model_used" in
      tool "tool-1";
      turn "turn-1";
      tool "tool-2";
      turn "turn-2";
      for _ = 1 to 5 do
        emit ~agent:"otherkeeper" ~kind:"tool.called" "tool_name" "other"
      done;
      let shown =
        List.map
          (fun e ->
            match ev_type e with
            | "tool_call" -> ev_detail_str e "tool_name"
            | "turn_completed" -> ev_detail_str e "model_used"
            | other -> other)
          (events_list (build config ~limit:3 ~agent_name:"testkeeper"))
      in
      check bool "the extra matching event is reported" true
        Yojson.Safe.Util.(build config ~limit:3 ~agent_name:"testkeeper" |> member "limit_exceeded" |> to_bool);
      check (list string) "the newest three, oldest first"
        [ "turn-1"; "tool-2"; "turn-2" ] shown)

let test_an_unread_store_is_an_error () =
  with_dir_config (fun _dir config ->
      Fs_compat.mkdir_p (Lib.Workspace.masc_dir config);
      Fs_compat.save_file
        (Dated_jsonl.Store.dir
           (Dated_jsonl.Store.at
              (Lib.Workspace.dated_store_root config)
              Dated_jsonl.Store.Root.Activity_events))
        "not a folder";
      match
        Lib.Tool_agent_timeline.build_timeline config ~agent_name:"testkeeper"
          ~since_hours:24.0 ~limit:50 ~include_tasks:true ~include_tool_calls:true
      with
      | Error (Dated_jsonl.Not_a_directory _) -> ()
      | Error error -> fail (Dated_jsonl.read_error_to_string error)
      | Ok _ -> fail "a store that does not read looks like an agent that did nothing")

(* keeper.tool_exec producer -> read model (#23540): keeper in-turn tool
   executions were invisible to the timeline because only the external MCP
   path emitted [tool.called]; these tests drive the new producer through the
   same end-to-end read path. *)

let emit_keeper_tool_exec config ~keeper_name ~tool_name ~disposition =
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
            [ "name", `String keeper_name
            ; "trace_id", `String ("trace-" ^ keeper_name)
            ])
    with
    | Ok meta -> meta
    | Error error -> failwith error
  in
  Lib.Keeper_tool_activity.emit_tool_exec ~config
    ~meta
    ~tool_name
    ~disposition
    ~duration_ms:42
    ~typed_outcome:(Some Keeper_tool_outcome.Progress)
    ~provider:"in_process"
    ~keeper_turn_id:(Some 7)
    ~agent_core_turn:2
    ~task_id:(Some "task-1")
    ()

(* When the activity write fails, emit_tool_exec records a coverage gap. The
   gap goes under [<base>/.masc], where the readers
   look, and not beside it under the base path (#42837). A plain file where
   the activity store's folder belongs makes the write fail. *)
let test_failed_emit_records_its_gap_under_masc () =
  with_dir_config (fun dir config ->
      let masc_root = Lib.Workspace.masc_dir config in
      Fs_compat.mkdir_p masc_root;
      Out_channel.with_open_text
        (Dated_jsonl.Store.dir
           (Dated_jsonl.Store.at
              (Lib.Workspace.dated_store_root config)
              Dated_jsonl.Store.Root.Activity_events))
        (fun oc -> output_string oc "not a folder");
      emit_keeper_tool_exec config ~keeper_name:"testkeeper"
        ~tool_name:"masc_status" ~disposition:Tool_measurement.Completed;
      check int "one gap under .masc" 1
        (List.length (Telemetry_coverage_gap.read_recent ~masc_root ~n:5));
      check bool "nothing beside .masc" false
        (Sys.file_exists (Filename.concat dir "telemetry-coverage-gaps")))

let tool_call_events_of json =
  events_list json
  |> List.filter (fun e -> String.equal (ev_type e) "tool_call")

let test_keeper_tool_exec_surfaces_in_timeline () =
  with_config (fun config ->
      emit_keeper_tool_exec config ~keeper_name:"testkeeper"
        ~tool_name:"masc_status" ~disposition:Tool_measurement.Completed;
      let json = build config ~agent_name:"testkeeper" in
      check int "keeper in-turn execution counts as a tool call" 1
        (summary_int json "tool_calls");
      match tool_call_events_of json with
      | [ e ] ->
        check string "tool name projected" "masc_status"
          (ev_detail_str e "tool_name");
        check string "source distinguishes the keeper producer"
          "keeper_in_turn" (ev_detail_str e "source");
        check int "absolute Keeper turn is projected" 7
          (ev_detail_int e "keeper_turn_id");
        check int "AGENT_CORE model step is projected separately" 2
          (ev_detail_int e "agent_core_turn");
        check string "task identity is not used as a turn id" "task-1"
          (ev_detail_str e "task_id")
      | events -> failf "expected one tool_call event, got %d" (List.length events))

let test_deferred_keeper_tool_in_timeline () =
  with_config (fun config ->
      emit_keeper_tool_exec config ~keeper_name:"testkeeper"
        ~tool_name:"masc_status" ~disposition:Tool_measurement.Deferred;
      match tool_call_events_of (build config ~agent_name:"testkeeper") with
      | [ event ] ->
          check string "deferred is observable" "deferred" (ev_detail_str event "disposition");
          check (option bool) "no terminal result" None
            Yojson.Safe.Util.(event |> member "detail" |> member "success" |> to_bool_option)
      | events -> failf "expected deferred call, got %d events" (List.length events))

let test_tool_call_sources_merge () =
  with_config (fun config ->
      ignore
        (Activity_graph.emit config
           ~kind:"tool.called"
           ~actor:(Activity_graph.entity ~kind:"agent" "testkeeper")
           ~subject:(Activity_graph.entity ~kind:"tool" "external_tool")
           ~payload:(`Assoc [ ("tool_name", `String "external_tool") ])
           ());
      emit_keeper_tool_exec config ~keeper_name:"testkeeper"
        ~tool_name:"masc_status" ~disposition:Tool_measurement.Completed;
      let json = build config ~agent_name:"testkeeper" in
      check int "external and keeper tool events both count" 2
        (summary_int json "tool_calls"))

let test_keeper_tool_exec_excludes_other_keeper () =
  with_config (fun config ->
      emit_keeper_tool_exec config ~keeper_name:"otherkeeper"
        ~tool_name:"masc_status" ~disposition:Tool_measurement.Completed;
      let json = build config ~agent_name:"testkeeper" in
      check int "other keeper's execution is excluded" 0
        (summary_int json "tool_calls"))

(* The log holds rows written with a call's arguments or its error in them, and
   the timeline of a name that is no Keeper is read without asking who reads. *)
let test_an_old_call_is_shown_without_its_words () =
  with_config (fun config ->
      let words = "meant for one person" in
      let logged kind tool_name fields =
        ignore
          (Activity_graph.emit config ~kind
             ~actor:(Activity_graph.entity ~kind:"agent" "scribe")
             ~payload:
               (`Assoc
                 (("tool_name", `String tool_name) :: ("success", `Bool false) :: fields))
             ())
      in
      logged "tool.called" "external_tool"
        [ ("error", `String words); ("tool_args_preview", `String words) ];
      logged "keeper.tool_exec" "in_turn_tool"
        [ ( "typed_outcome",
            Keeper_tool_outcome.to_json (Keeper_tool_outcome.Error { reason = words }) )
        ];
      let json = build config ~agent_name:"scribe" in
      check (slist (pair string bool) compare) "both failed calls are there"
        [ ("external_tool", false); ("in_turn_tool", false) ]
        (List.map
           (fun e ->
             ( ev_detail_str e "tool_name",
               Yojson.Safe.Util.(e |> member "detail" |> member "success" |> to_bool) ))
           (tool_call_events_of json));
      check bool "their words are not" false
        (String_util.contains_substring (Yojson.Safe.to_string json) words))

let () =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  run "Tool_agent_timeline build_timeline"
    [
      ( "activity-read",
        [
          test_case "turn_completed surfaces for short handle" `Quick
            test_surfaces_turn_completed_for_the_keeper_name;
          test_case "other keeper excluded" `Quick test_excludes_other_keeper;
          test_case "summary sums each turn's usage" `Quick test_sums_turn_usage;
          test_case "invalid and overflowing usage" `Quick test_unusable_readings;
          test_case "session provenance and unavailable roster" `Quick test_session_observation;
        ] );
      ( "task-ledger",
        [ test_case "verdict lineage outlives snapshot" `Quick test_task_receipts
        ; test_case "system verdict and release" `Quick test_system_verdict_and_release
        ; test_case "UTC month boundary" `Quick test_task_midnight
        ; test_case "auto-start, release, cancellation, absent and broken history" `Quick test_task_history_coverage
        ] );
      ( "keeper-chat-source",
        [
          test_case "chat turn surfaces" `Quick test_chat_turn_surfaces;
          test_case "chat pages, cutoff and failed reads" `Quick test_chat_physical_pages;
          test_case "chat ordering across turns" `Quick
            test_chat_ordering_across_turns;
          test_case "chat interleaves with autonomous" `Quick
            test_chat_interleaves_with_autonomous;
          test_case "no chat store no regression" `Quick
            test_no_chat_no_regression;
          test_case "self-scoped reader blocks cross-keeper chat" `Quick
            test_self_scoped_chat_reader_blocks_cross_keeper;
        ] );
      ( "bounds",
        [
          test_case "the limit keeps the agent's newest" `Quick
            test_limit_keeps_the_agents_newest;
          test_case "an unread store is an error" `Quick
            test_an_unread_store_is_an_error;
        ] );
      ( "keeper-tool-exec-source",
        [
          test_case "a failed emit records its gap under .masc" `Quick
            test_failed_emit_records_its_gap_under_masc;
          test_case "keeper in-turn execution surfaces" `Quick
            test_keeper_tool_exec_surfaces_in_timeline;
          test_case "keeper deferral stays open in the timeline" `Quick
            test_deferred_keeper_tool_in_timeline;
          test_case "external and keeper sources merge" `Quick
            test_tool_call_sources_merge;
          test_case "other keeper's execution excluded" `Quick
            test_keeper_tool_exec_excludes_other_keeper;
          test_case "an old call is shown without its words" `Quick
            test_an_old_call_is_shown_without_its_words;
        ] );
    ]
