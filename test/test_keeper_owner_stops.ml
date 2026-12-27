open Alcotest
open Masc
open Test_keeper_owner_fixture

module Chat_operation = Keeper_owner.Chat_operation

let test_an_interrupt_ends_a_turn_waiting_on_its_own_owner () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let owner =
    start_owner_with_executor_ready
      ~operation_ready:(fun ~keeper_name:_ -> true)
      ~sw
      ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
      ~operation_executor:None
      ~keeper_name:"interrupt-waiting-turn"
      ~initial_meta:(Some (make_meta "interrupt-waiting-turn"))
      ()
    |> owner_ok
  in
  let waiting, wait_started = Eio.Promise.create () in
  let turn = ref None in
  (match
     Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
       Eio.Fiber.both
         (fun () ->
            turn
            := Some
                 (Keeper_owner.run_autonomous_turn owner (fun () ->
                    Eio.Promise.resolve wait_started ();
                    ignore (Keeper_owner.await_idle_after_shutdown owner))))
         (fun () ->
            Eio.Promise.await waiting;
            match Keeper_owner.turn_in_flight owner with
            | None -> fail "the turn took the slot without publishing a token to aim at"
            | Some in_flight ->
              ignore
                (Keeper_owner.pause_and_interrupt
                   owner
                   (Keeper_turn_slot.Observed_turn { interrupt_token = in_flight.interrupt_token })));
       Ok ())
   with
   | Ok () -> ()
   | Error `Timeout -> fail "the interrupt did not end a turn waiting on its own owner");
  (match !turn with
   | Some (Ok `Interrupted) -> ()
   | Some (Ok (`Ran ())) -> fail "the turn finished on its own; the wait under test did not happen"
   | Some (Ok (`Busy _)) -> fail "the owner never admitted the turn"
   | Some (Error _) -> fail "the owner refused the turn"
   | None -> fail "the turn produced no outcome");
  check bool "the slot is free again" true (Option.is_none (Keeper_owner.turn_in_flight owner))
;;

(* The tool call that starts a Keeper has a span, and the Owner lives on after
   it. A turn the Owner runs later opens a trace of its own. *)
let test_a_turn_is_not_in_the_trace_that_started_its_owner () =
  let enabled value =
    Config_boot_overrides.set_typed
      Env_config_runtime.Otel.enabled_env
      (Config_boot_overrides.Bool value);
    Otel_config.load ()
  in
  enabled true;
  Fun.protect ~finally:(fun () -> enabled false) @@ fun () ->
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let started_in, owner =
    Otel_spans.with_span ~name:"start" (fun _ ->
      let owner =
        start_owner ~sw
          ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
          ~keeper_name:"own-trace" ~initial_meta:(Some (make_meta "own-trace"))
        |> owner_ok
      in
      Otel_spans.current_trace_id (), owner)
  in
  check bool "the Owner started in a span" true (Option.is_some started_in);
  match owner_ok (Keeper_owner.run_autonomous_turn owner Otel_spans.current_trace_id) with
  | `Ran trace -> check (option string) "the turn starts with no span" None trace
  | `Busy _ -> fail "the owner never admitted the turn"
  | `Interrupted -> fail "nobody interrupted the turn"
;;

(* A cancelled caller leaves an answer that waits for the child, and not only
   for the command above. [begin_stopping] commits the stop, stops the running
   child and answers when that child ends. The child below ends only when the
   case releases it, so a caller held until the answer cannot leave first. The
   child is released before any verdict, so a held caller fails the case instead
   of hanging it. *)
let test_a_cancelled_caller_leaves_a_stop_that_waits_for_the_child () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"cancel-while-stopping"
         ~initial_meta:(Some (make_meta "cancel-while-stopping")))
  in
  let child_started, resolve_child_started = Eio.Promise.create () in
  let release_child, resolve_release_child = Eio.Promise.create () in
  let turn_done, resolve_turn_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    ignore
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         Eio.Promise.resolve resolve_child_started ();
         (* The stop fails the child switch; only the case ends this child. *)
         Eio.Cancel.protect (fun () -> Eio.Promise.await release_child)));
    Eio.Promise.resolve resolve_turn_done ());
  Eio.Promise.await child_started;
  let cancel_context, resolve_cancel_context = Eio.Promise.create () in
  let caller_left, resolve_caller_left = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    (try
       Eio.Cancel.sub (fun context ->
         Eio.Promise.resolve resolve_cancel_context context;
         ignore (Keeper_owner.begin_stopping owner))
     with
     | Eio.Cancel.Cancelled _ -> ());
    Eio.Promise.resolve resolve_caller_left ());
  let context = Eio.Promise.await cancel_context in
  let left =
    Eio.Time.with_timeout clock turn_unwind_budget_s (fun () ->
      (* The owner commits the stop in the step that parks the answer. *)
      while not (Keeper_owner.projection owner).stopping do
        Eio.Time.sleep clock 0.001
      done;
      Eio.Cancel.cancel context (Failure "cancel while the stop waits for the child");
      Eio.Promise.await caller_left;
      Ok ())
  in
  Eio.Promise.resolve resolve_release_child ();
  (match left with
   | Ok () -> ()
   | Error `Timeout -> fail "a caller of a stop waiting for the child could not leave");
  Eio.Promise.await turn_done;
  check bool "the slot is free again" true (Option.is_none (Keeper_owner.turn_in_flight owner))
;;

let test_operation_executor_claims_latest_input_and_drains_fifo () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let executor_started, resolve_executor_started = Eio.Promise.create () in
  let allow_first_claim, resolve_first_claim = Eio.Promise.create () in
  let seen_inputs = ref [] in
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    if !execution_count = 1
    then (
      Eio.Promise.resolve resolve_executor_started ();
      Eio.Promise.await allow_first_claim);
    match claim () with
    | Error error ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Keeper_owner_error.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.No_queued_operation
        ; detail = "missing FIFO head"
        ; issue = None; outcome_ref = None
        }
    | Ok (Some (operation : Chat_operation.t)) ->
      seen_inputs := operation.input :: !seen_inputs;
      Keeper_operation_runner.Operation_succeeded
        { outcome_ref =
            "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
        }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operation-executor"
         ~initial_meta:(Some (make_meta "operation-executor"))
         ())
  in
  let first_id = operation_id "kmsg-operation-executor-first" in
  let second_id = operation_id "kmsg-operation-executor-second" in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id:first_id
          ~source:operation_source
          ~input:(operation_input "stale")));
  Eio.Promise.await executor_started;
  ignore
    (owner_ok
       (Keeper_owner.edit_queued_operation
          owner
          ~operation_id:first_id
          ~input:(operation_input "latest")));
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id:second_id
          ~source:operation_source
          ~input:(operation_input "second")));
  Eio.Promise.resolve resolve_first_claim ();
  let first = await_terminal owner first_id 1_000 in
  let second = await_terminal owner second_id 1_000 in
  (match first.state, second.state with
   | Chat_operation.Succeeded _, Chat_operation.Succeeded _ -> ()
   | _ -> fail "Owner executor did not terminalize both FIFO operations");
  check
    (list (option json))
    "claim observes edited input and then the next FIFO body"
    [ Some (operation_input "latest"); Some (operation_input "second") ]
    (List.rev !seen_inputs);
  check int "one child drains one operation at a time" 2 !execution_count
;;

