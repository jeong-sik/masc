(** Agent.run full-pipeline tests with mock HTTP server.
    Exercises: pipeline stages, api dispatch, tool execution,
    streaming, hooks, and context propagation.
    No real LLM — all responses are canned JSON. *)

open Agent_core
open Alcotest

(* ── Mock server: stateful, multi-response ──────────── *)

(* Openai Chat Completions format — Local provider routes through this since PR #308 *)
let openai_text_response ?(id = "chatcmpl-1") text =
  Printf.sprintf
    {|{"id":"%s","object":"chat.completion","model":"mock","choices":[{"index":0,"message":{"role":"assistant","content":"%s"},"finish_reason":"stop"}],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}|}
    id
    text
;;

let escape_json_string s =
  let buf = Buffer.create (String.length s) in
  String.iter
    (fun c ->
       match c with
       | '"' -> Buffer.add_string buf "\\\""
       | '\\' -> Buffer.add_string buf "\\\\"
       | _ -> Buffer.add_char buf c)
    s;
  Buffer.contents buf
;;


let openai_tool_use_response tool_name input_json =
  Printf.sprintf
    {|{"id":"chatcmpl-t","object":"chat.completion","model":"mock","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_1","type":"function","function":{"name":"%s","arguments":"%s"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":15,"completion_tokens":10,"total_tokens":25}}|}
    tool_name
    (escape_json_string input_json)
;;

let openai_two_tool_use_response first_name second_name =
  Printf.sprintf
    {|{"id":"chatcmpl-t","object":"chat.completion","model":"mock","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":"call_1","type":"function","function":{"name":"%s","arguments":"{}"}},{"id":"call_2","type":"function","function":{"name":"%s","arguments":"{}"}}]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":15,"completion_tokens":10,"total_tokens":25}}|}
    first_name
    second_name
;;

(** Multi-response mock: returns responses in order, cycling. *)
let start_multi_mock ?(on_body = fun _ -> ()) ?content_type ~sw ~net ~port (responses : string list) =
  let headers =
    Option.map (fun value -> Cohttp.Header.of_list [ "content-type", value ]) content_type
  in
  let idx = Atomic.make 0 in
  let handler _conn _req body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    on_body body;
    let n = List.length responses in
    let i = Atomic.fetch_and_add idx 1 in
    let resp = List.nth responses (i mod n) in
    Cohttp_eio.Server.respond_string ?headers ~status:`OK ~body:resp ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

let make_agent
      ~net
      ?(tools = [])
      ?hooks
      ?tool_choice
      ?pre_dispatch_serialization_observer
      ?serialization_executor
      ?project_input
      ?(native_streaming = false)
      ?(streaming_capabilities = Provider_mock.native_streaming_capabilities)
      ?first_event_timeout_s
      ?stream_idle_timeout_s
      ?transport
      ?(model_id = "mock-model")
      ?provider_config
      base_url
  =
  let agent_model = "test-model" in
  let config =
    { (Types.default_config ~model:agent_model) with name = "test-agent"; tool_choice }
  in
  (* A capability declaration belongs to the model it names, and the agent
     drops it when the turn runs another model. So an endpoint that answers
     with server-sent events declares streaming for the model the agent
     sends. *)
  let model_id, model_capabilities_override =
    if native_streaming
    then agent_model, Some streaming_capabilities
    else model_id, None
  in
  let provider_config =
    match provider_config with
    | Some of_base_url -> of_base_url ~model_id:agent_model base_url
    | None ->
      Provider_mock.local_provider_config
        ?model_capabilities_override
        ~base_url
        ~model_id
        ~request_path:"/v1/chat/completions"
        ()
  in
  let options =
    { Agent.default_options with
      provider_config = Some provider_config
    ; first_event_timeout_s
    ; stream_idle_timeout_s
    ; transport
    ; hooks =
        (match hooks with
         | Some h -> h
         | None -> Hooks.empty)
    }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  Agent.create ~media_store ?model_input_projection:(Option.map (fun f -> f media_store) project_input)
    ~net
    ~config
    ~tools
    ~options
    ?pre_dispatch_serialization_observer
    ?serialization_executor
    ()
;;

let extract_text (resp : Types.api_response) =
  List.filter_map
    (function
      | Llm_provider.Types.Text s -> Some s
      | _ -> None)
    resp.content
  |> String.concat ""
;;

(* ── Test 1: Simple text response ────────────────────── *)

let test_agent_run_simple () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_multi_mock
        ~sw
        ~net:env#net
        ~port:20001
        [ openai_text_response "hello pipeline" ]
    in
    let agent = make_agent ~net:env#net url in
    match Agent.run ~sw agent "test prompt" with
    | Ok resp ->
      check string "text" "hello pipeline" (extract_text resp);
      Eio.Switch.fail sw Exit
    | Error e -> fail (Error.to_string e)
  with
  | Exit -> ()
;;

(* ── Test 2: Tool use → tool result → final text ─────── *)

let test_agent_run_tool_use () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let responses =
      [ (* Turn 1: model calls a tool *)
        openai_tool_use_response "get_time" {|{"timezone": "UTC"}|}
      ; (* Turn 2: model responds with text after tool result *)
        openai_text_response "The time is 12:00 UTC"
      ]
    in
    let url = start_multi_mock ~sw ~net:env#net ~port:20002 responses in
    (* Define the tool *)
    let time_tool =
      Tool.create
        ~name:"get_time"
        ~description:"Get current time"
        ~parameters:
          [ { name = "timezone"
            ; param_type = Types.String
            ; description = "tz"
            ; required = true
            }
          ]
        (fun _input -> Ok { Types.content = "12:00 UTC"; content_blocks = None; _meta = None })
    in
    let agent = make_agent ~net:env#net ~tools:[ time_tool ] url in
    match Agent.run ~sw agent "what time is it?" with
    | Ok resp ->
      check string "final text" "The time is 12:00 UTC" (extract_text resp);
      Eio.Switch.fail sw Exit
    | Error e -> fail (Error.to_string e)
  with
  | Exit -> ()
;;

let test_agent_run_long_tool_sequence_completes () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let responses =
      List.init 12 (fun i ->
        openai_tool_use_response "loop_tool" (Printf.sprintf {|{"i":%d}|} i))
      @ [ openai_text_response "done" ]
    in
    let url = start_multi_mock ~sw ~net:env#net ~port:20032 responses in
    let loop_tool =
      Tool.create
        ~name:"loop_tool"
        ~description:"Called repeatedly"
        ~parameters:
          [ { Types.name = "i"
            ; description = "iteration"
            ; param_type = Types.Integer
            ; required = false
            }
          ]
        (fun _input -> Ok { Types.content = "looped"; content_blocks = None; _meta = None })
    in
    let agent = make_agent ~net:env#net ~tools:[ loop_tool ] url in
    match Agent.run ~sw agent "complete a long tool sequence" with
    | Ok resp ->
      check string "final text" "done" (extract_text resp);
      check bool "turn count observed" true ((Agent.state agent).turn_count > 10);
      Eio.Switch.fail sw Exit
    | Error e -> fail (Error.to_string e)
  with
  | Exit -> ()
;;

(* ── Test 4: With hooks ──────────────────────────────── *)

let test_agent_run_with_hooks () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_multi_mock ~sw ~net:env#net ~port:20004 [ openai_text_response "hooked" ]
    in
    let before_count = ref 0 in
    let after_count = ref 0 in
    let hooks =
      { Hooks.empty with
        before_turn =
          Some
            (fun _event ->
              incr before_count;
              Hooks.Continue)
      ; after_turn =
          Some
            (fun _event ->
              incr after_count;
              Hooks.Continue)
      }
    in
    let agent = make_agent ~net:env#net ~hooks url in
    match Agent.run ~sw agent "hook test" with
    | Ok resp ->
      check string "text" "hooked" (extract_text resp);
      check bool "before called" true (!before_count > 0);
      check bool "after called" true (!after_count > 0);
      Eio.Switch.fail sw Exit
    | Error e -> fail (Error.to_string e)
  with
  | Exit -> ()
;;

(* ── Test 6: Agent.run_stream ────────────────────────── *)

let openai_sse text =
  Printf.sprintf
    "data: \
     {\"id\":\"chatcmpl-s1\",\"object\":\"chat.completion.chunk\",\"model\":\"mock\",\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"\"},\"finish_reason\":null}]}\n\n\
     data: \
     {\"id\":\"chatcmpl-s1\",\"object\":\"chat.completion.chunk\",\"model\":\"mock\",\"choices\":[{\"index\":0,\"delta\":{\"content\":\"%s\"},\"finish_reason\":null}]}\n\n\
     data: \
     {\"id\":\"chatcmpl-s1\",\"object\":\"chat.completion.chunk\",\"model\":\"mock\",\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n\
     data: [DONE]\n\n"
    text
;;

let start_sse_mock ?(on_body = fun _ -> ()) ~sw ~net ~port sse_body =
  let handler _conn _req body =
    let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    on_body body;
    let headers = Cohttp.Header.of_list [ "content-type", "text/event-stream" ] in
    Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:sse_body ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

let test_agent_run_stream () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url =
      start_sse_mock ~sw ~net:env#net ~port:20006 (openai_sse "stream pipeline")
    in
    let agent =
      make_agent
        ~net:env#net
        ~native_streaming:true
        url
    in
    let events = ref [] in
    match
      Agent.run_stream ~sw ~on_event:(fun e -> events := e :: !events) agent "stream test"
    with
    | Ok resp ->
      check string "text" "stream pipeline" (extract_text resp);
      check bool "events" true (List.length !events > 0);
      Eio.Switch.fail sw Exit
    | Error e -> fail (Error.to_string e)
  with
  | Exit -> ()
;;

(* [net], except that every connection open when [moved] resolves is lost with
   it: its reads and writes end with [error], as when the machine's address
   changes. A connection opened later works. *)
let losing_open_connections (net : Eio_unix.Net.t) ~moved ~error : Eio_unix.Net.t =
  let lost call =
    raise (Eio.Exn.create (Eio.Exn.X (Eio_unix.Unix_error (error, call, ""))))
  in
  let module Open_before = struct
    type tag = [ `Generic | `Unix ]
    type t = tag Eio.Net.stream_socket_ty Eio.Resource.t

    let read_methods = []

    let single_read t buffer =
      Eio.Fiber.first
        (fun () ->
           Eio.Promise.await moved;
           lost "readv")
        (fun () -> Eio.Flow.single_read t buffer)

    let single_write t buffers =
      if Eio.Promise.is_resolved moved then lost "writev" else Eio.Flow.single_write t buffers

    let copy t ~src = Eio.Flow.Pi.simple_copy ~single_write t ~src
    let shutdown t = Eio.Flow.shutdown t
    let close t = Eio.Resource.close t
  end in
  let module Network = struct
    type tag = [ `Generic | `Unix ]
    type t = Eio_unix.Net.t

    let connect t ~sw address =
      let socket = Eio.Net.connect ~sw t address in
      if Eio.Promise.is_resolved moved
      then socket
      else Eio.Resource.T (socket, Eio.Net.Pi.stream_socket (module Open_before))

    let listen t ~reuse_addr ~reuse_port ~backlog ~sw address =
      Eio.Net.listen t ~reuse_addr ~reuse_port ~backlog ~sw address

    let datagram_socket t ~reuse_addr ~reuse_port ~sw address =
      Eio.Net.datagram_socket t ~reuse_addr ~reuse_port ~sw address

    let getaddrinfo t ~service host = Eio.Net.getaddrinfo t ~service host
    let getnameinfo t address = Eio.Net.getnameinfo t address
  end in
  Eio.Resource.T (net, Eio.Net.Pi.network (module Network))
;;

(* A cache with [count] idle connections to [base_url], which only requests in
   flight together leave behind. *)
let cache_with_idle_connections ~sw ~net ~mono_clock ~base_url count =
  let open Llm_provider in
  let cache = Http_connection.create_cache ~sw ~mono_clock () in
  Eio.Fiber.all
    (List.init count (fun _ () ->
       match Http_client.get_sync ~cache ~sw ~net ~url:(base_url ^ "/idle") ~headers:[] () with
       | Ok _ -> ()
       | Error _ -> fail "the request that leaves an idle connection failed"));
  check int "idle connections before the run" count (Http_connection.cache_stats cache).total_idle;
  cache
;;

(* [cut_inside] is what the second response streams before it goes silent. *)
let test_model_round_retry ?cut_inside ?(failover = false)
      ?(decline_alternate = false) ?lost_to ?idle_connections ~allowed () =
  let partial = Option.is_some cut_inside in
  let answer_begun = cut_inside = Some `Text in
  Eio_main.run @@ fun env ->
  try
    Eio.Switch.run @@ fun sw ->
    let runtime =
      match Agent.create_execution_runtime ~sw ~domain_mgr:env#domain_mgr ~domain_count:1 with
      | Ok runtime -> runtime
      | Error error -> fail (Error.to_string error)
    in
    let dir_name = Filename.temp_file "agent-round-retry-" "" in
    Sys.remove dir_name;
    Unix.mkdir dir_name 0o700;
    let dir = Eio.Path.(env#fs / dir_name) in
    Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree dir);
    let execution_store = Agent.execution_store ~runtime ~dir () in
    let bodies = ref [] in
    let paths = ref [] in
    let delivered, set_delivered = Eio.Promise.create () in
    let headers = Cohttp.Header.of_list [ "content-type", "text/event-stream" ] in
    let handler _conn req body =
      if String.equal (Cohttp.Request.resource req) "/idle"
      then Cohttp_eio.Server.respond_string ~status:`OK ~body:"idle" ()
      else
      let body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
      bodies := body :: !bodies;
      paths := Cohttp.Request.resource req :: !paths;
      if List.length !bodies = 2 then Eio.Promise.resolve set_delivered ();
      if partial && List.length !bodies = 2 then
        let member = if answer_begun then "content" else "reasoning_content" in
        let prefix = Eio.Flow.string_source
          (Printf.sprintf
             "data: {\"id\":\"partial\",\"model\":\"mock\",\"choices\":[{\"index\":0,\"delta\":{%S:\"published\"},\"finish_reason\":null}]}\n\n"
             member)
        in
        let module Source = struct
          type t = unit
          let read_methods = []
          let single_read () buf =
            match Eio.Flow.single_read prefix buf with
            | count -> count
            | exception End_of_file -> Eio.Time.sleep env#clock 1.; raise End_of_file
        end in
        let body = Eio.Resource.T ((), Eio.Flow.Pi.source (module Source)) in
        Cohttp_eio.Server.respond ~status:`OK ~headers ~body ()
      else
      let response =
        match List.length !bodies with
        | (1 | 4) as index when index = 1 || failover ->
          Printf.sprintf {|data: {"id":"tool-round","model":"mock","choices":[{"index":0,"delta":{"role":"assistant","tool_calls":[{"index":0,"id":"call_retry_%d","type":"function","function":{"name":"lookup","arguments":"{}"}}]},"finish_reason":null}]}

data: {"id":"tool-round","model":"mock","choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}

data: [DONE]

|} index
        | (2 | 3) as index when index = 2 || failover ->
          Eio.Time.sleep env#clock 1.;
          openai_sse "too late"
        | _ -> openai_sse "recovered"
      in
      Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:response ()
    in
    let socket = Eio.Net.listen env#net ~sw ~backlog:8 ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
    let port = match Eio.Net.listening_addr socket with
      | `Tcp (_, port) -> port
      | `Unix _ -> fail "expected a TCP socket" in
    let server = Cohttp_eio.Server.make ~callback:handler () in
    Eio.Fiber.fork ~sw (fun () -> Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
    let executions = ref 0 in
    let tool = Tool.create ~name:"lookup" ~description:"Read a value" ~parameters:[]
        (fun _ ->
           incr executions;
           Ok { Types.content = "saved-tool-result"; content_blocks = None; _meta = None }) in
    let project_input media_store messages =
      Agent_core.History.to_wire_messages media_store messages
      |> Result.map_error (fun error -> Error.Media error)
      |> Result.map (fun wire ->
        let input = Agent.one_request wire in
        { input with narrower = [fun _ -> fail "transient retry used an overflow projection"] })
    in
    (* A lost connection has to end the round by itself, long before the timer. *)
    let net, first_event_timeout_s =
      match lost_to with
      | Some error -> losing_open_connections env#net ~moved:delivered ~error, 60.
      | None -> env#net, 0.25
    in
    let base_url = Printf.sprintf "http://127.0.0.1:%d" port in
    let cache =
      Option.map
        (cache_with_idle_connections ~sw ~net ~mono_clock:env#mono_clock ~base_url)
        idle_connections
    in
    let transport =
      Option.map
        (fun connection_cache ->
           Llm_provider.Complete.make_http_transport ~clock:env#clock ~connection_cache ~net ())
        cache
    in
    let streaming_capabilities =
      { Provider_mock.native_streaming_capabilities with
        reasoning_streaming_format = Delta_reasoning_field "reasoning_content" } in
    let agent = make_agent ~net ~tools:[tool] ~native_streaming:true ~streaming_capabilities ~project_input
        ~first_event_timeout_s ~stream_idle_timeout_s:0.25 ?transport base_url in
    let selected = ref None in
    let retry_attempts = ref 0 in
    let model_retry_failover : Agent.Advanced.model_retry_failover option =
      if failover then Some {
        active_provider = (fun () -> !selected);
        next_provider = (fun ~current ~messages:_ ~tool_names:_ ->
          Some { current with request_path = "/fallback" });
        select_provider = (fun provider -> selected := Some provider);
      } else None
    in
    let approvals = ref 0 in
    let partial_seen = ref false in
    let on_event = function
      | Types.ContentBlockDelta { delta = TextDelta "published" | ThinkingDelta "published"; _ } ->
        partial_seen := true
      | _ -> ()
    in
    (match Agent.Advanced.run_blocks ~sw ~clock:env#clock ~execution_store
        ~api_strategy:(Agent.Stream { on_event; on_telemetry = None })
        ~on_tool_boundary:(fun _ -> Agent.Advanced.Continue)
        ~allow_model_retry:(fun ~turn:_ ->
          incr approvals;
          allowed && not (decline_alternate && !approvals = 2))
        ?model_retry_failover
        ~on_model_retry_attempt:(fun () -> incr retry_attempts)
        agent [Types.Text "read the value"] with
     | Ok (Agent.Advanced.Completed {response; _})
       when allowed && not decline_alternate && not answer_begun ->
       check bool "only the last response is kept" true
         (response.content = [Llm_provider.Types.Text "recovered"])
     | Error (Error.Provider (Llm_provider.Error.Timeout
         {timeout_phase = Some (Stream_idle _); _})) when answer_begun -> ()
     | Error (Error.Provider (Llm_provider.Error.Timeout
         {timeout_phase = Some First_token; _})) when not allowed || decline_alternate -> ()
     | Ok _ -> fail "unexpected completion"
     | Error error -> fail (Error.to_string error));
    check bool "partial output observed by stream consumer" partial !partial_seen;
    let switched = failover && not decline_alternate in
    check int "alternate attempts opened" (if switched then 1 else 0) !retry_attempts;
    check bool "only a successful alternate stays selected" switched (Option.is_some !selected);
    check int "tool execution count" (if switched then 2 else 1) !executions;
    check int "retry approval count" (if answer_begun then 0 else if failover then 2 else 1) !approvals;
    (match List.rev !bodies with
     | [_; failed; replay; fallback; _] when switched ->
       check string "first replay" failed replay;
       check string "fallback request" failed fallback;
       check (list string) "fallback endpoint" ["/v1/chat/completions"; "/v1/chat/completions";
         "/v1/chat/completions"; "/fallback"; "/fallback"] (List.rev !paths)
     | [_; failed; replay] when allowed && not answer_begun ->
       check string "tool result request replayed byte for byte" failed replay
     | [_; _] when answer_begun || not allowed -> ()
     | requests -> failf "unexpected HTTP request count: %d" (List.length requests));
    (match idle_connections, cache with
     | Some idle, Some cache ->
       (* Each resend opened its own; the requests that failed closed theirs. *)
       let stats = Llm_provider.Http_connection.cache_stats cache in
       let resends = if switched then 2 else 1 in
       check int "connections opened" (idle + resends) stats.create_count_total;
       check int "idle connections after the run" idle stats.total_idle
     | None, _ | _, None -> ());
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let check_pre_dispatch_serialization ~label ~body observations =
  match List.rev observations with
  | [ observation ] ->
    check
      bool
      (label ^ " phase")
      true
      (observation.Llm_provider.Request_wire_observer.phase
       = Llm_provider.Request_wire_observer.Pre_dispatch_serialization);
    check int (label ^ " body bytes") (String.length body) observation.body_bytes;
    check
      string
      (label ^ " body digest")
      (Agent_core_sha256.hex body)
      observation.body_sha256
  | observations -> failf "%s observer called %d times" label (List.length observations)
;;

let test_agent_run_observes_pre_dispatch_serialization () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let observations = ref [] in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20033
        [ openai_text_response "observed sync" ]
    in
    let agent =
      make_agent
        ~net:env#net
        ~pre_dispatch_serialization_observer:(fun observation ->
          observations := observation :: !observations;
          Ok ())
        url
    in
    (match Agent.run ~sw agent "observe sync serialization" with
     | Ok _ -> ()
     | Error error -> fail (Error.to_string error));
    (match List.rev !bodies with
     | [ body ] ->
       check_pre_dispatch_serialization
         ~label:"Agent.run compatibility"
         ~body
         !observations
     | bodies -> failf "sync server received %d bodies" (List.length bodies));
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_agent_run_serializes_through_executor () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let runs = ref 0 in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20035
        [ openai_text_response "serialized through the executor" ]
    in
    let executor =
      { Agent.run =
          (fun f ->
            incr runs;
            f ())
      }
    in
    let agent = make_agent ~net:env#net ~serialization_executor:executor url in
    (match Agent.run ~sw agent "serialize through the executor" with
     | Ok _ -> ()
     | Error error -> fail (Error.to_string error));
    check int "the executor ran once for the one provider request" 1 !runs;
    check int "the server received the body it produced" 1 (List.length !bodies);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_agent_run_stream_observes_pre_dispatch_serialization () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let observations = ref [] in
    let url =
      start_sse_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20034
        (openai_sse "observed stream")
    in
    let agent =
      make_agent
        ~net:env#net
        ~pre_dispatch_serialization_observer:(fun observation ->
          observations := observation :: !observations;
          Ok ())
        ~native_streaming:true
        url
    in
    (match
       Agent.run_stream ~sw ~on_event:(fun _ -> ()) agent "observe stream serialization"
     with
     | Ok _ -> ()
     | Error error -> fail (Error.to_string error));
    (match List.rev !bodies with
     | [ body ] ->
       check_pre_dispatch_serialization
         ~label:"Agent.run_stream compatibility"
         ~body
         !observations
     | bodies -> failf "stream server received %d bodies" (List.length bodies));
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* ── Test 7: Tool handler error ──────────────────────── *)

let test_agent_run_tool_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let responses =
      [ openai_tool_use_response "fail_tool" {|{}|}
      ; openai_text_response "recovered from tool error"
      ]
    in
    let url = start_multi_mock ~sw ~net:env#net ~port:20007 responses in
    let fail_tool =
      Tool.create
        ~name:"fail_tool"
        ~description:"Always fails"
        ~parameters:[]
        (fun _input ->
           Error { Types.message = "tool broke"; recoverable = true; error_class = None })
    in
    let agent = make_agent ~net:env#net ~tools:[ fail_tool ] url in
    match Agent.run ~sw agent "trigger error" with
    | Ok resp ->
      check string "recovered" "recovered from tool error" (extract_text resp);
      Eio.Switch.fail sw Exit
    | Error e -> fail (Error.to_string e)
  with
  | Exit -> ()
;;

(* ── Test 8: PreToolUse hook blocks tool ─────────────── *)

let test_agent_run_pre_tool_hook () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let responses =
      [ openai_tool_use_response "blocked_tool" {|{}|}
      ; openai_text_response "after block"
      ]
    in
    let url = start_multi_mock ~sw ~net:env#net ~port:20008 responses in
    let blocked_tool =
      Tool.create
        ~name:"blocked_tool"
        ~description:"Should be blocked"
        ~parameters:[]
        (fun _input -> Ok { Types.content = "should not run"; content_blocks = None; _meta = None })
    in
    let hooks =
      { Hooks.empty with pre_tool_use = Some (fun _event -> Hooks.Block "blocked") }
    in
    let agent = make_agent ~net:env#net ~tools:[ blocked_tool ] ~hooks url in
    match Agent.run ~sw agent "block tool" with
    | Ok _resp -> Eio.Switch.fail sw Exit
    | Error e ->
      let _ = Error.to_string e in
      Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* ── Test 9: HTTP 500 → core_error ────────────────────── *)

let start_error_mock ~sw ~net ~port status =
  let handler _conn _req body =
    let _ = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    Cohttp_eio.Server.respond_string ~status ~body:"server error" ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

let start_status_mock ~sw ~net ~port (responses : (Cohttp.Code.status_code * string) list)
  =
  let idx = Atomic.make 0 in
  let handler _conn _req body =
    let _ = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let n = List.length responses in
    let i = Atomic.fetch_and_add idx 1 in
    let status, body = List.nth responses (if i < n then i else n - 1) in
    Cohttp_eio.Server.respond_string ~status ~body ()
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  let server = Cohttp_eio.Server.make ~callback:handler () in
  Eio.Fiber.fork ~sw (fun () ->
    Cohttp_eio.Server.run socket server ~on_error:(fun _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port, idx
;;

let test_agent_run_http_error () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_error_mock ~sw ~net:env#net ~port:20009 `Internal_server_error in
    let agent = make_agent ~net:env#net url in
    match Agent.run ~sw agent "should fail" with
    | Ok _ -> fail "expected Error"
    | Error e ->
      let msg = Error.to_string e in
      check bool "error message" true (String.length msg > 0);
      Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_agent_run_context_like_http_400_is_unknown_invalid_request_without_retry () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let context_like_error_body =
      {|{"error":{"message":"This model's maximum context length is 128000 tokens. available context size (128)"}}|}
    in
    let url, calls =
      start_status_mock
        ~sw
        ~net:env#net
        ~port:20020
        [ `Bad_request, context_like_error_body
        ; `OK, openai_text_response "should not retry"
        ]
    in
    let provider_config =
      Provider_mock.local_provider_config
        ~base_url:url
        ~model_id:"mock-model"
        ~request_path:"/v1/chat/completions"
        ()
    in
    let config =
      { (Types.default_config ~model:"test-model") with name = "context-overflow-owner" }
    in
    let options = { Agent.default_options with provider_config = Some provider_config } in
    let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net ~config ~options () in
    let history =
      [ { origin = Llm_provider.Types.Conversation;  Types.role = User
        ; content = [ Text "summarize the large result" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
        ; content =
            [ ToolUse
                { id = "tool_1"; name = "search"; input = `Assoc [ "q", `String "logs" ] }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      ; { origin = Llm_provider.Types.Conversation;  Types.role = Tool
        ; content =
            [ ToolResult
                { tool_use_id = "tool_1"
                ; content = String.make 2000 'x'
                ; outcome = Tool_succeeded
                ; json = None
                ; content_blocks = None
                }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      ]
    in
    Agent.update_state agent (fun state -> { state with messages = history });
    match Agent.run ~sw agent "continue" with
    | Ok _ -> fail "expected InvalidRequest Unknown_invalid_request"
    | Error
        (Error.Api
           (Retry.InvalidRequest { reason = Retry.Unknown_invalid_request; message = _ }))
      ->
      check int "no internal retry" 1 (Atomic.get calls);
      Eio.Switch.fail sw Exit
    | Error e -> fail (Error.to_string e)
  with
  | Exit -> ()
;;

(* ── Runner ──────────────────────────────────────────── *)


(* ── Tool-name admission: the transcript must not replay an unroutable name ──

   masc#29337. A provider returned [Execute-1.1111e1111111] once; the block
   stayed in the transcript, so every later request carried it as a well-formed
   example of calling that tool and the model reproduced it 115 times over
   2h17m. The same byte string survived a lane switch between two unrelated
   providers, which only the transcript can explain.

   The measurement that matters is therefore not the reject message but the
   NEXT REQUEST BODY -- and specifically which role carries the name. What the
   model copies is its own prior turn: an assistant [tool_call] is a worked
   example. A user turn that quotes the name to refuse it is the opposite, and
   withholding the name there is what left the model nothing to correct. Live
   2026-09-02: one conversation carried six nameless refusals, each for a
   single call, because the model could not tell which of its calls was
   dropped -- the block is gone from its own history by then.

   So the assertion is per role: absent from every assistant turn, present in
   the user refusal.
*)

(* Kept local and dependency-free: the assertions below run against raw request
   bodies, and pulling [Str] into this suite for one substring scan would be a
   heavier change than the scan itself. *)
let string_contains ~needle haystack =
  let n = String.length needle
  and h = String.length haystack in
  let rec scan i = i + n <= h && (String.sub haystack i n = needle || scan (i + 1)) in
  n = 0 || scan 0
;;

let unroutable_tool_name = "Execute-1.1111e1111111"

let execute_tool =
  Tool.create ~name:"Execute" ~description:"Run argv" ~parameters:[] (fun _ ->
    Ok { Types.content = "ran"; content_blocks = None; _meta = None })
;;

(* Role matters to the assertions below, so the body is read as messages
   rather than scanned as one string. *)
let request_messages body =
  match Yojson.Safe.from_string body with
  | `Assoc fields ->
    (match List.assoc_opt "messages" fields with
     | Some (`List messages) ->
       List.filter_map
         (function
           | `Assoc message_fields as message ->
             (match List.assoc_opt "role" message_fields with
              | Some (`String role) -> Some (role, Yojson.Safe.to_string message)
              | _ -> None)
           | _ -> None)
         messages
     | _ -> failf "request body carries no messages array")
  | _ -> failf "request body is not a JSON object"
;;

let second_request_body bodies =
  match List.rev bodies with
  | _ :: second :: _ -> second
  | bodies -> failf "expected at least two requests, got %d" (List.length bodies)
;;

let test_unroutable_tool_name_is_refused_not_replayed () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20041
        [ openai_tool_use_response unroutable_tool_name "{}"
        ; openai_text_response "done"
        ]
    in
    let agent = make_agent ~net:env#net ~tools:[ execute_tool ] url in
    (match Agent.run ~sw agent "call a tool" with
     | Ok _ -> ()
     | Error error ->
       (* The turn routed nowhere, but a keeper that cannot route one call is
          not a keeper that should stop taking turns. *)
       failf "run must survive an unroutable call: %s" (Error.to_string error));
    let body = second_request_body !bodies in
    let carried_by role =
      List.exists
        (fun (message_role, text) ->
           String.equal message_role role
           && string_contains ~needle:unroutable_tool_name text)
        (request_messages body)
    in
    check
      bool
      "no assistant turn replays the unroutable name as a call"
      false
      (carried_by "assistant");
    check
      bool
      "model is told the call was dropped"
      true
      (string_contains ~needle:"no tool available on that request" body);
    check bool "the refusal names the call it dropped" true (carried_by "user");
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* A turn that routes something and drops something else. Before this, the
   refusal was skipped entirely whenever any call routed: the model got results
   for what worked and silence for the rest, and its own dropped block is gone
   from the transcript by then, so silence left it nothing to correct.

   The refusal lands after the tool results, not before them -- a User message
   between the assistant's tool_use blocks and their tool_results is the one
   position the pairing cannot take. *)
let test_mixed_turn_refuses_the_call_it_dropped () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20043
        [ openai_two_tool_use_response "Execute" unroutable_tool_name
        ; openai_text_response "done"
        ]
    in
    let agent = make_agent ~net:env#net ~tools:[ execute_tool ] url in
    (match Agent.run ~sw agent "call two tools" with
     | Ok _ -> ()
     | Error error ->
       failf "run must survive a partially unroutable turn: %s" (Error.to_string error));
    let body = second_request_body !bodies in
    let messages = request_messages body in
    let carried_by role =
      List.exists
        (fun (message_role, text) ->
           String.equal message_role role
           && string_contains ~needle:unroutable_tool_name text)
        messages
    in
    check
      bool
      "the routable call still ran"
      true
      (List.exists
         (fun (role, text) ->
            String.equal role "tool" && string_contains ~needle:"ran" text)
         messages);
    check
      bool
      "no assistant turn replays the unroutable name as a call"
      false
      (carried_by "assistant");
    check
      bool
      "the model is told about the dropped call"
      true
      (string_contains ~needle:"no tool available on that request" body);
    check bool "the refusal names it" true (carried_by "user");
    (* Position, not just presence: a refusal that landed before the results
       would separate the tool_use blocks from their tool_results. *)
    let index_of predicate =
      let rec walk index = function
        | [] -> -1
        | entry :: rest -> if predicate entry then index else walk (index + 1) rest
      in
      walk 0 messages
    in
    let last_tool_index =
      let rec walk index found = function
        | [] -> found
        | (role, _) :: rest ->
          walk (index + 1) (if String.equal role "tool" then index else found) rest
      in
      walk 0 (-1) messages
    in
    let refusal_index =
      index_of (fun (role, text) ->
        String.equal role "user" && string_contains ~needle:"no tool available on that request" text)
    in
    check bool "a tool result message exists" true (last_tool_index >= 0);
    check bool "the refusal follows the tool results" true (refusal_index > last_tool_index);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* Argument text the model broke: the comma and the opening quote before the
   last key are missing, the shape of the 11-05 DeepSeek call. *)
let unreadable_arguments = {|{"argv": ["bash", "-lc", "true"]"timeout_sec": 120}|}

let openai_tool_calls_response calls =
  let call (id, name, arguments) =
    Printf.sprintf
      {|{"id":"%s","type":"function","function":{"name":"%s","arguments":"%s"}}|}
      id
      name
      (escape_json_string arguments)
  in
  Printf.sprintf
    {|{"id":"chatcmpl-t","object":"chat.completion","model":"mock","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[%s]},"finish_reason":"tool_calls"}],"usage":{"prompt_tokens":15,"completion_tokens":10,"total_tokens":25}}|}
    (String.concat "," (List.map call calls))
;;

let unreadable_note = "were not run because their arguments were not one JSON object"

(* A call whose arguments are not one JSON object used to end the turn as a
   wire error, taking the response's other calls with it. The turn now goes
   on: the call is cut from history like an unroutable one, and the model is
   told which call it was and where its text broke. *)
let test_unreadable_arguments_call_is_refused_not_replayed () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20051
        [ openai_tool_calls_response [ "call_bad", "Execute", unreadable_arguments ]
        ; openai_text_response "done"
        ]
    in
    let agent = make_agent ~net:env#net ~tools:[ execute_tool ] url in
    (match Agent.run ~sw agent "call a tool" with
     | Ok _ -> ()
     | Error error ->
       failf "run must survive a call with unreadable arguments: %s" (Error.to_string error));
    let body = second_request_body !bodies in
    let messages = request_messages body in
    (* The note may quote the parser's account of where the text broke; the
       assistant turn must not carry the call itself. *)
    check
      bool
      "no assistant turn replays the broken call"
      false
      (List.exists
         (fun (role, text) ->
            String.equal role "assistant" && string_contains ~needle:"timeout_sec" text)
         messages);
    check
      bool
      "the model is told the call was not run"
      true
      (List.exists
         (fun (role, text) ->
            String.equal role "user"
            && string_contains ~needle:unreadable_note text
            && string_contains ~needle:"Execute" text)
         messages);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* The live shape: a readable call next to an unreadable one. The readable call
   runs, and the note follows its tool result. *)
let test_unreadable_call_leaves_its_readable_sibling_running () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20052
        [ openai_tool_calls_response
            [ "call_ok", "Execute", "{}"
            ; "call_bad", "Execute", unreadable_arguments
            ]
        ; openai_text_response "done"
        ]
    in
    let agent = make_agent ~net:env#net ~tools:[ execute_tool ] url in
    (match Agent.run ~sw agent "call two tools" with
     | Ok _ -> ()
     | Error error ->
       failf "run must survive a partly unreadable turn: %s" (Error.to_string error));
    let messages = request_messages (second_request_body !bodies) in
    let index_of predicate =
      let rec walk index = function
        | [] -> -1
        | entry :: rest -> if predicate entry then index else walk (index + 1) rest
      in
      walk 0 messages
    in
    let result_index =
      index_of (fun (role, text) -> String.equal role "tool" && string_contains ~needle:"ran" text)
    in
    let note_index =
      index_of (fun (role, text) ->
        String.equal role "user" && string_contains ~needle:unreadable_note text)
    in
    check bool "the readable call ran" true (result_index >= 0);
    check bool "the note follows the tool result" true (note_index > result_index);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* [NaN] is not a JSON number, but the parser reads it, and neither the next
   request nor the execution journal can write it back. The call has to be
   refused before the tool runs, with a journal open and without one. *)
let test_non_finite_argument_is_refused_before_the_tool_runs ~journal ~port () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port
        [ openai_tool_use_response "measure" {|{"limit":NaN}|}; openai_text_response "done" ]
    in
    let executions = ref 0 in
    let tool =
      Tool.create
        ~name:"measure"
        ~description:"Read a value"
        ~parameters:
          [ { name = "limit"; param_type = Types.Number; description = "limit"; required = true } ]
        (fun _ ->
           incr executions;
           Ok { Types.content = "ran"; content_blocks = None; _meta = None })
    in
    let execution_store =
      if not journal
      then None
      else (
        let runtime =
          match
            Agent.create_execution_runtime ~sw ~domain_mgr:env#domain_mgr ~domain_count:1
          with
          | Ok runtime -> runtime
          | Error error -> fail (Error.to_string error)
        in
        let dir_name = Filename.temp_file "agent-non-finite-" "" in
        Sys.remove dir_name;
        Unix.mkdir dir_name 0o700;
        let dir = Eio.Path.(env#fs / dir_name) in
        Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree dir);
        Some (Agent.execution_store ~runtime ~dir ()))
    in
    let agent = make_agent ~net:env#net ~tools:[ tool ] url in
    let ended detail =
      failf
        "the run ended after %d tool execution(s) and %d request(s): %s"
        !executions
        (List.length !bodies)
        detail
    in
    (match Agent.run ~sw ?execution_store agent "measure it" with
     | Ok _ -> ()
     | Error error -> ended ("error: " ^ Error.to_string error)
     | exception Yojson.Json_error message -> ended ("exception: " ^ message));
    check int "the tool did not run" 0 !executions;
    check
      bool
      "the model is told which call was not run and why"
      true
      (List.exists
         (fun (role, text) ->
            String.equal role "user"
            && List.for_all
                 (fun needle -> string_contains ~needle text)
                 [ unreadable_note; "measure"; "limit"; "NaN" ])
         (request_messages (second_request_body !bodies)));
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* The other wires hand the arguments over as a JSON value inside the answer,
   not as text, so they reach the tool by another way than the case above. *)
type object_arguments_wire =
  { wire : string
  ; streaming : bool
  ; port : int
  ; kind : Llm_provider.Provider_config.provider_kind
  ; capabilities : Llm_provider.Capabilities.capabilities
  ; base_path : string
  ; content_type : string
  ; call : string
  ; answer : string
  }

let object_arguments_wires =
  let open Llm_provider in
  let sse frames = String.concat "" (List.map (Printf.sprintf "data: %s\n\n") frames) in
  let gemini part =
    Printf.sprintf
      {|{"candidates":[{"content":{"role":"model","parts":[%s]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":10,"candidatesTokenCount":5,"totalTokenCount":15}}|}
      part
  in
  let gemini_call =
    gemini {|{"functionCall":{"id":"call_1","name":"measure","args":{"limit":NaN}}}|}
  in
  let gemini_answer = gemini {|{"text":"done"}|} in
  let ollama ~reason message =
    Printf.sprintf
      {|{"model":"mock","message":{"role":"assistant",%s},"done":true,"done_reason":"%s","prompt_eval_count":10,"eval_count":5}|}
      message
      reason
    ^ "\n"
  in
  let ollama_call arguments =
    ollama
      ~reason:"stop"
      (Printf.sprintf
         {|"content":"","tool_calls":[{"id":"call_1","function":{"name":"measure","arguments":%s}}]|}
         arguments)
  in
  let ollama_answer = ollama ~reason:"stop" {|"content":"done"|} in
  let anthropic ~reason block =
    Printf.sprintf
      {|{"id":"msg_1","type":"message","role":"assistant","model":"mock","content":[%s],"stop_reason":"%s","usage":{"input_tokens":10,"output_tokens":5}}|}
      block
      reason
  in
  let openai_chunk ~finish delta =
    Printf.sprintf
      {|{"id":"chatcmpl-s1","object":"chat.completion.chunk","model":"mock","choices":[{"index":0,"delta":%s,"finish_reason":%s}]}|}
      delta
      finish
  in
  let gemini_wire =
    { wire = "Gemini"
    ; streaming = false
    ; port = 20055
    ; kind = Provider_config.Gemini
    ; capabilities = Capabilities.gemini_capabilities
    ; base_path = "/v1/projects/fixture/locations/global/publishers/google"
    ; content_type = "application/json"
    ; call = gemini_call
    ; answer = gemini_answer
    }
  in
  let ollama_wire =
    { wire = "Ollama"
    ; streaming = false
    ; port = 20057
    ; kind = Provider_config.Ollama
    ; capabilities = Capabilities.ollama_capabilities
    ; base_path = ""
    ; content_type = "application/json"
    ; call = ollama_call {|{"limit":NaN}|}
    ; answer = ollama_answer
    }
  in
  [ { wire = "Anthropic"
    ; streaming = false
    ; port = 20059
    ; kind = Provider_config.Anthropic
    ; capabilities = Capabilities.anthropic_capabilities
    ; base_path = ""
    ; content_type = "application/json"
    ; call =
        anthropic
          ~reason:"tool_use"
          {|{"type":"tool_use","id":"call_1","name":"measure","input":{"limit":NaN}}|}
    ; answer = anthropic ~reason:"end_turn" {|{"type":"text","text":"done"}|}
    }
  ; gemini_wire
  ; { gemini_wire with
      streaming = true
    ; port = 20056
    ; content_type = "text/event-stream"
    ; call = sse [ gemini_call ]
    ; answer = sse [ gemini_answer ]
    }
  ; ollama_wire
  ; { ollama_wire with
      streaming = true
    ; port = 20058
    ; content_type = "application/x-ndjson"
    }
  ; { wire = "OpenAI-compatible"
    ; streaming = true
    ; port = 20060
    ; kind = Provider_config.OpenAI_compat
    ; capabilities = Capabilities.openai_compat_chat_capabilities
    ; base_path = ""
    ; content_type = "text/event-stream"
    ; call =
        sse
          [ openai_chunk
              ~finish:"null"
              {|{"role":"assistant","tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"measure","arguments":{"limit":NaN}}}]}|}
          ; openai_chunk ~finish:{|"tool_calls"|} "{}"
          ; "[DONE]"
          ]
    ; answer =
        sse
          [ openai_chunk ~finish:"null" {|{"role":"assistant","content":"done"}|}
          ; openai_chunk ~finish:{|"stop"|} "{}"
          ; "[DONE]"
          ]
    }
  ]
;;

let object_arguments_wire_label { wire; streaming; _ } =
  Printf.sprintf "%s %s" wire (if streaming then "stream" else "body")
;;

(* Answers the first request with [wire.call] and the second with [wire.answer].
   [read] gets how often the tool ran and the body of the second request. *)
let run_object_arguments (wire : object_arguments_wire) read =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~content_type:wire.content_type
        ~sw
        ~net:env#net
        ~port:wire.port
        [ wire.call; wire.answer ]
    in
    let executions = ref 0 in
    let tool =
      Tool.create
        ~name:"measure"
        ~description:"Read a value"
        ~parameters:
          [ { name = "limit"; param_type = Types.Number; description = "limit"; required = true } ]
        (fun _ ->
           incr executions;
           Ok { Types.content = "ran"; content_blocks = None; _meta = None })
    in
    let provider_config ~model_id base_url =
      Llm_provider.Provider_config.make
        ~kind:wire.kind
        ~model_id
        ~base_url:(base_url ^ wire.base_path)
        ~auth_scheme:Llm_provider.Provider_config.Bearer_token
        ~api_key:"fixture-key"
        ~max_tokens:128
        ~model_capabilities_override:{ wire.capabilities with supports_native_streaming = true }
        ()
    in
    let agent = make_agent ~net:env#net ~tools:[ tool ] ~provider_config url in
    let run () =
      if wire.streaming
      then Agent.run_stream ~sw ~on_event:ignore agent "measure it"
      else Agent.run ~sw agent "measure it"
    in
    let ended detail =
      failf
        "the run ended after %d tool execution(s) and %d request(s): %s"
        !executions
        (List.length !bodies)
        detail
    in
    (match run () with
     | Ok response -> check string "the run reached the answer" "done" (extract_text response)
     | Error error -> ended ("error: " ^ Error.to_string error)
     | exception Yojson.Json_error message -> ended ("exception: " ^ message));
    read ~executions:!executions (second_request_body !bodies);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* [finite] swaps the number for one JSON can write. The same bodies then have
   to run the tool, so a refusal below is about the number and not about a body
   the codec could not read. *)
let test_object_arguments ~finite (wire : object_arguments_wire) () =
  let call =
    if finite then Str.global_replace (Str.regexp_string "NaN") "0.5" wire.call else wire.call
  in
  run_object_arguments { wire with call } (fun ~executions second ->
    check int "tool executions" (if finite then 1 else 0) executions;
    List.iter
      (fun needle ->
         check
           bool
           (Printf.sprintf "the second request says %S" needle)
           (not finite)
           (string_contains ~needle second))
      [ unreadable_note; "NaN is not a finite JSON number at $.limit" ])
;;

(* Gemini signs only the first of the calls it makes together and answers 400
   when the first call sent back to it has no signature. So when the first one
   is refused, the one left may not go back bare. *)
let gemini_signature_cases =
  let pair ~name ~limit =
    Printf.sprintf
      {|{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"id":"call_1","name":"%s","args":{"limit":%s}},"thoughtSignature":"signature-1"},{"functionCall":{"id":"call_2","name":"measure","args":{"limit":2}}}]},"finishReason":"STOP"}]}|}
      name
      limit
  in
  let left_alone = [ "call_2", Some "skip_thought_signature_validator" ] in
  [ ( "both calls run"
    , 20061
    , pair ~name:"measure" ~limit:"1"
    , [ "call_1", Some "signature-1"; "call_2", None ] )
  ; "the first call has a number JSON cannot write", 20063, pair ~name:"measure" ~limit:"NaN", left_alone
  ; "the first call names no tool", 20065, pair ~name:"no_such_tool" ~limit:"1", left_alone
  ]
;;

let test_gemini_signature ~port ~call ~expected (wire : object_arguments_wire) () =
  let call = if wire.streaming then Printf.sprintf "data: %s\n\n" call else call in
  run_object_arguments { wire with call; port } (fun ~executions second ->
    let open Yojson.Safe.Util in
    let sent =
      Yojson.Safe.from_string second
      |> member "contents"
      |> to_list
      |> List.concat_map (fun content -> content |> member "parts" |> to_list)
      |> List.filter_map (fun part ->
        match member "functionCall" part with
        | `Null -> None
        | call ->
          Some
            ( call |> member "id" |> to_string
            , part |> member "thoughtSignature" |> to_string_option ))
    in
    check int "tool executions" (List.length expected) executions;
    check
      (list (pair string (option string)))
      "the calls sent back, each with its signature"
      expected
      sent)
;;

(* The call-number recovery landed in #29999 fixed dispatch but not the
   transcript: the fused spelling stayed in history and kept being replayed.
   Recovery is only complete when the next request carries the stem. *)
let test_recovered_tool_name_is_replayed_as_the_registered_name () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let bodies = ref [] in
    let fused = "Execute1139645993.1" in
    let url =
      start_multi_mock
        ~on_body:(fun body -> bodies := body :: !bodies)
        ~sw
        ~net:env#net
        ~port:20042
        [ openai_tool_use_response fused "{}"; openai_text_response "done" ]
    in
    let agent = make_agent ~net:env#net ~tools:[ execute_tool ] url in
    (match Agent.run ~sw agent "call a tool" with
     | Ok _ -> ()
     | Error error -> failf "run failed: %s" (Error.to_string error));
    let body = second_request_body !bodies in
    check
      bool
      "next request does not replay the fused spelling"
      false
      (string_contains ~needle:fused body);
    check
      bool
      "next request carries the registered name"
      true
      (string_contains ~needle:{|"name":"Execute"|} body);
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let () =
  run
    "agent_pipeline"
    [ ( "basic"
      , [ test_case "simple text" `Quick test_agent_run_simple
        ; test_case
            "long tool sequence completes"
            `Quick
            test_agent_run_long_tool_sequence_completes
        ; test_case "http error" `Quick test_agent_run_http_error
        ; test_case
            "context-like HTTP 400 is unknown invalid request without retry"
            `Quick
            test_agent_run_context_like_http_400_is_unknown_invalid_request_without_retry
        ] )
    ; ( "tools"
      , [ test_case "tool use cycle" `Quick test_agent_run_tool_use
          (* Forced-tool completion-contract tests removed in Agent Core contract
             Option A (forced-tool enforcement moved out of agent core). *)
        ; test_case "tool error" `Quick test_agent_run_tool_error
        ; test_case "pre_tool hook" `Quick test_agent_run_pre_tool_hook
        ] )
    ; ( "tool name admission"
      , [ test_case
            "unroutable name is refused, not replayed"
            `Quick
            test_unroutable_tool_name_is_refused_not_replayed
        ; test_case
            "a mixed turn refuses the call it dropped"
            `Quick
            test_mixed_turn_refuses_the_call_it_dropped
        ; test_case
            "recovered name is replayed as the registered name"
            `Quick
            test_recovered_tool_name_is_replayed_as_the_registered_name
        ; test_case
            "unreadable arguments are refused, not replayed"
            `Quick
            test_unreadable_arguments_call_is_refused_not_replayed
        ; test_case
            "an unreadable call leaves its readable sibling running"
            `Quick
            test_unreadable_call_leaves_its_readable_sibling_running
        ; test_case
            "a non-finite argument is refused before the tool runs"
            `Quick
            (test_non_finite_argument_is_refused_before_the_tool_runs
               ~journal:false
               ~port:20053)
        ; test_case
            "a non-finite argument is refused with a journal open"
            `Quick
            (test_non_finite_argument_is_refused_before_the_tool_runs
               ~journal:true
               ~port:20054)
        ] )
    ; ( "object arguments"
      , List.concat_map
          (fun wire ->
             let label = object_arguments_wire_label wire in
             [ test_case (label ^ ": a finite number runs the tool") `Quick
                 (test_object_arguments ~finite:true wire)
             ; test_case (label ^ ": a non-finite number is refused") `Quick
                 (test_object_arguments ~finite:false wire)
             ])
          object_arguments_wires )
    ; ( "Gemini call signatures"
      , List.concat_map
          (fun (wire : object_arguments_wire) ->
             List.map
               (fun (label, port, call, expected) ->
                  let port = if wire.streaming then port + 1 else port in
                  test_case
                    (object_arguments_wire_label wire ^ ": " ^ label)
                    `Quick
                    (test_gemini_signature ~port ~call ~expected wire))
               gemini_signature_cases)
          (List.filter
             (fun (wire : object_arguments_wire) ->
                wire.kind = Llm_provider.Provider_config.Gemini)
             object_arguments_wires) )
    ; ( "streaming"
      , [ test_case "run_stream" `Quick test_agent_run_stream
        ; test_case "model round retry reuses tool results" `Quick
            (test_model_round_retry ~allowed:true)
        ; test_case "model round retry follows a lost connection" `Quick (fun () ->
            List.iter
              (fun lost_to -> test_model_round_retry ~lost_to ~allowed:true ())
              [ Unix.ETIMEDOUT; Unix.EHOSTUNREACH; Unix.EADDRNOTAVAIL ])
        ; test_case "model round retry passes over a connection idle in the cache" `Quick
            (test_model_round_retry ~lost_to:Unix.EADDRNOTAVAIL ~idle_connections:2 ~allowed:true)
        ; test_case "model round retry stops when checkpoint is refused" `Quick
            (test_model_round_retry ~allowed:false)
        ; test_case "model round retry stops after published text" `Quick
            (test_model_round_retry ~cut_inside:`Text ~allowed:true)
        ; test_case "model round retry follows a response cut while thinking" `Quick
            (test_model_round_retry ~cut_inside:`Thinking ~allowed:true)
        ; test_case "model round retry sends frozen input to next host candidate" `Quick
            (test_model_round_retry ~failover:true ~allowed:true)
        ; test_case "the next host candidate passes over an idle connection too" `Quick
            (test_model_round_retry ~failover:true ~idle_connections:2 ~allowed:true)
        ; test_case "declining an offered alternate opens no attempt" `Quick
            (test_model_round_retry ~failover:true ~allowed:true ~decline_alternate:true)
        ; test_case
            "run_stream pre-dispatch serialization observer"
            `Quick
            test_agent_run_stream_observes_pre_dispatch_serialization
        ] )
    ; "hooks", [ test_case "hooks" `Quick test_agent_run_with_hooks ]
    ; ( "observation"
      , [ test_case
            "run pre-dispatch serialization observer"
            `Quick
            test_agent_run_observes_pre_dispatch_serialization
        ; test_case
            "run serializes the body through the executor"
            `Quick
            test_agent_run_serializes_through_executor
        ] )
    ]
;;
