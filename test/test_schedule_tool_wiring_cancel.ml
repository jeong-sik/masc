open Alcotest
open Masc
open Test_schedule_tool_wiring_fixture

(* The analyst's cancel of a wake that had already fired said only "only
   scheduled or due requests can be cancelled", which left the question it
   was asked -- what state is it in -- unanswered. *)
let test_cancel_refusal_says_the_state_and_the_last_wake () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-already-fired" in
  let request =
    create_service_exn config ~schedule_id ~due_at:200.0
      ~payload:(keeper_wake_payload "fire once") ()
  in
  let store_ok label = function
    | Ok value -> value
    | Error err -> fail (label ^ ": " ^ Schedule_store.store_error_to_string err)
  in
  ignore (store_ok "refresh" (Schedule_store.refresh_due config ~now:200.0
    ~retention_days:Schedule_store.terminal_schedule_retention_days));
  let started = store_ok "start"
      (Schedule_store.start_due_candidate config ~now:201.0 ~candidate:request) in
  ignore (store_ok "accept"
    (Schedule_store.accept_running config ~now:202.0 ~attempt:started.attempt ()));
  let refused =
    dispatch_exn config Tool_schemas_schedule.Cancel_request
      (`Assoc
        [ "schedule_id", `String schedule_id
        ; "reason", `String "no longer needed"
        ])
  in
  check_refusal "a fired schedule is not cancelled"
    Schedule_contract_values.Refusal_transition_refused refused;
  let open Yojson.Safe.Util in
  let data = Tool_result.data refused in
  check string "current status" "succeeded" (data |> member "current_status" |> to_string);
  check string "attempted transition" "cancel" (data |> member "attempted" |> to_string);
  check string "last wake result" "succeeded"
    (data |> member "last_wake" |> member "status" |> to_string);
  check bool "the sentence names the status too" true
    (String_util.contains_substring (Tool_result.message refused) "is succeeded")
;;

(* A Keeper changes the schedules it made and the ones that wake it -- the
   rows owner=self lists for it -- and no others. *)
let test_a_keeper_cannot_cancel_another_keepers_schedule () =
  with_config
  @@ fun config ->
  let schedule_id = "sched-owned-by-a" in
  let created =
    dispatch_exn ~caller:(Tool_schedule.Named_caller "keeper-a") config
      Tool_schemas_schedule.Create_request
      (wake_args
         ~extra:[ "due_in_sec", `Int 60; "schedule_id", `String schedule_id ]
         ())
  in
  check bool "keeper-a creates" true (Tool_result.is_success created);
  let other = Tool_schedule.Named_caller "keeper-b" in
  check_refusal "keeper-b cancels keeper-a's schedule"
    Schedule_contract_values.Refusal_not_schedule_owner
    (dispatch_exn ~caller:other config Tool_schemas_schedule.Cancel_request
       (`Assoc
         [ "schedule_id", `String schedule_id
         ; "reason", `String "mine now"
         ]));
  check_refusal "keeper-b updates keeper-a's schedule"
    Schedule_contract_values.Refusal_not_schedule_owner
    (dispatch_exn ~caller:other config Tool_schemas_schedule.Update_request
       (wake_args
          ~extra:[ "due_in_sec", `Int 120
                 ; "schedule_id", `String schedule_id
                 ; "recurrence_kind", `String "one_shot" ]
          ()));
  let stored = stored_schedule config schedule_id in
  check bool "the schedule is still scheduled" true
    (stored.Schedule_domain.status = Schedule_domain.Scheduled);
  check string "the scheduler is unchanged" "keeper-a" stored.Schedule_domain.scheduled_by.Schedule_domain.id;
  (* The wake target is the other side owner=self reads. *)
  check bool "the woken keeper may cancel" true
    (Tool_result.is_success
       (dispatch_exn ~caller:(Tool_schedule.Named_caller "schedule-keeper") config
          Tool_schemas_schedule.Cancel_request
          (`Assoc [ "schedule_id", `String schedule_id; "reason", `String "not needed" ])))
;;

