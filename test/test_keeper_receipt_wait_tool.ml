(** The [keeper_receipt_wait] tool.

    A call checks the request and answers with the wait the turn ends on. It
    records nothing: the wait joins the execution record with the turn's
    checkpoint. These cases run the handler against real request records and
    a real outbox, and run the tool through the bundle a Keeper turn builds, so
    the terminal state the turn reads is the one the tool left. *)

open Alcotest
open Masc

module Outbox = Keeper_client_tool_outbox
module Background = Keeper_execute_background.For_testing

let () = Mirage_crypto_rng_unix.use_default ()
let keeper_name = "wait-tool-keeper"
let keeper_id = Keeper_id.Uid.generate ()

let meta () : Keeper_meta_contract.keeper_meta =
  match
    Masc_test_deps.meta_of_json_fixture
      (`Assoc
        [ "name", `String keeper_name
        ; "trace_id", `String "trace-wait-tool"
        ; "activation_mode", `String "manual"
        ])
  with
  | Ok meta -> { meta with keeper_id = Some keeper_id }
  | Error err -> fail ("meta_of_json failed: " ^ err)
;;

let get = function Ok value -> value | Error detail -> fail detail

(* The producer context a background Execute run keeps in its request record. *)
let context_for keeper_id =
  Background.request_context
    { keeper_id
    ; arguments = `Assoc [ "command", `String "sleep 30" ]
    ; origin = Keeper_continuation_channel.unrouted "wait tool fixture"
    ; made_in = None
    }
;;

let execute_context = context_for keeper_id

let with_workspace f =
  let base_path = Filename.temp_file "masc_receipt_wait_tool_" "" in
  Unix.unlink base_path;
  Unix.mkdir base_path 0o700;
  let base_path = try Unix.realpath base_path with Unix.Unix_error _ -> base_path in
  Fun.protect
    ~finally:(fun () -> ignore (Sys.command (Filename.quote_command "rm" [ "-rf"; base_path ])))
    (fun () ->
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Masc_test_deps.init_eio_clock ~sw env;
           Fs_compat.set_fs (Eio.Stdenv.fs env);
           let config = Workspace.default_config base_path in
           ignore (Workspace.init config ~agent_name:(Some keeper_name));
           f ~sw ~clock:(Eio.Stdenv.clock env) config)))
;;

