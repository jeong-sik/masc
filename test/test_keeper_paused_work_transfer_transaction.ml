open Masc

module Queue = Keeper_event_queue
module State = Keeper_event_queue_state
module Persistence = Keeper_event_queue_persistence
module Receipt = Keeper_paused_work_disposition_receipt
module Transaction = Keeper_paused_work_transfer_transaction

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

let test_switch : Eio.Switch.t option ref = ref None

let current_test_context () =
  match Eio_context.get_env_opt (), !test_switch with
  | Some env, Some sw -> env, sw
  | _ -> Alcotest.fail "transfer test Eio context is not installed"
;;

let require_ok label = function
  | Ok value -> value
  | Error detail -> Alcotest.failf "%s: %s" label detail
;;

let require_some label = function
  | Some value -> value
  | None -> Alcotest.failf "%s: expected Some" label
;;

let rec remove_tree path =
  if Sys.file_exists path
  then if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun name -> remove_tree (Filename.concat path name));
      Unix.rmdir path)
    else Sys.remove path
;;

let rec mkdir_p path =
  if path = "" || path = "." || path = "/"
  then ()
  else if Sys.file_exists path
  then ()
  else (
    mkdir_p (Filename.dirname path);
    Unix.mkdir path 0o755)
;;

let write_json path json =
  mkdir_p (Filename.dirname path);
  Out_channel.with_open_bin path (fun channel ->
    output_string channel (Yojson.Safe.to_string json))
;;

let sha256 value = Agent_core_sha256.(digest_string value |> to_hex)

let receipt_path config ~keeper_name ~operator_operation_id =
  Filename.concat
    (Filename.concat
       (Filename.concat
          (Workspace.masc_dir config)
          ("paused-work-dispositions-"
           ^ Masc.Keeper_paused_work_disposition_receipt.store_version))
       ("keeper-" ^ sha256 keeper_name))
    ("operation-" ^ sha256 operator_operation_id ^ ".json")
;;

