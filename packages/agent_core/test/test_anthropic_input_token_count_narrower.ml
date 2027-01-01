open Alcotest
open Llm_provider
open Types
open Test_anthropic_input_token_count_fixture

let test_serialized_message_rows ~stream () =
  let observations = ref [] in
  let input_binding = ref None in
  let context origin text = { (msg User [ Text text ]) with origin } in
  let repeated = msg User [ Text "repeated user text" ] in
  let inputs config =
    let source =
      match Reasoning_dialect.reasoning_source_for_provider_config config with
      | Ok source -> source
      | Error detail -> fail detail
    in
    let with_unbound_reasoning content =
      let reasoning = Thinking { signature = Some "fixture-signature"; content = "plan" } in
      let message = msg Assistant (reasoning :: content) in
      { message with metadata = Reasoning_source.metadata source }
    in
    [ repeated
    ; context Historical_system_context "spent context"
    ; repeated
    ; context Historical_system_context "context before discarded assistant"
    ; with_unbound_reasoning []
    ; msg User [ Text "next user text" ]
    ; context System_context "placed context"
    ; with_unbound_reasoning
        [ ToolUse { id = "tool-1"; name = "inspect"; input = `Assoc [] } ]
    ; msg Tool
        [ ToolResult
            { tool_use_id = "tool-1"; content = "tool result"; outcome = Tool_succeeded
            ; json = None; content_blocks = None } ]
    ; context Tool_result_followup "tool follow-up"
    ; { (msg User []) with origin = Tool_result_followup }
    ; msg User [ Text "latest user text" ]
    ; msg Assistant []
    ]
  in
  let outcome, completion_body =
    with_admitted_http_mock ~stream
    @@ fun ~sw:_ ~net ~base_url ->
    let model_capabilities_override =
      { Capabilities.anthropic_capabilities with
        reasoning_replay_override = Force_turn_scoped_system_context_preserve_always }
    in
    let config = config ~model_capabilities_override base_url in
    let inputs = inputs config in
    let request_wire_observer observation =
      observations := observation :: !observations;
      let equal_observation =
        Request_wire_observer.observation_to_yojson observation
        |> Request_wire_observer.observation_of_yojson
        |> Result.get_ok
      in
      input_binding := Some
        ( Request_wire_observer.matches_input observation inputs
        , Request_wire_observer.matches_input observation (List.map Fun.id inputs)
        , Request_wire_observer.matches_input equal_observation inputs );
      Ok ()
    in
    let serialized =
      match Complete.prepare_request ~config ~messages:inputs ~tools:[ tool ] ()
            |> Complete.admit_request_body ~stream with
      | Ok serialized -> serialized
      | Error _ -> fail "could not serialize the fixture"
    in
    let outcome =
      if stream
      then Complete.complete_stream_serialized ~net serialized
             ~request_wire_observer ~on_event:(fun _ -> ()) ()
      else Complete.complete_serialized ~net serialized ~request_wire_observer ()
    in
    check bool "binding ends with the observer callback" false
      (List.exists (fun observation -> Request_wire_observer.matches_input observation inputs)
        !observations);
    outcome
  in
  (match outcome.Completion_outcome.result with
   | Ok _ -> ()
   | Error _ -> fail "the mock did not return a completion");
  let body = match completion_body with
    | Some body -> body
    | None -> fail "serialized request never reached the server"
  in
  check_pre_dispatch_serialization ~label:"wire occurrence" ~body !observations;
  check bool "only the callback's actual observation and selected input bind" true
    (!input_binding = Some (true, false, false));
  let open Yojson.Safe.Util in
  let rows = Yojson.Safe.from_string body |> member "messages" |> to_list in
  check int "serialized row count" 7 (List.length rows);
  check bool "identical messages occupy separate rows" true
    (List.nth rows 0 = List.nth rows 1);
  check string "context was lowered to provider system role" "system"
    (List.nth rows 3 |> member "role" |> to_string);
  let block_types index =
    List.nth rows index |> member "content" |> to_list
    |> List.map (fun block -> member "type" block |> to_string)
  in
  check (list string) "discarding reasoning keeps the rest of the row"
    [ "tool_use" ] (block_types 4);
  check (list string) "tool result and follow-up share one row"
    [ "tool_result"; "text" ] (block_types 5);
  match !observations with
  | [ { Request_wire_observer.message_rows = Some (Grouped receipt); _ } ] ->
    let legacy = Request_wire_observer.message_rows_to_yojson receipt in
    check bool "a previously archived Messages layout still decodes" true
      (Request_wire_observer.message_layout_of_yojson legacy = Ok (Grouped receipt));
    check bool "the Messages record retains its original JSON shape" true
      (Request_wire_observer.message_layout_to_yojson (Grouped receipt) = legacy);
    check int "all input occurrences" 13 receipt.input_message_count;
    check (list (list int)) "serialized row ancestry"
      [ [ 0 ]; [ 2 ]; [ 5 ]; [ 6 ]; [ 7 ]; [ 8; 9 ]; [ 11 ] ]
      receipt.source_indices_by_wire_row
  | _ -> fail "missing occurrence metadata for the dispatched body"
;;

(* In-run narrower requests. Every request carries one marker message. The
   count endpoint measures a request whose marker says too-large past the
   512-token limit and any other request at 10 tokens. *)
let contains ~sub text =
  let sub_length = String.length sub in
  let rec from index =
    index + sub_length <= String.length text
    && (String.equal (String.sub text index sub_length) sub || from (index + 1))
  in
  from 0
;;

let measured_by_marker body = if contains ~sub:"too-large" body then 1000 else 10

let narrowing_projection ~media_store ~asked ~first narrower history =
  Agent_core.History.to_wire_messages media_store history
  |> Result.map_error (fun error -> Agent_core.Error.Media error)
  |> Result.map (fun provider_messages ->
    let marked marker = provider_messages @ [ msg User [ Text marker ] ] in
    { Agent_core.Agent.request = marked first
    ; narrower =
        List.mapi
          (fun index narrow refusal ->
             asked := (index, refusal) :: !asked;
             Result.map (Option.map marked) (narrow refusal))
          narrower
    })
;;

let run_narrowing ?(count_of = measured_by_marker) ~stream narrower =
  let asked = ref [] in
  let counted = ref 0 in
  let observations = ref [] in
  let result, completion_body =
    with_admitted_http_mock
      ~stream
      ~count_of:(fun body ->
        incr counted;
        count_of body)
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let media_store = Agent_core.History.Memory_store.create () in
    let agent =
      build_admission_agent
        ~media_store
        ~net
        ~provider_config
        ~model_input_projection:
          (narrowing_projection ~media_store ~asked ~first:"first-request-too-large" narrower)
        ~pre_dispatch_serialization_observer:(fun observation ->
          observations := observation :: !observations;
          Ok ())
        ()
    in
    if stream
    then Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "narrow the request"
    else Agent_core.Agent.run ~sw agent "narrow the request"
  in
  result, completion_body, List.rev !asked, !counted, !observations
;;

let is_size_refusal_before_sending = function
  | Agent_core.Error.Api (Retry.ContextOverflow { limit = Some 512; _ }) -> true
  | _ -> false
;;

let test_the_first_request_that_fits_is_the_one_sent ~stream () =
  let result, completion_body, asked, counted, observations =
    run_narrowing
      ~stream
      [ (fun _ -> Ok (Some "second-request-too-large"))
      ; (fun _ -> Ok (Some "third-request-fits"))
      ; (fun _ -> fail "a narrower request after the accepted one was asked")
      ]
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check (list int) "narrower requests are asked front to back until one fits" [ 0; 1 ]
    (List.map fst asked);
  check bool "each step receives the refusal made before sending" true
    (List.for_all (fun (_, refusal) -> is_size_refusal_before_sending refusal) asked);
  check int "every compared request is measured once" 3 counted;
  match completion_body with
  | None -> fail "the request that fits was not sent"
  | Some body ->
    check bool "the third request is the one sent" true
      (contains ~sub:"third-request-fits" body);
    check bool "no refused request is sent" false (contains ~sub:"too-large" body);
    check_pre_dispatch_serialization ~label:"narrowed route" ~body observations
;;

let test_a_step_without_a_request_passes_the_refusal_on () =
  let result, completion_body, asked, counted, _observations =
    run_narrowing
      ~stream:false
      [ (fun _ -> Ok None); (fun _ -> Ok (Some "third-request-fits")) ]
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  (match asked with
   | [ (0, first); (1, second) ] ->
     check bool "the next step receives the same refusal" true (first == second)
   | _ -> fail "both steps were expected, in order");
  check int "a step without a request measures nothing" 2 counted;
  check bool "the request that fits is sent" true
    (match completion_body with
     | Some body -> contains ~sub:"third-request-fits" body
     | None -> false)
;;

let test_the_last_refusal_ends_the_turn_when_requests_run_out () =
  let result, completion_body, asked, counted, observations =
    run_narrowing ~stream:false [ (fun _ -> Ok (Some "second-request-too-large")) ]
  in
  (match result with
   | Error error when is_size_refusal_before_sending error -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "no request fits, so the turn must end");
  check (list int) "the one narrower request is asked" [ 0 ] (List.map fst asked);
  check int "both requests are measured" 2 counted;
  check bool "nothing is sent" true (Option.is_none completion_body);
  check int "nothing is dispatched" 0 (List.length observations)
;;

let test_a_failed_step_ends_the_turn_with_its_own_error () =
  let failure = Agent_core.Error.Internal "narrower request unavailable" in
  let result, completion_body, asked, counted, _observations =
    run_narrowing
      ~stream:false
      [ (fun _ -> Error failure); (fun _ -> Ok (Some "third-request-fits")) ]
  in
  (match result with
   | Error error ->
     check string "the step's own error ends the turn"
       (Agent_core.Error.to_string failure)
       (Agent_core.Error.to_string error)
   | Ok _ -> fail "a failed step must end the turn");
  check (list int) "no step after the failed one is asked" [ 0 ] (List.map fst asked);
  check int "only the first request is measured" 1 counted;
  check bool "nothing is sent" true (Option.is_none completion_body)
;;

(* A narrower request that cannot be measured is no request: the turn ends
   with the refusal before it, as it would without narrower requests. The
   count endpoint answers a negative count for it, which the count parser
   refuses. *)
let test_an_unmeasurable_narrower_request_leaves_the_refusal_before_it () =
  let unmeasurable body =
    if contains ~sub:"unmeasurable" body then -1 else measured_by_marker body
  in
  let result, completion_body, asked, counted, observations =
    run_narrowing
      ~count_of:unmeasurable
      ~stream:false
      [ (fun _ -> Ok (Some "second-request-unmeasurable"))
      ; (fun _ -> fail "a step after the unmeasurable request was asked")
      ]
  in
  (match result with
   | Error error when is_size_refusal_before_sending error -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "an unmeasurable narrower request must not be sent");
  check (list int) "only the step before it is asked" [ 0 ] (List.map fst asked);
  check int "both requests are counted" 2 counted;
  check bool "nothing is sent" true (Option.is_none completion_body);
  check int "nothing is dispatched" 0 (List.length observations)
;;

(* A non-size provider refusal of a sent request is not a size refusal: no
   narrower request is asked. *)
let test_a_provider_refusal_asks_no_narrower_request () =
  let asked = ref [] in
  let (result, sent), _captured =
    with_mock ~status:`OK ~response:{|{"input_tokens":10}|}
    @@ fun ~sw ~net ~base_url ->
    let provider_config = config ~max_context:512 base_url in
    let media_store = Agent_core.History.Memory_store.create () in
    let sent = ref 0 in
    let transport =
      Llm_provider.Llm_transport.custom
        { Llm_transport.complete_sync =
            (fun _ ->
              incr sent;
              { Llm_transport.response =
                  Error
                    (Http_error.HttpError
                       { code = 500
                       ; body = Http_error.Received "upstream internal error"
                       ; retry_after_header = None
                       })
              ; latency_ms = Some 1
              })
        ; complete_stream =
            (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
        }
    in
    let agent =
      build_admission_agent
        ~media_store
        ~net
        ~provider_config
        ~transport
        ~model_input_projection:
          (narrowing_projection ~media_store ~asked ~first:"first-request-fits"
             [ (fun _ -> Ok (Some "second-request-fits")) ])
        ()
    in
    let result = Agent_core.Agent.run ~sw agent "the provider refuses" in
    result, !sent
  in
  (match result with
   | Error (Agent_core.Error.Api (Retry.ServerError { status = 500; _ })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "a provider refusal must end the turn");
  check int "the request is sent once" 1 sent;
  check int "a non-size provider refusal asks no narrower request" 0 (List.length !asked)
;;

(* P0-1a: even when count_tokens passes on an exact-fit provider, a
   pre-generation HTTP ContextOverflow invokes narrower requests cleanly. *)
let test_exact_fit_http_overflow_triggers_narrower () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let counted = ref 0 in
  let net = Eio.Stdenv.net env in
  let base_url, _completion_body =
    serve_admitted
      ~sw
      ~net
      ~count_of:(fun _ -> 10)
      ~on_count:(fun _ -> incr counted)
      ~stream:false
  in
  let provider_config = config ~max_context:512 base_url in
  let media_store = Agent_core.History.Memory_store.create () in
  let sent = ref 0 in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ ->
            incr sent;
            if !sent = 1
            then
              { Llm_transport.response =
                  Error
                    (Http_error.ProviderFailure
                       { kind = Http_error.Context_overflow { limit = Some 512 }
                       ; message = "prompt exceeded limit despite count_tokens"
                       })
              ; latency_ms = Some 1
              }
            else { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected streaming dispatch")
      }
  in
  let agent =
    build_admission_agent
      ~media_store
      ~net
      ~provider_config
      ~transport
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-request-fits"
           [ (fun _ -> Ok (Some "second-request-narrowed")) ])
      ()
  in
  let result = Agent_core.Agent.run ~sw agent "exact-fit overflow recovers" in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check int "both initial and narrowed requests were counted" 2 !counted;
  check int "both initial and narrowed requests were sent" 2 !sent;
  check int "narrower was consulted once after HTTP overflow" 1 (List.length !asked)
;;

let body_only_provider_config ~stream =
  let caps =
    { Capabilities.default_capabilities with
      supports_native_streaming = stream
    }
  in
  Provider_config.make
    ~kind:Provider_config.OpenAI_compat
    ~model_id:"body-only-narrower-fixture"
    ~base_url:"https://api.example.test"
    ~api_key:"test-key"
    ~request_path:"/v1/chat/completions"
    ~max_tokens:64
    ~max_context:512
    ~model_capabilities_override:caps
    ()
;;

(* P0-1a: Body_only providers (OpenAI-compat/OpenRouter/Gemini/GLM/Ollama)
   map pre-generation HTTP ContextOverflow and 413 Request_body_refused_by_provider
   to Does_not_fit and invoke prep.narrower on both sync and stream routes. *)
let test_body_only_http_size_refusal_triggers_narrower ~stream http_error () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let provider_config = body_only_provider_config ~stream in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ ->
            incr sent;
            if !sent = 1
            then { Llm_transport.response = Error http_error; latency_ms = Some 1 }
            else { Llm_transport.response = Ok response; latency_ms = Some 1 })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ ->
            incr sent;
            if !sent = 1 then Error http_error else Ok response)
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-body-too-large"
           [ (fun _ -> Ok (Some "second-body-fits")) ])
      ()
  in
  let result =
    if stream
    then Agent_core.Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "narrow body-only"
    else Agent_core.Agent.run ~sw agent "narrow body-only"
  in
  (match result with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check int "initial refused request plus narrowed request" 2 !sent;
  check int "narrower invoked once" 1 (List.length !asked)
;;

(* P0-1a: a streaming ContextOverflow AFTER emitting a stream event must NOT
   invoke narrower (post-generation / post-effect boundary). *)
let test_stream_overflow_after_event_asks_no_narrower () =
  let start = MessageStart { id = "started"; model = "mock"; usage = None } in
  let delta = ContentBlockDelta { index = 0; delta = TextDelta "partial generated output" } in
  let delivered = ref [] in
  let on_event event =
    delivered := event :: !delivered;
    if event = start then failwith "listener failed on the buffered header"
  in
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let provider_config = body_only_provider_config ~stream:true in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ -> fail "unexpected sync dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event _ ->
            incr sent;
            on_event start;
            on_event delta;
            Error
              (Http_error.ProviderFailure
                 { kind = Http_error.Context_overflow { limit = Some 512 }
                 ; message = "overflow after stream began"
                 }))
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-stream-body"
           [ (fun _ -> Ok (Some "second-stream-body")) ])
      ()
  in
  (match Agent_core.Agent.run_stream ~sw ~on_event agent "partial stream" with
   | Error (Agent_core.Error.Api (Retry.ContextOverflow _)) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "post-event overflow unexpectedly succeeded");
  check int "stream was attempted once" 1 !sent;
  check bool "header and first generated delta both reached the listener" true
    (List.filter (fun e -> e = start || e = delta) (List.rev !delivered) = [start; delta]);
  check int "no narrower asked after stream event emitted" 0 (List.length !asked)
