open Alcotest
open Masc

module Registry_event_queue_source = Keeper_registry_event_queue
module Keeper_registry_event_queue = struct
  include Registry_event_queue_source

  let snapshot ~base_path keeper_name =
    match snapshot_result ~base_path keeper_name with
    | Ok queue -> queue
    | Error detail -> fail detail
  ;;
end

(* Withdraw one queued source through the production exact-selection ACK. *)
let ack_queued_post_id ~base_path ~keeper_name ~post_id =
  match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
  | Error _ as error -> error
  | Ok selections ->
    (match
       List.filter
         (fun (selection : Keeper_event_queue_state.pending_selection) ->
            String.equal selection.source.post_id post_id)
         selections
     with
     | [ selection ] ->
       Keeper_event_queue_persistence.ack_pending_result
         ~after_commit:(Keeper_event_queue_cells.publish ~base_path keeper_name)
         ~base_path ~keeper_name ~selection ()
     | [] -> Error ("no queued source " ^ post_id)
     | _ :: _ :: _ -> Error ("queued source repeated " ^ post_id))
;;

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

(* Fixture tick for create and modify: the runner's floor tick, below every
   interval these fixtures declare, so the runner-tick check never refuses one
   of them. *)
let runner_tick_sec = 1.0

let () = Mirage_crypto_rng_unix.use_default ()

let temp_dir () =
  let path = Filename.temp_file "schedule_consumer_dispatch_test" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path
;;

let rm_rf dir =
  let rec rm path =
    if Sys.file_exists path then
      if Sys.is_directory path then begin
        Sys.readdir path |> Array.iter (fun entry -> rm (Filename.concat path entry));
        Unix.rmdir path
      end
      else Sys.remove path
  in
  try rm dir with
  | _ -> ()
;;

let rec mkdir_p path =
  if Sys.file_exists path then ()
  else (
    let parent = Filename.dirname path in
    if not (String.equal parent path) then mkdir_p parent;
    Unix.mkdir path 0o755)
;;

let write_empty_file path =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out_noerr oc) (fun () -> ())
;;

let write_file path content =
  let output = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr output)
    (fun () -> output_string output content)
;;

let read_file path =
  let input = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr input)
    (fun () -> really_input_string input (in_channel_length input))
;;

let rec jsonl_rows_under path =
  if Sys.is_directory path
  then
    Sys.readdir path
    |> Array.to_list
    |> List.concat_map (fun entry -> jsonl_rows_under (Filename.concat path entry))
  else if Filename.check_suffix path ".jsonl"
  then
    read_file path
    |> String.split_on_char '\n'
    |> List.filter_map (fun line ->
      let line = String.trim line in
      if String.equal line "" then None else Some (Yojson.Safe.from_string line))
  else []
;;

let reaction_ledger_dir ~base_path ~keeper_name =
  (* Ask the writer where it writes. Rebuilding the path here made a storage
     generation bump silently point the test at an empty old namespace. *)
  Masc.Keeper_reaction_ledger.store_dir ~base_path ~keeper_name
;;

let write_malformed_reaction_ledger_row ~base_path ~keeper_name =
  let month_dir =
    Filename.concat (reaction_ledger_dir ~base_path ~keeper_name) "2026-01"
  in
  mkdir_p month_dir;
  write_file (Filename.concat month_dir "01.jsonl") "not-json\n"
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Eio.Switch.run
  @@ fun sw ->
  let pool =
    Domain_pool.create
      ~sw
      ~domain_count:1
      (Eio.Stdenv.domain_mgr env)
  in
  Eio.Switch.on_release sw (fun () -> rm_rf dir);
  Masc_test_deps.adopt_workspace dir;
  Unix.putenv "MASC_TEST_ALLOW_HOME_BASE_PATH" "1";
  Board.reset_global_for_test ();
  Board_dispatch.reset_for_test ();
  Result.get_ok (Board_dispatch.init_jsonl
    ~base_path:(Env_config_core.base_path ())
    ~recipient_lookup:Recipient_lookup.none_declared ());
  let config = Workspace.default_config dir in
  ignore (Workspace.init config ~agent_name:(Some "test"));
  (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
   | Ok _ -> ()
   | Error error -> fail (Keeper_owner_registry.install_error_to_string error));
  Executor_pool_ref.For_testing.with_pool
    (Domain_pool.executor_pool pool)
    (fun () -> f config)
;;

let human id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Human_operator; display_name = None }
;;

let automated id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Automated_actor; display_name = None }
;;

let keeper_meta_for_name keeper_name =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String ("trace-" ^ keeper_name)
        ])
  with
  | Ok meta -> meta
  | Error msg -> fail ("keeper meta parse failed: " ^ msg)
;;

(* A snapshot alone does not make a keeper readable. Effective metadata merges
   the snapshot with the keeper's declared profile, and since #32078 a keeper
   that declares none is rejected outright ("sandbox_profile is required"), so
   the wake path cannot see a target registered by snapshot only. *)
let declare_keeper_profile config keeper_name =
  let path =
    Config_dir_resolver.keeper_toml_path_for_base_path
      ~base_path:config.Workspace_utils.base_path
      keeper_name
  in
  if not (Sys.file_exists path)
  then (
    mkdir_p (Filename.dirname path);
    write_file path "[keeper]\ninstructions = \"test keeper\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\n")
;;

let persist_keeper_meta ?proactive_enabled config keeper_name =
  let meta =
    let meta = keeper_meta_for_name keeper_name in
    match proactive_enabled with
    | None -> meta
    | Some enabled ->
      { meta with
        activation_mode = (if enabled then Masc.Keeper_activation_mode.Autonomous else On_demand)
      }
  in
  declare_keeper_profile config keeper_name;
  (match Keeper_meta_store.replace_snapshot config meta with
   | Ok () -> ()
   | Error detail -> fail ("keeper meta write failed: " ^ detail));
  meta
;;

let register_keeper ?proactive_enabled config keeper_name =
  let meta =
    let meta = keeper_meta_for_name keeper_name in
    match proactive_enabled with
    | None -> meta
    | Some enabled ->
      { meta with
        activation_mode = (if enabled then Masc.Keeper_activation_mode.Autonomous else On_demand)
      }
  in
  declare_keeper_profile config keeper_name;
  (match
     Keeper_owner_registry.create_meta
       ~base_path:config.Workspace_utils.base_path
       meta
   with
   | Ok (Some _) -> ()
   | Ok None -> fail "owner metadata creation removed its snapshot"
   | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
  Keeper_registry.For_testing.register
    ~base_path:config.Workspace_utils.base_path
    keeper_name
    meta
;;

let register_offline_keeper ?proactive_enabled config keeper_name =
  let meta =
    let meta = keeper_meta_for_name keeper_name in
    match proactive_enabled with
    | None -> meta
    | Some enabled ->
      { meta with
        activation_mode = (if enabled then Masc.Keeper_activation_mode.Autonomous else On_demand)
      }
  in
  declare_keeper_profile config keeper_name;
  (match
     Keeper_owner_registry.create_meta
       ~base_path:config.Workspace_utils.base_path
       meta
   with
   | Ok (Some _) -> ()
   | Ok None -> fail "owner metadata creation removed its snapshot"
   | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
  ignore
    (Keeper_registry.register_offline
       ~base_path:config.Workspace_utils.base_path
       keeper_name
       meta)
;;

let dashboard_schedule_row_exn dashboard ~schedule_id =
  let open Yojson.Safe.Util in
  match
    dashboard
    |> member "requests"
    |> to_list
    |> List.find_opt (fun row ->
      String.equal (row |> member "schedule_id" |> to_string) schedule_id)
  with
  | Some row -> row
  | None -> fail ("schedule missing from dashboard projection: " ^ schedule_id)
;;

let inbox_failures config =
  let open Yojson.Safe.Util in
  let response = Server_dashboard_schedule_projection.scheduled_automation_failures_json config in
  check string "failure selection is available" "ok" (member "status" response |> to_string);
  member "requests" response |> to_list
;;

let board_post_payload =
  `Assoc
    [ "kind", `String "masc.board_post"
    ; ( "body"
      , `Assoc
          [ "title", `String "Scheduled check-in"
          ; "content", `String "Daily schedule fired"
          ; "author", `String "schedule-bot"
          ; "hearth", `String "ops"
          ; "ttl_hours", `Int 0
          ; "meta", `Assoc [ "purpose", `String "test" ]
          ] )
    ]
;;

let keeper_wake_payload_for keeper_name =
  `Assoc
    [ "kind", `String "masc.keeper_wake"
    ; ( "body"
      , `Assoc
          [ "keeper_name", `String keeper_name
          ; "title", `String "Scheduled lane wake"
          ; "message", `String "Run the scheduled maintenance lane now."
          ; "urgency", `String "immediate"
          ] )
    ]
;;

let keeper_wake_payload = keeper_wake_payload_for "schedule-keeper"

let keeper_wake_payload_with_result_delivery channel =
  match
    Schedule_payload_projection.set_keeper_wake_result_delivery
      ~payload:keeper_wake_payload
      ~channel:(Some channel)
  with
  | Ok payload -> payload
  | Error detail -> fail detail
;;

let unsupported_payload =
  `Assoc
    [ "kind", `String "legacy.unsupported_scheduler_payload"
    ; "body", `Assoc [ "message", `String "This payload is not in the schedule consumer catalog." ]
    ]
;;

let canonical_keeper_wake_receipt_fields () =
  [ "kind", `String "masc.keeper_wake.enqueued"
  ; "keeper_name", `String "schedule-keeper"
  ; "schedule_instance_id", `String "canonical-instance"
  ; "schedule_id", `String "canonical-schedule"
  ; "urgency", `String "immediate"
  ; "post_id", `String "canonical-occurrence"
  ; "queue", `String "keeper_event_queue"
  ; "stimulus", `String "schedule_due"
  ; "stimulus_id", `String "canonical-occurrence"
  ; "result_delivery_policy", `String "none"
  ; "reaction_ledger_status", `String "recorded"
  ; "reaction_ledger_error", `Null
  ; "occurrence_status", `String "awaiting_ack"
  ; "activation_status", `String "deferred"
  ; "activation_reason", `String "owner_unknown"
  ; "activation_detail", `String "owner metadata unavailable"
  ]
;;

let set_receipt_field name value fields =
  (name, value) :: List.remove_assoc name fields
;;

let test_keeper_wake_receipt_decoder_rejects_noncanonical_shapes () =
  let canonical = canonical_keeper_wake_receipt_fields () in
  (match Server_schedule_consumers.dispatch_receipt_of_detail (`Assoc canonical) with
   | Ok _ -> ()
   | Error detail -> fail ("canonical receipt rejected: " ^ detail));
  let reject label fields =
    match Server_schedule_consumers.dispatch_receipt_of_detail (`Assoc fields) with
    | Error _ -> ()
    | Ok _ -> fail (label ^ " was accepted")
  in
  reject
    "recorded receipt carrying an error"
    (canonical
     |> set_receipt_field "reaction_ledger_error" (`String "unexpected"));
  reject
    "reaction ledger error without failure status"
    (canonical
     |> set_receipt_field "reaction_ledger_status" `Null
     |> set_receipt_field "reaction_ledger_error" (`String "unexpected"));
  reject
    "signaled activation carrying deferred reason"
    (canonical
     |> set_receipt_field "activation_status" (`String "signaled"));
  reject
    "detail-free activation reason carrying detail"
    (canonical
     |> set_receipt_field "activation_reason" (`String "autoboot_disabled"));
  reject
    "terminal occurrence carrying deferred activation"
    (canonical
     |> set_receipt_field "occurrence_status" (`String "already_acked"));
  reject
    "awaiting occurrence carrying not-required activation"
    (canonical
     |> set_receipt_field "activation_status" (`String "not_required")
     |> set_receipt_field "activation_reason" `Null
     |> set_receipt_field "activation_detail" `Null);
  reject
    "unknown result delivery policy"
    (canonical
     |> set_receipt_field "result_delivery_policy" (`String "best_effort"))
;;

let create_board_schedule config =
  match
    Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id:"board-sched-1"
      ~requested_at:100.0 ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent") ~due_at:200.0
      ~payload:board_post_payload ~source:Schedule_domain.Operator_request ()
  with
  | Ok request -> request
  | Error err ->
    fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let create_keeper_wake_schedule ?recurrence config =
  match
    Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id:"keeper-wake-sched-1"
      ~requested_at:100.0 ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent") ~due_at:200.0
      ~payload:keeper_wake_payload ~source:Schedule_domain.Operator_request
      ?recurrence ()
  with
  | Ok request -> request
  | Error err ->
    fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let create_routed_keeper_wake_schedule ?recurrence config channel =
  match
    Schedule_service.create
      config
      ~runner_tick_sec
      ~now:100.0
      ~schedule_id:"keeper-wake-routed-sched-1"
      ~requested_at:100.0
      ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent")
      ~due_at:200.0
      ~payload:(keeper_wake_payload_with_result_delivery channel)
      ~source:Schedule_domain.Operator_request
      ?recurrence
      ()
  with
  | Ok request -> request
  | Error err ->
    fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let create_named_keeper_wake_schedule ?recurrence config ~schedule_id ~keeper_name =
  match
    Schedule_service.create
      config
      ~runner_tick_sec
      ~now:100.0
      ~schedule_id
      ~requested_at:100.0
      ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent")
      ~due_at:200.0
      ~payload:(keeper_wake_payload_for keeper_name)
      ~source:Schedule_domain.Operator_request
      ?recurrence
      ()
  with
  | Ok request -> request
  | Error error ->
    fail ("create failed: " ^ Schedule_service.service_error_to_string error)
;;

let create_unsupported_schedule config =
  match
    Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id:"unsupported-live-sched"
      ~requested_at:100.0 ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent") ~due_at:200.0
      ~payload:unsupported_payload ~source:Schedule_domain.Operator_request ()
  with
  | Ok request -> request
  | Error err ->
    fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let create_invalid_keeper_wake_schedule config =
  let payload =
    `Assoc
      [ "kind", `String "masc.keeper_wake"
      ; ( "body"
        , `Assoc
            [ "keeper_name", `String "../bad"
            ; "message", `String "This must not report success."
            ] )
      ]
  in
  match
    Schedule_service.create config ~runner_tick_sec ~now:100.0 ~schedule_id:"invalid-keeper-wake-sched"
      ~requested_at:100.0 ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent") ~due_at:200.0
      ~payload ~source:Schedule_domain.Operator_request ()
  with
  | Ok request -> request
  | Error err ->
    fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let tick_ok ?clock ?(consumer = Server_schedule_consumers.consumer) config ~now =
  match
    Schedule_runner.tick ~pending_settlements:[] ~consumer ?clock config ~now
      ~retention_days:Schedule_store.terminal_schedule_retention_days
  with
  | Ok result -> result
  | Error err -> fail (Schedule_runner.tick_failure_to_string err)
;;

let find_wake
      state
      ~schedule_instance_id
      ~schedule_id
      ~due_at
      ~payload_digest
  =
  List.find_opt
    (fun (wake : Schedule_domain.wake_record) ->
       String.equal wake.schedule_instance_id schedule_instance_id
       && String.equal wake.schedule_id schedule_id
       && Float.equal wake.due_at due_at
       && String.equal wake.payload_digest payload_digest)
    state.Schedule_store.wakes
;;

let single_occurrence_id (result : Schedule_runner.tick_result) =
  match result.emitted with
  | [ signal ] -> Schedule_occurrence_id.to_string signal.occurrence_id
  | signals ->
    failf "expected one emitted schedule occurrence, got %d" (List.length signals)
;;

let pending_selection_exn ~base_path ~keeper_name =
  match
    select_queue_entry
      ~base_path
      ~keeper_name
      ~now:(Unix.gettimeofday ())
      ~ready:(fun _ -> true)
  with
  | Ok (Some selection) -> selection
  | Ok None -> fail "expected pending keeper selection"
  | Error detail -> fail detail
;;

let runner_status_json_after_dispatches (result : Schedule_runner.tick_result) =
  Schedule_runner_status.reset_for_test ();
  let wake_enqueue_counts =
    Server_bootstrap_maintenance.wake_enqueue_counts_of_dispatches result.dispatches
  in
  Schedule_runner_status.record_tick_ok
    ~wake_enqueue_counts
    ~started_at:201.0
    ~finished_at:201.25
    result;
  Schedule_runner_status.snapshot ()
  |> Schedule_runner_status.snapshot_to_yojson ~now:201.5 ~stale_after_sec:10.0
;;

let test_board_post_schedule_is_rejected_without_mutation () =
  with_workspace
  @@ fun config ->
  let request = create_board_schedule config in
  let result = tick_ok config ~now:201.0 in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "dispatch status" "unsupported"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing"
   | Some stored ->
     check string "schedule failed" "failed"
       (Schedule_domain.schedule_status_to_string stored.status));
  check int "board remains unchanged" 0
    (List.length (Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~limit:10 ()))
;;

(* An absent owner rejects this occurrence without enqueueing it. The
   recurring schedule remains usable when that owner is created later. *)
let test_keeper_wake_for_absent_owner_preserves_recurrence () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let interval_sec = 60 in
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec })
      config
  in
  let result = tick_ok config ~now:201.0 in
  check int "one dispatch" 1 (List.length result.dispatches);
  let dispatch = List.hd result.dispatches in
  check string "the absent owner occurrence fails" "failed"
    (Schedule_runner.dispatch_status_to_string dispatch.status);
  (match dispatch.error with
   | Some detail ->
     check bool "the failure names the absent owner" true
       (String_util.contains_substring
          detail
          "absent from the keeper store keeper=schedule-keeper")
   | None -> fail "dispatch error detail missing");
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing"
   | Some stored ->
     check string "the recurring schedule remains scheduled" "scheduled"
       (Schedule_domain.schedule_status_to_string stored.status);
     check (float 0.001) "the next occurrence keeps its interval anchor" 260.0
       stored.due_at);
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing wake record"
   | Some wake ->
     check string "the wake record is failed" "failed"
       (Schedule_domain.wake_status_to_string wake.status);
     check bool "the wake record keeps the reason" true
       (match wake.error with
        | Some error ->
          String_util.contains_substring error "absent from the keeper store"
        | None -> false);
     check bool "no enqueue receipt is written" true (wake.detail = None));
  let open Yojson.Safe.Util in
  (match inbox_failures config with
   | [ row ] ->
     check string "a failed occurrence still counts on a live schedule" request.schedule_instance_id
       (row |> member "schedule_instance_id" |> to_string);
     check (option string) "inbox keeps the dispatch failure" dispatch.error
       (row |> member "last_wake" |> member "error" |> to_string_option)
   | _ -> fail "expected the failed occurrence");
  check int "nothing was enqueued for the absent owner" 0
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot ~base_path keeper_name));
  check int "the failed occurrence is not retried before the next due" 0
    (List.length (tick_ok config ~now:259.0).dispatches);
  let (_ : Keeper_registry_types.registry_entry) = register_keeper config keeper_name in
  let next = tick_ok config ~now:260.0 in
  check int "the next occurrence dispatches after the owner appears" 1
    (List.length next.dispatches);
  let next_dispatch = List.hd next.dispatches in
  check string "the next occurrence is accepted" "succeeded"
    (Schedule_runner.dispatch_status_to_string next_dispatch.status);
  check bool "the next occurrence has its own identity" false
    (String.equal
       (Schedule_occurrence_id.to_string dispatch.occurrence_id)
       (Schedule_occurrence_id.to_string next_dispatch.occurrence_id));
  check int "only the new occurrence is enqueued" 1
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot ~base_path keeper_name));
  let state = Schedule_store.read_state config in
  let wakes = List.filter
      (fun (wake : Schedule_domain.wake_record) ->
         String.equal wake.schedule_id request.schedule_id)
      state.wakes in
  check int "a later success clears the failure from the inbox" 0
    (List.length (inbox_failures config));
  check int "the failed and accepted receipts both remain" 2 (List.length wakes);
  (match List.find_opt
     (fun (wake : Schedule_domain.wake_record) -> Float.equal wake.due_at request.due_at)
     wakes with
   | Some wake ->
     check string "the old failure is not rewritten as success" "failed"
       (Schedule_domain.wake_status_to_string wake.status)
   | None -> fail "the failed occurrence receipt disappeared");
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | Some stored ->
    check string "the recurrence stays scheduled" "scheduled"
      (Schedule_domain.schedule_status_to_string stored.status);
    check (float 0.001) "accepted occurrence advances again" 320.0 stored.due_at
  | None -> fail "the recurring schedule disappeared"
;;

(* A file the store holds under the name but cannot decode as current is
   not absence: boot re-materialises the Keeper from its declaration, so the
   stimulus is enqueued and activation defers with the decode detail. *)