let test_batch_member_interrupt_before_wire_binding ~interactive () =
  Eio_main.run @@ fun _ -> Eio.Switch.run @@ fun sw ->
  let before_claim, mark_before_claim = Eio.Promise.create () in
  let release, release_claim = Eio.Promise.create () in
  let started = Eio.Stream.create 2 in
  let first_claim = ref true in
  let execute ~sw:_ ~keeper_name:_ ~claim =
    if !first_claim then (first_claim := false; Eio.Promise.resolve mark_before_claim (); Eio.Promise.await release);
    let operation = match owner_ok (claim ()) with Some operation -> operation | None -> fail "no queued operation" in
    (* Deliberately publish no Run_started/Batch_bound wire event. The only
       authority available to interruption is the durable membership. *)
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Eio.Fiber.await_cancel () in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ())}
    ~operation_executor:(Some execute) ~keeper_name:"member-interrupt"
    ~initial_meta:(Some (make_meta "member-interrupt")) ()) in
  let thread_id = "keeper:member-interrupt" in
  let continuation_channel = match Keeper_continuation_channel.dashboard ~thread_id with
    | Ok channel -> channel | Error detail -> fail detail in
  let source = match Keeper_chat_operation_payload.source_to_json ~submitted_by:"alice" ~thread_id
      ~continuation_channel ~surface:Surface_ref.Agent ~channel:"" ~channel_user_id:""
      ~channel_user_name:"" ~channel_workspace_id:"" ~conversation_id:None ~external_message_id:None
      ~workspace_id:None ~extra_mentions:[] ~sender_keeper:None
      ~user_row_origin:Keeper_chat_store.Needs_append with
    | Ok source -> source | Error detail -> fail detail in
  let input message = Keeper_chat_operation_payload.input_to_json ~message ~user_blocks:[]
    ~turn_instructions:None ~surface_context:None ~attachments:[] in
  let leader = operation_id "member-interrupt-leader" and follower = operation_id "member-interrupt-follower"
  and next = operation_id "member-interrupt-next" in
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:leader ~source ~input:(input "first")));
  Eio.Promise.await before_claim;
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:follower ~source ~input:(input "second")));
  Eio.Promise.resolve release_claim ();
  check bool "shared owner started" true (Chat_operation.Operation_id.equal leader (Eio.Stream.take started));
  if interactive then (
    let _, receipt = owner_ok (Keeper_owner.submit_interactive_operation owner ~operation_id:next ~source ~input:(input "next")
      ~intent:{control_token = Keeper_owner.chat_control_token owner; target = Some (Direct_operation follower)}) in
    check bool "interactive follower signal resolves durable owner" true
      (receipt.interrupt = Some Keeper_turn_slot.Operation_interrupt_signalled))
  else (
    let receipt, _ = owner_ok (Keeper_owner.pause_and_interrupt owner (Direct_operation follower)) in
    (match receipt with Keeper_turn_slot.Interrupt_result Operation_interrupt_signalled -> () | _ -> fail "follower Esc did not stop shared owner"));
  List.iter (fun id -> ignore (await_terminal owner id 1_000)) [leader; follower];
  if not interactive then (
    ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:next ~source ~input:(input "next"))));
  check bool "independent successor started" true (Chat_operation.Operation_id.equal next (Eio.Stream.take started));
  let token = Keeper_owner.chat_control_token owner in
  let stale, after = owner_ok (Keeper_owner.pause_and_interrupt owner (Direct_operation follower)) in
  (match stale with Keeper_turn_slot.Interrupt_result (Operation_not_current _) -> () | _ -> fail "settled member interrupted another execution");
  check string "stale member does not change control authority" token after;
  check bool "successor remains unpaused" false (Option.get (Keeper_owner.projection owner).meta).paused;
  ignore (owner_ok (Keeper_owner.pause_and_interrupt owner (Direct_operation next)));
  ignore (await_terminal owner next 1_000)
;;

let test_operation_executor_exception_is_terminal_and_next_runs () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let execution_count = ref 0 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    incr execution_count;
    match claim () with
    | Error error ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Keeper_owner_error.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None -> failwith "missing FIFO head"
    | Ok (Some (operation : Chat_operation.t)) ->
      if !execution_count = 1
      then failwith "synthetic child exception"
      else
        Keeper_operation_runner.Operation_succeeded
          { outcome_ref =
              "turn:" ^ Chat_operation.Operation_id.to_string operation.operation_id
          }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operation-exception"
         ~initial_meta:(Some (make_meta "operation-exception"))
         ())
  in
  let first_id = operation_id "kmsg-operation-exception-first" in
  let second_id = operation_id "kmsg-operation-exception-second" in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id:first_id
          ~source:operation_source
          ~input:(operation_input "first")));
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id:second_id
          ~source:operation_source
          ~input:(operation_input "second")));
  let first = await_terminal owner first_id 1_000 in
  let second = await_terminal owner second_id 1_000 in
  (match first.state with
   | Chat_operation.Failed { failure = { kind; detail; _ }; _ } ->
     check string
       "exception failure kind"
       "Turn_exception"
       (Chat_operation.failure_kind_to_string kind);
     check bool "exception detail is retained" true (String.length detail > 0)
   | _ -> fail "child exception did not fail the first operation");
  (match second.state with
   | Chat_operation.Succeeded _ -> ()
   | _ -> fail "child exception stopped the Owner FIFO drain");
  check int "child exception does not stop the actor" 2 !execution_count
;;

(* A release callback runs after the executor returned. Exercise both the
   row read back from the store and the settlement the connector receives. *)
let test_returned_effect_survives_teardown () =
  let module Runner = Keeper_operation_runner in
  let module C = Connector_laws in
  Eio_main.run @@ fun _env ->
  let exercise name signal kind reported expected =
    Eio.Switch.run @@ fun sw ->
    let settled, notify = Eio.Promise.create () in
    let on_execution_settled ~keeper_name:_ ~claimed_operation_id:_ ~operations ~execution =
      Eio.Promise.resolve notify (operations, execution)
    in
    let outcome_ref = Some (Ids.Turn_ref.to_string (Ids.Turn_ref.make ~trace_id:name ~absolute_turn:1)) in
    let operation_executor ~sw:child ~keeper_name:_ ~claim =
      (match owner_ok (claim ()) with
       | None -> fail "the executor needs its own row"
       | Some _ -> ());
      Eio.Switch.on_release child (fun () -> raise signal);
      Runner.Operation_failed
        { kind = Chat_operation.Turn_exception; issue = reported; outcome_ref
        ; detail = "runner failed before its switch closed" }
    in
    let owner =
      owner_ok
        (start_owner_with_executor ~sw ~on_execution_settled
           ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
           ~operation_executor:(Some operation_executor) ~keeper_name:name
           ~initial_meta:(Some (make_meta name)) ())
    in
    let id = operation_id ("kmsg-" ^ name) in
    ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:id
      ~source:operation_source ~input:(operation_input "run")));
    let projected = Eio.Promise.await settled in
    match projected, owner_ok (Keeper_owner.exact_operation owner id) with
    | ([{ Chat_operation.state = Chat_operation.Failed { failure = batch; _ }; _ }],
       Runner.Operation_failed accepted),
      Some { state = Chat_operation.Failed { failure; _ }; _ } ->
      check bool "the connector receives the accepted failure" true
        (failure = accepted && batch = accepted);
      check bool "the stop determines the failure kind" true (failure.kind = kind);
      check (option string) "the runner's turn survives" outcome_ref failure.outcome_ref;
      check bool "keep only effect evidence" true (failure.issue = expected);
      check bool "no notice claiming there was no answer" false
        (C.may_report_unanswered failure.issue)
    | _ -> fail "expected a single failed operation and its accepted result"
  in
  exercise "effect-owner-stop" Keeper_owner_signals.Stop_active_child
    Chat_operation.Interrupted_by_restart (Some C.Already_done) (Some C.Already_done);
  exercise "effect-operator-stop" Keeper_registry_types.Operator_interrupt
    Chat_operation.Turn_cancelled (Some C.Check_effect) (Some C.Check_effect);
  exercise "effect-release" (Failure "release failed")
    Chat_operation.Turn_exception (Some C.Already_done) (Some C.Already_done);
  exercise "effect-no-delivery-proof" (Failure "release failed")
    Chat_operation.Turn_exception (Some (C.Explain C.Timeout)) None
;;

let test_operator_interrupt_settles_as_typed_cancel () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Keeper_owner_error.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None -> failwith "missing FIFO head"
    | Ok (Some (_ : Chat_operation.t)) ->
      (* The interrupt route fails the turn switch with this exception; at
         the executor boundary it surfaces bare (#28810). It must settle as
         a typed operator cancellation, never as Turn_exception. *)
      raise Keeper_registry_types.Operator_interrupt
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operator-interrupt"
         ~initial_meta:(Some (make_meta "operator-interrupt"))
         ())
  in
  let operation_id = operation_id "kmsg-operator-interrupt" in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "interrupt me")));
  let terminal = await_terminal owner operation_id 1_000 in
  match terminal.state with
  | Chat_operation.Failed { failure = { kind; detail; issue; outcome_ref }; _ } ->
    check bool "no effect evidence was returned before the interrupt" true (issue = None);
    check (option string) "no returned or observed turn" None outcome_ref;
    check string
      "operator interrupt failure kind"
      "Turn_cancelled"
      (Chat_operation.failure_kind_to_string kind);
    check string
      "operator interrupt detail"
      Keeper_registry_types.operator_interrupt_detail
      detail
  | _ -> fail "operator interrupt did not settle the operation as failed"