let test_locked_cancel_refuses_a_former_recipient_before_withdrawal () =
  with_config @@ fun config ->
  let schedule_id = "cancel-retargeted-owner" in
  let creator = Tool_schedule.Named_caller "scheduler-agent" in
  register_wake_target config "replacement-keeper";
  ignore (dispatch_exn ~caller:creator config Tool_schemas_schedule.Create_request
    (create_args ~schedule_id ()) : Tool_result.result);
  let observed = stored_schedule config schedule_id in
  check (option string) "original recipient" (Some "schedule-keeper")
    (Schedule_payload_projection.wake_keeper_name observed);
  let changed = dispatch_exn ~caller:creator config Tool_schemas_schedule.Update_request
      (`Assoc [ "schedule_id", `String schedule_id
              ; "keeper_name", `String "replacement-keeper"
              ; "message", `String "retargeted" ]) in
  check bool "retarget commits" true (Tool_result.is_success changed);
  let before = Schedule_store.read_state config in
  let withdrawals = ref 0 in
  let withdraw request _cancellation =
    incr withdrawals;
    check (option string) "withdrawal sees the current target" (Some "replacement-keeper")
      (Schedule_payload_projection.wake_keeper_name request);
    Ok () in
  let cancel name = Schedule_service.cancel config
      ~authority:(Schedule_store.Named_authority
        { name; wake_keeper_name = Schedule_payload_projection.wake_keeper_name })
      ~schedule_id ~cancelled_by:(automated name) ~reason:"no longer needed"
      ~withdraw_queued_wakes:withdraw in
  (match cancel "schedule-keeper" with
   | Error (Schedule_service.Store_error (Schedule_store.Not_schedule_owner
       { caller; scheduled_by_id; wake_target; schedule_id = refused_id })) ->
     check string "refused schedule" schedule_id refused_id;
     check string "former recipient" "schedule-keeper" caller;
     check string "current scheduler" "scheduler-agent" scheduled_by_id;
     check (option string) "current target" (Some "replacement-keeper") wake_target
   | Error err -> fail (Schedule_service.service_error_to_string err)
   | Ok _ -> fail "former recipient cancelled the retargeted row");
  check int "unauthorized cancel never calls withdrawal" 0 !withdrawals;
  check int "unauthorized cancel never writes the ledger" before.version
    (Schedule_store.read_state config).version;
  (match cancel "scheduler-agent" with
   | Ok request -> check bool "creator cancels" true (request.status = Schedule_domain.Cancelled)
   | Error err -> fail (Schedule_service.service_error_to_string err));
  check int "authorized creator withdraws once" 1 !withdrawals
;;

(* Compose the public schedule tools with real durable queue transitions.
   Queue seeds represent accepted occurrences, not model/runtime execution. *)
let f1_ok label = function
  | Ok value -> value
  | Error detail -> failf "%s: %s" label detail
;;

let f1_state config keeper_name =
  Keeper_event_queue_persistence.load_state_result
    ~base_path:config.Workspace.base_path ~keeper_name |> f1_ok "read queue"
;;

let f1_seed config keeper_name schedule_id occurrence =
  let occurrence_id = "f1-" ^ occurrence in
  let source : Keeper_event_queue.stimulus =
    { post_id = occurrence_id; urgency = Keeper_event_queue.Normal
    ; arrived_at = 1.0
    ; payload = Schedule_due
        { schedule_id; schedule_instance_id = "instance-" ^ occurrence
        ; occurrence_id; due_at = 1.0; payload_digest = "f1-digest"
        ; title = None; message = "old occurrence"; result_delivery = None }
    }
  in
  Keeper_event_queue_persistence.update_result
    ~base_path:config.Workspace.base_path ~keeper_name
    (fun pending -> Keeper_event_queue.enqueue pending source)
  |> f1_ok "seed accepted occurrence";
  source
;;

let f1_create config schedule_id =
  check bool "public create succeeds" true
    (Tool_result.is_success
       (dispatch_exn config Tool_schemas_schedule.Create_request
          (create_args ~schedule_id ())));
  stored_schedule config schedule_id
;;