let test_keeper_wake_for_not_current_owner_meta_is_retained () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  declare_keeper_profile config keeper_name;
  let meta_path = Keeper_types_profile.keeper_meta_path config keeper_name in
  mkdir_p (Filename.dirname meta_path);
  (match Masc_test_deps.current_meta_json_fixture ~name:keeper_name () with
   | `Assoc fields ->
     write_file
       meta_path
       (Yojson.Safe.pretty_to_string (`Assoc (("generation", `Int 0) :: fields)))
   | _ -> fail "keeper meta fixture must be a JSON object");
  (match Keeper_meta_store.read_meta_file_path_presence meta_path with
   | Ok (Keeper_meta_store.Meta_not_current _) -> ()
   | Ok Keeper_meta_store.Meta_absent -> fail "fixture meta file is missing"
   | Ok (Keeper_meta_store.Meta_present _) -> fail "fixture meta decoded as current"
   | Error detail -> fail ("fixture meta was refused: " ^ detail));
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "the stimulus is enqueued durably" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  check int "one stimulus waits for the re-materialised owner" 1
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot ~base_path keeper_name));
  match
    Schedule_store.last_wake_for_schedule_instance
      (Schedule_store.read_state config)
      ~schedule_instance_id:request.schedule_instance_id
      ~schedule_id:request.schedule_id
  with
  | None -> fail "missing wake record"
  | Some wake ->
    (match wake.detail with
     | None -> fail "wake detail missing"
     | Some detail ->
       let open Yojson.Safe.Util in
       check string "activation deferred" "deferred"
         (detail |> member "activation_status" |> to_string);
       check string "a not-current file is its own reason" "owner_not_current"
         (detail |> member "activation_reason" |> to_string);
       check bool "and carries the decode detail" true
         (String.length (detail |> member "activation_detail" |> to_string) > 0);
       (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
        | Ok
            (Server_schedule_consumers.Keeper_wake_enqueued
              { activation_outcome =
                  Server_schedule_consumers.Keeper_wake_activation_deferred
                    (Server_schedule_consumers.Keeper_wake_activation_owner_not_current _)
              ; _
              }) ->
          ()
        | Ok _ -> fail "receipt decoded to a different activation outcome"
        | Error reason -> fail ("receipt did not decode: " ^ reason)))
;;

let keeper_receipt_payload_of receipt_key =
  `Assoc
    [ "kind", `String "masc.keeper_wake"
    ; ( "body"
      , `Assoc
          [ "keeper_name", `String "schedule-keeper"
          ; "title", `String "Run result"
          ; "message", `String "[github_run_watch] o/r run 1 completed: success"
          ; "delivery", `String "receipt"
          ; "receipt_key", `String receipt_key
          ] )
    ]
;;

let keeper_receipt_key = "schedule-receipt:consumer-test-1"
let keeper_receipt_payload = keeper_receipt_payload_of keeper_receipt_key

let patchbay_clock ?(wake="now") ?(authority="") ?channel
    ?(recurrence=Schedule_domain.One_shot) config =
  let base_path = config.Workspace_utils.base_path in
  let config_root = (Config_dir_resolver.resolve_for_base_path ~base_path).config_root.path in
  let patches = Filename.concat config_root "patches" in
  mkdir_p patches;
  let path = Filename.concat patches "radio.toml" in
  write_file path
    (Printf.sprintf {|[patch]
name = "Radio"
enabled = true
%s

[[cables]]
id = "prepare"
from = "schedule:radio-clock.out.tick"
to = "keeper:schedule-keeper.in.inbox"
wake = "%s"
when = "any"

[[cables]]
id = "other-keeper"
from = "schedule:radio-clock.out.tick"
to = "keeper:clock-owner.in.inbox"
wake = "now"
when = "any"
|} authority wake);
  let keeper_name = "schedule-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let payload =
    `Assoc
      [ "kind", `String "masc.keeper_wake"
      ; "body", `Assoc
          [ "keeper_name", `String keeper_name
          ; "message", `String "Plan today's jazz edition."
          ; "delivery", `String "patchbay"
          ]
      ]
  in
  let payload =
    Schedule_payload_projection.set_keeper_wake_result_delivery ~payload ~channel |> Result.get_ok in
  match Schedule_service.create config ~runner_tick_sec ~now:100.0
      ~schedule_id:"radio-clock" ~requested_at:100.0 ~recurrence
      ~requested_by:(human "operator") ~scheduled_by:(human "operator")
      ~due_at:200.0 ~payload ~source:Schedule_domain.Operator_request () with
  | Ok request -> request, path
  | Error err -> fail (Schedule_service.service_error_to_string err)
;;

let radio_channel () =
  Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "team-1")
    ~channel_id:"private-radio-channel" ~thread_ts:(Some "1710000000.100")
    ~user_id:"user-1" |> Result.get_ok
;;

let queued_radio_wakes config =
  Keeper_registry_event_queue.snapshot ~base_path:config.Workspace_utils.base_path "schedule-keeper"
  |> Keeper_event_queue.to_list |> List.filter_map Keeper_event_queue.scheduled_wake
;;

let cancel_radio_clock config =
  match Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
      ~schedule_id:"radio-clock" ~cancelled_by:(human "operator") ~reason:"cancel the show"
      ~withdraw_queued_wakes:(Keeper_schedule_cancel_withdrawal.run config) with
  | Ok _ -> ()
  | Error error -> fail (Schedule_service.service_error_to_string error)
;;

(* A cable that wakes joins the clock to its Keeper's inbox, so the scheduler
   queues the occurrence itself: the row keeps the schedule's message and
   where its result goes, and no other Keeper is given the tick. *)
let test_patchbay_clock_keeps_its_reply_destination () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let channel = radio_channel () in
  let request, _ = patchbay_clock ~channel config in
  let result = tick_ok config ~now:201.0 in
  let occurrence = single_occurrence_id result in
  (match result.dispatches with
   | [{ status = Schedule_runner.Dispatch_succeeded; detail = Some detail; _ }] ->
       (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
        | Ok (Keeper_wake_enqueued { post_id; _ }) ->
            check string "the receipt names the queued occurrence" occurrence post_id
        | _ -> fail "expected the scheduler's own wake receipt")
   | _ -> fail "the clock did not dispatch");
  (match queued_radio_wakes config with
   | [{ result_delivery = Some actual; message; schedule_id; occurrence_id; _ }] ->
       check string "original clock" request.schedule_id schedule_id;
       check string "original occurrence" occurrence occurrence_id;
       check bool "same conversation" true (Keeper_continuation_channel.same_route channel actual);
       check string "the schedule's own message" "Plan today's jazz edition." message
   | _ -> fail "expected exactly one Keeper wake");
  check int "another Keeper never receives the tick" 0
    (Keeper_registry_event_queue.snapshot ~base_path "clock-owner" |> Keeper_event_queue.length)
;;

let test_patchbay_recurring_wake ~reply () =
  with_workspace @@ fun config ->
  let channel = if reply then Some (radio_channel ()) else None in
  let recurrence = Schedule_domain.Interval { interval_sec = 60 } in
  let request, _ = patchbay_clock ?channel ~recurrence config in
  let initial = tick_ok config ~now:201.0 in
  let first = single_occurrence_id initial in
  let next = tick_ok config ~now:261.0 in
  let expected =
    if reply then begin
      let second = single_occurrence_id next in
      check bool "a new reply replaces the earlier one" false (String.equal first second);
      second
    end else begin
      (match next.held with
       | [{reason = Schedule_runner.Previous_occurrence_unconsumed; _}] -> ()
       | _ -> fail "an interval waits for its previous occurrence");
      first
    end
  in
  (match queued_radio_wakes config with
   | [wake] ->
       check string "bounded queue" expected wake.occurrence_id;
       check string "same instance" request.schedule_instance_id wake.schedule_instance_id
   | _ -> fail "one pending occurrence expected");
  cancel_radio_clock config;
  check int "cancelling the clock withdraws its pending show" 0 (List.length (queued_radio_wakes config))
;;

let test_patchbay_next_tick ~cancel () =
  with_workspace @@ fun config ->
  let param = Runtime_settings.keeper_turn_tick_sec in
  Fun.protect ~finally:(fun () -> Runtime_params.clear param) (fun () ->
    (match Runtime_params.set param (Env_config_keeper.KeeperKeepalive.Every 60.) with
     | Ok () -> () | Error why -> fail why);
    let request, _ = patchbay_clock ~wake:"at_tick" ~channel:(radio_channel ()) config in
    let boundary = Keeper_keepalive_signal.next_turn_tick ~now:request.due_at ~keeper_name:"schedule-keeper" in
    let before = tick_ok config ~now:request.due_at in
    (match before.held with
     | [{reason = Schedule_runner.Waiting_until until; _}] ->
         check (float 0.001) "next Keeper tick" boundary until
     | _ -> fail "the next tick was not held");
    check int "no early queue admission" 0 (List.length (queued_radio_wakes config));
    if cancel then cancel_radio_clock config;
    ignore (tick_ok config ~now:boundary : Schedule_runner.tick_result);
    check int "only a live schedule fires at the boundary" (if cancel then 0 else 1)
      (List.length (queued_radio_wakes config)))
;;

(* A person owns the Keeper of the clock. [run] gets the lines that make the
   clock's patch the operator's, and that person's own. *)
let with_a_persons_radio_keeper config run =
  Masc_test_rbac_fixture.with_fixture ~base_path:config.Workspace_utils.base_path
    (fun (people : Masc_test_rbac_fixture.t) ->
       Masc_test_rbac_fixture.create_person_keeper people ~owner:people.worker_user_id
         ~keeper_id:"listener" ~engine_name:"schedule-keeper";
       run ~operators:"operator_authority = true"
         ~owners:
           (Printf.sprintf "owner = %S"
              (Authz_types.User_id.to_string people.worker_user_id)))
;;

let queued_for_radio_keeper config =
  Keeper_registry_event_queue.snapshot ~base_path:config.Workspace_utils.base_path "schedule-keeper"
  |> Keeper_event_queue.to_list
;;

(* The scheduler's own row says nothing of the patch that wired it, and a
   person's Keeper opens no turn for it. The row the cable writes opens one,
   and wakes as the cable says. *)
let test_a_clock_opens_a_turn_of_a_persons_keeper ~wake ~urgency () =
  List.iter
    (fun patch ->
       with_workspace @@ fun config ->
       with_a_persons_radio_keeper config @@ fun ~operators ~owners ->
       let authority = match patch with `Operators -> operators | `Owners -> owners in
       ignore (patchbay_clock ~wake ~authority config : Schedule_domain.schedule_request * string);
       let result = tick_ok config ~now:201.0 in
       check (list string) "the occurrence is handed over" [ "succeeded" ]
         (List.map
            (fun (dispatch : Schedule_runner.dispatch_result) ->
               Schedule_runner.dispatch_status_to_string dispatch.status)
            result.dispatches);
       match queued_for_radio_keeper config with
       | [ row ] ->
         check bool "its turn opens for the row" true
           (Keeper_person_wake.opens_a_turn ~keeper_name:"schedule-keeper" row);
         check bool "the row wakes as the cable says" true (row.urgency = urgency)
       | rows -> failf "expected one row, got %d" (List.length rows))
    [ `Operators; `Owners ]
;;

(* An operator's patch is admitted without asking whose Keeper it is. While
   that cannot be read, no row is known to open a turn, so the occurrence
   stays with the scheduler. *)
let test_a_clock_waits_while_the_owner_is_unread () =
  with_workspace @@ fun config ->
  with_a_persons_radio_keeper config @@ fun ~operators ~owners:(_ : string) ->
  ignore (patchbay_clock ~authority:operators config : Schedule_domain.schedule_request * string);
  let statuses (result : Schedule_runner.tick_result) =
    List.map
      (fun (dispatch : Schedule_runner.dispatch_result) ->
         Schedule_runner.dispatch_status_to_string dispatch.status)
      result.dispatches
  in
  check (list string) "the occurrence is not handed over" [ "failed" ]
    (Masc_test_rbac_fixture.with_unreadable_zone (fun () ->
       statuses (tick_ok config ~now:201.0)));
  check int "and leaves no row" 0 (List.length (queued_for_radio_keeper config));
  check (list string) "the same occurrence is handed over later" [ "succeeded" ]
    (statuses (tick_ok config ~now:202.0));
  check (list bool) "as a row its turn opens for" [ true ]
    (List.map
       (Keeper_person_wake.opens_a_turn ~keeper_name:"schedule-keeper")
       (queued_for_radio_keeper config))
;;

(* Only the scheduler's row keeps where the result of a schedule goes. No
   patch can make a person's Keeper open a turn for it, so the occurrence ends
   with its reason and the schedule goes on to the next. *)
let test_a_clock_that_replies_ends_at_a_persons_keeper () =
  with_workspace @@ fun config ->
  with_a_persons_radio_keeper config @@ fun ~operators:(_ : string) ~owners ->
  let request, (_ : string) =
    patchbay_clock ~authority:owners ~channel:(radio_channel ())
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config
  in
  (match (tick_ok config ~now:201.0).dispatches with
   | [ { status = Schedule_runner.Dispatch_failed; error = Some detail; _ } ] ->
     check string "the failure is the patchbay's refusal"
       (Patchbay_kept_sources.schedule_tick_refusal_to_string Patchbay_kept_sources.Reply_has_no_row)
       detail
   | _ -> fail "the occurrence was not refused");
  check int "no row is left for the Keeper" 0 (List.length (queued_for_radio_keeper config));
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "schedule missing"
  | Some stored ->
    check string "the schedule goes on" "scheduled"
      (Schedule_domain.schedule_status_to_string stored.status);
    check (float 0.001) "to its next occurrence" 260.0 stored.due_at
;;
let rec queue_holds_schedule_wake queue =
  match Keeper_event_queue.dequeue queue with
  | None -> false
  | Some (stimulus, rest) ->
    (match stimulus.payload with
     | Keeper_event_queue.Schedule_due _ -> true
     | _ -> queue_holds_schedule_wake rest)
;;

let test_keeper_wake_with_receipt_delivery_writes_a_receipt_and_no_wake_message () =
  with_workspace
  @@ fun config ->
  let request =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0
        ~schedule_id:"keeper-receipt-sched-1" ~requested_at:100.0
        ~requested_by:(human "operator") ~scheduled_by:(automated "scheduler-agent")
        ~due_at:200.0 ~payload:keeper_receipt_payload
        ~source:Schedule_domain.Operator_request ()
    with
    | Ok request -> request
    | Error err -> fail ("create failed: " ^ Schedule_service.service_error_to_string err)
  in
  let result =
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      tick_ok config ~now:201.0)
  in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "dispatch status" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing wake record"
   | Some wake ->
     (match wake.detail with
      | None -> fail "wake detail missing"
      | Some detail ->
        (match Server_schedule_consumers.dispatch_receipt_of_detail detail with
         | Ok
             (Server_schedule_consumers.Keeper_receipt_delivered
               { keeper_name; schedule_instance_id; schedule_id }) ->
           check string "receipt keeper" "schedule-keeper" keeper_name;
           check string "receipt schedule instance" request.schedule_instance_id
             schedule_instance_id;
           check string "receipt schedule" request.schedule_id schedule_id
         | Ok _ -> fail "detail decoded to a different receipt"
         | Error reason -> fail ("detail did not decode: " ^ reason))));
  let base_path = config.Workspace_utils.base_path in
  (match
     Keeper_client_tool_outbox.load
       ~base_path
       ~keeper_name:"schedule-keeper"
       ~viewer:Keeper_client_tool_outbox.Every_receipt
   with
   | Error detail -> fail detail
   | Ok snapshot ->
     check bool "the outbox holds a receipt whose call id is the receipt key"
       true
       (Keeper_client_tool_outbox.contains_call snapshot ~call_id:keeper_receipt_key);
     check bool "no receipt is under the schedule id" false
       (Keeper_client_tool_outbox.contains_call snapshot ~call_id:request.schedule_id));
  check bool "no wake message is queued" false
    (queue_holds_schedule_wake
       (Keeper_registry_event_queue.snapshot ~base_path "schedule-keeper"))
;;

(* A guest wrote in a conversation that a clear ended and left nothing of. A
   message the Keeper's model wrote there was written after it read the guest,
   so its receipt puts the guest back on the record. One written since the
   clear puts nobody back. *)
let test_a_receipt_brings_the_writers_its_message_was_written_after
      ~written_in ~names_the_guest ()
  =
  with_workspace
  @@ fun config ->
  let ok = function
    | Ok value -> value
    | Error detail -> fail detail
  in
  let keeper_name = "schedule-keeper" in
  let turn absolute_turn =
    Ids.Turn_ref.make ~trace_id:("trace-" ^ keeper_name) ~absolute_turn
  in
  let base_path = config.Workspace_utils.base_path in
  let place = Keeper_session_record.place ~base_path ~keeper_name in
  let guest = Outside_text_laws.Slack_account (Some "T", "U") in
  Masc_test_deps.start_session_record place;
  ok (Keeper_session_record.enter place [ guest ]);
  Masc_test_deps.clear_session_record place ~next_turn:(turn 2) ~chat_end:0;
  let request =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0
        ~schedule_id:"keeper-receipt-own" ~requested_at:100.0
        ~written_in:{ keeper_name; turn_ref = Some (turn written_in) }
        ~requested_by:(automated keeper_name) ~scheduled_by:(automated keeper_name)
        ~due_at:200.0 ~payload:keeper_receipt_payload
        ~source:Schedule_domain.Automated_request ()
    with
    | Ok request -> request
    | Error err -> fail ("create failed: " ^ Schedule_service.service_error_to_string err)
  in
  (* The dispatch reads the running trace from the Keeper's stored metadata,
     and this workspace has none, so the receipt is delivered as it does. *)
  ok
    (Keeper_schedule_receipt.deliver ~base_path ~keeper_name
       ~origin:(Keeper_continuation_channel.unrouted "test")
       ~receipt_key:(ok (Schedule_supported_kinds.receipt_key_of_string keeper_receipt_key))
       (Keeper_schedule_receipt.Delivered
          { schedule_id = request.schedule_id
          ; message = "the guest asked for a build"
          ; made_in = Keeper_earlier_turns.of_schedule ~keeper_name request
          ; trace_id = Some (ok (Keeper_id.Trace_id.of_string ("trace-" ^ keeper_name)))
          }));
  check bool "the message is in the outbox" true
    (Keeper_client_tool_outbox.contains_call
       (ok
          (Keeper_client_tool_outbox.load ~base_path ~keeper_name
             ~viewer:Keeper_client_tool_outbox.Every_receipt))
       ~call_id:keeper_receipt_key);
  match Keeper_session_record.record place with
  | Outside_text_laws.Recorded writers ->
    check bool "and the guest on the record" names_the_guest (List.mem guest writers)
  | Outside_text_laws.Unrecorded -> fail "the record did not read"
;;

(* A run watch that settles rewrites the row under a new instance id. The
   receipt key is in the body, which the settling keeps. *)
let test_a_settled_run_watch_keeps_the_receipt_under_the_receipt_key () =
  with_workspace
  @@ fun config ->
  let payload =
    `Assoc
      [ "kind", `String "masc.keeper_wake"
      ; ( "body"
        , `Assoc
            [ "keeper_name", `String "schedule-keeper"
            ; "message", `String "merge if green"
            ; "delivery", `String "receipt"
            ; "receipt_key", `String "schedule-receipt:consumer-watch-1"
            ; ( "until_github_run"
              , `Assoc [ "repo", `String "jeong-sik/masc"; "run_id", `Int 5 ] )
            ] )
      ]
  in
  let created =
    match
      Schedule_service.create config ~runner_tick_sec ~now:100.0
        ~schedule_id:"keeper-receipt-watch-1" ~requested_at:100.0
        ~requested_by:(human "operator") ~scheduled_by:(automated "scheduler-agent")
        ~due_at:5000.0 ~payload ~source:Schedule_domain.Operator_request ()
    with
    | Ok request -> request
    | Error err -> fail ("create failed: " ^ Schedule_service.service_error_to_string err)
  in
  (match
     Schedule_run_watch.tick config ~now:150.0 ~runner_tick_sec
       ~read:(fun _ ->
         Ok (Schedule_run_watch.Completed (Some Schedule_run_watch.Success)))
   with
   | Ok [ _ ] -> ()
   | Ok outcomes -> failf "expected one watch outcome, got %d" (List.length outcomes)
   | Error detail -> fail detail);
  let settled =
    match Schedule_store.get_schedule config ~schedule_id:created.schedule_id with
    | Some request -> request
    | None -> fail "settled schedule missing"
  in
  check bool "the settle issued a new instance id" false
    (String.equal created.schedule_instance_id settled.schedule_instance_id);
  let result =
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      tick_ok config ~now:201.0)
  in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "dispatch status" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  match
    Keeper_client_tool_outbox.load
      ~base_path:config.Workspace_utils.base_path
      ~keeper_name:"schedule-keeper"
      ~viewer:Keeper_client_tool_outbox.Every_receipt
  with
  | Error detail -> fail detail
  | Ok snapshot ->
    check bool "the receipt is under the receipt key" true
      (Keeper_client_tool_outbox.contains_call
         snapshot
         ~call_id:"schedule-receipt:consumer-watch-1");
    check bool "no receipt is under the schedule id" false
      (Keeper_client_tool_outbox.contains_call snapshot ~call_id:created.schedule_id);
    check bool "no receipt is under the first instance id" false
      (Keeper_client_tool_outbox.contains_call
         snapshot
         ~call_id:created.schedule_instance_id)
;;

let create_receipt_schedule config ~schedule_id ~now ~due_at ~receipt_key =
  match
    Schedule_service.create config ~runner_tick_sec ~now ~schedule_id
      ~requested_at:now ~requested_by:(human "operator")
      ~scheduled_by:(automated "scheduler-agent") ~due_at
      ~payload:(keeper_receipt_payload_of receipt_key)
      ~source:Schedule_domain.Operator_request ()
  with
  | Ok request -> request
  | Error err -> fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let outbox_snapshot config =
  match
    Keeper_client_tool_outbox.load
      ~base_path:config.Workspace_utils.base_path
      ~keeper_name:"schedule-keeper"
      ~viewer:Keeper_client_tool_outbox.Every_receipt
  with
  | Ok snapshot -> snapshot
  | Error detail -> fail detail
;;

let test_receipt_schedule_retries_while_a_configured_route_is_unavailable () =
  with_workspace
  @@ fun config ->
  let original_runtime = Runtime.For_testing.snapshot () in
  let original_startup = Runtime_startup_state.get () in
  let original_catalog = Llm_provider.Catalog_snapshot.current () in
  let path = Filename.concat config.Workspace_utils.base_path "runtime.toml" in
  Fun.protect
    ~finally:(fun () ->
      Runtime.For_testing.restore original_runtime;
      Runtime_startup_state.set original_startup;
      Llm_provider.Catalog_snapshot.publish original_catalog)
    (fun () ->
       ignore (persist_keeper_meta config "schedule-keeper");
       let catalog =
         match Llm_provider.Model_catalog.of_toml_string ~source:"schedule-receipt-fixture"
           {|[[models]]
model_id = "unrelated-fixture"
base = "openai_chat"
max_context_tokens = 8192
|} with
         | Ok catalog -> catalog
         | Error detail -> fail detail
       in
       Llm_provider.Catalog_snapshot.publish
         (Masc_test_deps.admit_catalogs ~models:(Some catalog) ~providers:None);
       write_file path
         {|[providers.codex]
protocol = "codex-app-server"
command = "/bin/false"
[models.codex]
api-name = "gpt-fixture"
max-context = 400000
[codex.codex]
[providers.http]
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:1"
[models.http]
api-name = "unavailable-receipt-fixture"
max-context = 400000
[http.http]
[runtime]
default = "codex.codex"
[runtime.assignments]
schedule-keeper = "http.http"
|};
       (match Runtime.init_default_degraded_report ~config_path:path with
        | Ok (Runtime.Initialized_degraded _) -> ()
        | Ok Runtime.Initialized -> fail "the configured HTTP runtime must be unavailable"
        | Error error -> fail (Runtime.strict_init_error_to_string error));
       (match Runtime.resolve_assignment "http.http" with
        | `Unavailable _ -> ()
        | `Missing | `Lane _ -> fail "the catalog must withhold the assigned binding");
       let schedule_id = "wait-for-receipt-route" in
       let receipt_key = "schedule-receipt:route-recovery" in
       ignore (create_receipt_schedule config ~schedule_id ~now:100.0 ~due_at:200.0 ~receipt_key);
       let stored_status () =
         match Schedule_store.get_schedule config ~schedule_id with
         | Some stored -> stored.status
         | None -> fail "the schedule disappeared"
       in
       let first = tick_ok config ~now:201.0 in
       check int "the runner attempted the unavailable route" 1 (List.length first.dispatches);
       check string "the original schedule stays due" "due"
         (Schedule_domain.schedule_status_to_string (stored_status ()));
       check bool "no receipt is written during the hold" false
         (Keeper_client_tool_outbox.contains_call (outbox_snapshot config) ~call_id:receipt_key);
       (match Runtime.init_default ~config_path:path with
        | Ok () -> ()
        | Error detail -> fail detail);
       let retried = tick_ok config ~now:202.0 in
       check int "the next tick retries the same schedule" 1 (List.length retried.dispatches);
       check string "the schedule completes once the binding resolves" "succeeded"
         (Schedule_domain.schedule_status_to_string (stored_status ()));
       let outbox = outbox_snapshot config in
       check int "one receipt was written" 1
         (List.length (Keeper_client_tool_outbox.receipt_ids outbox));
       check bool "the original receipt key is delivered" true
         (Keeper_client_tool_outbox.contains_call outbox ~call_id:receipt_key))
;;

(* The schedule id is the Keeper's to pick, so a schedule created again under
   the id of a pruned one is another occurrence. The first one's receipt is
   still in the outbox, unread, and must neither stand for the second nor stop
   the second from writing its own. *)
let test_a_schedule_created_again_after_a_prune_writes_its_own_receipt () =
  with_workspace
  @@ fun config ->
  let first_key = "schedule-receipt:consumer-first" in
  let second_key = "schedule-receipt:consumer-second" in
  let _first =
    create_receipt_schedule config ~schedule_id:"reused-id" ~now:100.0 ~due_at:200.0
      ~receipt_key:first_key
  in
  ignore
    (Executor_pool_ref.For_testing.with_pool_option None (fun () ->
       tick_ok config ~now:201.0));
  (match Schedule_service.prune config with
   | Ok _ -> ()
   | Error err -> fail ("prune failed: " ^ Schedule_service.service_error_to_string err));
  let _second =
    create_receipt_schedule config ~schedule_id:"reused-id" ~now:210.0 ~due_at:300.0
      ~receipt_key:second_key
  in
  ignore
    (Executor_pool_ref.For_testing.with_pool_option None (fun () ->
       tick_ok config ~now:301.0));
  let snapshot = outbox_snapshot config in
  check bool "the first occurrence's receipt is still there" true
    (Keeper_client_tool_outbox.contains_call snapshot ~call_id:first_key);
  check bool "the second occurrence wrote its own" true
    (Keeper_client_tool_outbox.contains_call snapshot ~call_id:second_key)
;;

(* A receipt of another producer under the same text as the schedule id does
   not stand for the schedule's: the schedule writes under its key. *)
let test_a_receipt_of_another_producer_under_the_schedule_id_does_not_stop_the_write () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  (match
     Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
       ~base_path
       ~keeper_name:"schedule-keeper"
       { Keeper_client_tool_outbox.thread_id = "execute_background"
       ; turn_id = "shared-text"
       ; call_id = "shared-text"
       ; tool_name = "tool_execute"
       ; arguments = Keeper_client_tool_outbox.Unknown
       ; response = `Assoc [ "request_id", `String "shared-text" ]
       }
   with
   | Ok () -> ()
   | Error detail -> fail detail);
  let key = "schedule-receipt:consumer-shared" in
  let _request =
    create_receipt_schedule config ~schedule_id:"shared-text" ~now:100.0 ~due_at:200.0
      ~receipt_key:key
  in
  ignore
    (Executor_pool_ref.For_testing.with_pool_option None (fun () ->
       tick_ok config ~now:201.0));
  let snapshot = outbox_snapshot config in
  check bool "the other producer's receipt is untouched" true
    (Keeper_client_tool_outbox.contains_call snapshot ~call_id:"shared-text");
  check bool "the schedule wrote its own" true
    (Keeper_client_tool_outbox.contains_call snapshot ~call_id:key)
;;

let test_keeper_wake_consumer_records_wake_receipt () =
  with_workspace
  @@ fun config ->
  let request = create_keeper_wake_schedule config in
  let result =
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      tick_ok config ~now:201.0)
  in
  let occurrence_id = single_occurrence_id result in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "dispatch status" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  let runner_status = runner_status_json_after_dispatches result in
  let runner_counts =
    Yojson.Safe.Util.(runner_status |> member "last_counts")
  in
  check string "runner health stays ok" "ok"
    Yojson.Safe.Util.(runner_status |> member "status" |> to_string);
  check int "runner wake enqueued from production receipt" 1
    Yojson.Safe.Util.(runner_counts |> member "wake_enqueued" |> to_int);
  check int "runner wake failed stays zero" 0
    Yojson.Safe.Util.(runner_counts |> member "wake_failed" |> to_int);
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "accepted schedule missing"
   | Some stored ->
     check string "one-shot wake delivery completes" "succeeded"
       (Schedule_domain.schedule_status_to_string stored.status));
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing wake record"
   | Some wake ->
     check string "wake receipt status" "succeeded"
       (Schedule_domain.wake_status_to_string wake.status);
     check (option (float 0.001)) "wake receipt is finished" (Some 201.0)
       wake.finished_at;
     (match wake.detail with
      | Some detail ->
        let open Yojson.Safe.Util in
        check string "wake detail kind" "masc.keeper_wake.enqueued"
          (detail |> member "kind" |> to_string);
        check string "wake detail queue" "keeper_event_queue"
          (detail |> member "queue" |> to_string);
        check string "wake detail stimulus" "schedule_due"
          (detail |> member "stimulus" |> to_string);
        check string "legacy wake has explicit no-result receipt" "none"
          (detail |> member "result_delivery_policy" |> to_string);
        check string "wake keeper" "schedule-keeper"
          (detail |> member "keeper_name" |> to_string);
        check string "durable enqueue is separate from activation" "deferred"
          (detail |> member "activation_status" |> to_string);
        check string "missing owner truth fails activation closed" "owner_unknown"
          (detail |> member "activation_reason" |> to_string);
        check string
          "absent executor produces typed no-activation"
          "durable keeper metadata read unavailable: executor pool is not installed"
          (detail |> member "activation_detail" |> to_string)
      | None -> fail "wake detail missing"));
  let queue =
    Keeper_registry_event_queue.snapshot
      ~base_path:config.Workspace_utils.base_path
      "schedule-keeper"
  in
  check int "one keeper event queued" 1 (Keeper_event_queue.length queue);
  (match Keeper_event_queue.dequeue queue with
   | None -> fail "expected queued scheduled wake"
   | Some (stimulus, rest) ->
     check bool "queue rest empty" true (Keeper_event_queue.is_empty rest);
     check string "post id is occurrence id" occurrence_id stimulus.post_id;
     check string "urgency" "immediate"
       (Keeper_event_queue.urgency_to_string stimulus.urgency);
     check (float 0.001) "arrived_at from tick now" 201.0 stimulus.arrived_at;
     (match stimulus.payload with
     | Keeper_event_queue.Schedule_due wake ->
       check string "wake occurrence identity" occurrence_id wake.occurrence_id;
       check string "wake schedule" request.schedule_id wake.schedule_id;
       check string "wake title" "Scheduled lane wake" (Option.get wake.title);
       check string "wake message" "Run the scheduled maintenance lane now."
         wake.message;
       check string "wake digest"
         (Schedule_domain.payload_digest request.payload)
         wake.payload_digest;
       check bool "legacy schedule has no result destination" true
         (Option.is_none wake.result_delivery)
      | _ -> fail "expected Schedule_due payload"))
  ;
  check int "keeper wake does not create board posts" 0
    (List.length (Board_dispatch.list_posts ~reader:Masc_board_handlers.Board_access.Operator ~limit:10 ()));
  let dashboard =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
  in
  let open Yojson.Safe.Util in
  let row = dashboard_schedule_row_exn dashboard ~schedule_id:request.schedule_id in
    check bool "running one-shot has no next due occurrence" true
      (row |> member "next_due_at" |> to_option to_float |> Option.is_none);
    let receipt = row |> member "dispatch_receipt" in
    check string "receipt recognized" "recognized"
      (receipt |> member "projection_status" |> to_string);
    check string "receipt kind" "masc.keeper_wake.enqueued"
      (receipt |> member "kind" |> to_string);
    check string "receipt occurrence awaits ack" "awaiting_ack"
      (receipt |> member "occurrence_status" |> to_string);
    check string "receipt activation is deferred" "deferred"
      (receipt |> member "activation_status" |> to_string);
    check string "receipt activation reason is typed" "owner_unknown"
      (receipt |> member "activation_reason" |> to_string);
    check string "receipt queue" "keeper_event_queue"
      (receipt |> member "queue" |> to_string);
    check string "receipt stimulus" "schedule_due"
      (receipt |> member "stimulus" |> to_string);
    check string "receipt keeper" "schedule-keeper"
      (receipt |> member "keeper_name" |> to_string);
    check string "receipt schedule instance" request.schedule_instance_id
      (receipt |> member "schedule_instance_id" |> to_string);
    check string "receipt schedule" request.schedule_id
      (receipt |> member "schedule_id" |> to_string);
    check string "receipt urgency" "immediate"
      (receipt |> member "urgency" |> to_string);
    check string "receipt post id" occurrence_id
      (receipt |> member "post_id" |> to_string);
    check string "receipt reaction ledger recorded" "recorded"
      (receipt |> member "reaction_ledger_status" |> to_string);
    check string "receipt result policy remains explicit" "none"
      (receipt |> member "result_delivery_policy" |> to_string);
    let queue_evidence = row |> member "keeper_queue_evidence" in
    check string "queue evidence matched" "matched_pending"
      (queue_evidence |> member "projection_status" |> to_string);
    check string "queue evidence source" "durable_event_queue_snapshot"
      (queue_evidence |> member "source" |> to_string);
    check string "queue evidence keeper" "schedule-keeper"
      (queue_evidence |> member "keeper_name" |> to_string);
    check string "queue evidence stimulus" "schedule_due"
      (queue_evidence |> member "stimulus" |> to_string);
    check string "queue evidence matched bucket" "pending"
      (queue_evidence |> member "matched_bucket" |> to_string);
    check string "queue evidence matched payload" "schedule_due"
      (queue_evidence |> member "matched_payload_kind" |> to_string);
    check string "queue evidence matched schedule" request.schedule_id
      (queue_evidence |> member "matched_schedule_id" |> to_string);
    check string "queue evidence matched schedule instance"
      request.schedule_instance_id
      (queue_evidence |> member "matched_schedule_instance_id" |> to_string);
    check (float 0.001) "queue evidence wake due_at" request.due_at
      (queue_evidence |> member "wake_due_at" |> to_float);
    check string "queue evidence wake digest"
      (Schedule_domain.payload_digest request.payload)
      (queue_evidence |> member "wake_payload_digest" |> to_string);
    check (float 0.001) "queue evidence matched due_at" request.due_at
      (queue_evidence |> member "matched_due_at" |> to_float);
    check string "queue evidence matched digest"
      (Schedule_domain.payload_digest request.payload)
      (queue_evidence |> member "matched_payload_digest" |> to_string);
    check int "queue evidence pending count" 1
      (queue_evidence |> member "pending_count" |> to_int);
    check int "queue evidence read errors" 0
      (queue_evidence |> member "read_errors" |> to_list |> List.length)
  ; let terminal_dashboard =
      Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
    in
    let terminal_row =
      dashboard_schedule_row_exn terminal_dashboard ~schedule_id:request.schedule_id
    in
    check string "wake receipt succeeded" "succeeded"
      (terminal_row |> member "last_wake" |> member "status" |> to_string);
    check string "terminal projection retains recognized receipt" "recognized"
      (terminal_row
       |> member "dispatch_receipt"
       |> member "projection_status"
       |> to_string);
    check string "the schedule reached succeeded" "succeeded"
      (terminal_row |> member "status" |> to_string)
;;

let test_routed_schedule_carries_occurrence_destination_to_keeper () =
  with_workspace
  @@ fun config ->
  let channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team-1")
        ~channel_id:"channel-1"
        ~thread_ts:(Some "1710000000.100")
        ~user_id:"user-1"
    with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  let request = create_routed_keeper_wake_schedule config channel in
  let result =
    Executor_pool_ref.For_testing.with_pool_option None (fun () ->
      tick_ok config ~now:201.0)
  in
  let occurrence_id = single_occurrence_id result in
  let queue =
    Keeper_registry_event_queue.snapshot
      ~base_path:config.Workspace_utils.base_path
      "schedule-keeper"
  in
  let stimulus =
    match Keeper_event_queue.dequeue queue with
    | Some (stimulus, _) -> stimulus
    | None -> fail "expected routed scheduled wake"
  in
  (match stimulus.payload with
   | Keeper_event_queue.Schedule_due wake ->
     check string "schedule occurrence survives due consumption"
       occurrence_id
       wake.occurrence_id;
     (match wake.result_delivery with
      | Some persisted ->
        check bool "exact schedule result route survives due consumption" true
          (Keeper_continuation_channel.same_route channel persisted)
      | None -> fail "scheduled result destination was lost");
     (match Keeper_event_queue.continuation_channel_of_payload stimulus.payload with
      | Some named ->
        check bool "payload accessor names the exact continuation channel" true
          (Keeper_continuation_channel.same_route channel named)
      | None -> fail "routed schedule payload names no continuation channel")
   | _ -> fail "expected Schedule_due payload");
  let dashboard =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
  in
  let open Yojson.Safe.Util in
  let row = dashboard_schedule_row_exn dashboard ~schedule_id:request.schedule_id in
  check string "the schedule FSM reached succeeded" "succeeded"
    (row |> member "status" |> to_string);
  check string "dispatch receipt preserves routed result policy" "reply_to_origin"
    (row
     |> member "dispatch_receipt"
     |> member "result_delivery_policy"
     |> to_string);
;;

(* Each recurrence is its own occurrence with its own identity. While the
   keeper does not consume, the newer occurrence supersedes the earlier
   pending one: the queue holds the current occurrence only, and the earlier
   one is a durable cancellation naming what superseded it -- not a second
   pending row and not a silent drop. Until 2026-09-14 both stayed queued and
   one 5-minute schedule reached 31 pending occurrences on a busy keeper. *)
let test_recurring_wake_supersedes_the_earlier_pending_occurrence () =
  (* A result-delivering interval: it fires on every due even while the
     previous occurrence is unconsumed, so the new occurrence supersedes the
     pending one at intake. A delivery=none interval is held back instead
     (#36249) and never reaches this path. *)
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team-1")
        ~channel_id:"channel-1"
        ~thread_ts:(Some "1710000000.100")
        ~user_id:"user-1"
    with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  let _request =
    create_routed_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
      channel
  in
  let first_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let second_id = tick_ok config ~now:261.0 |> single_occurrence_id in
  check bool "recurrences have distinct identities" false (String.equal first_id second_id);
  let queued =
    Keeper_registry_event_queue.snapshot ~base_path keeper_name
    |> Keeper_event_queue.to_list
  in
  check (list string) "only the current occurrence is pending" [ second_id ]
    (List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id) queued);
  let state =
    match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
    | Ok state -> state
    | Error detail -> fail detail
  in
  let cancellation =
    List.find_map
      (function
        | Keeper_event_queue_state.Current_receipt
            { transition = Keeper_event_queue_state.Cancel_accepted cancellation; _ }
          when String.equal cancellation.source.post_id first_id ->
          Some cancellation
        | Keeper_event_queue_state.Current_receipt _
        | Keeper_event_queue_state.Projected_witness _ -> None)
      (Keeper_event_queue_state.projected_dispositions state)
  in
  (match cancellation with
   | None -> fail "the superseded occurrence left no durable cancellation"
   | Some cancellation ->
     check string "the cancellation names the occurrence that superseded it"
       (Printf.sprintf "superseded by occurrence %s of the same schedule" second_id)
       cancellation.reason);
  (* A third recurrence supersedes the second the same way: the pending set
     never grows past one per schedule. *)
  let third_id = tick_ok config ~now:321.0 |> single_occurrence_id in
  let queued =
    Keeper_registry_event_queue.snapshot ~base_path keeper_name
    |> Keeper_event_queue.to_list
  in
  check (list string) "still one pending occurrence" [ third_id ]
    (List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id) queued)
;;

(* The terminal a completed turn runs for each entry it was given. *)
let complete_turn ~base_path ~keeper_name ~applied_at selection =
  Keeper_registry_event_queue.terminalize_pending_turn_completed_result
    ~base_path
    keeper_name
    ~applied_at
    ~selection
;;

let check_turn_acked label = function
  | Ok
      (Keeper_registry_event_queue.Turn_source_acked
         ( Keeper_registry_event_queue.Acked _
         | Keeper_registry_event_queue.Already_acked _ )) -> ()
  | Ok
      (Keeper_registry_event_queue.Turn_source_acked
         (Keeper_registry_event_queue.Ack_committed_followup_failed { detail; _ })) ->
    failf "%s: follow-up failed: %s" label detail
  | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
    failf "%s: the entry was reported withdrawn" label
  | Error detail -> failf "%s: %s" label detail
;;

(* An entry withdrawn under the turn answers the typed outcome, writes
   nothing, and leaves the transition outbox free for the next ACK. The
   heartbeat loop reads that outcome as settled and records no queue
   failure, so the cycle is not marked crashed. *)
let check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection result =
  (match result with
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn -> ()
   | Ok (Keeper_registry_event_queue.Turn_source_acked _) ->
     fail "the turn's terminal committed a receipt for a withdrawn entry"
   | Error detail -> fail ("the turn's terminal refused its withdrawn entry: " ^ detail));
  let settlement =
    Keeper_heartbeat_loop.turn_terminal_settlement ~label:"turn completion" result
  in
  check bool "the heartbeat settles the withdrawn entry" true
    settlement.Keeper_heartbeat_loop.settled;
  check (option string) "the heartbeat records no queue failure" None
    settlement.Keeper_heartbeat_loop.queue_failure;
  let module Loop = Keeper_heartbeat_loop in
  let batch = Loop.settle_turn_batch ~complete:(fun _ -> Some settlement) [selection] in
  check bool "the queue can inspect the next entry" true (Loop.batch_settled batch);
  check bool "withdrawal supplies no schedule receipt" true
    (Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded batch
     = Loop.No_due_schedule_served);
  match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
  | Error detail -> fail detail
  | Ok state ->
    (match Keeper_event_queue_state.transition_outbox state with
     | [] -> ()
     | _ :: _ -> fail "the withdrawn entry's terminal left a transition in the outbox")
;;

(* A turn that started on an occurrence and then failed leaves the entry
   pending with a turn-start row on the reaction ledger and no ACK. The next
   occurrence still supersedes it, so the schedule keeps one pending
   occurrence, and a late terminal for the old entry answers
   [Turn_selection_withdrawn] while the current occurrence settles normally. *)
let test_supersede_withdraws_the_wake_a_failed_turn_left_pending () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let channel =
    match
      Keeper_continuation_channel.slack ~sender_team_id:None
        ~team_id:(Some "team-1")
        ~channel_id:"channel-1"
        ~thread_ts:(Some "1710000000.100")
        ~user_id:"user-1"
    with
    | Ok channel -> channel
    | Error detail -> fail detail
  in
  let _request =
    create_routed_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
      channel
  in
  let first_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let failed_selection = pending_selection_exn ~base_path ~keeper_name in
  check string "the turn takes the first occurrence" first_id
    failed_selection.source.post_id;
  Keeper_reaction_ledger.record_event_queue_turn_started
    ~base_path
    ~keeper_name
    failed_selection.source;
  Keeper_reaction_ledger.record_event_queue_turn_finished
    ~base_path
    ~keeper_name
    ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed
    failed_selection.source;
  let second_id = tick_ok config ~now:261.0 |> single_occurrence_id in
  check (list string) "the failed turn's occurrence is superseded" [ second_id ]
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.to_list
     |> List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id));
  complete_turn ~base_path ~keeper_name ~applied_at:262.0 failed_selection
  |> check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection:failed_selection;
  pending_selection_exn ~base_path ~keeper_name
  |> complete_turn ~base_path ~keeper_name ~applied_at:263.0
  |> check_turn_acked "the current occurrence settles";
  check int "the current occurrence's ACK empties the queue" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let queued_radio_ticks config =
  List.filter_map
    (fun (row : Keeper_event_queue.stimulus) ->
       Option.map
         (fun (event : Keeper_event_queue.patchbay_event) -> event.pe_event_id)
         (Keeper_event_queue.patchbay_event row))
    (queued_for_radio_keeper config)
;;

let radio_tick occurrence_id = Patchbay_producer.schedule_tick_event_id ~occurrence_id

(* The row a cable brings is a row of the schedule. While nobody reads it, an
   interval keeps its next occurrence back, and cancelling the clock takes the
   row out. *)
let test_an_unread_tick_holds_the_next () =
  with_workspace @@ fun config ->
  with_a_persons_radio_keeper config @@ fun ~operators:(_ : string) ~owners ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "schedule-keeper" in
  ignore
    (patchbay_clock ~authority:owners
       ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config
     : Schedule_domain.schedule_request * string);
  let first = single_occurrence_id (tick_ok config ~now:201.0) in
  (match (tick_ok config ~now:261.0).held with
   | [ { reason = Schedule_runner.Previous_occurrence_unconsumed; _ } ] -> ()
   | _ -> fail "the next occurrence did not wait for the unread row");
  check (list string) "one row waits" [ radio_tick first ] (queued_radio_ticks config);
  pending_selection_exn ~base_path ~keeper_name
  |> complete_turn ~base_path ~keeper_name ~applied_at:262.0
  |> check_turn_acked "the Keeper reads the row";
  let second = single_occurrence_id (tick_ok config ~now:263.0) in
  check bool "the occurrence that waited is another one" false (String.equal first second);
  check (list string) "and it is handed over then" [ radio_tick second ]
    (queued_radio_ticks config);
  cancel_radio_clock config;
  check (list string) "cancelling the clock withdraws its row" [] (queued_radio_ticks config)
;;

(* Any other clock fires on each due. Its new row takes the place of the unread
   one. A firing that no cable carries leaves the last row where it is. *)
let test_a_daily_tick_replaces_the_unread_one () =
  with_workspace @@ fun config ->
  with_a_persons_radio_keeper config @@ fun ~operators:(_ : string) ~owners ->
  let recurrence =
    Schedule_domain.Daily { hour = 0; minute = 3; second = 20; timezone = "UTC" }
  in
  let (_ : Schedule_domain.schedule_request), patch =
    patchbay_clock ~authority:owners ~recurrence config
  in
  let day = 86_400.0 in
  let first = single_occurrence_id (tick_ok config ~now:201.0) in
  check (list string) "the first day's row waits" [ radio_tick first ]
    (queued_radio_ticks config);
  let second = single_occurrence_id (tick_ok config ~now:(day +. 201.0)) in
  check (list string) "only the second day's row waits" [ radio_tick second ]
    (queued_radio_ticks config);
  Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
  check bool "the queue on disk reads back with the withdrawal" true
    (Result.is_ok
       (Keeper_event_queue_persistence.load_state_result
          ~base_path:config.Workspace_utils.base_path ~keeper_name:"schedule-keeper"));
  Sys.remove patch;
  let third = single_occurrence_id (tick_ok config ~now:((2.0 *. day) +. 201.0)) in
  check bool "the clock went on without its cable" false (String.equal second third);
  check (list string) "and its last row is still there" [ radio_tick second ]
    (queued_radio_ticks config)
;;

let test_one_call_cancels_every_pending_occurrence_of_a_schedule () =
  (* The live shape of 2026-09-14 18:20: two occurrences of one schedule
     pending at once, cancelled in one call. The first tick was refused as an
     "accepted cancellation operation conflict" because both entries carried
     the same two-decimal wall-clock operation id; the 22 retries after it
     were refused with "cannot cancel pending work while an outbox transition
     exists" because the first commit's receipt sat in the outbox until the
     maintenance sweep. Both folds now derive the id from the entry's address
     and project each receipt right after its commit. *)
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let schedule_id = "sched-piled" in
  let occurrence n : Keeper_event_queue.stimulus =
    let wake : Keeper_event_queue.scheduled_wake =
      { occurrence_id = Printf.sprintf "piled-occurrence-%d" n
      ; schedule_instance_id = "piled-instance"
      ; schedule_id
      ; due_at = 200.0 +. float_of_int n
      ; payload_digest = "piled-digest"
      ; title = None
      ; message = "piled wake"
      ; result_delivery = None
      }
    in
    { post_id = wake.occurrence_id
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = wake.due_at
    ; payload = Keeper_event_queue.Schedule_due wake
    }
  in
  let enqueue stimulus =
    match
      Keeper_registry_event_queue.enqueue_stimulus_durable_result
        ~base_path
        keeper_name
        stimulus
    with
    | Keeper_registry_event_queue.Stimulus_enqueued -> ()
    | Keeper_registry_event_queue.Stimulus_already_present ->
      fail "piled occurrence already present in a fresh workspace"
    | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
      fail (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
    | Keeper_registry_event_queue.Stimulus_storage_error detail -> fail detail
  in
  enqueue (occurrence 1);
  enqueue (occurrence 2);
  (match
     Keeper_registry_event_queue.cancel_scheduled_wakes_result
       ~base_path
       keeper_name
       ~applied_at:203.0
       ~schedule_ids:[ schedule_id ]
       ~reason:"superseded by occurrence piled-occurrence-3 of the same schedule"
   with
   | Ok 2 -> ()
   | Ok n -> failf "expected both occurrences cancelled in one call, got %d" n
   | Error detail -> fail ("one-call cancellation failed: " ^ detail));
  let state =
    match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
    | Ok state -> state
    | Error detail -> fail detail
  in
  check int "nothing of the schedule stays pending" 0
    (Keeper_event_queue.length (Keeper_event_queue_state.pending state));
  (match Keeper_event_queue_state.transition_outbox state with
   | [] -> ()
   | _ :: _ ->
     fail "a cancellation receipt stayed in the outbox; the keeper's next ack would be refused");
  (* #38527: un-re-askable cancellation receipts no longer stay in the
     projected-dispositions list -- the reaction ledger each projection
     wrote is where a cancelled occurrence stays answerable, so each
     occurrence's own cancellation is asserted there. *)
  List.iter
    (fun occurrence_id ->
       match
         Keeper_reaction_ledger.event_queue_reaction_evidence_result
           ~base_path
           ~keeper_name
           ~stimulus_id:occurrence_id
       with
       | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
         check bool
           (Printf.sprintf "occurrence %s left its own durable cancellation"
              occurrence_id)
           true
           evidence.event_queue_cancelled_seen
       | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
         fail "cancellation evidence was quarantined"
       | Error error ->
         fail
           (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
              error))
    [ "piled-occurrence-1"; "piled-occurrence-2" ];
  (* Nothing of the schedule is pending any more, so a second call has
     nothing to cancel and refuses nothing. *)
  match
    Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ~base_path
      keeper_name
      ~applied_at:204.0
      ~schedule_ids:[ schedule_id ]
      ~reason:"superseded again"
  with
  | Ok 0 -> ()
  | Ok n -> failf "second call should cancel nothing, got %d" n
  | Error detail -> fail ("second one-call cancellation failed: " ^ detail)
;;

let test_reused_schedule_id_does_not_match_pruned_terminal_receipt () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let first = create_named_keeper_wake_schedule config ~schedule_id:"reused-id" ~keeper_name in
  let first_tick = tick_ok config ~now:201.0 in
  let first_signal =
    match first_tick.emitted with
    | [ signal ] -> signal
    | signals -> failf "expected one first signal, got %d" (List.length signals)
  in
  let first_selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:202.0
       ~selection:first_selection
   with
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          ( Keeper_registry_event_queue.Acked _
          | Keeper_registry_event_queue.Already_acked _ )) -> ()
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed
             { detail; _ })) ->
     fail detail
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
     fail "turn terminal unexpectedly found its selection withdrawn"
   | Error detail -> fail detail);
  (match
     Keeper_event_queue_recovery.project_owner_result
       ~base_path
       ~keeper_name
   with
   | Ok Keeper_event_queue_recovery.No_pending_transition -> ()
   | Ok _ -> fail "owner terminalization left a transition for recovery"
   | Error error ->
     fail (Keeper_event_queue_recovery.projection_error_to_string error));
  (match Schedule_store.prune_completed config with
   | Ok (_, 1) -> ()
   | Ok (_, count) -> failf "expected one pruned schedule, got %d" count
   | Error error -> fail (Schedule_store.store_error_to_string error));
  let second =
    create_named_keeper_wake_schedule config ~schedule_id:"reused-id" ~keeper_name
  in
  check bool "schedule recreation gets a new durable instance" false
    (String.equal first.schedule_instance_id second.schedule_instance_id);
  let second_tick = tick_ok config ~now:201.0 in
  let second_signal =
    match second_tick.emitted with
    | [ signal ] -> signal
    | signals -> failf "expected one second signal, got %d" (List.length signals)
  in
  check bool "recreated occurrence has a new identity" false
    (String.equal
       (Schedule_occurrence_id.to_string first_signal.occurrence_id)
       (Schedule_occurrence_id.to_string second_signal.occurrence_id));
  match
    find_wake
      (Schedule_store.read_state config)
      ~schedule_instance_id:second.schedule_instance_id
      ~schedule_id:second.schedule_id
      ~due_at:second.due_at
      ~payload_digest:(Schedule_domain.payload_digest second.payload)
  with
  | Some wake ->
    check string "recreated wake gets its own successful receipt"
      "succeeded"
      (Schedule_domain.wake_status_to_string wake.status)
  | None -> fail "recreated wake missing"
;;

let test_cancelled_schedule_enqueued_wake_is_removed_at_cancel_boundary () =
  (* task-370 live evidence: 17 cancelled schedules' enqueued wakes sat in
     awaiting_ack for up to 22.8 days, surviving four restarts and three
     builds. A cancelled schedule has no future occurrence that could consume
     its leftover wake, so the queue-evidence projection must classify the
     match as a retained terminal remainder, never as [matched_pending]. *)
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  (* Recurring, as in the live evidence (all 17 retained samples were
     hourly/daily/cron/interval): a one-shot that fired is already Succeeded
     and not cancellable, so it cannot produce this retained shape. *)
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  (* Fire the occurrence: the wake is enqueued to the keeper queue and its
     receipt lands in the schedule ledger (awaiting_ack, never consumed). *)
  let _ = tick_ok config ~now:201.0 in
  check int "wake is enqueued before cancellation" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
   | Ok () -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | Some stored ->
     check string "schedule is cancelled" "cancelled"
       (Schedule_domain.schedule_status_to_string stored.status)
   | None -> fail "cancelled schedule missing");
  (* Cancel propagation (task-370 contract item 2): the cancel boundary must
     remove the cancelled schedule's already-enqueued utterance from the
     durable keeper queue. Retaining it produced the live evidence this test
     used to assert: 17 cancelled schedules' enqueued wakes sat in
     awaiting_ack for up to 22.8 days, surviving four restarts and three
     builds, re-visited every maintenance cycle. A cancelled schedule has no
     future occurrence that could consume its leftover wake. *)
  check int "cancel boundary removes the enqueued wake" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  let dashboard =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
  in
  let row = dashboard_schedule_row_exn dashboard ~schedule_id:request.schedule_id in
  let open Yojson.Safe.Util in
  let queue_evidence = row |> member "keeper_queue_evidence" in
  (* Cancel propagation: the queue-evidence projection must now report the
     cancelled schedule with no pending remainder — the enqueued utterance
     left the durable queue at the cancel boundary. *)
  check string "cancelled schedule wake has durable cancellation evidence"
    "matched_terminal_cancelled"
    (queue_evidence |> member "projection_status" |> to_string);
  check string "retained classification names the schedule status" "cancelled"
    (queue_evidence |> member "schedule_status" |> to_string);
  (* The exact retired receipt remains visible after pending removal. *)
  check int "retained wake no longer counts in pending" 0
    (queue_evidence |> member "pending_count" |> to_int);
  (* Disposition at the cancel boundary (task-1198): the in-flight wake row
     itself must be terminal, not left [Wake_running] forever. In this
     scenario the runner already settled the occurrence to [succeeded]
     before the cancel landed, so the row is terminal via the runner's own
     disposition; a still-running row would have been disposed by the
     cancel boundary with the same detail preserved. *)
  let state = Schedule_store.read_state config in
  let settled =
    List.find_opt
      (fun (w : Schedule_domain.wake_record) ->
         String.equal w.schedule_id request.schedule_id)
      state.Schedule_store.wakes
  in
  (match settled with
   | None -> fail "cancelled schedule's wake row missing from ledger"
   | Some w ->
     check bool "cancelled schedule's wake is terminal" true
       (match w.status with
        | Wake_running -> false
        | Wake_succeeded | Wake_failed -> true))
