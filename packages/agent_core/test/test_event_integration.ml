(** Integration tests for Event_bus run/handoff lifecycle variants:
    AgentStarted, AgentCompleted, AgentFailed, AgentCancelled,
    HandoffRequested, and HandoffCompleted.

    These verify that [lib/agent/agent.ml] ([run], [run_with_handoffs])
    publishes the surface end-to-end — not just that the variants
    typecheck. *)

open Alcotest
open Agent_core

let event_kind (event : Event_bus.event) = Event_bus.payload_kind event.payload

let local_provider_config ~base_url ~model_id =
  Llm_provider.Provider_config.make
    ~kind:Llm_provider.Provider_config.OpenAI_compat
    ~provider_id:"test"
    ~model_id
    ~base_url
    ~api_key:""
    ~headers:[ "Content-Type", "application/json" ]
    ~request_path:"/v1/chat/completions"
    ()
;;

(* ── A. run_with_handoffs emits Handoff{Requested,Completed} ──── *)

(* Reuse the same mock wire format as test_handoff: OpenAI-compatible
   chat.completions that responds with the exact target tool on the
   first request and a plain text response on the second. *)

let response_for_message body_str =
  let open Yojson.Safe.Util in
  let json = Yojson.Safe.from_string body_str in
  let messages = json |> member "messages" |> to_list in
  let last_msg = List.hd (List.rev messages) in
  let role = last_msg |> member "role" |> to_string_option |> Option.value ~default:"" in
  match role with
  | "tool" ->
    Printf.sprintf
      {|{"id":"chatcmpl-final","object":"chat.completion","model":"c","choices":[{"index":0,"message":{"role":"assistant","content":"done"},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
  | _ ->
    let text =
      last_msg |> member "content" |> to_string_option |> Option.value ~default:""
    in
    if text = "delegate"
    then
      {|{"id":"chatcmpl-handoff","object":"chat.completion","model":"c","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"h-1","type":"function","function":{"name":"researcher","arguments":"{\"prompt\":\"sub\"}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|}
    else
      {|{"id":"chatcmpl-sub","object":"chat.completion","model":"c","choices":[{"index":0,"message":{"role":"assistant","content":"sub ok"},"finish_reason":"stop"}],"usage":{"prompt_tokens":0,"completion_tokens":0,"total_tokens":0}}|}
;;

let mock_handler _conn req body =
  match Uri.path (Cohttp.Request.uri req) with
  | "/v1/chat/completions" ->
    let body_str = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    Cohttp_eio.Server.respond_string ~status:`OK ~body:(response_for_message body_str) ()
  | _ -> Cohttp_eio.Server.respond_string ~status:`Not_found ~body:"nf" ()
;;

let fresh_port () =
  let s = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt s Unix.SO_REUSEADDR true;
  Unix.bind s (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname s with
    | Unix.ADDR_INET (_, p) -> p
    | _ -> failwith "not inet"
  in
  Unix.close s;
  port
;;

let skip_if_bisect label =
  match Sys.getenv_opt "BISECT_ENABLE" with
  | Some ("1" | "yes" | "true") ->
    Printf.printf "  [SKIP] %s under bisect coverage run\n%!" label;
    Alcotest.skip ()
  | _ -> ()
;;

let test_handoff_emits_request_and_completion () =
  skip_if_bisect "run_with_handoffs emits Requested+Completed";
  let port = fresh_port () in
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let socket =
      Eio.Net.listen
        env#net
        ~sw
        ~backlog:128
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let server = Cohttp_eio.Server.make ~callback:mock_handler () in
    Eio.Fiber.fork ~sw (fun () ->
      Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    let bus = Event_bus.create () in
    let config =
      Event_bus.subscription_config ~capacity:16 ~overflow:Event_bus.Drop_newest
      |> Result.get_ok
    in
    let sub = Event_bus.subscribe ~config bus in
    let target =
      let parent_config = Types.default_config ~model:"test-model" in
      { Handoff.name = "researcher"
      ; description = "Research specialist"
      ; config =
          { parent_config with name = "researcher"; system_prompt = Some "Research." }
      ; tools = []
      }
    in
    let provider_config = local_provider_config ~base_url ~model_id:"mock" in
    let options =
      { Agent.default_options with
        provider_config = Some provider_config
      ; event_bus = Some bus
      }
    in
    let agent =
      Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
        ~config:(Types.default_config ~model:"test-model")
        ~net:env#net
        ~options
        ()
    in
    (match Agent.run_with_handoffs ~sw agent ~targets:[ target ] "delegate" with
     | Ok _ -> ()
     | Error error -> fail (Error.to_string error));
    check bool "handoff leaves the parent completed" true
      (match Agent.lifecycle agent with
       | Some {status=Completed; finished_at=Some _; _} -> true
       | _ -> false);
    check bool "parent history includes the result" true
      (List.exists (fun (m : Types.message) -> m.role = Types.Assistant &&
         List.mem (Types.Text "done") m.content) (Agent.state agent).messages);
    check bool "target is absent after the call" false
      (Tool_set.mem target.name (Agent.tools agent));
    let events = Event_bus.drain sub in
    let names = List.map event_kind events in
    check bool "handoff requested emitted" true (List.mem "handoff_requested" names);
    check bool "handoff completed emitted" true (List.mem "handoff_completed" names);
    (* Requested must precede Completed. *)
    let req_idx =
      List.find_index (( = ) "handoff_requested") names |> Option.value ~default:(-1)
    in
    let done_idx =
      List.find_index (( = ) "handoff_completed") names |> Option.value ~default:(-1)
    in
    check bool "requested before completed" true (req_idx < done_idx);
    (* Payload checks: from_agent/to_agent flow direction. *)
    let reqs = List.filter (fun e -> event_kind e = "handoff_requested") events in
    (match (List.hd reqs).payload with
     | Event_bus.HandoffRequested { from_agent = _; to_agent; reason } ->
       check string "to_agent" "researcher" to_agent;
       (* [reason] carries the sub-agent prompt passed to the target tool,
          not the parent prompt. *)
       check string "reason carries sub-prompt" "sub" reason
     | _ -> fail "expected HandoffRequested payload");
    (* Causation chain (#877): HandoffCompleted.caused_by must point
       at the HandoffRequested envelope that opened the handoff.
       HandoffRequested itself is the chain root. *)
    let requested =
      try List.find (fun e -> event_kind e = "handoff_requested") events with
      | Not_found -> fail "HandoffRequested missing"
    in
    let completed =
      try List.find (fun e -> event_kind e = "handoff_completed") events with
      | Not_found -> fail "HandoffCompleted missing"
    in
    check
      (option string)
      "HandoffRequested.caused_by is None (root)"
      None
      requested.meta.caused_by;
    check
      (option string)
      "HandoffCompleted.caused_by points at requested.run_id"
      (Some requested.meta.run_id)
      completed.meta.caused_by;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* ── B. Agent.run emits AgentStarted and one terminal outcome ── *)

(* [publish_started]/[publish_finished] in
   [lib/agent/agent_lifecycle_events.ml] emit a start and one terminal
   outcome around every run of [Agent.run]. *)

let with_mock_server ~handler f =
  let port = fresh_port () in
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let socket =
      Eio.Net.listen
        env#net
        ~sw
        ~backlog:128
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    let server = Cohttp_eio.Server.make ~callback:handler () in
    Eio.Fiber.fork ~sw (fun () ->
      Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    f ~sw env base_url;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let find_kind kind events =
  try List.find (fun e -> event_kind e = kind) events with
  | Not_found -> fail (Printf.sprintf "%s missing" kind)
;;

let index_of_kind kind names =
  List.find_index (( = ) kind) names |> Option.value ~default:(-1)
;;

let count_name kind names =
  List.fold_left
    (fun count name -> if String.equal name kind then count + 1 else count)
    0
    names
;;

let terminal_count names =
  count_name "agent_completed" names
  + count_name "agent_failed" names
  + count_name "agent_cancelled" names
;;

let run_agent_once ~sw env ~base_url bus =
  let provider_config = local_provider_config ~base_url ~model_id:"mock" in
  let options =
    { Agent.default_options with
      provider_config = Some provider_config
    ; event_bus = Some bus
    }
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Types.default_config ~model:"test-model")
      ~net:env#net
      ~options
      ()
  in
  let result = Agent.run ~sw agent "hello" in
  agent, result
;;

let test_run_emits_started_and_completed () =
  skip_if_bisect "Agent.run emits Started+Completed";
  with_mock_server ~handler:mock_handler (fun ~sw env base_url ->
    let bus = Event_bus.create () in
    let config =
      Event_bus.subscription_config ~capacity:16 ~overflow:Event_bus.Drop_newest
      |> Result.get_ok
    in
    let sub = Event_bus.subscribe ~config bus in
    let agent, result = run_agent_once ~sw env ~base_url bus in
    let response =
      match result with
      | Ok response -> response
      | Error error -> fail (Error.to_string error)
    in
    let events = Event_bus.drain sub in
    let names = List.map event_kind events in
    check bool "agent_started emitted" true (List.mem "agent_started" names);
    check int "one agent_completed emitted" 1 (count_name "agent_completed" names);
    check bool "agent_failed not emitted" false (List.mem "agent_failed" names);
    check int "one terminal outcome emitted" 1 (terminal_count names);
    check
      bool
      "started before completed"
      true
      (index_of_kind "agent_started" names < index_of_kind "agent_completed" names);
    let started = find_kind "agent_started" events in
    let completed = find_kind "agent_completed" events in
    let agent_name = (Agent.state agent).config.name in
    (match started.payload with
     | Event_bus.AgentStarted r ->
       check string "started agent_name" agent_name r.agent_name;
       check string "started task_id is the started run_id" started.meta.run_id r.task_id
     | _ -> fail "expected AgentStarted payload");
    (match completed.payload with
     | Event_bus.AgentCompleted r ->
       check string "completed agent_name" agent_name r.agent_name;
       check string "completed task_id groups the run" started.meta.run_id r.task_id;
       check string "completed carries returned response" response.id r.response.id;
       check bool "completed elapsed non-negative" true (r.elapsed >= 0.)
     | _ -> fail "expected AgentCompleted payload");
    check
      string
      "shared correlation_id"
      started.meta.correlation_id
      completed.meta.correlation_id;
    check
      (option string)
      "completed caused_by points at started.run_id"
      (Some started.meta.run_id)
      completed.meta.caused_by)
;;

(* HTTP 400 classifies as non-retryable [InvalidRequest], so the run fails
   immediately without retry backoff. *)
let failing_mock_handler _conn _req _body =
  Cohttp_eio.Server.respond_string
    ~status:`Bad_request
    ~body:
      {|{"error":{"message":"mock run failure","type":"invalid_request_error","code":400}}|}
    ()
;;

let test_run_emits_only_failed_on_error () =
  skip_if_bisect "Agent.run emits only Failed on error";
  with_mock_server ~handler:failing_mock_handler (fun ~sw env base_url ->
    let bus = Event_bus.create () in
    let config =
      Event_bus.subscription_config ~capacity:16 ~overflow:Event_bus.Drop_newest
      |> Result.get_ok
    in
    let sub = Event_bus.subscribe ~config bus in
    let agent, result = run_agent_once ~sw env ~base_url bus in
    (match result with
     | Ok _ -> fail "expected run failure"
     | Error _ -> ());
    let events = Event_bus.drain sub in
    let names = List.map event_kind events in
    check bool "agent_started emitted" true (List.mem "agent_started" names);
    check bool "agent_completed not emitted" false (List.mem "agent_completed" names);
    check int "one agent_failed emitted" 1 (count_name "agent_failed" names);
    check int "one terminal outcome emitted" 1 (terminal_count names);
    check
      bool
      "started before failed"
      true
      (index_of_kind "agent_started" names < index_of_kind "agent_failed" names);
    let started = find_kind "agent_started" events in
    let failed = find_kind "agent_failed" events in
    let agent_name = (Agent.state agent).config.name in
    (match failed.payload with
     | Event_bus.AgentFailed r ->
       check string "failed agent_name" agent_name r.agent_name;
       check string "failed task_id groups the run" started.meta.run_id r.task_id;
       check
         bool
         "failed error non-empty"
         true
         (String.length (Error.to_string r.error) > 0);
       check bool "failed elapsed non-negative" true (r.elapsed >= 0.)
     | _ -> fail "expected AgentFailed payload");
    check
      (option string)
      "failed caused_by points at started.run_id"
      (Some started.meta.run_id)
      failed.meta.caused_by)
;;

(* ── C. with_run_lifecycle_events closes Started on synchronous exn ── *)

(* F5 regression: when the run switch is cancelled mid-flight, [Agent.run]
   observes [Eio.Cancel.Cancelled] from the inner pipeline.  Before the
   exception-arm fix in [lib/agent/agent_lifecycle_events.ml], that path
   skipped [publish_finished], leaving a dangling [AgentStarted] with no
   terminal event.  The wrapper now mirrors the
   [Agent_trace] exception-arm contract: publish a terminal event, then
   re-raise.  The terminal event is [AgentCancelled] carrying the exception
   the switch was failed with, not an [AgentFailed] internal error (#38608). *)

let slow_handler _conn _req _body =
  (* Hold the connection so the agent is mid HTTP read when the sub-switch
     is cancelled below.  Cancellation raises [Eio.Cancel.Cancelled]
     inside the in-flight read. *)
  Unix.sleepf 30.0 |> ignore;
  Cohttp_eio.Server.respond_string ~status:`OK ~body:"never" ()
;;

let test_run_emits_terminal_on_switch_cancel () =
  skip_if_bisect "Agent.run emits terminal on switch cancel";
  with_mock_server ~handler:slow_handler (fun ~sw env base_url ->
    let bus = Event_bus.create () in
    let config =
      Event_bus.subscription_config ~capacity:32 ~overflow:Event_bus.Drop_newest
      |> Result.get_ok
    in
    let sub = Event_bus.subscribe ~config bus in
    let provider_config = local_provider_config ~base_url ~model_id:"mock" in
    let options =
      { Agent.default_options with
        provider_config = Some provider_config
      ; event_bus = Some bus
      }
    in
    let agent =
      Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
        ~config:(Types.default_config ~model:"test-model")
        ~net:env#net
        ~options
        ()
    in
    (* Run the agent in its own sub-switch so we can cancel it without
       tearing down the outer mock-server switch. *)
    (try
       Eio.Switch.run
       @@ fun agent_sw ->
       let (_ : unit) =
         Eio.Fiber.fork ~sw:agent_sw (fun () ->
           let _ = Agent.run ~sw:agent_sw agent "hello" in
           ())
       in
       (* Yield once so the forked fiber can enter [Agent.run] and
          publish [AgentStarted].  The slow handler keeps the forked
          fiber in an in-flight HTTP read when we cancel. *)
       Eio.Fiber.yield ();
       Eio.Switch.fail agent_sw Exit
     with
     | Exit -> ());
    (* Sub-switch has been torn down.  The outer switch is still live,
       so [Event_bus.drain] (which uses [Eio.Mutex]) works.  Whatever
       events were published before the cancellation re-raise must be
       available on the bus. *)
    let events = Event_bus.drain sub in
    let names = List.map event_kind events in
    check bool "agent_started emitted" true (List.mem "agent_started" names);
    check bool "agent_completed not emitted" false (List.mem "agent_completed" names);
    check int "no agent_failed emitted" 0 (count_name "agent_failed" names);
    check int "one agent_cancelled emitted" 1 (count_name "agent_cancelled" names);
    check int "one terminal outcome emitted" 1 (terminal_count names);
    (match (find_kind "agent_cancelled" events).payload with
     | Event_bus.AgentCancelled { reason = Exit; _ } -> ()
     | Event_bus.AgentCancelled { reason; _ } ->
       fail ("cancelled with an unexpected reason: " ^ Printexc.to_string reason)
     | _ -> fail "expected AgentCancelled payload");
    Eio.Switch.fail sw Exit)
;;

(* ── D. with_run_lifecycle_events names a raised run's outcome ───── *)

(* #38608: every cancellation reached [AgentFailed] as
   [Internal "Unhandled exception: Cancelled: ..."], so an operator stop or a
   lost race read as a broken agent-core invariant (1,597 of 1,974 live
   [internal_error] rows, 11-06..11-27). These run the wrapper directly under
   a real Eio cancellation, a real Eio timeout, and an ordinary exception. *)

let lifecycle_bus () =
  let bus = Event_bus.create () in
  let config =
    Event_bus.subscription_config ~capacity:16 ~overflow:Event_bus.Drop_newest
    |> Result.get_ok
  in
  bus, Event_bus.subscribe ~config bus
;;

let run_lifecycle ~bus f =
  Agent_lifecycle_events.with_run_lifecycle_events
    ~event_bus:(Some bus)
    ~agent_name:"lifecycle-agent"
    ~raw_trace:None
    ~current_run_id:(fun () -> None)
    ~classify:(fun (_ : (unit, unit) result) ->
      fail "a raised run has no result to classify")
    f
;;

let test_cancellation_publishes_cancelled () =
  Eio_main.run
  @@ fun _env ->
  let bus, sub = lifecycle_bus () in
  let raised = ref None in
  (try
     Eio.Switch.run
     @@ fun run_sw ->
     Eio.Fiber.fork ~sw:run_sw (fun () ->
       match run_lifecycle ~bus (fun () -> Eio.Fiber.await_cancel ()) with
       | Ok () | Error () -> ()
       | exception exn ->
         raised := Some exn;
         raise exn);
     Eio.Fiber.yield ();
     Eio.Switch.fail run_sw Exit
   with
   | Exit -> ());
  (match !raised with
   | Some (Eio.Cancel.Cancelled Exit) -> ()
   | Some exn -> fail ("re-raised a different exception: " ^ Printexc.to_string exn)
   | None -> fail "the cancellation was not re-raised");
  let events = Event_bus.drain sub in
  let names = List.map event_kind events in
  check (list string) "started, then cancelled" [ "agent_started"; "agent_cancelled" ] names;
  let started = find_kind "agent_started" events in
  match find_kind "agent_cancelled" events with
  | { Event_bus.payload = Event_bus.AgentCancelled { reason = Exit; agent_name; task_id; elapsed }; meta } ->
    check string "agent_name" "lifecycle-agent" agent_name;
    check string "task_id groups the run" started.meta.run_id task_id;
    check bool "elapsed non-negative" true (elapsed >= 0.);
    check (option string) "caused_by points at started" (Some started.meta.run_id) meta.caused_by
  | { Event_bus.payload = Event_bus.AgentCancelled { reason; _ }; _ } ->
    fail ("cancelled with an unexpected reason: " ^ Printexc.to_string reason)
  | _ -> fail "expected AgentCancelled payload"
;;

let test_nested_cancel_then_timeout () =
  Eio_main.run @@ fun _env ->
  let bus, sub = lifecycle_bus () in
  let current = Agent_lifecycle_events.current_invocation_id in
  let parent_id = ref None and child_id = ref None and resumed_id = ref None in
  let child () =
    child_id := current ();
    raise (Eio.Cancel.Cancelled Exit)
  in
  let parent () =
    parent_id := current ();
    (match run_lifecycle ~bus child with
     | Ok () | Error () -> fail "the cancelled child returned"
     | exception Eio.Cancel.Cancelled Exit -> ());
    resumed_id := current ();
    raise (Eio.Cancel.Cancelled Eio.Time.Timeout)
  in
  (match run_lifecycle ~bus parent with
   | Ok () | Error () -> fail "the parent returned"
   | exception Eio.Cancel.Cancelled Eio.Time.Timeout -> ());
  check (option string) "neither invocation remains active" None (current ());
  match Event_bus.drain sub with
  | [ { payload = AgentStarted { task_id = outer; _ }; meta = parent_start }
    ; { payload = AgentStarted { task_id = inner; _ }; meta = child_start }
    ; { payload = AgentCancelled { reason = Exit; task_id = cancelled; _ }; meta = child_end }
    ; { payload = AgentFailed { error = Error.Api (Retry.Timeout _); task_id = failed; _ }
      ; meta = parent_end } ] ->
    check (option string) "parent owns its start" (Some parent_start.run_id) !parent_id;
    check (option string) "child owns its start" (Some child_start.run_id) !child_id;
    check (option string) "child cancellation restores the parent" !parent_id !resumed_id;
    check string "parent task" parent_start.run_id outer;
    check string "child task" child_start.run_id inner;
    check bool "separate invocations" true (not (String.equal outer inner));
    check string "child cancellation belongs to the child" inner cancelled;
    check string "parent timeout belongs to the parent" outer failed;
    check (option string) "child cause" (Some child_start.run_id) child_end.caused_by;
    check (option string) "parent cause" (Some parent_start.run_id) parent_end.caused_by
  | _ -> fail "each start must have its own terminal outcome"
;;

let test_timeout_stays_failed () =
  Eio_main.run
  @@ fun env ->
  let bus, sub = lifecycle_bus () in
  (match
     Eio.Time.with_timeout_exn env#clock 0.01 (fun () ->
       run_lifecycle ~bus (fun () -> Eio.Fiber.await_cancel ()))
   with
   | Ok () | Error () -> fail "the timed-out run returned"
   | exception Eio.Time.Timeout -> ());
  let events = Event_bus.drain sub in
  let names = List.map event_kind events in
  check (list string) "started, then failed" [ "agent_started"; "agent_failed" ] names;
  match (find_kind "agent_failed" events).payload with
  | Event_bus.AgentFailed { error = Error.Api (Retry.Timeout _); _ } -> ()
  | Event_bus.AgentFailed { error; _ } ->
    fail ("expected Api Timeout, got " ^ Error.to_string error)
  | _ -> fail "expected AgentFailed payload"
;;

let test_unhandled_exception_stays_internal () =
  Eio_main.run
  @@ fun _env ->
  let bus, sub = lifecycle_bus () in
  (match run_lifecycle ~bus (fun () -> failwith "boom") with
   | Ok () | Error () -> fail "the raising run returned"
   | exception Failure message -> check string "re-raised unchanged" "boom" message);
  let events = Event_bus.drain sub in
  let names = List.map event_kind events in
  check (list string) "started, then failed" [ "agent_started"; "agent_failed" ] names;
  match (find_kind "agent_failed" events).payload with
  | Event_bus.AgentFailed { error = Error.Internal message; _ } ->
    check string "internal wording" "Unhandled exception: Failure(\"boom\")" message
  | Event_bus.AgentFailed { error; _ } ->
    fail ("expected Internal, got " ^ Error.to_string error)
  | _ -> fail "expected AgentFailed payload"
;;

(* ── Entry point ─────────────────────────────────────────────────── *)

let () =
  if Sys.getenv_opt "ANTHROPIC_API_KEY" = None
  then Unix.putenv "ANTHROPIC_API_KEY" "test-mock-key";
  run
    "Event_integration"
    [ ( "handoff_lifecycle"
      , [ test_case
            "run_with_handoffs emits Requested+Completed"
            `Quick
            test_handoff_emits_request_and_completion
        ] )
    ; ( "run_lifecycle"
      , [ test_case
            "Agent.run emits Started+Completed"
            `Quick
            test_run_emits_started_and_completed
        ; test_case
            "Agent.run emits only Failed on error"
            `Quick
            test_run_emits_only_failed_on_error
        ; test_case
            "Agent.run emits terminal on switch cancel"
            `Quick
            test_run_emits_terminal_on_switch_cancel
        ] )
    ; ( "raised_run_outcome"
      , [ test_case
            "an Eio cancellation publishes AgentCancelled"
            `Quick
            test_cancellation_publishes_cancelled
        ; test_case "cancelled child and timed out parent retain their own outcomes"
            `Quick test_nested_cancel_then_timeout
        ; test_case "a timeout stays AgentFailed Api Timeout" `Quick test_timeout_stays_failed
        ; test_case
            "an unhandled exception stays AgentFailed Internal"
            `Quick
            test_unhandled_exception_stays_internal
        ] )
    ]
;;