;;

(* A cancellation can come out of a turn that nothing cancelled. No restart
   follows it, so the request ends as the turn's own failure and the Owner goes
   on with the next one. *)
let test_a_cancellation_of_the_turns_own_fails_the_request () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let raised = operation_id "kmsg-own-cancellation" and next = operation_id "kmsg-after-own-cancellation" in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match owner_ok (claim ()) with
    | None -> fail "expected claim"
    | Some (operation : Chat_operation.t) ->
      if Chat_operation.Operation_id.equal operation.operation_id raised
      then raise (Eio.Cancel.Cancelled (Failure "left over from a finished race"))
      else Keeper_operation_runner.Operation_succeeded { outcome_ref = "answered" }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"own-cancellation"
         ~initial_meta:(Some (make_meta "own-cancellation"))
         ())
  in
  List.iter
    (fun operation_id ->
       ignore
         (owner_ok
            (Keeper_owner.submit_operation
               owner
               ~operation_id
               ~source:operation_source
               ~input:(operation_input "keep working"))))
    [ raised; next ];
  (match (await_terminal owner raised 1_000).state with
   | Chat_operation.Failed { failure = { kind; issue; _ }; _ } ->
     check bool "cancellation before return supplies no effect evidence" true (issue = None);
     check string
       "failure kind"
       (Chat_operation.failure_kind_to_string Chat_operation.Turn_exception)
       (Chat_operation.failure_kind_to_string kind)
   | state -> fail ("the request ended as " ^ Chat_operation.state_to_string state));
  match (await_terminal owner next 1_000).state with
  | Chat_operation.Succeeded _ -> ()
  | state -> fail ("the next request ended as " ^ Chat_operation.state_to_string state)
;;

let test_exact_operation_interrupt_cannot_cancel_its_replacement () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 2 in
  let release_first, resolve_first = Eio.Promise.create () in
  let first_id = operation_id "kmsg-exact-interrupt-first" in
  let second_id = operation_id "kmsg-exact-interrupt-second" in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error -> fail (Keeper_owner_error.error_to_string error)
    | Ok None -> fail "exact-interrupt runner did not claim an operation"
    | Ok (Some operation) ->
        Eio.Stream.add started operation.Chat_operation.operation_id;
        if Chat_operation.Operation_id.equal operation.operation_id first_id
        then Eio.Promise.await release_first
        else Eio.Fiber.await_cancel ();
        Keeper_operation_runner.Operation_succeeded { outcome_ref = "done" }
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"exact-interrupt"
         ~initial_meta:(Some (make_meta "exact-interrupt"))
         ())
  in
  List.iter
    (fun operation_id ->
      ignore
        (owner_ok
           (Keeper_owner.submit_operation owner ~operation_id ~source:operation_source
              ~input:(operation_input "wait"))))
    [ first_id; second_id ];
  check bool "first operation started" true
    (Chat_operation.Operation_id.equal (Eio.Stream.take started) first_id);
  Eio.Promise.resolve resolve_first ();
  ignore (await_terminal owner first_id 1_000);
  check bool "replacement operation started" true
    (Chat_operation.Operation_id.equal (Eio.Stream.take started) second_id);
  let interrupt_operation operation_id =
    match fst (owner_ok (Keeper_owner.interrupt_turn owner (Keeper_turn_slot.Direct_operation operation_id))) with
    | Keeper_turn_slot.Interrupt_result result -> result
    | Keeper_turn_slot.Pending_admission_paused -> fail "a running owner reported a paused pending admission"
  in
  (match interrupt_operation first_id with
   | Keeper_turn_slot.Operation_not_current { running_operation_id = Some running } ->
       check bool "stale interrupt observes replacement identity" true
         (Chat_operation.Operation_id.equal running second_id)
   | Keeper_turn_slot.Operation_interrupt_signalled ->
       fail "stale interrupt signalled the replacement operation"
   | Keeper_turn_slot.Operation_not_current { running_operation_id = None } ->
       fail "replacement lost its running identity"
   | Keeper_turn_slot.Operation_settling -> fail "a finished operation was reported as settling"
   | Keeper_turn_slot.Operation_maintenance_running -> fail "a finished operation was reported as maintenance running"
   | Keeper_turn_slot.Operation_slot_held_by_autonomous_turn -> fail "a finished operation was reported as held by an autonomous turn"
   | Keeper_turn_slot.Operation_interrupt_failed detail -> fail detail);
  (match interrupt_operation second_id with
   | Keeper_turn_slot.Operation_interrupt_signalled -> ()
   | Keeper_turn_slot.Operation_not_current _ -> fail "exact replacement was not current"
   | Keeper_turn_slot.Operation_settling -> fail "the running replacement was reported as settling"
   | Keeper_turn_slot.Operation_maintenance_running -> fail "the running replacement was reported as maintenance running"
   | Keeper_turn_slot.Operation_slot_held_by_autonomous_turn -> fail "the running replacement was reported as held by an autonomous turn"
   | Keeper_turn_slot.Operation_interrupt_failed detail -> fail detail);
  let terminal = await_terminal owner second_id 1_000 in
  match terminal.state with
  | Chat_operation.Failed { failure = { kind; _ }; _ } ->
      check string "exact interrupt is a typed cancellation" "Turn_cancelled"
        (Chat_operation.failure_kind_to_string kind)
  | _ -> fail "exact interrupt did not settle the replacement as cancelled"
;;

let slot_release_poll_s = 0.01

let interrupt_turn ?expected_control_token owner target =
  match fst (owner_ok (Keeper_owner.interrupt_turn ?expected_control_token owner target)) with
  | Keeper_turn_slot.Interrupt_result result -> result
  | Keeper_turn_slot.Pending_admission_paused -> fail "expected interrupt result, got pending admission paused"
;;

(* The Owner loop releases the slot after a settle whose store commit runs in
   a systhread, so the wait has to let real time pass: a yield loop over an
   atomic spends its budget in microseconds, before that commit returns. *)
let await_slot_released ~clock owner =
  let rec loop () =
    if Option.is_some (Keeper_owner.turn_in_flight owner)
    then (
      Eio.Time.sleep clock slot_release_poll_s;
      loop ())
  in
  try Eio.Time.with_timeout_exn clock fixture_start_deadline_s loop with
  | Eio.Time.Timeout -> fail "the turn slot was not released within the fixture deadline"
;;

(* The autonomous lane's counterpart of [test_operator_interrupt_settles_as_typed_cancel]. The Owner
   interrupts by failing the child switch, so [Switch.run] raises after the
   body returns; before the translation in [run_autonomous_turn] that
   exception reached the keepalive fiber and the registry recorded a crash. *)
