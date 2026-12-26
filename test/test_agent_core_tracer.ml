(* agent_core marks its spans through [Agent_core.Tracing]. These tests read
   what MASC's exporter would send for them. *)

open Alcotest
module Tracing = Agent_core.Tracing
module Trace = Opentelemetry.Proto.Trace

(* Returns the spans the exporter was handed while [f] ran, in the order they
   ended. *)
let exported f =
  let spans = ref [] in
  let module Collector = Opentelemetry.Collector in
  let module Backend = struct
    include Collector.Noop_backend

    let send_trace : Trace.resource_spans list Collector.sender =
      { send =
          (fun resources ~ret ->
            List.iter
              (fun (resource : Trace.resource_spans) ->
                 List.iter
                   (fun (scope : Trace.scope_spans) -> spans := !spans @ scope.spans)
                   resource.scope_spans)
              resources;
            ret ())
      }
    ;;
  end
  in
  Collector.set_backend (module Backend);
  let result =
    Fun.protect f ~finally:(fun () -> Collector.set_backend (module Collector.Noop_backend))
  in
  result, !spans
;;

let load_settings ~enabled =
  List.iter
    (fun name ->
       check (option string) (name ^ " is not in the environment") None (Sys.getenv_opt name))
    [ Env_config_runtime.Otel.enabled_env; Env_config_runtime.Otel.endpoint_env ];
  Config_boot_overrides.reset_for_tests ();
  Config_boot_overrides.set_typed
    Env_config_runtime.Otel.enabled_env
    (Config_boot_overrides.Bool enabled);
  Otel_config.load ()
;;

let agent_span kind name : Tracing.span = { kind; name; agent_name = "nana"; turn = 3 }

(* A Keeper turn, and inside it an agent turn that calls a model. *)
let turn () =
  Eio_main.run
  @@ fun _ ->
  Otel_spans.with_span ~name:"keeper turn" (fun _ ->
    Tracing.with_span Agent_core_tracer.tracer (agent_span Agent_run "agent_turn") (fun () ->
      Tracing.with_span
        Agent_core_tracer.tracer
        (agent_span Api_call "create_message")
        (fun () -> Tracing.trace_context_headers Agent_core_tracer.tracer)))
;;

let hex bytes = String.concat "" (List.map (fun c -> Printf.sprintf "%02x" (Char.code c)) (List.of_seq (Bytes.to_seq bytes)))

let test_agent_spans_belong_to_the_keeper_turn () =
  load_settings ~enabled:true;
  match exported turn with
  | headers, [ call; agent; keeper ] ->
    check (list string) "names"
      [ "api_call/create_message"; "agent_run/agent_turn"; "keeper turn" ]
      (List.map (fun (span : Trace.span) -> span.name) [ call; agent; keeper ]);
    check bool "one trace" true
      (Bytes.equal call.trace_id keeper.trace_id && Bytes.equal agent.trace_id keeper.trace_id);
    check bool "the agent turn is a child of the Keeper turn" true
      (Bytes.equal agent.parent_span_id keeper.span_id);
    check bool "the model call is a child of the agent turn" true
      (Bytes.equal call.parent_span_id agent.span_id);
    check bool "only the model call leaves the process" true
      (call.kind = Trace.Span_kind_client && agent.kind = Trace.Span_kind_internal);
    check (list (pair string string)) "the request carries the model call's span"
      [ "traceparent", Printf.sprintf "00-%s-%s-01" (hex call.trace_id) (hex call.span_id) ]
      headers
  | _, spans -> failf "expected three spans, got %d" (List.length spans)
;;

(* Keeper turns share one thread. Each step lets the other Keeper run before it
   opens the next span, so a span kept per thread would get the wrong parent. *)
let test_keepers_at_once_keep_their_own_spans () =
  load_settings ~enabled:true;
  let keeper name () =
    let marked kind f =
      Eio.Fiber.yield ();
      Tracing.with_span Agent_core_tracer.tracer (agent_span kind name) f
    in
    Otel_spans.with_span ~name:("keeper " ^ name) (fun _ ->
      marked Agent_run (fun () ->
        marked Api_call (fun () ->
          Eio.Fiber.yield ();
          Tracing.trace_context_headers Agent_core_tracer.tracer)))
  in
  let (first, second), spans =
    exported (fun () ->
      Eio_main.run (fun _ -> Eio.Fiber.pair (keeper "first") (keeper "second")))
  in
  let find name =
    match List.filter (fun (span : Trace.span) -> String.equal span.name name) spans with
    | [ span ] -> span
    | found -> failf "%d spans are named %s" (List.length found) name
  in
  let belongs name headers =
    let keeper = find ("keeper " ^ name) in
    let agent = find ("agent_run/" ^ name) in
    let call = find ("api_call/" ^ name) in
    check string (name ^ ": the turn has no parent") "" (hex keeper.parent_span_id);
    check string (name ^ ": the agent turn is in its own Keeper turn") (hex keeper.span_id)
      (hex agent.parent_span_id);
    check string (name ^ ": the model call is in its own agent turn") (hex agent.span_id)
      (hex call.parent_span_id);
    check (list (pair string string)) (name ^ ": the request carries its own model call")
      [ "traceparent", Printf.sprintf "00-%s-%s-01" (hex call.trace_id) (hex call.span_id) ]
      headers
  in
  belongs "first" first;
  belongs "second" second
;;

let test_turned_off_exports_nothing () =
  load_settings ~enabled:false;
  let headers, spans = exported turn in
  check int "no spans" 0 (List.length spans);
  check (list (pair string string)) "no headers" [] headers
;;

let () =
  run "agent_core_tracer"
    [ ( "export"
      , [ test_case "agent spans belong to the Keeper turn" `Quick
            test_agent_spans_belong_to_the_keeper_turn
        ; test_case "Keepers at once keep their own spans" `Quick
            test_keepers_at_once_keep_their_own_spans
        ; test_case "[otel] enabled = false exports nothing" `Quick
            test_turned_off_exports_nothing
        ] )
    ]
;;