let write_meta config ~keeper_name ~trace_id ~paused =
  let meta =
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
         [ "name", `String keeper_name
         ; "trace_id", `String trace_id
         ; "activation_mode", `String "manual"
         ])
    |> require_ok "parse Keeper metadata fixture"
  in
  let meta =
    { meta with
      paused
    ; latched_reason =
        (if paused
         then
           Some
             (Keeper_latched_reason.Operator_paused
                { operator_actor =
                    Keeper_latched_reason.operator_actor_directive
                })
         else None)
    }
  in
  Keeper_meta_store.replace_snapshot config meta |> require_ok "persist Keeper metadata";
  meta
;;

let with_transfer_lane ?(source_of = Fun.id) f =
  let base_path = Filename.temp_dir "keeper-paused-transfer-transaction" "" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      remove_tree base_path)
    (fun () ->
       let config = Workspace.default_config base_path in
       ignore (Workspace.init config ~agent_name:(Some "operator"));
       let from_keeper = "paused-transfer-source" in
       let to_keeper = "active-transfer-target" in
       let source_meta =
         write_meta
           config
           ~keeper_name:from_keeper
           ~trace_id:"trace-paused-transfer-source"
           ~paused:true
       in
       let target_meta =
         write_meta
           config
           ~keeper_name:to_keeper
           ~trace_id:"trace-active-transfer-target"
           ~paused:false
       in
       let _, sw = current_test_context () in
       (match Keeper_owner_registry.install_from_store ~sw ~operation_runner:None config with
        | Ok count -> Alcotest.(check int) "installed owner count" 2 count
        | Error error ->
          Alcotest.fail (Keeper_owner_registry.install_error_to_string error));
       let channel =
         Keeper_continuation_channel.slack ~sender_team_id:None
           ~team_id:(Some "team-1")
           ~channel_id:"channel-1"
           ~thread_ts:(Some "thread-1")
           ~user_id:"user-1"
         |> require_ok "construct source continuation channel"
       in
       let resolution : Queue.hitl_resolution =
         { approval_id = "approval-1"
         ; decision = Queue.Hitl_approved
         ; channel
         }
       in
       let source : Queue.stimulus =
         { post_id = Queue.hitl_resolution_post_id resolution
         ; urgency = Queue.Immediate
         ; arrived_at = 1.0
         ; payload = Queue.Hitl_resolved resolution
         }
       in
       let source = source_of source in
       Persistence.update_result ~base_path ~keeper_name:from_keeper (fun pending ->
         Queue.enqueue pending source)
       |> require_ok "seed transfer source";
       let source_incarnation =
         Persistence.load_state_result ~base_path ~keeper_name:from_keeper
         |> require_ok "load transfer source incarnation"
         |> select_ready
              ~now:(Unix.gettimeofday ())
              ~ready:(Queue.stimulus_identity_equal source)
         |> require_some "select transfer source"
         |> fun selection -> selection.admitted_revision
       in
       let request : Transaction.request =
         { source
         ; source_incarnation
         ; continuation_binding = Receipt.continuation_binding_of_source source
         ; operator_operation_id = "operator-transfer-1"
         }
       in
       f config from_keeper to_keeper source_meta target_meta request)
;;

let check_applied ~expected_target = function
  | Transaction.Applied target_projection ->
    Alcotest.(check bool)
      "target projection status"
      true
      (target_projection = expected_target)
  | Transaction.Committed_followup_failed failure ->
    Alcotest.fail
      (Transaction.error_to_string
         { cause = failure; reservation_release = None })
;;

let assert_converged config ~from_keeper ~to_keeper source =
  let source_state =
    Persistence.load_state_result
      ~base_path:config.Workspace.base_path
      ~keeper_name:from_keeper
    |> require_ok "load transferred source lane"
  in
  Alcotest.(check int)
    "source pending removed"
    0
    (Queue.length (State.pending source_state));
  let target_state =
    Persistence.load_state_result
      ~base_path:config.Workspace.base_path
      ~keeper_name:to_keeper
    |> require_ok "load transfer target lane"
  in
  Alcotest.(check bool)
    "target has the exact source once"
    true
    (Queue.to_list (State.pending target_state) = [ source ])
;;

let test_transfer_commits_exact_pending_move () =
  with_transfer_lane (fun config from_keeper to_keeper _source_meta _target_meta request ->
    let first =
      Transaction.transfer_pending config ~from_keeper ~to_keeper request
      |> Result.map_error Transaction.error_to_string
      |> require_ok "commit Transfer_owner"
    in
    (match first.commit_status with
     | Transaction.Committed -> ()
     | Transaction.Already_committed -> Alcotest.fail "first transfer was a replay");
    check_applied ~expected_target:Transaction.Enqueued first.projection;
    let open Yojson.Safe.Util in
    Alcotest.(check bool)
      "transfer receipt omits removed settled_at"
      true
      (match Receipt.to_yojson first.receipt |> member "transfer" |> member "settled_at" with
       | `Null -> true
       | _ -> false);
    let obsolete_v2_receipt =
      match Receipt.to_yojson first.receipt with
      | `Assoc fields ->
        `Assoc
          (List.map
             (function
               | "schema", _ -> "schema", `String "masc.keeper.paused-work-disposition.v2"
               | field -> field)
             fields)
      | _ -> Alcotest.fail "transfer receipt must be a JSON object"
    in
    (match Receipt.of_yojson obsolete_v2_receipt with
     | Error _ -> ()
     | Ok _ -> Alcotest.fail "transfer receipt accepted obsolete v2 schema");
    assert_converged config ~from_keeper ~to_keeper request.source)
;;

let test_operator_transfers_registered_route ~scheduled () =
  let module Operator = Keeper_paused_work_operator in
  let source_of (source : Queue.stimulus) =
    match source.payload with
    | Queue.Hitl_resolved resolution ->
      let channel =
        Keeper_continuation_channel.with_slack_registration resolution.channel
          (String.make 64 'd') |> require_ok "register Slack route"
      in
      if scheduled then
        { source with payload = Queue.Schedule_due
            { occurrence_id = source.post_id; schedule_instance_id = "instance"
            ; schedule_id = "schedule"; due_at = source.arrived_at; payload_digest = "digest"
            ; title = None; message = "wake"; result_delivery = Some channel } }
      else { source with payload = Queue.Hitl_resolved { resolution with channel } }
    | _ -> Alcotest.fail "expected a routed HITL source"
  in
  with_transfer_lane ~source_of @@ fun config from_keeper to_keeper _ _ original ->
  let open Yojson.Safe.Util in
  let inventory =
    Operator.inventory_json config ~keeper_name:from_keeper
    |> Result.map_error Operator.inventory_error_to_string |> require_ok "inventory"
  in
  let row =
    match inventory |> member "queue" |> member "pending" |> to_list with
    | [ row ] -> row
    | _ -> Alcotest.fail "expected a single pending transfer"
  in
  let source = member "source" row in
  let binding = member "continuation_binding" row in
  let transfer target continuation_binding =
    `Assoc
      [ "schema", member "operator_request_schema" inventory
      ; "operation", `String "transfer_owner"
      ; "operator_operation_id", `String original.operator_operation_id
      ; "to_keeper", `String target
      ; "source", source
      ; "source_incarnation", member "source_incarnation" row
      ; "continuation_binding", continuation_binding
      ]
    |> Operator.request_of_yojson |> require_ok "echo pending transfer"
    |> Operator.execute config ~keeper_name:from_keeper
  in
  let channel =
    source |> member "payload" |> member (if scheduled then "result_delivery" else "channel")
  in
  Alcotest.(check bool) "public source contains no registration" true
    (member "registration" channel = `Null);
  let wrong_binding =
    if scheduled then
      Receipt.Routed (Keeper_continuation_channel.of_yojson channel |> require_ok "public route")
    else Receipt.No_channel
  in
  Alcotest.(check bool) "binding must match the public source" true
    (Result.is_error (transfer to_keeper (Receipt.continuation_binding_to_yojson wrong_binding)));
  List.iter (fun expected ->
    let result =
      transfer to_keeper binding |> Result.map_error Operator.error_to_string
      |> require_ok "transfer" |> Operator.outcome_to_yojson
    in
    Alcotest.(check string) "operator transfer status" expected
      (member "commit_status" result |> to_string);
    let receipt = result |> member "receipt" |> member "transfer" in
    Alcotest.(check bool) "public transfer source" true
      (Yojson.Safe.equal source (member "source" receipt));
    Alcotest.(check bool) "public transfer continuation" true
      (Yojson.Safe.equal binding (member "continuation_binding" receipt));
    assert_converged config ~from_keeper ~to_keeper original.source)
    [ "committed"; "already_committed" ];
  Alcotest.(check bool) "transfer ID cannot be reused for a different target" true
    (Result.is_error (transfer "other-target" binding))
;;

let test_retired_v2_receipt_file_is_rejected () =
  with_transfer_lane
  @@ fun config from_keeper to_keeper source_meta target_meta request ->
  let transfer : Receipt.transfer_owner =
    { from_keeper
    ; to_keeper
    ; target_trace_id = target_meta.runtime.trace_id
    ; source = request.source
    ; source_incarnation = request.source_incarnation
    ; continuation_binding = request.continuation_binding
    }
  in
  let current : Receipt.t =
    { keeper_name = from_keeper
    ; expected_trace_id = source_meta.runtime.trace_id
    ; operator_operation_id = request.operator_operation_id
    ; requested_at = 2.0
    ; operation = Receipt.Transfer_owner transfer
    }
  in
  let legacy =
    match Receipt.to_yojson current with
    | `Assoc fields ->
      let transfer =
        match List.assoc_opt "transfer" fields with
        | Some (`Assoc transfer_fields) ->
          `Assoc (("settled_at", `Float 2.0) :: transfer_fields)
        | Some _ | None -> Alcotest.fail "transfer receipt must contain an object"
      in
      `Assoc
        (List.map
           (function
             | "schema", _ ->
               "schema", `String "masc.keeper.paused-work-disposition.v2"
             | "transfer", _ -> "transfer", transfer
             | field -> field)
           fields)
    | _ -> Alcotest.fail "transfer receipt must be a JSON object"
  in
  (match Receipt.of_yojson legacy with
   | Error _ -> ()
   | Ok _ -> Alcotest.fail "public receipt codec accepted recovery-only v2");
  write_json
    (receipt_path
       config
       ~keeper_name:from_keeper
       ~operator_operation_id:request.operator_operation_id)
    legacy;
  match
    Receipt.load
      config
      ~keeper_name:from_keeper
      ~operator_operation_id:request.operator_operation_id
  with
  | Error _ -> ()
  | Ok _ -> Alcotest.fail "durable load accepted retired v2 transfer receipt"
;;

let test_retired_receipt_directory_is_not_read () =
  with_transfer_lane
  @@ fun config from_keeper to_keeper _source_meta _target_meta request ->
  let retired_path =
    Filename.concat
      (Filename.concat
         (Filename.concat
            (Workspace.masc_dir config)
            "paused-work-dispositions")
         ("keeper-" ^ sha256 from_keeper))
      ("operation-" ^ sha256 request.operator_operation_id ^ ".json")
  in
  let retired_bytes =
    "retired paused-work receipt must remain opaque: not-json\000settlement_id"
  in
  mkdir_p (Filename.dirname retired_path);
  Out_channel.with_open_bin retired_path (fun channel ->
    output_string channel retired_bytes);
  (match
     Receipt.load
       config
       ~keeper_name:from_keeper
       ~operator_operation_id:request.operator_operation_id
   with
   | Ok None -> ()
   | Ok (Some _) -> Alcotest.fail "retired receipt directory was read"
   | Error detail -> Alcotest.fail detail);
  Transaction.transfer_pending config ~from_keeper ~to_keeper request
  |> Result.map_error Transaction.error_to_string
  |> require_ok "commit beside retired receipt directory"
  |> fun result -> check_applied ~expected_target:Transaction.Enqueued result.projection;
  Alcotest.(check bool)
    "current receipt uses a disjoint path"
    true
    (Sys.file_exists
       (receipt_path
          config
          ~keeper_name:from_keeper
          ~operator_operation_id:request.operator_operation_id));
  Alcotest.(check string)
    "retired receipt is not consumed or rewritten"
    retired_bytes
    (In_channel.with_open_bin retired_path In_channel.input_all)
;;

