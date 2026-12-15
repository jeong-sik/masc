open Agent_core

(* ── Elicitation types ──────────────────────────────────── *)

let test_elicitation_request_basic () =
  let req : Hooks.elicitation_request =
    { question = "What environment?"; schema = None; timeout_s = None }
  in
  Alcotest.(check string) "question" "What environment?" req.question;
  Alcotest.(check bool) "no schema" true (Option.is_none req.schema);
  Alcotest.(check bool) "no timeout" true (Option.is_none req.timeout_s)
;;

let test_elicitation_request_with_schema () =
  let schema =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "env", `Assoc [ "type", `String "string" ] ]
      ]
  in
  let req : Hooks.elicitation_request =
    { question = "Choose environment"; schema = Some schema; timeout_s = Some 30.0 }
  in
  Alcotest.(check bool) "has schema" true (Option.is_some req.schema);
  Alcotest.(check bool)
    "has timeout"
    true
    (match req.timeout_s with
     | Some 30.0 -> true
     | _ -> false)
;;

let test_elicitation_response_answer () =
  let resp = Hooks.Answer (`String "production") in
  match resp with
  | Hooks.Answer (`String s) -> Alcotest.(check string) "answer" "production" s
  | _ -> Alcotest.fail "expected Answer"
;;

let test_elicitation_response_declined () =
  let resp = Hooks.Declined in
  match resp with
  | Hooks.Declined -> ()
  | _ -> Alcotest.fail "expected Declined"
;;

let test_elicitation_response_timeout () =
  let resp = Hooks.Timeout in
  match resp with
  | Hooks.Timeout -> ()
  | _ -> Alcotest.fail "expected Timeout"
;;

(* ── hook_decision ElicitInput ─────────────────────────── *)

let test_hook_decision_elicit_input () =
  let req : Hooks.elicitation_request =
    { question = "Confirm?"; schema = None; timeout_s = Some 10.0 }
  in
  let decision = Hooks.ElicitInput req in
  match decision with
  | Hooks.ElicitInput r -> Alcotest.(check string) "question" "Confirm?" r.question
  | _ -> Alcotest.fail "expected ElicitInput"
;;

let test_hook_decision_to_string () =
  let req : Hooks.elicitation_request =
    { question = "ok?"; schema = None; timeout_s = None }
  in
  let s = Agent_lifecycle.hook_decision_to_string (Hooks.ElicitInput req) in
  Alcotest.(check string) "string" "elicit_input" s
;;

let test_hook_decision_tool_approval () =
  let prompt : Hooks.tool_approval_prompt = { question = "Approve exact tool call?"; because = "policy: unknown tool surface" } in
  let decision = Hooks.ElicitToolApproval prompt in
  match decision with
  | Hooks.ElicitToolApproval returned ->
    Alcotest.(check string) "question" "Approve exact tool call?" returned.question
  | _ -> Alcotest.fail "expected ElicitToolApproval"
;;

let test_hook_decision_tool_approval_to_string () =
  let decision = Hooks.ElicitToolApproval { question = "Approve exact tool call?"; because = "policy: unknown tool surface" } in
  Alcotest.(check string)
    "string"
    "elicit_tool_approval"
    (Agent_lifecycle.hook_decision_to_string decision)
;;

(* ── Elicitation callback ──────────────────────────────── *)

let test_elicitation_callback_answer () =
  let cb : Hooks.elicitation_callback =
    fun req -> Hooks.Answer (`String (Printf.sprintf "answered: %s" req.question))
  in
  let req : Hooks.elicitation_request =
    { question = "env?"; schema = None; timeout_s = None }
  in
  match cb req with
  | Hooks.Answer (`String s) ->
    Alcotest.(check string) "callback answer" "answered: env?" s
  | _ -> Alcotest.fail "expected Answer from callback"
;;

let test_elicitation_callback_declined () =
  let cb : Hooks.elicitation_callback = fun _req -> Hooks.Declined in
  let req : Hooks.elicitation_request =
    { question = "ok?"; schema = None; timeout_s = None }
  in
  match cb req with
  | Hooks.Declined -> ()
  | _ -> Alcotest.fail "expected Declined from callback"
;;

(* ── Event bus ElicitationCompleted ────────────────────── *)