let f1_cancel config schedule_id =
  dispatch_exn config Tool_schemas_schedule.Cancel_request
    (`Assoc [ "schedule_id", `String schedule_id; "reason", `String "withdraw old work" ])
;;

let check_f1_refusal config schedule_id ~stage ~reason ?keeper_name ?directory_entry () =
  let result = f1_cancel config schedule_id in
  check bool "cancel refused" false (Tool_result.is_success result);
  let data = Tool_result.data result in
  let open Yojson.Safe.Util in
  check string "typed withdrawal failure" "queued_wake_withdrawal_failed"
    (data |> member "error_kind" |> to_string);
  check string "schedule named in the refusal" schedule_id
    (data |> member "schedule_id" |> to_string);
  let withdrawal = member "withdrawal" data in
  check string "failed stage" stage (withdrawal |> member "stage" |> to_string);
  check string "failed operation" reason (withdrawal |> member "reason" |> to_string);
  check (option string) "valid Keeper name" keeper_name
    (withdrawal |> member "keeper_name" |> to_string_option);
  check (option string) "directory entry" directory_entry
    (withdrawal |> member "directory_entry" |> to_string_option)
;;

let f1_empty config keeper_name =
  check int (keeper_name ^ " has no pending work") 0
    (f1_state config keeper_name |> Keeper_event_queue_state.pending |> Keeper_event_queue.length)
;;

let f1_transfer_commit config ~from_keeper ~to_keeper source operation_id =
  let selection =
    f1_state config from_keeper |> Keeper_event_queue_state.pending_selections
    |> List.find (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal source selection.source)
  in
  let meta = match Keeper_meta_store.read_meta config to_keeper with
    | Ok (Some meta) -> meta
    | Ok None -> fail "missing transfer target metadata"
    | Error detail -> fail detail
  in
  let transfer : Keeper_event_queue_persistence.accepted_transfer =
    { source; source_incarnation = selection.admitted_revision
    ; operator_operation_id = operation_id; from_keeper; to_keeper
    ; target_trace_id = meta.runtime.trace_id }
  in
  Keeper_event_queue_persistence.transfer_pending_accepted_result
    ~base_path:config.Workspace.base_path ~keeper_name:from_keeper
    ~applied_at:2.0 ~transfer () |> f1_ok "commit transfer outbox" |> ignore;
  transfer
;;

let f1_recover config keeper_name =
  match Keeper_event_queue_recovery.project_owner_result
          ~base_path:config.Workspace.base_path ~keeper_name with
  | Ok Keeper_event_queue_recovery.Transition_converged -> ()
  | Ok _ -> fail "expected transfer recovery convergence"
  | Error error -> fail (Keeper_event_queue_recovery.projection_error_to_string error)
;;

let test_cancel_finds_old_target_and_all_instances () =
  with_config @@ fun config ->
  let schedule_id = "f1-old-target" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  let meta = match Keeper_meta_store.read_meta config "schedule-keeper" with
    | Ok (Some meta) -> meta | _ -> fail "missing old owner metadata" in
  Keeper_meta_store.replace_snapshot config { meta with paused = true }
  |> f1_ok "pause old owner";
  (* More accepted instances than the retained terminal-wake history bound.
     None is found through ledger wake history or live registry registration. *)
  for n = 0 to Schedule_store.terminal_wakes_retained_per_schedule do
    ignore (f1_seed config "schedule-keeper" schedule_id (string_of_int n)
            : Keeper_event_queue.stimulus)
  done;
  let unrelated = f1_seed config "schedule-keeper" "another-public-id" "unrelated" in
  register_wake_target config "replacement-keeper";
  check bool "public retarget succeeds" true
    (Tool_result.is_success (dispatch_exn config Tool_schemas_schedule.Update_request
       (`Assoc [ "schedule_id", `String schedule_id
               ; "keeper_name", `String "replacement-keeper"; "message", `String "new target" ])));
  check bool "old owner is absent from live registry" true
    (Option.is_none (Keeper_registry.get ~base_path:config.Workspace.base_path "schedule-keeper"));
  check bool "public cancellation succeeds" true (Tool_result.is_success (f1_cancel config schedule_id));
  check bool "only the unrelated public schedule survives" true
    (f1_state config "schedule-keeper" |> Keeper_event_queue_state.pending
     |> Keeper_event_queue.to_list = [unrelated]);
  f1_empty config "replacement-keeper";
  check bool "cancelled ledger follows withdrawal" true
    ((stored_schedule config schedule_id).status = Schedule_domain.Cancelled)
;;

let test_cancel_keeper_to_lane_still_withdraws () =
  with_config @@ fun config ->
  let schedule_id = "f1-keeper-to-lane" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  ignore (f1_seed config "schedule-keeper" schedule_id "before-lane" : Keeper_event_queue.stimulus);
  check bool "public Keeper-to-Lane update succeeds" true
    (Tool_result.is_success (dispatch_exn config Tool_schemas_schedule.Update_lane_act_request
       (`Assoc [ "schedule_id", `String schedule_id; "installation_id", `String "operator-quiz"
               ; "action", `Assoc [ "kind", `String "compose" ] ])));
  check bool "Lane definition cancels" true (Tool_result.is_success (f1_cancel config schedule_id));
  f1_empty config "schedule-keeper"