let test_transfer_busy_has_zero_mutation () =
  with_transfer_lane (fun config from_keeper to_keeper _source_meta _target_meta request ->
    let base_path = config.Workspace.base_path in
    (match
       Keeper_owner_registry.run_maintenance_if_idle
         ~base_path
         ~keeper_name:from_keeper
         (fun () ->
            Transaction.transfer_pending config ~from_keeper ~to_keeper request)
     with
     | Ok (`Ran (Error { cause = Transaction.Admission_busy _; _ })) -> ()
     | Ok (`Ran (Error error)) -> Alcotest.fail (Transaction.error_to_string error)
     | Error error ->
       Alcotest.fail (Keeper_owner_registry.command_error_to_string error)
     | Ok (`Ran (Ok _) | `Busy _) ->
       Alcotest.fail "transfer was not deferred by Keeper Owner");
    let source =
      Persistence.load_state_result ~base_path ~keeper_name:from_keeper
      |> require_ok "load admission-busy source"
    in
    let target =
      Persistence.load_state_result ~base_path ~keeper_name:to_keeper
      |> require_ok "load admission-busy target"
    in
    Alcotest.(check int) "busy retains source" 1 (Queue.length (State.pending source));
    Alcotest.(check int) "busy leaves target empty" 0 (Queue.length (State.pending target)))
;;

let test_replay_after_target_consumption_has_no_second_effect () =
  with_transfer_lane (fun config from_keeper to_keeper _source_meta _target_meta request ->
    let base_path = config.Workspace.base_path in
    let first =
      Transaction.transfer_pending config ~from_keeper ~to_keeper request
      |> Result.map_error Transaction.error_to_string
      |> require_ok "commit Transfer_owner before target consumption"
    in
    check_applied ~expected_target:Transaction.Enqueued first.projection;
    (* Consume the transferred source the way production does. Once the target
       has consumed the source, replaying the transfer must not enqueue it
       again. *)
    let selection =
      select_queue_entry
        ~base_path
        ~keeper_name:to_keeper
        ~now:(Unix.gettimeofday ())
        ~ready:(fun _ -> true)
      |> require_ok "peek transferred target source"
      |> require_some "transferred target selection"
    in
    (match
       Persistence.ack_pending_result
         ~base_path
         ~keeper_name:to_keeper
         ~selection
         ()
     with
     | Ok () -> ()
     | Error detail -> Alcotest.fail detail);
    let replay =
      Transaction.transfer_pending config ~from_keeper ~to_keeper request
      |> Result.map_error Transaction.error_to_string
      |> require_ok "replay Transfer_owner after target consumption"
    in
    (match replay.commit_status with
     | Transaction.Already_committed -> ()
     | Transaction.Committed -> Alcotest.fail "target-consumed replay replaced receipt");
    check_applied ~expected_target:Transaction.Already_present replay.projection;
    let target =
      Persistence.load_state_result ~base_path ~keeper_name:to_keeper
      |> require_ok "load replayed consumed target"
    in
    Alcotest.(check int)
      "target source was not enqueued again"
      0
      (Queue.length (State.pending target));
    Alcotest.(check int)
      "one durable target projection"
      1
      (List.length (State.accepted_transfer_projections target)))
;;

let test_later_identical_source_transfers_as_new_incarnation () =
  with_transfer_lane
  @@ fun config from_keeper to_keeper _source_meta _target_meta request ->
  let base_path = config.Workspace.base_path in
  let first =
    Transaction.transfer_pending config ~from_keeper ~to_keeper request
    |> Result.map_error Transaction.error_to_string
    |> require_ok "commit first identical-source transfer"
  in
  check_applied ~expected_target:Transaction.Enqueued first.projection;
  Persistence.project_transition_outbox_result
    ~append_before_retire:(fun _state _entry -> Ok ())
    ~retain_previous:(fun _ -> true)
    ~base_path
    ~keeper_name:from_keeper
  |> require_ok "project first source transfer";
  let target_selection =
    select_queue_entry
      ~base_path
      ~keeper_name:to_keeper
      ~now:(Unix.gettimeofday ())
      ~ready:(Queue.stimulus_identity_equal request.source)
    |> require_ok "select first target incarnation"
    |> require_some "first target incarnation"
  in
  Persistence.ack_pending_result
    ~base_path
    ~keeper_name:to_keeper
    ~selection:target_selection
    ()
  |> require_ok "consume first target incarnation";
  Persistence.update_result ~base_path ~keeper_name:from_keeper (fun pending ->
    Queue.enqueue pending request.source)
  |> require_ok "reinsert identical source";
  let source_selection =
    select_queue_entry
      ~base_path
      ~keeper_name:from_keeper
      ~now:(Unix.gettimeofday ())
      ~ready:(Queue.stimulus_identity_equal request.source)
    |> require_ok "select later source incarnation"
    |> require_some "later source incarnation"
  in
  let later_request =
    { request with
      source_incarnation = source_selection.admitted_revision
    ; operator_operation_id = "operator-transfer-later-incarnation"
    }
  in
  let later =
    Transaction.transfer_pending
      config
      ~from_keeper
      ~to_keeper
      later_request
    |> Result.map_error Transaction.error_to_string
    |> require_ok "commit later identical-source transfer"
  in
  (match later.commit_status with
   | Transaction.Committed -> ()
   | Transaction.Already_committed ->
     Alcotest.fail "later source incarnation replayed the first transfer");
  check_applied ~expected_target:Transaction.Enqueued later.projection;
  let source =
    Persistence.load_state_result ~base_path ~keeper_name:from_keeper
    |> require_ok "load source after later transfer"
  in
  let target =
    Persistence.load_state_result ~base_path ~keeper_name:to_keeper
    |> require_ok "load target after later transfer"
  in
  Alcotest.(check int)
    "later transfer removes its source incarnation"
    0
    (Queue.length (State.pending source));
  Alcotest.(check int)
    "later transfer enqueues the new target incarnation"
    1
    (Queue.length (State.pending target));
  Alcotest.(check int)
    "both transfer operations remain replayable"
    2
    (List.length (State.accepted_transfer_projections target))
;;

let transfer_receipt ~from_keeper ~to_keeper ~source_trace ~target_trace
      (request : Transaction.request) : Receipt.t =
  { keeper_name = from_keeper
  ; expected_trace_id = source_trace
  ; operator_operation_id = request.operator_operation_id
  ; requested_at = 2.
  ; operation = Receipt.Transfer_owner
      { from_keeper; to_keeper; target_trace_id = target_trace
      ; source = request.source; source_incarnation = request.source_incarnation
      ; continuation_binding = request.continuation_binding }
  }
;;

let save_intent config ~from_keeper receipt =
  match
     Receipt.with_keeper_lock config ~keeper_name:from_keeper (fun lock ->
       Receipt.save_if_absent lock config receipt)
   with
   | Ok (Ok Receipt.Created) -> ()
   | Ok (Ok Receipt.Queue_conflict) -> Alcotest.fail "source operation already taken"
   | Ok (Ok (Receipt.Existing _)) -> Alcotest.fail "prepared receipt already existed"
   | Ok (Error detail) | Error detail -> Alcotest.fail detail
;;

