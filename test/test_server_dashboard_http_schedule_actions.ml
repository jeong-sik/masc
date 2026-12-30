open Alcotest

(* Fixture tick for create and modify: the runner's floor tick, below every
   interval these fixtures declare, so the runner-tick check never refuses one
   of them. *)
let runner_tick_sec = 1.0

let temp_dir () =
  let path = Filename.temp_file "schedule_prune_test" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = temp_dir () in
  Fun.protect
    ~finally:(fun () -> try Fs_compat.remove_tree base_path with Sys_error _ -> ())
    (fun () ->
       let config = Workspace_core.default_config base_path in
       ignore (Workspace_core.init config ~agent_name:(Some "test"));
       f config)
;;

let actor id : Schedule_domain.actor =
  { id; kind = Schedule_domain.Human_operator; display_name = Some id }
;;

let payload =
  `Assoc
    [ "kind", `String "consumer.note"
    ; "body", `Assoc [ "text", `String "test" ]
    ]
;;

let create_schedule config schedule_id =
  match
    Schedule_service.create
      config
      ~runner_tick_sec
      ~now:100.0
      ~schedule_id
      ~requested_at:100.0
      ~requested_by:(actor "requester")
      ~scheduled_by:(actor "scheduler")
      ~due_at:200.0
      ~payload
      ~source:Schedule_domain.Operator_request
      ()
  with
  | Ok request -> request
  | Error error -> fail (Schedule_service.service_error_to_string error)
;;

let path = "/api/v1/dashboard/schedule/prune"
let all = path ^ "?scope=all_terminal"

let test_prune_removes_terminal_schedule () =
  with_workspace
  @@ fun config ->
  let request = create_schedule config "dashboard-prune" in
  (* A consumer.note payload queues nothing, so there is no wake to withdraw. *)
  (match
     Schedule_service.cancel
       config
       ~authority:Schedule_store.Operator_authority
       ~schedule_id:request.schedule_id
       ~cancelled_by:(actor "canceller")
       ~reason:"prune fixture"
       ~withdraw_queued_wakes:(fun _request _cancellation -> Ok ())
   with
   | Ok _ -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error));
  match
    Server_dashboard_http.dashboard_schedule_prune_http_json ~target:all
      ~config
      ~operator_name:"dashboard-admin"
  with
  | Error message -> fail message
  | Ok json ->
    let open Yojson.Safe.Util in
    check string "bulk receipt" "all_terminal" (json |> member "scope" |> to_string);
    check int "no wake history was removed" 0 (json |> member "pruned_wake_count" |> to_int);
    check int "one terminal schedule pruned" 1 (json |> member "pruned_count" |> to_int);
    check bool
      "schedule removed"
      true
      (Option.is_none (Schedule_store.get_schedule config ~schedule_id:request.schedule_id))
;;

let test_prune_requires_authenticated_operator () =
  with_workspace
  @@ fun config ->
  match
    Server_dashboard_http.dashboard_schedule_prune_http_json ~target:all
      ~config
      ~operator_name:"  "
  with
  | Ok _ -> fail "blank operator must be rejected"
  | Error message ->
    check string
      "explicit authentication error"
      "authenticated operator is required"
      message
;;

let test_prune_selected_terminal_instance_only () =
  with_workspace
  @@ fun config ->
  let first = create_schedule config "dashboard-prune-selected" in
  let second = create_schedule config "dashboard-prune-other" in
  let withdraw_calls = ref 0 in
  let cancel ?expected_instance_id (request : Schedule_domain.schedule_request) =
    Schedule_service.cancel ?expected_instance_id config
      ~authority:Schedule_store.Operator_authority ~schedule_id:request.schedule_id
      ~cancelled_by:(actor "operator") ~reason:"prune fixture"
      ~withdraw_queued_wakes:(fun _ _ -> incr withdraw_calls; Ok ())
  in
  (match cancel ~expected_instance_id:"stale-instance" first with
   | Error (Schedule_service.Store_error (Schedule_store.Stale_instance _)) -> ()
   | _ -> fail "a cancellation from a different instance must be refused");
  check int "stale cancel cannot withdraw any queue entry" 0 !withdraw_calls;
  List.iter
    (fun request ->
       match cancel request with
       | Ok _ -> ()
       | Error error -> fail (Schedule_service.service_error_to_string error))
    [ first; second ];
  let send query =
    Server_dashboard_http.dashboard_schedule_prune_http_json
      ~config ~operator_name:"operator" ~target:(path ^ query)
  in
  let before = (Schedule_store.read_state config).version in
  let id = "?schedule_id=" ^ first.schedule_id in
  let version = "&schedule_instance_id=" ^ first.schedule_instance_id in
  List.iter
    (fun query ->
      match send query with
      | Error _ -> ()
      | Ok _ -> fail ("ambiguous prune accepted " ^ query))
    [ ""; "?"; "?schdule_id=x"; "?scope=all"; "?scope=all_terminal&scope=all_terminal"
    ; id; "?schedule_instance_id=a"; id ^ "&schedule_instance_id="
    ; id ^ version ^ "&schedule_id=a"; id ^ version ^ version
    ; id ^ version ^ "&scope=all_terminal"; "?scope=all_terminal&unrelated=yes"
    ];
  check int "invalid selectors leave both schedules and the version untouched"
    before (Schedule_store.read_state config).version;
  let prune instance =
    let query = "?schedule_instance_id=" ^ instance ^ "&schedule_id=" ^ first.schedule_id in
    match send query with
    | Error error -> fail error
    | Ok json ->
      let open Yojson.Safe.Util in
      check string "focused receipt" "selected" (json |> member "scope" |> to_string);
      check string "schedule" first.schedule_id (json |> member "schedule_id" |> to_string);
      check string "version" instance (json |> member "schedule_instance_id" |> to_string);
      json |> member "pruned_count" |> to_int
  in
  check int "stale selected delete is a no-op" 0 (prune "stale-instance");
  check int "stale selector did not write" before (Schedule_store.read_state config).version;
  check int "selected delete removes one terminal definition" 1 (prune first.schedule_instance_id);
  check bool "unrelated terminal history remains" true
    (Option.is_some (Schedule_store.get_schedule config ~schedule_id:second.schedule_id))
;;

let () =
  run
    "Server_dashboard_http_schedule_actions"
    [ ( "prune"
      , [ test_case "removes terminal schedules" `Quick test_prune_removes_terminal_schedule
        ; test_case "checks the selected instance before cancelling or pruning" `Quick
            test_prune_selected_terminal_instance_only
        ; test_case
            "requires authenticated operator"
            `Quick
            test_prune_requires_authenticated_operator
        ] )
    ]
;;