let test_autonomous_operator_interrupt_is_a_typed_outcome () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let child_started, resolve_child_started = Eio.Promise.create () in
  let caller_result = Eio.Stream.create 1 in
  let owner =
    owner_ok
      (start_owner
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~keeper_name:"interrupted-autonomous-child"
         ~initial_meta:(Some (make_meta "interrupted-autonomous-child")))
  in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      Keeper_owner.run_autonomous_turn owner (fun () ->
        Eio.Promise.resolve resolve_child_started ();
        (* Mirrors the keepalive cycle: the body sees the interrupt at a
           cancellation point and returns normally anyway. *)
        try Eio.Fiber.await_cancel () with
        | exn when Keeper_registry_types.is_operator_interrupt exn -> ())
    in
    Eio.Stream.add caller_result result);
  Eio.Promise.await child_started;
  let token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Keeper_turn_slot.Operation_interrupt_signalled -> ()
   | _ -> fail "interrupt was not signalled");
  (match Eio.Stream.take caller_result with
   | Ok `Interrupted -> ()
   | Ok (`Ran ()) -> fail "an interrupted autonomous turn reported success"
   | Ok (`Busy _) -> fail "an interrupted autonomous turn reported busy"
   | Error error -> fail ("interrupt surfaced as an error: " ^ Keeper_owner_error.error_to_string error));
  check bool "the interrupt releases the turn slot" true
    (Option.is_none (Keeper_owner.turn_in_flight owner));
  (match Keeper_owner.run_autonomous_turn owner (fun () -> 42) with
   | Ok (`Ran 42) -> ()
   | Ok (`Ran _) | Ok `Interrupted | Ok (`Busy _) | Error _ ->
     fail "the Owner did not admit the next autonomous turn")
;;

let test_chat_interrupt_cancels_the_turn_and_the_queue_continues () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 8 in
  let persisted = ref None in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Eio.Fiber.await_cancel ()
  in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun meta -> persisted := Some meta; Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some operation_executor) ~keeper_name:"chat-stop"
    ~initial_meta:(Some (make_meta "chat-stop")) ()) in
  let first = operation_id "stop-first" and second = operation_id "stop-second"
  and third = operation_id "stop-third" and fourth = operation_id "stop-fourth"
  and fifth = operation_id "stop-fifth" in
  List.iter (fun operation_id -> ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id ~source:operation_source ~input:(operation_input "wait"))))
    [first; second; third; fourth];
  check bool "first started" true
    (Chat_operation.Operation_id.equal first (next_started ~clock started));
  let first_token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = first_token }) with
   | Keeper_turn_slot.Operation_interrupt_signalled -> () | _ -> fail "stop was not signalled");
  let terminal = await_terminal owner first 1_000 in
  (match terminal.state with
   | Chat_operation.Failed { failure = { kind; _ }; _ } ->
     check string "exact interrupt is a typed cancellation" "Turn_cancelled"
       (Chat_operation.failure_kind_to_string kind)
   | _ -> fail "exact interrupt did not settle the turn as cancelled");
  check bool "a chat stop writes no pause" false
    (Option.exists (fun (meta : Keeper_meta_contract.keeper_meta) -> meta.paused) !persisted);
  check bool "the next queued input starts on its own" true
    (Chat_operation.Operation_id.equal second (next_started ~clock started));
  check bool "the successor carries its own token" false
    (Keeper_interrupt_token.equal first_token (observed_token owner));
  (match interrupt_turn owner (Observed_turn { interrupt_token = first_token }) with
   | Keeper_turn_slot.Operation_not_current _ -> () | _ -> fail "a finished turn's token named its successor");
  (match interrupt_turn owner (Direct_operation first) with
   | Keeper_turn_slot.Operation_not_current _ -> () | _ -> fail "settled execution was signalled");
  (* [third] is queued ahead of [fourth]; run-next puts [fourth] first and,
     given the observed turn's token, stops [second] in the same command. *)
  (match owner_ok (Keeper_owner.run_next_operation owner ~operation_id:fourth
                     ~observed:(Some (Observed_turn { interrupt_token = observed_token owner }))) with
   | Keeper_turn_slot.Run_next_applied { signalled = true; interrupt_error = None } -> ()
   | Keeper_turn_slot.Run_next_applied _ -> fail "run-next did not signal the observed turn"
   | Keeper_turn_slot.Run_next_paused -> fail "run-next was refused without an operator pause");
  (match (await_terminal owner second 1_000).state with
   | Chat_operation.Failed { failure = { kind = Chat_operation.Turn_cancelled; _ }; _ } -> ()
   | _ -> fail "run-next did not settle the observed turn as cancelled");
  check bool "the prioritized input starts before the one queued ahead of it" true
    (Chat_operation.Operation_id.equal fourth (next_started ~clock started));
  (* Only an operator's explicit pause closes admission. *)
  ignore (owner_ok (Keeper_owner.apply_meta owner
    (Pause { reason = Keeper_latched_reason.Operator_paused { operator_actor = Directive }; updated_at = "manual" })));
  (match Keeper_owner.run_autonomous_turn owner (fun () -> fail "paused autonomy ran") with
   | Ok (`Busy Keeper_turn_slot.Admission_paused) -> () | _ -> fail "autonomy bypassed the operator pause");
  ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id:fifth ~source:operation_source ~input:(operation_input "wait")));
  (match Keeper_owner.run_next_operation owner ~operation_id:fifth ~observed:None with
   | Ok Keeper_turn_slot.Run_next_paused -> () | _ -> fail "run-next bypassed the operator pause");
  (* Wind the fixture down. The fourth input still executes under the test
     switch, which cannot close around it; the operator pause keeps the third
     and fifth queued once it settles. *)
  (match interrupt_turn owner (Direct_operation fourth) with
   | Keeper_turn_slot.Operation_interrupt_signalled -> () | _ -> fail "fourth stop was not signalled");
  ignore (await_terminal owner fourth 1_000);
  for _ = 1 to 10 do Eio.Fiber.yield () done;
  check bool "the operator pause keeps the queue closed after the stop" true
    (Option.is_none (Eio.Stream.take_nonblocking started))
;;

let test_interactive_admission_respects_stop_authority () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ())}
    ~operation_executor:None ~keeper_name:"interactive-admission"
    ~initial_meta:(Some (make_meta "interactive-admission")) ()) in
  let original_token = Keeper_owner.chat_control_token owner in
  let pause actor = ignore (owner_ok (Keeper_owner.apply_meta owner
    (Pause {reason = Keeper_latched_reason.Operator_paused {operator_actor = actor}; updated_at = "pause"}))) in
  let submit name token = owner_ok (Keeper_owner.submit_interactive_operation owner
    ~operation_id:(operation_id name) ~source:operation_source ~input:(operation_input name)
    ~intent:{control_token = token; target = None}) in
  let pending = operation_id "stop-target" in
  let _, stop_token = owner_ok (Keeper_owner.pause_and_interrupt ~expected_control_token:original_token owner (Direct_operation pending)) in
  check bool "accepted stop invalidates captured Enter" false (String.equal original_token stop_token);
  let admitted, stale = submit "interactive-before-stop" original_token in
  check bool "stale Enter is durably queued" false admitted.existing;
  check bool "stale Enter has no control effect" true (stale.outcome = Keeper_turn_slot.Stale_control && not stale.resumed && stale.interrupt = None);
  check bool "stop does not pause admission" false (Option.get (Keeper_owner.projection owner).meta).paused;
  let _, applied = submit "interactive-after-stop" stop_token in
  check bool "new Enter applies with current authority" true (applied.outcome = Keeper_turn_slot.Applied && not applied.resumed);
  check bool "admission preserves authority" true (String.equal stop_token applied.chat_control_token);
  let later_pending = operation_id "stop-later" in
  let _, later_stop = owner_ok (Keeper_owner.pause_and_interrupt ~expected_control_token:applied.chat_control_token owner (Direct_operation later_pending)) in
  let replay, receipt = submit "interactive-after-stop" later_stop in
  check bool "reconnect retains durable request" true replay.existing;
  check bool "reconnect preserves authority" true (receipt.outcome = Keeper_turn_slot.Replayed && not receipt.resumed);
  check bool "replay preserves stop authority" true (String.equal later_stop (Keeper_owner.chat_control_token owner));
  pause Directive;
  let _, manual = submit "interactive-manual-pause" (Keeper_owner.chat_control_token owner) in
  check bool "Enter cannot release manual pause" true (manual.outcome = Keeper_turn_slot.Paused && not manual.resumed);
  check bool "manual latch remains paused" true (Option.get (Keeper_owner.projection owner).meta).paused
;;