let test_legacy_intent_before_ack () =
  let source_of (source : Queue.stimulus) =
    let row : Queue.task_outcome =
      { to_task_id="task-before-ack"; to_verification_id="approval-id"
      ; to_producer=" paused-transfer-source "
      ; to_authority=Masc_domain.Human_operator {operator_id="judge"} } in
    {source with post_id=Queue.task_outcome_post_id row; payload=Queue.Task_outcome row}
  in
  with_transfer_lane ~source_of @@ fun config from_keeper to_keeper source_meta target_meta request ->
  let receipt = transfer_receipt ~from_keeper ~to_keeper
      ~source_trace:source_meta.runtime.trace_id ~target_trace:target_meta.runtime.trace_id request in
  save_intent config ~from_keeper receipt;
  let base_path = config.Workspace.base_path in
  let load keeper_name = Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "inspect legacy transfer" in
  let before = load from_keeper in
  let run = Transaction.transfer_pending config ~from_keeper ~to_keeper request
    |> Result.map_error Transaction.error_to_string |> require_ok "load earlier intent" in
  Alcotest.(check bool) "the saved intent remains exact" true
    (run.commit_status = Transaction.Already_committed && Receipt.equal receipt run.receipt);
  Alcotest.(check bool) "no new ACK, revision or outbox" true (before = load from_keeper);
  Alcotest.(check bool) "no projection at target" true (State.pending_selections (load to_keeper) = []);
  match run.projection with
  | Committed_followup_failed (Committed_projection_failed {stage=Source_ack; _}) -> ()
  | _ -> Alcotest.fail "an ambiguous saved intent authorized source removal"
;;

let stage_source_ack ?(applied_at = 2.) config ~from_keeper ~to_keeper ~source_trace ~target_trace
      (request : Transaction.request) =
  let receipt = transfer_receipt ~from_keeper ~to_keeper
      ~source_trace ~target_trace request in
  save_intent config ~from_keeper receipt;
  let causal : Keeper_registry_event_queue.accepted_transfer =
    { source = request.source
    ; source_incarnation = request.source_incarnation
    ; operator_operation_id = request.operator_operation_id
    ; from_keeper
    ; to_keeper
    ; target_trace_id = target_trace
    }
  in
  (* The source ACK is only a fixture precondition here. *)
  ignore
    (Keeper_registry_event_queue.transfer_pending_accepted_result
       ~base_path:config.Workspace.base_path
       from_keeper
       ~applied_at
       ~transfer:causal
     |> Result.map_error Keeper_registry_event_queue.transfer_pending_error_to_string
     |> require_ok "simulate committed source ACK")
;;

let test_signed_zero_transfer () =
  let source_of (source : Queue.stimulus) = {source with arrived_at = 0.} in
  with_transfer_lane ~source_of @@ fun config from_keeper to_keeper _ _ request ->
  let transfer = Transaction.transfer_pending config ~from_keeper ~to_keeper in
  ignore (transfer request |> Result.map_error Transaction.error_to_string
          |> require_ok "commit original transfer");
  Persistence.For_testing.reset_snapshot_cache_for_testing ();
  (match transfer {request with source={request.source with arrived_at = -0.}} with
   | Error {cause=Receipt_conflict _; _} -> ()
   | Error e -> Alcotest.fail (Transaction.error_to_string e)
   | Ok _ -> Alcotest.fail "another source reused the same transfer intent");
  ignore (transfer request |> Result.map_error Transaction.error_to_string
          |> require_ok "the original transfer replays")
;;

let test_wrong_transfer_time () =
  with_transfer_lane @@ fun config from_keeper to_keeper source_meta target_meta request ->
  let base_path = config.Workspace.base_path in
  stage_source_ack ~applied_at:3. config ~from_keeper ~to_keeper
    ~source_trace:source_meta.runtime.trace_id ~target_trace:target_meta.runtime.trace_id request;
  let run = Transaction.transfer_pending config ~from_keeper ~to_keeper request
    |> Result.map_error Transaction.error_to_string |> require_ok "load stored intent" in
  (match run.projection with
   | Committed_followup_failed (Receipt_conflict _) -> ()
   | _ -> Alcotest.fail "a mismatched ACK time authorized transfer");
  let load keeper_name = Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "inspect transfer" in
  Alcotest.(check int) "outbox retained" 1 (List.length (State.transition_outbox (load from_keeper)));
  Alcotest.(check bool) "target untouched" true (State.pending_selections (load to_keeper) = [])
;;