;;

let test_cancel_refuses_outbox_then_recovers_multihop () =
  with_config ~strict_executor:true @@ fun config ->
  let schedule_id = "f1-multi-hop" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  register_wake_target config "transfer-middle";
  register_wake_target config "transfer-final";
  let source = f1_seed config "schedule-keeper" schedule_id "transferred" in
  ignore (f1_transfer_commit config ~from_keeper:"schedule-keeper"
      ~to_keeper:"transfer-middle" source "first-hop"
      : Keeper_event_queue_persistence.accepted_transfer);
  check_f1_refusal config schedule_id ~stage:"inspect" ~reason:"transfer_pending"
    ~keeper_name:"schedule-keeper" ();
  check bool "refused cancellation preserves active definition" true
    ((stored_schedule config schedule_id).status = Schedule_domain.Scheduled);
  f1_recover config "schedule-keeper";
  ignore (f1_transfer_commit config ~from_keeper:"transfer-middle"
      ~to_keeper:"transfer-final" source "second-hop"
      : Keeper_event_queue_persistence.accepted_transfer);
  check_f1_refusal config schedule_id ~stage:"inspect" ~reason:"transfer_pending"
    ~keeper_name:"transfer-middle" ();
  f1_recover config "transfer-middle";
  check bool "cancel after both recoveries succeeds" true
    (Tool_result.is_success (f1_cancel config schedule_id));
  List.iter (f1_empty config) [ "schedule-keeper"; "transfer-middle"; "transfer-final" ]
;;

let f1_snapshot config keeper_name =
  Filename.concat
    (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path:config.Workspace.base_path) keeper_name)
    Keeper_event_queue_persistence.snapshot_filename
;;

let test_cancel_strict_read_error_preserves_pending () =
  with_config @@ fun config ->
  let schedule_id = "f1-corrupt-owner" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  ignore (f1_seed config "schedule-keeper" schedule_id "valid" : Keeper_event_queue.stimulus);
  ignore (f1_seed config "z-corrupt-owner" "unrelated" "corrupt" : Keeper_event_queue.stimulus);
  let snapshot = f1_snapshot config "z-corrupt-owner" in
  Out_channel.with_open_bin snapshot (fun channel -> output_string channel "invalid queue");
  check_f1_refusal config schedule_id ~stage:"inspect" ~reason:"queue_unreadable"
    ~keeper_name:"z-corrupt-owner" ();
  check int "preflight failure preserves pending work" 1
    (f1_state config "schedule-keeper" |> Keeper_event_queue_state.pending |> Keeper_event_queue.length);
  check bool "ledger remains active" true
    ((stored_schedule config schedule_id).status = Schedule_domain.Scheduled)
;;

let test_cancel_discovery_error_is_not_empty_success () =
  with_config @@ fun config ->
  let schedule_id = "f1-discovery" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  let root = Common.keepers_runtime_dir_of_base ~base_path:config.Workspace.base_path in
  Fs_compat.remove_tree root;
  Out_channel.with_open_bin root (fun channel -> output_string channel "not a directory");
  check_f1_refusal config schedule_id ~stage:"discover" ~reason:"discovery_unavailable" ();
  check bool "discovery refusal preserves definition" true
    ((stored_schedule config schedule_id).status = Schedule_domain.Scheduled)
;;

let test_cancel_names_invalid_queue_directory () =
  with_config @@ fun config ->
  let schedule_id = "f1-invalid-queue-directory" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  ignore (f1_seed config "schedule-keeper" schedule_id "valid" : Keeper_event_queue.stimulus);
  let entry = "not a keeper" in
  let snapshot = f1_snapshot config entry in
  Unix.mkdir (Filename.dirname snapshot) 0o700;
  Out_channel.with_open_bin snapshot (fun channel -> output_string channel "observed durable file");
  check_f1_refusal config schedule_id ~stage:"discover" ~reason:"invalid_keeper_directory"
    ~directory_entry:entry ();
  check int "unknown queue ownership preserves known pending work" 1
    (f1_state config "schedule-keeper" |> Keeper_event_queue_state.pending |> Keeper_event_queue.length);
  check bool "unrecognized queue directory leaves the schedule active" true
    ((stored_schedule config schedule_id).status = Schedule_domain.Scheduled)