let test_stop_before_interactive_admission_retains_message () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let persisted = ref None in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun meta -> persisted := Some meta; Ok ()); remove = (fun _ -> Ok ())}
    ~operation_executor:None ~keeper_name:"stop-before-admission"
    ~initial_meta:(Some (make_meta "stop-before-admission")) ()) in
  let pending = operation_id "not-yet-admitted" in
  let captured = Keeper_owner.chat_control_token owner in
  let result, stopped = owner_ok (Keeper_owner.pause_and_interrupt ~expected_control_token:captured owner (Direct_operation pending)) in
  (match result with Keeper_turn_slot.Pending_admission_paused -> () | _ -> fail "pending admission was not paused");
  check bool "pending stop does not write durable metadata" true (!persisted = None);
  check bool "pending stop invalidates earlier POST" false (String.equal captured stopped);
  check bool "stop does not invent a submitted operation" true (owner_ok (Keeper_owner.exact_operation owner pending) = None);
  let accepted, receipt = owner_ok (Keeper_owner.submit_interactive_operation owner ~operation_id:pending
    ~source:operation_source ~input:(operation_input "preserved input")
    ~intent:{control_token = captured; target = None}) in
  check bool "late POST is retained, not discarded" false accepted.existing;
  check bool "late POST cannot undo Esc" true (receipt.outcome = Keeper_turn_slot.Stale_control && not receipt.resumed && receipt.interrupt = None);
  check bool "late POST stays queued" true (accepted.operation.state = Chat_operation.Queued);
  let refused, token = owner_ok (Keeper_owner.pause_and_interrupt ~expected_control_token:captured owner
    (Direct_operation (operation_id "other-pending"))) in
  (match refused with Keeper_turn_slot.Interrupt_result (Operation_not_current _) -> () | _ -> fail "stale control paused another admission");
  check string "refused stop changes no authority" stopped token;
  let result, refreshed = owner_ok (Keeper_owner.pause_and_interrupt ~expected_control_token:stopped owner (Direct_operation pending)) in
  (match result with Keeper_turn_slot.Pending_admission_paused -> () | _ -> fail "known queued request cannot be stopped");
  check bool "queued stop also advances authority" false (String.equal stopped refreshed)
;;

let test_pending_stop_cannot_pause_different_active_child () =
  Eio_main.run @@ fun _env -> Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{replace = (fun _ -> fail "pending stop mutated a different active turn"); remove = (fun _ -> Ok ())}
    ~operation_executor:(Some (fun ~sw:_ ~keeper_name:_ ~claim ->
      ignore (owner_ok (claim ())); Eio.Stream.add started (); Eio.Fiber.await_cancel ()))
    ~keeper_name:"different-active-admission" ~initial_meta:(Some (make_meta "different-active-admission")) ()) in
  ignore (owner_ok (Keeper_owner.submit_operation owner ~operation_id:(operation_id "active-other")
    ~source:operation_source ~input:(operation_input "working")));
  Eio.Stream.take started;
  let captured = Keeper_owner.chat_control_token owner in
  let result, token = owner_ok (Keeper_owner.pause_and_interrupt ~expected_control_token:captured owner
    (Direct_operation (operation_id "not-submitted"))) in
  (match result with Keeper_turn_slot.Interrupt_result (Operation_not_current _) -> () | _ -> fail "unknown request affected active successor");
  check string "active successor keeps control token" captured token;
  check bool "active successor remains unpaused" false (Option.get (Keeper_owner.projection owner).meta).paused;
  (* The refusal deliberately leaves this child working. End only that fixture
     execution so the enclosing switch can finish after the assertions. *)
  ignore (interrupt_turn owner (Direct_operation (operation_id "active-other")));
  ignore (await_terminal owner (operation_id "active-other") 1_000)
;;

let test_stale_chat_interrupt_cannot_cancel_a_successor () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 4 in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Eio.Fiber.await_cancel ()
  in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some operation_executor) ~keeper_name:"stale-chat-stop"
    ~initial_meta:(Some (make_meta "stale-chat-stop")) ()) in
  let first = operation_id "stale-first" and second = operation_id "stale-second" in
  List.iter (fun operation_id -> ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id ~source:operation_source ~input:(operation_input "wait")))) [first; second];
  check bool "first started" true
    (Chat_operation.Operation_id.equal first (next_started ~clock started));
  let stale = observed_token owner in
  (match interrupt_turn owner (Direct_operation first) with
   | Keeper_turn_slot.Operation_interrupt_signalled -> () | _ -> fail "first stop was not signalled");
  ignore (await_terminal owner first 1_000);
  check bool "second started" true
    (Chat_operation.Operation_id.equal second (next_started ~clock started));
  (match interrupt_turn owner (Observed_turn { interrupt_token = stale }) with
   | Keeper_turn_slot.Operation_not_current _ -> () | _ -> fail "stale token cancelled the successor");
  ignore (interrupt_turn owner (Direct_operation second));
  ignore (await_terminal owner second 1_000)
;;

(* Projection runs on the Owner after its durable commit. An interrupt queued
   while that callback is still running is processed after projection releases
   the actor and must not cancel the already accepted operation. *)
let test_chat_interrupt_during_settle_has_nothing_to_cancel () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let settling, mark_settling = Eio.Promise.create () in
  let release, allow_release = Eio.Promise.create () in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Keeper_operation_runner.Operation_succeeded { outcome_ref = "ok" }
  in
  let runner =
    Keeper_operation_runner.
      { ready = (fun ~keeper_name:_ -> true)
      ; execute = operation_executor
      ; on_execution_settled = (fun ~keeper_name:_ ~claimed_operation_id:_ ~operations ~execution:_ ->
          Eio.Promise.resolve mark_settling operations;
          Eio.Promise.await release)
      ; on_interrupted_by_restart = noop_interrupted_by_restart; on_queued_operation_cancelled = noop_queued_operation_cancelled
      }
  in
  let path = Filename.temp_file "keeper-owner-settle-stop-" ".sqlite3" in
  Unix.unlink path;
  Eio.Switch.on_release sw (fun () ->
    if Sys.file_exists path then Unix.unlink path);
  let owner = owner_ok (Keeper_owner.start ~base_path:(Filename.dirname path) ~sw
    ~keeper_name:"settle-stop"
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_store_path:path ~session_root:(Filename.concat (Filename.dirname path) "traces")
    ~now:(fun () -> 42.0)
    ~operation_runner:(Some runner)
    ~initial_meta:(Some (make_meta "settle-stop"))) in
  let only = operation_id "settle-only" in
  ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id:only ~source:operation_source ~input:(operation_input "wait")));
  check bool "started" true
    (Chat_operation.Operation_id.equal only (next_started ~clock started));
  let token = observed_token owner in
  (match Eio.Promise.await settling with
   | [{ Chat_operation.state = Succeeded {outcome_ref="ok";_}; _ }] -> ()
   | _ -> fail "projection began before the accepted durable success");
  let interrupted, resolve_interrupted = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let observed = interrupt_turn owner (Observed_turn { interrupt_token = token }) in
    let direct = interrupt_turn owner (Direct_operation only) in
    Eio.Promise.resolve resolve_interrupted (observed, direct));
  Eio.Promise.resolve allow_release ();
  (match Eio.Promise.await interrupted with
   | Keeper_turn_slot.Operation_not_current _, Keeper_turn_slot.Operation_not_current _ -> ()
   | _ -> fail "an interrupt cancelled or retained the already settled execution");
  ignore (await_terminal owner only 1_000);
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Keeper_turn_slot.Operation_not_current _ -> () | _ -> fail "a released slot reported settling");
  (match interrupt_turn owner (Direct_operation only) with
   | Keeper_turn_slot.Operation_not_current _ -> () | _ -> fail "a settled operation reported settling")
;;

(* When the durable settle fails (a broken store), the slot is still released
   by the child's real teardown, even though the durable projection may still
   name the operation as running. A stop naming that operation id or the slot's
   former token must not report Operation_settling forever: both names are
   resolved against the slot itself, which is empty. *)
