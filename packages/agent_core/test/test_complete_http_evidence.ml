open Alcotest
open Llm_provider
open Test_complete_http_fixture

let transport_request config observer : Llm_transport.completion_request =
  { config; messages; tools=[]; admitted_http_body=None; capture_id=None
  ; stream_metrics = Standalone_metrics
  ; observe_http_status=None
  ; observe_wire_chunk=None; request_wire_observer=observer
  ; stream_idle_timeout_s=None; first_event_timeout_s=None; body_timeout_s=None }
;;

let test_native_completion_outcome ?(public = false) ~via_transport () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    List.iter (fun stream ->
      List.iter (fun succeeds ->
        List.iter (fun observer ->
          let captured = ref None in
          let url =
            if stream && succeeds then
              start_sse_server ~sw ~net:env#net ~capture_body:captured
                (anthropic_sse_response "ok")
            else start_mock_server ~sw ~net:env#net ~capture_body:captured
                ~status:(if succeeds then `OK else `Bad_request)
                (anthropic_response "ok")
          in
          let capabilities =
            { Capabilities.default_capabilities with max_output_tokens = Some 100 } in
          let config = Provider_config.make ~kind:Anthropic ~model_id:"outcome-fixture"
              ~request_path:"/v1/messages" ~base_url:url ~max_tokens:200
              ~model_capabilities_override:capabilities () in
          let response, provenance =
            if public then
              let transport = if via_transport then
                Some (Complete.make_http_transport ~sw ~net:env#net ()) else None in
              let outcome = if stream then
                Complete.complete_stream ~sw ~net:env#net ?transport
                  ?request_wire_observer:observer ~config ~messages
                  ~on_event:(fun _ -> ()) ()
              else
                Complete.complete ~sw ~net:env#net ?transport
                  ?request_wire_observer:observer ~config ~messages () in
              outcome.result, outcome.request_provenance
            else if via_transport then
              let transport = Complete.make_http_transport ~sw ~net:env#net () in
              let request = transport_request config observer in
              if stream then
                let outcome = transport.invoke_stream ~on_event:(fun _ -> ()) request in
                outcome.result, outcome.request_provenance
              else
                let outcome = transport.invoke_sync request in
                outcome.result.response, outcome.request_provenance
            else if stream then
              let outcome = Complete_stream.complete_stream_http ~sw ~net:env#net
                  ?request_wire_observer:observer ~config ~messages ~tools:[]
                  ~on_event:(fun _ -> ()) () in
              outcome.result, outcome.request_provenance
            else
              let outcome = Complete_sync.complete_http ~sw ~net:env#net
                  ?request_wire_observer:observer ~config ~messages ~tools:[] () in
              let response, _latency = outcome.result in
              response, outcome.request_provenance
          in
          (match succeeds, response with
           | true, Ok _ | false, Error (Http_error.HttpError {code=400;_}) -> ()
           | _ -> fail "native outcome changed the provider result");
          let body = match !captured with Some body -> body
            | None -> fail "peer did not receive the generation body" in
          match provenance with
          | Completion_outcome.Cache_reused _
          | Completion_outcome.Not_serialized
          | Completion_outcome.External_unobserved
          | Completion_outcome.Interrupted_unobserved -> fail "serialized evidence was lost"
          | Completion_outcome.Serialized actual ->
            check int "actual peer body length" (String.length body) actual.body_bytes;
            check string "actual peer body digest"
              (Agent_core_sha256.hex body) actual.body_sha256;
            check (option int) "caller intent retained" (Some 200)
              (Types.output_token_receipt_requested actual.output_token_receipt);
            check (option int) "actual wire decision retained"
              (Some Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "max_tokens" |> to_int))
              (Types.output_token_receipt_effective actual.output_token_receipt))
          [ None
          ; Some (fun _ -> Error {Request_wire_observer.reason="observer rejected"})
          ; Some (fun _ -> raise (Invalid_argument "observer failed")) ])
        [true; false])
      [false; true];
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

