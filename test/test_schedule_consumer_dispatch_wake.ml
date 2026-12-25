open Alcotest
open Masc
open Test_schedule_consumer_dispatch_fixture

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

let keeper_wake_payload_with_result_delivery channel =
  match
    Schedule_payload_projection.set_keeper_wake_result_delivery
      ~payload:keeper_wake_payload
      ~channel:(Some channel)
  with
  | Ok payload -> payload
  | Error detail -> fail detail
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
  Masc_test_deps.with_saved_value
    Env_config_keeper.KeeperKeepalive.turn_tick_sec_env "60" (fun () ->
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
  let open Yojson.Safe.Util in
  let row = schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id in
  check string "the schedule reached succeeded" "SUCCEEDED"
    (row |> member "status" |> to_string);
  check bool "a finished one-shot has no next due occurrence" true
    (row |> member "nextDueAt" = `Null);
  let wake = row |> member "lastWake" in
  check string "the wake succeeded" "SUCCEEDED" (wake |> member "status" |> to_string);
  let receipt = wake |> member "dispatchReceipt" in
  check string "receipt kind" "KEEPER_WAKE_ENQUEUED" (receipt |> member "kind" |> to_string);
  check string "receipt occurrence awaits ack" "awaiting_ack"
    (receipt |> member "occurrenceStatus" |> to_string);
  check string "receipt activation is deferred" "deferred"
    (receipt |> member "activationStatus" |> to_string);
  check string "receipt activation reason is typed" "owner_unknown"
    (receipt |> member "activationReason" |> to_string);
  check string "receipt keeper" "schedule-keeper"
    (receipt |> member "keeperName" |> to_string);
  check string "receipt stimulus is the occurrence" occurrence_id
    (receipt |> member "stimulusId" |> to_string);
  let queue_evidence = row |> member "keeperQueueEvidence" in
  check string "the wake is in its Keeper's queue" "MATCHED_PENDING"
    (queue_evidence |> member "status" |> to_string);
  check string "queue evidence keeper" "schedule-keeper"
    (queue_evidence |> member "keeperName" |> to_string);
  check string "queue evidence matched bucket" "pending"
    (queue_evidence |> member "matchedBucket" |> to_string);
  check int "queue evidence pending count" 1
    (queue_evidence |> member "pendingCount" |> to_int)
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
  let row = schedule_row_exn (schedule_page config) ~schedule_id:request.schedule_id in
  check string "the schedule FSM reached succeeded" "SUCCEEDED"
    Yojson.Safe.Util.(row |> member "status" |> to_string);
  match
    Schedule_store.last_wake_for_schedule_instance
      (Schedule_store.read_state config)
      ~schedule_instance_id:request.schedule_instance_id
      ~schedule_id:request.schedule_id
  with
  | Some { detail = Some detail; _ } ->
    (match Schedule_dispatch_receipt.dispatch_receipt_of_detail detail with
     | Ok (Schedule_dispatch_receipt.Keeper_wake_enqueued { result_delivery_policy; _ }) ->
       check bool "dispatch receipt preserves routed result policy" true
         (result_delivery_policy
          = Schedule_dispatch_receipt.Keeper_wake_result_delivery_reply_to_origin)
     | Ok
         ( Schedule_dispatch_receipt.Lane_act_handed_over _
         | Schedule_dispatch_receipt.Keeper_receipt_delivered _
         | Schedule_dispatch_receipt.Patchbay_tick_emitted _ ) ->
       fail "expected the receipt of an enqueued wake"
     | Error detail -> fail detail)
  | Some { detail = None; _ } | None -> fail "the routed wake kept no receipt"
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

let suites =
  [ ( "wakes"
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
      ; test_case "a new schedule occurrence must be fresh" `Quick
            test_ordinary_admission_requires_a_fresh_occurrence
      ; test_case "an unstarted owner accepts the occurrence once"
            `Quick
            test_unstarted_owner_accepts_the_occurrence_once
      ; test_case "an interval wake to an unstarted owner holds the next occurrence"
            `Quick test_interval_wake_to_unstarted_owner_holds_the_next_occurrence
      ; test_case "a scheduled wake received during a turn survives its finish"
            `Quick test_wake_received_during_a_turn_survives_its_finish
      ; test_case "due wake bypasses proactive policy" `Quick
            test_due_schedule_wakes_live_keeper_with_proactive_disabled
      ; test_case "keeper wake rejects invalid keeper name" `Quick
            test_keeper_wake_consumer_rejects_invalid_keeper_name
      ; test_case "keeper wake receipt decoder rejects noncanonical shapes"
            `Quick
            test_keeper_wake_receipt_decoder_rejects_noncanonical_shapes
      ] )
  ]