;;

(* masc_schedule_cancel, the one path the HTTP route and the TUI both call,
   used to settle only the ledger rows. The wake an earlier occurrence had
   already queued stayed, so a paused Keeper would still run the cancelled
   occurrence when resumed and could answer its origin; the reason and the
   canceller the call carried were echoed back and never stored. *)
let test_schedule_cancel_tool_withdraws_the_queued_wake_and_stores_the_cancellation () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let meta = persist_keeper_meta config keeper_name in
  (match Keeper_meta_store.replace_snapshot config { meta with paused = true } with
   | Ok () -> ()
   | Error detail -> fail ("paused keeper meta write failed: " ^ detail));
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let _ = tick_ok config ~now:201.0 in
  check int "the fired occurrence waits in the paused keeper's queue" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Operator_caller "dashboard-operator"
    ; stamp_keeper_wake_result_delivery = (fun ~payload -> Ok payload)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client
    }
  in
  let reason = "the operator stopped this wake" in
  let result =
    Tool_schedule.handle_cancel
      ~tool_name:"masc_schedule_cancel"
      ~start_time:(Tool_timing.start ())
      ctx
      (`Assoc
        [ "schedule_id", `String request.schedule_id; "reason", `String reason ])
  in
  check bool "cancel succeeds" true (Tool_result.is_success result);
  check int "the queued wake is withdrawn" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "cancelled schedule missing"
  | Some stored ->
    check string "schedule is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status);
    (match stored.cancellation with
     | None -> fail "the ledger row does not carry the cancellation"
     | Some cancellation ->
       check string "the stored canceller is the caller" "dashboard-operator"
         cancellation.cancelled_by.id;
       check string "the stored canceller kind" "human_operator"
         (Schedule_domain.actor_kind_to_string cancellation.cancelled_by.kind);
       check string "the stored reason" reason cancellation.reason)
;;

type dashboard_drain_transition = Completed | Cancelled | Transferred

let test_dashboard_drain_committed_before_projection transition () =
  with_workspace @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let occurrence_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let label, pending_status, projected_status = match transition with
    | Completed -> "completed", "terminal_projection_pending", "matched_terminal_completed"
    | Cancelled -> "cancelled", "terminal_projection_pending", "matched_terminal_cancelled"
    | Transferred -> "transferred", "transfer_projection_pending", "matched_pending"
  in
  let page_row () =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
    |> fun page -> dashboard_schedule_row_exn page ~schedule_id:request.schedule_id
  in
  let open Yojson.Safe.Util in
  let assert_page ~stage ~status row =
    let queue = row |> member "keeper_queue_evidence" in
    check string (stage ^ " exact durable status") status
      (queue |> member "projection_status" |> to_string);
    check string (stage ^ " retains exact source") occurrence_id
      (queue |> member "post_id" |> to_string);
    (* These are actual page rows, emitted for the cross-language verification
       receipt. Frontend evidence is not manufactured by an OCaml fixture. *)
    Printf.printf "SCHEDULE_DRAIN_PAGE %s %s %s\n%!"
      label stage (Yojson.Safe.to_string row)
  in
  let callback_called = ref false in
  let after_commit _ =
    callback_called := true;
    let row = page_row () in
    assert_page ~stage:"committed" ~status:pending_status row;
    check string "read-only page does not invent a reaction projection" "matched_stimulus"
      (row |> member "keeper_reaction_evidence" |> member "projection_status" |> to_string)
  in
  let require_transition = function
    | Error detail -> fail detail
    | Ok (Keeper_event_queue_persistence.Transition_applied receipt) -> receipt
    | Ok (Keeper_event_queue_persistence.Transition_already_applied _) -> fail "fresh transition replayed"
    | Ok (Keeper_event_queue_persistence.Transition_committed_followup_failed { detail; _ }) -> fail detail
  in
  let require_terminal = function
    | Error detail -> fail detail
    | Ok Keeper_event_queue_persistence.Turn_selection_withdrawn -> fail "source withdrawn before terminal"
    | Ok (Keeper_event_queue_persistence.Turn_terminal_committed result) -> require_transition (Ok result)
  in
  let receipt = match transition with
    | Completed ->
      Keeper_event_queue_persistence.terminalize_pending_turn_completed_result
        ~after_commit ~base_path ~keeper_name ~applied_at:202.0 ~selection () |> require_terminal
    | Cancelled ->
      let cancellation : Keeper_event_queue_persistence.accepted_cancellation =
        { source = selection.source; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "dashboard-cancel-before-projection"
        ; reason = "operator cancellation before ledger projection" }
      in
      Keeper_event_queue_persistence.cancel_pending_accepted_result
        ~after_commit ~base_path ~keeper_name ~applied_at:202.0 ~cancellation () |> require_transition
    | Transferred ->
      let target = persist_keeper_meta config "drain-target" in
      let transfer : Keeper_event_queue_persistence.accepted_transfer =
        { source = selection.source; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "dashboard-transfer-before-projection"
        ; from_keeper = keeper_name; to_keeper = "drain-target"
        ; target_trace_id = target.runtime.trace_id }
      in
      Keeper_event_queue_persistence.transfer_pending_accepted_result
        ~after_commit ~base_path ~keeper_name ~applied_at:202.0 ~transfer () |> require_transition
  in
  check bool "actual owner-lock callback ran" true !callback_called;
  let still_committed = page_row () in
  assert_page ~stage:"unprojected" ~status:pending_status still_committed;
  (match transition with
   | Transferred ->
     (match Keeper_event_queue_recovery.project_owner_result ~base_path ~keeper_name with
      | Ok Keeper_event_queue_recovery.Transition_converged -> ()
      | Ok _ -> fail "transfer did not converge"
      | Error error -> fail (Keeper_event_queue_recovery.projection_error_to_string error))
   | Completed | Cancelled ->
     (match Keeper_reaction_ledger.project_event_queue_transition_outbox_result
         ~base_path ~keeper_name ~expected_transition_id:receipt.transition_id with
      | Ok () -> () | Error detail -> fail detail));
  let projected = page_row () in
  assert_page ~stage:"projected" ~status:projected_status projected;
  if transition = Completed then (
    (* Retire this completed schedule's hot witness with a real later terminal.
       Resolution must then use its exact-id compact receipt, not a ledger scan. *)
    let later : Keeper_event_queue.stimulus =
      { post_id = "later-bootstrap"; urgency = Normal; arrived_at = 203.0; payload = Bootstrap }
    in
    (match Keeper_event_queue_persistence.enqueue_stimulus_if_absent_result
        ~base_path ~keeper_name later with Ok _ -> () | Error detail -> fail detail);
    let later_selection = pending_selection_exn ~base_path ~keeper_name in
    let later_receipt =
      Keeper_event_queue_persistence.terminalize_pending_turn_completed_result
        ~base_path ~keeper_name ~applied_at:204.0 ~selection:later_selection () |> require_terminal
    in
    (match Keeper_reaction_ledger.project_event_queue_transition_outbox_result
        ~base_path ~keeper_name ~expected_transition_id:later_receipt.transition_id with
     | Ok () -> () | Error detail -> fail detail);
    assert_page ~stage:"retired" ~status:projected_status (page_row ());
    let path = Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
        ~base_path ~keeper_name ~occurrence_id in
    let bytes = In_channel.with_open_bin path In_channel.input_all in
    Fun.protect ~finally:(fun () -> write_file path bytes) (fun () ->
        write_file path "{";
        assert_page ~stage:"unreadable_receipt" ~status:"read_error" (page_row ())));
  if transition = Transferred then (
    let target = "drain-target" in
    check string "projection follows the actual target owner" "drain-target"
      (projected |> member "keeper_queue_evidence" |> member "resolved_owner" |> to_string);
    let target_selection = pending_selection_exn ~base_path ~keeper_name:target in
    Keeper_reaction_ledger.record_event_queue_turn_started
      ~base_path ~keeper_name:target target_selection.source;
    Keeper_reaction_ledger.record_event_queue_turn_finished
      ~base_path ~keeper_name:target
      ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed
      target_selection.source;
    let assert_target_reaction row =
      let evidence = member "keeper_reaction_evidence" row in
      check string "evidence names the Keeper that ran the wake" target
        (evidence |> member "keeper_name" |> to_string);
      check string "the transfer preserves the exact ledger identity" occurrence_id
        (evidence |> member "stimulus_id" |> to_string);
      check string "the target's turn is visible" "matched_turn_finished"
        (evidence |> member "projection_status" |> to_string);
      check string "the target's failure is visible" "failed"
        (evidence |> member "turn_finished_disposition" |> to_string)
    in
    assert_target_reaction (page_row ());
    let exact =
      Server_dashboard_schedule_projection.scheduled_automation_exact_lookup_json
        config ~now:203.0 ~schedule_id:request.schedule_id
    in
    (match inbox_failures config with
     | [ row ] ->
       let turn = member "keeper_reaction_evidence" row in
       check string "the inbox follows the transfer to the failed turn" "failed"
         (turn |> member "turn_finished_disposition" |> to_string);
       check string "the transferred dispatch itself succeeded" "succeeded"
         (row |> member "last_wake" |> member "status" |> to_string);
       let omitted obj key =
         check bool ("inbox omits " ^ key) false (List.mem_assoc key (to_assoc obj))
       in
       List.iter (omitted row) [ "payload"; "dispatch_receipt"; "keeper_queue_evidence" ];
       List.iter (omitted turn) [ "keeper_name"; "stimulus_id" ];
       omitted (member "last_wake" row) "detail"
     | _ -> fail "expected a single failed turn after transfer");
    assert_target_reaction (member "request" exact);
    match member "wakes" exact |> to_list with
    | [ wake ] -> assert_target_reaction wake
    | _ -> fail "expected one retained transferred wake")
;;

let test_dashboard_resolver_refreshes_target_observed_before_transfer () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "schedule-keeper" in
  let target_name = "drain-target" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let target_meta = persist_keeper_meta config target_name in
  ignore (create_keeper_wake_schedule config : Schedule_domain.schedule_request);
  let occurrence_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let target_reads = ref 0 in
  let moved = ref false in
  let read_state ~base_path owner =
    if String.equal owner target_name then incr target_reads;
    if String.equal owner keeper_name && not !moved then (
      let transfer : Keeper_event_queue_persistence.accepted_transfer =
        { source = selection.source; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "transfer-between-owner-observations"
        ; from_keeper = keeper_name; to_keeper = target_name
        ; target_trace_id = target_meta.runtime.trace_id }
      in
      (match Keeper_event_queue_persistence.transfer_pending_accepted_result
          ~base_path ~keeper_name ~applied_at:202.0 ~transfer () with
       | Ok (Keeper_event_queue_persistence.Transition_applied _) -> ()
       | Ok _ -> fail "fresh transfer did not commit"
       | Error detail -> fail detail);
      (match Keeper_event_queue_recovery.project_owner_result ~base_path ~keeper_name with
       | Ok Keeper_event_queue_recovery.Transition_converged -> ()
       | Ok _ -> fail "interleaved transfer did not converge"
       | Error error -> fail (Keeper_event_queue_recovery.projection_error_to_string error));
      moved := true);
    Keeper_event_queue_persistence.observe_state_result ~base_path ~keeper_name:owner
    |> Result.map_error (fun errors -> Printf.sprintf "owner observation failed: %d" (List.length errors))
  in
  let observed = Server_schedule_consumers.resolve_keeper_wake_occurrences_with
      ~read_state ~base_path [target_name, occurrence_id; keeper_name, occurrence_id] in
  (match observed with
   | [ (_, _, Ok (Server_schedule_consumers.Absent_at initially_absent));
       (_, _, Ok (Server_schedule_consumers.Pending_at { owner; source; source_incarnation })) ] ->
     check string "target really was observed empty before transfer" target_name initially_absent;
     check string "source follows committed transfer to fresh target" target_name owner;
     check bool "transfer preserves complete exact source" true (source = selection.source);
     let target = pending_selection_exn ~base_path ~keeper_name:target_name in
     check int64 "retry carries the target's own incarnation"
       target.admitted_revision source_incarnation
   | _ -> fail "stale target absence escaped transfer refresh");
  check int "cached target absence triggers a second fresh observation" 2 !target_reads;
  (* A cancelled read must stop before following the committed transfer. *)
  let exception Stop_read in
  let cancelled = ref false in
  let check_cancel () = if !cancelled then raise Stop_read in
  let read_source ~base_path owner =
    if not (String.equal owner keeper_name) then fail "cancelled read reached the transfer target";
    let source = read_state ~base_path owner in
    cancelled := true;
    source
  in
  match Server_schedule_consumers.resolve_keeper_wake_occurrences_with
          ~check:check_cancel ~read_state:read_source ~base_path [ keeper_name, occurrence_id ] with
  | exception Stop_read -> ()
  | _ -> fail "transfer resolution lost cancellation"
;;

let test_dashboard_cancels_before_next_cached_occurrence () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let entered, notify = Eio.Promise.create () in
  let context, bind = Eio.Promise.create () in
  let release = Semaphore.Binary.make false in
  let stopped = Atomic.make false in
  let read_state ~base_path:_ _owner =
    if Eio_guard.is_eio_fiber () then fail "blocking owner read ran on the scheduler";
    Eio.Promise.resolve notify ();
    Semaphore.Binary.acquire release;
    Ok Keeper_event_queue_state.empty
  in
  Eio.Switch.run @@ fun sw ->
  let job = Eio.Fiber.fork_promise ~sw (fun () ->
    Eio.Cancel.sub (fun cc ->
      Eio.Promise.resolve bind cc;
      Eio_guard.run_in_systhread_with_cancel_check ~label:__FUNCTION__ (fun ~check ->
        match Server_schedule_consumers.resolve_keeper_wake_occurrences_with
                ~check ~read_state ~base_path [ "owner", "first"; "owner", "second" ] with
        | exception (Eio.Cancel.Cancelled _ as exn) -> Atomic.set stopped true; raise exn
        | _ -> fail "the second occurrence was read after cancellation")))
  in
  let cc = Eio.Promise.await context in
  Eio.Fiber.first
    (fun () -> Eio.Promise.await entered)
    (fun () -> match Eio.Promise.await job with
       | Error error -> raise error
       | Ok _ -> fail "resolution returned before reading the first owner");
  Fun.protect ~finally:(fun () -> Semaphore.Binary.release release)
    (fun () -> Eio.Cancel.cancel cc Exit);
  (match Eio.Promise.await job with
   | Error (Eio.Cancel.Cancelled Exit) -> ()
   | Error error -> raise error
   | Ok _ -> fail "cancelled worker returned a partial observation");
  check bool "the caller waited for the resolver to stop" true (Atomic.get stopped)
;;

(* The cancel may run inside the turn the schedule woke: a Keeper cancelling
   its own interval schedule, or the operator cancelling from the TUI while
   that turn runs. The cancel withdraws every pending occurrence of the
   schedule, the one the running turn was given included, and does not wait
   for the turn. The turn finishes its batch, and its terminal answers
   [Turn_selection_withdrawn] instead of committing a receipt. *)
let test_schedule_cancel_mid_turn_withdraws_the_running_turns_wake () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let taken_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check string "the turn takes the fired occurrence" taken_id selection.source.post_id;
  Keeper_reaction_ledger.record_event_queue_turn_started
    ~base_path
    ~keeper_name
    selection.source;
  let untaken : Keeper_event_queue.scheduled_wake =
    { occurrence_id = "untaken-occurrence"
    ; schedule_instance_id = request.schedule_instance_id
    ; schedule_id = request.schedule_id
    ; due_at = 261.0
    ; payload_digest = "untaken-digest"
    ; title = None
    ; message = "untaken wake"
    ; result_delivery = None
    }
  in
  (match
     Keeper_registry_event_queue.enqueue_stimulus_durable_result
       ~base_path
       keeper_name
       { post_id = untaken.occurrence_id
       ; urgency = Keeper_event_queue.Normal
       ; arrived_at = untaken.due_at
       ; payload = Keeper_event_queue.Schedule_due untaken
       }
   with
   | Keeper_registry_event_queue.Stimulus_enqueued -> ()
   | Keeper_registry_event_queue.Stimulus_already_present ->
     fail "untaken occurrence already present in a fresh workspace"
   | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
     fail (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
   | Keeper_registry_event_queue.Stimulus_storage_error detail -> fail detail);
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Named_caller keeper_name
    ; stamp_keeper_wake_result_delivery = (fun ~payload -> Ok payload)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client
    }
  in
  let result =
    Tool_schedule.handle_cancel
      ~tool_name:"masc_schedule_cancel"
      ~start_time:(Tool_timing.start ())
      ctx
      (`Assoc
        [ "schedule_id", `String request.schedule_id
        ; "reason", `String "the keeper stops its own schedule"
        ])
  in
  check bool "cancel from inside the turn succeeds" true (Tool_result.is_success result);
  check int "the cancel withdraws both occurrences, the running turn's too" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  complete_turn ~base_path ~keeper_name ~applied_at:262.0 selection
  |> check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection;
  (* A repeated terminal for the same entry answers the same way and never
     turns into an error. *)
  complete_turn ~base_path ~keeper_name ~applied_at:263.0 selection
  |> check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection;
  check int "the queue stays empty after the turn's terminal" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "cancelled schedule missing"
  | Some stored ->
    check string "schedule is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status)
;;

(* Keeper retirement cancels every schedule the keeper owns and withdraws
   their queued wakes, including one a turn started on and then left pending
   when it failed without an ACK. *)