let test_event_bus_elicitation_completed () =
  Eio_main.run
  @@ fun _env ->
  let bus = Event_bus.create () in
  let config =
    Event_bus.subscription_config ~capacity:1 ~overflow:Event_bus.Drop_newest
    |> Result.get_ok
  in
  let sub = Event_bus.subscribe ~config bus in
  Event_bus.publish
    bus
    (Event_bus.mk_event
       (ElicitationCompleted
          { agent_name = "test-agent"
          ; question = "What env?"
          ; response = Hooks.Answer (`String "prod")
          }));
  let events = Event_bus.drain sub in
  Alcotest.(check int) "1 event" 1 (List.length events);
  match (List.hd events).payload with
  | ElicitationCompleted { agent_name; question; _ } ->
    Alcotest.(check string) "agent" "test-agent" agent_name;
    Alcotest.(check string) "question" "What env?" question
  | _ -> Alcotest.fail "expected ElicitationCompleted"
;;

let test_event_bus_filter_agent () =
  Eio_main.run
  @@ fun _env ->
  let bus = Event_bus.create () in
  let config =
    Event_bus.subscription_config ~capacity:1 ~overflow:Event_bus.Drop_newest
    |> Result.get_ok
  in
  let sub = Event_bus.subscribe ~config ~filter:(Event_bus.filter_agent "agent-a") bus in
  Event_bus.publish
    bus
    (Event_bus.mk_event
       (ElicitationCompleted
          { agent_name = "agent-a"; question = "q"; response = Hooks.Declined }));
  Event_bus.publish
    bus
    (Event_bus.mk_event
       (ElicitationCompleted
          { agent_name = "agent-b"; question = "q"; response = Hooks.Declined }));
  let events = Event_bus.drain sub in
  Alcotest.(check int) "filtered to 1" 1 (List.length events)
;;

(* ── Agent.options elicitation field ───────────────────── *)

let test_agent_options_elicitation_default () =
  let opts = Agent.default_options in
  Alcotest.(check bool) "generic default none" true (Option.is_none opts.elicitation);
  Alcotest.(check bool)
    "tool approval default none"
    true
    (Option.is_none opts.tool_approval)
;;

let test_agent_elicit_input_without_callback_pauses () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let schema =
    `Assoc
      [ "type", `String "object"
      ; "properties", `Assoc [ "env", `Assoc [ "type", `String "string" ] ]
      ]
  in
  let request : Hooks.elicitation_request =
    { question = "Which environment?"; schema = Some schema; timeout_s = Some 20.0 }
  in
  let before_turn = function
    | Hooks.BeforeTurn _ -> Hooks.ElicitInput request
    | _ -> Hooks.Continue
  in
  let event_bus = Event_bus.create () in
  let subscription =
    Event_bus.subscribe
      ~config:
        (Event_bus.subscription_config
           ~capacity:8
           ~overflow:Event_bus.Drop_newest
         |> Result.get_ok)
      event_bus
  in
  let options =
    { Agent.default_options with
      hooks = { Hooks.empty with before_turn = Some before_turn }
    ; event_bus = Some event_bus
    }
  in
  let config =
    { (Types.default_config ~model:"test-model") with name = "human-reviewer" }
  in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config ~options () in
  let checkpoint_owner =
    match Agent.run ~sw agent "deploy" with
    | Error (Error.Agent (Error.InputRequired input)) ->
      (match input.participant_name with
       | Some participant ->
         Alcotest.(check string) "participant" "human-reviewer" participant
       | None -> Alcotest.fail "expected participant");
      Alcotest.(check string) "question" "Which environment?" input.question;
      Alcotest.(check bool) "schema preserved" true (Option.is_some input.schema);
      Alcotest.(check bool) "timeout preserved" true (input.timeout_s = Some 20.0);
      Alcotest.(check bool) "request_id non-empty" true (String.length input.request_id > 0);
      let state_after_pause = Agent.state agent in
      Alcotest.(check int) "prompt retained" 1 (List.length state_after_pause.messages);
      let pending = Option.get (Agent.pending_input agent) in
      Alcotest.(check string) "owned request identity" input.request_id pending.request.request_id;
      let persisted = Checkpoint.to_string (Agent.checkpoint agent) in
      let restored = (Agent.resume ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net
        ~checkpoint:(Result.get_ok (Checkpoint.of_string persisted))
        ~options () |> Result.get_ok) in
      Alcotest.(check bool) "pending survives checkpoint and Agent cleanup" true
        (Agent.pending_input restored = Some pending);
      let other_run = { pending with run_id = pending.run_id ^ "-other" } in
      Alcotest.(check bool) "the same request id under a different run is refused" true
        (Agent.provide_input restored other_run Hooks.Declined
         = Error (Agent.Input_not_current Agent_input_request.Request_not_current));
      Alcotest.(check bool) "a refused reply retains the pending request" true
        (Agent.pending_input restored = Some pending);
      let forged_question = {pending with request={pending.request with question="tampered"}} in
      Alcotest.(check bool) "exact response accepted" true
        (Agent.provide_input restored forged_question (Hooks.Answer (`Assoc [ "env", `String "prod" ])) = Ok ());
      Alcotest.(check bool) "pending consumed" true (Agent.pending_input restored = None);
      Alcotest.(check bool) "repeated response refused" true
        (Agent.provide_input restored pending Hooks.Declined = Error (Agent.Input_not_current Agent_input_request.No_pending_request));
      let agent = restored in
      let state_after_input = Agent.state agent in
      Alcotest.(check int) "input appended" 2 (List.length state_after_input.messages);
      (match List.rev state_after_input.messages with
       | { Types.role = Types.User; content = [ Types.Text text ]; _ } :: _ ->
         Alcotest.(check string)
           "input message"
           "[User input] Which environment?: {\"env\":\"prod\"}"
           text
       | _ -> Alcotest.fail "expected user input message");
      pending
    | Error err -> Alcotest.failf "expected InputRequired, got %s" (Error.to_string err)
    | Ok _ -> Alcotest.fail "expected InputRequired"
  in
  let lifecycle_events =
    Event_bus.drain subscription
    |> List.filter (fun (event : Event_bus.event) ->
      String.starts_with ~prefix:"agent_" (Event_bus.payload_kind event.payload))
  in
  Alcotest.(check (list string))
    "input request is not failure"
    [ "agent_started"; "agent_input_required" ]
    (List.map
       (fun (event : Event_bus.event) -> Event_bus.payload_kind event.payload)
       lifecycle_events);
  (match lifecycle_events with
   | [ { Event_bus.payload = AgentStarted _; meta = started }
     ; { Event_bus.payload = AgentInputRequired { task_id; request; _ }; meta } ] ->
     Alcotest.(check string) "pending run matches the invocation" started.run_id checkpoint_owner.run_id;
     Alcotest.(check string) "input event owner" checkpoint_owner.run_id task_id;
     Alcotest.(check (option string)) "input event cause" (Some started.run_id) meta.caused_by;
     Alcotest.(check string) "input event request" checkpoint_owner.request.request_id request.request_id;
     Alcotest.(check string) "event question" "Which environment?" request.question
   | _ -> Alcotest.fail "expected AgentInputRequired lifecycle event")
;;

let test_current_wait_survives_rejection_and_replacement () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let request : Hooks.elicitation_request =
    {question="question";schema=None;timeout_s=None} in
  let before_turn = function
    | Hooks.BeforeTurn _ -> Hooks.ElicitInput request
    | _ -> Hooks.Continue in
  let options = {Agent.default_options with
    hooks={Hooks.empty with before_turn=Some before_turn}} in
  let config = {(Types.default_config ~model:"input-only") with name="same-name"} in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config ~options () in
  let paused = function
    | Error (Error.Agent (Error.InputRequired _)) -> Option.get (Agent.pending_input agent)
    | Ok _ -> Alcotest.fail "expected pause before provider"
    | Error error -> Alcotest.fail (Error.to_string error) in
  let a = paused (Agent.run ~sw agent "original") in
  let rejected = Agent.run ~sw ~on_yield:(fun () -> ()) agent "invalid callbacks" in
  Alcotest.(check bool) "unpaired callback rejected" true (Result.is_error rejected);
  Alcotest.(check bool) "Started before validation cannot erase wait" true
    (Agent.pending_input agent = Some a);
  let before = Agent.state agent in
  let b = paused (Agent.run_turn_stream ~sw ~on_event:ignore agent) in
  Alcotest.(check bool) "low-level continuation has a distinct run" true
    (not (String.equal a.run_id b.run_id));
  Alcotest.(check bool) "replacement request is distinct" true
    (not (String.equal a.request.request_id b.request.request_id));
  Alcotest.(check bool) "late A refused" true
    (Agent.provide_input agent a (Hooks.Answer (`String "old")) = Error (Agent.Input_not_current Agent_input_request.Request_not_current));
  Alcotest.(check bool) "late A leaves B and messages unchanged" true
    (Agent.pending_input agent = Some b && Agent.state agent = before);
  Alcotest.(check bool) "explicit decline settles B" true
    (Agent.provide_input agent b Hooks.Declined = Ok ());
  let after_decline = Agent.state agent in
  Alcotest.(check bool) "decline settles and tells the next model input" true
    (Agent.pending_input agent = None && after_decline.messages =
      before.messages @ [Types.user_msg "[Input declined] question"]);
  let c = paused (Agent.run_turn_stream ~sw ~on_event:ignore agent) in
  Alcotest.(check bool) "explicit timeout response settles C" true
    (Agent.provide_input agent c Hooks.Timeout = Ok ());
  Alcotest.(check bool) "timeout settles with a distinct model observation" true
    (Agent.pending_input agent = None && (Agent.state agent).messages =
      after_decline.messages @ [{ (Types.user_msg "[Input timed out] question") with origin=Types.Recovery_instruction }])
;;

let test_checkpoint_retains_current_wait () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let request : Hooks.elicitation_request = {question="question";schema=None;timeout_s=None} in
  let before_turn = function Hooks.BeforeTurn _ -> Hooks.ElicitInput request | _ -> Hooks.Continue in
  let options = {Agent.default_options with hooks={Hooks.empty with before_turn=Some before_turn}} in
  let config = {(Types.default_config ~model:"input-only") with name="same-name"} in
  let a = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config ~options () in
  let b = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config ~options () in
  ignore (Agent.run ~sw a "first"); ignore (Agent.run ~sw b "second");
  let pa = Option.get (Agent.pending_input a) and pb = Option.get (Agent.pending_input b) in
  Alcotest.(check bool) "same-name agents have independent originating runs" true
    (not (String.equal pa.run_id pb.run_id));
  Alcotest.(check bool) "another Agent's response cannot settle A" true
    (Agent.provide_input a pb Hooks.Declined = Error (Agent.Input_not_current Agent_input_request.Request_not_current));
  let before = Agent.checkpoint a in
  let after = {before with Checkpoint.pending_input=Some pb} in
  let round_trip cp = Result.get_ok (Checkpoint.of_string (Checkpoint.to_string cp)) in
  Alcotest.(check bool) "checkpoint retains exact pending proof" true
    ((round_trip after).pending_input = Some pb);
  let cleared = {after with Checkpoint.pending_input=None} in
  Alcotest.(check bool) "checkpoint records settlement" true
    ((round_trip cleared).pending_input = None)
;;

let test_accepted_resume_failure_consumes_old_wait () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let waiting = ref true in
  let request : Hooks.elicitation_request = {question="question";schema=None;timeout_s=None} in
  let before_turn = function
    | Hooks.BeforeTurn _ when !waiting -> Hooks.ElicitInput request
    | _ -> Hooks.Continue in
  let before_turn_params _ = Hooks.HookFailed {stage=Hooks.Before_turn_params;detail="fixture failure after accepted input"} in
  let options = {Agent.default_options with
    hooks={Hooks.empty with before_turn=Some before_turn;before_turn_params=Some before_turn_params}} in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw agent "original");
  let pending = Option.get (Agent.pending_input agent) in
  waiting := false;
  let result = Agent.run_turn_stream ~sw ~on_event:ignore agent in
  Alcotest.(check bool) "later typed stage fails before provider dispatch" true
    (match result with
     | Error (Error.Agent (Error.HookExecutionFailed {hook_name;_})) -> String.equal hook_name "before_turn_params"
     | Error _ | Ok _ -> false);
  Alcotest.(check bool) "accepted low-level resume consumed old wait" true
    (Agent.pending_input agent = None);
  Alcotest.(check bool) "old answer cannot apply after terminal failure" true
    (Agent.provide_input agent pending Hooks.Declined = Error (Agent.Input_not_current Agent_input_request.No_pending_request))
;;

let with_input_checkpoint f =
  let path = Filename.temp_file "owned-input-checkpoint-" ".json" in
  Sys.remove path;
  Fun.protect ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () -> f path)
;;

let save_input_checkpoint path (snapshot : Agent.checkpoint_snapshot) =
  Alcotest.(check bool) "input transition has its own checkpoint boundary" true
    (snapshot.stage = Agent.After_input_wait_changed);
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () ->
    output_string channel (Checkpoint.to_string snapshot.checkpoint));
  Ok ()
;;

let read_input_checkpoint path =
  let channel = open_in_bin path in
  let bytes = Fun.protect ~finally:(fun () -> close_in channel)
      (fun () -> really_input_string channel (in_channel_length channel)) in
  Result.get_ok (Checkpoint.of_string bytes)
;;

let test_pause_survives_cleanup_and_answer_is_saved () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let question : Hooks.elicitation_request = {question="canonical question";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput question)}} in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint_sink:(save_input_checkpoint path)
      ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw agent "original");
  let pending = Option.get (Agent.pending_input agent) in
  let checkpoint = read_input_checkpoint path in
  Alcotest.(check bool) "first pause is durable without an AfterTurn" true
    (checkpoint.pending_input = Some pending);
  let restored = (Agent.resume ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint
      ~checkpoint_sink:(save_input_checkpoint path) () |> Result.get_ok) in
  let forged = {pending with request={pending.request with question="forged question"}} in
  Alcotest.(check bool) "response committed" true
    (Agent.provide_input restored forged (Hooks.Answer (`String "yes")) = Ok ());
  let current = read_input_checkpoint path in
  Alcotest.(check bool) "answer and settlement saved together" true
    (current.pending_input = None && current.messages = (Agent.state restored).messages);
  let last = List.hd (List.rev current.messages) in
  Alcotest.(check bool) "saved answer uses the canonical question" true
    (last.content = [Types.Text "[User input] canonical question: \"yes\""])
;;

let test_restored_owner_while_saving () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let request : Hooks.elicitation_request =
    { question = "canonical"; schema = None; timeout_s = None } in
  let options =
    { Agent.default_options with
      hooks = { Hooks.empty with before_turn = Some (fun _ -> Hooks.ElicitInput request) }
    } in
  let original = Agent.create ~media_store:(History.Memory_store.create ()) ~net:env#net
      ~config:(Types.default_config ~model:"input-only") ~options
      ~checkpoint_sink:(save_input_checkpoint path) () in
  (match Agent.run ~sw original "first" with
   | Error (Error.Agent (Error.InputRequired _)) -> ()
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok _ -> Alcotest.fail "expected input pause");
  let checkpoint = read_input_checkpoint path in
  let pending = Option.get checkpoint.pending_input in
  let writes = ref 0 in
  let sink snapshot =
    incr writes;
    Eio.Fiber.yield ();
    save_input_checkpoint path snapshot in
  let restored = Agent.resume ~media_store:(History.Memory_store.create ()) ~net:env#net
      ~checkpoint ~checkpoint_sink:sink () |> Result.get_ok in
  let stale_request = {pending with request =
    { pending.request with request_id = pending.request.request_id ^ "-old" }} in
  let stale_run = {pending with run_id = pending.run_id ^ "-old"} in
  List.iter (fun stale ->
    Alcotest.(check bool) "stale identity refused" true
      (Agent.provide_input restored stale Hooks.Timeout =
        Error (Agent.Input_not_current Agent_input_request.Request_not_current)))
    [stale_request; stale_run; stale_request];
  Alcotest.(check int) "no stale sink calls" 0 !writes;
  Alcotest.(check bool) "same pending and same messages" true
    (Agent.pending_input restored = Some pending &&
     (Agent.state restored).messages = checkpoint.messages);
  let supplied = {pending with request = {pending.request with question="wrong"}} in
  let answer, decline = Eio.Fiber.pair
      (fun () -> Agent.provide_input restored supplied (Hooks.Answer (`String "one")))
      (fun () -> Agent.provide_input restored pending Hooks.Declined) in
  let repeated = Error (Agent.Input_not_current Agent_input_request.No_pending_request) in
  let last =
    if answer = Ok () && decline = repeated
    then Types.user_msg "[User input] canonical: \"one\""
    else if answer = repeated && decline = Ok ()
    then Types.user_msg "[Input declined] canonical"
    else Alcotest.fail "exactly one reply must settle the wait" in
  Alcotest.(check int) "one saved candidate" 1 !writes;
  let saved = read_input_checkpoint path in
  Alcotest.(check bool) "memory and reopened checkpoint have only the winning reply" true
    (saved.pending_input = None && Agent.pending_input restored = None &&
     saved.messages = checkpoint.messages @ [last] &&
     saved.messages = (Agent.state restored).messages)
;;

let test_wait_answered_inside_hook ?(refuse=false) ~nudge () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let old : Hooks.elicitation_request = {question="previous";schema=None;timeout_s=None} in
  let next = {old with question="next"} in
  let during = ref None and prepared = ref false in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput old)}} in
  let waiting = Agent.create ~media_store:(History.Memory_store.create ()) ~net:env#net
      ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw waiting "initial");
  let pending = Option.get (Agent.pending_input waiting) in
  let answer () =
    let result = Agent.provide_input (Option.get !during) pending Hooks.Declined in
    Alcotest.(check bool) "first wait answered" true (result = Ok ()) in
  let options = {Agent.default_options with
    hooks={Hooks.empty with
      before_turn=Some (fun _ ->
        if nudge then (answer (); Hooks.Nudge "later") else Hooks.ElicitInput next);
      before_turn_params=Some (fun _ ->
        prepared := true;
        failwith "stop before dispatch")};
    elicitation=Some (fun _ -> answer (); Hooks.Answer (`String "yes"))} in
  let attempts = ref 0 in
  let sink snapshot =
    incr attempts;
    if refuse && !attempts = 2 then Error "second save refused"
    else save_input_checkpoint path snapshot in
  let agent = Agent.resume ~media_store:(History.Memory_store.create ()) ~net:env#net
      ~checkpoint:(Agent.checkpoint waiting) ~options
      ~checkpoint_sink:sink () |> Result.get_ok in
  during := Some agent;
  ignore (Agent.run_turn_stream ~sw agent ~on_event:ignore);
  let last = if nudge then { (Types.user_msg "later") with origin=Types.Recovery_instruction }
    else Types.user_msg "[User input] next: \"yes\"" in
  let answered = [Types.user_msg "initial"; Types.user_msg "[Input declined] previous"] in
  let expected = if refuse then answered else answered @ [last] in
  Alcotest.(check int) "reply and hook each save once" 2 !attempts;
  Alcotest.(check bool) "preparation requires both observations" (not refuse) !prepared;
  Alcotest.(check bool) "keep just the committed messages" true
    ((Agent.state agent).messages = expected && Agent.pending_input agent = None);
  let saved = read_input_checkpoint path in
  Alcotest.(check bool) "new hook output follows the prior answer durably" true
    (saved.pending_input=None && saved.messages=expected)
;;

let test_prepare_retries ~nudge () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let old : Hooks.elicitation_request = {question="old";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput old)}} in
  let original = Agent.create ~media_store:(History.Memory_store.create ()) ~net:env#net
      ~config:(Types.default_config ~model:"input-only") ~options
      ~checkpoint_sink:(save_input_checkpoint path) () in
  (match Agent.run ~sw original "original" with
   | Error (Error.Agent (Error.InputRequired _)) -> ()
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok _ -> Alcotest.fail "expected a pause");
  let prior = read_input_checkpoint path in
  let bus = Event_bus.create () in
  let subscription = Event_bus.subscribe ~config:(Event_bus.subscription_config
      ~capacity:32 ~overflow:Event_bus.Drop_newest |> Result.get_ok) bus in
  let completed () = Event_bus.drain subscription |> List.filter_map (fun (e : Event_bus.event) ->
    match e.payload with
    | ElicitationCompleted {question;response;_} -> Some (question, response)
    | _ -> None) in
  let reject = ref true and writes = ref 0 and prepared = ref 0 in
  let sink snapshot =
    incr writes;
    if !reject then Error "not committed" else save_input_checkpoint path snapshot in
  let options = {Agent.default_options with event_bus=Some bus;
    hooks={Hooks.empty with
      before_turn=Some (fun _ ->
        if nudge then Hooks.Nudge "hint"
        else Hooks.ElicitInput {old with question="new"});
      before_turn_params=Some (fun _ ->
        incr prepared;
        failwith "stop after commit")};
    elicitation=Some (fun _ -> if !reject then Hooks.Declined else Hooks.Answer (`String "yes"))} in
  let resumed = Agent.resume ~media_store:(History.Memory_store.create ()) ~net:env#net
      ~checkpoint:prior ~options ~checkpoint_sink:sink () |> Result.get_ok in
  let step () = Agent.run_turn_stream ~sw resumed ~on_event:ignore in
  Alcotest.(check bool) "write failed" true (Result.is_error (step ()));
  Alcotest.(check int) "no provider preparation before commit" 0 !prepared;
  Alcotest.(check bool) "failed attempt left the wait and messages unchanged" true
    (Agent.pending_input resumed = prior.pending_input &&
     (Agent.state resumed).messages = prior.messages &&
     (read_input_checkpoint path).messages = prior.messages);
  Alcotest.(check bool) "no completion for refused write" true (completed () = []);
  reject := false;
  Alcotest.(check bool) "stop after successful retry" true (Result.is_error (step ()));
  Alcotest.(check int) "two save attempts" 2 !writes;
  Alcotest.(check int) "one downstream preparation" 1 !prepared;
  let current = read_input_checkpoint path in
  let last = if nudge then
      { (Types.user_msg "hint") with origin=Types.Recovery_instruction }
    else Types.user_msg "[User input] new: \"yes\"" in
  Alcotest.(check bool) "just the accepted message, with the current question" true
    (current.pending_input=None && Agent.pending_input resumed=None &&
     current.messages = prior.messages @ [last] &&
     current.messages = (Agent.state resumed).messages);
  Alcotest.(check bool) "publish just the accepted callback" true
    (completed () = if nudge then [] else ["new", Hooks.Answer (`String "yes")])
