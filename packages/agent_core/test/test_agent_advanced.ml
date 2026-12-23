(** Typed cooperative tool-boundary execution tests. *)

open Agent_core

let mock_provider =
  Llm_provider.Provider_config.make
    ~kind:Llm_provider.Provider_config.OpenAI_compat
    ~provider_id:"test"
    ~api_key:""
    ~headers:[ "Content-Type", "application/json" ]
    ~request_path:"/v1/chat/completions"
    ~base_url:"http://mock.local"
    ~model_id:"mock-model"
    ()
;;

let text_response text : Types.api_response =
  { id = "advanced-text"
  ; model = "mock-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Types.EndTurn
  ; content = [ Llm_provider.Types.Text text ]
  ; usage = None
  ; telemetry = None
  }
;;

let tool_use_response : Types.api_response =
  { id = "advanced-tool"
  ; model = "mock-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Types.StopToolUse
  ; content =
      [ Llm_provider.Types.ToolUse
          { id = "call_1"
          ; name = "get_time"
          ; input = `Assoc [ "timezone", `String "UTC" ]
          }
      ]
  ; usage = None
  ; telemetry = None
  }
;;

let sequence_transport ?(on_call = ignore) responses =
  let remaining = ref responses in
  let call_count = ref 0 in
  let next () =
    on_call ();
    incr call_count;
    match !remaining with
    | response :: rest ->
      remaining := rest;
      response
    | [] -> Alcotest.fail "mock transport exhausted"
  in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun _request ->
          { Llm_provider.Llm_transport.response = Ok (next ()); latency_ms = Some 0 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> Ok (next ()))
    })
  in
  transport, call_count
;;

let make_agent_with_options
      ?event_bus
      ?max_tool_rounds
      ~net
      ~transport
      ?raw_trace
      ~checkpoint_sink
      ~context_injector
      ~on_run_complete
      ~tool
      ()
  =
  let options =
    { Agent.default_options with
      provider_config = Some mock_provider
    ; transport = Some transport
    ; raw_trace
    ; context_injector
    ; on_run_complete
    }
  in
  let options =
    match event_bus with
    | None -> options
    | Some event_bus -> { options with event_bus = Some event_bus }
  in
  let config =
    { (Types.default_config ~model:"mock-model") with
      name = "advanced-boundary-test"
    ; yield_on_tool = true
    ; max_tool_rounds
    }
  in
  Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net ~config ~tools:[ tool ] ~options ~checkpoint_sink ()
;;

let make_agent ~net ~transport ~raw_trace ~checkpoint_sink ~context_injector
      ~on_run_complete ~tool =
  make_agent_with_options
    ~net
    ~transport
    ~raw_trace
    ~checkpoint_sink
    ~context_injector
    ~on_run_complete
    ~tool
    ()
;;

let time_tool ?descriptor ?result on_execute =
  Tool.create
    ?descriptor
    ~name:"get_time"
    ~description:"Get current time"
    ~parameters:
      [ { Types.name = "timezone"
        ; param_type = Types.String
        ; description = "timezone"
        ; required = true
        }
      ]
    (fun _input ->
       on_execute ();
       match result with
       | Some result -> result
       | None -> Ok { Types.content = "12:00 UTC"; content_blocks = None; _meta = None })
;;

let messages_contain_text expected messages =
  List.exists
    (fun (message : Types.message) ->
       List.exists
         (function
           | Types.Text text -> String.equal expected text
           | Types.Thinking _
           | Types.ReasoningDetails _
           | Types.RedactedThinking _
           | Types.ToolUse _
           | Types.ToolResult _
           | Types.ToolReference _
           | Types.Image _
           | Types.Document _
           | Types.Audio _ -> false)
         message.content)
    messages
;;

let last_record path =
  match Raw_trace.read_all ~path () with
  | Error error -> Alcotest.fail (Error.to_string error)
  | Ok records ->
    (match List.rev records with
     | record :: _ -> record
     | [] -> Alcotest.fail "raw trace is empty")
;;

let with_temp_trace f =
  let path = Filename.temp_file "agent_core-agent-advanced" ".jsonl" in
  Fun.protect
    ~finally:(fun () ->
      if Sys.file_exists path then
        if Sys.is_directory path then Unix.rmdir path else Sys.remove path)
    (fun () -> f path)
;;

type trace_mode = Trace_disabled | Trace_ready | Trace_start_refused

let raw_trace_for_mode mode ~path =
  match mode with
  | Trace_disabled -> None
  | Trace_ready -> Some (Raw_trace.create ~path () |> Result.get_ok)
  | Trace_start_refused ->
    let trace = Raw_trace.create ~path () |> Result.get_ok in
    (* Fail the real start append after sink creation, before execution. *)
    Sys.remove path;
    Unix.mkdir path 0o700;
    Some trace
;;

let test_advanced_run_emits_lifecycle_events () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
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
  let transport, _call_count = sequence_transport [ text_response "done" ] in
  let agent =
    make_agent_with_options
      ~event_bus
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:(time_tool ignore)
      ()
  in
  (match
     Agent.Advanced.run_blocks
       ~sw
       ~api_strategy:Agent.Sync
       ~on_tool_boundary:(fun _ -> Agent.Advanced.Continue)
       agent
       [ Types.Text "finish" ]
   with
   | Ok (Agent.Advanced.Completed completed) ->
     Alcotest.(check string) "response" "done" (Types.visible_text_of_response completed.response);
     Alcotest.(check int) "first provider ordinal" 0 completed.provider_turn_ordinal;
     Alcotest.(check int) "completed turn count remains one" 1 (Agent.state agent).turn_count
   | Ok (Agent.Advanced.Yielded _) -> Alcotest.fail "advanced run unexpectedly yielded"
   | Ok (Agent.Advanced.Terminal_tool_completed _) ->
     Alcotest.fail "advanced run unexpectedly completed a terminal tool"
   | Error error -> Alcotest.fail (Error.to_string error));
  let lifecycle_event_kinds =
    Event_bus.drain subscription
    |> List.map (fun (event : Event_bus.event) ->
      Event_bus.payload_kind event.payload)
    |> List.filter (fun kind ->
      List.mem kind [ "agent_started"; "agent_completed"; "agent_failed" ])
  in
  Alcotest.(check (list string))
    "advanced lifecycle"
    [ "agent_started"; "agent_completed" ]
    lifecycle_event_kinds
;;

