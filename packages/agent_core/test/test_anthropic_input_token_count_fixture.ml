open Alcotest
open Llm_provider
open Types

let msg role content : message =
  { origin = Llm_provider.Types.Conversation;  role; content; name = None; tool_call_id = None; metadata = [] }
;;

let tool =
  `Assoc
    [ "name", `String "inspect"
    ; "description", `String "Inspect one artifact"
    ; ( "input_schema"
      , `Assoc
          [ "type", `String "object"
          ; "properties", `Assoc [ "path", `Assoc [ "type", `String "string" ] ]
          ] )
    ]
;;

let messages =
  [ msg
      User
      [ Text "Inspect this image"
      ; Image { media_type = "image/png"; source = Base64 "AAAA" }
      ]
  ; msg
      Assistant
      [ ToolUse
          { id = "tool-1"
          ; name = "inspect"
          ; input = `Assoc [ "path", `String "artifact.png" ]
          }
      ]
  ; msg
      User
      [ ToolResult
          { tool_use_id = "tool-1"
          ; content = "inspection complete"
          ; outcome = Tool_succeeded
          ; json = None
          ; content_blocks =
              Some
                [ Text "inspection complete"
                ; Image { media_type = "image/png"; source = Base64 "BBBB" }
                ]
          }
      ]
  ]
;;

let config
      ?(kind = Provider_config.Anthropic)
      ?(request_path = "/proxy/messages")
      ?max_context
      ?max_concurrent_requests
      ?model_capabilities_override
      base_url
  =
  Provider_config.make
    ~kind
    ~model_id:"input-count-fixture"
    ~base_url
    ~api_key:"test-key"
    ~headers:[ "Content-Type", "application/json"; "anthropic-version", "2023-06-01" ]
    ~request_path
    ~max_tokens:64
    ?max_context
    ~temperature:0.2
    ~top_p:0.8
    ~top_k:40
    ~system_prompt:"Count the exact projected input."
    ~cache_system_prompt:true
    (* Advisory, not forced. No catalog row names "input-count-fixture", so
       nothing declares it can take a forced choice and build_request refuses
       one before it serializes anything. [Any] reached the wire here only
       because supports_tool_choice_override asserted the capability from the
       config; that channel is gone. Both builders project this through the
       same [tool_choice_to_json], so the shared-field comparison below is
       unchanged, and [disable_parallel_tool_use] still nests in the object. *)
    ~tool_choice:Auto
    ~disable_parallel_tool_use:true
    ~response_format:(Types.JsonSchema (Types.Raw_schema (`Assoc [ "type", `String "object" ])))
    ?max_concurrent_requests
    ?model_capabilities_override
    ()
;;

(* The resolver is the only door onto a deadline, here as on the call path.
   Its rejection carries the operation, the parameter and the value it
   refused, so a fixture budget the resolver will not take says which suite
   and which number. *)
let deadline_of ~clock ~timeout_s =
  match
    Http_client.resolve_explicit_deadline
      ~operation:"test_anthropic_input_token_count"
      ~parameter:"timeout_s"
      ~clock
      ~timeout_s
  with
  | Ok deadline -> deadline
  | Error (Http_error.AcceptRejected { reason }) -> failwith reason
  | Error _ ->
    failwith "test_anthropic_input_token_count: the fixture deadline was refused for another reason"
;;

(* A window with no bound on it: the cases that use it are about what is
   measured and sent, not when the wait ends. *)

let unbounded_window : float Eio.Time.clock_ty Eio.Resource.t Deadline_window.t =
  Deadline_window.open_ (deadline_of ~clock:None ~timeout_s:None)
;;

(* The stage these measurements are ahead of, with no bound on it. *)
let unbounded_completion = Complete.Completion { call_window = unbounded_window }

let serialize_sync prepared =
  match Complete.admit_request_body ~stream:false prepared with
  | Ok serialized -> serialized
  | Error _ -> fail "request serialization admission failed"
;;

let kimi_config ?max_context base_url =
  { (config ~kind:Provider_config.Kimi ?max_context base_url) with response_format = Off }
;;

let response =
  { id = "prepared-response"
  ; model = "input-count-fixture"
  ; unreadable_tool_uses = []
  ; stop_reason = EndTurn
  ; content = [ Text "accepted" ]
  ; usage = None
  ; telemetry = None
  }
;;

(* The agent config that carries the provider config's prompt and sampling
   fields, so the request is built from the values the provider config holds. *)
let agent_config_of_provider (pc : Provider_config.t) : Agent_core.Types.agent_config =
  { (Agent_core.Types.default_config ~model:pc.model_id) with
    system_prompt = pc.system_prompt
  ; max_tokens = pc.max_tokens
  ; temperature = pc.temperature
  ; top_p = pc.top_p
  ; top_k = pc.top_k
  ; min_p = pc.min_p
  ; enable_thinking = pc.enable_thinking
  ; preserve_thinking = pc.preserve_thinking
  ; response_format = pc.response_format
  ; reasoning_effort = pc.reasoning_effort
  ; tool_choice = pc.tool_choice
  ; disable_parallel_tool_use = pc.disable_parallel_tool_use
  ; cache_system_prompt = pc.cache_system_prompt
  }
;;

