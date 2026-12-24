open Alcotest
open Masc
open Yojson.Safe.Util
module Persistence = Keeper_event_queue_persistence
module State = Keeper_event_queue_state
module Ledger = Keeper_reaction_ledger
module Manifest = Keeper_runtime_manifest

(* The production peek, read back as the exact pending selection. *)
let select_ready ~now ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~now ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~now ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~now ~ready)
;;

let ok = function Ok value -> value | Error detail -> fail detail
let keeper_name = "source-outcome-reviewer"
let trace_id = "source-outcome-trace"

let with_source run =
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path)
    else Sys.remove path in
  let base_path = Filename.temp_dir "keeper-source-outcomes-" "" in
  Fun.protect ~finally:(fun () -> remove base_path) (fun () -> Eio_main.run (fun env ->
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    run (Workspace.default_config base_path)))

let source : Keeper_event_queue.stimulus =
  { post_id="outcome-source"; arrived_at=1234.; urgency=Normal
  ; payload=Bootstrap }

let select config =
  match select_queue_entry ~base_path:config.Workspace.base_path ~keeper_name
    ~now:(Unix.gettimeofday ()) ~ready:(fun _ -> true) |> ok with
  | Some selection -> selection
  | None -> fail "source was not selected"

let enqueue config =
  ignore (Persistence.enqueue_stimulus_if_absent_result
    ~base_path:config.Workspace.base_path ~keeper_name source |> ok);
  select config

let start config turn selection =
  Manifest.make ~keeper_name ~trace_id ~keeper_turn_id:turn ~event:Turn_started
    ~decision:(`Assoc ["intake_sources", Keeper_heartbeat_source_batch.(observed_sources_to_yojson (of_selections [selection]))]) ()
  |> Manifest.append_best_effort config

let project config ?(turn=7) () =
  let status, response = Server_dashboard_http_keeper_api.keeper_runtime_trace_json
    config keeper_name ~trace_id ~turn_id:turn () in
  check bool "runtime-trace owner responds" true (status=`OK);
  member "source_outcomes" response

let receipts json = json |> member "sources" |> to_list |> List.hd |> member "receipts" |> to_list

let project_transition config = function
  | Persistence.Transition_applied receipt | Transition_already_applied receipt ->
    Ledger.project_event_queue_transition_outbox_result
      ~base_path:config.Workspace.base_path ~keeper_name
      ~expected_transition_id:receipt.State.transition_id |> ok
  | Transition_committed_followup_failed {detail;_} -> fail detail

let terminalize config selection =
  match
    Persistence.terminalize_pending_turn_completed_result ~base_path:config.Workspace.base_path
      ~keeper_name ~applied_at:(Unix.gettimeofday ()) ~selection ()
    |> ok
  with
  | Persistence.Turn_terminal_committed transition -> project_transition config transition
  | Turn_selection_withdrawn -> fail "selected source was withdrawn"

let exact_source_incarnation () = with_source (fun config ->
  let original = enqueue config in
  start config 7 original;
  check int "selection is not an invented terminal receipt" 0 (List.length (receipts (project config ())));
  terminalize config original;
  let first = receipts (project config ()) in
  check int "actual durable terminal projects exactly once" 1 (List.length first);
  check string "typed completed receipt" "ack_turn_completed" (List.hd first |> member "kind" |> to_string);
  let store = Dated_jsonl.open_store (Ledger.location ~base_path:config.base_path ~keeper_name) in
  let row = Dated_jsonl.read_recent store 1 |> List.hd in
  Dated_jsonl.append store row;
  check int "outbox replay coalesces the same canonical receipt" 1 (List.length (receipts (project config ())));
  let replacement = enqueue config in
  check bool "reinsertion changes the exact incarnation" false
    (Int64.equal original.admitted_revision replacement.admitted_revision);
  start config 8 replacement;
  check int "same id and payload cannot inherit a prior incarnation ACK" 0
    (List.length (receipts (project config ~turn:8 ())));
  ignore (Persistence.reprioritize_pending_result ~base_path:config.base_path ~keeper_name
    ~selection:replacement ~urgency:Immediate () |> ok);
  let reprioritized = select config in
  start config 9 reprioritized;
  terminalize config reprioritized;
  check int "changed priority and revision cannot settle the earlier selection" 0
    (List.length (receipts (project config ~turn:8 ())));
  check string "the changed incarnation projects its own receipt" "ack_turn_completed"
    (receipts (project config ~turn:9 ()) |> List.hd |> member "kind" |> to_string);
  check (list string) "only public terminal reference fields are returned"
    ["applied_at";"event_id";"kind";"transition_id"]
    (receipts (project config ~turn:9 ()) |> List.hd |> to_assoc |> List.map fst |> List.sort String.compare);
  check int "later incarnations do not erase the original observed receipt" 1
    (List.length (receipts (project config ()))))