(* The request body is hashed once, when its serialization is sealed. The
   pre-dispatch observation and the outcome provenance both report that one
   digest: the same string, not two equal ones computed from the body twice
   (#51560). *)
let test_request_digest_is_computed_once_for_observation_and_provenance () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    List.iter (fun stream ->
      List.iter (fun admitted ->
        let captured = ref None in
        let url =
          if stream then
            start_sse_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_sse_response "ok")
          else start_mock_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_response "ok") in
        let config = make_config url in
        let observed = ref None in
        let request_wire_observer observation = observed := Some observation; Ok () in
        let provenance =
          if admitted then
            let serialized =
              match Complete.admit_request_body ~stream
                      (Complete.prepare_request ~config ~messages ()) with
              | Ok serialized -> serialized
              | Error _ -> fail "fixture serialization failed" in
            if stream then
              (Complete.complete_stream_serialized ~sw ~net:env#net
                 ~request_wire_observer serialized ~on_event:(fun _ -> ()) ())
                .request_provenance
            else
              (Complete.complete_serialized ~sw ~net:env#net
                 ~request_wire_observer serialized ()).request_provenance
          else if stream then
            (Complete_stream.complete_stream_http ~sw ~net:env#net
               ~request_wire_observer ~config ~messages ~tools:[]
               ~on_event:(fun _ -> ()) ()).request_provenance
          else
            (Complete_sync.complete_http ~sw ~net:env#net
               ~request_wire_observer ~config ~messages ~tools:[] ()).request_provenance
        in
        let sent = match !captured with Some body -> body
          | None -> fail "peer did not receive the generation body" in
        let observed = match !observed with Some observation -> observation
          | None -> fail "the serialization was not observed" in
        match provenance with
        | Completion_outcome.Cache_reused _
        | Completion_outcome.Not_serialized
        | Completion_outcome.External_unobserved
        | Completion_outcome.Interrupted_unobserved -> fail "serialized evidence was lost"
        | Completion_outcome.Serialized sealed ->
          let label = Printf.sprintf "stream=%b admitted=%b" stream admitted in
          check string (label ^ ": the digest is of the bytes the peer received")
            (Agent_core_sha256.hex sent) sealed.body_sha256;
          check int (label ^ ": the observation counts the bytes the peer received")
            (String.length sent) observed.body_bytes;
          check bool (label ^ ": observation and provenance hold one digest value") true
            (observed.body_sha256 == sealed.body_sha256))
        [false; true])
      [false; true];
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_custom_transport_outcome () =
  let response = Ok (mock_transport_response "custom") in
  let transport = make_transport response in
  let request = transport_request (make_config "http://not-observed.invalid") None in
  let sync = transport.invoke_sync request in
  let stream = transport.invoke_stream ~on_event:(fun _ -> ()) request in
  let check_unobserved = function
    | Completion_outcome.External_unobserved -> ()
    | Completion_outcome.Cache_reused _
    | Completion_outcome.Not_serialized | Completion_outcome.Serialized _
    | Completion_outcome.Interrupted_unobserved ->
      fail "custom callback invented a native serialization fact"
  in
  check_unobserved sync.request_provenance;
  check_unobserved stream.request_provenance;
  check bool "custom sync result unchanged" true (sync.result.response = response);
  check bool "custom stream result unchanged" true (stream.result = response)
;;