;;

(* P0-9 + #244: Complete_stream emits Types.Connected before body bytes (and may
   emit Ping / MessageStart / MessageDelta / MessageStop / SSEError on an
   HTTP-200 pre-generation overflow). Those pre-generation frames must NOT flip
   event_emitted, and Attempt #1's terminal/error frames must be buffered and
   discarded when Attempt #2 succeeds so downstream stream bridges stay clean. *)
let test_stream_overflow_after_connected_invokes_narrower () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let delivered = ref [] in
  let provider_config = body_only_provider_config ~stream:true in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ -> fail "unexpected sync dispatch")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event _ ->
            incr sent;
            on_event Types.Connected;
            if !sent = 1
            then (
              on_event Types.Ping;
              on_event
                (Types.MessageStart
                   { id = "empty-overflow"; model = "body-only-narrower-fixture"; usage = None });
              on_event
                (Types.MessageDelta
                   { stop_reason = Some Types.ContextWindowExceeded; usage = None });
              on_event Types.MessageStop;
              on_event
                (Types.SSEError
                   { message = "prompt is too long"
                   ; error_type = Some "invalid_request_error"
                   ; provider_status = None
                   ; report = Types.Provider_stated
                   ; raw = {|{"error":{"message":"prompt is too long"}}|}
                   });
              Error
                (Http_error.ProviderFailure
                   { kind = Http_error.Context_overflow { limit = Some 512 }
                   ; message = "prompt is too long"
                   }))
            else (
              on_event
                (Types.MessageStart
                   { id = "attempt-2-ok"; model = "body-only-narrower-fixture"; usage = None });
              on_event
                (Types.ContentBlockStart
                   { index = 0; content_type = "text"; tool_id = None; tool_name = None });
              on_event
                (Types.ContentBlockDelta
                   { index = 0; delta = Types.TextDelta "narrowed-answer" });
              on_event (Types.ContentBlockStop { index = 0 });
              on_event (Types.MessageDelta { stop_reason = Some Types.EndTurn; usage = None });
              on_event Types.MessageStop;
              Ok response))
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"first-stream-too-large"
           [ (fun _ -> Ok (Some "second-stream-fits")) ])
      ()
  in
  (match
     Agent_core.Agent.run_stream
       ~sw
       ~on_event:(fun ev -> delivered := ev :: !delivered)
       agent
       "connected pre-gen overflow"
   with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check int "initial refused stream plus narrowed stream dispatched" 2 !sent;
  check int "narrower invoked once despite Types.Connected/Ping/SSEError" 1 (List.length !asked);
  let events = List.rev !delivered in
  check bool "Attempt #1 MessageStart was NOT delivered" false
    (List.exists (function Types.MessageStart { id = "empty-overflow"; _ } -> true | _ -> false) events);
  check bool "Attempt #1 ContextWindowExceeded MessageDelta was NOT delivered" false
    (List.exists (function Types.MessageDelta { stop_reason = Some Types.ContextWindowExceeded; _ } -> true | _ -> false) events);
  check bool "Attempt #1 SSEError was NOT delivered" false
    (List.exists (function Types.SSEError _ -> true | _ -> false) events);
  let attempt2_tags =
    List.filter_map
      (function
        | Types.MessageStart { id; _ } -> Some ("start:" ^ id)
        | Types.ContentBlockStart _ -> Some "block_start"
        | Types.ContentBlockDelta { delta = Types.TextDelta s; _ } -> Some ("delta:" ^ s)
        | Types.ContentBlockStop _ -> Some "block_stop"
        | Types.MessageDelta { stop_reason = Some Types.EndTurn; _ } -> Some "end_turn"
        | Types.MessageStop -> Some "stop"
        | _ -> None)
      events
  in
  check (list string) "Attempt #2 frames delivered cleanly in exact order"
    [ "start:attempt-2-ok"; "block_start"; "delta:narrowed-answer"; "block_stop"; "end_turn"; "stop" ]
    attempt2_tags
;;

(* #244: When narrowing is exhausted (or terminates via identical body), the
   buffered pre-generation refusal frames from the answering attempt ARE
   flushed in exact order to on_event. *)
let test_stream_buffered_refusal_events_flushed_when_narrowing_exhausted () =
  let run_case ~listener ~narrower_steps =
    Eio_main.run
    @@ fun env ->
    Eio.Switch.run
    @@ fun sw ->
    let asked = ref [] in
    let sent = ref 0 in
    let delivered = ref [] in
    let provider_config = body_only_provider_config ~stream:true in
    let media_store = Agent_core.History.Memory_store.create () in
    let transport =
      Llm_provider.Llm_transport.custom
        { Llm_transport.complete_sync = (fun _ -> fail "unexpected sync dispatch")
        ; complete_stream =
            (fun ?on_telemetry:_ ~on_event _ ->
              incr sent;
              on_event Types.Connected;
              on_event
                (Types.MessageStart
                   { id = "refused-1"; model = "body-only-narrower-fixture"; usage = None });
              on_event
                (Types.SSEError
                   { message = "prompt is too long"
                   ; error_type = Some "invalid_request_error"
                   ; provider_status = None
                   ; report = Types.Provider_stated
                   ; raw = {|{"error":{"message":"prompt is too long"}}|}
                   });
              Error
                (Http_error.ProviderFailure
                   { kind = Http_error.Context_overflow { limit = Some 512 }
                   ; message = "prompt is too long"
                   }))
        }
    in
    let agent =
      Agent_core.Agent.create
        ~net:(Eio.Stdenv.net env)
        ~media_store
        ~config:(agent_config_of_provider provider_config)
        ~options:
          { Agent_core.Agent.default_options with
            provider_config = Some provider_config
          ; transport = Some transport
          }
        ~context_fit_admission:Agent_core.Agent.Body_only
        ~model_input_projection:
          (narrowing_projection ~media_store ~asked ~first:"unchanged-body" narrower_steps)
        ()
    in
    (match
       Agent_core.Agent.run_stream
         ~sw
         ~on_event:(fun ev ->
           delivered := ev :: !delivered;
           match ev with MessageStart _ -> listener () | _ -> ())
         agent
         "exhausted refusal flush"
     with
     | Error (Agent_core.Error.Api (Retry.ContextOverflow _)) -> ()
     | Error error -> fail (Agent_core.Error.to_string error)
     | Ok _ -> fail "exhausted refusal unexpectedly succeeded");
    check int "only Attempt #1 was sent" 1 !sent;
    let tags =
      List.filter_map
        (function
          | Types.Connected -> Some "connected"
          | Types.MessageStart { id; _ } -> Some ("start:" ^ id)
          | Types.SSEError { message; _ } -> Some ("sse_error:" ^ message)
          | _ -> None)
        (List.rev !delivered)
    in
    check (list string) "buffered refusal frames flushed in exact order"
      [ "connected"; "start:refused-1"; "sse_error:prompt is too long" ]
      tags
  in
  List.iter (fun listener ->
    run_case ~listener ~narrower_steps:[ (fun _ -> Ok None) ];
    run_case ~listener ~narrower_steps:[ (fun _ -> Ok (Some "unchanged-body")) ])
    [ ignore; (fun () -> failwith "listener failed on the buffered header") ];
  let exception Cancel_header in
  (match run_case ~listener:(fun () -> raise (Eio.Cancel.Cancelled Cancel_header)) ~narrower_steps:[] with
   | exception Eio.Cancel.Cancelled Cancel_header -> ()
   | () -> fail "cancellation did not reach the caller")
;;

(* P0-1a: identical serialized body from narrower terminates immediately without
   resending to the provider (infinite narrowing loop guard). *)
let test_identical_narrower_body_terminates_immediately () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let asked = ref [] in
  let sent = ref 0 in
  let provider_config = body_only_provider_config ~stream:false in
  let media_store = Agent_core.History.Memory_store.create () in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_transport.complete_sync =
          (fun _ ->
            incr sent;
            { Llm_transport.response =
                Error
                  (Http_error.ProviderFailure
                     { kind = Http_error.Context_overflow { limit = Some 512 }
                     ; message = "still too large"
                     })
            ; latency_ms = Some 1
            })
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event:_ _ -> fail "unexpected stream dispatch")
      }
  in
  let agent =
    Agent_core.Agent.create
      ~net:(Eio.Stdenv.net env)
      ~media_store
      ~config:(agent_config_of_provider provider_config)
      ~options:
        { Agent_core.Agent.default_options with
          provider_config = Some provider_config
        ; transport = Some transport
        }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"unchanged-body-marker"
           [ (fun _ -> Ok (Some "unchanged-body-marker"))
           ; (fun _ -> fail "narrowing continued after identical body")
           ])
      ()
  in
  (match Agent_core.Agent.run ~sw agent "identical body guard" with
   | Error (Agent_core.Error.Api (Retry.ContextOverflow _)) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "identical-body refusal unexpectedly succeeded");
  check int "identical narrower body was never resent" 1 !sent;
  check int "first narrower was asked once then terminated" 1 (List.length !asked)
