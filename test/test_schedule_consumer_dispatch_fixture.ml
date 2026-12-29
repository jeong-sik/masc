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

(* The production peek, read back as the exact pending selection. *)
let select_ready ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~ready)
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
  try Fs_compat.remove_tree dir with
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

(* What the schedule screens read about a wake and about a schedule. The tests
   below ask for all of it, so every row they compare is the same answer. *)
let schedule_wake_members =
  {|status attemptId error settlementKind
    dispatchReceipt { kind }
    keeperReactionEvidence { status turnFinishedDisposition reason }|}
;;

let schedule_request_members =
  Printf.sprintf
    {|scheduleId scheduleInstanceId status nextDueAt
      runnerHold { reason { __typename ... on ScheduleHoldConsumptionUnavailable { source } } observedAtIso }
      keeperQueueEvidence { status }
      lastWake { %s }|}
    schedule_wake_members
;;

(* Asks [Query.scheduledAutomation] as an operator. *)
let ask_schedules config arguments =
  let query =
    Printf.sprintf
      {|{ scheduledAutomation%s {
            __typename
            ... on ScheduledAutomationPage {
              requestCount truncated activeOnlySelector pageCursor nextCursor
              requests { %s }
            }
            ... on ScheduledAutomationDetail { request { %s } wakes { %s } }
          } }|}
      (match arguments with
       | [] -> ""
       | _ :: _ ->
         arguments
         |> List.map (fun (name, value) -> name ^ ": " ^ Yojson.Safe.to_string value)
         |> String.concat ", "
         |> Printf.sprintf "(%s)")
      schedule_request_members schedule_request_members schedule_wake_members
  in
  let response =
    Masc_test_graphql.handle_query ~config ~caller:(Masc_test_deps.operator_caller ()) ~query ()
  in
  match
    Yojson.Safe.Util.(
      Yojson.Safe.from_string response.body |> member "data" |> member "scheduledAutomation")
  with
  | `Assoc _ as answer -> answer
  | _ -> fail ("the schedule query was refused: " ^ response.body)
;;

let schedule_page ?payload_target ?(active_only = false) ?cursor config =
  let given name = Option.map (fun value -> name, `String value) in
  ask_schedules config
    (List.filter_map Fun.id
       [ given "payloadTarget" payload_target
       ; (if active_only then Some ("activeOnly", `Bool true) else None)
       ; given "cursor" cursor
       ])
;;

let schedule_row_exn page ~schedule_id =
  let open Yojson.Safe.Util in
  match
    page
    |> member "requests"
    |> to_list
    |> List.find_opt (fun row ->
      String.equal (row |> member "scheduleId" |> to_string) schedule_id)
  with
  | Some row -> row
  | None -> fail ("schedule missing from the page: " ^ schedule_id)
;;

let failures_for_an_operator config =
  Server_dashboard_schedule_failures.to_json
    ~caller:(Keeper_access.Caller (Masc_test_deps.operator_caller ()))
    config
;;

let inbox_failures config =
  let open Yojson.Safe.Util in
  let response = failures_for_an_operator config in
  check string "failure selection is available" "ok" (member "status" response |> to_string);
  member "requests" response |> to_list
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
  match result.dispatches with
  | [ dispatch ] -> Schedule_occurrence_id.to_string dispatch.occurrence_id
  | dispatches ->
    failf "expected one dispatched schedule occurrence, got %d" (List.length dispatches)
;;

(* What the runner gives a consumer for [request], for a case that calls the
   consumer itself. *)
let signal_of_request (request : Schedule_domain.schedule_request)
  : Schedule_runner.wake_signal
  =
  { occurrence_id = Schedule_runner.occurrence_id request
  ; schedule_instance_id = request.schedule_instance_id
  ; schedule_id = request.schedule_id
  ; due_at = request.due_at
  }
;;

(* Brings the one stored schedule due without dispatching it. *)
let come_due config ~now =
  match
    Schedule_store.refresh_due config ~now
      ~retention_days:Schedule_store.terminal_schedule_retention_days
  with
  | Ok (_, 1) -> ()
  | Ok (_, changed) -> failf "expected one schedule to come due, got %d" changed
  | Error error -> fail (Schedule_store.store_error_to_string error)
;;

let pending_selection_exn ~base_path ~keeper_name =
  match
    select_queue_entry
      ~base_path
      ~keeper_name
      ~ready:(fun _ -> true)
  with
  | Ok (Some selection) -> selection
  | Ok None -> fail "expected pending keeper selection"
  | Error detail -> fail detail
;;

let radio_channel () =
  Keeper_continuation_channel.slack ~sender_team_id:None ~team_id:(Some "team-1")
    ~channel_id:"private-radio-channel" ~thread_ts:(Some "1710000000.100")
    ~user_id:"user-1" |> Result.get_ok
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