let test_native_completion_before_serialization () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = Provider_config.make ~kind:Anthropic
      ~model_id:"receipt-required-missing" ~base_url:"http://127.0.0.1:1" () in
  let check_provenance = function
    | Completion_outcome.Not_serialized -> ()
    | Completion_outcome.Cache_reused _
    | Completion_outcome.Serialized _
    | Completion_outcome.External_unobserved
    | Completion_outcome.Interrupted_unobserved -> fail "failed serializer invented a receipt"
  in
  let sync = Complete_sync.complete_http ~sw ~net:env#net
      ~config ~messages ~tools:[] () in
  check_provenance sync.request_provenance;
  (match fst sync.result with
   | Error (Http_error.AcceptRejected _) -> ()
   | Error _ | Ok _ -> fail "missing required limit must fail before dispatch");
  let stream = Complete_stream.complete_stream_http ~sw ~net:env#net
      ~config ~messages ~tools:[] ~on_event:(fun _ -> ()) () in
  check_provenance stream.request_provenance;
  match stream.result with
  | Error (Http_error.AcceptRejected _) -> ()
  | Error _ | Ok _ -> fail "missing required stream limit must fail before dispatch"
;;

let test_public_unobserved_and_preflight () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = make_config "http://not-observed.invalid" in
  let transport = make_transport (Ok (mock_transport_response "custom")) in
  List.iter (fun stream ->
    let outcome = if stream then
      Complete.complete_stream ~sw ~net:env#net ~config ~messages ~transport
        ~on_event:(fun _ -> ()) ()
    else Complete.complete ~sw ~net:env#net ~config ~messages ~transport () in
    (match outcome.request_provenance with
     | Completion_outcome.External_unobserved -> ()
     | Completion_outcome.Not_serialized | Completion_outcome.Serialized _
     | Completion_outcome.Cache_reused _ | Completion_outcome.Interrupted_unobserved ->
       fail "public custom path invented a native receipt");
    match outcome.result with Ok _ -> () | Error _ -> fail "custom success lost")
    [false; true];
  let missing = Provider_config.make ~kind:Anthropic
    ~model_id:"receipt-required-missing" ~base_url:"http://127.0.0.1:1" () in
  List.iter (fun stream ->
    let outcome = if stream then
      Complete.complete_stream ~sw ~net:env#net ~config:missing ~messages
        ~on_event:(fun _ -> ()) ()
    else Complete.complete ~sw ~net:env#net ~config:missing ~messages () in
    (match outcome.request_provenance with
     | Completion_outcome.Not_serialized -> ()
     | Completion_outcome.Serialized _ | Completion_outcome.Cache_reused _
     | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
       fail "public rejection invented a receipt");
    match outcome.result with
    | Error (Http_error.AcceptRejected _) -> ()
    | Error _ | Ok _ -> fail "missing required output must reject") [false; true]
;;

let test_prepared_rejection_retains_serialization () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = make_config "http://127.0.0.1:1" in
  let prepared = Complete.prepare_request ~config ~messages () in
  List.iter (fun stream ->
    let serialized = match Complete.admit_request_body ~stream prepared with
      | Ok request -> request
      | Error _ -> fail "fixture must admit a serialized body" in
    let outcome = if stream then
      Complete.complete_stream_serialized ~sw ~net:env#net serialized
        ~admission_timeout_s:(-1.) ~on_event:(fun _ -> ()) ()
    else
      Complete.complete_serialized ~sw ~net:env#net serialized
        ~call_timeout_s:(-1.) () in
    (match outcome.result with
     | Error (Http_error.AcceptRejected _) -> ()
     | Error _ | Ok _ -> fail "invalid declared deadline must reject before dispatch");
    match outcome.request_provenance with
    | Completion_outcome.Serialized request ->
      check bool "prepared serialization survives a pre-dispatch rejection" true
        (request.body_bytes > 0)
    | Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
    | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
      fail "pre-dispatch rejection discarded an existing serialized artifact")
    [false; true]
;;