;;

module Projection = Agent_core.Agent.Execution_projection

let with_recorded_requests run =
  let exception Finished in
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let net = Eio.Stdenv.net env in
    let runtime =
      match
        Agent_core.Agent.create_execution_runtime
          ~sw
          ~domain_mgr:(Eio.Stdenv.domain_mgr env)
          ~domain_count:1
      with
      | Ok runtime -> runtime
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    let native_path = Filename.temp_file "agent_core-narrowed-request-" ".dir" in
    Sys.remove native_path;
    let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
    Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
    Fun.protect
      ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
      (fun () ->
         let locator = ref None in
         let execution_store =
           Agent_core.Agent.execution_store
             ~runtime
             ~dir
             ~on_scope_ready:(fun exact ->
               locator := Some exact;
               Ok ())
             ()
         in
         let check_request = run ~sw ~net ~execution_store in
         let projection_value = function
           | Ok value -> value
           | Error error -> fail (Projection.error_to_string error)
         in
         let locator =
           match !locator with
           | Some locator -> locator
           | None -> fail "the run has no durable scope locator"
         in
         let projection =
           projection_value (Agent_core.Agent.open_execution_projection ~runtime ~dir locator)
         in
         check_request (projection_value (Projection.provider_requests projection ())));
    Eio.Switch.fail sw Finished
  with
  | Finished -> ()