;;

let test_callback_and_restored_response_prepare_same_model_input () =
  List.iter (fun (response, expected_message) ->
    with_input_checkpoint @@ fun path ->
    Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
    let question : Hooks.elicitation_request =
      {question="canonical question";schema=None;timeout_s=None} in
    let config=Types.default_config ~model:"input-only" in
    let capture_input seen = function
      | Hooks.BeforeTurnParams {messages;current_params;_} ->
        let prepared=Result.get_ok (Agent_turn.prepare_turn ~media_store:(Agent_core.History.Memory_store.create ()) ~tools:Tool_set.empty
            ~messages ~turn_params:current_params ()) in
        seen:=Some prepared.request.effective_messages;
        Hooks.HookFailed {stage=Hooks.Before_turn_params;detail="captured model input before dispatch"}
      | _ -> Alcotest.fail "unexpected hook stage" in
    let check_stopped = function
      | Error (Error.Agent (Error.HookExecutionFailed {hook_name;_})) ->
        Alcotest.(check string) "stopped at actual parameter stage" "before_turn_params" hook_name
      | Error error -> Alcotest.fail (Error.to_string error)
      | Ok _ -> Alcotest.fail "fixture dispatched a provider instead of capturing input" in
    let callback_input=ref None in
    let options={Agent.default_options with elicitation=Some (fun _ -> response);
      hooks={Hooks.empty with before_turn=Some (fun _ -> Hooks.ElicitInput question);
        before_turn_params=Some (capture_input callback_input)}} in
    let live=Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config ~options () in
    check_stopped (Agent.run ~sw live "original");
    let options={Agent.default_options with hooks={Hooks.empty with
      before_turn=Some (fun _ -> Hooks.ElicitInput question)}} in
    let waiting=Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config ~options
        ~checkpoint_sink:(save_input_checkpoint path) () in
    (match Agent.run ~sw waiting "original" with
     | Error (Error.Agent (Error.InputRequired _)) -> ()
     | Error error -> Alcotest.fail (Error.to_string error)
     | Ok _ -> Alcotest.fail "expected original input wait");
    let pending=Option.get (Agent.pending_input waiting) in
    let restored=(Agent.resume ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint:(read_input_checkpoint path)
        ~checkpoint_sink:(save_input_checkpoint path) () |> Result.get_ok) in
    let forged={pending with request={pending.request with question="foreign question"}} in
    Alcotest.(check bool) "typed response is durably accepted for the owned question" true
      (Agent.provide_input restored forged response=Ok ());
    let committed=read_input_checkpoint path in
    let expected=[Types.user_msg "original";expected_message] in
    Alcotest.(check bool) "settlement and distinct canonical observation survive close/reopen" true
      (committed.pending_input=None && committed.messages=expected);
    let restored_input=ref None in
    let options={Agent.default_options with hooks={Hooks.empty with
      before_turn_params=Some (capture_input restored_input)}} in
    let continued=(Agent.resume ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint:committed ~options () |> Result.get_ok) in
    check_stopped (Agent.run_turn_stream ~sw ~on_event:ignore continued);
    let expected_input=Result.get_ok
        (Agent_core.History.to_wire_messages (Agent_core.History.Memory_store.create ()) expected) in
    Alcotest.(check bool) "callback and reopened continuation prepare identical model input" true
      (!callback_input=Some expected_input && !restored_input=Some expected_input))
    [Hooks.Answer (`String "yes"),Types.user_msg "[User input] canonical question: \"yes\"";
     Hooks.Declined,Types.user_msg "[Input declined] canonical question";
     Hooks.Timeout,{ (Types.user_msg "[Input timed out] canonical question") with origin=Types.Recovery_instruction }]
;;

let test_accepted_resume_persists_before_parameter_failure () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let waiting = ref true in
  let question : Hooks.elicitation_request = {question="question";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> if !waiting then Hooks.ElicitInput question else Hooks.Continue);
    before_turn_params=Some (fun _ ->
      Alcotest.(check bool) "settlement already stored before parameters" true
        ((read_input_checkpoint path).pending_input = None);
      Hooks.HookFailed {stage=Hooks.Before_turn_params;detail="after input acceptance"})}} in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint_sink:(save_input_checkpoint path)
      ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw agent "original");
  waiting := false;
  let result = Agent.run_turn_stream ~sw ~on_event:ignore agent in
  Alcotest.(check bool) "parameter failure remains a failure" true (Result.is_error result);
  let restored = (Agent.resume ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint:(read_input_checkpoint path) () |> Result.get_ok) in
  Alcotest.(check bool) "cleanup and restore cannot resurrect the old wait" true
    (Agent.pending_input restored = None)
;;

let test_input_sink_failure_preserves_owned_state () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let refuse = ref false in
  let question : Hooks.elicitation_request = {question="question";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput question)}} in
  let sink snapshot = if !refuse then Error "write refused" else save_input_checkpoint path snapshot in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint_sink:sink
      ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw agent "original");
  let pending = Option.get (Agent.pending_input agent) in
  let messages = (Agent.state agent).messages in
  refuse := true;
  Alcotest.(check bool) "response reports persistence failure" true
    (match Agent.provide_input agent pending (Hooks.Answer (`String "yes")) with
     | Error (Agent.Input_checkpoint_failed _) -> true
     | Error (Agent.Input_not_current _) | Ok () -> false);
  Alcotest.(check bool) "failed response preserves messages and wait" true
    ((Agent.state agent).messages = messages && Agent.pending_input agent = Some pending);
  let result = Agent.run_turn_stream ~sw ~on_event:ignore agent in
  Alcotest.(check bool) "replacement pause cannot claim a failed write" true
    (match result with
     | Error (Error.Agent (Error.InputRequired _)) | Ok _ -> false
     | Error _ -> true);
  Alcotest.(check bool) "original durable request remains" true
    ((read_input_checkpoint path).pending_input = Some pending && Agent.pending_input agent = Some pending)