let test_retirement_cancel_withdraws_the_wake_a_failed_turn_left_pending () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let taken_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check string "the turn takes the fired occurrence" taken_id selection.source.post_id;
  Keeper_reaction_ledger.record_event_queue_turn_started
    ~base_path
    ~keeper_name
    selection.source;
  Keeper_reaction_ledger.record_event_queue_turn_finished
    ~base_path
    ~keeper_name
    ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed
    selection.source;
  (match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
   | Ok () -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  check int "retirement withdraws the failed turn's wake" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  complete_turn ~base_path ~keeper_name ~applied_at:202.0 selection
  |> check_turn_terminal_finds_withdrawn ~base_path ~keeper_name ~selection;
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | None -> fail "cancelled schedule missing"
  | Some stored ->
    check string "schedule is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status)
;;

let batch_wake ~schedule_id ~occurrence_id : Keeper_event_queue.stimulus =
  let wake : Keeper_event_queue.scheduled_wake =
    { occurrence_id
    ; schedule_instance_id = schedule_id ^ "-instance"
    ; schedule_id
    ; due_at = 201.0
    ; payload_digest = occurrence_id ^ "-digest"
    ; title = None
    ; message = "batched wake"
    ; result_delivery = None
    }
  in
  { post_id = occurrence_id
  ; urgency = Keeper_event_queue.Normal
  ; arrived_at = wake.due_at
  ; payload = Keeper_event_queue.Schedule_due wake
  }
;;

let test_cancel_disputed_wake () =
  with_workspace @@ fun config ->
  let module P = Keeper_event_queue_persistence in
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "schedule-keeper" and sibling = "another-keeper" in
  let require = function Ok x -> x | Error detail -> fail detail in
  let schedule_id = "mixed" in
  ignore (create_named_keeper_wake_schedule ~recurrence:(Schedule_domain.Interval {interval_sec=60})
      config ~schedule_id ~keeper_name : Schedule_domain.schedule_request);
  let put owner schedule_id occurrence_id =
    ignore (require (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name:owner
          (batch_wake ~schedule_id ~occurrence_id)))
  in
  put keeper_name schedule_id "held";
  put keeper_name schedule_id "live";
  put sibling schedule_id "forwarded";
  put keeper_name "unrelated" "independent";
  let receipt = Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
      ~base_path ~keeper_name ~occurrence_id:"held" in
  mkdir_p (Filename.dirname receipt);
  write_file receipt "{";
  let cancel schedule_ids = Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ~base_path keeper_name ~applied_at:204. ~schedule_ids ~reason:"withdraw" in
  check int "an unrelated withdrawal can commit" 1 (require (cancel ["unrelated"]));
  let snapshots () =
    List.map (fun keeper_name -> P.load_state_result ~base_path ~keeper_name |> require)
      [keeper_name; sibling] in
  let before = snapshots () in
  check bool "the damaged occurrence blocks the batch" true (Result.is_error (cancel [schedule_id]));
  check bool "no other occurrence was cancelled first" true (before = snapshots ());
  let public () = Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
      ~schedule_id ~cancelled_by:(human "operator") ~reason:"end schedule"
      ~withdraw_queued_wakes:(Keeper_schedule_cancel_withdrawal.run config) in
  check bool "the public cancellation cannot commit" true (Result.is_error (public ()));
  check bool "every owner was checked before withdrawal" true (before = snapshots ());
  Sys.remove receipt;
  (match public () with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  List.iter (fun state ->
    check int "every owner withdrew after repair" 0
      (List.length (Keeper_event_queue_state.pending_selections state))) (snapshots ())
;;

(* The same two wakes can be withdrawn before or after the dispatch check. *)
let with_two_schedule_wakes test =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  List.iter
    (fun stimulus ->
       match
         Keeper_registry_event_queue.enqueue_stimulus_durable_result
           ~base_path
           keeper_name
           stimulus
       with
       | Keeper_registry_event_queue.Stimulus_enqueued -> ()
       | Keeper_registry_event_queue.Stimulus_already_present ->
         fail "batched wake already present in a fresh workspace"
       | Keeper_registry_event_queue.Stimulus_shutdown_reserved operation_id ->
         fail (Keeper_registry_event_queue.shutdown_reserved_detail operation_id)
       | Keeper_registry_event_queue.Stimulus_storage_error detail -> fail detail)
    [ batch_wake ~schedule_id:"cancelled-schedule" ~occurrence_id:"cancelled-occurrence"
    ; batch_wake ~schedule_id:"kept-schedule" ~occurrence_id:"kept-occurrence"
    ];
  let selections =
    match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
    | Ok selections -> selections
    | Error detail -> fail detail
  in
  check int "intake admits both wakes" 2 (List.length selections);
  test ~base_path ~keeper_name selections
;;

let cancel_one_wake ~base_path ~keeper_name =
  match
     Keeper_registry_event_queue.cancel_scheduled_wakes_result
       ~base_path
       keeper_name
       ~applied_at:202.0
       ~schedule_ids:[ "cancelled-schedule" ]
       ~reason:"cancelled after intake"
   with
   | Ok 1 -> ()
   | Ok n -> failf "expected one wake withdrawn, got %d" n
   | Error detail -> fail detail
;;

let test_dispatch_drops_a_wake_withdrawn_after_intake () =
  with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
  let batch = Keeper_heartbeat_source_batch.of_selections selections in
  cancel_one_wake ~base_path ~keeper_name;
  let admitted, withdrawn =
    match
      Keeper_heartbeat_source_batch.validate
        ~diagnostic:None
        ~standing:(fun selection ->
          Keeper_registry_event_queue.admitted_selection_standing_result
            ~base_path
            keeper_name
            ~selection)
        batch
    with
    | Ok checked -> checked
    | Error detail -> fail ("dispatch refused the batch: " ^ detail)
  in
  let post_ids =
    List.map (fun (selection : Keeper_event_queue_state.pending_selection) ->
      selection.source.post_id)
  in
  check (list string) "the cancelled wake leaves the batch" [ "cancelled-occurrence" ]
    (post_ids withdrawn);
  check (list string) "the other wake stays admitted" [ "kept-occurrence" ]
    (post_ids (Keeper_heartbeat_source_batch.selections admitted));
  let module Loop = Keeper_heartbeat_loop in
  let complete selection =
    let result = complete_turn ~base_path ~keeper_name ~applied_at:203.0 selection in
    check_turn_acked "the admitted wake settles" result;
    Some (Loop.turn_terminal_settlement ~label:"dispatch" result)
  in
  let batch = Loop.settle_turn_batch ~complete (Keeper_heartbeat_source_batch.selections admitted) in
  check bool "the final admitted batch has every receipt" true
    (Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded batch
     = Loop.Due_schedule_served);
  check int "nothing stays pending" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

(* Both entries were present at dispatch. A concurrent cancellation then
   settles one without a receipt, while its sibling commits normally. *)
let test_withdrawal_after_dispatch_keeps_the_next_boundary () =
  let module Loop = Keeper_heartbeat_loop in
  let module Queue = Keeper_registry_event_queue in
  let post_id (s : Keeper_event_queue_state.pending_selection) = s.source.post_id in
  let run order =
    with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
    let selections = order selections in
    let admitted, withdrawn =
      match Keeper_heartbeat_source_batch.validate ~diagnostic:None
              ~standing:(fun selection ->
                Keeper_registry_event_queue.admitted_selection_standing_result
                  ~base_path keeper_name ~selection)
              (Keeper_heartbeat_source_batch.of_selections selections) with
      | Ok checked -> checked
      | Error detail -> fail detail
    in
    check int "both dispatched before cancellation" 0 (List.length withdrawn);
    let admitted = Keeper_heartbeat_source_batch.selections admitted in
    check (list string) "dispatch keeps both identities"
      (List.map post_id selections) (List.map post_id admitted);
    cancel_one_wake ~base_path ~keeper_name;
    let visits = ref [] in
    let complete selection =
      let id = post_id selection in
      visits := id :: !visits;
      let result = complete_turn ~base_path ~keeper_name ~applied_at:203.0 selection in
      (match result with
       | Ok Queue.Turn_selection_withdrawn -> check string "withdrawn" "cancelled-occurrence" id
       | Ok (Queue.Turn_source_acked _) ->
         check string "confirmed" "kept-occurrence" id;
         check_turn_acked "other wake gets its own receipt" result
       | Error detail -> fail detail);
      Some (Loop.turn_terminal_settlement ~label:"mixed" result)
    in
    let batch = Loop.settle_turn_batch ~complete admitted in
    check (list string) "each terminal called exactly once"
      (List.map post_id admitted) (List.rev !visits);
    check bool "no withdrawn row is retried" true (Loop.batch_settled batch);
    let service = Loop.due_schedule_service_of_batch
        ~cycle_status:Loop.Turn_cycle_turn_succeeded batch in
    check bool "a partial set of receipts cannot serve the boundary" true
      (service = Loop.No_due_schedule_served);
    let module Signal = Keeper_keepalive_signal in
    let idle = Signal.adaptive_idle_init ~now:0. ~warmup_sec:220. in
    let after channel =
      Loop.For_testing.adaptive_idle_after_cycle
        ~wake:Keeper_world_observation.Attention_wake
        ~cycle_status:Loop.Turn_cycle_turn_succeeded ~decided_channel:(Some channel)
        ~due_schedule:service ~now:203. idle
    in
    check bool "the pending boundary remains" true
      (after Keeper_world_observation.Scheduled_autonomous = idle);
    check (float 0.) "a real reaction cannot postpone the pending boundary" 17.
      (Signal.adaptive_idle_remaining ~now:203. ~base_interval_sec:1800.
         (after Keeper_world_observation.Reactive));
    check int "neither row needs redelivery" 0
      (Keeper_registry_event_queue.snapshot ~base_path keeper_name |> Keeper_event_queue.length)
  in
  run Fun.id;
  run List.rev
;;

let test_turn_batch_fences_reprioritized_schedule () =
  let module Queue = Keeper_registry_event_queue in
  let module Loop = Keeper_heartbeat_loop in
  let run stale_first =
    with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
    let changed (s : Keeper_event_queue_state.pending_selection) =
      String.equal s.source.post_id "cancelled-occurrence"
    in
    let stale, sibling =
      match List.partition changed selections with
      | [ stale ], [ sibling ] -> stale, sibling
      | _ -> fail "expected the selected pair"
    in
    let pending () =
      Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
      match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
      | Ok entries -> entries
      | Error detail -> fail detail
    in
    let change selection urgency =
      match Queue.reprioritize_pending_result ~base_path keeper_name ~selection ~urgency with
      | Error detail -> fail detail
      | Ok _ -> List.find changed (pending ())
    in
    (* A priority round trip changes only the incarnation. *)
    let elevated = change stale Keeper_event_queue.Immediate in
    let module P = Keeper_event_queue_persistence in
    let cancellation : P.accepted_cancellation =
      { source = stale.source; source_incarnation = stale.admitted_revision; reason="superseded"
      ; operator_operation_id = Keeper_event_queue_state.schedule_cancel_operation_id
          ~keeper_name ~admitted_revision:stale.admitted_revision stale.source } in
    check bool "a higher priority does not mean that the wake has left" true
      (Result.is_error (P.cancel_pending_if_present_result ~base_path ~keeper_name
         ~applied_at:202. ~cancellation ()));
    check bool "a stale terminal cannot report the newer admission withdrawn" true
      (Result.is_error (complete_turn ~base_path ~keeper_name ~applied_at:202. stale));
    check bool "the live admission survives both stale requests" true (List.mem elevated (pending ()));
    let replacement = change elevated Keeper_event_queue.Normal in
    check bool "only the generation changed" true
      (not (Int64.equal stale.admitted_revision replacement.admitted_revision)
       && { stale with admitted_revision = replacement.admitted_revision } = replacement);
    let finish = complete_turn ~base_path ~keeper_name ~applied_at:203.0 in
    let complete selection =
      let result = finish selection in
      if changed selection then check bool "stale selection refused" true (Result.is_error result)
      else check_turn_acked "sibling was acknowledged" result;
      Some (Loop.turn_terminal_settlement ~label:"turn completion" result)
    in
    let admitted = if stale_first then [ stale; sibling ] else [ sibling; stale ] in
    let batch = Loop.settle_turn_batch ~complete admitted in
    check bool "incomplete even with a committed sibling" false (Loop.batch_settled batch);
    check bool "the old batch cannot serve the boundary" true
      (Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded batch
       = Loop.No_due_schedule_served);
    check bool "only the new incarnation survives" true (pending () = [ replacement ]);
    (match finish sibling with
     | Ok (Queue.Turn_source_acked (Queue.Already_acked _)) -> ()
     | Ok _ -> fail "no exact replay for the sibling"
     | Error detail -> fail detail);
    check_turn_acked "replacement owns its own terminal" (finish replacement);
    check bool "the new selection is complete" true (List.is_empty (pending ()));
    let later = batch_wake ~schedule_id:"another-schedule" ~occurrence_id:"later-occurrence" in
    (match Queue.enqueue_stimulus_durable_result ~base_path keeper_name later with
     | Queue.Stimulus_enqueued -> ()
     | Queue.Stimulus_already_present -> fail "the next occurrence must be fresh"
     | Queue.Stimulus_shutdown_reserved op -> fail (Queue.shutdown_reserved_detail op)
     | Queue.Stimulus_storage_error detail -> fail detail);
    let third = match pending () with [ one ] -> one | _ -> fail "expected one pending" in
    check_turn_acked "a later occurrence can displace the receipt" (finish third);
    check bool "all three occurrences retired" true (List.is_empty (pending ()));
    (match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
     | Error detail -> fail detail
     | Ok state -> check int "projection drained" 0
         (List.length (Keeper_event_queue_state.transition_outbox state)));
    List.iter
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         match Server_schedule_consumers.resolve_keeper_wake_occurrence
                 ~base_path ~keeper_name ~stimulus_id:selection.source.post_id with
         | Ok (Server_schedule_consumers.Terminal_completed_at (owner, _, _)) ->
           check string "resolution after displacement" keeper_name owner
         | Error detail -> fail detail
         | Ok _ -> fail "lost a completed occurrence after displacement")
      [ replacement; sibling; third ];
    (match Keeper_reaction_ledger.schedule_occurrence_receipt_result ~base_path ~keeper_name
             ~occurrence_id:replacement.source.post_id with
     | Error detail -> fail detail
     | Ok None -> fail "missing displaced receipt"
     | Ok (Some receipt) ->
       check int64 "only the replacement generation is archived"
         replacement.admitted_revision receipt.source_incarnation)
  in
  run true;
  run false
;;

(* A producer can observe absence and reach the queue after another
   worker has completed or cancelled the occurrence. The third ACK
   displaces a receipt and must not be poisoned by a second generation. *)
let test_ordinary_admission_respects_schedule_history () =
  let module P = Keeper_event_queue_persistence in
  let module Queue = Keeper_registry_event_queue in
  let module Consumer = Server_schedule_consumers in
  let require = function Ok x -> x | Error detail -> fail detail in
  let run ~via_alias cancelled =
    with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
    let victim, sibling =
      match List.partition (fun (s : Keeper_event_queue_state.pending_selection) ->
          String.equal s.source.post_id "cancelled-occurrence") selections with
      | [ victim ], [ sibling ] -> victim, sibling
      | _ -> fail "expected two independent occurrences"
    in
    let source = victim.source in
    let alias = Common.masc_dir_from_base_path ~base_path in
    let projection_base = if via_alias then alias else base_path in
    let state () =
      P.For_testing.reset_snapshot_cache_for_testing ();
      P.load_state_result ~base_path ~keeper_name |> require
    in
    let finish selection = complete_turn ~base_path ~keeper_name ~applied_at:204.0 selection in
    let check_final base_path =
      match Consumer.resolve_keeper_wake_occurrence ~base_path ~keeper_name
              ~stimulus_id:source.post_id with
      | Ok (Terminal_cancelled_at (owner, _, _, Terminal_evidence_recorded)) when cancelled ->
        check string "cancellation belongs to the owner" keeper_name owner
      | Ok (Terminal_completed_at (owner, _, Terminal_evidence_recorded)) when not cancelled ->
        check string "completion belongs to the owner" keeper_name owner
      | Error detail -> fail detail
      | Ok _ -> fail "lost the original disposition"
    in
    let refused base_path =
      let before = state () in
      let published _ = fail "a rejected insertion was published" in
      (match Queue.enqueue_stimulus_durable_result ~base_path keeper_name source with
       | Queue.Stimulus_storage_error _ -> ()
       | _ -> fail "the regular path reopened a terminal occurrence");
      check bool "a callback cannot reinsert the occurrence" true
        (Result.is_error (P.update_checked_result ~base_path ~keeper_name ~after_commit:published
           (fun q -> Ok (Keeper_event_queue.enqueue q source))));
      check bool "one-shot delivery cannot bypass the queue history" true
        (Result.is_error (P.enqueue_stimulus_once_result ~base_path ~keeper_name
           ~after_commit:published ~already_delivered:(fun () -> Ok false) source));
      check bool "locked admission cannot bypass the queue history" true
        (Result.is_error (P.with_stimulus_admission ~base_path ~keeper_name
           ~after_commit:published (fun insert -> insert source) |> require));
      check bool "no queue mutation on refusal" true (before = state ());
      check_final base_path
    in
    if cancelled then cancel_one_wake ~base_path ~keeper_name
    else check_turn_acked "complete the original" (finish victim);
    refused base_path;
    check_turn_acked "unrelated sibling still completes"
      (complete_turn ~base_path:projection_base ~keeper_name ~applied_at:204.0 sibling);
    let archived = Keeper_reaction_ledger.schedule_occurrence_receipt_result
        ~base_path ~keeper_name ~occurrence_id:source.post_id |> require in
    check bool "the first receipt was displaced" true (Option.is_some archived);
    refused base_path;
    refused alias;
    let later = batch_wake ~schedule_id:"cancelled-schedule" ~occurrence_id:"next-firing" in
    (match Queue.enqueue_stimulus_durable_result ~base_path keeper_name later with
     | Queue.Stimulus_enqueued -> ()
     | Queue.Stimulus_storage_error detail -> fail detail
     | _ -> fail "another occurrence of the same schedule must remain usable");
    check_turn_acked "a later firing can retire" (finish (pending_selection_exn ~base_path ~keeper_name));
    let current = state () in
    check int "no pending item" 0 (List.length (Keeper_event_queue_state.pending_selections current));
    check int "no blocked follow-up" 0 (List.length (Keeper_event_queue_state.transition_outbox current));
    check_final base_path;
    check_final alias
  in
  List.iter (fun via_alias -> run ~via_alias false; run ~via_alias true) [ false; true ]
;;

let test_ordinary_admission_requires_a_fresh_occurrence () =
  with_workspace @@ fun config ->
  let module P = Keeper_event_queue_persistence in
  let module Q = Keeper_event_queue in
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "schedule-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let source = batch_wake ~schedule_id:"daily" ~occurrence_id:"claimed" in
  let another = batch_wake ~schedule_id:"daily" ~occurrence_id:"fresh" in
  let enqueue = P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name in
  let pending () = match P.pending_selections_result ~base_path ~keeper_name with
    | Ok entries -> entries
    | Error detail -> fail detail in
  check bool "one write cannot add the same occurrence twice" true
    (Result.is_error (P.update_result ~base_path ~keeper_name (fun q ->
       Q.enqueue (Q.enqueue q source) {source with urgency = Immediate})));
  let path = Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
      ~base_path ~keeper_name ~occurrence_id:source.post_id in
  mkdir_p (Filename.dirname path);
  write_file path "{";
  check bool "an unreadable receipt cannot authorize admission" true
    (Result.is_error (enqueue source));
  check int "neither write left a pending row" 0 (List.length (pending ()));
  check bool "a different occurrence is unaffected" true (enqueue another = Ok P.Enqueued);
  check bool "an existing occurrence is confirmed without reinsertion" true
    (enqueue another = Ok P.Already_present);
  check int "the fresh occurrence is present once" 1 (List.length (pending ()));
  let selection = List.hd (pending ()) in
  let archive = Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
      ~base_path ~keeper_name ~occurrence_id:another.post_id in
  write_file archive "{";
  let check_pending () = P.confirm_pending_result ~base_path ~keeper_name
      ~after_commit:ignore ~refresh:ignore
      ~source_incarnation:selection.admitted_revision selection.source in
  let finish () = complete_turn ~base_path ~keeper_name ~applied_at:207.0 selection in
  check bool "a new archive failure revokes confirmation" true (Result.is_error (check_pending ()));
  check bool "a new archive failure blocks the WAL" true (Result.is_error (finish ()));
  check bool "the exact selection survives" true (pending () = [selection]);
  Sys.remove archive;
  check bool "after repair the same generation can be confirmed" true (check_pending () = Ok ());
  check_turn_acked "the same generation can now commit" (finish ());
  write_file archive "{";
  check_turn_acked "exact operation replay does not spend a pending row" (finish ())
;;

let test_schedule_receipts_and_incomplete_terminals () =
  with_two_schedule_wakes @@ fun ~base_path ~keeper_name selections ->
  let module Loop = Keeper_heartbeat_loop in
  let module Queue = Keeper_registry_event_queue in
  let classify result = Loop.turn_terminal_settlement ~label:"completed" result in
  let service batch =
    Loop.due_schedule_service_of_batch ~cycle_status:Loop.Turn_cycle_turn_succeeded batch
  in
  let verify label ~settled ~served batch =
    check bool (label ^ " queue check") settled (Loop.batch_settled batch);
    check bool (label ^ " cadence") served (service batch = Loop.Due_schedule_served)
  in
  let finish selection =
    let result = complete_turn ~base_path ~keeper_name ~applied_at:203.0 selection in
    check_turn_acked "the selected occurrence has a receipt" result;
    result
  in
  let terminal selection = Some (classify (finish selection)) in
  verify "empty" ~settled:false ~served:false (Loop.settle_turn_batch ~complete:terminal []);
  let saved = ref [] in
  let capture selection =
    let result = finish selection in
    (match result with
     | Ok (Queue.Turn_source_acked (Queue.Acked receipt)) -> saved := receipt :: !saved
     | Ok (Queue.Turn_source_acked (Queue.Already_acked _ | Queue.Ack_committed_followup_failed _))
     | Ok Queue.Turn_selection_withdrawn | Error _ -> fail "expected a fresh receipt");
    Some (classify result)
  in
  verify "new receipts" ~settled:true ~served:true
    (Loop.settle_turn_batch ~complete:capture selections);
  let replay selection =
    match finish selection with
    | Ok (Queue.Turn_source_acked (Queue.Already_acked receipt)) -> receipt
    | Ok (Queue.Turn_source_acked (Queue.Acked _ | Queue.Ack_committed_followup_failed _))
    | Ok Queue.Turn_selection_withdrawn | Error _ -> fail "expected an idempotent terminal"
  in
  let first, sibling = match selections with
    | [a; b] -> a, b
    | _ -> fail "expected a two-entry batch"
  in
  (* Projection retires a displaced turn receipt with no standing asker
     (#38527). The summary for the original batch retained both ACKs.
     A later call can still replay the newest receipt. It has no receipt
     for the older row and must not certify that batch a second time. *)
  let receipt = match !saved with
    | [latest; earlier] ->
      check bool "latest receipt replayed exactly" true (latest = replay sibling);
      earlier
    | _ -> fail "expected independent receipts"
  in
  verify "current receipt" ~settled:true ~served:true
    (Loop.settle_turn_batch ~complete:terminal [sibling]);
  let after_projection selection =
    let result = complete_turn ~base_path ~keeper_name ~applied_at:204.0 selection in
    Some (classify result)
  in
  verify "displaced receipt" ~settled:true ~served:false
    (Loop.settle_turn_batch ~complete:after_projection selections);
  let check_partial label ~settled missing =
    let visits = ref 0 in
    let complete selection =
      incr visits;
      if !visits = 1 then missing else terminal selection
    in
    verify label ~settled ~served:false (Loop.settle_turn_batch ~complete [first; sibling]);
    check int "a missing ACK never short-circuits its sibling" 2 !visits
  in
  check_partial "retained" ~settled:false None;
  let write_error = classify (Error "write failed") in
  check bool "a write failure is reported" true (Option.is_some write_error.queue_failure);
  check_partial "unwritten" ~settled:false (Some write_error);
  List.iter (fun stage ->
    let failed = classify (Ok (Queue.Turn_source_acked
        (Queue.Ack_committed_followup_failed { receipt; stage; detail = "follow-up" }))) in
    check bool "a failed follow-up is reported" true (Option.is_some failed.queue_failure);
    check_partial "receipt with failed follow-up" ~settled:true (Some failed))
    [ `Checkpoint; `Wal_compaction; `Projection ]
;;

(* A withdrawal reads the pending list once and then cancels entry by entry,
   each under its own queue lock. A turn terminal that settles an entry in
   between leaves nothing for that cancellation: it answers
   [Cancellation_source_withdrawn] and writes nothing, so the withdrawal goes
   on to the next entry instead of failing. *)
let test_withdrawal_skips_an_entry_a_turn_settled_first () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let _occurrence_id = tick_ok config ~now:201.0 |> single_occurrence_id in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let cancellation =
    { Keeper_event_queue_state.source = selection.source
    ; source_incarnation = selection.admitted_revision
    ; operator_operation_id =
        Keeper_event_queue_state.schedule_cancel_operation_id ~keeper_name
          ~admitted_revision:selection.admitted_revision selection.source
    ; reason = "schedule cancelled after its turn already settled the wake"
    }
  in
  complete_turn ~base_path ~keeper_name ~applied_at:202.0 selection
  |> check_turn_acked "the turn settles its wake first";
  (match
     Keeper_event_queue_persistence.cancel_pending_if_present_result
       ~base_path
       ~keeper_name
       ~applied_at:203.0
       ~cancellation
       ()
   with
   | Ok Keeper_event_queue_persistence.Cancellation_source_withdrawn -> ()
   | Ok (Keeper_event_queue_persistence.Cancellation_committed _) ->
     fail "the cancellation committed a receipt for an entry already settled"
   | Error detail -> fail ("the cancellation failed on a settled entry: " ^ detail));
  (match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
   | Error detail -> fail detail
   | Ok state ->
     (match Keeper_event_queue_state.transition_outbox state with
      | [] -> ()
      | _ :: _ -> fail "the skipped cancellation left a transition in the outbox"));
  match
    Keeper_registry_event_queue.cancel_scheduled_wakes_result
      ~base_path
      keeper_name
      ~applied_at:204.0
      ~schedule_ids:[ request.schedule_id ]
      ~reason:"schedule cancelled"
  with
  | Ok 0 -> ()
  | Ok n -> failf "nothing was pending, yet %d wake(s) were withdrawn" n
  | Error detail -> fail ("withdrawal after the turn settled failed: " ^ detail)
;;

let test_keeper_purge_cancels_future_schedule_intent () =  with_workspace
  @@ fun config ->
  let keeper_name = "purged-keeper" in
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"future-purge-schedule"
      ~keeper_name
  in
  (match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
   | Ok () -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | Some stored ->
    check string "future wake is cancelled" "cancelled"
      (Schedule_domain.schedule_status_to_string stored.status)
  | None -> fail "cancelled future schedule missing"
;;

let test_shutdown_fence_rejects_schedule_intake_before_enqueue () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "fresh shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name
           ~operation_id
         : Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
       let request = create_keeper_wake_schedule config in
       let result = tick_ok config ~now:201.0 in
       check int "a fenced target is not dispatched" 0 (List.length result.dispatches);
       (match result.held with
        | [ { reason = Schedule_runner.Target_intake_fenced { target; fence_owner }; _ } ] ->
          check string "hold names the fenced keeper" keeper_name target;
          check string "hold names the exact fence owner"
            (Keeper_shutdown_types.Operation_id.to_string operation_id)
            fence_owner
        | _ -> fail "shutdown-fenced schedule was not held on its fence");
       check int "shutdown-fenced dispatch writes no queue entry" 0
         (Keeper_registry_event_queue.snapshot ~base_path keeper_name
          |> Keeper_event_queue.length);
       match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
       | Some stored ->
         check string "shutdown-fenced schedule stays due, not running" "due"
           (Schedule_domain.schedule_status_to_string stored.status)
       | None -> fail "shutdown-fenced schedule disappeared")
;;

(* 2026-09-22 (#34642): a Dashboard purge finished its cleanup, then its
   completion failed to withdraw the Keeper's scheduled wakes because the event
   queue snapshot did not decode. The purge stayed [Finalized] with a failed
   completion and kept its intake fence. The snapshot was repaired outside the
   process a minute later, yet nothing in the process walked the purge again
   until a restart 28 minutes after that. This replays the sequence tick by
   tick and requires the first tick after the repair to settle the purge. *)
let rec files_named root name =
  if Sys.is_directory root
  then
    Sys.readdir root
    |> Array.to_list
    |> List.concat_map (fun entry -> files_named (Filename.concat root entry) name)
  else if String.equal (Filename.basename root) name
  then [ root ]
  else []
;;

let fenced_purge_operation
    ?(completion = Keeper_shutdown_types.Completion_pending Dashboard_keeper_purged)
    config
    ~keeper_name
    meta
  =
  let trace_id =
    match Keeper_id.Trace_id.of_string ("trace-" ^ keeper_name) with
    | Ok trace_id -> trace_id
    | Error detail -> fail detail
  in
  let evidence : Keeper_shutdown_types.finalization_evidence =
    { cleanup =
        { settled_task_ids = []
        ; pending_confirms_removed = 0
        ; meta_snapshot_digest = Keeper_meta_json.Snapshot_digest.of_meta meta
        }
    ; meta_removed = true
    ; session_removed = true
    ; registry_unregistered = true
    ; completion
    }
  in
  let operation : Keeper_shutdown_types.t =
    { schema_version = Keeper_shutdown_types.schema_version
    ; revision = 1
    ; operation_id = Keeper_shutdown_types.Operation_id.generate ()
    ; keeper_name
    ; lane_ownership = Dormant_meta
    ; trace_id
    ; actor = "operator"
    ; cleanup_intent =
        { reason = Dashboard_keeper_purge { requested_name = keeper_name }
        ; remove_session = true
        }
    ; turn_disposition = No_inflight_turn
    ; expected_backlog_version = 0
    ; owned_task_ids = []
    ; join_evidence = None
    ; phase = Finalized evidence
    ; created_at = Masc_domain.now_iso ()
    ; updated_at = Masc_domain.now_iso ()
    }
  in
  (match Keeper_shutdown_store.persist_new ~config operation with
   | Ok () -> ()
   | Error error -> fail (Keeper_shutdown_store.error_to_string error));
  operation
;;

let test_fenced_purge_settles_on_the_first_tick_after_its_blocker_is_repaired () =
  with_workspace
  @@ fun config ->
  let keeper_name = "purged-under-bad-queue" in
  let base_path = config.Workspace_utils.base_path in
  let meta = (register_keeper config keeper_name).Keeper_registry_types.meta in
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"purge-fenced-interval"
      ~keeper_name
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
  in
  (* A second schedule on the same Keeper: holding two must still ask the
     fence owner once per tick. *)
  let sibling =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"purge-fenced-sibling"
      ~keeper_name
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
  in
  (* One wake is enqueued before the purge, as on 2026-09-22, so the
     completion has a pending wake to withdraw. *)
  let first = tick_ok config ~now:201.0 in
  check (list string) "the wakes before the purge are delivered"
    [ "succeeded"; "succeeded" ]
    (List.map
       (fun (dispatch : Schedule_runner.dispatch_result) ->
          Schedule_runner.dispatch_status_to_string dispatch.status)
       first.dispatches);
  let snapshot_path =
    match
      files_named base_path Keeper_event_queue_persistence.snapshot_filename
      |> List.filter (fun path -> String_util.contains_substring path keeper_name)
    with
    | [ path ] -> path
    | paths -> failf "expected one queue snapshot, found %d" (List.length paths)
  in
  let readable_snapshot = read_file snapshot_path in
  let operation = fenced_purge_operation config ~keeper_name meta in
  let operation_label =
    Keeper_shutdown_types.Operation_id.to_string operation.operation_id
  in
  (match
     Keeper_owner_registry.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id:operation.operation_id
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
  let completion_attempts = ref 0 in
  Keeper_shutdown_finalize.register_completion_handler
    (fun config operation _action ->
       incr completion_attempts;
       Server_schedule_consumers.cancel_keeper_schedules
         config
         ~keeper_name:operation.Keeper_shutdown_types.keeper_name
       |> Result.map_error Schedule_store.store_error_to_string);
  Fun.protect
    ~finally:(fun () ->
      Keeper_shutdown_finalize.For_testing.reset_completion_handler ();
      Keeper_process_switch.For_testing.clear ())
    (fun () ->
       (* Each tick runs under its own process switch so the finalization it
          asks for has finished before the tick is judged. *)
       let tick now =
         Eio.Switch.run (fun sw ->
           Keeper_process_switch.set sw;
           let result = tick_ok config ~now in
           Server_schedule_consumers.resume_fenced_owners config
             ~newly_held:result.held result.held;
           result)
       in
       let fence () =
         Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name
         |> Option.map Keeper_shutdown_types.Operation_id.to_string
       in
       let stored_phase () =
         match
           Keeper_shutdown_store.load ~config ~keeper_name operation.operation_id
         with
         | Ok stored -> stored.phase
         | Error error -> fail (Keeper_shutdown_store.error_to_string error)
       in
       write_file snapshot_path "{\"schema\":\"keeper.event_queue.state.v18\"}";
       let blocked_ticks = [ 261.0; 262.0; 263.0 ] in
       let log_cursor =
         match Log.Ring.recent ~limit:1 () with
         | [] -> -1
         | entry :: _ -> entry.Log.Ring.seq
       in
       List.iteri
         (fun index now ->
            let result = tick now in
            let label = Printf.sprintf "blocked tick %d" (index + 1) in
            check int (label ^ ": nothing is dispatched into the fence") 0
              (List.length result.dispatches);
            check (list string) (label ^ ": both schedules are held on the purge's fence")
              [ operation_label; operation_label ]
              (List.map
                 (fun ({ reason; _ } : Schedule_runner.held) ->
                    match reason with
                    | Schedule_runner.Target_intake_fenced { fence_owner; _ } -> fence_owner
                    | Schedule_runner.Waiting_until _ -> "next delivery boundary"
                    | Schedule_runner.Previous_occurrence_unconsumed ->
                      "previous occurrence")
                 result.held);
            check int (label ^ ": the fence owner is asked once per tick")
              (index + 1) !completion_attempts;
            check (option string) (label ^ ": the fence stays") (Some operation_label)
              (fence ());
            (match stored_phase () with
             | Finalized { completion = Completion_delivery_failed _; _ } -> ()
             | phase ->
               failf "%s: a failed walk changed the phase to %s" label
                 (Keeper_shutdown_types.phase_to_string phase));
            match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
            | Some stored ->
              check string (label ^ ": the held schedule stays due") "due"
                (Schedule_domain.schedule_status_to_string stored.status)
            | None -> fail (label ^ ": schedule disappeared"))
         blocked_ticks;
       (* The stop is news once. Later ticks that stop on the same recorded
          reason are not errors, or they would bury every other line. *)
       check int "a stop on an unchanged reason is an error only once" 1
         (Log.Ring.recent ~since_seq:log_cursor ~min_level:(Log.level_to_int Log.Error) ()
          |> List.filter (fun (entry : Log.Ring.entry) ->
            String_util.contains_substring entry.message
              "re-driven shutdown finalization stopped")
          |> List.length);
       (* The repair happens outside the process; nothing tells the process. *)
       write_file snapshot_path readable_snapshot;
       let repaired = tick 264.0 in
       check int "repaired tick: nothing is dispatched" 0
         (List.length repaired.dispatches);
       check int "repaired tick: the purge is walked once more"
         (List.length blocked_ticks + 1) !completion_attempts;
       check (option string) "repaired tick: the fence is released" None (fence ());
       List.iter
         (fun (schedule : Schedule_domain.schedule_request) ->
            match Schedule_store.get_schedule config ~schedule_id:schedule.schedule_id with
            | Some stored ->
              check string "repaired tick: the purge cancelled the schedule" "cancelled"
                (Schedule_domain.schedule_status_to_string stored.status)
            | None -> fail "cancelled schedule disappeared")
         [ request; sibling ];
       let after = tick 265.0 in
       check int "after: nothing is held" 0 (List.length after.held);
       check int "after: nothing is dispatched" 0 (List.length after.dispatches);
       check int "after: the settled purge is not walked again"
         (List.length blocked_ticks + 1) !completion_attempts)
;;

(* #38629: the purge receipt is delivered but the fence release failed, so the
   fence stays until the next restart. The re-drive retries only the release,
   and only while the fence is this operation's. *)
let test_delivered_purge_releases_only_its_own_fence () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let delivered = Keeper_shutdown_types.Completion_delivered Dashboard_keeper_purged in
  let fence keeper_name =
    Keeper_shutdown_intake_fence.shutdown_operation_id ~base_path ~keeper_name
    |> Option.map Keeper_shutdown_types.Operation_id.to_string
  in
  let tick now =
    Eio.Switch.run (fun sw ->
      Keeper_process_switch.set sw;
      let result = tick_ok config ~now in
      Server_schedule_consumers.resume_fenced_owners config
        ~newly_held:result.held result.held;
      result)
  in
  Fun.protect
    ~finally:(fun () -> Keeper_process_switch.For_testing.clear ())
    (fun () ->
       let own = "delivered-own-fence" in
       let own_meta = (register_keeper config own).Keeper_registry_types.meta in
       ignore
         (create_named_keeper_wake_schedule config ~schedule_id:"delivered-own"
            ~keeper_name:own
          : Schedule_domain.schedule_request);
       let own_operation =
         fenced_purge_operation ~completion:delivered config ~keeper_name:own own_meta
       in
       (match
          Keeper_owner_registry.begin_shutdown ~base_path ~keeper_name:own
            ~operation_id:own_operation.operation_id
        with
        | Ok _ -> ()
        | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
       let other = "delivered-other-fence" in
       let other_meta = (register_keeper config other).Keeper_registry_types.meta in
       ignore
         (create_named_keeper_wake_schedule config ~schedule_id:"delivered-other"
            ~keeper_name:other
          : Schedule_domain.schedule_request);
       let other_operation =
         fenced_purge_operation ~completion:delivered config ~keeper_name:other
           other_meta
       in
       let newer = Keeper_shutdown_types.Operation_id.generate () in
       (match
          Keeper_owner_registry.begin_shutdown ~base_path ~keeper_name:other
            ~operation_id:newer
        with
        | Ok _ -> ()
        | Error error -> fail (Keeper_owner_registry.command_error_to_string error));
       (match
          Keeper_shutdown_runtime.redrive_finalization ~config ~keeper_name:other
            ~operation_id:other_operation.operation_id
        with
        | Ok
            (Keeper_shutdown_runtime.Redrive_not_in_process
              (Keeper_shutdown_types.Finalized _)) -> ()
        | Ok _ -> fail "a delivered purge with another fence owner was reported as walked"
        | Error error ->
          fail (Keeper_shutdown_runtime.redrive_error_to_string error));
       let first = tick 201.0 in
       check int "both fenced schedules are held" 2 (List.length first.held);
       check (option string) "the delivered purge releases its own fence" None
         (fence own);
       check (option string) "a fence another operation holds is left alone"
         (Some (Keeper_shutdown_types.Operation_id.to_string newer))
         (fence other);
       let second = tick 202.0 in
       check (list string) "only the other keeper stays held" [ "delivered-other" ]
         (List.map
            (fun ({ signal; _ } : Schedule_runner.held) -> signal.schedule_id)
            second.held))
;;

let test_shutdown_fence_covers_direct_durable_queue_producers () =
  with_workspace
  @@ fun config ->
  let keeper_name = "direct-queue-producer-fenced" in
  let base_path = config.Workspace_utils.base_path in
  let stimulus : Keeper_event_queue.stimulus =
    { post_id = "direct-queue-producer-fenced-stimulus"
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = 201.0
    ; payload = Keeper_event_queue.Bootstrap
    }
  in
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "fresh direct-producer shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name
           ~operation_id
         : Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
       let expected_rejection =
         Printf.sprintf
           "keeper durable intake rejected by shutdown operation=%s"
           (Keeper_shutdown_types.Operation_id.to_string operation_id)
       in
       (match
          Keeper_registry_event_queue.enqueue_durable_result
            ~base_path
            keeper_name
            stimulus
        with
        | Error detail ->
          check string "direct durable enqueue reports shutdown fence"
            expected_rejection
            detail
        | Ok () -> fail "direct durable enqueue bypassed shutdown fence");
       (match
          Keeper_registry_event_queue.enqueue_stimulus_durable_result
            ~base_path
            keeper_name
            stimulus
        with
        | Keeper_registry_event_queue.Stimulus_shutdown_reserved reserved_by ->
          check bool "direct stimulus enqueue names the shutdown operation" true
            (Keeper_shutdown_types.Operation_id.equal operation_id reserved_by)
        | Keeper_registry_event_queue.Stimulus_storage_error detail ->
          fail
            ("direct stimulus enqueue reported the shutdown fence as a storage \
              failure: "
             ^ detail)
        | Keeper_registry_event_queue.Stimulus_enqueued
        | Keeper_registry_event_queue.Stimulus_already_present ->
          fail "direct stimulus enqueue bypassed shutdown fence");
       Keeper_registry_event_queue.enqueue ~base_path keeper_name stimulus;
       check int "direct enqueue writes no queue entry" 0
         (Keeper_registry_event_queue.snapshot ~base_path keeper_name
          |> Keeper_event_queue.length))
;;

let test_transferred_retry_uses_resolved_owner_shutdown_fence () =
  with_workspace
  @@ fun config ->
  let source_keeper = "schedule-transfer-source" in
  let target_keeper = "schedule-transfer-target" in
  let base_path = config.Workspace_utils.base_path in
  let source_ledger = reaction_ledger_dir ~base_path ~keeper_name:source_keeper in
  mkdir_p (Filename.dirname source_ledger);
  write_empty_file source_ledger;
  ignore (persist_keeper_meta config source_keeper : Keeper_meta_contract.keeper_meta);
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"resolved-owner-fence"
      ~keeper_name:source_keeper
  in
  let first = tick_ok config ~now:201.0 in
  check string "first dispatch remains retryable" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd first.dispatches).status);
  Sys.remove source_ledger;
  mkdir_p source_ledger;
  let selection = pending_selection_exn ~base_path ~keeper_name:source_keeper in
  let target_meta = persist_keeper_meta config target_keeper in
  let transfer : Keeper_registry_event_queue.accepted_transfer =
    { source = selection.source
    ; source_incarnation = selection.admitted_revision
    ; operator_operation_id = "resolved-owner-fence-transfer"
    ; from_keeper = source_keeper
    ; to_keeper = target_keeper
    ; target_trace_id = target_meta.runtime.trace_id
    }
  in
  (match
     Keeper_registry_event_queue.transfer_pending_accepted_result
       ~base_path
       source_keeper
       ~applied_at:201.5
       ~transfer
   with
   | Ok (Keeper_registry_event_queue.Transition_applied _) -> ()
   | Ok (Keeper_registry_event_queue.Transition_already_applied _) ->
     fail "first resolved-owner transfer was already applied"
   | Ok
       (Keeper_registry_event_queue.Transition_committed_followup_failed
          { detail; _ }) ->
     fail detail
   | Error detail ->
     fail (Keeper_registry_event_queue.transfer_pending_error_to_string detail));
  (match
     Keeper_event_queue_recovery.project_owner_result
       ~base_path
       ~keeper_name:source_keeper
   with
   | Ok Keeper_event_queue_recovery.Transition_converged -> ()
   | Ok _ -> fail "resolved-owner transfer projection did not converge"
   | Error error ->
     fail (Keeper_event_queue_recovery.projection_error_to_string error));
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_shutdown_intake_fence.begin_shutdown
       ~base_path
       ~keeper_name:target_keeper
       ~operation_id
   with
   | Keeper_shutdown_intake_fence.Reserved _ -> ()
   | Keeper_shutdown_intake_fence.Already_reserved _ ->
     fail "fresh target shutdown fence was already reserved");
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_shutdown_intake_fence.rollback_shutdown
           ~base_path
           ~keeper_name:target_keeper
           ~operation_id
         : Keeper_shutdown_intake_fence.rollback_result))
    (fun () ->
       let retried = tick_ok config ~now:202.0 in
       (match retried.dispatches with
        | [ { status = Schedule_runner.Dispatch_failed
            ; error = Some detail
            ; _
            } ] ->
          check string
            "retry reports the resolved owner fence"
            (Printf.sprintf
               "retryable schedule dispatch failure: scheduled keeper wake rejected by shutdown fence keeper=%s operation=%s; schedule returned to due for retry"
               target_keeper
               (Keeper_shutdown_types.Operation_id.to_string operation_id))
            detail
        | _ -> fail "transferred retry bypassed the resolved owner fence");
       check int "target occurrence remains durable" 1
         (Keeper_registry_event_queue.snapshot ~base_path target_keeper
          |> Keeper_event_queue.length);
       match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
       | Some stored ->
         check string "resolved-owner fence leaves retry due" "due"
           (Schedule_domain.schedule_status_to_string stored.status)
       | None -> fail "resolved-owner schedule disappeared")
;;

let test_shutdown_join_waits_for_inflight_schedule_intake () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let signal =
    match Schedule_runner.tick ~pending_settlements:[] config ~now:201.0
      ~retention_days:Schedule_store.terminal_schedule_retention_days with
    | Ok { emitted = [ signal ]; _ } -> signal
    | Ok _ -> fail "expected one durable schedule signal"
    | Error error -> fail (Schedule_runner.tick_failure_to_string error)
  in
  let running =
    match
      Schedule_store.start_due_candidate
        config
        ~now:201.5
        ~candidate:request
    with
    | Ok started -> started.request
    | Error error -> fail (Schedule_store.store_error_to_string error)
  in
  let intake_started, intake_started_u = Eio.Promise.create () in
  let release_intake, release_intake_u = Eio.Promise.create () in
  let join_completed, join_completed_u = Eio.Promise.create () in
  Eio.Fiber.both
    (fun () ->
       match
         Server_schedule_consumers.consumer.dispatch
           config
           ~now:202.0
           signal
           running
           ~commit_acceptance:(fun _detail ->
             Eio.Promise.resolve intake_started_u ();
             Eio.Promise.await release_intake;
             Error
               (Schedule_runner.Retryable_dispatch_failure
                  "test releases schedule acceptance"))
       with
       | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
       | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
       | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
         fail ("schedule intake became terminal: " ^ detail)
       | Ok _ -> fail "test acceptance unexpectedly committed")
    (fun () ->
       Eio.Promise.await intake_started;
       (match
          Keeper_shutdown_intake_fence.begin_shutdown
            ~base_path
            ~keeper_name
            ~operation_id
        with
        | Keeper_shutdown_intake_fence.Reserved _ -> ()
        | Keeper_shutdown_intake_fence.Already_reserved _ ->
          fail "fresh shutdown fence was already reserved");
       Fun.protect
         ~finally:(fun () ->
           ignore
             (Keeper_shutdown_intake_fence.rollback_shutdown
                ~base_path
                ~keeper_name
                ~operation_id
              : Keeper_shutdown_intake_fence.rollback_result))
         (fun () ->
            Eio.Fiber.both
              (fun () ->
                 Keeper_shutdown_intake_fence.await_idle_after_shutdown
                   ~base_path
                   ~keeper_name;
                 Eio.Promise.resolve join_completed_u ())
              (fun () ->
                 Eio.Fiber.yield ();
                 check bool "shutdown join waits for durable intake" true
                   (Option.is_none (Eio.Promise.peek join_completed));
                 Eio.Promise.resolve release_intake_u ();
                 Eio.Promise.await join_completed)))
;;

let test_keeper_wake_reconfirms_unpublished_pending ~workspace_directory () =
  with_workspace @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let entry = register_keeper config keeper_name in
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
      let live () = Atomic.get entry.Keeper_registry_types.event_queue |> Keeper_event_queue.to_list in
      ignore (create_keeper_wake_schedule config : Schedule_domain.schedule_request);
      let attempted = ref false in
      let owner = Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name in
      let target =
        if workspace_directory then Filename.dirname (Filename.dirname owner) else owner in
      let sync path =
        if String.equal path target then (
          attempted := true;
          Error "fixture: directory not synchronized")
        else Fs_compat.sync_file_and_parent_strict path in
      let dispatch _ ~now (signal : Schedule_runner.wake_signal)
            (request : Schedule_domain.schedule_request) ~commit_acceptance:_ =
        let occurrence_id = Schedule_occurrence_id.to_string signal.occurrence_id in
        let source = match Server_schedule_consumers.keeper_wake_stimulus_for_occurrence
              ~request ~occurrence_id ~due_at:request.due_at ~arrived_at:now with
          | Ok (_, source) -> source
          | Error detail -> fail detail in
        match Keeper_event_queue_persistence.For_testing.checkpoint_with_sync
                ~sync ~base_path ~keeper_name (`Strict source) with
        | Ok () -> fail "initial dispatch did not fail at the directory boundary"
        | Error detail -> Error (Schedule_runner.Retryable_dispatch_failure detail)
      in
      let consumer = { Server_schedule_consumers.consumer with Schedule_runner.dispatch } in
      let first = tick_ok ~consumer config ~now:201. in
      let id = single_occurrence_id first in
      check bool "rename was visible at a failed directory sync" true !attempted;
      check bool "the first dispatch was not accepted" true
        ((List.hd first.dispatches).status = Schedule_runner.Dispatch_failed);
      let exact = pending_selection_exn ~base_path ~keeper_name in
      check string "renamed occurrence on disk" id exact.source.post_id;
      check int "no early publication" 0 (List.length (live ()));
      let retry = tick_ok config ~now:202. in
      check bool "the next tick durably accepts the occurrence" true
        ((List.hd retry.dispatches).status = Schedule_runner.Dispatch_succeeded);
      check int "no new occurrence" 0 (List.length retry.emitted);
      check bool "same selection and original delivery destination" true
        (pending_selection_exn ~base_path ~keeper_name = exact);
      check bool "registered Keeper sees exactly the original occurrence" true
        (live () = [exact.source]);
      match Keeper_reaction_ledger.event_queue_reaction_evidence_result
              ~base_path ~keeper_name ~stimulus_id:id with
      | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
        check int "one repaired stimulus row" 1 evidence.matched_record_count
      | _ -> fail "expected one recorded scheduled wake")
;;

let with_retry_source f =
  with_workspace @@ fun config ->
  let request = create_keeper_wake_schedule config in
  let base_path = config.Workspace_utils.base_path in
  let stimulus_id = Schedule_occurrence_id.make ~schedule_id:request.schedule_id
      ~schedule_instance_id:request.schedule_instance_id ~due_at:request.due_at
      ~payload_digest:(Schedule_domain.payload_digest request.payload)
    |> Schedule_occurrence_id.to_string in
  let keeper_name, source =
    match Server_schedule_consumers.keeper_wake_stimulus_for_occurrence ~request
        ~occurrence_id:stimulus_id ~due_at:request.due_at ~arrived_at:201. with
    | Ok pair -> pair
    | Error detail -> fail detail in
  let wake = match Keeper_event_queue.scheduled_wake source with
    | None -> fail "expected keeper wake"
    | Some wake -> wake in
  let enqueue row =
    match Keeper_event_queue_persistence.enqueue_stimulus_if_absent_result
        ~base_path ~keeper_name row with
    | Ok Enqueued -> ()
    | Error message -> fail message
    | Ok Already_present -> fail "expected a new row in the fixture" in
  let accept () =
    Server_schedule_consumers.accept_keeper_wake_occurrence ~base_path ~keeper_name
      ~expected_owner:keeper_name ~stimulus_id ~now:202. ~wake {source with arrived_at = 202.} in
  f ~base_path ~keeper_name ~source ~wake ~enqueue ~accept

let test_invalid_replacement ?(now=202.) ?(seed=true) ~declared ~enqueued ~arrival () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  let earlier = {wake with occurrence_id="previous"} in
  let pending = {source with post_id=earlier.occurrence_id; payload=Schedule_due earlier} in
  let before =
    if seed then (
      enqueue pending;
      [pending_selection_exn ~base_path ~keeper_name])
    else []
  in
  let request = {wake with due_at=declared} in
  let replacement = {source with arrived_at=arrival; payload=Schedule_due {wake with due_at=enqueued}} in
  let result = Server_schedule_consumers.accept_keeper_wake_occurrence ~base_path ~keeper_name
      ~expected_owner:keeper_name ~stimulus_id:source.post_id ~now ~wake:request replacement in
  let rows = match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
    | Ok selections -> selections
    | Error msg -> fail msg in
  check bool "invalid request leaves pending occurrences unchanged" true (rows = before);
  check bool "invalid replacement received no acceptance" true (Result.is_error result)

let restore_schedule_row ~base_path ~keeper_name source =
  match Keeper_event_queue_persistence.For_testing.checkpoint_with_sync ~base_path ~keeper_name
      ~sync:Fs_compat.sync_file_and_parent_strict (`Add source) with
  | Ok () -> ()
  | Error reason -> fail reason

let test_blank_wake () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  enqueue source;
  let prior = pending_selection_exn ~base_path ~keeper_name in
  List.iter (fun occurrence_id ->
    let request = {wake with occurrence_id} in
    let next = {source with post_id=occurrence_id; payload=Schedule_due request} in
    let accepted = Server_schedule_consumers.accept_keeper_wake_occurrence
        ~base_path ~keeper_name ~expected_owner:keeper_name ~stimulus_id:occurrence_id
        ~now:205. ~wake:request next in
    check bool "blank occurrence cannot replace an earlier wake" true (Result.is_error accepted);
    check bool "the previous occurrence is untouched" true
      (prior = pending_selection_exn ~base_path ~keeper_name)) [""; "  "]

let test_changed_post () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  let module P = Keeper_event_queue_persistence in
  let require = function Ok value -> value | Error reason -> fail reason in
  enqueue source;
  check int "the original was withdrawn" 1
    (Keeper_registry_event_queue.cancel_scheduled_wakes_result ~base_path keeper_name
       ~applied_at:202. ~schedule_ids:[wake.schedule_id] ~reason:"withdraw" |> require);
  let altered = {source with post_id="different"} in
  restore_schedule_row ~base_path ~keeper_name altered;
  let selected = pending_selection_exn ~base_path ~keeper_name in
  let sibling = batch_wake ~schedule_id:"independent" ~occurrence_id:"sibling" in
  enqueue sibling;
  P.For_testing.reset_snapshot_cache_for_testing ();
  let view = P.delivery_view_result ~base_path ~keeper_name ~order:`Intake |> require in
  check bool "only the mismatched identity is in dispute" true
    (List.map fst view.held = [selected]
     && List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source)
          view.deliverable = [sibling]);
  check bool "a new post cannot spend the original payload" true
    (Result.is_error (P.terminalize_pending_turn_completed_result ~base_path ~keeper_name
      ~selection:selected ~applied_at:203. ()));
  check bool "the scheduler also withholds the mismatched identity" true
    (Result.is_error (Server_schedule_consumers.resolve_keeper_wake_occurrence
      ~base_path ~keeper_name ~stimulus_id:altered.post_id))

let test_schedule_admission_address () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept:_ ->
  let module P = Keeper_event_queue_persistence in
  let different = {source with post_id="different"} in
  let absent = {source with post_id=""; payload=Schedule_due {wake with occurrence_id=""}} in
  let routed = {source with payload=Schedule_due {wake with occurrence_id="";
    result_delivery=Some (radio_channel ())}} in
  List.iter (fun row ->
    check bool "ordinary insertion refuses a broken reference" true
      (Result.is_error (P.enqueue_stimulus_if_absent_result ~base_path ~keeper_name row));
    check bool "queue replacement checks a new reference" true
      (Result.is_error (P.update_result ~base_path ~keeper_name (fun queue ->
        Keeper_event_queue.enqueue queue row)));
    let transfer : P.accepted_transfer = {source=row; source_incarnation=1L; from_keeper="source";
      to_keeper=keeper_name; target_trace_id=Result.get_ok (Keeper_id.Trace_id.of_string "to");
      operator_operation_id="transfer"} in
    check bool "transfer preflight checks the receiving source" true
      (Result.is_error (P.check_fresh_transfer_result ~base_path ~keeper_name ~transfer
        ~history:(Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name))))
      [different; absent; routed];
  enqueue source;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check bool "a bare ACK cannot erase a schedule's history" true
    (Result.is_error (P.ack_pending_result ~base_path ~keeper_name ~selection ()));
  check bool "guarded bare ACK also needs a terminal receipt" true
    (Result.is_error (P.ack_pending_unless_result ~base_path ~keeper_name ~selection
       ~withhold:(fun () -> Ok None) ()));
  check bool "the selection can still be completed" true
    (pending_selection_exn ~base_path ~keeper_name = selection);
  check_turn_acked "completion through the schedule transition"
    (complete_turn ~base_path ~keeper_name ~applied_at:205.0 selection)

let test_conflicting_wake ~terminal change () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept ->
  let changed = change wake in
  let altered = {source with payload = Schedule_due changed} in
  if String.equal wake.occurrence_id changed.occurrence_id then enqueue altered
  else restore_schedule_row ~base_path ~keeper_name altered;
  if terminal then (
    let selection = pending_selection_exn ~base_path ~keeper_name in
    match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~selection ~applied_at:201.5 with
    | Ok (Turn_source_acked (Acked _)) -> ()
    | _ -> fail "expected terminal source");
  (match accept () with
   | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
   | _ -> fail "another scheduled payload cannot authorize acceptance");
  match Keeper_reaction_ledger.event_queue_reaction_evidence_result
          ~base_path ~keeper_name ~stimulus_id:source.post_id with
  | Ok (Evidence_complete evidence) -> check bool "no false stimulus repair" false evidence.stimulus_seen
  | _ -> fail "unreadable fixture ledger"

let new_destination (wake : Keeper_event_queue.scheduled_wake) =
  match Keeper_continuation_channel.dashboard ~thread_id:"changed-thread" with
  | Ok channel -> {wake with result_delivery = Some channel}
  | Error detail -> fail detail

let different_priority (source : Keeper_event_queue.stimulus) =
  { source with urgency = (match source.urgency with Immediate -> Low | Normal | Low -> Immediate) }

let test_duplicate_pending_priority () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept ->
  enqueue source;
  let other = different_priority source in
  check bool "new producers cannot create two priorities" true
    (Result.is_error (Keeper_event_queue_persistence.enqueue_stimulus_if_absent_result
       ~base_path ~keeper_name other));
  (* The resolver still has to handle snapshots from earlier producers. *)
  (match Keeper_event_queue_persistence.For_testing.checkpoint_with_sync
           ~sync:Fs_compat.sync_file_and_parent_strict ~base_path ~keeper_name (`Add other) with
   | Ok () -> ()
   | Error detail -> fail detail);
  let sibling = {source with post_id = "independent";
      payload = Schedule_due {wake with occurrence_id = "independent"}} in
  enqueue sibling;
  let view = match Keeper_event_queue_persistence.delivery_view_result
          ~base_path ~keeper_name ~order:`Intake with
    | Ok view -> view
    | Error message -> fail message in
  check int "both generations withheld" 2 (List.length view.held);
  let module P = Keeper_event_queue_persistence in
  let load () = match P.pending_selections_result ~base_path ~keeper_name with
    | Ok rows -> rows | Error detail -> fail detail in
  let before = load () and published = ref false in
  let chosen = List.find (fun (s : Keeper_event_queue_state.pending_selection) ->
    s.source = source) before in
  check bool "a queue replacement cannot erase a held neighbor" true
    (Result.is_error (P.update_result ~base_path ~keeper_name
      ~after_commit:(fun () -> published := true)
      (fun _ -> Keeper_event_queue.enqueue (Keeper_event_queue.enqueue
        Keeper_event_queue.empty source) sibling)));
  check bool "changing the priority cannot erase a held neighbor" true
    (Result.is_error (P.reprioritize_pending_result ~base_path ~keeper_name
      ~after_commit:(fun _ -> published := true) ~selection:chosen ~urgency:other.urgency ()));
  P.For_testing.reset_snapshot_cache_for_testing ();
  check bool "no priority change was published" false !published;
  check bool "both priorities and the sibling survive" true (before = load ());
  check bool "only the independent schedule remains actionable" true
    (List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source)
        view.deliverable = [sibling]);
  let resolve stimulus_id = Server_schedule_consumers.resolve_keeper_wake_occurrence
      ~base_path ~keeper_name ~stimulus_id in
  check bool "duplicate priorities are not one entry" true (Result.is_error (resolve source.post_id));
  (match resolve sibling.post_id with
   | Ok (Pending_at {source; _}) -> check bool "unrelated post is still usable" true (source = sibling)
   | _ -> fail "duplicate priorities blocked unrelated work");
  match accept () with
  | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
  | _ -> fail "two pending entries for one occurrence cannot authorize acceptance"

let test_retry_compatible ~old () =
  with_retry_source @@ fun ~base_path ~keeper_name ~source ~wake ~enqueue ~accept ->
  let stored =
    if old then {source with payload = Schedule_due {wake with occurrence_id = ""}}
    else different_priority source in
  enqueue stored;
  enqueue {post_id = "unrelated"; urgency = Low; arrived_at = infinity; payload = Bootstrap};
  (match accept () with
   | Ok (Already_pending name) -> check string "owner unchanged" keeper_name name
   | _ -> fail "retry lost an existing compatible pending wake");
  match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
  | Ok [first; second] ->
    check bool "preserve exact original source" true (first.source = stored);
    check bool "unrelated arrival untouched" true (Float.is_infinite second.source.arrived_at)
  | _ -> fail "retry rewrote the pending entries"

let test_retry_dashboard_source () =
  with_workspace @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  ignore (tick_ok config ~now:201. |> single_occurrence_id);
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let urgency = (different_priority selection.source).urgency in
  (match Keeper_registry_event_queue.reprioritize_pending_result ~base_path keeper_name
           ~selection ~urgency with
   | Ok _ -> ()
   | Error detail -> fail detail);
  let status () =
    let page = Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config in
    let row = dashboard_schedule_row_exn page ~schedule_id:request.schedule_id in
    Yojson.Safe.Util.(row |> member "keeper_queue_evidence" |> member "projection_status" |> to_string) in
  check string "dashboard accepts a changed priority" "matched_pending" (status ());
  let updated = pending_selection_exn ~base_path ~keeper_name in
  let wake = Option.get (Keeper_event_queue.scheduled_wake updated.source) in
  (* Exercise pre-upgrade and damaged queue snapshots independently of
     the admission rules that now prevent replacing a scheduled source. *)
  let overwrite payload =
    let module P = Keeper_event_queue_persistence in
    let path =
      match files_named base_path P.snapshot_filename with
      | [ path ] -> path
      | _ -> fail "expected one queue snapshot"
    in
    let state = match P.load_state_result ~base_path ~keeper_name with
      | Ok state -> state
      | Error detail -> fail detail in
    let queue = Keeper_event_queue.enqueue Keeper_event_queue.empty
        {updated.source with payload = Schedule_due payload} in
    write_file path (Keeper_event_queue_snapshot_codec.encode_state
                       (Keeper_event_queue_state.with_pending queue state));
    P.For_testing.reset_snapshot_cache_for_testing ()
  in
  overwrite {wake with occurrence_id = ""};
  check string "dashboard recognizes pre-upgrade occurrence" "matched_pending" (status ());
  overwrite (new_destination wake);
  check string "dashboard rejects a changed recipient" "evidence_invalid" (status ())

let test_keeper_wake_durable_state_failure_retries_same_occurrence () =
  with_workspace
  @@ fun config ->
  let keeper_owner_path =
    Filename.concat
      (Common.keepers_runtime_dir_of_base
         ~base_path:config.Workspace_utils.base_path)
      "schedule-keeper"
  in
  mkdir_p keeper_owner_path;
  let queue_path = Filename.concat keeper_owner_path "event-queue-v19.json" in
  mkdir_p queue_path;
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  let occurrence_id = single_occurrence_id result in
  (match List.hd result.dispatches with
   | { status = Schedule_runner.Dispatch_failed; error = Some message; _ } ->
     check bool "storage failure is explicit" true
       (String_util.contains_substring
          message
          "scheduled keeper wake durable state read failed")
   | _ -> fail "durable state read failure must not report dispatch success");
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing"
   | Some stored ->
     check string "schedule remains retryable" "due"
       (Schedule_domain.schedule_status_to_string stored.status));
  Unix.rmdir queue_path;
  check int "failed commit leaves no queued wake after storage repair" 0
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot
          ~base_path:config.Workspace_utils.base_path
          "schedule-keeper"));
  let retried = tick_ok config ~now:202.0 in
  check int "signal log is not duplicated" 0 (List.length retried.emitted);
  (match List.hd retried.dispatches with
   | { status = Schedule_runner.Dispatch_succeeded; _ } -> ()
   | _ -> fail "next sequential tick did not retry the durable enqueue");
  let queued =
    Keeper_registry_event_queue.snapshot
      ~base_path:config.Workspace_utils.base_path
      "schedule-keeper"
    |> Keeper_event_queue.to_list
  in
  check (list string) "retry preserves occurrence id" [ occurrence_id ]
    (List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id) queued)