;;

let with_recorded_request run =
  with_recorded_requests
  @@ fun ~sw ~net ~execution_store ->
  let check_request = run ~sw ~net ~execution_store in
  function
  | [ { Projection.ordinal = 0; provenance = Some provenance; _ } ] -> check_request provenance
  | requests ->
    failf "expected one provider attempt with request evidence, got %d rows" (List.length requests)
;;

let test_buffered_listener_failure_cannot_reopen_retry ~fail_diagnostic () =
  with_recorded_requests
  @@ fun ~sw ~net ~execution_store ->
  let module Agent = Agent_core.Agent in
  let pc = body_only_provider_config ~stream:true in
  let calls = ref 0 and lookups = ref 0 and approvals = ref 0 in
  let lookup =
    Agent_core.Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
      (fun _ ->
         incr lookups;
         Ok { Agent_core.Types.content = "saved"; content_blocks = None; _meta = None })
  in
  let start = MessageStart { id = "partial"; model = pc.model_id; usage = None } in
  let delta = ContentBlockDelta { index = 0; delta = TextDelta "published" } in
  let transport =
    Llm_transport.custom
      { complete_sync = (fun _ -> fail "expected a stream")
      ; complete_stream =
          (fun ?on_telemetry:_ ~on_event _ ->
             incr calls;
             match !calls with
             | 1 -> Ok { response with stop_reason = StopToolUse;
                         content = [ ToolUse { id = "use"; name = "lookup"; input = `Assoc [] } ] }
             | 2 ->
               on_event start;
               on_event delta;
               Error (Http_error.NetworkError { kind = Connection_reset; message = "lost" })
             | _ -> Ok response)
      }
  in
  let agent =
    Agent.create ~net ~tools:[lookup] ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(agent_config_of_provider pc)
      ~options:{ Agent.default_options with provider_config = Some pc; transport = Some transport }
      ~context_fit_admission:Agent.Body_only ()
  in
  let seen = ref [] in
  let lost = ref false in
  let failures = Diag.delivery_failure_count () in
  let diagnostic _ ~ctx:_ _ =
    if fail_diagnostic && !seen = [start] && not !lost then (
      lost := true;
      failwith "diagnostic sink failed")
  in
  let on_event frame =
    if frame = start || frame = delta then seen := frame :: !seen;
    if frame = start then failwith "header observer failed"
  in
  let result =
    Diag.with_sink diagnostic @@ fun () ->
    Agent.Advanced.run_blocks ~sw ~execution_store ~api_strategy:(Agent.Stream { on_event; on_telemetry = None })
      ~on_tool_boundary:(fun _ -> Agent.Advanced.Continue)
      ~allow_model_retry:(fun ~turn:_ -> incr approvals; true)
      agent [ Text "look up a value" ]
  in
  check bool "listener diagnostic fault exercised" fail_diagnostic !lost;
  check int "failed diagnostic deliveries" (if fail_diagnostic then 1 else 0)
    (Diag.delivery_failure_count () - failures);
  check int "one tool round" 1 !lookups;
  check int "no retry approval after generated content" 0 !approvals;
  check int "the second request was not replayed" 2 !calls;
  check bool "the consumer received the first delta once" true (List.rev !seen = [start; delta]);
  (match result with
   | Error (Agent_core.Error.Api (Retry.NetworkError { kind = Connection_reset; _ })) -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "partial response retried");
  fun requests -> check int "two durable provider attempts" 2 (List.length requests)
;;

(* When the third of three requests fits, the turn's journal keeps one
   provider attempt, ordinal 0, and the request that attempt records is the
   third, the one sent. *)
let test_the_one_provider_attempt_records_the_request_sent () =
  with_recorded_request
  @@ fun ~sw ~net ~execution_store ->
  let base_url, completion_body =
    serve_admitted ~sw ~net ~count_of:measured_by_marker ~on_count:ignore ~stream:false
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let agent =
    build_admission_agent
      ~media_store
      ~net
      ~provider_config:(config ~max_context:512 base_url)
      ~model_input_projection:
        (narrowing_projection
           ~media_store
           ~asked:(ref [])
           ~first:"first-request-too-large"
           [ (fun _ -> Ok (Some "second-request-too-large"))
           ; (fun _ -> Ok (Some "third-request-fits"))
           ])
      ()
  in
  (match Agent_core.Agent.run ~sw ~execution_store agent "narrow the request" with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  let body =
    match !completion_body with
    | Some body -> body
    | None -> fail "the request that fits was not sent"
  in
  check bool "the third request is the one sent" true
    (contains ~sub:"third-request-fits" body);
  function
  | Completion_outcome.Serialized request ->
    check string "the attempt records the request it sent"
      (Agent_core_sha256.hex body) (Agent_core_sha256.to_hex request.body_sha256)
  | (Completion_outcome.Not_serialized | External_unobserved
    | Interrupted_unobserved) as provenance ->
    failf "unexpected request evidence %a" Completion_outcome.pp_request_provenance provenance
;;

let test_failed_narrowing_keeps_transport_evidence ~stream ~observed () =
  with_recorded_request
  @@ fun ~sw ~net ~execution_store ->
  let pc = body_only_provider_config ~stream in
  let calls = ref 0 and asked = ref [] and frames = ref [] in
  let sent = ref None in
  let answer request result =
    incr calls;
    let outcome =
      if observed then (
        match Llm_transport.admitted_http_body_of_request request with
        | Some body ->
          Completion_outcome.after_serialization ~request:body.serialized_request result
        | None -> fail "the transport received no admitted body")
      else Completion_outcome.external_unobserved result
    in
    sent := Some outcome.request_provenance;
    outcome
  in
  let refused =
    Error (Http_error.HttpError
             { code = 413; body = Http_error.Received "too large"; retry_after_header = None })
  in
  let refused_frame = MessageStart { id = "refused"; model = pc.model_id; usage = None } in
  let transport =
    { Llm_transport.invoke_sync = (fun request ->
        if stream then fail "expected a stream";
        answer request { Llm_transport.response = refused; latency_ms = None })
    ; invoke_stream = (fun ?on_telemetry:_ ~on_event request ->
        if not stream then fail "expected a synchronous request";
        on_event refused_frame;
        answer request refused)
    }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let failure = Agent_core.Error.Internal "narrower request unavailable" in
  let agent =
    Agent_core.Agent.create ~net ~media_store ~config:(agent_config_of_provider pc)
      ~options:{ Agent_core.Agent.default_options with provider_config = Some pc; transport = Some transport }
      ~context_fit_admission:Agent_core.Agent.Body_only
      ~model_input_projection:
        (narrowing_projection ~media_store ~asked ~first:"initial body"
           [ (fun _ -> Error failure); (fun _ -> fail "called a step after failure") ])
      ()
  in
  let result =
    if stream then Agent_core.Agent.run_stream ~sw ~execution_store
        ~on_event:(fun frame -> frames := frame :: !frames) agent "go"
    else Agent_core.Agent.run ~sw ~execution_store agent "go"
  in
  check bool "step error answers" true (result = Error failure);
  check int "one transport call" 1 !calls;
  check (list int) "one step" [ 0 ] (List.map fst !asked);
  check bool "earlier refusal is superseded by the step error" false (List.mem refused_frame !frames);
  fun recorded ->
    let evidence =
      testable Completion_outcome.pp_request_provenance Completion_outcome.equal_request_provenance
    in
    check (option evidence) "the journal keeps the original request evidence" !sent (Some recorded)
;;

let suites =
  [ ( "narrower requests"
    , [ test_case
            "sync route sends the first narrower request that fits"
            `Quick
            (test_the_first_request_that_fits_is_the_one_sent ~stream:false)
      ; test_case
            "stream route sends the first narrower request that fits"
            `Quick
            (test_the_first_request_that_fits_is_the_one_sent ~stream:true)
      ; test_case "sync serialization ties occurrence positions to its posted body"
            `Quick (test_serialized_message_rows ~stream:false)
      ; test_case "stream serialization ties occurrence positions to its posted body"
            `Quick (test_serialized_message_rows ~stream:true)
      ; test_case
            "a narrower step without a request passes the refusal on"
            `Quick
            test_a_step_without_a_request_passes_the_refusal_on
      ; test_case
            "the last refusal ends the turn when narrower requests run out"
            `Quick
            test_the_last_refusal_ends_the_turn_when_requests_run_out
      ; test_case
            "a failed narrower step ends the turn with its own error"
            `Quick
            test_a_failed_step_ends_the_turn_with_its_own_error
      ; test_case
            "a non-size provider refusal asks no narrower request"
            `Quick
            test_a_provider_refusal_asks_no_narrower_request
      ; test_case
            "exact-fit pre-generation HTTP overflow invokes narrower"
            `Quick
            test_exact_fit_http_overflow_triggers_narrower
      ; test_case
            "body-only sync HTTP ContextOverflow invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:false
               (Http_error.ProviderFailure
                  { kind = Http_error.Context_overflow { limit = None }
                  ; message = "context window exceeded"
                  }))
      ; test_case
            "body-only stream HTTP ContextOverflow invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:true
               (Http_error.ProviderFailure
                  { kind = Http_error.Context_overflow { limit = None }
                  ; message = "context window exceeded"
                  }))
      ; test_case
            "body-only sync HTTP 413 Request_body_refused invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:false
               (Http_error.HttpError
                  { code = 413
                  ; body = Http_error.Received "payload too large"
                  ; retry_after_header = None
                  }))
      ; test_case
            "body-only stream HTTP 413 Request_body_refused invokes narrower"
            `Quick
            (test_body_only_http_size_refusal_triggers_narrower
               ~stream:true
               (Http_error.HttpError
                  { code = 413
                  ; body = Http_error.Received "payload too large"
                  ; retry_after_header = None
                  }))
      ; test_case
            "stream overflow after event emitted asks no narrower"
            `Quick
            test_stream_overflow_after_event_asks_no_narrower
      ; test_case
            "stream overflow after Types.Connected/Ping/SSEError still invokes narrower without leaking Attempt #1 frames"
            `Quick
            test_stream_overflow_after_connected_invokes_narrower
      ; test_case
            "buffered pre-generation refusal frames flush when narrowing is exhausted or identical"
            `Quick
            test_stream_buffered_refusal_events_flushed_when_narrowing_exhausted
      ; test_case
            "a throwing header listener cannot permit a retry after a tool round and first delta"
            `Quick
            (test_buffered_listener_failure_cannot_reopen_retry ~fail_diagnostic:false)
      ; test_case
            "losing the listener diagnostic cannot permit a retry after a tool round"
            `Quick
            (test_buffered_listener_failure_cannot_reopen_retry ~fail_diagnostic:true)
      ; test_case
            "identical narrower body terminates immediately without loop"
            `Quick
            test_identical_narrower_body_terminates_immediately
      ; test_case
            "an unmeasurable narrower request leaves the refusal before it"
            `Quick
            test_an_unmeasurable_narrower_request_leaves_the_refusal_before_it
      ; test_case
            "the one provider attempt records the narrower request sent"
            `Quick
            test_the_one_provider_attempt_records_the_request_sent
      ; test_case
            "failed narrowing preserves sync serialized evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:false ~observed:true)
      ; test_case
            "failed narrowing preserves sync external evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:false ~observed:false)
      ; test_case
            "failed narrowing preserves stream serialized evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:true ~observed:true)
      ; test_case
            "failed narrowing preserves stream external evidence"
            `Quick
            (test_failed_narrowing_keeps_transport_evidence ~stream:true ~observed:false)
      ] )
  ]