;;

let test_cancel_partial_withdrawal_does_not_claim_rollback () =
  with_config @@ fun config ->
  let schedule_id = "f1-partial" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  ignore (f1_seed config "a-first-owner" schedule_id "first" : Keeper_event_queue.stimulus);
  ignore (f1_seed config "z-last-owner" schedule_id "last" : Keeper_event_queue.stimulus);
  let injected = ref false in
  Keeper_event_queue_persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ ->
    if not !injected then (
      injected := true;
      Out_channel.with_open_bin (f1_snapshot config "z-last-owner")
        (fun channel -> output_string channel "injected read failure after first withdrawal")));
  Fun.protect
    ~finally:(fun () -> Keeper_event_queue_persistence.install_state_change_observer (fun ~base_path:_ ~keeper_name:_ -> ()))
    (fun () ->
       check_f1_refusal config schedule_id ~stage:"withdraw" ~reason:"withdrawal_failed"
         ~keeper_name:"z-last-owner" ());
  check bool "fault was injected after the first durable change" true !injected;
  f1_empty config "a-first-owner";
  check bool "schedule ledger remains active after partial failure" true
    ((stored_schedule config schedule_id).status = Schedule_domain.Scheduled);
  check bool "first withdrawal retains a canonical disposition" true
    (Option.is_some (f1_state config "a-first-owner" |> Keeper_event_queue_state.last_transition))
;;

let test_cancel_ledger_write_failure_retains_withdrawal () =
  with_config @@ fun config ->
  let schedule_id = "f1-ledger-write-failure" in
  ignore (f1_create config schedule_id : Schedule_domain.schedule_request);
  ignore (f1_seed config "schedule-keeper" schedule_id "before-write" : Keeper_event_queue.stimulus);
  let primary = Filename.concat (Workspace_utils.masc_dir config) "schedules.json" in
  let before = Workspace_core.read_text config primary in
  let staging = Masc_test_deps.write_stage primary in
  Unix.mkdir staging 0o755;
  Fun.protect ~finally:(fun () -> Unix.rmdir staging) (fun () ->
    check bool "ledger publication failure returns failure" false
      (Tool_result.is_success (f1_cancel config schedule_id)));
  f1_empty config "schedule-keeper";
  check string "failed publication preserves the active ledger" before
    (Workspace_core.read_text config primary);
  check bool "retry converges without restoring old work" true
    (Tool_result.is_success (f1_cancel config schedule_id))
;;

let suites =
  [ ( "cancel"
    , [ test_case "cancel ledger write failure retains withdrawal" `Quick test_cancel_ledger_write_failure_retains_withdrawal
      ; test_case "cancel finds old target and all instances" `Quick test_cancel_finds_old_target_and_all_instances
      ; test_case "Keeper-to-Lane cancellation withdraws old wakes" `Quick test_cancel_keeper_to_lane_still_withdraws
      ; test_case "unfinished transfer refuses cancel then recovers multi-hop" `Quick test_cancel_refuses_outbox_then_recovers_multihop
      ; test_case "cancel refuses corrupt durable owner" `Quick test_cancel_strict_read_error_preserves_pending
      ; test_case "cancel refuses discovery failure" `Quick test_cancel_discovery_error_is_not_empty_success
      ; test_case "cancel names the invalid queue directory" `Quick test_cancel_names_invalid_queue_directory
      ; test_case "partial cancel preserves durable effects and reports failure" `Quick test_cancel_partial_withdrawal_does_not_claim_rollback
      ; test_case "cancel refusal says the state and the last wake" `Quick
            test_cancel_refusal_says_the_state_and_the_last_wake
      ; test_case "a keeper cannot cancel another keeper's schedule" `Quick
            test_a_keeper_cannot_cancel_another_keepers_schedule
      ; test_case "locked cancel refuses a former recipient before withdrawal" `Quick
            test_locked_cancel_refuses_a_former_recipient_before_withdrawal
      ] )
  ]