let answer body : Keeper_msg_async.answer =
  { disposition = Tool_result.Completed (); output = `String body }
;;

(* The receipt is written nowhere, as one that another turn acknowledged. *)
let submit ~sw ~base_path ?request_context f =
  match
    Keeper_msg_async.submit
      ?request_context
      ~tell:(fun _ -> Ok ())
      ~wake:ignore
      ~background_sw:sw
      ~base_path
      ~caller:keeper_name
      ~f
      ~keeper_name
      ()
  with
  | Ok request_id -> request_id
  | Error error ->
    fail (Yojson.Safe.to_string (Keeper_msg_async.submit_error_to_json error))
;;

let wait_until_ended ~clock ~base_path request_id =
  Eio.Time.with_timeout_exn clock 15. (fun () ->
    let rec loop () =
      match
        Keeper_msg_async.load_canonical_request ~base_path ~caller:keeper_name request_id
      with
      | Keeper_msg_async.Found (Closed _) -> ()
      | Keeper_msg_async.Found (Open _) | Keeper_msg_async.Absent
      | Keeper_msg_async.Unreadable _ | Keeper_msg_async.Rejected _ ->
        Eio.Time.sleep clock 0.01;
        loop ()
    in
    loop ())
;;

let args request_id = `Assoc [ "request_id", `String request_id ]
let schedule_args schedule_id = `Assoc [ "schedule_id", `String schedule_id ]

(* The chat execution the calls below serve. *)
let chat_scope =
  match Keeper_chat_operation.Operation_id.of_string "kmsg-wait-tool-chat" with
  | Ok id -> Keeper_execution_scope_id.direct_operation id
  | Error detail -> fail detail
;;

let call ?(execution_scope = Some chat_scope) config args =
  Keeper_tool_receipt_wait.handle ~config ~meta:(meta ()) ~execution_scope ~args
;;

let refusal_class (execution : Keeper_tool_execution.t) =
  match execution.disposition with
  | Tool_result.Failed class_ -> class_
  | Tool_result.Completed () | Tool_result.Deferred () ->
    fail "expected a refusal, got a result that went through"
;;

let expect_refused ~class_ label execution =
  check bool label true (refusal_class execution = class_);
  check bool (label ^ " has no receipt") true
    (Option.is_none execution.Keeper_tool_execution.terminal_effect_receipt)
;;

let expect_wait ~request_id label (execution : Keeper_tool_execution.t) =
  (match execution.disposition with
   | Tool_result.Completed () -> ()
   | Tool_result.Deferred () | Tool_result.Failed _ -> fail (label ^ ": the call did not complete"));
  match execution.terminal_effect_receipt with
  | Some (Keeper_tool_execution.Receipt_wait_requested { first; later }) ->
    check (list string) (label ^ " names the request") [ request_id ] (first :: later)
  | Some (Keeper_tool_execution.Surface_post_completed _) | None ->
    fail (label ^ ": the result carries no wait")
;;

let test_arguments_are_exact () =
  with_workspace (fun ~sw:_ ~clock:_ config ->
    List.iter
      (fun (label, input) ->
         expect_refused ~class_:Tool_result.Policy_rejection label (call config input))
      [ "no request_id", `Assoc []
      ; "empty request_id", args ""
      ; "request_id is not a string", `Assoc [ "request_id", `Int 1 ]
      ; ( "an extra field"
        , `Assoc [ "request_id", `String "kmsg-a"; "timeout", `Int 5 ] )
      ; "not an object", `String "kmsg-a"
      ; "empty schedule_id", schedule_args ""
      ; "schedule_id is not a string", `Assoc [ "schedule_id", `Int 1 ]
      ; ( "a run and a schedule"
        , `Assoc [ "request_id", `String "kmsg-a"; "schedule_id", `String "sched-a" ] )
      ])
;;

let test_unknown_request_is_refused () =
  with_workspace (fun ~sw:_ ~clock:_ config ->
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "no record for the request"
      (call config (args "kmsg-never-submitted")))
;;

let test_request_of_another_producer_is_refused () =
  with_workspace (fun ~sw ~clock config ->
    let base_path = config.Workspace.base_path in
    let request_id =
      submit ~sw ~base_path (fun ~request_id:_ _ -> answer "done")
    in
    wait_until_ended ~clock ~base_path request_id;
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "a request that is not a background Execute run"
      (call config (args request_id)))
;;

let test_a_new_keeper_cannot_wait_for_its_predecessor () =
  with_workspace (fun ~sw ~clock:_ config ->
    let base_path = config.Workspace.base_path in
    let release, resolve_release = Eio.Promise.create () in
    let request_context = context_for (Keeper_id.Uid.generate ()) in
    let request_id =
      submit ~sw ~base_path ~request_context (fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    let result = call config (args request_id) in
    Eio.Promise.resolve resolve_release ();
    expect_refused ~class_:Tool_result.Workflow_rejection "a prior Keeper's run" result)
;;

let test_running_run_is_waited_for () =
  with_workspace (fun ~sw ~clock:_ config ->
    let base_path = config.Workspace.base_path in
    let release, resolve_release = Eio.Promise.create () in
    let request_id =
      submit ~sw ~base_path ~request_context:execute_context (fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    expect_wait ~request_id "a run that is still working" (call config (args request_id));
    Eio.Promise.resolve resolve_release ())
;;

(* A call from a run that serves no chat execution has no turn to end on the
   receipt, so it is refused and records nothing. *)
let test_a_call_without_a_chat_execution_is_refused () =
  with_workspace (fun ~sw ~clock:_ config ->
    let base_path = config.Workspace.base_path in
    let release, resolve_release = Eio.Promise.create () in
    let request_id =
      submit ~sw ~base_path ~request_context:execute_context (fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "a call with no chat execution"
      (call ~execution_scope:None config (args request_id));
    (* The scope comes first: a call that names nothing is refused for the
       missing chat execution too, before its arguments are read. *)
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "a call with no chat execution and no target"
      (call ~execution_scope:None config (`Assoc []));
    Eio.Promise.resolve resolve_release ())