let test_compact_transfer_rechecks_all_fields () =
  with_transfer_lane @@ fun config from_keeper to_keeper source_meta target_meta request ->
  let base_path = config.Workspace.base_path and keeper_name = from_keeper in
  let load keeper_name = Persistence.load_state_result ~base_path ~keeper_name
      |> require_ok "read compact transfer fixture" in
  stage_source_ack config ~from_keeper ~to_keeper ~source_trace:source_meta.runtime.trace_id
    ~target_trace:target_meta.runtime.trace_id request;
  let project () =
    Persistence.project_transition_outbox_result ~base_path ~keeper_name
      ~append_before_retire:(fun _ _ -> Ok ()) ~retain_previous:(fun _ -> true)
    |> require_ok "simulate earlier projection order" in
  project ();
  let next : Queue.stimulus =
    { post_id = "unrelated"; payload = Bootstrap; urgency = Normal; arrived_at = 3. } in
  ignore (Persistence.enqueue_stimulus_if_absent_result ~base_path ~keeper_name next
          |> require_ok "second post");
  let selection = List.hd (State.pending_selections (load keeper_name)) in
  ignore (Persistence.terminalize_pending_turn_completed_result
            ~base_path ~keeper_name ~applied_at:4. ~selection ()
          |> require_ok "displace transfer");
  project ();
  let path = Filename.concat (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path)
                keeper_name) Persistence.snapshot_filename in
  let original = In_channel.with_open_bin path In_channel.input_all in
  let rec damage = function
    | `Assoc fields when List.mem_assoc "transition_ref" fields ->
      `Assoc (List.map (function "post_id", _ -> "post_id", `String "another-post"
                               | field -> field) fields)
    | `Assoc fields -> `Assoc (List.map (fun (k, v) -> k, damage v) fields)
    | `List items -> `List (List.map damage items)
    | value -> value in
  let write bytes =
    Fs_compat.save_file_atomic path bytes |> require_ok "replace compact fixture";
    Persistence.For_testing.reset_snapshot_cache_for_testing () in
  write (Yojson.Safe.to_string (damage (Yojson.Safe.from_string original)));
  (match State.prior_disposition_by_operation_id request.operator_operation_id (load keeper_name) with
   | Some (Projected_witness witness) ->
      Alcotest.(check string) "only the compact post changed" "another-post" witness.post_id
   | _ -> Alcotest.fail "expected a compact source");
  let retry () = Transaction.transfer_pending config ~from_keeper ~to_keeper request
    |> Result.map_error Transaction.error_to_string |> require_ok "retry compact transfer" in
  (match (retry ()).projection with
   | Committed_followup_failed (Committed_projection_failed { stage = Source_ack; _ }) -> ()
   | _ -> Alcotest.fail "contradictory witness authorized transfer");
  Alcotest.(check bool) "target not published" true (State.pending_selections (load to_keeper) = []);
  write original;
  (match (retry ()).projection with
   | Applied _ -> ()
   | _ -> Alcotest.fail "valid compact receipt did not restore delivery");
  Alcotest.(check int) "one delivery" 1 (List.length (State.pending_selections (load to_keeper)))
;;

let test_metadata_owner source_side () =
  with_transfer_lane @@ fun config from_keeper to_keeper _ _ request ->
  let base_path = config.Workspace.base_path in
  let name = if source_side then from_keeper else to_keeper in
  let path = Keeper_types_profile.keeper_meta_path config name in
  let before = In_channel.with_open_bin path In_channel.input_all in
  let fields = Yojson.Safe.Util.to_assoc (Yojson.Safe.from_string before) in
  let other = `Assoc (List.map (function
    | "name", _ -> "name", `String "different-keeper"
    | field -> field) fields) in
  Fs_compat.save_file_atomic path (Yojson.Safe.to_string other)
  |> require_ok "change metadata owner without rotating trace";
  (match Transaction.transfer_pending config ~from_keeper ~to_keeper request with
   | Error {cause = Transaction.Durable_meta_read_failed {keeper_name; _}; _} ->
     Alcotest.(check string) "owner checked" name keeper_name
   | _ -> Alcotest.fail "wrong metadata owner was accepted");
  Alcotest.(check bool) "no paused disposition" true
    (Receipt.load config ~keeper_name:from_keeper ~operator_operation_id:request.operator_operation_id
     = Ok None);
  let state = Persistence.load_state_result ~base_path ~keeper_name:from_keeper
    |> require_ok "inspect source" in
  Alcotest.(check int) "source retained" 1 (List.length (State.pending_selections state))
;;

let test_new_transfer_checks () =
  with_transfer_lane @@ fun config from_keeper to_keeper _ target_meta request ->
  let base_path = config.Workspace.base_path in
  let check_transfer target =
    Transaction.transfer_pending config ~from_keeper ~to_keeper:target request in
  let load keeper_name = Persistence.load_state_result ~base_path ~keeper_name
    |> require_ok "observe queue before transfer" in
  let source_before = load from_keeper in
  (match check_transfer (" " ^ to_keeper ^ " ") with
   | Error { cause = Transaction.Invalid_request _; _ } -> ()
   | _ -> Alcotest.fail "an invalid target reached intake");
  let existing : Persistence.accepted_transfer =
    { from_keeper; to_keeper; source_incarnation = request.source_incarnation
    ; source = {post_id = "first"; urgency = Low; arrived_at = 1.; payload = Bootstrap}
    ; operator_operation_id = request.operator_operation_id
    ; target_trace_id = target_meta.runtime.trace_id } in
  ignore (Persistence.project_accepted_transfer_guarded_result
      ~history:(Keeper_reaction_ledger.transfer_history ~base_path ~keeper_name:to_keeper)
      ~base_path ~keeper_name:to_keeper ~transfer:existing ~after_commit:ignore
      ~authorize_first_projection:(fun () -> Ok ())
    |> require_ok "install a conflicting target operation");
  let target_before = load to_keeper in
  (match check_transfer to_keeper with
   | Error { cause = Transaction.Target_queue_validation_failed _; _ } -> ()
   | Error error -> Alcotest.fail (Transaction.error_to_string error)
   | Ok _ -> Alcotest.fail "source was committed before checking the destination");
  Alcotest.(check bool) "both queues unchanged" true
    (source_before = load from_keeper && target_before = load to_keeper);
  Alcotest.(check bool) "no intent to replay" true (Receipt.load config ~keeper_name:from_keeper
      ~operator_operation_id:request.operator_operation_id = Ok None)
;;

let test_projection_interruption failure () =
  with_transfer_lane
  @@ fun config from_keeper to_keeper source_meta target_meta request ->
  let base_path = config.Workspace.base_path in
  let load keeper_name =
    Persistence.load_state_result ~base_path ~keeper_name |> require_ok "load queue"
  in
  let outbox () = State.transition_outbox (load from_keeper) in
  let pending () = State.pending_selections (load to_keeper) in
  let transfer () =
    Transaction.transfer_pending config ~from_keeper ~to_keeper request
    |> Result.map_error Transaction.error_to_string
    |> require_ok "transfer committed"
  in
  let ledger = Keeper_reaction_ledger.store_dir ~base_path ~keeper_name:from_keeper in
  let target_directory =
    Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) to_keeper
  in
  let snapshot = Filename.concat target_directory Persistence.snapshot_filename in
  let expected_stage =
    match failure with
    | `Target ->
      stage_source_ack config ~from_keeper ~to_keeper
        ~source_trace:source_meta.runtime.trace_id ~target_trace:target_meta.runtime.trace_id request;
      Fs_compat.mkdir_p target_directory;
      Unix.mkdir snapshot 0o700;
      Transaction.Target_enqueue
    | `Ledger ->
      Fs_compat.mkdir_p (Filename.dirname ledger);
      Out_channel.with_open_bin ledger (fun ch -> output_string ch "blocked");
      Transaction.Source_ack
  in
  let blocked () =
    let result = transfer () in
    (match result.projection with
     | Transaction.Committed_followup_failed (Committed_projection_failed { stage; _ }) ->
       Alcotest.(check bool) "precise incomplete projection" true (stage = expected_stage)
     | Transaction.Committed_followup_failed cause ->
       Alcotest.fail (Transaction.error_to_string { cause; reservation_release = None })
     | Transaction.Applied _ -> Alcotest.fail "projection unexpectedly succeeded");
    result.receipt
  in
  let receipt = blocked () in
  let retained = outbox () in
  Alcotest.(check int) "exactly one source operation awaiting repair" 1 (List.length retained);
  Alcotest.(check bool) "no pending copy at source" true
    (State.pending_selections (load from_keeper) = []);
  let expected_target =
    match failure with
    | `Target ->
      Alcotest.(check bool) "no early source ledger" false (Sys.file_exists ledger);
      Transaction.Enqueued
    | `Ledger ->
      let selection = match pending () with
        | [entry] when entry.source = request.source -> entry
        | _ -> Alcotest.fail "target was not delivered before the source ledger"
      in
      Persistence.ack_pending_result ~base_path ~keeper_name:to_keeper ~selection ()
      |> require_ok "consume while source projection is blocked";
      Transaction.Already_present
  in
  Persistence.For_testing.reset_snapshot_cache_for_testing ();
  Alcotest.(check bool) "same paused-work receipt" true (Receipt.equal receipt (blocked ()));
  Alcotest.(check bool) "same waiting outbox" true (retained = outbox ());
  (match failure with `Target -> Unix.rmdir snapshot | `Ledger -> Unix.unlink ledger);
  let replay = transfer () in
  Alcotest.(check bool) "replay completed original receipt" true
    (replay.commit_status = Transaction.Already_committed && Receipt.equal receipt replay.receipt);
  check_applied ~expected_target replay.projection;
  Alcotest.(check int) "source retired" 0 (List.length (outbox ()));
  Alcotest.(check int) "one target operation" 1
    (List.length (State.accepted_transfer_projections (load to_keeper)));
  match failure with
  | `Target -> assert_converged config ~from_keeper ~to_keeper request.source
  | `Ledger -> Alcotest.(check bool) "no duplicate after consumption" true (pending () = [])
;;

let test_unconfirmed_intent () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_transfer_lane
  @@ fun config from_keeper to_keeper source_meta target_meta request ->
  let base_path = config.Workspace.base_path in
  let receipt = transfer_receipt ~from_keeper ~to_keeper
      ~source_trace:source_meta.runtime.trace_id ~target_trace:target_meta.runtime.trace_id request in
  let path = receipt_path config ~keeper_name:from_keeper
      ~operator_operation_id:request.operator_operation_id in
  let directory = Filename.dirname path in
  let before_stage stage =
    if stage = Keeper_fs.Parent_directory_fsync_after_rename then
      raise (Unix.Unix_error (Unix.EIO, "fsync", directory)) in
  (match Keeper_fs.For_testing.save_json_durable_atomic ~before_stage
           ~ownership_root:(Workspace.masc_dir config) ~pretty:false path (Receipt.to_yojson receipt) with
   | Error {renamed = true; _} -> ()
   | Error error -> Alcotest.fail (Keeper_fs.durable_write_error_to_string error)
   | Ok () -> Alcotest.fail "expected a failed directory sync after rename");
  let transfer () = Transaction.transfer_pending config ~from_keeper ~to_keeper request in
  let state name = Persistence.load_state_result ~base_path ~keeper_name:name
      |> require_ok "observe paused transfer" in
  let source, target = state from_keeper, state to_keeper in
  let mode = (Unix.stat directory).st_perm in
  Unix.chmod directory 0o300;
  Fun.protect ~finally:(fun () -> Unix.chmod directory mode) (fun () ->
    (match Unix.openfile directory [Unix.O_RDONLY] 0 with
     | fd -> Unix.close fd; Alcotest.skip ()
     | exception Unix.Unix_error (Unix.EACCES, _, _) -> ());
    Alcotest.(check bool) "receipt is visible" true
      (Receipt.load config ~keeper_name:from_keeper
         ~operator_operation_id:request.operator_operation_id = Ok (Some receipt));
    (match transfer () with
     | Error { cause = Transaction.Receipt_read_failed _; _ } -> ()
     | Error error -> Alcotest.fail (Transaction.error_to_string error)
     | Ok _ -> Alcotest.fail "unconfirmed receipt advanced the queues");
    Alcotest.(check bool) "no source or target mutation" true
      (source = state from_keeper && target = state to_keeper));
  let recovered = transfer () |> Result.map_error Transaction.error_to_string
      |> require_ok "retry receipt confirmation" in
  Alcotest.(check bool) "kept original intent" true (Receipt.equal recovered.receipt receipt);
  check_applied ~expected_target:Transaction.Enqueued recovered.projection;
  assert_converged config ~from_keeper ~to_keeper request.source
;;

let test_replay_after_source_ack_projects_target () =
  with_transfer_lane (fun config from_keeper to_keeper source_meta target_meta request ->
    stage_source_ack config ~from_keeper ~to_keeper
      ~source_trace:source_meta.runtime.trace_id ~target_trace:target_meta.runtime.trace_id request;
    let replay =
      Transaction.transfer_pending config ~from_keeper ~to_keeper request
      |> Result.map_error Transaction.error_to_string
      |> require_ok "resume after source ACK"
    in
    (match replay.commit_status with
     | Transaction.Already_committed -> ()
     | Transaction.Committed -> Alcotest.fail "prepared receipt was replaced");
    check_applied ~expected_target:Transaction.Enqueued replay.projection;
    assert_converged config ~from_keeper ~to_keeper request.source)
;;

let test_unrelated_enqueue_preserves_source_incarnation () =
  with_transfer_lane (fun config from_keeper to_keeper _source_meta _target_meta request ->
    let unrelated : Queue.stimulus =
      { post_id = "unrelated"
      ; urgency = Queue.Low
      ; arrived_at = 2.0
      ; payload = Queue.Bootstrap
      }
    in
    Persistence.update_result
      ~base_path:config.Workspace.base_path
      ~keeper_name:from_keeper
      (fun pending -> Queue.enqueue pending unrelated)
    |> require_ok "enqueue unrelated source";
    let result =
      Transaction.transfer_pending config ~from_keeper ~to_keeper request
      |> Result.map_error Transaction.error_to_string
      |> require_ok "transfer after unrelated enqueue"
    in
    check_applied ~expected_target:Transaction.Enqueued result.projection;
    let source =
      Persistence.load_state_result
        ~base_path:config.Workspace.base_path
        ~keeper_name:from_keeper
      |> require_ok "load source after unrelated enqueue transfer"
    in
    Alcotest.(check int)
      "unrelated source remains pending"
      1
      (Queue.length (State.pending source));
    Alcotest.(check bool)
      "unrelated source is preserved"
      true
      (State.pending source
       |> Queue.to_list
       |> List.exists (Queue.stimulus_identity_equal unrelated)))
;;

let test_exact_projected_replay_survives_target_identity_rotation () =
  with_transfer_lane
  @@ fun config from_keeper to_keeper _source_meta target_meta request ->
  let transfer : Keeper_registry_event_queue.accepted_transfer =
    { source = request.source
    ; source_incarnation = request.source_incarnation
    ; operator_operation_id = request.operator_operation_id
    ; from_keeper
    ; to_keeper
    ; target_trace_id = target_meta.runtime.trace_id
    }
  in
  let project () =
    Keeper_registry_event_queue.project_accepted_transfer_durable_result
      ~base_path:config.Workspace.base_path
      to_keeper
      ~transfer
  in
  (match project () with
   | Keeper_registry_event_queue.Transfer_projection_committed -> ()
   | Keeper_registry_event_queue.Transfer_projection_already_committed ->
     Alcotest.fail "first target projection was already committed"
   | Keeper_registry_event_queue.Transfer_projection_storage_error detail ->
     Alcotest.fail detail
   | Keeper_registry_event_queue.Transfer_projection_target_unavailable error ->
     Alcotest.fail (Keeper_registry_event_queue.transfer_target_error_to_string error)
   | Keeper_registry_event_queue.Transfer_projection_shutdown_reserved operation_id ->
     Alcotest.fail
       (Keeper_shutdown_types.Operation_id.to_string operation_id));
  ignore
    (write_meta
       config
       ~keeper_name:to_keeper
       ~trace_id:"rotated-target-trace"
       ~paused:false :
      Keeper_meta_contract.keeper_meta);
  (match project () with
   | Keeper_registry_event_queue.Transfer_projection_already_committed -> ()
   | Keeper_registry_event_queue.Transfer_projection_committed ->
     Alcotest.fail "exact replay committed a second target projection"
   | Keeper_registry_event_queue.Transfer_projection_storage_error detail ->
     Alcotest.fail detail
   | Keeper_registry_event_queue.Transfer_projection_target_unavailable error ->
     Alcotest.fail (Keeper_registry_event_queue.transfer_target_error_to_string error)
   | Keeper_registry_event_queue.Transfer_projection_shutdown_reserved operation_id ->
     Alcotest.fail
       (Keeper_shutdown_types.Operation_id.to_string operation_id));
  let target =
    Persistence.load_state_result
      ~base_path:config.Workspace.base_path
      ~keeper_name:to_keeper
    |> require_ok "load rotated target queue"
  in
  Alcotest.(check int)
    "exact replay keeps one target stimulus"
    1
    (Queue.length (State.pending target))
;;

let test_stale_source_incarnation_has_no_receipt_or_target_effect () =
  with_transfer_lane (fun config from_keeper to_keeper _source_meta _target_meta request ->
    let base_path = config.Workspace.base_path in
    let old_selection : State.pending_selection =
      Persistence.pending_selections_result ~base_path ~keeper_name:from_keeper
      |> require_ok "read exact pending selection"
      |> List.find (fun (selection : State.pending_selection) ->
        selection.source = request.source
        && Int64.equal selection.admitted_revision request.source_incarnation)
    in
    Persistence.ack_pending_result
      ~base_path
      ~keeper_name:from_keeper
      ~selection:old_selection
      ()
    |> require_ok "remove old source incarnation";
    Persistence.update_result ~base_path ~keeper_name:from_keeper (fun pending ->
      Queue.enqueue pending request.source)
    |> require_ok "reinsert exact source as a new incarnation";
    (match Transaction.transfer_pending config ~from_keeper ~to_keeper request with
     | Error { cause = Transaction.Source_queue_validation_failed _; _ } -> ()
     | Error error -> Alcotest.fail (Transaction.error_to_string error)
     | Ok _ -> Alcotest.fail "stale source incarnation committed transfer");
    (match
       Receipt.load
         config
         ~keeper_name:from_keeper
         ~operator_operation_id:request.operator_operation_id
     with
     | Ok None -> ()
     | Ok (Some _) -> Alcotest.fail "stale transfer persisted an operation receipt"
     | Error detail -> Alcotest.fail detail);
    let target =
      Persistence.load_state_result
        ~base_path
        ~keeper_name:to_keeper
      |> require_ok "load untouched transfer target"
    in
    Alcotest.(check int) "stale transfer target effect" 0 (Queue.length (State.pending target)))
;;

let with_shutdown_reservation ~base_path ~keeper_name f =
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  (match
     Keeper_owner_registry.begin_shutdown
       ~base_path
       ~keeper_name
       ~operation_id
   with
   | Ok (Keeper_turn_slot.Shutdown_reserved _) -> ()
   | Ok (Keeper_turn_slot.Shutdown_already_reserved _) ->
     Alcotest.fail "fresh transfer fixture already had a shutdown reservation"
   | Error error ->
     Alcotest.fail (Keeper_owner_registry.command_error_to_string error));
  Fun.protect
    ~finally:(fun () ->
      match
        Keeper_owner_registry.rollback_shutdown
          ~base_path
          ~keeper_name
          ~operation_id
      with
      | Ok Keeper_turn_slot.Shutdown_rolled_back -> ()
      | Ok Keeper_turn_slot.Shutdown_not_reserved
      | Ok (Keeper_turn_slot.Shutdown_reserved_by_other _) ->
        Alcotest.fail "transfer fixture did not own its shutdown reservation"
      | Error error ->
        Alcotest.fail (Keeper_owner_registry.command_error_to_string error))
    (fun () -> f operation_id)
;;

let assert_uncommitted_transfer config ~from_keeper ~to_keeper request =
  (match
     Receipt.load
       config
       ~keeper_name:from_keeper
       ~operator_operation_id:request.Transaction.operator_operation_id
   with
   | Ok None -> ()
   | Ok (Some _) -> Alcotest.fail "shutdown-fenced transfer persisted a receipt"
   | Error detail -> Alcotest.fail detail);
  let source =
    Persistence.load_state_result
      ~base_path:config.Workspace.base_path
      ~keeper_name:from_keeper
    |> require_ok "load shutdown-fenced source"
  in
  let target =
    Persistence.load_state_result
      ~base_path:config.Workspace.base_path
      ~keeper_name:to_keeper
    |> require_ok "load shutdown-fenced target"
  in
  Alcotest.(check int)
    "shutdown fence retains source"
    1
    (Queue.length (State.pending source));
  Alcotest.(check int)
    "shutdown fence leaves target empty"
    0
    (Queue.length (State.pending target))
;;

let test_source_shutdown_fences_transfer_before_receipt () =
  with_transfer_lane
  @@ fun config from_keeper to_keeper _source_meta _target_meta request ->
  with_shutdown_reservation
    ~base_path:config.Workspace.base_path
    ~keeper_name:from_keeper
  @@ fun operation_id ->
  (match Transaction.transfer_pending config ~from_keeper ~to_keeper request with
   | Error
       { cause =
           Transaction.Admission_busy
             (Keeper_turn_slot.Shutdown_requested actual)
       ; reservation_release = None
       }
     when Keeper_shutdown_types.Operation_id.equal actual operation_id -> ()
   | Error error -> Alcotest.fail (Transaction.error_to_string error)
   | Ok _ -> Alcotest.fail "source shutdown fence admitted a transfer");
  assert_uncommitted_transfer config ~from_keeper ~to_keeper request
;;

let test_target_shutdown_fences_transfer_before_source_ack () =
  with_transfer_lane
  @@ fun config from_keeper to_keeper _source_meta _target_meta request ->
  with_shutdown_reservation
    ~base_path:config.Workspace.base_path
    ~keeper_name:to_keeper
  @@ fun operation_id ->
  (match Transaction.transfer_pending config ~from_keeper ~to_keeper request with
   | Error
       { cause = Transaction.Target_transfer_shutdown_reserved actual
       ; reservation_release = Some Keeper_lifecycle_reservation.Released
       }
     when Keeper_shutdown_types.Operation_id.equal actual operation_id -> ()
   | Error error -> Alcotest.fail (Transaction.error_to_string error)
   | Ok _ -> Alcotest.fail "target shutdown fence admitted a transfer");
  assert_uncommitted_transfer config ~from_keeper ~to_keeper request
;;

let test_transfer_projects_outbox_sorts_urgency_and_wakes_target () =
  with_transfer_lane (fun config from_keeper to_keeper _source_meta target_meta request ->
    let base_path = config.Workspace.base_path in
    Keeper_reaction_ledger.record_event_queue_stimulus
      ~base_path
      ~keeper_name:from_keeper
      request.source;
    let low_existing : Queue.stimulus =
      { post_id = "target-existing-low"
      ; urgency = Queue.Low
      ; arrived_at = 0.5
      ; payload = Queue.Bootstrap
      }
    in
    Persistence.update_result ~base_path ~keeper_name:to_keeper (fun pending ->
      Queue.enqueue pending low_existing)
    |> require_ok "seed target low stimulus";
    let target_entry =
      Keeper_registry.For_testing.register ~base_path to_keeper target_meta
    in
    Keeper_wake_flag.set target_entry.fiber_wakeup false;
    let outcome =
      Transaction.transfer_pending config ~from_keeper ~to_keeper request
      |> Result.map_error Transaction.error_to_string
      |> require_ok "commit Transfer_owner with target wake"
    in
    check_applied ~expected_target:Transaction.Enqueued outcome.projection;
    let source_state =
      Persistence.load_state_result ~base_path ~keeper_name:from_keeper
      |> require_ok "load source state after transfer"
    in
    Alcotest.(check int)
      "source transition outbox projected immediately"
      0
      (List.length (State.transition_outbox source_state));
    let target_state =
      Persistence.load_state_result ~base_path ~keeper_name:to_keeper
      |> require_ok "load target state after transfer"
    in
    let target_ids =
      State.pending_selections target_state
      |> List.map (fun (s : State.pending_selection) -> s.source.post_id)
    in
    Alcotest.(check (list string))
      "Immediate transfer inserted ahead of Low pending item"
      [ request.source.post_id; low_existing.post_id ]
      target_ids;
    Alcotest.(check bool)
      "running target lane received wakeup signal"
      true
      (Keeper_wake_flag.get target_entry.fiber_wakeup))
;;

module Fresh = Masc_test_deps.Fresh_process

let single_worker already_committed =
  with_transfer_lane
  @@ fun config from_keeper to_keeper source_meta target_meta request ->
  let env, sw = current_test_context () in
  let mgr = Eio.Stdenv.domain_mgr env in
  let pool = Domain_pool.create ~sw ~domain_count:1 mgr in
  Keeper_event_queue_snapshot_codec.install ~sw mgr;
  Domain_pool_ref.set pool;
  Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
  Executor_pool_ref.For_testing.with_pool (Domain_pool.executor_pool pool) @@ fun () ->
  let occupied, started = Eio.Promise.create () in
  let done_, finish = Eio.Promise.create () in
  let request = {request with operator_operation_id =
      String.make (Safe_ops.json_parse_offload_min_bytes + 1) 'm'} in
  if already_committed then (
    stage_source_ack config ~from_keeper ~to_keeper
      ~source_trace:source_meta.runtime.trace_id ~target_trace:target_meta.runtime.trace_id request;
    (* A previous source ACK skips the initial target read. Force a cold
       large target parse during the guarded destination check. *)
    let path = Keeper_types_profile.keeper_meta_path config to_keeper in
    let content = In_channel.with_open_bin path In_channel.input_all in
    Fs_compat.save_file_atomic path (content ^ String.make Safe_ops.json_parse_offload_min_bytes ' ')
    |> require_ok "force a cold target read");
  let transfer expected =
    let result = Transaction.transfer_pending config ~from_keeper ~to_keeper request
        |> Result.map_error Transaction.error_to_string |> require_ok "transfer with a busy worker" in
    check_applied ~expected_target:expected result.projection
  in
  Eio.Fiber.both
    (fun () ->
      Eio.Promise.await occupied;
      Fun.protect ~finally:(fun () -> Eio.Promise.resolve finish ()) (fun () ->
        transfer Transaction.Enqueued;
        transfer Transaction.Already_present;
        let observe _ =
          Receipt.confirm_if_present config ~keeper_name:from_keeper
            ~operator_operation_id:request.operator_operation_id in
        let attempted = Receipt.with_keeper_lock config ~keeper_name:from_keeper observe
          |> require_ok "occupy disposition writer" in
        Alcotest.(check bool) "busy receipt defers recovery" true (Result.is_error attempted)))
    (fun () -> Domain_pool.submit_cpu ~name:__FUNCTION__ pool (fun () ->
       Eio.Promise.resolve started ();
       Eio.Promise.await done_))
;;

let child =
  { Fresh.all = [false; true]
  ; name = (function false -> "paused-transfer-worker" | true -> "paused-transfer-cold-target")
  ; run = single_worker }


let () =
  Eio_main.run @@ fun env ->
  if not (Fs_compat.has_fs ()) then Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_context.set_env env;
  Eio.Switch.run @@ fun sw ->
  test_switch := Some sw;
  Fresh.run_requested_case child;
  Alcotest.run
    "keeper paused-work transfer transaction"
    [ ( "Transfer_owner"
      , [ Alcotest.test_case
            "commit exact pending move"
            `Quick
            test_transfer_commits_exact_pending_move
        ; Alcotest.test_case "public transfer preserves the private Slack route"
            `Quick (test_operator_transfers_registered_route ~scheduled:false)
        ; Alcotest.test_case "public transfer preserves the private scheduled result destination"
            `Quick (test_operator_transfers_registered_route ~scheduled:true)
        ; Alcotest.test_case "source metadata has another name" `Quick (test_metadata_owner true)
        ; Alcotest.test_case "target metadata has another name" `Quick (test_metadata_owner false)
        ; Alcotest.test_case "reconstruct the whole compact receipt"
            `Quick test_compact_transfer_rechecks_all_fields
        ; Alcotest.test_case "ambiguous saved intent before source ACK" `Quick test_legacy_intent_before_ack
        ; Alcotest.test_case "full transfer keeps signed zero" `Quick test_signed_zero_transfer
        ; Alcotest.test_case "source receipt time mismatch" `Quick test_wrong_transfer_time
        ; Alcotest.test_case "refuse a conflicting target before accepting the transfer"
            `Quick test_new_transfer_checks
        ; Alcotest.test_case "reconfirm the intent after a failed directory sync"
            `Quick test_unconfirmed_intent
        ; Alcotest.test_case "single shared worker occupied during receipt save and replay"
            `Quick (fun () -> Fresh.check child false ~within_s:30.
              ~contract:"a paused transfer cannot wait for a worker awaiting the same intake")
        ; Alcotest.test_case "single shared worker occupied during a cold target replay"
            `Quick (fun () -> Fresh.check child true ~within_s:30.
              ~contract:"an existing source ACK needs no shared worker for its first target write")
        ; Alcotest.test_case
            "preserve source outbox on unavailable target"
            `Quick
            (test_projection_interruption `Target)
        ; Alcotest.test_case
            "target consumption before source projection repair"
            `Quick
            (test_projection_interruption `Ledger)
        ; Alcotest.test_case
            "retired v2 receipt is rejected"
            `Quick
            test_retired_v2_receipt_file_is_rejected
        ; Alcotest.test_case
            "retired receipt directory is not read"
            `Quick
            test_retired_receipt_directory_is_not_read
        ; Alcotest.test_case
            "admission busy has zero mutation"
            `Quick
            test_transfer_busy_has_zero_mutation
        ; Alcotest.test_case
            "unrelated enqueue preserves source incarnation"
            `Quick
            test_unrelated_enqueue_preserves_source_incarnation
        ; Alcotest.test_case
            "stale source incarnation has no effect"
            `Quick
            test_stale_source_incarnation_has_no_receipt_or_target_effect
        ; Alcotest.test_case
            "source shutdown fences transfer before Owner mutation"
            `Quick
            test_source_shutdown_fences_transfer_before_receipt
        ; Alcotest.test_case
            "target shutdown fences transfer before source ACK"
            `Quick
            test_target_shutdown_fences_transfer_before_source_ack
        ; Alcotest.test_case
            "same transfer replay after target consumption has no effect"
            `Quick
            test_replay_after_target_consumption_has_no_second_effect
        ; Alcotest.test_case
            "later identical source transfers as a new incarnation"
            `Quick
            test_later_identical_source_transfers_as_new_incarnation
        ; Alcotest.test_case
            "replay after source ACK projects target"
            `Quick
            test_replay_after_source_ack_projects_target
        ; Alcotest.test_case
            "exact projected replay survives target identity rotation"
            `Quick
            test_exact_projected_replay_survives_target_identity_rotation
        ; Alcotest.test_case
            "transfer projects outbox, sorts urgency, and wakes target"
            `Quick
            test_transfer_projects_outbox_sorts_urgency_and_wakes_target
        ] )
    ]
;;