;;

(* #38527: projected dispositions no longer remember a consumed occurrence,
   so a retried dispatch must not run it twice. The enqueue committed, the
   keeper consumed and ACKed the occurrence, the ACK projection dropped its
   receipt, and a later receipt displaced it from last_transition -- the
   index answers Absent, and the reaction ledger the ACK projection wrote
   must answer "already delivered" so the retry accepts without enqueueing. *)
let test_consumed_occurrence_retry_does_not_enqueue_again () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "keepers")
      keeper_name
  in
  mkdir_p keeper_dir;
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_dir);
  write_empty_file ledger_dir;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let failed = tick_ok config ~now:201.0 in
  let occurrence_id = single_occurrence_id failed in
  check string "ledger damage makes the first dispatch retryable" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd failed.dispatches).status);
  Sys.remove ledger_dir;
  mkdir_p ledger_dir;
  let ack_of_selection selection label =
    complete_turn ~base_path ~keeper_name ~applied_at:201.5 selection
    |> check_turn_acked label
  in
  ack_of_selection (pending_selection_exn ~base_path ~keeper_name) "consumed-ack";
  let displacing : Keeper_event_queue.stimulus =
    { post_id = "displacing-source"
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = 202.0
    ; payload = Keeper_event_queue.Bootstrap
    }
  in
  Keeper_event_queue_persistence.persist
    ~base_path
    ~keeper_name
    (Keeper_event_queue.enqueue Keeper_event_queue.empty displacing);
  ack_of_selection
    (pending_selection_exn ~base_path ~keeper_name)
    "displacing-ack";
  let receipt_path =
    Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
      ~base_path ~keeper_name ~occurrence_id
  in
  (match
     Keeper_reaction_ledger.schedule_occurrence_receipt_result
       ~base_path ~keeper_name ~occurrence_id
   with
   | Ok (Some receipt) ->
     check string "the retired receipt names the consumed occurrence"
       occurrence_id receipt.post_id
   | Ok None -> fail "the retired occurrence has no exact-id receipt"
   | Error detail -> fail detail);
  let retried = tick_ok config ~now:203.0 in
  (match List.hd retried.dispatches with
   | { status = Schedule_runner.Dispatch_succeeded; _ } -> ()
   | dispatch ->
     failf "the retry after consumption must accept, got %s"
       (Schedule_runner.dispatch_status_to_string dispatch.status));
  check int "a consumed occurrence is not enqueued again" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match
     Keeper_reaction_ledger.event_queue_delivery_seen_for_source_result
       ~base_path
       ~keeper_name
       ~post_id:occurrence_id
       ~stimulus_kind:Keeper_reaction_ledger.Schedule_due
   with
   | Ok true -> ()
   | Ok false -> fail "the ledger must answer delivered for the consumed occurrence"
   | Error error ->
     fail
       (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
          error));
  (* A new occurrence must not rescan the ledger. The exact-id receipt still
     answers after the ledger path becomes unreadable; a damaged receipt then
     fails closed rather than reporting an unconsumed occurrence. *)
  Sys.rename ledger_dir (ledger_dir ^ "-held");
  write_empty_file ledger_dir;
  (match
     Server_schedule_consumers.resolve_keeper_wake_occurrence
       ~base_path ~keeper_name ~stimulus_id:occurrence_id
   with
   | Ok (Server_schedule_consumers.Terminal_completed_at _) -> ()
   | Ok _ -> fail "the exact-id receipt did not preserve the completed turn"
   | Error detail -> fail detail);
  write_file receipt_path "{";
  (match
     Server_schedule_consumers.resolve_keeper_wake_occurrence
       ~base_path ~keeper_name ~stimulus_id:occurrence_id
   with
   | Error _ -> ()
   | Ok _ -> fail "a malformed exact-id receipt must not become absence");
  ignore request
;;

let test_cancelled_occurrence_recovery_does_not_enqueue_again () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let entry = register_keeper config keeper_name in
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
      let request = create_keeper_wake_schedule config in
      let signal =
        match Schedule_runner.tick ~pending_settlements:[] config ~now:201.0
          ~retention_days:Schedule_store.terminal_schedule_retention_days with
        | Ok { emitted = [ signal ]; _ } -> signal
        | Ok _ -> fail "expected one durable schedule signal"
        | Error err -> fail (Schedule_runner.tick_failure_to_string err)
      in
      let running =
        match
          Schedule_store.start_due_candidate
            config
            ~now:201.5
            ~candidate:request
        with
        | Ok started -> started.request
        | Error err -> fail (Schedule_store.store_error_to_string err)
      in
      Keeper_wake_flag.set entry.fiber_wakeup false;
      (match
         Server_schedule_consumers.consumer.dispatch
           config
           ~now:202.0
           signal
           running
           ~commit_acceptance:(fun _detail ->
             Error
               (Schedule_runner.Retryable_dispatch_failure
                  "simulate crash before schedule acceptance"))
       with
       | Ok _ -> ()
       | Error (Schedule_runner.Retryable_dispatch_failure _) -> ()
       | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
       | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
         fail ("initial schedule occurrence dispatch was terminal: " ^ detail));
      check bool "initial cancelled dispatch wakes lane" true
        (Keeper_wake_flag.get entry.fiber_wakeup);
      let pending_state =
        Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
        |> function
        | Ok state -> state
        | Error detail -> fail detail
      in
      let selection =
        select_ready
          ~now:(Unix.gettimeofday ())
          ~ready:(fun _ -> true)
          pending_state
        |> function
        | Some selection -> selection
        | None -> fail "schedule cancellation source was not selectable"
      in
      let cancellation : Keeper_event_queue_state.accepted_cancellation =
        { source = selection.source
        ; source_incarnation = selection.admitted_revision
        ; operator_operation_id = "cancel-schedule-occurrence"
        ; reason = "operator cancelled retained schedule work"
        }
      in
      (match
         Keeper_registry_event_queue.cancel_pending_accepted_result
           ~base_path
           keeper_name
          ~applied_at:203.0
          ~cancellation
       with
       | Ok (Keeper_registry_event_queue.Transition_applied _) -> ()
       | Ok (Keeper_registry_event_queue.Transition_already_applied _) ->
         fail "first schedule cancellation was already recorded"
       | Ok (Keeper_registry_event_queue.Transition_committed_followup_failed _) ->
         fail "schedule cancellation follow-up failed"
       | Error detail -> fail detail);
      let transition_wal_path =
        Filename.concat
          (Filename.concat
             (Common.keepers_runtime_dir_of_base ~base_path)
             keeper_name)
          Keeper_event_queue_schema.transition_wal_filename
      in
      check bool "cancellation WAL survives until projection" true
        (Sys.file_exists transition_wal_path
         && String.trim (read_file transition_wal_path) <> "");
      (* #26074: projection is driven only by the janitor, so ordinary queue
         traffic races it. An enqueue between the transition and the projection
         bumps the snapshot revision; if the transition WAL is still on disk at
         that point, every later load replays a row whose [source_incarnation] no
         longer matches and the owner latches into "reset required" with no
         runtime exit - the projector itself cannot recover because it begins
         with [load_state_unlocked]. Drive that exact interleaving here. *)
      let interleaved_stimulus : Keeper_event_queue.stimulus =
        { post_id = "interleaved-enqueue-during-transition"
        ; urgency = cancellation.source.urgency
        ; payload = Bootstrap
        ; arrived_at = 203.5
        }
      in
      Keeper_registry_event_queue.enqueue ~base_path keeper_name interleaved_stimulus;
      (match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
       | Ok state ->
         check bool "the interleaved stimulus committed before projection" true
           (List.exists (fun (s : Keeper_event_queue_state.pending_selection) ->
             s.source = interleaved_stimulus) (Keeper_event_queue_state.pending_selections state))
       | Error detail ->
         failf "enqueue after transition made the event queue unloadable: %s" detail);
      (* Withdraw the interleaved stimulus so the assertions below still measure
         what the cancelled retry produced rather than what this probe added. *)
      (match
         ack_queued_post_id ~base_path ~keeper_name
           ~post_id:interleaved_stimulus.post_id
       with
       | Ok () -> ()
       | Error message -> fail ("interleaved stimulus drop failed: " ^ message));
      (match
         Keeper_event_queue_recovery.project_owner_result ~base_path ~keeper_name
       with
       | Ok
           ( Keeper_event_queue_recovery.No_pending_transition
           | Keeper_event_queue_recovery.Transition_converged ) ->
         ()
       | Ok Keeper_event_queue_recovery.Claim_busy ->
         fail "scheduled cancellation projection was deferred by a busy owner claim"
       | Error error ->
         fail (Keeper_event_queue_recovery.projection_error_to_string error));
      check string "projected cancellation retires WAL" ""
        (read_file transition_wal_path);
      (match Schedule_store.recover_running_on_startup config ~now:204.0 with
       | Ok (_, 1) -> ()
       | Ok (_, recovered) -> failf "expected one recovered schedule, got %d" recovered
       | Error err -> fail (Schedule_store.store_error_to_string err));
      Keeper_wake_flag.set entry.fiber_wakeup false;
      let retried = tick_ok config ~now:205.0 in
      (match List.hd retried.dispatches with
       | { status = Schedule_runner.Dispatch_succeeded
         ; detail = Some detail
         ; _
         } ->
         check string "retry observes terminal cancellation" "already_cancelled"
           Yojson.Safe.Util.(detail |> member "occurrence_status" |> to_string);
         check string "terminal cancellation needs no activation" "not_required"
           Yojson.Safe.Util.(detail |> member "activation_status" |> to_string)
       | _ -> fail "cancelled retry terminal receipt missing");
      check int "cancelled retry enqueues no second occurrence" 0
        (Keeper_registry_event_queue.snapshot ~base_path keeper_name
         |> Keeper_event_queue.length);
      (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
       | Some stored ->
         check string "cancelled wake was already delivered" "succeeded"
           (Schedule_domain.schedule_status_to_string stored.status)
       | None -> fail "cancelled schedule missing");
      (match
         find_wake
           (Schedule_store.read_state config)
           ~schedule_instance_id:request.schedule_instance_id
           ~schedule_id:request.schedule_id
           ~due_at:request.due_at
           ~payload_digest:(Schedule_domain.payload_digest request.payload)
       with
       | Some wake ->
         check string "cancelled occurrence wake receipt succeeded" "succeeded"
           (Schedule_domain.wake_status_to_string wake.status)
       | None -> fail "cancelled occurrence wake missing");
      let stimulus_id =
        Schedule_occurrence_id.to_string signal.occurrence_id
      in
      match
        Keeper_reaction_ledger.event_queue_reaction_evidence_result
          ~base_path
          ~keeper_name
          ~stimulus_id
      with
      | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
        check bool "reaction ledger preserves terminal cancellation" true
          evidence.event_queue_cancelled_seen
      | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
        fail "cancelled occurrence evidence was quarantined"
      | Error error ->
        fail
          (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
             error))