let test_prepared_wrong_mode_retains_serialization () =
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let config = make_config "http://127.0.0.1:1" in
  let prepared = Complete.prepare_request ~config ~messages () in
  List.iter (fun stream ->
    let serialized = match Complete.admit_request_body ~stream prepared with
      | Ok request -> request | Error _ -> fail "fixture serialization failed" in
    let outcome = if stream then
      Complete.complete_serialized ~sw ~net:env#net serialized ()
    else Complete.complete_stream_serialized ~sw ~net:env#net serialized
      ~on_event:(fun _ -> ()) () in
    (match outcome.result with
     | Error (Http_error.AcceptRejected _) -> ()
     | Error _ | Ok _ -> fail "wrong streaming shape must reject before dispatch");
    match outcome.request_provenance with
    | Completion_outcome.Serialized _ -> ()
    | Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
    | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
      fail "wrong mode rejection discarded the supplied serialization") [false; true]
;;

(* A consumer wraps the built-in HTTP transport to observe or rewrite the
   request before forwarding it. The wrapper that forwards the request as it
   came gets the admitted bytes on the wire and an observation of those
   bytes under its capture_id. The wrapper that changes only the capture_id
   still sends the admitted bytes, and the observation carries the wrapper's
   capture_id with the same digest. The wrapper that replaces the messages
   gets a body built from its own messages. *)
type admitted_body_wrapper =
  | Forwards_request
  | Rebinds_capture_id
  | Replaces_messages