let partial_ledger_and_manifest () = with_source (fun config ->
  let selection = enqueue config in
  start config 7 selection;
  terminalize config selection;
  let store = Dated_jsonl.open_store (Ledger.location ~base_path:config.base_path ~keeper_name) in
  Dated_jsonl.append store (`Assoc []);
  let month = Dated_jsonl.month_dir_paths_newest_first_result store |> Result.get_ok |> List.hd in
  let ledger_path = Dated_jsonl.day_file_paths_newest_first_result month |> Result.get_ok |> List.hd in
  Out_channel.with_open_gen [Open_wronly;Open_append;Open_binary] 0o600 ledger_path
    (fun channel -> output_string channel "{not-json}\n");
  let partial = project config () in
  check string "damage is explicit" "partial" (partial |> member "coverage" |> member "state" |> to_string);
  check int "damage does not erase a validated exact receipt" 1 (List.length (receipts partial));
  check int "invalid current-row envelope counted" 1
    (partial |> member "coverage" |> member "invalid_ledger_rows" |> to_int);
  check int "invalid JSON counted independently" 1
    (partial |> member "coverage" |> member "invalid_json_rows" |> to_int);
  start config 7 selection;
  check string "repeated starts cannot assign a receipt to a guessed attempt"
    "ambiguous_turn_start" (project config () |> member "reason" |> to_string);
  let _, unscoped = Server_dashboard_http_keeper_api.keeper_runtime_trace_json config keeper_name ~trace_id () in
  check string "trace-only reads do not scan source outcomes" "exact_turn_required"
    (unscoped |> member "source_outcomes" |> member "reason" |> to_string))

let cancelled_source () = with_source (fun config ->
  let selection = enqueue config in
  start config 7 selection;
  Persistence.cancel_pending_accepted_result ~base_path:config.base_path ~keeper_name
    ~applied_at:(Unix.gettimeofday ())
    ~cancellation:{ source=selection.source; source_incarnation=selection.admitted_revision
                  ; operator_operation_id="cancel-operation"; reason="private cancellation reason" } ()
  |> ok |> project_transition config;
  check string "operator cancellation remains distinct from turn completion" "cancelled"
    (receipts (project config ()) |> List.hd |> member "kind" |> to_string))

let misplaced_ledger () = with_source (fun config ->
  let selection = enqueue config in
  start config 7 selection;
  terminalize config selection;
  let base_path = config.Workspace.base_path in
  let original = Ledger.store_dir ~base_path ~keeper_name in
  let alias = Common.masc_dir_from_base_path ~base_path in
  let misplaced = Dated_jsonl.Store.reaction_ledger
      (Dated_jsonl.Store.root_of_base_path ~base_path:alias)
      ~keeper:keeper_name ~generation:(Filename.basename original) |> Dated_jsonl.Store.dir in
  Fs_compat.mkdir_p (Filename.dirname misplaced);
  Unix.rename original misplaced;
  let unavailable = project config () in
  let coverage = unavailable |> member "coverage" in
  check int "zero rows inspected" 0 (coverage |> member "rows_inspected" |> to_int);
  check int "no available receipt" 0 (List.length (receipts unavailable));
  check string "misplaced evidence is unavailable" "unavailable"
    (coverage |> member "state" |> to_string);
  check bool "the read did not establish absence" true
    (coverage |> member "storage_error" |> to_bool);
  Unix.rename misplaced original;
  check int "the original receipt is visible after repair" 1 (List.length (receipts (project config ()))))

let storage_and_manifest_gaps () = with_source (fun config ->
  let selection = enqueue config in
  start config 7 selection;
  let ledger_dir = Ledger.store_dir ~base_path:config.base_path ~keeper_name in
  Fs_compat.mkdir_p ledger_dir;
  Out_channel.with_open_bin (Filename.concat ledger_dir "unexpected-layout") (fun out ->
    output_string out "not a month directory");
  let unavailable = project config () in
  check string "storage damage is not an empty successful read" "unavailable"
    (unavailable |> member "coverage" |> member "state" |> to_string);
  check bool "storage failure remains explicit" true
    (unavailable |> member "coverage" |> member "storage_error" |> to_bool);
  let manifest_path = Manifest.path_for_trace config ~keeper_name ~trace_id in
  Out_channel.with_open_gen [Open_wronly;Open_append;Open_binary] 0o600 manifest_path
    (fun out -> output_string out "{not-json}\n");
  check string "damaged manifest cannot authorize a unique intake join" "incomplete_manifest"
    (project config () |> member "reason" |> to_string))

let receipts_belong_to_requested_turn () = with_source (fun config ->
  let location = Keeper_types_support.keeper_store_location config keeper_name Dated_jsonl.Store.Keeper.Execution_receipts in
  let receipt_path = (Dated_jsonl.Store.dated_path location ~ts:0.).path in
  Fs_compat.mkdir_p (Filename.dirname receipt_path);
  Out_channel.with_open_bin receipt_path (fun out ->
    let record owner trace turn =
      let row = `Assoc ["keeper_name", `String owner; "trace_id", `String trace; "turn_count", turn] in
      output_string out (Yojson.Safe.to_string row); output_char out '\n' in
    record keeper_name trace_id (`Int 7);
    record keeper_name trace_id (`Int 8);
    record keeper_name "another-trace" (`Int 7);
    record "another-keeper" trace_id (`Int 7);
    record keeper_name trace_id `Null);
  Manifest.make ~keeper_name ~trace_id ~keeper_turn_id:7 ~event:Turn_finished ~receipt_path ()
  |> Manifest.append_best_effort config;
  let query ?turn_id limit =
    let status, response = Server_dashboard_http_keeper_api.keeper_runtime_trace_json
        config keeper_name ~trace_id ?turn_id ~limit () in
    check bool "trace response is available" true (status = `OK);
    response |> member "receipts" |> to_list
  in
  (match query ~turn_id:7 1 with
   | [row] ->
     check string "receipt belongs to the trace" trace_id (row |> member "trace_id" |> to_string);
     check int "the last unrelated row cannot displace the requested receipt" 7
       (row |> member "turn_count" |> to_int)
   | _ -> fail "expected just the requested turn receipt");
  check int "trace-only lookup also returns its unnumbered receipt" 3 (List.length (query 10)))