;;

(* A run is closed only after its receipt was written. A closed run with no
   receipt in the outbox had its receipt delivered and acknowledged already, so
   there is nothing to wait for. *)
let test_ended_run_is_waited_for_only_while_its_receipt_is_there () =
  with_workspace (fun ~sw ~clock config ->
    let base_path = config.Workspace.base_path in
    let request_id =
      submit ~sw ~base_path ~request_context:execute_context (fun ~request_id:_ _ ->
        answer "done")
    in
    wait_until_ended ~clock ~base_path request_id;
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "an ended run with no receipt"
      (call config (args request_id));
    get
      (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
         ~base_path
         ~keeper_name
         (Background.receipt
            ~request_id
            ~arguments:(`Assoc [])
            (Keeper_msg_async.Cut_off { reason = "The server stopped." })));
    expect_wait ~request_id "an ended run whose receipt is waiting" (call config (args request_id)))
;;

let runner_tick_sec = 1.0

let actor kind id : Schedule_domain.actor = { id; kind; display_name = None }

(* The key a receipt-delivering schedule holds in its body. It is a schedule's
   own name, never its schedule id. *)
let receipt_key_of schedule_id = "schedule-receipt:wait-tool:" ^ schedule_id

let typed_key schedule_id =
  get (Schedule_supported_kinds.receipt_key_of_string (receipt_key_of schedule_id))
;;

let keeper_wake_payload ~keeper ~delivery ~receipt_key =
  `Assoc
    [ "kind", `String "masc.keeper_wake"
    ; ( "body"
      , `Assoc
          ([ "keeper_name", `String keeper
           ; "title", `String "Run result"
           ; "message", `String "check the run"
           ; "delivery", `String delivery
           ]
           @ (match receipt_key with
              | None -> []
              | Some key -> [ "receipt_key", `String key ])) )
    ]
;;

let create_schedule config ~schedule_id ~keeper ~delivery ~receipt_key =
  match
    Schedule_service.create
      config
      ~now:100.0
      ~runner_tick_sec
      ~schedule_id
      ~requested_at:100.0
      ~requested_by:(actor Schedule_domain.Human_operator "operator")
      ~scheduled_by:(actor Schedule_domain.Automated_actor keeper)
      ~due_at:10_000.0
      ~payload:(keeper_wake_payload ~keeper ~delivery ~receipt_key)
      ~source:Schedule_domain.Operator_request
      ()
  with
  | Ok _ -> ()
  | Error err -> fail ("create failed: " ^ Schedule_service.service_error_to_string err)
;;

let cancel_schedule config ~schedule_id =
  match
    Schedule_service.cancel
      config
      ~authority:Schedule_store.Operator_authority
      ~schedule_id
      ~cancelled_by:(actor Schedule_domain.Human_operator "operator")
      ~reason:"fixture"
      ~withdraw_queued_wakes:(fun _ _ -> Ok ())
  with
  | Ok _ -> ()
  | Error err -> fail ("cancel failed: " ^ Schedule_service.service_error_to_string err)
;;

(* A schedule named by [schedule_id] is waited for while its wake can still
   write a receipt. Another Keeper's schedule and a queue delivery never will. *)
let test_a_schedule_is_waited_for_while_it_can_write_a_receipt () =
  with_workspace (fun ~sw:_ ~clock:_ config ->
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "no schedule has this id"
      (call config (schedule_args "sched-never-created"));
    create_schedule config ~schedule_id:"sched-queue" ~keeper:keeper_name ~delivery:"queue"
      ~receipt_key:None;
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "a wake that delivers a queue message"
      (call config (schedule_args "sched-queue"));
    create_schedule config ~schedule_id:"sched-other" ~keeper:"another-keeper"
      ~delivery:"receipt" ~receipt_key:(Some (receipt_key_of "sched-other"));
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "a wake of another Keeper"
      (call config (schedule_args "sched-other"));
    create_schedule config ~schedule_id:"sched-receipt" ~keeper:keeper_name
      ~delivery:"receipt" ~receipt_key:(Some (receipt_key_of "sched-receipt"));
    expect_wait ~request_id:(receipt_key_of "sched-receipt")
      "a receipt wake that has not ended, waited for under its key"
      (call config (schedule_args "sched-receipt"));
    create_schedule config ~schedule_id:"배포 결과 #12" ~keeper:keeper_name
      ~delivery:"receipt" ~receipt_key:(Some (receipt_key_of "배포 결과 #12"));
    expect_wait ~request_id:(receipt_key_of "배포 결과 #12")
      "a schedule id a request id cannot hold"
      (call config (schedule_args "배포 결과 #12")))
;;

(* An ended wake that left no receipt in the outbox has nothing to deliver. One
   whose receipt is waiting is read by the next run. *)
let test_an_ended_schedule_is_waited_for_only_while_its_receipt_is_there () =
  with_workspace (fun ~sw:_ ~clock:_ config ->
    let base_path = config.Workspace.base_path in
    create_schedule config ~schedule_id:"sched-ended" ~keeper:keeper_name
      ~delivery:"receipt" ~receipt_key:(Some (receipt_key_of "sched-ended"));
    cancel_schedule config ~schedule_id:"sched-ended";
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "an ended wake with no receipt"
      (call config (schedule_args "sched-ended"));
    get
      (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
         ~base_path
         ~keeper_name
         (Keeper_schedule_receipt.receipt
            ~receipt_key:(typed_key "sched-ended")
            (Keeper_schedule_receipt.Delivered
               { schedule_id = "sched-ended"; message = "done"; made_in = []; trace_id = None })));
    expect_wait ~request_id:(receipt_key_of "sched-ended")
      "an ended wake whose receipt is waiting"
      (call config (schedule_args "sched-ended")))
;;

(* The schedule ended without writing a receipt of its own, and a receipt of
   another producer carries the same text as its schedule id. That receipt is
   not this schedule's, so there is nothing to wait for. Under the schedule id
   alone it would have been taken for the schedule's own. *)
let test_a_receipt_under_the_schedule_id_is_not_the_schedules () =
  with_workspace (fun ~sw:_ ~clock:_ config ->
    let base_path = config.Workspace.base_path in
    create_schedule config ~schedule_id:"sched-again" ~keeper:keeper_name
      ~delivery:"receipt" ~receipt_key:(Some (receipt_key_of "sched-again"));
    cancel_schedule config ~schedule_id:"sched-again";
    get
      (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
         ~base_path
         ~keeper_name
         { Outbox.thread_id = "execute_background"
         ; turn_id = "sched-again"
         ; call_id = "sched-again"
         ; tool_name = "tool_execute"
         ; arguments = Outbox.Unknown
         ; response = `Assoc [ "request_id", `String "sched-again" ]
         });
    expect_refused
      ~class_:Tool_result.Workflow_rejection
      "an ended wake whose outbox holds only another producer's receipt"
      (call config (schedule_args "sched-again"));
    get
      (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
         ~base_path
         ~keeper_name
         (Keeper_schedule_receipt.receipt
            ~receipt_key:(typed_key "sched-again")
            (Keeper_schedule_receipt.Delivered
               { schedule_id = "sched-again"; message = "done"; made_in = []; trace_id = None })));
    expect_wait ~request_id:(receipt_key_of "sched-again")
      "the same wake once its own receipt is there"
      (call config (schedule_args "sched-again")))
;;

(* The tool runs through the bundle a turn builds. The call leaves the wait in
   the terminal state the turn reads, and a refused call leaves it open. *)
let bundle_for ?(execution_scope = Some chat_scope) ?accepted_receipt_waits config =
  Keeper_tools_agent_core_bundle.make_tool_bundle_for_capability_surface
    ~principal:None
    ~turn_sandbox_factory:(Keeper_sandbox_factory.create ~config ~meta:(meta ()) ())
    ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
    ?execution_scope
    ?accepted_receipt_waits
    ~release_post:(fun _ ~draft:_ -> Ok ())
    ~config
    ~meta:(meta ())
    ~publication_recovery:
      { Keeper_publication_recovery_availability.provider =
          Keeper_publication_recovery_availability.non_runtime_provider
      ; keeper_name
      }
    ~ctx_snapshot:
      (Keeper_context_runtime.create ~eio:false ~system_prompt:"receipt wait fixture")
    ()
  |> Result.get_ok
;;

let invoke (tool : Agent_core.Tool.t) input =
  let invocation =
    Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"toolu-receipt-wait"
      ~turn:0
      ~schedule:
        { planned_index = 0
        ; batch_index = 0
        ; batch_size = 1
        ; execution_mode = Agent_core.Tool_contract.Serial
        }
      ~completion:(Agent_core.Tool.completion tool)
  in
  Agent_core.Tool.execute ~invocation tool input
;;

let wait_tool (bundle : Keeper_tools_agent_core.tool_bundle) =
  match
    List.find_opt
      (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name "keeper_receipt_wait")
      bundle.agent_core_tools
  with
  | Some tool -> tool
  | None -> fail "the bundle does not offer keeper_receipt_wait"
;;

let test_bundle_keeps_the_wait_in_the_terminal_state () =
  with_workspace (fun ~sw ~clock:_ config ->
    let base_path = config.Workspace.base_path in
    let release, resolve_release = Eio.Promise.create () in
    let request_id =
      submit ~sw ~base_path ~request_context:execute_context (fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    let bundle = bundle_for config in
    Fun.protect ~finally:bundle.cleanup (fun () ->
      let tool = wait_tool bundle in
      (match invoke tool (args "kmsg-never-submitted") with
       | Ok _ | Error _ -> ());
      (match bundle.terminal_effect_state () with
       | Keeper_tools_agent_core.Terminal_effect_open -> ()
       | Keeper_tools_agent_core.Deferred_tool_result
       | Keeper_tools_agent_core.External_effect_deferred
       | Keeper_tools_agent_core.Terminal_effect_completed _
       | Keeper_tools_agent_core.Terminal_effect_failed _ ->
         fail "a refused wait changed the terminal state");
      (match invoke tool (args request_id) with
       | Ok _ -> ()
       | Error error -> fail error.Agent_core.Types.message);
      (match bundle.terminal_effect_state () with
       | Keeper_tools_agent_core.Terminal_effect_completed
           (Keeper_tool_execution.Receipt_wait_requested { first; later }) ->
         check (list string) "the terminal state names the request" [ request_id ] (first :: later)
       | Keeper_tools_agent_core.Terminal_effect_open
       | Keeper_tools_agent_core.Deferred_tool_result
       | Keeper_tools_agent_core.External_effect_deferred
       | Keeper_tools_agent_core.Terminal_effect_completed
           (Keeper_tool_execution.Surface_post_completed _)
       | Keeper_tools_agent_core.Terminal_effect_failed _ ->
         fail "the completed wait is not in the terminal state"));
    Eio.Promise.resolve resolve_release ())
;;

(* A turn can call the wait more than once, and each success tells the model
   the turn waits for that request. The turn records every request a call
   accepted, once, in the order asked; a refused call records nothing. *)
let test_every_accepted_wait_is_kept () =
  with_workspace (fun ~sw ~clock config ->
    let base_path = config.Workspace.base_path in
    (* One run has ended with its receipt in the outbox; the other still works.
       They are started one after the other, because the request lane takes one
       submission at a time. *)
    let ended =
      submit ~sw ~base_path ~request_context:execute_context (fun ~request_id:_ _ ->
        answer "done")
    in
    wait_until_ended ~clock ~base_path ended;
    get
      (Outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt")
         ~base_path
         ~keeper_name
         (Background.receipt
            ~request_id:ended
            ~arguments:(`Assoc [])
            (Keeper_msg_async.Cut_off { reason = "The server stopped." })));
    let release, resolve_release = Eio.Promise.create () in
    let running =
      submit ~sw ~base_path ~request_context:execute_context (fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    let first = ended in
    let second = running in
    let bundle = bundle_for config in
    Fun.protect ~finally:bundle.cleanup (fun () ->
      let tool = wait_tool bundle in
      let accepted =
        List.filter_map
          (fun request_id ->
             match invoke tool (args request_id) with
             | Ok _ -> Some request_id
             | Error _ -> None)
          [ first; "kmsg-never-submitted"; second; first ]
      in
      check (list string) "the model saw these calls succeed" [ first; second; first ] accepted;
      let waited =
        match bundle.terminal_effect_state () with
        | Keeper_tools_agent_core.Terminal_effect_completed receipt ->
          Keeper_receipt_wait_resolution.obligations_of_terminal_effect (Some receipt)
          |> get
          |> List.map (fun (obligation : Keeper_semantic_execution.receipt_obligation) ->
            obligation.request_id)
        | Keeper_tools_agent_core.Terminal_effect_open
        | Keeper_tools_agent_core.Deferred_tool_result
        | Keeper_tools_agent_core.External_effect_deferred
        | Keeper_tools_agent_core.Terminal_effect_failed _ ->
          fail "the accepted waits are not in the terminal state"
      in
      check bool "every accepted wait has an entry to record" true
        (List.for_all (fun request_id -> List.mem request_id waited) accepted);
      check (list string) "once each, in the order asked" [ first; second ] waited);
    Eio.Promise.resolve resolve_release ())
;;

(* What the journal of a native call holds of a call that returned. *)
let settled_call ?(tool_name = "keeper_receipt_wait") outcome content
  : Agent_core.Agent.Execution_projection.settled_tool_invocation
  =
  let tool_use_id = "toolu-settled" in
  { invocation =
      Agent_core.Tool_contract.Invocation.create
        ~tool_use_id
        ~turn:0
        ~schedule:
          { planned_index = 0
          ; batch_index = 0
          ; batch_size = 1
          ; execution_mode = Agent_core.Tool_contract.Serial
          }
        ~completion:Agent_core.Tool_contract.Continue_after_success
  ; tool_name
  ; input = `Assoc []
  ; result =
      Llm_provider.Types.ToolResult
        { tool_use_id; content; outcome; json = None; content_blocks = None }
  ; attempt_admitted = true
  ; settlement_seq = 0
  }
;;

(* The first of two waits is accepted and its answer is in the journal when the
   process dies. The next process returns that answer without running the tool,
   so its bundle takes the wait from the journal. The turn ends on it, and the
   second wait joins it. A refused wait and the result of another tool are not
   waits. *)
let test_a_wait_in_the_journal_ends_the_resumed_turn () =
  with_workspace (fun ~sw ~clock:_ config ->
    let base_path = config.Workspace.base_path in
    let release, resolve_release = Eio.Promise.create () in
    let request_id =
      submit ~sw ~base_path ~request_context:execute_context (fun ~request_id:_ _ ->
        Eio.Promise.await release;
        answer "done")
    in
    create_schedule config ~schedule_id:"sched-journal" ~keeper:keeper_name
      ~delivery:"receipt" ~receipt_key:(Some (receipt_key_of "sched-journal"));
    let first_process = bundle_for config in
    let settled =
      Fun.protect ~finally:first_process.cleanup (fun () ->
        List.map
          (fun input ->
             match invoke (wait_tool first_process) input with
             | Ok { Agent_core.Types.content; _ } ->
               settled_call Llm_provider.Types.Tool_succeeded content
             | Error error ->
               settled_call
                 (Llm_provider.Types.Tool_failed
                    { failure_kind = Llm_provider.Types.Non_retryable_tool_error
                    ; error_class = None
                    })
                 error.Agent_core.Types.message)
          [ args "kmsg-never-submitted"; schedule_args "sched-journal" ])
    in
    let other =
      settled_call ~tool_name:"keeper_note_set" Llm_provider.Types.Tool_succeeded "noted"
    in
    let accepted = get (Keeper_tool_receipt_wait.accepted_waits (other :: settled)) in
    check (list string) "the journal names the accepted wait"
      [ receipt_key_of "sched-journal" ]
      accepted;
    check bool "an answer that cannot be read is not dropped" true
      (Result.is_error
         (Keeper_tool_receipt_wait.accepted_waits
            [ settled_call Llm_provider.Types.Tool_succeeded "waiting" ]));
    let next_process = bundle_for ~accepted_receipt_waits:accepted config in
    Fun.protect ~finally:next_process.cleanup (fun () ->
      let waited () =
        match next_process.terminal_effect_state () with
        | Keeper_tools_agent_core.Terminal_effect_completed
            (Keeper_tool_execution.Receipt_wait_requested { first; later }) -> first :: later
        | Keeper_tools_agent_core.Terminal_effect_open
        | Keeper_tools_agent_core.Deferred_tool_result
        | Keeper_tools_agent_core.External_effect_deferred
        | Keeper_tools_agent_core.Terminal_effect_completed
            (Keeper_tool_execution.Surface_post_completed _)
        | Keeper_tools_agent_core.Terminal_effect_failed _ ->
          fail "the recorded wait is not in the terminal state"
      in
      check (list string) "the next process holds the recorded wait" accepted (waited ());
      check bool "its turn ends at the first tool boundary" true
        (Keeper_tool_terminal_boundary.decision (next_process.terminal_effect_state ())
         = Ok (Runtime_agent.Yield Runtime_agent.Durable_stimulus_waiting));
      (match invoke (wait_tool next_process) (args request_id) with
       | Ok _ -> ()
       | Error error -> fail error.Agent_core.Types.message);
      check (list string) "the second wait joins it" (accepted @ [ request_id ]) (waited ()));
    Eio.Promise.resolve resolve_release ())
;;

(* A post is the terminal effect of its turn and a wait is not one: Agent Core
   admits a terminal tool only alone in its batch. So a post and a wait never
   run in one batch, and a wait cannot be accepted and then lost to a post. *)
let test_a_post_cannot_share_a_batch_with_a_wait () =
  with_workspace (fun ~sw:_ ~clock:_ config ->
    let bundle = bundle_for config in
    Fun.protect ~finally:bundle.cleanup (fun () ->
      let completion name =
        match
          List.find_opt
            (fun (tool : Agent_core.Tool.t) -> String.equal tool.schema.name name)
            bundle.agent_core_tools
        with
        | Some tool -> Agent_core.Tool.completion tool
        | None -> fail (name ^ " is not offered by the bundle")
      in
      (match completion "keeper_surface_post" with
       | Agent_core.Tool_contract.Terminal_after_success _ -> ()
       | Agent_core.Tool_contract.Continue_after_success ->
         fail "a post does not end its batch");
      match completion "keeper_receipt_wait" with
      | Agent_core.Tool_contract.Continue_after_success -> ()
      | Agent_core.Tool_contract.Terminal_after_success _ ->
        fail "a wait claims to be a terminal tool"))
;;

(* Every run is offered the wait, whether or not it serves a chat execution:
   the tool array is part of the request prefix a provider caches. A turn
   captures its descriptors without the scope
   ([Keeper_turn_tool_authority.capture]), and the bundle
   hands the scope to the tool handlers only. So a run that serves a chat
   execution and one that does not send the same tool array. A call from a
   run that serves none is refused before anything is read (above). *)
let test_every_run_is_offered_the_wait () =
  let names descriptors =
    List.map (fun (descriptor : Keeper_tool_descriptor.t) -> descriptor.internal_name) descriptors
  in
  check bool "a turn's captured descriptors offer the wait" true
    (List.mem "keeper_receipt_wait" (names (Keeper_tool_descriptor.all_descriptors ())));
  with_workspace (fun ~sw:_ ~clock:_ config ->
    let serves_chat = bundle_for config in
    let serves_none = bundle_for ~execution_scope:None config in
    Fun.protect
      ~finally:(fun () ->
        serves_chat.cleanup ();
        serves_none.cleanup ())
      (fun () ->
         let wire tools =
           List.map
             (fun (tool : Agent_core.Tool.t) ->
                Yojson.Safe.to_string (Agent_core.Types.tool_schema_to_json tool.schema))
             tools
         in
         check bool "the bundle of a run with no chat execution offers the wait" true
           (List.exists
              (fun (tool : Agent_core.Tool.t) ->
                 String.equal tool.schema.name "keeper_receipt_wait")
              serves_none.tools);
         check (list string) "Agent Core sends the same tool array with or without a chat execution"
           (wire serves_chat.agent_core_tools) (wire serves_none.agent_core_tools);
         check (list string) "an official client gets the same tools with or without one"
           (wire serves_chat.tools) (wire serves_none.tools)))
;;

let () =
  run
    "keeper receipt wait tool"
    [ ( "check"
      , [ test_case "arguments are exact" `Quick test_arguments_are_exact
        ; test_case "an unknown request is refused" `Quick test_unknown_request_is_refused
        ; test_case "a request of another producer is refused" `Quick
            test_request_of_another_producer_is_refused
        ; test_case "a new Keeper cannot wait for its predecessor" `Quick
            test_a_new_keeper_cannot_wait_for_its_predecessor
        ; test_case "a run that is still working is waited for" `Quick
            test_running_run_is_waited_for
        ; test_case "a schedule is waited for while it can write a receipt" `Quick
            test_a_schedule_is_waited_for_while_it_can_write_a_receipt
        ; test_case "an ended schedule is waited for only while its receipt is there" `Quick
            test_an_ended_schedule_is_waited_for_only_while_its_receipt_is_there
        ; test_case "a receipt under the schedule id is not the schedule's" `Quick
            test_a_receipt_under_the_schedule_id_is_not_the_schedules
        ; test_case "a call without a chat execution is refused" `Quick
            test_a_call_without_a_chat_execution_is_refused
        ; test_case "an ended run is waited for only while its receipt is there" `Quick
            test_ended_run_is_waited_for_only_while_its_receipt_is_there
        ] )
    ; ( "bundle"
      , [ test_case "the wait stays in the terminal state" `Quick
            test_bundle_keeps_the_wait_in_the_terminal_state
        ; test_case "every wait a call accepted is kept" `Quick test_every_accepted_wait_is_kept
        ; test_case "a wait in the journal ends the resumed turn" `Quick
            test_a_wait_in_the_journal_ends_the_resumed_turn
        ; test_case "a post cannot share a batch with a wait" `Quick
            test_a_post_cannot_share_a_batch_with_a_wait
        ] )
    ; ( "surface"
      , [ test_case "every run is offered the wait" `Quick test_every_run_is_offered_the_wait ] )
    ]
;;