let test_chat_stop_after_a_failed_settle_names_nothing_current () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let owner_cell = ref None in
  let token_cell = ref None in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    (* The slot and its token are published before the child is forked, so
       the executor sees the token the client would have read. *)
    (match !owner_cell with
     | Some owner -> token_cell := Some (observed_token owner)
     | None -> fail "the executor ran before the owner was published");
    Eio.Stream.add started operation.Chat_operation.operation_id;
    (* The claim has committed; the next commit is this execution's settle. *)
    Keeper_chat_operation_store.For_testing.fail_next_commit
      Keeper_chat_operation_store.For_testing.Fail_before_commit;
    Keeper_operation_runner.Operation_succeeded { outcome_ref = "never durable" }
  in
  Fun.protect
    ~finally:Keeper_chat_operation_store.For_testing.clear_commit_fault
    (fun () ->
       let owner = owner_ok (start_owner_with_executor ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor) ~keeper_name:"failed-settle"
         ~initial_meta:(Some (make_meta "failed-settle")) ()) in
       owner_cell := Some owner;
       let only = operation_id "failed-settle-only" in
       ignore (owner_ok (Keeper_owner.submit_operation owner
         ~operation_id:only ~source:operation_source ~input:(operation_input "settle fails")));
       check bool "started" true
         (Chat_operation.Operation_id.equal only (next_started ~clock started));
       await_slot_released ~clock owner;
       let token = match !token_cell with
         | Some token -> token | None -> fail "the executor observed no token" in
       (match interrupt_turn owner (Direct_operation only) with
        | Keeper_turn_slot.Operation_not_current { running_operation_id = Some running }
          when Chat_operation.Operation_id.equal running only -> ()
        | Keeper_turn_slot.Operation_settling ->
          fail "a released slot was reported as settling from the durable projection alone"
        | _ -> fail "a failed settle's operation was not reported as not current");
       match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
       | Keeper_turn_slot.Operation_not_current { running_operation_id = Some running }
         when Chat_operation.Operation_id.equal running only -> ()
       | _ -> fail "a released slot's token still named something")
;;

(* A maintenance run is an internal transaction (operator queue execute,
   session cleanup); its caller matches a value or a typed error, not
   an operator cancellation. The slot it holds carries a token like any other
   running turn, so the TUI offers Esc for it; the Owner answers and cancels
   nothing. *)
let test_background_maintenance_defers_to_queued_chat () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:None ~keeper_name:"maintenance-queued"
    ~initial_meta:(Some (make_meta "maintenance-queued")) ()) in
  ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id:(operation_id "maintenance-queued-op") ~source:operation_source
    ~input:(operation_input "user waiting")));
  (match Keeper_owner.run_maintenance_if_idle ~defer_to_chat:true owner
      (fun () -> fail "maintenance ran ahead of queued chat") with
   | Ok (`Busy _) -> ()
   | Ok (`Ran _) -> fail "background maintenance took the slot"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  (* Existing explicit maintenance remains usable for queue operations. *)
  match Keeper_owner.run_maintenance_if_idle owner (fun () -> 7) with
  | Ok (`Ran 7) -> ()
  | _ -> fail "explicit maintenance no longer admits its transaction"
;;

let test_chat_stop_leaves_a_maintenance_run_alone () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:None ~keeper_name:"maintenance-stop"
    ~initial_meta:(Some (make_meta "maintenance-stop")) ()) in
  let started, mark_started = Eio.Promise.create () in
  let release, allow_release = Eio.Promise.create () in
  let outcome = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add outcome
      (Keeper_owner.run_maintenance_if_idle owner (fun () ->
         Eio.Promise.resolve mark_started ();
         Eio.Promise.await release;
         "transaction committed")));
  Eio.Promise.await started;
  (match Keeper_owner.turn_in_flight owner with
   | Some { lane = Keeper_turn_slot.Maintenance; _ } -> ()
   | _ -> fail "the maintenance run does not hold the slot");
  let token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Keeper_turn_slot.Operation_maintenance_running -> ()
   | _ -> fail "a chat stop reached a maintenance run");
  (match interrupt_turn owner (Direct_operation (operation_id "maintenance-stop-op")) with
   | Keeper_turn_slot.Operation_not_current _ -> ()
   | _ -> fail "an operation id named a maintenance slot");
  Eio.Promise.resolve allow_release ();
  (match Eio.Stream.take outcome with
   | Ok (`Ran "transaction committed") -> ()
   | Ok (`Ran _) | Ok (`Busy _) -> fail "the maintenance run did not complete as it would have"
   | Error error -> fail (Keeper_owner_error.error_to_string error));
  check bool "the slot is released after the run" true (Option.is_none (Keeper_owner.turn_in_flight owner))
;;

(* Esc pressed again while the first stop is still tearing the child down
   signals again: the handle is published until the execution returns, and
   failing an already failed switch is not an error. *)
let test_second_stop_during_teardown_still_signals () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let tearing_down, mark_tearing_down = Eio.Promise.create () in
  let release, allow_release = Eio.Promise.create () in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    (try Eio.Fiber.await_cancel () with
     | Eio.Cancel.Cancelled _ ->
       Eio.Cancel.protect (fun () ->
         Eio.Promise.resolve mark_tearing_down ();
         Eio.Promise.await release));
    Keeper_operation_runner.Operation_failed
      { kind = Chat_operation.Turn_cancelled
      ; detail = Keeper_registry_types.operator_interrupt_detail
      ; issue = None; outcome_ref = None
      }
  in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some operation_executor) ~keeper_name:"second-stop"
    ~initial_meta:(Some (make_meta "second-stop")) ()) in
  let only = operation_id "second-stop-only" in
  ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id:only ~source:operation_source ~input:(operation_input "wait")));
  check bool "started" true (Chat_operation.Operation_id.equal only (next_started ~clock started));
  let token = observed_token owner in
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Keeper_turn_slot.Operation_interrupt_signalled -> () | _ -> fail "first stop was not signalled");
  Eio.Promise.await tearing_down;
  (match interrupt_turn owner (Observed_turn { interrupt_token = token }) with
   | Keeper_turn_slot.Operation_interrupt_signalled -> () | _ -> fail "second stop during teardown was refused");
  Eio.Promise.resolve allow_release ();
  (match (await_terminal owner only 1_000).state with
   | Chat_operation.Failed { failure = { kind = Chat_operation.Turn_cancelled; _ }; _ } -> ()
   | _ -> fail "the twice-stopped turn did not settle as cancelled")
;;

(* The server stops while a person's stop is still tearing the turn down. The
   person called the request off, so it ends cancelled. *)