let build_admission_agent
      ?(media_store = Agent_core.History.Memory_store.create ())
      ?model_input_projection
      ?body_timeout_s
      ?pre_dispatch_serialization_observer
      ~net
      ~provider_config
      ?transport
      ()
  =
  let options =
    { Agent_core.Agent.default_options with
      provider_config = Some provider_config
    ; body_timeout_s
    ; transport
    }
  in
  Agent_core.Agent.create
    ~net
    ~media_store
    ~config:(agent_config_of_provider provider_config)
    ~options
    ~context_fit_admission:Agent_core.Agent.Require_exact_fit
    ?model_input_projection
    ?pre_dispatch_serialization_observer
    ()
;;

let completion_request config : Llm_transport.completion_request =
  { config
  ; messages
  ; tools = [ tool ]
  ; admitted_http_body = None
  ; capture_id = Some "request-count-fixture"
  ; stream_metrics = Standalone_metrics
  ; observe_http_status = None
  ; observe_wire_chunk = None
  ; request_wire_observer = None
  ; stream_idle_timeout_s = None
  ; first_event_timeout_s = None
  ; body_timeout_s = None
  }
;;

(* Nothing listens on loopback port 1, so a request sent there never reaches
   a server. *)
let unreachable_base_url = "http://127.0.0.1:1"

let fresh_port () =
  let socket = Unix.socket Unix.PF_INET Unix.SOCK_STREAM 0 in
  Unix.setsockopt socket Unix.SO_REUSEADDR true;
  Unix.bind socket (Unix.ADDR_INET (Unix.inet_addr_loopback, 0));
  let port =
    match Unix.getsockname socket with
    | Unix.ADDR_INET (_, port) -> port
    | _ -> fail "loopback socket did not expose a TCP port"
  in
  Unix.close socket;
  port
;;

let with_mock_env ?response_delay_s ~status ~response f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let clock = Eio.Stdenv.clock env in
  let port = fresh_port () in
  let captured, resolve_captured = Eio.Promise.create () in
  let handler _conn request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    Eio.Promise.resolve
      resolve_captured
      (Cohttp.Request.uri request |> Uri.path, Cohttp.Request.headers request, body);
    Option.iter (Eio.Time.sleep clock) response_delay_s;
    Cohttp_eio.Server.respond_string ~status ~body:response ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
  let result = f ~sw ~net ~clock ~base_url in
  result, Eio.Promise.await captured
;;

let with_mock ~status ~response f =
  with_mock_env ~status ~response (fun ~sw ~net ~clock:_ ~base_url ->
    f ~sw ~net ~base_url)
;;

let admitted_anthropic_stream_response =
  "event: message_start\n\
   data: \
   {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"input-count-fixture\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0}}}\n\n\
   event: content_block_start\n\
   data: \
   {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n\
   event: content_block_delta\n\
   data: \
   {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"accepted\"}}\n\n\
   event: content_block_stop\n\
   data: {\"type\":\"content_block_stop\",\"index\":0}\n\n\
   event: message_delta\n\
   data: \
   {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":1}}\n\n\
   event: message_stop\n\
   data: {\"type\":\"message_stop\"}\n\n"
;;

let admitted_anthropic_sync_response =
  {|{"id":"msg-1","type":"message","role":"assistant","model":"input-count-fixture","content":[{"type":"text","text":"accepted"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":1}}|}
;;

(* The count endpoint answers [count_of] of the counted body. The completion
   endpoint keeps the last body it received and answers that it accepted. *)
let serve_admitted ~sw ~net ~count_of ~on_count ~stream =
  let port = fresh_port () in
  let completion_body = ref None in
  let handler _conn request body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let path = Cohttp.Request.uri request |> Uri.path in
    if String.ends_with ~suffix:"/count_tokens" path
    then (
      on_count body;
      Cohttp_eio.Server.respond_string ~status:`OK
        ~body:(Printf.sprintf {|{"input_tokens":%d}|} (count_of body)) ())
    else (
      completion_body := Some body;
      let headers =
        if stream
        then Cohttp.Header.of_list [ "content-type", "text/event-stream" ]
        else Cohttp.Header.init ()
      in
      let response =
        if stream
        then admitted_anthropic_stream_response
        else admitted_anthropic_sync_response
      in
      Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:response ())
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:4
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port, completion_body
;;

let with_admitted_http_mock
      ?(input_tokens = 10)
      ?(count_of = fun (_ : string) -> input_tokens)
      ?(on_count = fun _ -> ())
      ~stream
      f
  =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let base_url, completion_body = serve_admitted ~sw ~net ~count_of ~on_count ~stream in
  let result = f ~sw ~net ~base_url in
  result, !completion_body
;;

let check_pre_dispatch_serialization ~label ~body observations =
  match List.rev observations with
  | [ observation ] ->
    check
      bool
      (label ^ " phase")
      true
      (observation.Request_wire_observer.phase
       = Request_wire_observer.Pre_dispatch_serialization);
    check int (label ^ " body bytes") (String.length body) observation.body_bytes;
    check
      string
      (label ^ " body digest")
      (Agent_core_sha256.hex body)
      observation.body_sha256
  | observations -> failf "%s observer called %d times" label (List.length observations)
;;

(* Gemini counts through models/{model}:countTokens with the whole
   generateContent body wrapped as generateContentRequest, so the count is of
   the request the dispatch sends (system instruction and tools included). *)
let gemini_config ?(model_id = "input-count-fixture") base_url =
  Provider_config.make
    ~kind:Provider_config.Gemini
    ~model_id
    ~base_url
    ~api_key:"test-key"
    ~max_context:512
    ~system_prompt:"Count the exact projected input."
    ()
;;