;;

let test_terminal_retry_repairs_missing_stimulus_ledger () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "keepers")
      keeper_name
  in
  mkdir_p keeper_dir;
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_dir);
  write_empty_file ledger_dir;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  ignore (create_keeper_wake_schedule config : Schedule_domain.schedule_request);
  let first = tick_ok config ~now:201.0 in
  let stimulus_id = single_occurrence_id first in
  check string "first dispatch is retryable failure" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd first.dispatches).status);
  rm_rf ledger_dir;
  mkdir_p ledger_dir;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  let original_stimulus = selection.source in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:201.5
       ~selection
   with
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          ( Keeper_registry_event_queue.Acked _
          | Keeper_registry_event_queue.Already_acked _ )) -> ()
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed
             { detail; _ })) ->
     fail detail
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
     fail "turn terminal unexpectedly found its selection withdrawn"
   | Error detail -> fail detail);
  let later_stimulus =
    match original_stimulus.payload with
    | Keeper_event_queue.Schedule_due wake ->
      { original_stimulus with
        post_id = "later-projected-schedule-occurrence"
      ; arrived_at = 201.75
      ; payload =
          Keeper_event_queue.Schedule_due
            { wake with occurrence_id = "later-projected-schedule-occurrence" }
      }
    | _ -> fail "expected the original schedule stimulus"
  in
  Keeper_registry_event_queue.enqueue ~base_path keeper_name later_stimulus;
  let later_selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:201.8
       ~selection:later_selection
   with
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          ( Keeper_registry_event_queue.Acked _
          | Keeper_registry_event_queue.Already_acked _ )) -> ()
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed
             { detail; _ })) ->
     fail detail
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
     fail "turn terminal unexpectedly found its selection withdrawn"
   | Error detail -> fail detail);
  (* The older terminal left the queue list, but its exact-id compact witness
     still answers without scanning every row of the reaction ledger. *)
  (match
     Keeper_reaction_ledger.schedule_occurrence_receipt_result
       ~base_path ~keeper_name ~occurrence_id:stimulus_id
   with
   | Ok (Some { kind = Keeper_event_queue_state.Projected_turn_completed; _ }) -> ()
   | Ok (Some _) | Ok None -> fail "older terminal did not leave an exact-id witness"
   | Error detail -> fail detail);
  let conflicting_wake, conflicting_stimulus =
    match original_stimulus.payload with
    | Keeper_event_queue.Schedule_due wake ->
      let changed = { wake with message = "changed message for the same occurrence" } in
      ( changed
      , { original_stimulus with
          arrived_at = 201.9
        ; payload = Keeper_event_queue.Schedule_due changed
        } )
    | _ -> fail "expected the original schedule stimulus"
  in
  (match
     Server_schedule_consumers.accept_keeper_wake_occurrence
       ~base_path
       ~keeper_name
       ~expected_owner:keeper_name
       ~stimulus_id
       ~now:201.9
       ~wake:conflicting_wake
       conflicting_stimulus
   with
   | Error (Schedule_runner.Retryable_dispatch_failure detail) ->
     check bool "changed compact source is rejected explicitly" true
       (String_util.contains_substring detail "compact source conflicts")
   | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
   | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
     fail ("changed compact source became terminal: " ^ detail)
   | Ok _ -> fail "changed compact source reused the durable occurrence");
  (* Terminal reconciliation does not consult the Keeper store: the retry
     repairs evidence and commits acceptance with the owner's metadata
     gone. *)
  (match Keeper_meta_store.remove_snapshot config ~name:keeper_name with
   | Ok () -> ()
   | Error detail -> fail ("keeper meta removal failed: " ^ detail));
  let retried = tick_ok config ~now:202.0 in
  (match List.hd retried.dispatches with
   | { status = Schedule_runner.Dispatch_succeeded
     ; detail = Some detail
     ; _
     } ->
     check string "retry observes terminal completion" "already_acked"
       Yojson.Safe.Util.(detail |> member "occurrence_status" |> to_string);
     check string "terminal retry needs no activation" "not_required"
       Yojson.Safe.Util.(detail |> member "activation_status" |> to_string)
   | dispatch ->
     failf "terminal retry did not preserve the completed disposition: %s / %s"
       (Schedule_runner.dispatch_status_to_string dispatch.status)
       (match dispatch.error with Some e -> e | None -> "-"));
  check int "terminal retry enqueues no second occurrence" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  let durable_state =
    match Keeper_registry_event_queue.durable_state_result ~base_path keeper_name with
    | Ok state -> state
    | Error detail -> fail detail
  in
  check int "terminal retry retires the reaction outbox" 0
    (Keeper_event_queue_state.transition_outbox durable_state |> List.length);
  let repaired_arrived_at =
    jsonl_rows_under ledger_dir
    |> List.find_map (fun row ->
      let open Yojson.Safe.Util in
      if String.equal (row |> member "record_kind" |> to_string_option |> Option.value ~default:"") "stimulus"
         && String.equal
              (row |> member "stimulus_id" |> to_string_option |> Option.value ~default:"")
              stimulus_id
      then row |> member "stimulus" |> member "arrived_at_unix" |> to_float_option
      else None)
  in
  check (option (float 0.001)) "ledger repair preserves durable source arrival"
    (Some original_stimulus.arrived_at)
    repaired_arrived_at;
  match
    Keeper_reaction_ledger.event_queue_reaction_evidence_result
      ~base_path
      ~keeper_name
      ~stimulus_id
  with
  | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
    check bool "terminal retry repairs missing stimulus" true evidence.stimulus_seen;
    check bool "terminal reaction remains recorded" true evidence.event_queue_ack_seen;
    check int "one stimulus and one terminal reaction remain" 2
      evidence.matched_record_count
  | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
    fail "terminal retry evidence was quarantined"
  | Error error ->
    fail
      (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string error)
;;

let test_terminal_retry_requires_acceptance_commit () =
  with_workspace
  @@ fun config ->
  let keeper_name = "terminal-acceptance-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let ledger_path = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_path);
  write_empty_file ledger_path;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"terminal-acceptance-commit"
      ~keeper_name
  in
  let first = tick_ok config ~now:201.0 in
  let signal =
    match first.emitted with
    | [ signal ] -> signal
    | signals -> failf "expected one terminal retry signal, got %d" (List.length signals)
  in
  Sys.remove ledger_path;
  mkdir_p ledger_path;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_registry_event_queue.terminalize_pending_turn_completed_result
       ~base_path
       keeper_name
       ~applied_at:201.5
       ~selection
   with
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          ( Keeper_registry_event_queue.Acked _
          | Keeper_registry_event_queue.Already_acked _ )) -> ()
   | Ok
       (Keeper_registry_event_queue.Turn_source_acked
          (Keeper_registry_event_queue.Ack_committed_followup_failed
             { detail; _ })) ->
     fail detail
   | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
     fail "turn terminal unexpectedly found its selection withdrawn"
   | Error detail -> fail detail);
  (match Keeper_meta_store.remove_snapshot config ~name:keeper_name with
   | Ok () -> ()
   | Error detail -> fail ("keeper meta removal failed: " ^ detail));
  let running =
    match
      Schedule_store.start_due_candidate
        config
        ~now:202.0
        ~candidate:request
    with
    | Ok started -> started.request
    | Error error -> fail (Schedule_store.store_error_to_string error)
  in
  let commit_calls = Atomic.make 0 in
  (match
     Server_schedule_consumers.consumer.dispatch
       config
       ~now:202.0
       signal
       running
       ~commit_acceptance:(fun _detail ->
         Atomic.incr commit_calls;
         Error
           (Schedule_runner.Retryable_dispatch_failure
              "terminal acceptance commit probe"))
   with
   | Error (Schedule_runner.Retryable_dispatch_failure detail) ->
     check string "terminal result waits for acceptance commit"
       "terminal acceptance commit probe"
       detail
   | Error (Schedule_runner.Occurrence_dispatch_rejection detail)
   | Error (Schedule_runner.Terminal_dispatch_rejection detail) ->
     fail ("terminal retry became a payload rejection: " ^ detail)
   | Ok _ -> fail "terminal retry returned before acceptance commit");
  check int "terminal retry invokes one acceptance commit" 1
    (Atomic.get commit_calls)
;;

let test_retry_before_terminal_reconciliation_retains_wake () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p ledger_dir;
  Unix.chmod ledger_dir 0o500;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  ignore (create_keeper_wake_schedule config);
  let first = tick_ok config ~now:201.0 in
  Unix.chmod ledger_dir 0o755;
  check string "first dispatch is retryable failure" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd first.dispatches).status);
  rm_rf ledger_dir;
  let retried = tick_ok config ~now:202.0 in
  check string "retry dispatch succeeds" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd retried.dispatches).status);
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "schedule selection was reconciled as a spent grant replay"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "retry wake remains pending" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

(* How many runner ticks the unstarted-owner test watches. The defect it pins
   repeated on every tick, so any count above one tells a single acceptance
   from a loop. *)
let unstarted_owner_observed_ticks = 8

let activation_of_wake_detail (wake : Schedule_domain.wake_record) =
  match wake.detail with
  | Some detail ->
    let open Yojson.Safe.Util in
    ( detail |> member "activation_status" |> to_string
    , detail |> member "activation_reason" |> to_string )
  | None -> fail "accepted wake has no receipt"
;;

(* A Keeper that is registered but whose fiber is not running takes a due
   occurrence the way a paused one does: the stimulus is committed to its
   durable queue, the schedule accepts it once, and later runner ticks find
   nothing left to dispatch. *)
let test_unstarted_owner_accepts_the_occurrence_once () =
  with_workspace
  @@ fun config ->
  let keeper_name = "offline-schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  register_offline_keeper ~proactive_enabled:true config keeper_name;
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
       let request =
         create_named_keeper_wake_schedule
           config
           ~schedule_id:"unstarted-owner-wake"
           ~keeper_name
       in
       let first_tick_at = request.due_at +. 1.0 in
       let results =
         List.init unstarted_owner_observed_ticks (fun index ->
           tick_ok
             config
             ~now:
               (first_tick_at
                +. (Float.of_int index *. Env_config_runtime_services.ScheduleRunner.interval_sec_live ())))
       in
       let dispatches =
         List.concat_map
           (fun (result : Schedule_runner.tick_result) -> result.dispatches)
           results
       in
       (match dispatches with
        | [ dispatch ] ->
          check string "the one dispatch is accepted" "succeeded"
            (Schedule_runner.dispatch_status_to_string dispatch.status)
        | dispatches ->
          failf "expected one dispatch across %d ticks, got %d"
            unstarted_owner_observed_ticks
            (List.length dispatches));
       (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
        | Some stored ->
          check string "the schedule is done, not due again" "succeeded"
            (Schedule_domain.schedule_status_to_string stored.status)
        | None -> fail "schedule missing");
       (match
          Schedule_store.wakes_for_schedule_instance
            (Schedule_store.read_state config)
            ~schedule_instance_id:request.schedule_instance_id
            ~schedule_id:request.schedule_id
        with
        | [ wake ] ->
          check (pair string string) "the receipt says the owner was not running"
            ("deferred", "not_running")
            (activation_of_wake_detail wake)
        | wakes -> failf "expected one wake record, got %d" (List.length wakes));
       check int "the stimulus waits in the owner's durable queue" 1
         (Keeper_event_queue.length
            (Keeper_registry_event_queue.snapshot ~base_path keeper_name)))
;;

let test_retired_duplicate_at_the_schedule_boundary ~routed () =
  with_workspace @@ fun config ->
  let module Queue = Keeper_registry_event_queue in
  let module P = Keeper_event_queue_persistence in
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let require = function Ok x -> x | Error detail -> fail detail in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let recurrence = Schedule_domain.Interval {interval_sec=60} in
  let request =
    if routed then
      let channel = Keeper_continuation_channel.slack ~sender_team_id:None
          ~team_id:(Some "team-1") ~channel_id:"channel-1" ~thread_ts:None
          ~user_id:"user-1" |> require in
      create_routed_keeper_wake_schedule ~recurrence config channel
    else create_named_keeper_wake_schedule ~recurrence config
        ~schedule_id:"self-clock-duplicate" ~keeper_name
  in
  let accepted result =
    let id = single_occurrence_id result in
    check bool "the firing was dispatched" true
      ((List.hd result.dispatches).status = Schedule_runner.Dispatch_succeeded);
    id
  in
  let first = tick_ok config ~now:201.0 |> accepted in
  let original = pending_selection_exn ~base_path ~keeper_name in
  check int "withdraw only the first firing" 1
    (Queue.cancel_scheduled_wakes_result ~base_path keeper_name ~applied_at:202.
       ~schedule_ids:[request.schedule_id] ~reason:"withdrawn" |> require);
  P.For_testing.checkpoint_with_sync ~base_path ~keeper_name
    ~sync:Fs_compat.sync_file_and_parent_strict (`Add original.source) |> require;
  let receipt = Keeper_reaction_ledger.For_testing.schedule_occurrence_receipt_path
      ~base_path ~keeper_name ~occurrence_id:first in
  mkdir_p (Filename.dirname receipt);
  write_file receipt "{";
  let view () = P.delivery_view_result ~base_path ~keeper_name ~order:`Queue |> require in
  check int "an unreadable archive keeps the duplicate in dispute"
    1 (List.length (P.outstanding (view ())));
  check bool "no withdrawal on incomplete evidence" true
    (Result.is_error (Queue.cancel_scheduled_wakes_result ~base_path keeper_name
      ~applied_at:203. ~schedule_ids:[request.schedule_id] ~reason:"withdrawn"));
  if not routed then (
    let held = tick_ok config ~now:261.0 in
    check int "an uncertain wake still holds the next interval" 1 (List.length held.held);
    check int "no dispatch on uncertain wake" 0 (List.length held.dispatches));
  Sys.remove receipt;
  check int "recorded retirement releases only that firing"
    0 (List.length (P.outstanding (view ())));
  let second = tick_ok config ~now:261.0 |> accepted in
  let third = tick_ok config ~now:321.0 in
  let active =
    if routed then accepted third
    else (
      check int "the live second wake still holds the third" 1 (List.length third.held);
      check int "no extra dispatch" 0 (List.length third.dispatches);
      second)
  in
  let ids () =
    P.pending_selections_result ~base_path ~keeper_name |> require
    |> List.map (fun (s : Keeper_event_queue_state.pending_selection) -> s.source.post_id)
  in
  check (list string) "retired evidence remains beside the live firing" [first;active] (ids ());
  (match Server_schedule_consumers.cancel_keeper_schedules config ~keeper_name with
   | Ok () -> ()
   | Error error -> fail (Schedule_store.store_error_to_string error));
  check (list string) "closing the schedule preserves the duplicate for repair" [first] (ids ());
  let final_view = P.delivery_view_result ~base_path ~keeper_name ~order:`Intake |> require in
  check bool "the closed schedule can no longer dispatch" true (final_view.deliverable = [])
;;

(* An interval wake to an owner whose fiber is not running is accepted on its
   first firing. The next firing is held until the owner consumes the first,
   as for any other owner. *)
let test_interval_wake_to_unstarted_owner_holds_the_next_occurrence () =
  with_workspace
  @@ fun config ->
  let keeper_name = "offline-interval-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let interval_sec = 60 in
  register_offline_keeper ~proactive_enabled:true config keeper_name;
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
       let request = create_named_keeper_wake_schedule
           ~recurrence:(Schedule_domain.Interval { interval_sec })
           config ~schedule_id:"interval-unstarted-owner" ~keeper_name in
       let first_tick_at = request.due_at +. 1.0 in
       let first = tick_ok config ~now:first_tick_at in
       let occurrence_id = single_occurrence_id first in
       check bool "the first firing is accepted while the owner is down" true
         ((List.hd first.dispatches).status = Schedule_runner.Dispatch_succeeded);
       let pending_ids () =
         Keeper_registry_event_queue.snapshot ~base_path keeper_name
         |> Keeper_event_queue.to_list
         |> List.map (fun (stimulus : Keeper_event_queue.stimulus) -> stimulus.post_id)
       in
       check (list string) "the occurrence waits in the durable queue"
         [ occurrence_id ] (pending_ids ());
       (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
        | Some stored ->
          check bool "acceptance advances the recurring schedule" true
            (stored.status = Schedule_domain.Scheduled);
          check (float 0.001) "next occurrence keeps its due"
            (request.due_at +. Float.of_int interval_sec) stored.due_at
        | None -> fail "schedule disappeared after acceptance");
       let before_next_due =
         tick_ok config ~now:(first_tick_at +. (Float.of_int interval_sec /. 2.0))
       in
       check int "a tick before the next due dispatches nothing" 0
         (List.length before_next_due.dispatches);
       let next =
         tick_ok config ~now:(request.due_at +. Float.of_int interval_sec +. 1.0)
       in
       check int "the next occurrence waits for the pending one" 1
         (List.length next.held);
       check int "a waiting occurrence is not dispatched" 0
         (List.length next.dispatches);
       check (list string) "the queue keeps the first occurrence only"
         [ occurrence_id ] (pending_ids ()))
;;

let test_wake_received_during_a_turn_survives_its_finish () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let entry = register_keeper ~proactive_enabled:true config keeper_name in
  Fun.protect
    ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
       let observation_token = Keeper_turn_observation_token.fresh () in
       Keeper_registry.mark_turn_started ~turn_id:1 ~observation_token ~base_path
         ~wake:Keeper_registry.Chat_request keeper_name;
       Keeper_wake_flag.set entry.fiber_wakeup false;
       let request = create_keeper_wake_schedule
           ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
       let delivered = tick_ok config ~now:(request.due_at +. 1.0) in
       let occurrence_id = single_occurrence_id delivered in
       check bool "schedule signals the owner during its active turn" true
         (Keeper_wake_flag.get entry.fiber_wakeup);
       Keeper_registry.mark_turn_finished ~observation_token ~base_path keeper_name;
       check bool "finishing the active turn preserves the pending wake" true
         (Keeper_wake_flag.get entry.fiber_wakeup);
       let pending_ids =
         Keeper_registry_event_queue.snapshot ~base_path keeper_name
         |> Keeper_event_queue.to_list
         |> List.map (fun (source : Keeper_event_queue.stimulus) -> source.post_id)
       in
       check (list string) "the original occurrence is still pending once"
         [ occurrence_id ] pending_ids)
;;

let test_interval_retry ~nested () =
  with_workspace @@ fun config ->
  let base_path = config.Workspace_utils.base_path and keeper_name = "schedule-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
  let dispatch _ ~now (signal : Schedule_runner.wake_signal)
        (request : Schedule_domain.schedule_request) ~commit_acceptance:_ =
    let occurrence_id = Schedule_occurrence_id.to_string signal.occurrence_id in
    let source = match Server_schedule_consumers.keeper_wake_stimulus_for_occurrence
          ~request ~occurrence_id ~due_at:request.due_at ~arrived_at:now with
      | Ok (_, source) -> source
      | Error detail -> fail detail in
    let wake = Option.get (Keeper_event_queue.scheduled_wake source) in
    let stored = {source with payload = Schedule_due {wake with occurrence_id = nested}} in
    restore_schedule_row ~base_path ~keeper_name stored;
    Error (Schedule_runner.Retryable_dispatch_failure "before acceptance") in
  let consumer = { Server_schedule_consumers.consumer with Schedule_runner.dispatch } in
  let first = tick_ok ~consumer config ~now:201. in
  let id = single_occurrence_id first in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  check string "the enclosing post identifies this occurrence" id selection.source.post_id;
  let retry = tick_ok config ~now:202. in
  check int "the current occurrence is never held as a predecessor" 0 (List.length retry.held);
  check int "no second signal" 0 (List.length retry.emitted);
  check bool "selection survived the retry" true
    (selection = pending_selection_exn ~base_path ~keeper_name);
  let result = match retry.dispatches with [result] -> result | _ -> fail "expected one retry" in
  check string "the same occurrence was retried" id (Schedule_occurrence_id.to_string result.occurrence_id);
  if String.equal nested "" then (
    check bool "legacy delivery accepted" true (result.status = Schedule_runner.Dispatch_succeeded);
    let advanced = Option.get (Schedule_store.get_schedule config ~schedule_id:request.schedule_id) in
    check (float 0.001) "next due" 260. advanced.due_at;
    let next = tick_ok config ~now:261. in
    check int "the following occurrence still waits" 1 (List.length next.held);
    check int "nothing fired past the old source" 0 (List.length next.emitted))
  else
    check bool "a contradictory id must reach the retryable failure path" true
      (result.status = Schedule_runner.Dispatch_failed)

let test_interval_wake_retries_acceptance_commit ~complete_before_retry () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
  let consumer = Server_schedule_consumers.consumer in
  let first_consumer = { consumer with Schedule_runner.dispatch =
      (fun config ~now signal request ~commit_acceptance:_ ->
         consumer.dispatch config ~now signal request
           ~commit_acceptance:(fun _ ->
             Error (Schedule_runner.Retryable_dispatch_failure "acceptance commit fixture"))) } in
  let first = match Schedule_runner.tick ~pending_settlements:[] ~consumer:first_consumer config ~now:201.0
      ~retention_days:Schedule_store.terminal_schedule_retention_days with
    | Ok result -> result | Error error -> fail (Schedule_runner.tick_failure_to_string error) in
  let occurrence_id = single_occurrence_id first in
  check bool "acceptance failure is retryable" true
    ((List.hd first.dispatches).status = Schedule_runner.Dispatch_failed);
  check int "queue was durably enqueued before acceptance failed" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name |> Keeper_event_queue.length);
  if complete_before_retry then (
    let selection = pending_selection_exn ~base_path ~keeper_name in
    match Keeper_registry_event_queue.terminalize_pending_turn_completed_result
        ~base_path keeper_name ~applied_at:201.5 ~selection with
    | Ok
        (Keeper_registry_event_queue.Turn_source_acked
           ( Keeper_registry_event_queue.Acked _
           | Keeper_registry_event_queue.Already_acked _ )) -> ()
    | Ok
        (Keeper_registry_event_queue.Turn_source_acked
           (Keeper_registry_event_queue.Ack_committed_followup_failed { detail; _ }))
    | Error detail -> fail detail
    | Ok Keeper_registry_event_queue.Turn_selection_withdrawn ->
      fail "turn terminal unexpectedly found its selection withdrawn");
  let repaired = tick_ok config ~now:202.0 in
  check bool "the next tick commits acceptance" true
    ((List.hd repaired.dispatches).status = Schedule_runner.Dispatch_succeeded);
  check string "repair uses the original occurrence" occurrence_id
    (Schedule_occurrence_id.to_string (List.hd repaired.dispatches).occurrence_id);
  check int "repair emits no duplicate signal" 0 (List.length repaired.emitted);
  check int "repair preserves pending or completed queue disposition"
    (if complete_before_retry then 0 else 1)
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name |> Keeper_event_queue.length);
  if complete_before_retry then (
    match (List.hd repaired.dispatches).detail with
    | Some detail -> check string "repair recognizes the completed occurrence"
        "already_acked"
        Yojson.Safe.Util.(detail |> member "occurrence_status" |> to_string)
    | None -> fail "completed occurrence repair has no receipt");
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | Some stored -> check bool "repaired schedule has advanced" true
       (stored.status = Schedule_domain.Scheduled)
   | None -> fail "schedule disappeared after acceptance repair")
;;

let test_due_schedule_wakes_live_keeper_with_proactive_disabled () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let entry =
    register_keeper ~proactive_enabled:false config keeper_name
  in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
       let request = create_keeper_wake_schedule config in
       Keeper_wake_flag.set entry.fiber_wakeup false;
       let result = tick_ok config ~now:201.0 in
       check bool "due schedule signals the live owner" true
         (Keeper_wake_flag.get entry.fiber_wakeup);
       match
         Schedule_store.last_wake_for_schedule_instance
           (Schedule_store.read_state config)
           ~schedule_instance_id:request.schedule_instance_id
           ~schedule_id:request.schedule_id
       with
       | Some { detail = Some detail; _ } ->
         check string "activation is signaled" "signaled"
           Yojson.Safe.Util.(detail |> member "activation_status" |> to_string);
         check string "proactive policy is not an activation blocker" ""
           (match
              Yojson.Safe.Util.(detail |> member "activation_reason")
            with
            | `Null -> ""
            | json -> Yojson.Safe.to_string json);
         check int "one schedule dispatch completed" 1
           (List.length result.dispatches)
       | Some _ -> fail "schedule wake detail missing"
       | None -> fail "schedule wake missing")
;;