let test_single_tool_yield () =
  with_temp_trace @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let trace = Raw_trace.create ~path () |> Result.get_ok in
  let transport, calls = sequence_transport [tool_use_response; text_response "done"] in
  let effects = ref 0 and callbacks = ref 0 in
  let agent = make_agent ~net:env#net ~transport ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ()) ~context_injector:None
      ~on_run_complete:(Some (fun _ -> incr callbacks))
      ~tool:(time_tool (fun () -> incr effects)) in
  Agent.set_state agent {(Agent.state agent) with messages=[Types.user_msg "time"]};
  let turn () = Agent.run_turn_stream ~sw ~on_event:ignore agent in
  (match turn () with
   | Ok `ToolsExecuted -> ()
   | Error e -> Alcotest.fail (Error.to_string e)
   | Ok _ -> Alcotest.fail "expected tool execution");
  Alcotest.(check bool) "tool continuation remains ready" true
    (match Agent.lifecycle_snapshot agent with
     | Some {status=Ready; ready_at=Some _; finished_at=None; _} -> true
     | _ -> false);
  (match turn () with
   | Ok (`Complete _) -> ()
   | Error e -> Alcotest.fail (Error.to_string e)
   | Ok _ -> Alcotest.fail "expected completion");
  Alcotest.(check bool) "next turn completes" true
    (match Agent.lifecycle_snapshot agent with
     | Some {status=Completed; finished_at=Some _; _} -> true
     | _ -> false);
  Alcotest.(check int) "no full-run callback" 0 !callbacks;
  Alcotest.(check int) "a single tool effect" 1 !effects;
  Alcotest.(check int) "two model responses" 2 !calls;
  Alcotest.(check bool) "no hidden trace" true (Option.is_none (Raw_trace.last_run trace))
;;

let test_nested_single_cancellation () =
  with_temp_trace @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let trace = Raw_trace.create ~path () |> Result.get_ok in
  let bus = Event_bus.create () in
  let sub = Event_bus.subscribe
      ~config:(Event_bus.subscription_config ~capacity:64 ~overflow:Event_bus.Drop_newest
               |> Result.get_ok) bus in
  let make transport on_run_complete =
    make_agent_with_options ~event_bus:bus ~net:env#net ~transport ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ()) ~context_injector:None ~on_run_complete
      ~tool:(time_tool ignore) () in
  let current = Agent_lifecycle_events.current_invocation_id in
  let inside = ref None and before = ref None and after = ref None in
  let callbacks = ref [] in
  let child_transport, _ =
    sequence_transport ~on_call:(fun () ->
      inside := current ();
      raise (Eio.Cancel.Cancelled Exit)) [] in
  let child = make child_transport (Some (fun _ -> callbacks := "child" :: !callbacks)) in
  Agent.set_state child {(Agent.state child) with messages=[Types.user_msg "time"]};
  let propagated = ref false in
  let parent_transport, _ =
    sequence_transport ~on_call:(fun () ->
      before := current ();
      (match Agent.run_turn_stream ~sw ~on_event:ignore child with
       | exception Eio.Cancel.Cancelled Exit -> propagated := true
       | Ok _ | Error _ -> ());
      after := current ()) [text_response "response"] in
  let parent = make parent_transport (Some (fun ok ->
    callbacks := (if ok then "parent" else "error") :: !callbacks)) in
  (match Agent.run ~sw parent "hello" with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check bool) "child preserves cancellation" true !propagated;
  Alcotest.(check (list string)) "only parent callback" ["parent"] !callbacks;
  Alcotest.(check bool) "distinct start identities" true
    (Option.is_some !inside && Option.is_some !before && !inside <> !before);
  Alcotest.(check (option string)) "parent restored" !before !after;
  Alcotest.(check (option string)) "scope ended" None (current ());
  Alcotest.(check bool) "child failure is final without a worker" true
    (match Agent.lifecycle_snapshot child with
     | Some {status=Failed; current_run_id=None; finished_at=Some _; last_error=Some _; _} -> true
     | _ -> false);
  let worker = match Agent.lifecycle_snapshot parent with
    | Some {status=Completed; current_run_id=Some id; _} -> id
    | _ -> Alcotest.fail "missing parent trace" in
  let results = Event_bus.drain sub |> List.filter_map (fun (e : Event_bus.event) ->
      match e.payload with
      | AgentCancelled {reason=Exit; task_id; _} ->
        Some (Some task_id, e.meta.caused_by, String.equal worker e.meta.run_id)
      | AgentCompleted {task_id; _} ->
        Some (Some task_id, e.meta.caused_by, String.equal worker e.meta.run_id)
      | AgentCancelled _ | AgentFailed _ | AgentYielded _ | AgentInputRequired _ ->
        Alcotest.fail "unexpected outcome"
      | _ -> None) in
  Alcotest.(check (list (triple (option string) (option string) bool)))
    "only parent uses the worker trace"
    [(!inside, !inside, false); (!before, !before, true)] results
;;