;;

let test_uncertain_input_commit_is_not_a_stale_response () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let uncertain = ref false in
  let question : Hooks.elicitation_request = {question="question";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput question)}} in
  let sink snapshot =
    let result = save_input_checkpoint path snapshot in
    if !uncertain then Error "write outcome requires host reconciliation" else result in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~checkpoint_sink:sink
      ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw agent "original");
  let pending = Option.get (Agent.pending_input agent) in
  uncertain := true;
  Alcotest.(check bool) "uncertainty is an explicit checkpoint error" true
    (match Agent.provide_input agent pending Hooks.Declined with
     | Error (Agent.Input_checkpoint_failed _) -> true
     | Error (Agent.Input_not_current _) | Ok () -> false);
  Alcotest.(check bool) "an error does not assert external storage unchanged" true
    ((read_input_checkpoint path).pending_input = None && Agent.pending_input agent = Some pending)
;;

let test_input_sink_exception_does_not_poison_agent_lock () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let boom = ref false in
  let question : Hooks.elicitation_request = {question="question";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput question)}} in
  let sink snapshot =
    if !boom then failwith "transient sink exception"
    else save_input_checkpoint path snapshot in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:env#net ~checkpoint_sink:sink
      ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw agent "original");
  let pending = Option.get (Agent.pending_input agent) in
  let messages = (Agent.state agent).messages in
  boom := true;
  let raised =
    try
      ignore (Agent.provide_input agent pending (Hooks.Answer (`String "yes")));
      false
    with Failure msg -> String.equal msg "transient sink exception"
  in
  Alcotest.(check bool) "sink exception propagates" true raised;
  Alcotest.(check bool) "exception leaves messages and wait untouched" true
    ((Agent.state agent).messages = messages && Agent.pending_input agent = Some pending);
  boom := false;
  Alcotest.(check bool) "subsequent input response succeeds without mutex poisoning" true
    (Agent.provide_input agent pending (Hooks.Answer (`String "yes")) = Ok ());
  Alcotest.(check bool) "durable and in-memory state settle after retry" true
    ((read_input_checkpoint path).pending_input = None && Agent.pending_input agent = None)