let test_a_server_stop_keeps_an_operators_cancel () =
  Eio_main.run @@ fun env ->
  let clock = env#clock in
  Eio.Switch.run @@ fun sw ->
  let started = Eio.Stream.create 1 in
  let tearing_down, mark_tearing_down = Eio.Promise.create () in
  let release, allow_release = Eio.Promise.create () in
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    let operation = match owner_ok (claim ()) with
      | Some operation -> operation | None -> fail "expected claim" in
    Eio.Stream.add started operation.Chat_operation.operation_id;
    Fun.protect Eio.Fiber.await_cancel ~finally:(fun () ->
      Eio.Cancel.protect (fun () ->
        Eio.Promise.resolve mark_tearing_down ();
        Eio.Promise.await release))
  in
  let owner = owner_ok (start_owner_with_executor ~sw
    ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
    ~operation_executor:(Some operation_executor) ~keeper_name:"operator-then-server"
    ~initial_meta:(Some (make_meta "operator-then-server")) ()) in
  let only = operation_id "operator-then-server-only" in
  ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id:only ~source:operation_source ~input:(operation_input "wait")));
  check bool "started" true (Chat_operation.Operation_id.equal only (next_started ~clock started));
  (match interrupt_turn owner (Observed_turn { interrupt_token = observed_token owner }) with
   | Keeper_turn_slot.Operation_interrupt_signalled -> () | _ -> fail "the person's stop was not signalled");
  Eio.Promise.await tearing_down;
  let stopped, mark_stopped = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve mark_stopped (Keeper_owner.begin_stopping owner));
  (* The Owner takes its commands in order, so once it answers this one the
     server's stop has reached the turn. *)
  ignore (owner_ok (Keeper_owner.exact_operation owner only));
  check bool "the Owner is stopping" true (Keeper_owner.projection owner).stopping;
  Eio.Promise.resolve allow_release ();
  owner_ok (Eio.Promise.await stopped);
  match (await_terminal owner only 1_000).state with
  | Chat_operation.Failed { failure; _ } ->
    check string "the request ends as the person's cancel"
      (Chat_operation.failure_kind_to_string Chat_operation.Turn_cancelled)
      (Chat_operation.failure_kind_to_string failure.kind)
  | state -> fail ("the request did not end cancelled: " ^ Chat_operation.state_to_string state)
;;

let run_observed_control_with_request_owned_stalled_http ~interactive =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun outer ->
  let socket = Eio.Net.listen env#net ~sw:outer ~reuse_addr:false ~backlog:1
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let port = match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port | `Unix _ -> fail "expected TCP listener" in
  let release_server, unblock_server = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw:outer (fun () ->
    Eio.Switch.run (fun sw ->
      let flow, _ = Eio.Net.accept ~sw socket in
      let reader = Eio.Buf_read.of_flow ~max_size:8192 flow in
      let rec headers () = match Eio.Buf_read.line reader with
        | "" | "\r" -> () | _ -> headers () in
      headers ();
      Eio.Flow.copy_string
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n" flow;
      Eio.Promise.await release_server);
    `Stop_daemon);
  let body_started, mark_body_started = Eio.Promise.create () in
  let http_cancelled, mark_http_cancelled = Eio.Promise.create () in
  let turn_ready, mark_turn_ready = Eio.Promise.create () in
  let successor_started = ref false in
  let first = operation_id "observed-stop-http" in
  let queued = operation_id "observed-stop-queued" in
  let operation_executor ~sw ~keeper_name:_ ~claim =
    let operation : Chat_operation.t = match owner_ok (claim ()) with Some value -> value | None -> fail "no claim" in
    if not (Chat_operation.Operation_id.equal operation.operation_id first) then (
      check bool "only interactive Enter admits successor" true interactive;
      check bool "intended message consumed" true (Chat_operation.Operation_id.equal operation.operation_id queued);
      successor_started := true;
      Keeper_operation_runner.Operation_succeeded {outcome_ref="new-answer"})
    else (
    (* This HTTP task belongs to the enclosing request, not the inner model
       switch. The fixture stalls on an actual body read, not a timer in f. *)
    Eio.Fiber.fork ~sw (fun () ->
      try
        ignore (Llm_provider.Http_client.with_post_stream ~net:env#net
          ~url:(Printf.sprintf "http://127.0.0.1:%d/stream" port)
          ~headers:[] ~body:"" ~f:(fun ~pre_header_elapsed_s:_ reader ->
            Eio.Promise.resolve mark_body_started ();
            ignore (Eio.Buf_read.line reader)) ())
      with Eio.Cancel.Cancelled _ as exn ->
        Eio.Promise.resolve mark_http_cancelled ();
        raise exn);
    (* The inner agent switch is not a stop handle; the Owner's token is. *)
    (try Eio.Switch.run (fun _inner ->
      Eio.Promise.resolve mark_turn_ready ();
      Eio.Fiber.await_cancel ())
     with exn when Keeper_registry_types.is_operator_interrupt exn -> ());
    (* Mirror execute_keeper_stream_tool_streaming: an inner interruption can
       become a returned failure while the outer request waits for children. *)
    Keeper_operation_runner.Operation_failed {kind=Chat_operation.Turn_cancelled;
      detail=Keeper_registry_types.operator_interrupt_detail;issue = None; outcome_ref=None})
  in
  let owner = owner_ok (start_owner_with_executor ~sw:outer
    ~store:{replace=(fun _ -> Ok ());remove=(fun _ -> Ok ())}
    ~operation_executor:(Some operation_executor) ~keeper_name:"observed-http"
    ~initial_meta:(Some (make_meta "observed-http")) ()) in
  ignore (owner_ok (Keeper_owner.submit_operation owner
    ~operation_id:first ~source:operation_source ~input:(operation_input "wait")));
  Eio.Promise.await turn_ready;
  Eio.Promise.await body_started;
  if interactive then (
    let acceptance, receipt = owner_ok (Keeper_owner.submit_interactive_operation owner
      ~operation_id:queued ~source:operation_source ~input:(operation_input "new question")
      ~intent:{control_token=Keeper_owner.chat_control_token owner;
        target=Some (Observed_turn { interrupt_token = observed_token owner })}) in
    check bool "Enter persists a new operation" false acceptance.existing;
    check bool "Enter signals the exact running owner" true
      (receipt.outcome=Keeper_turn_slot.Applied
       && receipt.interrupt = Some Keeper_turn_slot.Operation_interrupt_signalled && not receipt.resumed);
    check bool "Enter leaves consumption open" false (Option.get (Keeper_owner.projection owner).meta).paused)
  else
    (match fst (owner_ok (Keeper_owner.pause_and_interrupt owner (Observed_turn { interrupt_token = observed_token owner }))) with
     | Keeper_turn_slot.Interrupt_result Operation_interrupt_signalled -> () | _ -> fail "observed turn was not stopped");
  let cancelled = Eio.Fiber.first
    (fun () -> Eio.Promise.await http_cancelled; true)
    (fun () -> Eio.Time.sleep env#clock 2.0; false) in
  (* Always release the peer on regression, so a failed assertion cannot hang
     switch teardown. This deadline is fixture-only, never runtime policy. *)
  Eio.Promise.resolve unblock_server ();
  ignore (await_terminal owner first 1_000);
  check bool "observed control reaches request-owned HTTP read" true cancelled;
  if interactive then (
    let operation = await_terminal owner queued 1_000 in
    check bool "Enter consumes the new message without run-next" true !successor_started;
    match operation.Chat_operation.state with
    | Chat_operation.Succeeded _ -> ()
    | _ -> fail "interactive successor did not answer");
  check bool "real teardown releases owner slot" true (Keeper_owner.turn_in_flight owner = None);
  check int "queue is settled" 0 (Keeper_owner.operation_projection owner).queued_count
;;

let test_observed_stop_cancels_request_owned_stalled_http () =
  run_observed_control_with_request_owned_stalled_http ~interactive:false
;;

let test_interactive_enter_replaces_request_owned_stalled_http () =
  run_observed_control_with_request_owned_stalled_http ~interactive:true
;;

let test_is_operator_interrupt_unwraps_every_shape () =
  let interrupt = Keeper_registry_types.Operator_interrupt in
  let bt = Printexc.get_callstack 0 in
  let is = Keeper_registry_types.is_operator_interrupt in
  check bool "bare" true (is interrupt);
  check bool "cancelled-wrapped" true (is (Eio.Cancel.Cancelled interrupt));
  check bool "finally over cancelled" true
    (is (Stdlib.Fun.Finally_raised (Eio.Cancel.Cancelled interrupt)));
  check bool "multiple of interrupt shapes" true
    (is
       (Eio.Exn.Multiple
          [ (interrupt, bt); (Eio.Cancel.Cancelled interrupt, bt) ]));
  check bool "multiple with a real error keeps crash classification" false
    (is (Eio.Exn.Multiple [ (interrupt, bt); (Failure "real crash", bt) ]));
  check bool "empty multiple is not an interrupt" false
    (is (Eio.Exn.Multiple []));
  check bool "unrelated exception" false (is (Failure "boom"))
;;

let test_operator_interrupt_combined_shape_settles_as_typed_cancel () =
  (* #28868 review P1: Eio combines the switch failure with what cancelled
     fibers raise into [Multiple] (finalizers add [Finally_raised]). The
     wrapper ladder must classify the combined shape too. *)
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let operation_executor ~sw:_ ~keeper_name:_ ~claim =
    match claim () with
    | Error error ->
      Keeper_operation_runner.Operation_failed
        { kind = Chat_operation.Store_unavailable
        ; detail = Keeper_owner_error.error_to_string error
        ; issue = None; outcome_ref = None
        }
    | Ok None -> failwith "missing FIFO head"
    | Ok (Some (_ : Chat_operation.t)) ->
      let bt = Printexc.get_callstack 0 in
      raise
        (Eio.Exn.Multiple
           [ (Eio.Cancel.Cancelled Keeper_registry_types.Operator_interrupt, bt)
           ; ( Stdlib.Fun.Finally_raised
                 (Eio.Cancel.Cancelled Keeper_registry_types.Operator_interrupt)
             , bt )
           ])
  in
  let owner =
    owner_ok
      (start_owner_with_executor
         ~sw
         ~store:{ replace = (fun _ -> Ok ()); remove = (fun _ -> Ok ()) }
         ~operation_executor:(Some operation_executor)
         ~keeper_name:"operator-interrupt-combined"
         ~initial_meta:(Some (make_meta "operator-interrupt-combined"))
         ())
  in
  let operation_id = operation_id "kmsg-operator-interrupt-combined" in
  ignore
    (owner_ok
       (Keeper_owner.submit_operation
          owner
          ~operation_id
          ~source:operation_source
          ~input:(operation_input "interrupt me, combined")));
  let terminal = await_terminal owner operation_id 1_000 in
  match terminal.state with
  | Chat_operation.Failed { failure = { kind; detail; _ }; _ } ->
    check string
      "combined-shape failure kind"
      "Turn_cancelled"
      (Chat_operation.failure_kind_to_string kind);
    check string
      "combined-shape detail"
      Keeper_registry_types.operator_interrupt_detail
      detail
  | _ -> fail "combined-shape interrupt did not settle the operation as failed"
;;

(* A durable Running row can have no child in this process: a restart keeps an
   inherited row Running until its journal is read, and a refused settle keeps
   one Running after the slot is released. An autonomous cycle may then hold
   the slot while the operation id still reads as running. The operation-id
   stop must not cancel that cycle; the observed-turn stop, which names the
   slot's own occupant, still does. *)
let test_operation_id_interrupt_leaves_an_autonomous_slot_holder_alone () =
  with_native_restart_store "autonomous-slot-holder" @@ fun path ->
  let operation, _call = seed_active_native_call ~path ~name:"autonomous-slot-holder"
      ~call_id:"019a0010-1000-7000-8000-000000000020" ~requeued:false in
  let stuck_id = operation.operation_id in
  Eio.Switch.run @@ fun sw ->
  (* No settlement reads the journal here, so the inherited row stays Running
     and no child of this process holds it. *)
  let owner = start_restart_owner ~sw ~path ~name:"autonomous-slot-holder" in
  (match (Keeper_owner.operation_projection owner).running_operation_id with
   | Some running ->
     check bool "the inherited row is running" true
       (Chat_operation.Operation_id.equal running stuck_id)
   | None -> fail "the inherited row is not running");
  check bool "no child holds the slot" true (Option.is_none (Keeper_owner.turn_in_flight owner));
  let autonomous_started, resolve_autonomous_started = Eio.Promise.create () in
  let release_autonomous, resolve_release_autonomous = Eio.Promise.create () in
  let autonomous_result = Eio.Stream.create 1 in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Stream.add autonomous_result
      (Keeper_owner.run_autonomous_turn owner (fun () ->
         Eio.Promise.resolve resolve_autonomous_started ();
         try Eio.Promise.await release_autonomous; `Completed with
         | exn when Keeper_registry_types.is_operator_interrupt exn -> `Cancelled)));
  Eio.Promise.await autonomous_started;
  (match Keeper_owner.turn_in_flight owner with
   | Some { lane = Keeper_turn_slot.Autonomous; _ } -> ()
   | Some { lane = Keeper_turn_slot.Chat_operation | Keeper_turn_slot.Maintenance; _ } | None ->
     fail "the autonomous cycle does not hold the slot");
  (match interrupt_turn owner (Keeper_turn_slot.Direct_operation stuck_id) with
   | Keeper_turn_slot.Operation_slot_held_by_autonomous_turn -> ()
   | Keeper_turn_slot.Operation_interrupt_signalled -> fail "the operation id cancelled the autonomous cycle"
   | Keeper_turn_slot.Operation_not_current _ | Keeper_turn_slot.Operation_settling | Keeper_turn_slot.Operation_maintenance_running
   | Keeper_turn_slot.Operation_interrupt_failed _ ->
     fail "the operation id stop did not report the autonomous slot holder");
  check bool "the autonomous cycle keeps the slot" true
    (Option.is_some (Keeper_owner.turn_in_flight owner));
  (match fst (owner_ok (Keeper_owner.interrupt_turn owner
     (Keeper_turn_slot.Observed_turn { interrupt_token = observed_token owner }))) with
   | Keeper_turn_slot.Interrupt_result Keeper_turn_slot.Operation_interrupt_signalled -> ()
   | Keeper_turn_slot.Interrupt_result _ | Keeper_turn_slot.Pending_admission_paused ->
     fail "the observed-turn stop no longer reaches the autonomous cycle");
  (match Eio.Stream.take autonomous_result with
   | Ok (`Ran `Cancelled) | Ok `Interrupted -> ()
   | Ok (`Ran `Completed) -> fail "the observed-turn stop did not cancel the cycle"
   | Ok (`Busy _) -> fail "the autonomous cycle was refused the slot"
   | Error error -> fail ("autonomous cycle failed: " ^ Keeper_owner_error.error_to_string error));
  Eio.Promise.resolve resolve_release_autonomous ()
;;

let suites =
  [ ( "running and stopping operations"
    , [ test_case
            "operation executor claims latest input and drains FIFO"
            `Quick
            test_operation_executor_claims_latest_input_and_drains_fifo
      ; test_case
            "operation executor exception is terminal and next runs"
            `Quick
            test_operation_executor_exception_is_terminal_and_next_runs
      ; test_case "an exception during teardown keeps the returned effect and turn"
          `Quick test_returned_effect_survives_teardown
      ; test_case
            "operator interrupt settles as typed cancel"
            `Quick
            test_operator_interrupt_settles_as_typed_cancel
      ; test_case
            "a cancellation of the turn's own fails the request"
            `Quick
            test_a_cancellation_of_the_turns_own_fails_the_request
      ; test_case
            "stale exact interrupt cannot cancel replacement"
            `Quick
            test_exact_operation_interrupt_cannot_cancel_its_replacement
      ; test_case "chat stop cancels the turn and the queue continues" `Quick
            test_chat_interrupt_cancels_the_turn_and_the_queue_continues
      ; test_case "stale chat stop cannot cancel a successor" `Quick
            test_stale_chat_interrupt_cannot_cancel_a_successor
      ; test_case "chat stop during the settle has nothing to cancel" `Quick
            test_chat_interrupt_during_settle_has_nothing_to_cancel
      ; test_case "background maintenance yields to queued chat" `Quick
            test_background_maintenance_defers_to_queued_chat
      ; test_case "chat stop leaves a maintenance run alone" `Quick
            test_chat_stop_leaves_a_maintenance_run_alone
      ; test_case "chat stop after a failed settle names nothing current" `Quick
            test_chat_stop_after_a_failed_settle_names_nothing_current
      ; test_case "second stop during teardown still signals" `Quick
            test_second_stop_during_teardown_still_signals
      ; test_case "a server stop keeps an operator's cancel" `Quick
            test_a_server_stop_keeps_an_operators_cancel
      ; test_case "observed Esc cancels request-owned stalled HTTP" `Quick
            test_observed_stop_cancels_request_owned_stalled_http
      ; test_case "interactive Enter consumes input after cancelling stalled HTTP" `Quick
            test_interactive_enter_replaces_request_owned_stalled_http
      ; test_case "interactive admission honors stop and replay authority" `Quick test_interactive_admission_respects_stop_authority
      ; test_case "Esc before interactive POST retains paused admission" `Quick test_stop_before_interactive_admission_retains_message
      ; test_case "pending admission stop cannot pause another active child" `Quick test_pending_stop_cannot_pause_different_active_child
      ; test_case
            "is_operator_interrupt unwraps every shape"
            `Quick
            test_is_operator_interrupt_unwraps_every_shape
      ; test_case
            "combined-shape operator interrupt settles as typed cancel"
            `Quick
            test_operator_interrupt_combined_shape_settles_as_typed_cancel
      ; test_case "operation id stop leaves an autonomous slot holder alone" `Quick
            test_operation_id_interrupt_leaves_an_autonomous_slot_holder_alone
      ; test_case "Esc resolves batch member before wire binding" `Quick (test_batch_member_interrupt_before_wire_binding ~interactive:false)
      ; test_case "interactive Enter resolves batch member before wire binding" `Quick (test_batch_member_interrupt_before_wire_binding ~interactive:true)
      ; test_case
            "an interrupt ends a turn waiting on its own owner"
            `Quick
            test_an_interrupt_ends_a_turn_waiting_on_its_own_owner
      ; test_case
            "a turn is not in the trace that started its owner"
            `Quick
            test_a_turn_is_not_in_the_trace_that_started_its_owner
      ; test_case
            "a cancelled caller leaves a stop that waits for the child"
            `Quick
            test_a_cancelled_caller_leaves_a_stop_that_waits_for_the_child
      ; test_case "autonomous operator interrupt is a typed outcome" `Quick
            test_autonomous_operator_interrupt_is_a_typed_outcome
      ] )
  ]