let test_trace_isolation ~single () =
  with_temp_trace @@ fun path ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let trace = Raw_trace.create ~path () |> Result.get_ok in
  let bus = Event_bus.create () in
  let sub = Event_bus.subscribe
      ~config:(Event_bus.subscription_config ~capacity:64 ~overflow:Event_bus.Drop_newest
               |> Result.get_ok) bus in
  let transport, calls = sequence_transport [text_response "one"; text_response "two"] in
  let agent = make_agent_with_options ~event_bus:bus ~net:env#net ~transport ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ()) ~context_injector:None ~on_run_complete:None
      ~tool:(time_tool ignore) () in
  let find kind events =
    match List.filter (fun (e : Event_bus.event) ->
      String.equal (Event_bus.payload_kind e.payload) kind) events with
    | [e] -> e
    | _ -> Alcotest.failf "expected one %s" kind in
  (match Agent.run ~sw agent "one" with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Error.to_string error));
  let previous = match Agent.last_raw_trace_run agent with
    | Some r -> r.worker_run_id
    | None -> Alcotest.fail "first trace missing" in
  let first = Event_bus.drain sub in
  Alcotest.(check string) "the traced call keeps its worker ID" previous
    (find "agent_completed" first).meta.run_id;
  if single then (
    match Agent.run_turn_stream ~sw ~on_event:ignore agent with
    | Ok (`Complete _) -> ()
    | Ok _ -> Alcotest.fail "unexpected turn outcome"
    | Error error -> Alcotest.fail (Error.to_string error))
  else (
    match Agent.run ~sw ~on_yield:ignore agent "invalid pair" with
    | Error (Error.Config (Error.InvalidConfig _)) -> ()
    | _ -> Alcotest.fail "unpaired callbacks accepted");
  let second = Event_bus.drain sub in
  let started = find "agent_started" second in
  let finished = find (if single then "agent_completed" else "agent_failed") second in
  Alcotest.(check (option string)) "only the new start caused this result"
    (Some started.meta.run_id) finished.meta.caused_by;
  Alcotest.(check bool) "no outcome borrows the previous trace" false
    (String.equal previous finished.meta.run_id);
  List.iter (fun (e : Event_bus.event) ->
    Alcotest.(check bool) "no event borrows the previous trace" false
      (String.equal previous e.meta.run_id)) second;
  Alcotest.(check bool) "no prior trace exposed as current" true
    (Option.is_none (Agent.last_raw_trace_run agent));
  Alcotest.(check int) "only authorized calls reached the model" (if single then 2 else 1) !calls;
  Alcotest.(check bool) "historical trace remains queryable" true
    (match Raw_trace.last_run trace with
     | Some r -> String.equal previous r.worker_run_id
     | None -> false)
;;

(* The caller's input metadata is stamped on the User message
   when AGENT_CORE creates it, on both entry points the keeper uses. *)
let speaker_entry = Types.Input_speaker.entry (`Assoc [ "kind", `String "owner" ])

let appended_user_metadata agent =
  match
    List.filter
      (fun (message : Types.message) -> message.role = Types.User)
      (Agent.state agent).messages
  with
  | [ message ] -> message.metadata
  | messages ->
    Alcotest.failf "expected exactly one User message, got %d" (List.length messages)
;;

let test_user_input_metadata_is_stamped_at_creation () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let new_agent () =
    let transport, _call_count = sequence_transport [ text_response "done" ] in
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:(time_tool ignore)
  in
  let regular = new_agent () in
  (match
     Agent.run_blocks ~sw ~input_metadata:[ speaker_entry ] regular [ Types.Text "hi" ]
   with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check bool)
    "run_blocks stamps the input metadata"
    true
    (appended_user_metadata regular = [ speaker_entry ]);
  let advanced = new_agent () in
  (match
     Agent.Advanced.run_blocks
       ~sw
       ~input_metadata:[ speaker_entry ]
       ~api_strategy:Agent.Sync
       ~on_tool_boundary:(fun _ -> Agent.Advanced.Continue)
       advanced
       [ Types.Text "hi" ]
   with
   | Ok (Agent.Advanced.Completed _) -> ()
   | Ok (Agent.Advanced.Yielded _ | Agent.Advanced.Terminal_tool_completed _) ->
     Alcotest.fail "advanced run did not complete"
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check bool)
    "Advanced.run_blocks stamps the input metadata"
    true
    (appended_user_metadata advanced = [ speaker_entry ]);
  let unstamped = new_agent () in
  (match Agent.run_blocks ~sw unstamped [ Types.Text "hi" ] with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check bool)
    "no input metadata leaves the message untouched"
    true
    (appended_user_metadata unstamped = []);
  let repeated = new_agent () in
  match
    Agent.run_blocks
      ~sw
      ~input_metadata:[ speaker_entry; speaker_entry ]
      repeated
      [ Types.Text "hi" ]
  with
  | Ok _ -> Alcotest.fail "a repeated metadata key was accepted"
  | Error _ ->
    Alcotest.(check int)
      "nothing is appended for rejected input"
      0
      (List.length (Agent.state repeated).messages)
;;

let test_advanced_continue_does_not_append_user_input () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let transport, call_count = sequence_transport [ text_response "continued" ] in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:(time_tool ignore)
  in
  let original_user = Types.user_msg "original request" in
  Agent.set_state agent { (Agent.state agent) with messages = [ original_user ]; turn_count = 4 };
  (match
     Agent.Advanced.continue
       ~sw
       ~api_strategy:Agent.Sync
       ~on_tool_boundary:(fun _ -> Agent.Advanced.Continue)
       agent
   with
   | Ok (Agent.Advanced.Completed completed) ->
     Alcotest.(check string)
       "response"
       "continued"
       (Types.visible_text_of_response completed.response);
     Alcotest.(check int) "continued provider ordinal" 4 completed.provider_turn_ordinal;
     Alcotest.(check int) "continued count stays distinct from ordinal" 5 (Agent.state agent).turn_count
   | Ok (Agent.Advanced.Yielded _) ->
     Alcotest.fail "checkpoint continuation unexpectedly yielded"
   | Ok (Agent.Advanced.Terminal_tool_completed _) ->
     Alcotest.fail "checkpoint continuation unexpectedly completed a terminal tool"
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check int) "one provider call" 1 !call_count;
  match (Agent.state agent).messages with
  | [ observed_user; observed_assistant ] ->
    Alcotest.(check bool)
      "original user message preserved exactly once"
      true
      (observed_user = original_user);
    Alcotest.(check bool)
      "continuation appended only its assistant response"
      true
      (messages_contain_text "continued" [ observed_assistant ])
  | messages ->
    Alcotest.failf
      "checkpoint continuation should leave two messages, got %d"
      (List.length messages)
;;

let test_yield_after_context_checkpoint trace_mode () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let raw_trace = raw_trace_for_mode trace_mode ~path:trace_path in
  let event_bus = Event_bus.create () in
  let subscription =
    Event_bus.subscribe
      ~config:
        (Event_bus.subscription_config
           ~capacity:16
           ~overflow:Event_bus.Drop_newest
         |> Result.get_ok)
      event_bus
  in
  let persisted = ref [] in
  let checkpoint_sink snapshot =
    persisted := snapshot :: !persisted;
    Ok ()
  in
  let tool_executed = ref false in
  let context_injected = ref false in
  let context_injector ~tool_name:_ ~input:_ ~output:_ =
    context_injected := true;
    Some
      { Hooks.context_updates = []
      ; extra_messages =
          [ Types.make_message ~role:Types.User [ Types.Text "projected context" ] ]
      }
  in
  let completions = ref [] in
  let lease_events = ref [] in
  let transport, call_count =
    sequence_transport
      ~on_call:(fun () -> lease_events := "provider" :: !lease_events)
      [ tool_use_response ]
  in
  let agent =
    make_agent_with_options
      ~event_bus
      ~net:env#net
      ~transport
      ?raw_trace
      ~checkpoint_sink
      ~context_injector:(Some context_injector)
      ~on_run_complete:(Some (fun completed -> completions := completed :: !completions))
      ~tool:
        (time_tool (fun () ->
           tool_executed := true;
           lease_events := "tool" :: !lease_events))
      ()
  in
  Agent.set_state agent { (Agent.state agent) with turn_count = 7 };
  let callback_count = ref 0 in
  let on_tool_boundary (boundary : Agent.Advanced.tool_boundary) =
    lease_events := "boundary" :: !lease_events;
    incr callback_count;
    Alcotest.(check bool) "tool completed before callback" true !tool_executed;
    Alcotest.(check bool) "context injected before callback" true !context_injected;
    (match !persisted with
     | latest :: _ ->
       Alcotest.(check bool)
         "context checkpoint persisted before callback"
         true
         (latest.Agent.stage = Agent.After_context_injection)
     | [] -> Alcotest.fail "callback ran without a successful checkpoint");
    Alcotest.(check int) "boundary turn count" 8 boundary.turn;
    Alcotest.(check bool)
      "boundary stage"
      true
      (boundary.checkpoint_stage = Agent.After_context_injection);
    Agent.Advanced.Yield
  in
  let on_yield () =
    Alcotest.(check bool) "tool not started at lease release" false !tool_executed;
    (match !persisted with
     | latest :: _ ->
       Alcotest.(check bool)
         "assistant checkpoint persisted before provider lease release"
         true
         (latest.Agent.stage = Agent.After_assistant_collected)
     | [] -> Alcotest.fail "lease released before assistant checkpoint");
    lease_events := "yield" :: !lease_events
  in
  (match
     Agent.Advanced.run_blocks
       ~sw
       ~on_yield
       ~on_resume:(fun () -> lease_events := "resume" :: !lease_events)
       ~api_strategy:Agent.Sync
       ~on_tool_boundary
       agent
       [ Types.Text "what time is it?" ]
   with
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok (Agent.Advanced.Completed _) -> Alcotest.fail "expected cooperative yield"
   | Ok (Agent.Advanced.Terminal_tool_completed _) ->
     Alcotest.fail "expected cooperative yield"
   | Ok (Agent.Advanced.Yielded yielded) ->
     Alcotest.(check int) "yielded turn count" 8 yielded.turn;
     Alcotest.(check int) "yielded provider ordinal" 7 yielded.provider_turn_ordinal;
     Alcotest.(check int) "checkpoint turn count" 8 yielded.checkpoint.turn_count;
     Alcotest.(check bool)
       "yielded checkpoint stage"
       true
       (yielded.checkpoint_stage = Agent.After_context_injection);
     Alcotest.(check bool)
       "yielded checkpoint includes projected context"
       true
       (messages_contain_text "projected context" yielded.checkpoint.messages));
  Alcotest.(check int) "callback count" 1 !callback_count;
  Alcotest.(check (list string))
    "yield releases before boundary and does not resume"
    [ "provider"; "yield"; "tool"; "boundary" ]
    (List.rev !lease_events);
  Alcotest.(check int) "provider call count" 1 !call_count;
  Alcotest.(check (list bool)) "not terminal-complete" [] !completions;
  let lifecycle_event_kinds =
    Event_bus.drain subscription
    |> List.map (fun (event : Event_bus.event) ->
      Event_bus.payload_kind event.payload)
    |> List.filter (fun kind -> String.starts_with ~prefix:"agent_" kind)
  in
  Alcotest.(check (list string))
    "yield is not completion"
    [ "agent_started"; "agent_yielded" ]
    lifecycle_event_kinds;
  (match Agent.lifecycle_snapshot agent with
   | Some snapshot ->
     Alcotest.(check bool) "lifecycle ready" true (snapshot.status = Agent.Ready);
     Alcotest.(check (option string)) "no lifecycle error" None snapshot.last_error
   | None -> Alcotest.fail "missing lifecycle snapshot");
  match trace_mode with
  | Trace_disabled | Trace_start_refused ->
    Alcotest.(check bool) "no trace run was invented" true
      (Option.is_none (Agent.last_raw_trace_run agent))
  | Trace_ready ->
    let record = last_record trace_path in
    Alcotest.(check bool) "trace finished" true (record.record_type = Raw_trace.Run_finished);
    Alcotest.(check (option string)) "trace error" None record.error;
    Alcotest.(check (option string))
      "trace yield outcome"
      (Some "cooperative_tool_boundary_yield")
      record.stop_reason
;;

let test_continue_reaches_terminal_completion () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let checkpoint_sink _snapshot = Ok () in
  let completions = ref [] in
  let lease_events = ref [] in
  let transport, call_count =
    sequence_transport
      ~on_call:(fun () -> lease_events := "provider" :: !lease_events)
      [ tool_use_response; text_response "done" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink
      ~context_injector:None
      ~on_run_complete:(Some (fun completed -> completions := completed :: !completions))
      ~tool:(time_tool (fun () -> lease_events := "tool" :: !lease_events))
  in
  let callback_count = ref 0 in
  let on_tool_boundary (boundary : Agent.Advanced.tool_boundary) =
    lease_events := "boundary" :: !lease_events;
    incr callback_count;
    Alcotest.(check bool)
      "base tool-result checkpoint boundary"
      true
      (boundary.checkpoint_stage = Agent.After_tool_results_appended);
    Agent.Advanced.Continue
  in
  (match
     Agent.Advanced.run_blocks
       ~sw
       ~on_yield:(fun () -> lease_events := "yield" :: !lease_events)
       ~on_resume:(fun () -> lease_events := "resume" :: !lease_events)
       ~api_strategy:Agent.Sync
       ~on_tool_boundary
       agent
       [ Types.Text "what time is it?" ]
   with
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok (Agent.Advanced.Yielded _) -> Alcotest.fail "expected terminal completion"
   | Ok (Agent.Advanced.Terminal_tool_completed _) ->
     Alcotest.fail "expected provider terminal completion"
   | Ok (Agent.Advanced.Completed completed) ->
     Alcotest.(check string)
       "visible response"
       "done"
       (Types.visible_text_of_response completed.response);
     Alcotest.(check int) "terminal answer follows tool provider ordinal" 1 completed.provider_turn_ordinal);
  Alcotest.(check int) "callback count" 1 !callback_count;
  Alcotest.(check (list string))
    "continue release-boundary-resume ordering"
    [ "provider"; "yield"; "tool"; "boundary"; "resume"; "provider" ]
    (List.rev !lease_events);
  Alcotest.(check int) "provider call count" 2 !call_count;
  Alcotest.(check (list bool)) "terminal callback" [ true ] !completions;
  (match Agent.lifecycle_snapshot agent with
   | Some snapshot ->
     Alcotest.(check bool) "lifecycle completed" true (snapshot.status = Agent.Completed)
   | None -> Alcotest.fail "missing lifecycle snapshot");
  let record = last_record trace_path in
  Alcotest.(check (option string)) "trace error" None record.error;
  Alcotest.(check (option string))
    "terminal stop reason"
    (Some (Types.show_stop_reason Types.EndTurn))
    record.stop_reason
;;

let test_context_checkpoint_failure_prevents_boundary_and_resume () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let checkpoint_sink (snapshot : Agent.checkpoint_snapshot) =
    match snapshot.stage with
    | Agent.After_context_injection -> Error "durable sink rejected boundary"
    | Agent.After_assistant_collected
    | Agent.After_tool_results_appended
    | Agent.After_input_wait_changed
    | Agent.After_rejected_response_dropped -> Ok ()
  in
  let context_injector ~tool_name:_ ~input:_ ~output:_ =
    (* The message has to be real: an injector that reports no updates and no
       messages is [No_injection], which skips the [After_context_injection]
       checkpoint (#43303), so the sink above would never be asked to fail. *)
    Some
      { Hooks.context_updates = []
      ; extra_messages =
          [ Types.make_message ~role:Types.User [ Types.Text "projected context" ] ]
      }
  in
  let lease_events = ref [] in
  let tool_executed = ref false in
  let transport, _call_count =
    sequence_transport
      ~on_call:(fun () -> lease_events := "provider" :: !lease_events)
      [ tool_use_response ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink
      ~context_injector:(Some context_injector)
      ~on_run_complete:None
      ~tool:
        (time_tool (fun () ->
           tool_executed := true;
           lease_events := "tool" :: !lease_events))
  in
  let callback_count = ref 0 in
  let outcome =
    Agent.Advanced.run_blocks
      ~sw
      ~on_yield:(fun () -> lease_events := "yield" :: !lease_events)
      ~on_resume:(fun () -> lease_events := "resume" :: !lease_events)
      ~api_strategy:Agent.Sync
      ~on_tool_boundary:(fun _boundary ->
        incr callback_count;
        Agent.Advanced.Yield)
      agent
      [ Types.Text "what time is it?" ]
  in
  (match outcome with
   | Error (Error.Internal _) -> ()
   | Error error -> Alcotest.fail ("unexpected error: " ^ Error.to_string error)
   | Ok _ -> Alcotest.fail "expected checkpoint failure");
  Alcotest.(check int) "callback suppressed" 0 !callback_count;
  Alcotest.(check bool) "tool ran after lease release" true !tool_executed;
  Alcotest.(check (list string))
    "context checkpoint failure does not reacquire provider lease"
    [ "provider"; "yield"; "tool" ]
    (List.rev !lease_events);
  (match Agent.lifecycle_snapshot agent with
   | Some snapshot ->
     Alcotest.(check bool) "lifecycle failed" true (snapshot.status = Agent.Failed)
   | None -> Alcotest.fail "missing lifecycle snapshot");
  let record = last_record trace_path in
  Alcotest.(check bool)
    "trace has typed failure detail"
    true
    (Option.is_some record.error);
  Alcotest.(check (option string)) "no yield stop reason" None record.stop_reason
;;

let test_assistant_checkpoint_failure_suppresses_release_and_tool () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let rejected = ref None in
  let checkpoint_sink (snapshot : Agent.checkpoint_snapshot) =
    match snapshot.stage with
    | Agent.After_assistant_collected ->
      rejected := Some snapshot.checkpoint;
      Error "assistant checkpoint rejected"
    | Agent.After_tool_results_appended
    | Agent.After_context_injection
    | Agent.After_input_wait_changed
    | Agent.After_rejected_response_dropped -> Ok ()
  in
  let lease_events = ref [] in
  let tool_executed = ref false in
  let transport, call_count =
    sequence_transport
      ~on_call:(fun () -> lease_events := "provider" :: !lease_events)
      [ tool_use_response ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink
      ~context_injector:None
      ~on_run_complete:None
      ~tool:(time_tool (fun () -> tool_executed := true))
  in
  let boundary_count = ref 0 in
  let outcome =
    Agent.Advanced.run_blocks
      ~sw
      ~on_yield:(fun () -> lease_events := "yield" :: !lease_events)
      ~on_resume:(fun () -> lease_events := "resume" :: !lease_events)
      ~api_strategy:Agent.Sync
      ~on_tool_boundary:(fun _boundary ->
        incr boundary_count;
        Agent.Advanced.Continue)
      agent
      [ Types.Text "what time is it?" ]
  in
  (match outcome with
   | Error (Error.Internal _) -> ()
   | Error error -> Alcotest.fail ("unexpected error: " ^ Error.to_string error)
   | Ok _ -> Alcotest.fail "expected assistant checkpoint failure");
  Alcotest.(check int) "one provider call" 1 !call_count;
  Alcotest.(check int) "boundary suppressed" 0 !boundary_count;
  Alcotest.(check bool) "tool suppressed" false !tool_executed;
  Alcotest.(check (list string))
    "lease release suppressed"
    [ "provider" ]
    (List.rev !lease_events);
  (* The sink saw the collected turn, so live state already holds it. *)
  match !rejected with
  | None -> Alcotest.fail "assistant checkpoint was not emitted"
  | Some checkpoint ->
    let live = Agent.state agent in
    Alcotest.(check int) "live turn count matches snapshot"
      checkpoint.Checkpoint.turn_count live.turn_count;
    Alcotest.(check int) "live messages match snapshot"
      (List.length checkpoint.Checkpoint.messages) (List.length live.messages);
    Alcotest.(check int) "turn advanced" 1 live.turn_count
;;

let test_release_callback_failure_prevents_tool_execution trace_mode () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let raw_trace = raw_trace_for_mode trace_mode ~path:trace_path in
  let tool_executed = ref false in
  let boundary_count = ref 0 in
  let resume_count = ref 0 in
  let release_count = ref 0 in
  let completions = ref [] in
  let release_error = Failure "provider lease release failed" in
  let transport, call_count = sequence_transport [ tool_use_response ] in
  let agent =
    make_agent_with_options
      ~net:env#net
      ~transport
      ?raw_trace
      ~checkpoint_sink:(fun _snapshot -> Ok ())
      ~context_injector:None
      ~on_run_complete:(Some (fun completed -> completions := completed :: !completions))
      ~tool:(time_tool (fun () -> tool_executed := true))
      ()
  in
  let callback_failed =
    match
      Agent.Advanced.run_blocks
        ~sw
        ~on_yield:(fun () -> incr release_count; raise release_error)
        ~on_resume:(fun () -> incr resume_count)
        ~api_strategy:Agent.Sync
        ~on_tool_boundary:(fun _boundary ->
          incr boundary_count;
          Agent.Advanced.Continue)
        agent
        [ Types.Text "what time is it?" ]
    with
    | Ok _ | Error _ -> false
    | exception (Failure _ as exn) -> exn == release_error
  in
  Alcotest.(check bool) "original release callback exception propagated" true callback_failed;
  Alcotest.(check int) "provider called once" 1 !call_count;
  Alcotest.(check int) "release callback called once" 1 !release_count;
  Alcotest.(check bool) "tool did not start" false !tool_executed;
  Alcotest.(check int) "boundary did not run" 0 !boundary_count;
  Alcotest.(check int) "lease was not reacquired" 0 !resume_count;
  Alcotest.(check (list bool)) "raised execution did not complete" [] !completions;
  (match Agent.lifecycle_snapshot agent with
   | Some snapshot ->
     Alcotest.(check bool) "lifecycle failed" true (snapshot.status = Agent.Failed)
   | None -> Alcotest.fail "missing lifecycle snapshot");
  match trace_mode with
  | Trace_disabled | Trace_start_refused ->
    Alcotest.(check bool) "no trace run was invented" true
      (Option.is_none (Agent.last_raw_trace_run agent))
  | Trace_ready ->
    let record = last_record trace_path in
    Alcotest.(check bool) "trace finished after exception" true
      (record.record_type = Raw_trace.Run_finished);
    Alcotest.(check (option string)) "trace records the execution exception"
      (Some (Error.to_string (Error.of_raised_exn release_error))) record.error;
    Alcotest.(check (option string)) "no yield stop reason" None record.stop_reason
;;

let test_regular_run_releases_before_tool_execution () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let lease_events = ref [] in
  let tool_executed = ref false in
  let transport, call_count =
    sequence_transport
      ~on_call:(fun () -> lease_events := "provider" :: !lease_events)
      [ tool_use_response; text_response "done" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _snapshot -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool (fun () ->
           tool_executed := true;
           lease_events := "tool" :: !lease_events))
  in
  (match
     Agent.run_blocks
       ~sw
       ~on_yield:(fun () ->
         Alcotest.(check bool) "tool not started" false !tool_executed;
         lease_events := "yield" :: !lease_events)
       ~on_resume:(fun () -> lease_events := "resume" :: !lease_events)
       agent
       [ Types.Text "what time is it?" ]
   with
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok response ->
     Alcotest.(check string)
       "visible response"
       "done"
       (Types.visible_text_of_response response));
  Alcotest.(check int) "two provider calls" 2 !call_count;
  Alcotest.(check (list string))
    "regular run release-tool-resume ordering"
    [ "provider"; "yield"; "tool"; "resume"; "provider" ]
    (List.rev !lease_events)
;;

let test_unpaired_lease_callback_is_rejected () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let transport, call_count = sequence_transport [ text_response "unused" ] in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _snapshot -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:(time_tool ignore)
  in
  (match
     Agent.Advanced.run_blocks
       ~sw
       ~on_yield:ignore
       ~api_strategy:Agent.Sync
       ~on_tool_boundary:(fun _boundary -> Agent.Advanced.Continue)
       agent
       [ Types.Text "must not reach provider" ]
   with
   | Error (Error.Config (Error.InvalidConfig { field; _ })) ->
     Alcotest.(check string) "callback pair field" "on_yield/on_resume" field
   | Error error -> Alcotest.fail ("unexpected error: " ^ Error.to_string error)
   | Ok _ -> Alcotest.fail "expected unpaired callback validation error");
  Alcotest.(check int) "provider not called" 0 !call_count
;;

let test_malformed_terminal_admission_keeps_provider_lease_held () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let malformed_response =
    match tool_use_response.content with
    | [ ToolUse { name; input; _ } ] ->
      { tool_use_response with
        content =
          [ ToolUse { id = "malformed-terminal-1"; name; input }
          ; ToolUse { id = "malformed-terminal-2"; name; input }
          ]
      }
    | _ -> Alcotest.fail "terminal fixture lost its singleton ToolUse"
  in
  let lease_events = ref [] in
  let handler_count = ref 0 in
  let transport, call_count =
    sequence_transport
      ~on_call:(fun () -> lease_events := "provider" :: !lease_events)
      [ malformed_response; text_response "corrected" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
           (fun () -> incr handler_count))
  in
  (match
     Agent.run_blocks
       ~sw
       ~on_yield:(fun () -> lease_events := "yield" :: !lease_events)
       ~on_resume:(fun () -> lease_events := "resume" :: !lease_events)
       agent
       [ Types.Text "reject malformed terminal turn" ]
   with
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok response ->
     Alcotest.(check string)
       "provider corrected the malformed turn"
       "corrected"
       (Types.visible_text_of_response response));
  Alcotest.(check int) "malformed turn ran no terminal handlers" 0 !handler_count;
  Alcotest.(check int) "provider corrected on its second turn" 2 !call_count;
  Alcotest.(check (list string))
    "no resume callback without a preceding yield"
    [ "provider"; "provider" ]
    (List.rev !lease_events)
;;

let test_terminal_success_stops_advanced_before_next_provider () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let handler_count = ref 0 in
  let transport, call_count =
    sequence_transport [ tool_use_response; text_response "must-not-run" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
           (fun () -> incr handler_count))
  in
  Agent.set_state agent { (Agent.state agent) with turn_count = 9 };
  (match
     Agent.Advanced.run_blocks
       ~sw
       ~api_strategy:Agent.Sync
       ~on_tool_boundary:(fun _ ->
         Alcotest.fail "terminal completion reached cooperative boundary")
       agent
       [ Types.Text "finish" ]
   with
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok (Agent.Advanced.Completed _) ->
     Alcotest.fail "expected typed terminal tool completion"
   | Ok (Agent.Advanced.Yielded _) ->
     Alcotest.fail "terminal tool completion must not yield"
   | Ok (Agent.Advanced.Terminal_tool_completed completion) ->
     Alcotest.(check int) "terminal provider ordinal" 9 completion.provider_turn_ordinal;
     Alcotest.(check int) "terminal turn count" 10 completion.turn;
     Alcotest.(check string)
       "exact invocation"
       "call_1"
       (Tool_contract.Invocation.tool_use_id completion.receipt.invocation);
     Alcotest.(check bool)
       "checkpoint stage"
       true
       (completion.receipt.checkpoint_stage = Agent.After_tool_results_appended);
     Alcotest.(check int) "checkpoint turn count" 10 completion.checkpoint.turn_count);
  Alcotest.(check int) "one handler" 1 !handler_count;
  Alcotest.(check int) "one provider call" 1 !call_count
;;

(* The loop used to recurse on every tool round with no counter, so a run
   ended by exhausting wall clock or context rather than by any declared bound.
   These two pin both halves: the ceiling stops the run and says so, and an
   undeclared ceiling still lets the same transcript finish. *)
let run_tool_rounds ?max_tool_rounds ~sw ~env ~trace ~responses () =
  let transport, call_count = sequence_transport responses in
  let agent =
    make_agent_with_options
      ?max_tool_rounds
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:(time_tool ignore)
      ()
  in
  Agent.run_blocks ~sw agent [ Types.Text "work" ], call_count
;;

let looping_transcript =
  [ tool_use_response; tool_use_response; tool_use_response; text_response "done" ]
;;

let test_tool_round_ceiling_fails_the_run () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let result, call_count =
    run_tool_rounds ~max_tool_rounds:2 ~sw ~env ~trace ~responses:looping_transcript ()
  in
  (match result with
   | Ok _ -> Alcotest.fail "run past its declared ceiling reported success"
   | Error (Error.Agent (Error.ToolRoundLimitExceeded { rounds; limit })) ->
     Alcotest.(check int) "rounds executed" 2 rounds;
     Alcotest.(check int) "declared ceiling" 2 limit
   | Error other ->
     Alcotest.fail ("unexpected error: " ^ Error.to_string other));
  Alcotest.(check int) "stopped calling the provider at the ceiling" 2 !call_count
;;

let test_no_ceiling_leaves_the_loop_unbounded () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let result, call_count = run_tool_rounds ~sw ~env ~trace ~responses:looping_transcript () in
  (match result with
   | Ok response ->
     Alcotest.(check string)
       "the same transcript finishes when nothing bounds it"
       "done"
       (Types.visible_text_of_response response)
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check int) "ran every round the transcript asked for" 4 !call_count
;;

let test_advanced_tool_round_ceiling_fails_the_run () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let transport, call_count = sequence_transport looping_transcript in
  let agent =
    make_agent_with_options
      ~max_tool_rounds:2
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:(time_tool ignore)
      ()
  in
  let result =
    Agent.Advanced.run_blocks
      ~sw
      ~api_strategy:Agent.Sync
      ~on_tool_boundary:(fun _ -> Agent.Advanced.Continue)
      agent
      [ Types.Text "work" ]
  in
  (match result with
   | Ok _ -> Alcotest.fail "Advanced run past declared ceiling reported success"
   | Error (Error.Agent (Error.ToolRoundLimitExceeded { rounds; limit })) ->
     Alcotest.(check int) "advanced rounds executed" 2 rounds;
     Alcotest.(check int) "advanced declared ceiling" 2 limit
   | Error other -> Alcotest.fail ("unexpected error: " ^ Error.to_string other));
  Alcotest.(check int) "advanced stopped calling provider at ceiling" 2 !call_count
;;

let test_terminal_typed_error_allows_correction () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let typed_error =
    Error
      { Types.message = "correct input"
      ; recoverable = true
      ; error_class = Some Types.Deterministic
      }
  in
  let transport, call_count =
    sequence_transport [ tool_use_response; text_response "corrected" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Proven_pre_effect)
           ~result:typed_error
           ignore)
  in
  (match Agent.run_blocks ~sw agent [ Types.Text "finish" ] with
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok response ->
     Alcotest.(check string)
       "corrected provider response"
       "corrected"
       (Types.visible_text_of_response response));
  Alcotest.(check int) "correction used second provider turn" 2 !call_count
;;

let test_terminal_post_effect_error_stops_before_next_provider () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let effect_count = ref 0 in
  let typed_error =
    Error
      { Types.message = "effect committed before receipt failure"
      ; recoverable = true
      ; error_class = Some Types.Unknown
      }
  in
  let transport, call_count =
    sequence_transport [ tool_use_response; text_response "must-not-run" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Proven_post_effect)
           ~result:typed_error
           (fun () -> incr effect_count))
  in
  (match Agent.run_blocks ~sw agent [ Types.Text "finish" ] with
   | Error
       (Error.Agent
          (Error.TerminalToolEffectFailed { tool_use_id; effect_disposition; detail })) ->
     Alcotest.(check string) "typed terminal occurrence" "call_1" tool_use_id;
     Alcotest.(check bool)
       "typed post-effect disposition"
       true
       (Error.terminal_effect_disposition effect_disposition
        = Tool_contract.Proven_post_effect);
     Alcotest.(check string)
       "typed terminal failure detail"
       "effect committed before receipt failure"
       detail
   | Error error -> Alcotest.fail ("unexpected error: " ^ Error.to_string error)
   | Ok _ -> Alcotest.fail "post-effect terminal failure must stop");
  Alcotest.(check int) "effect ran once" 1 !effect_count;
  Alcotest.(check int) "post-effect failure stopped provider" 1 !call_count
;;

let test_terminal_unknown_effect_error_is_typed () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let typed_error =
    Error
      { Types.message = "effect outcome cannot be proven"
      ; recoverable = true
      ; error_class = Some Types.Unknown
      }
  in
  let transport, call_count =
    sequence_transport [ tool_use_response; text_response "must-not-run" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
           ~result:typed_error
           ignore)
  in
  (match Agent.run_blocks ~sw agent [ Types.Text "finish" ] with
   | Error
       (Error.Agent
          (Error.TerminalToolEffectFailed { tool_use_id; effect_disposition; detail })) ->
     Alcotest.(check string) "typed terminal occurrence" "call_1" tool_use_id;
     Alcotest.(check bool)
       "typed unknown-effect disposition"
       true
       (Error.terminal_effect_disposition effect_disposition
        = Tool_contract.Effect_outcome_unknown);
     Alcotest.(check string)
       "typed unknown-effect detail"
       "effect outcome cannot be proven"
       detail
   | Error error -> Alcotest.fail ("unexpected error: " ^ Error.to_string error)
   | Ok _ -> Alcotest.fail "unknown-effect terminal failure must stop");
  Alcotest.(check int) "unknown-effect failure stopped provider" 1 !call_count
;;

let test_terminal_stream_detail_preserves_canonical_response () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let expected_usage : Types.api_usage =
    { input_tokens = 11
    ; output_tokens = 7
    ; cache_creation_input_tokens = 3
    ; cache_read_input_tokens = 2
    ; cost_usd = None
    }
  in
  let expected_response =
    { tool_use_response with
      id = "terminal-provider-response"
    ; model = "terminal-provider-model"
    ; usage = Some expected_usage
    }
  in
  let transport, call_count =
    sequence_transport [ expected_response; text_response "must-not-run" ]
  in
  let callbacks = ref 0 in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:(Some (fun _ -> incr callbacks))
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Proven_post_effect)
           ignore)
  in
  Agent.set_state
    agent
    { (Agent.state agent) with messages = [ Types.user_msg "finish" ] };
  (match Agent.run_turn_stream_detailed ~sw ~on_event:ignore agent with
   | Ok (`TerminalToolCompleted completion) ->
     Alcotest.(check string)
       "canonical response id"
       expected_response.id
       completion.response.id;
     Alcotest.(check string)
       "canonical response model"
       expected_response.model
       completion.response.model;
     Alcotest.(check bool)
       "canonical stop reason"
       true
       (completion.response.stop_reason = expected_response.stop_reason);
     Alcotest.(check bool)
       "canonical response content"
       true
       (completion.response.content = expected_response.content);
     (match completion.response.usage with
      | None -> Alcotest.fail "canonical response lost token usage"
      | Some usage ->
        Alcotest.(check int)
          "canonical input tokens"
          expected_usage.input_tokens
          usage.input_tokens;
        Alcotest.(check int)
          "canonical output tokens"
          expected_usage.output_tokens
          usage.output_tokens;
        Alcotest.(check int)
          "canonical cache creation tokens"
          expected_usage.cache_creation_input_tokens
          usage.cache_creation_input_tokens;
        Alcotest.(check int)
          "canonical cache read tokens"
          expected_usage.cache_read_input_tokens
          usage.cache_read_input_tokens;
        Alcotest.(check bool)
          "cost enrichment is an optional finite observation"
          true
          (Option.fold
             ~none:true
             ~some:(fun cost -> Float.is_finite cost && cost >= 0.0)
             usage.cost_usd));
     (match completion.response.telemetry with
      | None -> Alcotest.fail "canonical response lost completion telemetry"
      | Some telemetry ->
        Alcotest.(check bool)
          "provider telemetry is observed"
          true
          (Option.is_some telemetry.provider_kind);
        Alcotest.(check (option string))
          "canonical model telemetry is observed"
          (Some "mock-model")
          telemetry.canonical_model_id;
        Alcotest.(check bool)
          "completion latency is observed"
          true
          (Option.is_some telemetry.request_latency_ms));
     Alcotest.(check bool)
       "checkpoint stage"
       true
       (completion.checkpoint_stage = Agent.After_tool_results_appended)
   | Ok (`Complete _) -> Alcotest.fail "terminal tool unexpectedly completed as text"
   | Ok `ToolsExecuted ->
     Alcotest.fail "terminal tool unexpectedly requested another turn"
   | Error error -> Alcotest.fail (Error.to_string error.error));
  Alcotest.(check int) "single turn does not invoke the run callback" 0 !callbacks;
  Alcotest.(check bool) "no new raw trace" true (Option.is_none (Raw_trace.last_run trace));
  Alcotest.(check bool) "single terminal tool completes the lifecycle" true
    (match Agent.lifecycle_snapshot agent with
     | Some {status=Completed; current_run_id=None; finished_at=Some _; _} -> true
     | _ -> false);
  Alcotest.(check int) "terminal detail used one provider call" 1 !call_count
;;

exception Terminal_cancel_token

let test_terminal_cancellation_preserves_token_and_stops_provider () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let transport, call_count =
    sequence_transport [ tool_use_response; text_response "must-not-run" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
           (fun () -> raise (Eio.Cancel.Cancelled Terminal_cancel_token)))
  in
  (match Agent.run_blocks ~sw agent [ Types.Text "finish" ] with
   | _ -> Alcotest.fail "terminal cancellation must propagate"
   | exception Eio.Cancel.Cancelled Terminal_cancel_token -> ()
   | exception exn -> raise exn);
  Alcotest.(check int) "cancellation stops before next provider" 1 !call_count
;;

let test_terminal_exception_stops_before_next_provider () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let transport, call_count =
    sequence_transport [ tool_use_response; text_response "must-not-run" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
           (fun () -> failwith "terminal boom"))
  in
  (match Agent.run_blocks ~sw agent [ Types.Text "finish" ] with
   | _ -> Alcotest.fail "terminal exception must propagate"
   | exception Failure message ->
     Alcotest.(check string) "original exception" "terminal boom" message
   | exception exn -> raise exn);
  Alcotest.(check int) "exception stops before next provider call" 1 !call_count
;;

let test_terminal_success_stops_stream_before_next_provider () =
  with_temp_trace
  @@ fun trace_path ->
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let trace = Raw_trace.create ~path:trace_path () |> Result.get_ok in
  let transport, call_count =
    sequence_transport [ tool_use_response; text_response "must-not-run" ]
  in
  let agent =
    make_agent
      ~net:env#net
      ~transport
      ~raw_trace:trace
      ~checkpoint_sink:(fun _ -> Ok ())
      ~context_injector:None
      ~on_run_complete:None
      ~tool:
        (time_tool
           ~descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
           ignore)
  in
  (match Agent.run_stream_blocks ~sw ~on_event:ignore agent [ Types.Text "finish" ] with
   | Error error -> Alcotest.fail (Error.to_string error)
   | Ok response ->
     Alcotest.(check bool)
       "terminal response remains tool-use response"
       true
       (response.stop_reason = Types.StopToolUse));
  Alcotest.(check int) "stream stops after one provider call" 1 !call_count
;;

let () =
  Alcotest.run
    "Agent advanced cooperative execution"
    [ ( "lifecycle"
      , [ Alcotest.test_case
            "Advanced run emits lifecycle events"
            `Quick
            test_advanced_run_emits_lifecycle_events
        ; Alcotest.test_case "single tool turn stays ready" `Quick test_single_tool_yield
        ; Alcotest.test_case "nested single cancellation restores the traced parent" `Quick
            test_nested_single_cancellation
        ; Alcotest.test_case "validation failure owns no prior trace" `Quick
            (test_trace_isolation ~single:false)
        ; Alcotest.test_case "untraced single turn owns no prior trace" `Quick
            (test_trace_isolation ~single:true)
        ; Alcotest.test_case
            "Advanced continuation does not append a user input"
            `Quick
            test_advanced_continue_does_not_append_user_input
        ; Alcotest.test_case
            "user input metadata is stamped at creation"
            `Quick
            test_user_input_metadata_is_stamped_at_creation
        ] )
    ; ( "tool boundary"
      , [ Alcotest.test_case
            "yield after context checkpoint without trace"
            `Quick
            (test_yield_after_context_checkpoint Trace_disabled)
        ; Alcotest.test_case
            "yield after context checkpoint with trace"
            `Quick
            (test_yield_after_context_checkpoint Trace_ready)
        ; Alcotest.test_case
            "yield after context checkpoint with refused trace start"
            `Quick
            (test_yield_after_context_checkpoint Trace_start_refused)
        ; Alcotest.test_case
            "continue reaches terminal completion"
            `Quick
            test_continue_reaches_terminal_completion
        ; Alcotest.test_case
            "context checkpoint failure prevents boundary and resume"
            `Quick
            test_context_checkpoint_failure_prevents_boundary_and_resume
        ; Alcotest.test_case
            "assistant checkpoint failure suppresses release and tool"
            `Quick
            test_assistant_checkpoint_failure_suppresses_release_and_tool
        ; Alcotest.test_case
            "release callback failure prevents tool execution without trace"
            `Quick
            (test_release_callback_failure_prevents_tool_execution Trace_disabled)
        ; Alcotest.test_case
            "release callback failure prevents tool execution with trace"
            `Quick
            (test_release_callback_failure_prevents_tool_execution Trace_ready)
        ; Alcotest.test_case
            "release callback failure prevents tool execution with refused trace start"
            `Quick
            (test_release_callback_failure_prevents_tool_execution Trace_start_refused)
        ; Alcotest.test_case
            "regular run releases before tool execution"
            `Quick
            test_regular_run_releases_before_tool_execution
        ; Alcotest.test_case
            "unpaired provider lease callback is rejected"
            `Quick
            test_unpaired_lease_callback_is_rejected
        ; Alcotest.test_case
            "malformed terminal admission keeps provider lease held"
            `Quick
            test_malformed_terminal_admission_keeps_provider_lease_held
        ; Alcotest.test_case
            "terminal success stops Advanced"
            `Quick
            test_terminal_success_stops_advanced_before_next_provider
        ; Alcotest.test_case
            "terminal typed error allows correction"
            `Quick
            test_terminal_typed_error_allows_correction
        ; Alcotest.test_case
            "terminal post-effect error stops provider"
            `Quick
            test_terminal_post_effect_error_stops_before_next_provider
        ; Alcotest.test_case
            "terminal unknown-effect error is typed"
            `Quick
            test_terminal_unknown_effect_error_is_typed
        ; Alcotest.test_case
            "declared tool-round ceiling fails the run"
            `Quick
            test_tool_round_ceiling_fails_the_run
        ; Alcotest.test_case
            "Advanced declared tool-round ceiling fails the run"
            `Quick
            test_advanced_tool_round_ceiling_fails_the_run
        ; Alcotest.test_case
            "no declared ceiling leaves the loop unbounded"
            `Quick
            test_no_ceiling_leaves_the_loop_unbounded
        ; Alcotest.test_case
            "terminal stream detail preserves provider response"
            `Quick
            test_terminal_stream_detail_preserves_canonical_response
        ; Alcotest.test_case
            "terminal cancellation preserves token"
            `Quick
            test_terminal_cancellation_preserves_token_and_stops_provider
        ; Alcotest.test_case
            "terminal exception stops before next provider"
            `Quick
            test_terminal_exception_stops_before_next_provider
        ; Alcotest.test_case
            "terminal success stops stream"
            `Quick
            test_terminal_success_stops_stream_before_next_provider
        ] )
    ]
;;