;;

let test_input_sink_cancellation_completes_committed_state_update () =
  with_input_checkpoint @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let question : Hooks.elicitation_request = {question="question";schema=None;timeout_s=None} in
  let options = {Agent.default_options with hooks={Hooks.empty with
    before_turn=Some (fun _ -> Hooks.ElicitInput question)}} in
  let suspend_next = ref false in
  let sink_entered, notify_entered = Eio.Promise.create () in
  let allow_finish, release_finish = Eio.Promise.create () in
  let sink snapshot =
    let res = save_input_checkpoint path snapshot in
    if !suspend_next then (
      suspend_next := false;
      Eio.Promise.resolve notify_entered ();
      Eio.Promise.await allow_finish);
    res
  in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:env#net ~checkpoint_sink:sink
      ~config:(Types.default_config ~model:"input-only") ~options () in
  ignore (Agent.run ~sw agent "original");
  let pending = Option.get (Agent.pending_input agent) in
  suspend_next := true;
  let provide_outcome = ref None in
  (try
     Eio.Switch.run @@ fun inner_sw ->
     Eio.Fiber.fork ~sw:inner_sw (fun () ->
       provide_outcome :=
         Some (Agent.provide_input agent pending (Hooks.Answer (`String "yes"))));
     Eio.Promise.await sink_entered;
     Eio.Switch.fail inner_sw Exit;
     Eio.Promise.resolve release_finish ()
   with Exit -> ());
  Alcotest.(check bool) "protected provide_input completes despite cancellation while sink suspends" true
    (!provide_outcome = Some (Ok ()));
  let committed = read_input_checkpoint path in
  Alcotest.(check bool) "durable commit and in-memory state stay in lockstep" true
    (committed.pending_input = None
     && Agent.pending_input agent = None
     && committed.messages = (Agent.state agent).messages);
  Alcotest.(check bool) "agent mutex stays usable after protected cancellation" true
    (Agent.provide_input agent pending (Hooks.Answer (`String "late"))
     = Error (Agent.Input_not_current Agent_input_request.No_pending_request))
;;

let () =
  let open Alcotest in
  run
    "Elicitation"
    [ ( "prepare"
      , [ test_case "prior wait answered inside callback" `Quick (test_wait_answered_inside_hook ~nudge:false)
        ; test_case "prior reply retained when the next answer cannot be saved" `Quick
            (test_wait_answered_inside_hook ~refuse:true ~nudge:false)
        ; test_case "prior wait answered before nudge" `Quick (test_wait_answered_inside_hook ~nudge:true)
        ; test_case "answer and completion follow a successful save" `Quick
            (test_prepare_retries ~nudge:false)
        ; test_case "nudge follows a successful save" `Quick (test_prepare_retries ~nudge:true)
        ] )
    ; ( "durable input transitions"
      , [ test_case "first pause and canonical answer survive cleanup" `Quick test_pause_survives_cleanup_and_answer_is_saved
        ; test_case "stale replies and a concurrent answer after restore" `Quick
            test_restored_owner_while_saving
        ; test_case "all typed responses prepare the same live and durably restored model input" `Quick
            test_callback_and_restored_response_prepare_same_model_input
        ; test_case "accepted resume is saved before later failure" `Quick test_accepted_resume_persists_before_parameter_failure
        ; test_case "failed input writes preserve the original owner" `Quick test_input_sink_failure_preserves_owned_state
        ; test_case "uncertain writes require host reconciliation" `Quick test_uncertain_input_commit_is_not_a_stale_response
        ; test_case "sink exception does not poison agent lock" `Quick test_input_sink_exception_does_not_poison_agent_lock
        ; test_case "cancellation during suspending sink finishes committed state update" `Quick
            test_input_sink_cancellation_completes_committed_state_update ] )
    ; ( "owned current input"
      , [ test_case "rejected resume and stale response preserve current wait" `Quick test_current_wait_survives_rejection_and_replacement
        ; test_case "concurrent same-name runs and durable checkpoints" `Quick test_checkpoint_retains_current_wait
        ; test_case "accepted low-level resume then failure consumes old wait" `Quick test_accepted_resume_failure_consumes_old_wait ] )
    ; ( "types"
      , [ test_case "request basic" `Quick test_elicitation_request_basic
        ; test_case "request with schema" `Quick test_elicitation_request_with_schema
        ; test_case "response answer" `Quick test_elicitation_response_answer
        ; test_case "response declined" `Quick test_elicitation_response_declined
        ; test_case "response timeout" `Quick test_elicitation_response_timeout
        ] )
    ; ( "hook_decision"
      , [ test_case "ElicitInput variant" `Quick test_hook_decision_elicit_input
        ; test_case "to_string" `Quick test_hook_decision_to_string
        ; test_case "ElicitToolApproval variant" `Quick test_hook_decision_tool_approval
        ; test_case
            "tool approval to_string"
            `Quick
            test_hook_decision_tool_approval_to_string
        ] )
    ; ( "callback"
      , [ test_case "answer" `Quick test_elicitation_callback_answer
        ; test_case "declined" `Quick test_elicitation_callback_declined
        ] )
    ; ( "event_bus"
      , [ test_case "publish/drain" `Quick test_event_bus_elicitation_completed
        ; test_case "filter_agent" `Quick test_event_bus_filter_agent
        ] )
    ; ( "agent_options"
      , [ test_case "default none" `Quick test_agent_options_elicitation_default ] )
    ; ( "agent_pause"
      , [ test_case
            "ElicitInput without callback returns InputRequired"
            `Quick
            test_agent_elicit_input_without_callback_pauses
        ] )
    ]
;;