let test_http_transport_sends_the_admitted_body () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    List.iter (fun stream ->
      List.iter (fun wrapper ->
        let captured = ref None in
        let url =
          if stream then
            start_sse_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_sse_response "ok")
          else start_mock_server ~sw ~net:env#net ~capture_body:captured
              (anthropic_response "ok") in
        let config = make_config url in
        let http = Complete.make_http_transport ~sw ~net:env#net () in
        let handed = ref None in
        let replacement = "replaced by the wrapper" in
        let admitted_capture_id = "capture-at-admission" in
        let wrapper_capture_id = "capture-set-by-the-wrapper" in
        let forwarded (request : Llm_transport.completion_request) =
          handed := request.admitted_http_body;
          match wrapper with
          | Forwards_request -> request
          | Rebinds_capture_id -> { request with capture_id = Some wrapper_capture_id }
          | Replaces_messages ->
            { request with messages = [ Types.user_msg replacement ] } in
        let transport =
          { Llm_transport.invoke_sync = (fun request -> http.invoke_sync (forwarded request))
          ; invoke_stream = (fun ?on_telemetry ~on_event request ->
              http.invoke_stream ?on_telemetry ~on_event (forwarded request)) } in
        let observed = ref None in
        let request_wire_observer observation = observed := Some observation; Ok () in
        let serialized =
          match Complete.admit_request_body ~stream
                  (Complete.prepare_request ~config ~messages
                     ~capture_id:admitted_capture_id ()) with
          | Ok serialized -> serialized
          | Error _ -> fail "fixture serialization failed" in
        let outcome =
          if stream then
            Complete.complete_stream_serialized ~sw ~net:env#net ~transport
              ~request_wire_observer serialized ~on_event:(fun _ -> ()) ()
          else
            Complete.complete_serialized ~sw ~net:env#net ~transport
              ~request_wire_observer serialized () in
        (match outcome.result with
         | Ok _ -> ()
         | Error _ -> fail "the wrapped HTTP transport did not complete");
        let admitted = match !handed with Some body -> body
          | None -> fail "the transport was handed no admitted body" in
        let sent = match !captured with Some body -> body
          | None -> fail "peer did not receive the generation body" in
        let observed = match !observed with Some observation -> observation
          | None -> fail "the serialization was not observed" in
        let admitted_request = admitted.serialized_request in
        let check_admitted_bytes_observed_under capture_id =
          check string "peer received the admitted bytes" admitted_request.body sent;
          check string "the observation carries the admitted digest"
            admitted_request.body_sha256 observed.Request_wire_observer.body_sha256;
          check int "the observation carries the admitted byte count"
            (String.length admitted_request.body) observed.body_bytes;
          check (option string) "the observation carries the sending request's capture_id"
            (Some capture_id) observed.capture_id in
        match wrapper with
        | Forwards_request -> check_admitted_bytes_observed_under admitted_capture_id
        | Rebinds_capture_id -> check_admitted_bytes_observed_under wrapper_capture_id
        | Replaces_messages ->
          check bool "the wrapper's messages are on the wire" true
            (Agent_core_strings.contains_substring ~needle:replacement ~haystack:sent);
          check bool "the earlier bytes are not sent for a replaced request" false
            (String.equal admitted_request.body sent);
          check bool "a replaced request is observed as its own serialization" false
            (String.equal admitted_request.body_sha256 observed.body_sha256))
        [ Forwards_request; Rebinds_capture_id; Replaces_messages ])
      [false; true];
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_prepared_work_timeout_retains_serialization () =
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    let clock = Eio_mock.Clock.make () in
    let captured = ref None in
    let url = start_mock_server ~sw ~net:env#net ~capture_body:captured
      ~on_request:(fun () ->
        Eio_mock.Clock.set_time clock 1.;
        Eio.Fiber.await_cancel ()) (anthropic_response "must time out") in
    let config = make_config url in
    let prepared = Complete.prepare_request ~config ~messages () in
    let serialized = match Complete.admit_request_body ~stream:false prepared with
      | Ok request -> request | Error _ -> fail "fixture serialization failed" in
    let outcome = Complete.complete_serialized ~sw ~net:env#net ~clock
      ~call_timeout_s:1. serialized () in
    (match outcome.result with
     | Error (Http_error.TimeoutError {phase=Http_error.Non_streaming_body;_}) -> ()
     | Error _ | Ok _ -> fail "peer-triggered clock must expire the provider round trip");
    (match outcome.request_provenance with
     | Completion_outcome.Serialized request ->
       let body = match !captured with Some body -> body
         | None -> fail "deadline moved before peer received the request" in
       check string "interruption preserves known peer body"
         (Agent_core_sha256.hex body) request.body_sha256
     | Completion_outcome.Not_serialized | Completion_outcome.Cache_reused _
     | Completion_outcome.External_unobserved | Completion_outcome.Interrupted_unobserved ->
       fail "work timeout discarded known prepared serialization");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_native_http_pricing ~stream ~via_transport ~reported () =
  let catalog scale =
    let source = Printf.sprintf {|
[[providers]]
id = "http-price"
kind = "openai_compat"
base_url = "https://pricing.invalid"
request_path = "/v1/chat/completions"
auth = "none"
capabilities_base = "openai_chat"
[[models]]
model_id = "priced-http-model"
provider_name = "http-price"
base = "openai_chat"
input_per_million = %.1f
output_per_million = %.1f
|} scale (2.0 *. scale) in
    match Model_catalog.of_toml_string ~source:"native HTTP pricing fixture" source with
    | Ok catalog -> catalog | Error detail -> fail detail in
  let previous = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish previous)
    (fun () ->
      (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 1.0))) ~providers:(None)));
      let model = if reported then ["model", `String "priced-http-model"] else [] in
      let usage = `Assoc ["prompt_tokens", `Int 1_000_000; "completion_tokens", `Int 1_000_000] in
      let body = if stream then
          let chunk choices extra = Yojson.Safe.to_string (`Assoc
            (["id", `String "priced-http"; "object", `String "chat.completion.chunk";
              "choices", `List choices] @ model @ extra)) in
          "data: " ^ chunk [`Assoc ["index", `Int 0; "delta", `Assoc ["content", `String "ok"];
            "finish_reason", `Null]] [] ^ "\n\ndata: " ^
          chunk [`Assoc ["index", `Int 0; "delta", `Assoc []; "finish_reason", `String "stop"]]
            ["usage", usage] ^ "\n\ndata: [DONE]\n\n"
        else Yojson.Safe.to_string (`Assoc
          (["id", `String "priced-http"; "object", `String "chat.completion";
            "choices", `List [`Assoc ["index", `Int 0; "message", `Assoc
              ["role", `String "assistant"; "content", `String "ok"];
              "finish_reason", `String "stop"]]; "usage", usage] @ model)) in
      Eio_main.run (fun env -> try Eio.Switch.run (fun sw ->
        let on_request () = (Llm_provider.Catalog_snapshot.publish (Agent_core_test_deps.admit_catalogs ~models:(Some ((catalog 10.0))) ~providers:(None))) in
        let base_url = if stream then start_sse_server ~sw ~net:env#net ~on_request body
          else start_mock_server ~sw ~net:env#net ~on_request body in
        let config = Provider_config.make ~kind:OpenAI_compat ~provider_id:"http-price"
            ~model_id:"priced-http-model" ~base_url () in
        let transport = if via_transport then Some (Complete.make_http_transport ~sw ~net:env#net ())
          else None in
        let result = if stream then Complete.complete_stream ~sw ~net:env#net ?transport
            ~config ~messages:[Types.user_msg "answer"] ~on_event:(fun _ -> ()) ()
          else Complete.complete ~sw ~net:env#net ?transport ~config
            ~messages:[Types.user_msg "answer"] () in
        (match result.Completion_outcome.result with
         | Error _ -> fail "native pricing completion failed"
         | Ok response ->
           check (option (float 1e-9)) "native response uses captured rates only for a reported ID"
             (if reported then Some 3.0 else None)
             (Option.bind response.usage (fun usage -> usage.cost_usd));
           check bool "raw model observation survives lower display patches" true
             (Option.bind response.telemetry (fun telemetry -> telemetry.Types.reported_model)
              = Some (if reported then Types.Provider_reported_model "priced-http-model"
                else Types.Provider_model_not_reported)));
        Eio.Switch.fail sw Exit)
      with Exit -> ()))
;;

let suites =
  [ ( "native pricing authority"
    , [ test_case "sync captures original rates" `Quick
            (test_native_http_pricing ~stream:false ~via_transport:false ~reported:true)
      ; test_case "sync omitted model remains unknown" `Quick
            (test_native_http_pricing ~stream:false ~via_transport:false ~reported:false)
      ; test_case "stream captures original rates" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:false ~reported:true)
      ; test_case "stream omitted model remains unknown" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:false ~reported:false)
      ; test_case "factory stream captures original rates" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:true ~reported:true)
      ; test_case "factory stream omitted model remains unknown" `Quick
            (test_native_http_pricing ~stream:true ~via_transport:true ~reported:false)
      ] )
  ; ( "native_request_provenance"
    , [ test_case "success/error retain receipt without observer delivery"
            `Quick (test_native_completion_outcome ~via_transport:false)
      ; test_case "native transport factory preserves the received wire evidence"
            `Quick (test_native_completion_outcome ~via_transport:true)
      ; test_case "observation and provenance share the one digest of the sent body"
            `Quick test_request_digest_is_computed_once_for_observation_and_provenance
      ; test_case "public sync/stream outcomes preserve native success/error evidence"
            `Quick (test_native_completion_outcome ~public:true ~via_transport:false)
      ; test_case "public outcomes preserve factory success/error evidence"
            `Quick (test_native_completion_outcome ~public:true ~via_transport:true)
      ; test_case "custom callbacks explicitly leave native wire unobserved"
            `Quick test_custom_transport_outcome
      ; test_case "public custom and preflight states remain explicit"
            `Quick test_public_unobserved_and_preflight
      ; test_case "prepared evidence survives pre-dispatch rejection"
            `Quick test_prepared_rejection_retains_serialization
      ; test_case "wrong mode rejection preserves prepared evidence"
            `Quick test_prepared_wrong_mode_retains_serialization
      ; test_case "wrapped HTTP transport sends the admitted body"
            `Quick test_http_transport_sends_the_admitted_body
      ; test_case "work timeout preserves prepared evidence"
            `Quick test_prepared_work_timeout_retains_serialization
      ; test_case "failed serialization invents no receipt"
            `Quick test_native_completion_before_serialization
      ] )
  ]