let receipts_project_closed_public_schema () =
  let raw =
    `Assoc
      [ "schema", `String Keeper_types_support.execution_receipt_schema
      ; "keeper_name", `String keeper_name
      ; "trace_id", `String trace_id
      ; "turn_count", `Int 7
      ; "outcome", `String "receipt_done"
      ; "terminal_reason_code", `String "completed"
      ; "operator_disposition", `String "pass"
      ; "operator_disposition_reason", `String "healthy"
      ; "response_text_present", `Bool true
      ; "secret_token", `String "must-not-leak"
      ; "provider_api_key", `String "must-not-leak"
      ; ( "runtime"
        , `Assoc
            [ "name", `String "primary-runtime"
            ; "selected_model", `String "private-model-id"
            ; "attempt_count", `Int 1
            ; "lane_attempt_count", `Int 1
            ; "fallback_applied", `Bool false
            ; "outcome", `String "completed"
            ; "private_header", `String "bearer-xyz"
            ] )
      ; ( "sandbox"
        , `Assoc
            [ "kind", `String "docker"
            ; "sandbox_root", `Null
            ; "network_mode", `String "none"
            ; "unexpected_key", `String "dropped"
            ] )
      ]
  in
  let projected =
    match Server_dashboard_http_keeper_api_types.execution_receipt_public_of_json raw with
    | Some receipt ->
      Server_dashboard_http_keeper_api_types.execution_receipt_public_to_json receipt
    | None -> fail "expected typed public receipt"
  in
  let keys json =
    match json with
    | `Assoc fields -> List.map fst fields
    | _ -> fail "expected JSON object"
  in
  check string "keeper_name preserved" keeper_name (projected |> member "keeper_name" |> to_string);
  check int "turn_count preserved" 7 (projected |> member "turn_count" |> to_int);
  check bool "unknown secret_token stripped" false (List.mem "secret_token" (keys projected));
  check bool "provider_api_key stripped" false (List.mem "provider_api_key" (keys projected));
  let runtime = projected |> member "runtime" in
  check string "runtime.name preserved" "primary-runtime" (runtime |> member "name" |> to_string);
  check bool "runtime.selected_model stripped" false (List.mem "selected_model" (keys runtime));
  check bool "runtime.private_header stripped" false (List.mem "private_header" (keys runtime));
  let sandbox = projected |> member "sandbox" in
  check bool "sandbox.unexpected_key stripped" false (List.mem "unexpected_key" (keys sandbox));
  check bool "non-object receipt rejected" true
    (Option.is_none (Server_dashboard_http_keeper_api_types.execution_receipt_public_of_json (`String "bad")))

(* Every key path of a JSON value; list items share their list's path. *)
let rec key_paths prefix = function
  | `Assoc fields ->
    List.concat_map
      (fun (key, value) ->
         let path = if String.equal prefix "" then key else prefix ^ "." ^ key in
         path :: key_paths path value)
      fields
  | `List values -> List.concat_map (key_paths prefix) values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> []

(* The writer's own output goes through the projection, so a field added there
   and not here fails this test instead of vanishing from the trace. *)
let receipts_keep_every_other_written_field () =
  let module Receipt = Keeper_execution_receipt in
  let module Evidence = Keeper_runtime_walk_evidence in
  let failure =
    Evidence.observe_failure ~runtime_id:"primary-runtime" ~attempt:0
      ~dispatch:Runtime_attempt_dispatch.Dispatched
      (Agent_core.Error.Provider
         (Llm_provider.Error.NetworkError
            { provider = "private-provider"
            ; kind = Llm_provider.Http_client.Connection_refused
            ; timeout_phase = None
            ; detail = "connection closed"
            }))
  in
  let retry : Keeper_error_classify.degraded_retry =
    { next_runtime = "second-runtime"; fallback_reason = Keeper_error_classify.Rate_limit }
  in
  let receipt : Receipt.t =
    { keeper_name
    ; trace_id
    ; turn_count = Some 7
    ; agent_core_turn_count = Some 2
    ; current_task_id = Some "task-1"
    ; outcome = `Ok
    ; terminal_reason = Keeper_terminal_reason.Completed
    ; response_text_present = true
    ; completion_contract_result = Receipt.Completion_observation_unknown
    ; actionable_signal = None
    ; tool_surface = { turn_lane = Keeper_agent_tool_surface.Lane_tool_optional }
    ; sandbox_kind = Keeper_types_profile_sandbox.Remote_ssh
    ; sandbox_root = Some "/sandbox"
    ; network_mode = Keeper_types_profile_sandbox.Network_none
    ; runtime_id = "primary-runtime"
    ; runtime_selected_model = Some "private-model"
    ; runtime_attempt_count = 1
    ; runtime_lane_attempt_count = 1
    ; runtime_lane_evidence =
        Some { Evidence.failures = [ failure ]; terminal = Evidence.Terminal_not_observed }
    ; runtime_fallback_applied = false
    ; runtime_outcome = Receipt.Runtime_completed
    ; agent_core_internal_runtime_allowed = true
    ; degraded_retry_applied = Some retry
    ; degraded_retry_deferred = Some retry
    ; stop_reason = None
    ; error_kind = None
    ; error_message = Some "one attempt failed"
    ; started_at = "2026-12-24T00:00:00Z"
    ; ended_at = "2026-12-24T00:00:01Z"
    ; extra_system_context_digest = Some "digest"
    ; extra_system_context_injected_size = Some 1
    ; extra_system_context_computed_size = Some 2
    }
  in
  let written = Receipt.to_json receipt in
  let shown =
    match Server_dashboard_http_keeper_api_types.execution_receipt_public_of_json written with
    | Some receipt -> Server_dashboard_http_keeper_api_types.execution_receipt_public_to_json receipt
    | None -> fail "expected typed public receipt"
  in
  let shown_paths = key_paths "" shown in
  let dropped =
    List.filter (fun path -> not (List.mem path shown_paths)) (key_paths "" written)
    |> List.sort_uniq String.compare
  in
  check bool "the failure names its provider" true
    (List.exists (String.ends_with ~suffix:".provider") dropped);
  check (list string) "only the provider and model identities are left out"
    [ "runtime.lane_evidence.failures.failure.cause.provider"; "runtime.selected_model" ]
    dropped

let retained_trace_window () = with_source (fun config ->
  let selection = enqueue config in
  start config 7 selection;
  terminalize config selection;
  let path = Manifest.path_for_trace config ~keeper_name ~trace_id in
  Unix.rename path (path ^ ".10");
  let row turn event =
    Manifest.make ~keeper_name ~trace_id ~keeper_turn_id:turn ~event ()
    |> Manifest.to_json |> Yojson.Safe.to_string in
  let write file line count =
    Out_channel.with_open_bin file (fun out ->
      for _ = 1 to count do output_string out line; output_char out '\n' done) in
  let query ?cursor turn limit =
    let status, body = Server_dashboard_http_keeper_api.keeper_runtime_trace_json
        config keeper_name ~trace_id ~turn_id:turn ?cursor ~limit () in
    check bool "trace request available" true (status = `OK); body in
  let events body = body |> member "manifest_rows" |> to_list |> List.map (fun row -> row |> member "event" |> to_string) in
  let older body = body |> member "older_cursor" |> to_string in
  let refused ~status ~kind ?(owner=keeper_name) ?(trace=trace_id) ?(turn=7) ?(limit=500) cursor =
    let actual, body = Server_dashboard_http_keeper_api.keeper_runtime_trace_json
        config owner ~trace_id:trace ~turn_id:turn ~limit ~cursor () in
    check bool kind true (actual = status); check string kind kind (body |> member "error_kind" |> to_string) in
  write (path ^ ".2") (row 7 Manifest.Turn_finished) 1;
  (* A different trace's directory is outside this observation. *)
  Unix.mkdir (Filename.concat (Filename.dirname path) "unrelated.jsonl") 0o700;
  let newest = query 7 1 in
  check bool "both retained segments fit the physical scan" true
    (newest |> member "manifest_total_rows_exact" |> to_bool);
  check string "only the newest event is displayed" "turn_finished"
    (newest |> member "manifest_rows" |> to_list |> List.hd |> member "event" |> to_string);
  check int "the start still proves the selection after it leaves the display queue" 1
    (List.length (receipts (newest |> member "source_outcomes")));
  let older_match = query ~cursor:(older newest) 7 1 in
  check (list string) "the display cap has a continuation even if every physical row was read"
    ["turn_started"] (events older_match);
  check bool "oldest matching page has no older cursor" true (member "older_cursor" older_match = `Null);
  let max_scan = (Server_dashboard_http_keeper_runtime_manifest_scan.read_runtime_manifest_scan
      ~config ~keeper_name ~trace_id ~turn_id:7 ~limit:500 ()).scan_line_limit in
  write path (row 8 Manifest.Runtime_completed) max_scan;
  let latest = query 7 500 in
  check (list string) "target is older than the maximum window" [] (events latest);
  let boundary = older latest in
  Out_channel.with_open_gen [Open_wronly; Open_append; Open_binary] 0o600 path (fun out ->
    output_string out (row 7 Manifest.Runtime_failed); output_char out '\n');
  let history = query ~cursor:boundary 7 500 in
  check (list string) "numeric generations, exclusive boundary and later append" ["turn_started"; "turn_finished"] (events history);
  check bool "older page cannot assert coverage of the whole trace" false
    (history |> member "manifest_total_rows_exact" |> to_bool);
  check bool "all retained generations reached" true (member "older_cursor" history = `Null);
  check (list string) "re-reading the boundary repeats the same page" (events history) (events (query ~cursor:boundary 7 500));
  refused ~status:`Bad_request ~kind:"invalid_runtime_trace_cursor" ~owner:"other-owner" boundary;
  refused ~status:`Bad_request ~kind:"invalid_runtime_trace_cursor" ~trace:"other-trace" boundary;
  refused ~status:`Bad_request ~kind:"invalid_runtime_trace_cursor" ~turn:8 boundary;
  refused ~status:`Bad_request ~kind:"invalid_runtime_trace_cursor" ~limit:1 boundary;
  refused ~status:`Bad_request ~kind:"invalid_runtime_trace_cursor" "broken";
  Unix.rename path (path ^ ".1");
  write path (row 8 Manifest.Runtime_completed) 1;
  refused ~status:`Conflict ~kind:"runtime_trace_changed" boundary;
  Unix.unlink (path ^ ".1");
  let limit = (Server_dashboard_http_keeper_runtime_manifest_scan.read_runtime_manifest_scan
        ~config ~keeper_name ~trace_id ~turn_id:9 ~limit:1 ()).scan_line_limit in
  write path (row 8 Manifest.Runtime_completed) limit;
  let clipped = query 7 1 in
  check bool "older retained rows exist" false (clipped |> member "manifest_total_rows_exact" |> to_bool);
  check string "a turn beyond the window is not known to be empty" "partial"
    (clipped |> member "health" |> to_string);
  check string "a missing start outside the window is unproven" "incomplete_manifest"
    (clipped |> member "source_outcomes" |> member "reason" |> to_string);
  Unix.unlink (path ^ ".10"); Unix.unlink (path ^ ".2");
  let exact = query 7 1 in
  check bool "exactly the limit fits" true (exact |> member "manifest_total_rows_exact" |> to_bool);
  check string "a fully checked trace can establish absence" "empty" (exact |> member "health" |> to_string);
  Unix.mkdir (path ^ ".1") 0o700;
  let unreadable = query 7 1 in
  check bool "a damaged segment cannot certify totals" false
    (unreadable |> member "manifest_total_rows_exact" |> to_bool);
  check string "storage failure reaches the endpoint" "manifest_read_failed"
    (unreadable |> member "stale_reason" |> to_string))

let () = run "keeper turn source outcomes"
  [ "exact source lifecycle",
      [ test_case "reinsertion and reprioritization retain exact selection fences" `Quick exact_source_incarnation
      ; test_case "partial reads preserve positives and repeated starts remain ambiguous" `Quick partial_ledger_and_manifest
      ; test_case "receipts match the requested turn within its trace" `Quick receipts_belong_to_requested_turn
      ; test_case "receipts project only declared public fields" `Quick receipts_project_closed_public_schema
      ; test_case "receipts keep every other field the writer records" `Quick receipts_keep_every_other_written_field
      ; test_case "retained trace evidence has one bounded window" `Quick retained_trace_window
      ; test_case "cancelled source is not a completed turn" `Quick cancelled_source
      ; test_case "misplaced evidence is unavailable" `Quick misplaced_ledger
      ; test_case "storage and manifest gaps remain unavailable" `Quick storage_and_manifest_gaps
      ]
  ]