let test_keeper_wake_queue_evidence_rejects_stale_occurrence () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  ignore (tick_ok config ~now:201.0 |> single_occurrence_id : string);
  (* Simulate a lost row without fabricating a terminal receipt. *)
  let module P = Keeper_event_queue_persistence in
  let state = match P.load_state_result ~base_path ~keeper_name with
    | Ok state -> state | Error detail -> fail detail in
  let path = Filename.concat
    (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name) P.snapshot_filename in
  write_file path (Keeper_event_queue_snapshot_codec.encode_state
                     (Keeper_event_queue_state.with_pending Keeper_event_queue.empty state));
  P.For_testing.reset_snapshot_cache_for_testing ();
  let stale_payload_json =
    `Assoc
      [ "kind", `String "masc.keeper_wake"
      ; ( "body"
        , `Assoc
            [ "keeper_name", `String keeper_name
            ; "title", `String "Scheduled lane wake"
            ; "message", `String "Run a different scheduled occurrence."
            ; "urgency", `String "immediate"
            ] )
      ]
  in
  let stale_payload =
    match Schedule_domain.payload_of_yojson stale_payload_json with
    | Ok payload -> payload
    | Error message -> fail ("stale payload parse failed: " ^ message)
  in
  let stale_wake : Keeper_event_queue.scheduled_wake =
    { occurrence_id = "stale-schedule-occurrence"
    ; schedule_instance_id = request.schedule_instance_id
    ; schedule_id = request.schedule_id
    ; due_at = request.due_at +. 60.0
    ; payload_digest = Schedule_domain.payload_digest stale_payload
    ; title = Some "Scheduled lane wake"
    ; message = "Run a different scheduled occurrence."
    ; result_delivery = None
    }
  in
  let stale_stimulus : Keeper_event_queue.stimulus =
    { post_id = "stale-schedule-occurrence"
    ; urgency = Keeper_event_queue.Immediate
    ; arrived_at = request.due_at +. 61.0
    ; payload = Keeper_event_queue.Schedule_due stale_wake
    }
  in
  Keeper_registry_event_queue.enqueue ~base_path keeper_name stale_stimulus;
  let dashboard =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
  in
  let open Yojson.Safe.Util in
  let row =
    dashboard
    |> member "requests"
    |> to_list
    |> List.find_opt (fun row ->
      String.equal
        (row |> member "schedule_id" |> to_string)
        request.schedule_id)
  in
  match row with
  | None -> fail "keeper wake schedule missing from dashboard projection"
  | Some row ->
    let queue_evidence = row |> member "keeper_queue_evidence" in
    check string "stale occurrence does not match" "not_found"
      (queue_evidence |> member "projection_status" |> to_string);
    check (float 0.001) "queue evidence wake due_at" request.due_at
      (queue_evidence |> member "wake_due_at" |> to_float);
    check string "queue evidence wake digest"
      (Schedule_domain.payload_digest request.payload)
      (queue_evidence |> member "wake_payload_digest" |> to_string);
    check int "stale occurrence still visible as pending" 1
      (queue_evidence |> member "pending_count" |> to_int)
;;

let test_dashboard_live_supported_non_terminal_evidence_matches_supported_request () =
  with_workspace
  @@ fun config ->
  let request = create_keeper_wake_schedule config in
  let dashboard =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
  in
  let open Yojson.Safe.Util in
  let evidence = dashboard |> member "live_supported_non_terminal_evidence" in
  check string "live supported evidence matched" "matched_supported_non_terminal"
    (evidence |> member "projection_status" |> to_string);
  check string "live supported evidence source" "schedule_store"
    (evidence |> member "source" |> to_string);
  check int "one supported request" 1
    (evidence |> member "supported_request_count" |> to_int);
  check int "one supported non-terminal request" 1
    (evidence |> member "supported_non_terminal_count" |> to_int);
  check int "one supported live request" 1
    (evidence |> member "supported_live_count" |> to_int);
  check int "no unsupported requests" 0
    (evidence |> member "unsupported_request_count" |> to_int);
  check (list string) "matched schedule ids" [ request.schedule_id ]
    (evidence |> member "matched_schedule_ids" |> to_list |> List.map to_string)
;;

let test_dashboard_live_supported_non_terminal_evidence_reports_absent_supported_payloads
      ()
  =
  with_workspace
  @@ fun config ->
  ignore (create_unsupported_schedule config : Schedule_domain.schedule_request);
  let dashboard =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
  in
  let open Yojson.Safe.Util in
  let evidence = dashboard |> member "live_supported_non_terminal_evidence" in
  check string "live supported evidence absent" "no_supported_payload_rows"
    (evidence |> member "projection_status" |> to_string);
  check int "no supported requests" 0
    (evidence |> member "supported_request_count" |> to_int);
  check int "no supported live requests" 0
    (evidence |> member "supported_live_count" |> to_int);
  check int "one unsupported request" 1
    (evidence |> member "unsupported_request_count" |> to_int);
  check int "no matched schedule ids" 0
    (evidence |> member "matched_schedule_ids" |> to_list |> List.length)
;;

 let test_keeper_wake_ledger_failure_is_retryable () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  let keeper_dir =
    Filename.concat
      (Filename.concat (Common.masc_dir_from_base_path ~base_path) "keepers")
      keeper_name
  in
  mkdir_p keeper_dir;
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  mkdir_p (Filename.dirname ledger_dir);
  write_empty_file ledger_dir;
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  let occurrence_id = single_occurrence_id result in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "dispatch reports retryable failure" "failed"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing"
   | Some stored ->
     check string "schedule remains due" "due"
       (Schedule_domain.schedule_status_to_string stored.status));
  (match (List.hd result.dispatches).error with
   | Some detail ->
     check bool "ledger failure is explicit" true
       (String_util.contains_substring detail "keeper reaction ledger")
   | None -> fail "ledger failure detail missing");
  Sys.remove ledger_dir;
  mkdir_p ledger_dir;
  let retried = tick_ok config ~now:202.0 in
  check string "retry repairs ledger then succeeds" "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd retried.dispatches).status);
  check int "retry reuses the pending queue entry" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  match
    Keeper_reaction_ledger.event_queue_reaction_evidence_result
      ~base_path
      ~keeper_name
      ~stimulus_id:occurrence_id
  with
  | Ok (Keeper_reaction_ledger.Evidence_complete evidence) ->
    check int "repair writes one canonical stimulus row" 1 evidence.matched_record_count
  | Ok (Keeper_reaction_ledger.Evidence_quarantined _) ->
    fail "repaired occurrence evidence was quarantined"
  | Error error ->
    fail
      (Keeper_reaction_ledger.event_queue_reaction_evidence_error_to_string
         error)
;;

let test_unattributed_ledger_damage_does_not_block_occurrences () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let damaged_keeper = "damaged-ledger-keeper" in
  let healthy_keeper = "healthy-ledger-keeper" in
  write_malformed_reaction_ledger_row
    ~base_path
    ~keeper_name:damaged_keeper;
  ignore (persist_keeper_meta config damaged_keeper : Keeper_meta_contract.keeper_meta);
  ignore (persist_keeper_meta config healthy_keeper : Keeper_meta_contract.keeper_meta);
  let damaged =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"damaged-ledger-schedule"
      ~keeper_name:damaged_keeper
  in
  let healthy =
    create_named_keeper_wake_schedule
      config
      ~schedule_id:"healthy-ledger-schedule"
      ~keeper_name:healthy_keeper
  in
  let result = tick_ok config ~now:201.0 in
  check int "both due occurrences are dispatched" 2 (List.length result.dispatches);
  let dispatch schedule_id =
    List.find
      (fun (item : Schedule_runner.dispatch_result) ->
        String.equal item.schedule_id schedule_id)
      result.dispatches
  in
  let damaged_dispatch = dispatch damaged.schedule_id in
  let healthy_dispatch = dispatch healthy.schedule_id in
  check string
    "unattributed damage cannot block a new occurrence"
    "succeeded"
    (Schedule_runner.dispatch_status_to_string damaged_dispatch.status);
  check string
    "other keeper lane continues"
    "succeeded"
    (Schedule_runner.dispatch_status_to_string healthy_dispatch.status);
  check int
    "damaged keeper still receives its identified occurrence"
    1
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot ~base_path damaged_keeper));
  check int
    "healthy keeper received its own occurrence"
    1
    (Keeper_event_queue.length
       (Keeper_registry_event_queue.snapshot ~base_path healthy_keeper))
;;

let test_dashboard_keeps_unattributed_damage_out_of_exact_evidence () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  check string
    "initial dispatch succeeds"
    "succeeded"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  write_malformed_reaction_ledger_row
    ~base_path:config.Workspace_utils.base_path
    ~keeper_name:"schedule-keeper";
  let evidence =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
    |> dashboard_schedule_row_exn ~schedule_id:request.schedule_id
    |> Yojson.Safe.Util.member "keeper_reaction_evidence"
  in
  let open Yojson.Safe.Util in
  check string
    "dashboard preserves exact occurrence evidence"
    "matched_stimulus"
    (evidence |> member "projection_status" |> to_string);
  check int
    "only the identified occurrence row is matched"
    1
    (evidence |> member "matched_record_count" |> to_int)
;;

(* #36054: masc_schedule_get returned only the wake's [detail], which dispatch
   writes once. After the Keeper consumed the occurrence the tool still said
   [awaiting_ack]. The receipt keeps saying that, under its own name, and the
   reading next to it follows the reaction ledger the dashboard reads. *)
let test_schedule_get_reads_consumption_next_to_the_dispatch_receipt () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  ignore (tick_ok config ~now:201.0 |> single_occurrence_id : string);
  let ctx : Tool_schedule.context =
    { config
    ; caller = Tool_schedule.Operator_caller "dashboard-operator"
    ; stamp_keeper_wake_result_delivery = (fun ~payload -> Ok payload)
    ; admit_keeper_wake_creation = Keeper_schedule_creation_admission.run
    ; withdraw_queued_keeper_wakes = Keeper_schedule_cancel_withdrawal.run
    ; result_boundary = Tool_output.Sent_to_client
    }
  in
  let open Yojson.Safe.Util in
  let last_wake () =
    let result =
      Tool_schedule.handle_get
        ~tool_name:"masc_schedule_get"
        ~start_time:(Tool_timing.start ())
        ctx
        (`Assoc [ "schedule_id", `String request.schedule_id ])
    in
    check bool "get succeeds" true (Tool_result.is_success result);
    Tool_result.data result |> member "last_wake"
  in
  let dashboard_reading () =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
    |> dashboard_schedule_row_exn ~schedule_id:request.schedule_id
    |> member "keeper_reaction_evidence"
    |> member "projection_status"
    |> to_string
  in
  let check_wake ~stage ~reading wake =
    check bool (stage ^ ": the stored detail is not returned under its storage name")
      true (wake |> member "detail" = `Null);
    check string (stage ^ ": the receipt keeps what dispatch saw") "awaiting_ack"
      (wake |> member "dispatch_receipt" |> member "occurrence_status" |> to_string);
    let consumption = wake |> member "current_consumption" in
    check string (stage ^ ": current consumption") reading
      (consumption |> member "status" |> to_string);
    check string (stage ^ ": the dashboard reads the same evidence") (dashboard_reading ())
      (consumption |> member "status" |> to_string)
  in
  check_wake ~stage:"enqueued" ~reading:"matched_stimulus" (last_wake ());
  pending_selection_exn ~base_path ~keeper_name
  |> complete_turn ~base_path ~keeper_name ~applied_at:202.0
  |> check_turn_acked "the turn consumes the occurrence";
  check_wake ~stage:"consumed" ~reading:"matched_consumed_ack" (last_wake ())
;;

(* #38205: the runner holds a heartbeat interval back while its keeper still
   carries the previous occurrence. The hold has no signal and no wake, so the
   schedule row is the only place a reader of the list can learn it, and the
   row reads it from the same runner status [/health] reports. *)
let test_dashboard_row_names_the_occurrence_the_runner_holds () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let runner_hold () =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
    |> dashboard_schedule_row_exn ~schedule_id:request.schedule_id
    |> Yojson.Safe.Util.member "runner_hold"
  in
  let record (result : Schedule_runner.tick_result) =
    Schedule_runner_status.record_tick_ok ~started_at:0.0 ~finished_at:0.0 result
  in
  Schedule_runner_status.reset_for_test ();
  let first = tick_ok config ~now:201.0 in
  record first;
  check bool "a dispatched occurrence is not held" true (runner_hold () = `Null);
  let next = tick_ok config ~now:261.0 in
  record next;
  let held_id =
    match next.held with
    | [ { Schedule_runner.signal; _ } ] -> Schedule_occurrence_id.to_string signal.occurrence_id
    | signals -> failf "expected one held occurrence, got %d" (List.length signals)
  in
  let open Yojson.Safe.Util in
  let hold = runner_hold () in
  check string "the row names the held occurrence" held_id
    (hold |> member "occurrence_id" |> to_string);
  check bool "the held occurrence is not the pending one" false
    (String.equal held_id (single_occurrence_id first));
  check (float 0.001) "the row carries the held due" 260.0
    (hold |> member "due_at" |> to_float);
  check bool "the row carries a non-empty due_at_iso" true
    (String.trim (hold |> member "due_at_iso" |> to_string) <> "");
  Schedule_runner_status.reset_for_test ()
;;

(* #38411: a tick that fails does not read the held list again, so the hold a
   row carries is the one the last successful tick decided. The row says when
   that tick decided it -- not when it finished, which comes after its
   dispatches -- the page says the runner is no longer ok, and the TUI reads
   the two together as a hold that stood then. Clearing the hold on the
   failure instead would have turned "not known" into "not held". *)
let test_dashboard_hold_keeps_the_time_a_failed_tick_did_not_refresh () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let page () =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
  in
  let runner_status page =
    let open Yojson.Safe.Util in
    let word = page |> member "schedule_runner" |> member "status" |> to_string in
    match Schedule_contract_values.runner_status_of_string word with
    | Ok status -> status
    | Error err -> fail (Schedule_contract_values.decode_error_to_string err)
  in
  let hold page =
    let open Yojson.Safe.Util in
    let row = dashboard_schedule_row_exn ~schedule_id:request.schedule_id page in
    match member "runner_hold" row with
    | `Assoc _ as h ->
      ( h |> member "occurrence_id" |> to_string
      , h |> member "observed_at" |> to_float )
    | `Null -> fail "a held row was serialized as null"
    | other -> fail ("unexpected runner_hold: " ^ Yojson.Safe.to_string other)
  in
  Schedule_runner_status.reset_for_test ();
  (* Times beside the wall clock: the page measures staleness from now, so
     ticks recorded at zero would read stale before anything failed. *)
  let first_at = Unix.gettimeofday () in
  (* The holding tick decides its holds, then spends fourteen seconds on
     dispatch before it finishes. *)
  let decided_at = first_at +. 1.0 in
  let held_tick_finished_at = decided_at +. 14.0 in
  let failed_at = held_tick_finished_at +. 1.0 in
  Schedule_runner_status.record_tick_ok ~started_at:first_at ~finished_at:first_at
    (tick_ok config ~now:201.0);
  Schedule_runner_status.record_tick_ok ~started_at:decided_at
    ~finished_at:held_tick_finished_at
    (tick_ok ~clock:(fun () -> decided_at) config ~now:261.0);
  let before = page () in
  check bool "the runner status is ok after a successful tick" true
    (runner_status before = Schedule_contract_values.Runner_ok);
  let held_id, before_observed_at = hold before in
  check (float 0.0) "the hold carries the decision timestamp" decided_at before_observed_at;
  Schedule_runner_status.record_tick_error ~started_at:failed_at ~finished_at:failed_at
    "schedule store write failed";
  let after = page () in
  let after_id, after_observed_at = hold after in
  check string "the failed tick leaves the hold on the row" held_id after_id;
  check (float 0.0) "with the time the successful tick decided it" decided_at after_observed_at;
  check bool "the page says the runner is degraded" true
    (runner_status after = Schedule_contract_values.Runner_degraded);
  Schedule_runner_status.reset_for_test ()
;;

(* #38411: the fleet schedule list is served from a cache that lives for
   [live_cache_ttl_s], and it carries the runner's status and holds. The runner
   loop drops that cache once each tick's outcome is on record, so the page
   read after a tick carries that tick's hold rather than the page cached
   before the tick ran. *)
let test_a_runner_tick_refreshes_the_cached_schedule_list () =
  with_workspace
  @@ fun config ->
  ignore (persist_keeper_meta config "schedule-keeper" : Keeper_meta_contract.keeper_meta);
  let request =
    create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 })
      config
  in
  let at = ref 201.0 in
  let clock () = !at in
  let cached_hold () =
    Server_dashboard_http.dashboard_scheduled_automation_http_json ~config
    |> dashboard_schedule_row_exn ~schedule_id:request.schedule_id
    |> Yojson.Safe.Util.member "runner_hold"
  in
  Schedule_runner_status.reset_for_test ();
  Fun.protect
    ~finally:(fun () ->
      Server_dashboard_http_core_cache.invalidate_scheduled_automation ~base_path:config.base_path;
      Schedule_runner_status.reset_for_test ())
  @@ fun () ->
  let state =
    Server_bootstrap_maintenance.run_schedule_runner_tick ~clock config
      ~state:Server_bootstrap_maintenance.initial_schedule_runner_state
  in
  check bool "the first tick dispatches, so the page shows no hold" true
    (cached_hold () = `Null);
  at := 261.0;
  ignore
    (Server_bootstrap_maintenance.run_schedule_runner_tick ~clock config
       ~state
     : Server_bootstrap_maintenance.schedule_runner_state);
  check bool "the page read after the next tick carries the hold it made" true
    (cached_hold () <> `Null)
;;

(* These fixtures run the production runner/store/consumer composition. They
   do not model a process restart or execute a Keeper/model. *)
let recovery_request config (request : Schedule_domain.schedule_request) =
  match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
  | Some current -> current
  | None -> fail "schedule disappeared"
;;

let pause_recovery_keeper config keeper_name =
  let meta = persist_keeper_meta config keeper_name in
  let paused = { meta with
    Keeper_meta_contract.paused = true;
    latched_reason = Some (Keeper_latched_reason.Operator_paused
      { operator_actor = Keeper_latched_reason.operator_actor_directive }) } in
  match Keeper_meta_store.replace_snapshot config paused with
  | Ok () -> () | Error detail -> fail detail
;;

let seed_unsettled_running config ~keeper_name ~now (request : Schedule_domain.schedule_request) =
  let primary = Filename.concat (Workspace.masc_dir config) "schedules.json" in
  let staging = primary ^ ".tmp-atomic" in
  let snapshot = Filename.concat
      (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:config.Workspace.base_path)
         keeper_name) Keeper_event_queue_persistence.snapshot_filename in
  let entered = ref false in
  let concrete = Server_schedule_consumers.consumer in
  let dispatch config ~now signal (running : Schedule_domain.schedule_request) ~commit_acceptance =
    if String.equal running.schedule_id request.Schedule_domain.schedule_id then (
      check bool "concrete consumer receives an actually persisted Running row" true
        ((recovery_request config request).status = Schedule_domain.Running);
      check bool "consumer request retains its original instance" true
        (String.equal running.schedule_instance_id request.schedule_instance_id);
      check bool "one genuine dispatch installs the filesystem faults" false !entered;
      entered := true;
      Unix.mkdir staging 0o755;
      mkdir_p (Filename.dirname snapshot);
      write_file snapshot "unreadable canonical queue snapshot";
      check bool "concrete durable queue read fails" true
        (Result.is_error (Keeper_event_queue_persistence.load_state_result
          ~base_path:config.Workspace.base_path ~keeper_name)));
    concrete.dispatch config ~now signal running ~commit_acceptance
  in
  let result = match Schedule_runner.tick ~pending_settlements:[] ~consumer:{ concrete with dispatch }
      ~clock:(fun () -> now) config ~now ~retention_days:7 with
    | Ok result -> result
    | Error error -> fail (Schedule_runner.tick_failure_to_string error) in
  check bool "production dispatch reached the fault boundary" true !entered;
  let failed = List.find (fun (dispatch : Schedule_runner.dispatch_result) ->
      String.equal dispatch.schedule_id request.schedule_id) result.dispatches in
  check bool "concrete failure plus failed settlement is reported" true
    (failed.status = Schedule_runner.Dispatch_failed && Option.is_some failed.error);
  check bool "failed real settlement leaves its persisted Running row" true
    ((recovery_request config request).status = Schedule_domain.Running);
  (match Schedule_store.last_wake_for_schedule_instance (Schedule_store.read_state config)
      ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id with
   | Some wake -> check bool "the actual running wake remains unsettled" true
       (wake.status = Schedule_contract_values.Wake_running)
   | None -> fail "real runner did not persist a wake");
  staging, snapshot
;;

let recovery_cached_status config =
  let open Yojson.Safe.Util in
  let page = Server_dashboard_http.dashboard_scheduled_automation_http_json ~config in
  let word = page |> member "schedule_runner" |> member "status" |> to_string in
  match Schedule_contract_values.runner_status_of_string word with
  | Ok status -> status
  | Error error -> fail ("unrecognised runner status: " ^ word ^ " (" ^ Schedule_contract_values.decode_error_to_string error ^ ")")
;;

let test_startup_recovery_retries_before_admitting_dispatch () =
  with_workspace @@ fun config ->
  let now = Unix.gettimeofday () in
  pause_recovery_keeper config "schedule-keeper";
  let original = create_keeper_wake_schedule config in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"schedule-keeper" ~now original in
  (* Add another genuinely due candidate before treating this durable ledger
     as the next runner session's input. Its dispatch must wait for recovery. *)
  Unix.rmdir staging;
  pause_recovery_keeper config "recovery-control";
  let control = create_named_keeper_wake_schedule config
      ~schedule_id:"recovery-control" ~keeper_name:"recovery-control" in
  Unix.mkdir staging 0o755;
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    Server_dashboard_http_core_cache.invalidate_scheduled_automation ~base_path:config.base_path;
    Schedule_runner_status.reset_for_test ()) @@ fun () ->
  ignore (recovery_cached_status config);
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now) config
      ~state:Server_bootstrap_maintenance.initial_schedule_runner_state in
  let failed = Schedule_runner_status.snapshot () in
  check int "recovery I/O failure reaches runner status" 1 failed.failure_count;
  check int "no ordinary tick succeeds while startup is pending" 0 failed.success_count;
  check bool "health's runner status is degraded" true
    (Schedule_runner_status.status ~now failed = Schedule_contract_values.Runner_degraded);
  check bool "startup failure invalidates the previously cached status" true
    (recovery_cached_status config = Schedule_contract_values.Runner_degraded);
  check bool "failed startup does not advance the other due control" true
    ((recovery_request config control).status = Schedule_domain.Scheduled);
  check int "failed startup creates no control dispatch receipt" 0
    (List.length (Schedule_store.wakes_for_schedule_instance (Schedule_store.read_state config)
       ~schedule_instance_id:control.schedule_instance_id ~schedule_id:control.schedule_id));
  Unix.rmdir staging;
  Sys.remove snapshot;
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now +. 1.) config ~state in
  List.iter (fun request ->
    check bool "recovered/control occurrence is accepted after storage restoration" true
      ((recovery_request config request).status = Schedule_domain.Succeeded)) [original; control];
  let recovered_wakes = Schedule_store.wakes_for_schedule_instance (Schedule_store.read_state config)
      ~schedule_instance_id:original.schedule_instance_id ~schedule_id:original.schedule_id in
  check int "recovery preserves failed history and adds one actual new attempt" 2 (List.length recovered_wakes);
  check bool "interrupted wake was settled as failure" true
    (List.exists (fun (wake : Schedule_domain.wake_record) ->
       wake.status = Schedule_contract_values.Wake_failed) recovered_wakes);
  check int "successful recovery enables the normal tick" 1
    (Schedule_runner_status.snapshot ()).success_count;
  check bool "successful cadence invalidates cached degraded status" true
    (recovery_cached_status config = Schedule_contract_values.Runner_ok);
  (* A later Running occurrence belongs to this active loop. Do not recover
     it again simply because a normal cadence observes it. *)
  pause_recovery_keeper config "recovery-later";
  let later = create_named_keeper_wake_schedule config
      ~schedule_id:"recovery-later" ~keeper_name:"recovery-later" in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"recovery-later" ~now later in
  Unix.rmdir staging; Sys.remove snapshot;
  ignore (Server_bootstrap_maintenance.run_schedule_runner_tick ~clock:(fun () -> now +. 2.) config ~state);
  check bool "active cadence cannot reclaim a later live Running occurrence" true
    ((recovery_request config later).status = Schedule_domain.Running)
;;

let test_recovery_success_survives_a_normal_tick_crash () =
  with_workspace @@ fun config ->
  let now = Unix.gettimeofday () in
  pause_recovery_keeper config "schedule-keeper";
  let original = create_keeper_wake_schedule config in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"schedule-keeper" ~now original in
  Unix.rmdir staging; Sys.remove snapshot;
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    Server_dashboard_http_core_cache.invalidate_scheduled_automation ~base_path:config.base_path;
    Schedule_runner_status.reset_for_test ()) @@ fun () ->
  let at_normal_tick = ref true in
  let clock () =
    if !at_normal_tick && (recovery_request config original).status = Schedule_domain.Due then (
      at_normal_tick := false;
      raise Exit);
    now
  in
  ignore (recovery_cached_status config);
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick ~clock config
      ~state:Server_bootstrap_maintenance.initial_schedule_runner_state in
  check bool "the crash occurs after recovery committed Due" false !at_normal_tick;
  check int "normal tick crash is visible" 1 (Schedule_runner_status.snapshot ()).crash_count;
  check bool "crashed tick invalidates cached runner status" true
    (recovery_cached_status config = Schedule_contract_values.Runner_degraded);
  pause_recovery_keeper config "after-crash";
  let later = create_named_keeper_wake_schedule config
      ~schedule_id:"after-crash" ~keeper_name:"after-crash" in
  let staging, snapshot = seed_unsettled_running config ~keeper_name:"after-crash" ~now later in
  Unix.rmdir staging; Sys.remove snapshot;
  ignore (Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now +. 1.) config ~state);
  check bool "normal crash does not return the runner to global startup recovery" true
    ((recovery_request config later).status = Schedule_domain.Running)
;;

let check_maintenance_retains_failed_settlement ~clock_failure =
  with_workspace @@ fun config ->
  let now = Unix.gettimeofday () in
  let keeper_name = "schedule-keeper" in
  pause_recovery_keeper config keeper_name;
  let request = create_keeper_wake_schedule config in
  let staging = Filename.concat (Workspace.masc_dir config) "schedules.json.tmp-atomic" in
  let wakes () = Schedule_store.wakes_for_schedule_instance
      (Schedule_store.read_state config)
      ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id in
  let latest_wake () = match wakes () with
    | wake :: _ -> wake
    | [] -> fail "maintenance did not persist an actual wake"
  in
  let queue_state () =
    match Keeper_event_queue_persistence.load_state_result
        ~base_path:config.Workspace.base_path ~keeper_name with
    | Ok state -> state
    | Error detail -> fail detail
  in
  let pending_count () =
    Keeper_event_queue.length (Keeper_event_queue_state.pending (queue_state ())) in
  let observed_attempt = ref None in
  (* The runner calls this clock after the concrete consumer durably enqueues
     its stimulus, immediately before acceptance settlement. Observe actual
     persisted authority, not the number or timing of clock calls. *)
  let clock () =
    (* In the compound-failure case every read after fault installation raises:
       both the returned Retry's finish clock and maintenance's post-tick
       observation fail. This is deliberately not a post-tick-only injection. *)
    if clock_failure && Option.is_some !observed_attempt then raise Exit;
    if Option.is_none !observed_attempt
       && (recovery_request config request).status = Schedule_domain.Running then (
      let wake = latest_wake () in
      match wake.attempt_identity, wake.status with
      | Schedule_domain.Identified id, Schedule_contract_values.Wake_running ->
        observed_attempt := Some (Schedule_domain.wake_attempt_id_to_string id);
        Unix.mkdir staging 0o755
      | (Schedule_domain.Unidentified | Schedule_domain.Identified _),
        (Schedule_contract_values.Wake_running | Schedule_contract_values.Wake_succeeded
        | Schedule_contract_values.Wake_failed) ->
        fail "fault boundary did not observe an identified Running attempt");
    now
  in
  Schedule_runner_status.reset_for_test ();
  Fun.protect ~finally:(fun () ->
    if Sys.file_exists staging && Sys.is_directory staging then Unix.rmdir staging;
    Server_dashboard_http_core_cache.invalidate_scheduled_automation ~base_path:config.base_path;
    Schedule_runner_status.reset_for_test ()) @@ fun () ->
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick ~clock config
      ~state:Server_bootstrap_maintenance.initial_schedule_runner_state in
  check bool "fault was installed after a genuine identified start" true
    (Option.is_some !observed_attempt);
  check bool "the primary staging path actually rejects file publication" true
    (Sys.is_directory staging);
  check bool "both failed settlements leave the attempt Running" true
    ((recovery_request config request).status = Schedule_domain.Running);
  check int "failed acceptance created only one actual attempt" 1 (List.length (wakes ()));
  check int "post-tick clock failure is recorded without losing returned progress"
    (if clock_failure then 1 else 0) (Schedule_runner_status.snapshot ()).crash_count;
  let failed_progress = Schedule_runner_status.snapshot () in
  check int "returned pending count remains visible even if post-tick observation crashes"
    1 failed_progress.pending_settlement_count;
  check int "returned settlement error survives post-tick observation failure"
    1 (List.length failed_progress.settlement_errors);
  check int "canonical consumer retains its durable stimulus after acceptance error" 1
    (pending_count ());
  let pending_before = Yojson.Safe.to_string (Keeper_event_queue_state.to_yojson (queue_state ())) in
  check bool "unsettled dispatch is visible as degraded" true
    (recovery_cached_status config = Schedule_contract_values.Runner_degraded);
  Unix.rmdir staging;
  (* A delayed cadence repairs only the returned Retry verdict. It must neither
     run startup recovery nor redispatch this occurrence in the same cadence. *)
  let state = Server_bootstrap_maintenance.run_schedule_runner_tick
      ~clock:(fun () -> now +. 3600.) config ~state in
  check bool "stored pending verdict returns the original occurrence to Due" true
    ((recovery_request config request).status = Schedule_domain.Due);
  check int "settlement-only replay creates no second dispatch attempt" 1 (List.length (wakes ()));
  let repaired = latest_wake () in
  check bool "replay records the returned retry, not acceptance or startup recovery" true
    (repaired.status = Schedule_contract_values.Wake_failed
     && repaired.settlement_kind = Some Schedule_domain.Retryable_failure);
  check (option (float 0.001))
    (if clock_failure then "replay obtains the first successful finish observation after clock repair"
     else "replay preserves the original finish observation")
    (Some (if clock_failure then now +. 3600. else now)) repaired.finished_at;
  (match repaired.attempt_identity with
   | Schedule_domain.Unidentified -> fail "replay discarded the attempt identity"
   | Schedule_domain.Identified id ->
     check (option string) "replay settles the exact original attempt" !observed_attempt
       (Some (Schedule_domain.wake_attempt_id_to_string id)));
  check string "store-only replay does not mutate the consumer queue" pending_before
    (Yojson.Safe.to_string (Keeper_event_queue_state.to_yojson (queue_state ())));
  check bool "successful settlement refreshes the degraded cached status" true
    (recovery_cached_status config = Schedule_contract_values.Runner_ok);
  let repaired_progress = Schedule_runner_status.snapshot () in
  check int "repaired cadence clears pending progress" 0 repaired_progress.pending_settlement_count;
  check int "repaired cadence clears settlement errors" 0 (List.length repaired_progress.settlement_errors);
  ignore (Server_bootstrap_maintenance.run_schedule_runner_tick
    ~clock:(fun () -> now +. 3601.) config ~state);
  check bool "a later ordinary cadence reconciles durable consumer acceptance" true
    ((recovery_request config request).status = Schedule_domain.Succeeded);
  check int "ordinary retry adds exactly one new attempt" 2 (List.length (wakes ()));
  let accepted = latest_wake () in
  check bool "fresh attempt has a completed acceptance receipt" true
    (accepted.status = Schedule_contract_values.Wake_succeeded
     && accepted.settlement_kind = Some Schedule_domain.Accepted);
  check bool "fresh dispatch has a different attempt identity" false
    (accepted.attempt_identity = repaired.attempt_identity);
  check int "consumer reconciliation does not duplicate the pending stimulus" 1 (pending_count ())
;;

let test_maintenance_retains_failed_settlement_until_storage_recovers () =
  check_maintenance_retains_failed_settlement ~clock_failure:false
;;

let test_maintenance_retains_pending_across_finish_and_post_tick_clock_failures () =
  check_maintenance_retains_failed_settlement ~clock_failure:true
;;

let test_dashboard_projects_quarantined_and_unreadable_reaction_evidence () =
  with_workspace
  @@ fun config ->
  let keeper_name = "schedule-keeper" in
  let base_path = config.Workspace_utils.base_path in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let request = create_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  let stimulus_id = single_occurrence_id result in
  let selection = pending_selection_exn ~base_path ~keeper_name in
  Keeper_reaction_ledger.record_event_queue_turn_finished
    ~base_path ~keeper_name ~disposition:Keeper_reaction_ledger.Turn_disposition.Failed
    selection.source;
  check int "a confirmed failed turn appears before quarantine" 1
    (List.length (inbox_failures config));
  complete_turn ~base_path ~keeper_name ~applied_at:202.0 selection
  |> check_turn_acked "commit the ACK";
  (match inbox_failures config with
   | [ row ] ->
     let open Yojson.Safe.Util in
     check string "ACK does not erase a failed turn" "matched_consumed_ack"
       (row |> member "keeper_reaction_evidence" |> member "projection_status" |> to_string)
   | _ -> fail "expected the acknowledged failed turn");
  Dated_jsonl.append
    (Dated_jsonl.open_store (Masc.Keeper_reaction_ledger.location ~base_path ~keeper_name))
    (`Assoc
        [ "schema", `String Masc.Keeper_reaction_ledger.schema
        ; "record_kind", `String "reaction"
        ; "event_id", `String (stimulus_id ^ ":reaction:turn_started")
        ; "keeper_name", `String keeper_name
        ; "recorded_at_unix", `Float 202.0
        ; "stimulus_id", `String stimulus_id
        ; ( "reaction"
          , `Assoc
              [ "kind", `String "unknown_custom"
              ; "source", `String "keeper_event_queue"
              ] )
        ]);
  let evidence () =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config
    |> dashboard_schedule_row_exn ~schedule_id:request.schedule_id
    |> Yojson.Safe.Util.member "keeper_reaction_evidence"
  in
  let open Yojson.Safe.Util in
  check int "quarantined evidence does not establish a failed turn" 0
    (List.length (inbox_failures config));
  let quarantined = evidence () in
  check string
    "matching semantic-invalid row is quarantined"
    "quarantined"
    (quarantined |> member "projection_status" |> to_string);
  check int
    "dashboard matching quarantine count"
    1
    (quarantined |> member "quarantined_record_count" |> to_int);
  check string
    "dashboard typed quarantine reason"
    "unknown_reaction_kind"
    (quarantined |> member "reason" |> to_string);
  let ledger_dir = reaction_ledger_dir ~base_path ~keeper_name in
  rm_rf ledger_dir;
  write_empty_file ledger_dir;
  check int "a read error does not establish a failed turn" 0
    (List.length (inbox_failures config));
  let unreadable = evidence () in
  check string
    "storage failure is not projected as empty evidence"
    "read_error"
    (unreadable |> member "projection_status" |> to_string);
  check bool
    "storage failure reason is explicit"
    true
    (unreadable |> member "reason" |> to_string |> String.length > 0)
;;

let test_keeper_wake_consumer_rejects_invalid_keeper_name () =
  with_workspace
  @@ fun config ->
  let request = create_invalid_keeper_wake_schedule config in
  let result = tick_ok config ~now:201.0 in
  check int "one dispatch" 1 (List.length result.dispatches);
  check string "dispatch status" "unsupported"
    (Schedule_runner.dispatch_status_to_string (List.hd result.dispatches).status);
  (match Schedule_store.get_schedule config ~schedule_id:request.schedule_id with
   | None -> fail "schedule missing"
   | Some stored ->
     check string "schedule failed" "failed"
       (Schedule_domain.schedule_status_to_string stored.status));
  (match
     Schedule_store.last_wake_for_schedule_instance
       (Schedule_store.read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "missing unsupported wake"
   | Some wake ->
     check string "wake failed" "failed"
       (Schedule_domain.wake_status_to_string wake.status);
     check (option string) "wake error"
       (Some
          (Schedule_supported_kinds.keeper_wake_target_name_error
             ~field:"masc.keeper_wake payload body.keeper_name"))
       wake.error);
  let queue_discovery =
    Keeper_event_queue_persistence.discover_keeper_names_with_durable_state
      ~base_path:config.Workspace_utils.base_path
  in
  check bool "invalid keeper wake creates no durable queue owner" false
    (List.mem "../bad" queue_discovery.keeper_names)
;;

(* A resolved approval wakes its Keeper so it re-evaluates immediately. Host
   replay consumes the one-shot grant before executing the effect, but that
   transition is terminal only after the replay outcome is durable. *)
let approved_grant_fixture ~base_path ~keeper_name ~input =
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  let approval_id =
    match
      Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name
        ~tool_name:"external-effect"
        ~call_summary:None
        ~input
        ~base_path
        ()
    with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Keeper_approval_queue.resolve_with_policy
       ~base_path
       ~id:approval_id
       ~decision:Keeper_approval_queue_rules_types.Decision.Approve
       ~source:Keeper_approval_queue_rules_types.Human_operator
       ()
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue.resolve_error_to_string error));
  approval_id
;;

(* Resolving an approval for a Keeper that holds no live lane persists the
   [Hitl_resolved] wake for replay, which is the exact queue state this
   reconciliation reads. Assert it rather than enqueueing a second copy. *)
let check_single_queued_replay ~base_path ~keeper_name =
  check int "resolution queued exactly one replay" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let replay_result_ref () =
  match
    Tool_output.make_artifact_ref
      ~sha256:(String.make 64 'a')
      ~bytes:2
      ~preview:"ok"
      ~mime:"text/plain"
  with
  | Ok reference -> reference
  | Error detail -> fail (Tool_output.make_error_to_string detail)
;;

(* Labels, not a count. These assertions used to compare [List.length], and a
   count says nothing about which step it is missing: #32869 added a
   [requested] row so the parked call is visible before its answer, and both
   callers went off by one with no hint of what the extra row was. A label
   list names the drift in the failure message. *)
let approval_lifecycle_phases ~base_path ~keeper_name =
  Keeper_chat_store.load_all ~base_dir:base_path ~keeper_name
  |> List.filter_map (fun (message : Keeper_chat_store.chat_message) ->
    Option.map
      (fun lifecycle ->
         Keeper_approval_lifecycle.approval_lifecycle_phase_to_label
           lifecycle.Keeper_chat_store.phase)
      message.approval_lifecycle)
;;

let test_consumed_grant_without_outcome_stays_actionable () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "spent-grant-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "spent-grant" ] in
  let approval_id = approved_grant_fixture ~base_path ~keeper_name ~input in
  (match
     Keeper_approval_queue.consume_approved_resolution
       ~base_path
       ~id:approval_id
       ~keeper_name
       ~tool_name:"external-effect"
       ~input
   with
   | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
   | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed ->
     fail "grant was already consumed before the test consumed it"
   | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching ->
     fail "exact grant did not match its own request"
   | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
  check_single_queued_replay ~base_path ~keeper_name;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     match selection.Keeper_event_queue_state.source.payload with
     | Keeper_event_queue.Hitl_resolved resolution ->
       Keeper_approval_queue.ensure_settled_continuation_chat_projection
         ~base_path
         ~keeper_name
         ~resolution
     | _ -> fail "fixture selection was not an approval resolution"
   with
   | Ok Keeper_approval_queue.Continuation_projection_not_ready -> ()
   | Ok Keeper_approval_queue.Continuation_projection_recorded ->
     fail "continuation was recorded before replay outcome durability"
   | Error detail -> fail detail);
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "consumed replay was discarded before its outcome became durable"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "repairable replay stays queued" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_consumed_grant_with_outcome_retires_without_a_turn () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "spent-grant-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "spent-grant" ] in
  let approval_id = approved_grant_fixture ~base_path ~keeper_name ~input in
  (match
     Keeper_approval_queue.consume_approved_resolution
       ~base_path
       ~id:approval_id
       ~keeper_name
       ~tool_name:"external-effect"
       ~input
   with
   | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
   | Ok Masc.Keeper_approval_queue_result.Consumption_already_committed ->
     fail "grant was already consumed before the test consumed it"
   | Ok Masc.Keeper_approval_queue_result.Consumption_not_matching ->
     fail "exact grant did not match its own request"
   | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
  (match
     Keeper_approval_queue.record_consumed_resolution_replay
       ~base_path
       ~id:approval_id
       ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
           { artifact_ref = replay_result_ref (); retained_artifacts = [] })
   with
   | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
   | Ok Masc.Keeper_approval_queue_result.Replay_already_recorded ->
     fail "replay outcome was already recorded before the test"
   | Error error -> fail (Masc.Keeper_approval_queue_result.grant_error_to_string error));
  Keeper_approval_queue.For_testing.reset_runtime_state ();
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  check_single_queued_replay ~base_path ~keeper_name;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "replay drained before the continuation turn was recorded"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "replay waits for continuation receipt" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match
     match selection.Keeper_event_queue_state.source.payload with
     | Keeper_event_queue.Hitl_resolved resolution ->
       Keeper_approval_queue.ensure_settled_continuation_chat_projection
         ~base_path
         ~keeper_name
         ~resolution
     | _ -> fail "fixture selection was not an approval resolution"
   with
   | Ok Keeper_approval_queue.Continuation_projection_recorded -> ()
   | Ok Keeper_approval_queue.Continuation_projection_not_ready ->
     fail "durable replay was not ready for continuation projection"
   | Error detail -> fail detail);
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable ->
     fail "durable replay outcome was left at the queue head"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "spent grant replay left the queue" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  check (list string)
    "drain committed request, resolution, replay, and continuation receipts"
    [ "requested"; "resolved_approved"; "replay_applied"; "continuation_recorded" ]
    (approval_lifecycle_phases ~base_path ~keeper_name)
;;

let test_projection_failure_keeps_spent_replay_queued () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "spent-grant-projection-failure" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "projection-failure" ] in
  let approval_id = approved_grant_fixture ~base_path ~keeper_name ~input in
  (match
     Keeper_approval_queue.consume_approved_resolution
       ~base_path
       ~id:approval_id
       ~keeper_name
       ~tool_name:"external-effect"
       ~input
   with
   | Ok (Masc.Keeper_approval_queue_result.Consumption_committed _) -> ()
   | Ok _ | Error _ -> fail "fixture grant was not consumed");
  (match
     Keeper_approval_queue.record_consumed_resolution_replay
       ~base_path
       ~id:approval_id
       ~outcome:(Masc.Keeper_approval_queue_result.Replay_applied
           { artifact_ref = replay_result_ref (); retained_artifacts = [] })
   with
   | Ok Masc.Keeper_approval_queue_result.Replay_recorded -> ()
   | Ok _ | Error _ -> fail "fixture replay outcome was not recorded");
  let chat_path = Keeper_chat_store.chat_path ~base_dir:base_path ~keeper_name in
  let channel = open_out_gen [ Open_append; Open_text ] 0o600 chat_path in
  output_string channel
    ({|{"id":"malformed-projection","role":"system","content":"bad","ts":9999999999.0,"delivery_key":{"kind":"approval_lifecycle","approval_id":"appr_bad"}}|}
     ^ "\n");
  close_out channel;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Error _ -> ()
   | Ok _ -> fail "spent replay drained without a readable chat projection receipt");
  check int "projection failure keeps replay queued" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_rejected_resolution_projection_precedes_turn_intake () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "rejected-grant-projection" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  (match Keeper_approval_queue.install_persistence ~base_path with
   | Ok _ -> ()
   | Error error -> fail (Masc.Keeper_approval_queue_result.install_error_to_string error));
  let approval_id =
    match
      Keeper_approval_queue.submit_pending ~origin:Keeper_approval_origin.unavailable
        ~keeper_name
        ~tool_name:"external-effect"
        ~call_summary:None
        ~input:(`Assoc [ "target", `String "reject" ])
        ~base_path
        ()
    with
    | Ok submission -> submission.approval_id
    | Error error -> fail (Masc.Keeper_approval_queue_result.storage_error_to_string error)
  in
  (match
     Keeper_approval_queue.resolve_with_policy
       ~base_path
       ~id:approval_id
       ~decision:(Keeper_approval_queue_rules_types.Decision.Reject "operator denied")
       ~source:Keeper_approval_queue_rules_types.Human_operator
       ()
   with
   | Ok _ -> ()
   | Error error -> fail (Keeper_approval_queue.resolve_error_to_string error));
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "rejection was drained before its Keeper turn consumed it"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check (list string) "rejection owns one visible resolution receipt"
    [ "requested"; "resolved_rejected" ]
    (approval_lifecycle_phases ~base_path ~keeper_name);
  (match
     match selection.Keeper_event_queue_state.source.payload with
     | Keeper_event_queue.Hitl_resolved resolution ->
       Keeper_approval_queue.ensure_settled_continuation_chat_projection
         ~base_path
         ~keeper_name
         ~resolution
     | _ -> fail "fixture selection was not an approval resolution"
   with
   | Ok Keeper_approval_queue.Continuation_projection_recorded -> ()
   | Ok Keeper_approval_queue.Continuation_projection_not_ready ->
     fail "rejection incorrectly waited for a replay outcome"
   | Error detail -> fail detail);
  check (list string) "completed rejection turn owns a continuation receipt"
    [ "requested"; "resolved_rejected"; "continuation_recorded" ]
    (approval_lifecycle_phases ~base_path ~keeper_name);
  check int "rejection stays queued for the continuation turn" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length);
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable ->
     fail "recorded rejection continuation was delivered to a second turn"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "recorded rejection continuation drains after restart" 0
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_unconsumed_grant_replay_stays_actionable () =
  with_workspace
  @@ fun config ->
  let base_path = config.Workspace_utils.base_path in
  let keeper_name = "live-grant-keeper" in
  ignore (persist_keeper_meta config keeper_name : Keeper_meta_contract.keeper_meta);
  let input = `Assoc [ "target", `String "live-grant" ] in
  ignore (approved_grant_fixture ~base_path ~keeper_name ~input : string);
  check_single_queued_replay ~base_path ~keeper_name;
  let selection = pending_selection_exn ~base_path ~keeper_name in
  (match
     Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
       ~config
       ~keeper_name
       selection
   with
   | Ok Keeper_heartbeat_stimulus_intake.Selection_actionable -> ()
   | Ok Keeper_heartbeat_stimulus_intake.Tool_result_hint_retired ->
     Alcotest.fail "unexpected tool-result selection"
   | Ok Keeper_heartbeat_stimulus_intake.Spent_grant_replay_acknowledged ->
     fail "an unconsumed grant was discarded before its Keeper could use it"
   | Ok (Keeper_heartbeat_stimulus_intake.Absent_grant_retired { approval_id; _ }) ->
     failf "a resolution with a durable record was retired as absent: %s" approval_id
   | Error detail -> fail detail);
  check int "unconsumed grant replay stays queued" 1
    (Keeper_registry_event_queue.snapshot ~base_path keeper_name
     |> Keeper_event_queue.length)
;;

let test_inbox_failure_selection () =
  with_workspace @@ fun config ->
  let ids =
    List.init 23 (fun index ->
      let schedule_id = Printf.sprintf "undelivered-%02d" index in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name:"absent"
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let withdrawn = create_keeper_wake_schedule
      ~recurrence:(Schedule_domain.Interval { interval_sec = 60 }) config in
  ignore (tick_ok config ~now:201.0);
  check int "the live recurring failure is initially included" (1 + List.length ids)
    (List.length (inbox_failures config));
  (match Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
           ~schedule_id:withdrawn.schedule_id ~cancelled_by:(human "operator") ~reason:"withdraw"
           ~withdraw_queued_wakes:(fun _ _ -> Ok ()) with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  let open Yojson.Safe.Util in
  let rows = inbox_failures config in
  check (list string) "all current failures in fleet order, excluding withdrawn schedules"
    ids (List.map (fun row -> member "schedule_id" row |> to_string) rows);
  let id = List.hd ids in
  let exact = Server_dashboard_schedule_projection.scheduled_automation_exact_lookup_json
      config ~now:202.0 ~schedule_id:id in
  let attempt row = member "last_wake" row |> member "attempt_id" |> to_string in
  check string "same attempt as the history link" (attempt (member "request" exact))
    (attempt (List.hd rows))
;;

let test_inbox_failure_settlements () =
  with_workspace @@ fun config ->
  let store = function Ok x -> x | Error e -> fail (Schedule_store.store_error_to_string e) in
  let candidate = create_keeper_wake_schedule config in
  ignore (store (Schedule_store.refresh_due config ~now:201.0
                   ~retention_days:Schedule_store.terminal_schedule_retention_days));
  ignore (store (Schedule_store.start_due_candidate config ~now:202.0 ~candidate));
  let state, _ = store (Schedule_store.recover_running_on_startup config ~now:203.0) in
  let open Yojson.Safe.Util in
  (match inbox_failures config with
   | [ row ] ->
     check string "a recovered attempt retains the interruption"
       "process_interrupted" (row |> member "last_wake" |> member "settlement_kind" |> to_string)
   | _ -> fail "expected a failed wake after interrupted dispatch");
  (* On historical input exercise settlement precedence independently of
     the schedule cancellation filter. Keep the same wake and instance. *)
  let wake = List.hd state.wakes in
  let path = Filename.concat (Workspace.masc_dir config) "schedules.json" in
  let fields = Yojson.Safe.from_string (read_file path) |> to_assoc in
  List.iter (fun kind ->
      let updated = { wake with settlement_kind = Some kind } in
      let json = `Assoc (("wakes", `List [Schedule_domain.wake_record_to_yojson updated])
                         :: List.remove_assoc "wakes" fields) in
      write_file path (Yojson.Safe.to_string json);
      let restored = List.hd (Schedule_store.read_state config).wakes in
      check bool "a failed wake with that settlement was restored" true
        (restored.status = Wake_failed && restored.settlement_kind = Some kind);
      check int "withdrawal and orphan cleanup are excluded" 0 (List.length (inbox_failures config)))
    [ Schedule_domain.Cancelled_schedule; Schedule_domain.Orphaned_attempt ]
;;

let test_inbox_schedule_store_error () =
  with_workspace @@ fun config ->
  write_file (Filename.concat (Workspace.masc_dir config) "schedules.json") "{invalid";
  let response = Server_dashboard_schedule_projection.scheduled_automation_failures_json config in
  let open Yojson.Safe.Util in
  check string "unreadable store is unknown" "unknown" (member "status" response |> to_string);
  check bool "no successful empty selection" false (member "schedule_store_known" response |> to_bool);
  check bool "read failure has a reason" true
    (String.length (member "schedule_store_read_error" response |> to_string) > 0)
;;

let test_dashboard_schedule_pages_bind_the_selector () =
  with_workspace @@ fun config ->
  let expected =
    List.init 25 (fun index ->
      let schedule_id = Printf.sprintf "page-schedule-%02d" index in
      let keeper_name = if index < 22 then "alpha" else "beta" in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let open Yojson.Safe.Util in
  let first = Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config in
  let rows page =
    page |> member "requests" |> to_list
    |> List.map (fun row -> row |> member "schedule_id" |> to_string)
  in
  let cursor = first |> member "next_cursor" |> to_string in
  let second =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~cursor config
  in
  check string "second page echoes its cursor" cursor
    (second |> member "page_cursor" |> to_string);
  check bool "last page has no successor" true (second |> member "next_cursor" = `Null);
  check (list string) "both pages cover each unchanged schedule exactly once"
    (List.sort String.compare expected)
    (List.sort String.compare (rows first @ rows second));
  check int "target page reads only its Keeper" 22
    (Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
       ~payload_target:"keeper:alpha" config
     |> member "request_count" |> to_int);
  let wrong_target =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:"keeper:alpha" ~cursor config
  in
  check string "fleet cursor is refused on a Keeper page" "invalid_cursor"
    (wrong_target |> member "status" |> to_string);
  let extra =
    List.init 179 (fun index ->
      let schedule_id = Printf.sprintf "target-extra-%03d" index in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name:"alpha"
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let alpha_expected =
    List.filteri (fun index _ -> index < 22) expected @ extra |> List.sort String.compare
  in
  let alpha_first =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:"keeper:alpha" config
  in
  check int "a Keeper page is capped at 200" 200 (List.length (rows alpha_first));
  let alpha_cursor = alpha_first |> member "next_cursor" |> to_string in
  let alpha_second =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:"keeper:alpha" ~cursor:alpha_cursor config
  in
  check (list string) "201 target rows traverse the boundary exactly once"
    alpha_expected (List.sort String.compare (rows alpha_first @ rows alpha_second));
  let wrong_keeper =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:"keeper:beta" ~cursor:alpha_cursor config
  in
  check string "a cursor cannot cross Keeper targets" "invalid_cursor"
    (wrong_keeper |> member "status" |> to_string);
  let active_first =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~active_only:true config
  in
  check int "an active-only page is capped at 200" 200 (List.length (rows active_first));
  let active_cursor = active_first |> member "next_cursor" |> to_string in
  let active_second =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~active_only:true ~cursor:active_cursor config
  in
  check (list string) "204 active rows traverse the boundary exactly once"
    (List.sort String.compare (expected @ extra))
    (List.sort String.compare (rows active_first @ rows active_second));
  check string "an active-only cursor does not continue the fleet list" "invalid_cursor"
    (Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
       ~cursor:active_cursor config
     |> member "status" |> to_string);
  check string "and a fleet cursor does not continue the active-only list" "invalid_cursor"
    (Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
       ~active_only:true ~cursor config
     |> member "status" |> to_string);
  (* Every schedule here is still going to run, so alpha's active-only list is
     alpha's list: the same 201 rows under another selector pair. *)
  let both_first =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:"keeper:alpha" ~active_only:true config
  in
  let both_cursor = both_first |> member "next_cursor" |> to_string in
  let both_second =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:"keeper:alpha" ~active_only:true ~cursor:both_cursor config
  in
  check (list string) "a cursor of both selectors continues the list of both"
    alpha_expected (List.sort String.compare (rows both_first @ rows both_second));
  check string "and not the Keeper list without the active-only selector" "invalid_cursor"
    (Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
       ~payload_target:"keeper:alpha" ~cursor:both_cursor config
     |> member "status" |> to_string);
  check string "nor the active-only list without the Keeper" "invalid_cursor"
    (Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
       ~active_only:true ~cursor:both_cursor config
     |> member "status" |> to_string);
  check string "a Keeper cursor does not continue that Keeper's active-only list"
    "invalid_cursor"
    (Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
       ~payload_target:"keeper:alpha" ~active_only:true ~cursor:alpha_cursor config
     |> member "status" |> to_string);
  (* The cursor is URL-safe base64 of a JSON object. Version 1 carried no
     selector for the active-only list; a cursor written by hand at this
     version is read, so the two refusals below are for the version. *)
  let fleet_status_for fields =
    let cursor =
      Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
        (Yojson.Safe.to_string (`Assoc fields))
    in
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json ~cursor config
    |> member "status" |> to_string
  in
  let page_key =
    [ "active", `Bool true; "due_at", `Float 200.0; "schedule_id", `String "page-schedule-00" ]
  in
  check string "a fleet cursor at this version is read" "ok"
    (fleet_status_for
       ([ "version", `Int 2; "target", `Null; "active_only", `Bool false ] @ page_key));
  check string "the same cursor at version 1 is refused" "invalid_cursor"
    (fleet_status_for
       ([ "version", `Int 1; "target", `Null; "active_only", `Bool false ] @ page_key));
  check string "and so is a version 1 cursor as it was issued, with no active-only field"
    "invalid_cursor"
    (fleet_status_for ([ "version", `Int 1; "target", `Null ] @ page_key));
  let tail_id = match rows alpha_second with
    | [id] -> id
    | _ -> fail "expected one row after the Keeper's first page" in
  (match Schedule_service.update config ~authority:Schedule_store.Operator_authority
           ~now:100.0 ~runner_tick_sec ~schedule_id:tail_id
           ~requested_at:100.0 ~requested_by:(human "operator")
           ~scheduled_by:(automated "scheduler-agent") ~due_at:150.0
           ~payload:(keeper_wake_payload_for "alpha")
           ~source:Schedule_domain.Operator_request () with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  let moved =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:"keeper:alpha" ~cursor:alpha_cursor config
  in
  check (list string) "moving the tail before the cursor may leave an empty page" [] (rows moved);
  check bool "an empty page has no next cursor" true (moved |> member "next_cursor" = `Null);
  let invalid =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~cursor:"not-a-page" config
  in
  check string "malformed cursor is not an empty page" "invalid_cursor"
    (invalid |> member "status" |> to_string)
;;

(* The fleet page holds the 20 soonest schedules. Once polling schedules took
   those rows, the Dashboard calendar drew a week without the schedules due
   after them (#52961). The active-only page holds every schedule that is still
   going to run, and it narrows the counts with the rows. *)
let test_dashboard_schedule_page_can_hold_only_active_schedules () =
  with_workspace @@ fun config ->
  let active =
    List.init 25 (fun index ->
      let schedule_id = Printf.sprintf "active-schedule-%02d" index in
      ignore (create_named_keeper_wake_schedule config ~schedule_id ~keeper_name:"alpha"
              : Schedule_domain.schedule_request);
      schedule_id)
  in
  let ended = "ended-schedule" in
  ignore (create_named_keeper_wake_schedule config ~schedule_id:ended ~keeper_name:"alpha"
          : Schedule_domain.schedule_request);
  (match
     Schedule_service.cancel config ~authority:Schedule_store.Operator_authority
       ~schedule_id:ended ~cancelled_by:(human "operator") ~reason:"active-only fixture"
       ~withdraw_queued_wakes:(fun _ _ -> Ok ())
   with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  let open Yojson.Safe.Util in
  let rows page =
    page |> member "requests" |> to_list
    |> List.map (fun row -> row |> member "schedule_id" |> to_string)
  in
  let fleet = Server_dashboard_schedule_projection.scheduled_automation_dashboard_json config in
  check int "the fleet page is cut at its cap" 20 (List.length (rows fleet));
  check int "and counts the ended schedule" 26 (fleet |> member "request_count" |> to_int);
  check bool "and says it is no active-only page" false
    (fleet |> member "active_only_selector" |> to_bool);
  let active_page =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~active_only:true config
  in
  check (list string) "the active-only page holds every active schedule"
    (List.sort String.compare active) (List.sort String.compare (rows active_page));
  check bool "and says what it is narrowed to" true
    (active_page |> member "active_only_selector" |> to_bool);
  check int "its counts are the selection's" 25
    (active_page |> member "request_count" |> to_int);
  check int "which holds no ended schedule" 0
    (active_page |> member "fsm" |> member "terminal_count" |> to_int);
  check bool "nothing is left out" false (active_page |> member "truncated" |> to_bool);
  check bool "so there is no next page" true (active_page |> member "next_cursor" = `Null);
  (* Every schedule here is alpha's, the ended one included. *)
  let count ?active_only target =
    Server_dashboard_schedule_projection.scheduled_automation_dashboard_json
      ~payload_target:target ?active_only config
    |> member "request_count" |> to_int
  in
  check int "a Keeper page counts that Keeper's ended schedule" 26 (count "keeper:alpha");
  check int "the two selectors combine: its active-only page leaves the ended one out" 25
    (count ~active_only:true "keeper:alpha");
  check int "and the Keeper still narrows an active-only page" 0
    (count ~active_only:true "keeper:beta")
;;

let () =
  run "Schedule_consumer_dispatch"
    [ ( "occurrence_source",
        [ test_case "nonfinite due time cannot supersede" `Quick
            (test_invalid_replacement ~declared:infinity ~enqueued:infinity ~arrival:202.)
        ; test_case "nonfinite arrival cannot supersede" `Quick
            (test_invalid_replacement ~declared:200. ~enqueued:200. ~arrival:infinity)
        ; test_case "nonfinite cancellation time cannot supersede" `Quick
            (test_invalid_replacement ~now:infinity ~declared:200. ~enqueued:200. ~arrival:202.)
        ; test_case "an empty queue cannot admit an invalid dispatch time" `Quick
            (test_invalid_replacement ~seed:false ~now:infinity ~declared:200. ~enqueued:200. ~arrival:202.)
        ; test_case "different due time representations cannot supersede" `Quick
            (test_invalid_replacement ~declared:0. ~enqueued:(-0.) ~arrival:202.)
        ; test_case "pending message conflict" `Quick
            (test_conflicting_wake ~terminal:false (fun w -> {w with message = "other"}))
        ; test_case "completed message conflict" `Quick
            (test_conflicting_wake ~terminal:true (fun w -> {w with message = "other"}))
        ; test_case "reject blank ids before superseding a wake" `Quick test_blank_wake
        ; test_case "a restored wake cannot change its post" `Quick test_changed_post
        ; test_case "insertion and retirement need the same address" `Quick test_schedule_admission_address
        ; test_case "nested occurrence conflicts with the enclosing post" `Quick
            (test_conflicting_wake ~terminal:false (fun w -> {w with occurrence_id = "other"}))
        ; test_case "different result destination" `Quick
            (test_conflicting_wake ~terminal:false new_destination)
        ; test_case "different priorities are ambiguous" `Quick test_duplicate_pending_priority
        ; test_case "pre-upgrade row beside a nonfinite source" `Quick
            (test_retry_compatible ~old:true)
        ; test_case "priority change beside a nonfinite source" `Quick
            (test_retry_compatible ~old:false)
        ; test_case "dashboard and retry compare the same source" `Quick test_retry_dashboard_source
        ; test_case "legacy interval retry before the next due" `Quick (test_interval_retry ~nested:"")
        ; test_case "conflicting interval id reaches dispatch" `Quick (test_interval_retry ~nested:"bad") ] )
    ; ( "keeper_wake"
      , [ test_case "board post schedule is rejected without mutation" `Quick
            test_board_post_schedule_is_rejected_without_mutation
        ; test_case "absent owner fails one occurrence and preserves recurrence"
            `Quick
            test_keeper_wake_for_absent_owner_preserves_recurrence
        ; test_case "keeper wake for a not-current owner meta is retained" `Quick
            test_keeper_wake_for_not_current_owner_meta_is_retained
        ; test_case "keeper wake records wake receipt" `Quick
            test_keeper_wake_consumer_records_wake_receipt
        ; test_case "a Patchbay clock keeps its reply destination" `Quick
            test_patchbay_clock_keeps_its_reply_destination
        ; test_case "Patchbay intervals wait for unconsumed work" `Quick
            (test_patchbay_recurring_wake ~reply:false)
        ; test_case "a newer routed reply supersedes a queued episode" `Quick
            (test_patchbay_recurring_wake ~reply:true)
        ; test_case "an at_tick schedule waits for its Keeper" `Quick
            (test_patchbay_next_tick ~cancel:false)
        ; test_case "cancellation before the Keeper tick suppresses admission" `Quick
            (test_patchbay_next_tick ~cancel:true)
        ; test_case "a clock wakes a person's Keeper" `Quick
            (test_a_clock_opens_a_turn_of_a_persons_keeper ~wake:"now"
               ~urgency:Keeper_event_queue.Immediate)
        ; test_case "a clock wakes a person's Keeper at its tick" `Quick
            (test_a_clock_opens_a_turn_of_a_persons_keeper ~wake:"at_tick"
               ~urgency:Keeper_event_queue.Normal)
        ; test_case "a clock waits while whose Keeper it is cannot be read" `Quick
            test_a_clock_waits_while_the_owner_is_unread
        ; test_case "a clock that replies ends at a person's Keeper" `Quick
            test_a_clock_that_replies_ends_at_a_persons_keeper
        ; test_case "a cable's unread tick holds the next one" `Quick
            test_an_unread_tick_holds_the_next
        ; test_case "a daily tick replaces the unread one" `Quick
            test_a_daily_tick_replaces_the_unread_one
        ; test_case "keeper wake with receipt delivery writes a receipt and no wake message"
            `Quick
            test_keeper_wake_with_receipt_delivery_writes_a_receipt_and_no_wake_message
        ; test_case "a receipt brings the writers its message was written after" `Quick
            (test_a_receipt_brings_the_writers_its_message_was_written_after ~written_in:1
               ~names_the_guest:true)
        ; test_case "a receipt of the running conversation brings nobody back" `Quick
            (test_a_receipt_brings_the_writers_its_message_was_written_after ~written_in:2
               ~names_the_guest:false)
        ; test_case "receipt delivery retries a configured runtime that is unavailable" `Quick
            test_receipt_schedule_retries_while_a_configured_route_is_unavailable
        ; test_case "a settled run watch keeps the receipt under the receipt key" `Quick
            test_a_settled_run_watch_keeps_the_receipt_under_the_receipt_key
        ; test_case "a schedule created again after a prune writes its own receipt" `Quick
            test_a_schedule_created_again_after_a_prune_writes_its_own_receipt
        ; test_case "a receipt of another producer under the schedule id does not stop the write" `Quick
            test_a_receipt_of_another_producer_under_the_schedule_id_does_not_stop_the_write
        ; test_case "routed schedule carries occurrence destination to Keeper" `Quick
            test_routed_schedule_carries_occurrence_destination_to_keeper
        ; test_case "a held firing prevents partial withdrawal before repair" `Quick
            test_cancel_disputed_wake
        ; test_case "a retired duplicate does not hold the next interval" `Quick
            (test_retired_duplicate_at_the_schedule_boundary ~routed:false)
        ; test_case "a retired duplicate does not block supersession" `Quick
            (test_retired_duplicate_at_the_schedule_boundary ~routed:true)
        ; test_case "a recurring wake supersedes the earlier pending occurrence" `Quick
            test_recurring_wake_supersedes_the_earlier_pending_occurrence
        ; test_case "supersede withdraws the wake a failed turn left pending" `Quick
            test_supersede_withdraws_the_wake_a_failed_turn_left_pending
        ; test_case
            "one call cancels every pending occurrence of a schedule"
            `Quick
            test_one_call_cancels_every_pending_occurrence_of_a_schedule
        ; test_case "reused schedule id does not match pruned terminal receipt"
            `Quick
            test_reused_schedule_id_does_not_match_pruned_terminal_receipt
        ; test_case "keeper purge cancels future schedule intent" `Quick
            test_keeper_purge_cancels_future_schedule_intent
        ; test_case "cancelled schedule enqueued wake leaves queue at cancel boundary"
            `Quick
            test_cancelled_schedule_enqueued_wake_is_removed_at_cancel_boundary
        ; test_case
            "schedule cancel tool withdraws the queued wake and stores the cancellation"
            `Quick
            test_schedule_cancel_tool_withdraws_the_queued_wake_and_stores_the_cancellation
        ; test_case
            "schedule cancel mid-turn withdraws the running turn's wake"
            `Quick
            test_schedule_cancel_mid_turn_withdraws_the_running_turns_wake
        ; test_case
            "retirement cancel withdraws the wake a failed turn left pending"
            `Quick
            test_retirement_cancel_withdraws_the_wake_a_failed_turn_left_pending
        ; test_case "dispatch drops a wake withdrawn after intake" `Quick
            test_dispatch_drops_a_wake_withdrawn_after_intake
        ; test_case "a mid-turn withdrawal preserves the boundary in either batch order" `Quick
            test_withdrawal_after_dispatch_keeps_the_next_boundary
        ; test_case "a replacement fences one receipt without suppressing a sibling" `Quick
            test_turn_batch_fences_reprioritized_schedule
        ; test_case "ordinary writes respect current and archived dispositions" `Quick
            test_ordinary_admission_respects_schedule_history
        ; test_case "a new schedule occurrence must be fresh" `Quick
            test_ordinary_admission_requires_a_fresh_occurrence
        ; test_case "only confirmed receipts can serve a schedule" `Quick
            test_schedule_receipts_and_incomplete_terminals
        ; test_case "withdrawal skips an entry a turn settled first" `Quick
            test_withdrawal_skips_an_entry_a_turn_settled_first
        ; test_case "shutdown fence rejects schedule intake before enqueue" `Quick
            test_shutdown_fence_rejects_schedule_intake_before_enqueue
        ; test_case "fenced purge settles on the first tick after its blocker is repaired"
            `Quick
            test_fenced_purge_settles_on_the_first_tick_after_its_blocker_is_repaired
        ; test_case "delivered purge releases only its own fence" `Quick
            test_delivered_purge_releases_only_its_own_fence
        ; test_case "shutdown fence covers direct durable queue producers" `Quick
            test_shutdown_fence_covers_direct_durable_queue_producers
        ; test_case "transferred retry uses resolved owner shutdown fence" `Quick
            test_transferred_retry_uses_resolved_owner_shutdown_fence
        ; test_case "shutdown join waits for in-flight schedule intake" `Quick
            test_shutdown_join_waits_for_inflight_schedule_intake
        ; test_case "recover visible Keeper directory rename in registered queue" `Quick
            (test_keeper_wake_reconfirms_unpublished_pending ~workspace_directory:false)
        ; test_case "recover visible workspace directory rename in registered queue" `Quick
            (test_keeper_wake_reconfirms_unpublished_pending ~workspace_directory:true)
        ; test_case "keeper wake durable state failure retries same occurrence" `Quick
            test_keeper_wake_durable_state_failure_retries_same_occurrence
        ; test_case "cancelled occurrence recovery does not enqueue again"
            `Quick
            test_cancelled_occurrence_recovery_does_not_enqueue_again
        ; test_case "terminal retry repairs missing stimulus ledger"
            `Quick
            test_terminal_retry_repairs_missing_stimulus_ledger
        ; test_case "terminal retry requires acceptance commit" `Quick
            test_terminal_retry_requires_acceptance_commit
        ; test_case "retry before terminal reconciliation retains wake"
            `Quick
            test_retry_before_terminal_reconciliation_retains_wake
        ; test_case "an unstarted owner accepts the occurrence once"
            `Quick
            test_unstarted_owner_accepts_the_occurrence_once
        ; test_case "an interval wake to an unstarted owner holds the next occurrence"
            `Quick test_interval_wake_to_unstarted_owner_holds_the_next_occurrence
        ; test_case "a scheduled wake received during a turn survives its finish"
            `Quick test_wake_received_during_a_turn_survives_its_finish
        ; test_case "interval wake retries acceptance commit"
            `Quick (test_interval_wake_retries_acceptance_commit ~complete_before_retry:false)
        ; test_case "completed interval wake retries acceptance without enqueue"
            `Quick (test_interval_wake_retries_acceptance_commit ~complete_before_retry:true)
        ; test_case "due wake bypasses proactive policy" `Quick
            test_due_schedule_wakes_live_keeper_with_proactive_disabled
        ; test_case "dashboard resolver refreshes target observed before transfer" `Quick
            test_dashboard_resolver_refreshes_target_observed_before_transfer
        ; test_case "dashboard observes committed completion before projection" `Quick
            (test_dashboard_drain_committed_before_projection Completed)
        ; test_case "dashboard observes committed cancellation before projection" `Quick
            (test_dashboard_drain_committed_before_projection Cancelled)
        ; test_case "dashboard observes committed transfer before projection" `Quick
            (test_dashboard_drain_committed_before_projection Transferred)
        ; test_case "keeper wake queue evidence rejects stale occurrence" `Quick
            test_keeper_wake_queue_evidence_rejects_stale_occurrence
        ; test_case "dashboard live supported non-terminal evidence matches supported request"
            `Quick
            test_dashboard_live_supported_non_terminal_evidence_matches_supported_request
        ; test_case "dashboard live supported non-terminal evidence reports absent supported payloads"
            `Quick
            test_dashboard_live_supported_non_terminal_evidence_reports_absent_supported_payloads
        ; test_case "keeper wake ledger failure is retryable" `Quick
            test_keeper_wake_ledger_failure_is_retryable
        ; test_case "unattributed ledger damage does not block occurrences" `Quick
            test_unattributed_ledger_damage_does_not_block_occurrences
        ; test_case "dashboard keeps unattributed damage out of exact evidence" `Quick
            test_dashboard_keeps_unattributed_damage_out_of_exact_evidence
        ; test_case "schedule get reads consumption next to the dispatch receipt" `Quick
            test_schedule_get_reads_consumption_next_to_the_dispatch_receipt
        ; test_case "dashboard row names the occurrence the runner holds" `Quick
            test_dashboard_row_names_the_occurrence_the_runner_holds
        ; test_case "dashboard hold keeps the time a failed tick did not refresh"
            `Quick
            test_dashboard_hold_keeps_the_time_a_failed_tick_did_not_refresh
        ; test_case "startup recovery retries before admitting any dispatch" `Quick
            test_startup_recovery_retries_before_admitting_dispatch
        ; test_case "successful recovery survives a normal tick crash" `Quick
            test_recovery_success_survives_a_normal_tick_crash
        ; test_case "maintenance retains failed settlement until storage recovers" `Quick
            test_maintenance_retains_failed_settlement_until_storage_recovers
        ; test_case "maintenance retains pending through finish and post-tick clock failures" `Quick
            test_maintenance_retains_pending_across_finish_and_post_tick_clock_failures
        ; test_case "a runner tick refreshes the cached schedule list" `Quick
            test_a_runner_tick_refreshes_the_cached_schedule_list
        ; test_case "cached owner resolution observes cancellation between occurrences" `Quick
            test_dashboard_cancels_before_next_cached_occurrence
        ; test_case "inbox respects interruption, withdrawal and orphan settlements" `Quick
            test_inbox_failure_settlements
        ; test_case "inbox keeps current failures beyond the fleet page" `Quick
            test_inbox_failure_selection
        ; test_case "inbox distinguishes schedule store failure from no failures" `Quick
            test_inbox_schedule_store_error
        ; test_case "dashboard schedule pages bind the selector" `Quick
            test_dashboard_schedule_pages_bind_the_selector
        ; test_case "dashboard schedule page can hold only active schedules" `Quick
            test_dashboard_schedule_page_can_hold_only_active_schedules
        ; test_case "dashboard projects quarantined and unreadable reaction evidence"
            `Quick
            test_dashboard_projects_quarantined_and_unreadable_reaction_evidence
        ; test_case "keeper wake rejects invalid keeper name" `Quick
            test_keeper_wake_consumer_rejects_invalid_keeper_name
        ; test_case "keeper wake receipt decoder rejects noncanonical shapes"
            `Quick
            test_keeper_wake_receipt_decoder_rejects_noncanonical_shapes
        ; test_case "consumed grant without outcome stays actionable" `Quick
            test_consumed_grant_without_outcome_stays_actionable
        ; test_case "consumed grant with outcome retires without a turn" `Quick
            test_consumed_grant_with_outcome_retires_without_a_turn
        ; test_case "projection failure keeps spent replay queued" `Quick
            test_projection_failure_keeps_spent_replay_queued
        ; test_case "rejection projection precedes turn intake" `Quick
            test_rejected_resolution_projection_precedes_turn_intake
        ; test_case "consumed occurrence retry does not enqueue again" `Quick
            test_consumed_occurrence_retry_does_not_enqueue_again
        ; test_case "unconsumed grant replay stays actionable" `Quick
            test_unconsumed_grant_replay_stays_actionable
        ] )
    ]
;;
