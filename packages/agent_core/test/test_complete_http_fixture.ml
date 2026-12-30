open Alcotest
open Llm_provider

let check_observed_request_metadata ~body events =
  let entered = List.filter_map (fun (event : Http_request_observer.event) -> match event.phase with
    | Client_entered {tool_inventory;request_components;_} -> Some (tool_inventory,request_components)
    | Dispatch_entered | Response_headers_received _ | Client_finished _ -> None) !events in
  let actual, components = match entered with
    | [(Some tools,Some components)] -> tools,components
    | _ -> fail "one observed native request metadata record required" in
  (match Yojson.Safe.from_string body, components with
   | `Assoc fields, Json_object_members {members;framing_bytes} ->
       check (list string) "peer field occurrence order" (List.map fst fields)
         (List.map (fun (member : Http_request_observer.request_member) -> member.name) members);
       check int "component bytes account for the exact peer body" (String.length body)
         (framing_bytes + List.fold_left (fun bytes (member : Http_request_observer.request_member) ->
            bytes + member.wire_bytes) 0 members);
       List.iter2 (fun (_,value) (member : Http_request_observer.request_member) ->
         let json = Yojson.Safe.to_string value in
         check int "actual peer value bytes" (String.length json) member.value_json_bytes;
         check string "actual peer value digest" (Agent_core_sha256.hex json)
           member.value_json_sha256) fields members
   | _ -> fail "component observation was unavailable for an actual compact JSON request");
  match Yojson.Safe.Util.member "tools" (Yojson.Safe.from_string body),actual with
  | `Null, No_tools_member -> ()
  | (`List entries as tools), Tools_member {wire_entries;json_bytes;json_sha256} ->
    let json = Yojson.Safe.to_string tools in
    check int "actual wire entries, including provider wrappers" (List.length entries) wire_entries;
    check int "actual peer tool encoding bytes" (String.length json) json_bytes;
    check string "actual peer tool encoding digest" (Agent_core_sha256.hex json) json_sha256
  | _ -> fail "observed inventory did not describe the actual received tools"
;;

(* ── Mock server ─────────────────────────────────────── *)

let anthropic_response ?(id = "msg-1") ?(model = "mock") ?(stop_reason = "end_turn") text =
  Printf.sprintf
    {|{"id":"%s","type":"message","role":"assistant","model":"%s","content":[{"type":"text","text":"%s"}],"stop_reason":"%s","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}|}
    id
    model
    text
    stop_reason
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

let start_mock_server
      ~sw
      ~net
      ?(status = `OK)
      ?(delay_sec = 0.0)
      ?clock
      ?capture_body
      ?capture_path
      ?capture_headers
      ?on_request
      ?response_headers
      response_body
  =
  let port = fresh_port () in
  let handler _conn req body =
    let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    (match capture_body with
     | Some seen -> seen := Some request_body
     | None -> ());
    (match capture_path with
     | Some seen -> seen := Some (Cohttp.Request.uri req |> Uri.path)
     | None -> ());
    (match capture_headers with Some seen -> seen := Some (Cohttp.Request.headers req) | None -> ());
    (match on_request with
     | Some f -> f ()
     | None -> ());
    (match clock with
     | Some clk when delay_sec > 0.0 -> Eio.Time.sleep clk delay_sec
     | _ -> ());
    let headers = Option.map Cohttp.Header.of_list response_headers in
    Cohttp_eio.Server.respond_string ?headers ~status ~body:response_body ()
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

(* ── Helper: make Provider_config ────────────────────── *)

let make_config
      ?(kind = Provider_config.Anthropic)
      ?(request_path = "/v1/messages")
      base_url
  =
  Provider_config.make
    ~kind
    ~model_id:"test-model"
    ~base_url
    ~request_path
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

let make_openai_config base_url =
  Provider_config.make
    ~kind:Provider_config.OpenAI_compat
    ~model_id:"gpt-4"
    ~base_url
    ~request_path:"/v1/chat/completions"
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

let make_kimi_config ?request_path base_url =
  Provider_config.make
    ~kind:Provider_config.Kimi
    ~model_id:"kimi-for-coding"
    ~base_url
    ?request_path
    ~system_prompt:"Kimi system"
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

let messages = [ Types.user_msg "hello" ]

let mock_transport_response text =
  { Types.id = "transport-response"
  ; model = "transport-model"
  ; unreadable_tool_uses = []
  ; stop_reason = Types.EndTurn
  ; content = [ Types.Text text ]
  ; usage = None
  ; telemetry = None
  }
;;

let make_transport response : Llm_transport.t =
  Llm_provider.Llm_transport.custom ({ complete_sync = (fun _ -> { Llm_transport.response; latency_ms = Some 7 })
  ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> response)
  })
;;

let check_typed_empty_completion expected = function
  | Error
      (Http_error.ProviderFailure
         { kind = Http_error.Empty_completion { stop_reason }; _ }) ->
    check bool "typed stop reason" true (stop_reason = expected)
  | Ok _ -> fail "expected empty completion error, got Ok"
  | Error _ -> fail "expected typed empty completion provider failure"
;;

let check_content_free_terminal expected = function
  | Ok (response : Types.api_response) ->
    check bool "typed terminal reason" true (response.stop_reason = expected);
    check int "no answer content invented" 0 (List.length response.content)
  | Error _ -> fail "completion boundary erased authoritative terminal state"
;;

let glm_config base_url =
  Provider_config.make
    ~kind:Provider_config.Glm
    ~model_id:"glm-5.1"
    ~base_url
    ~request_path:"/chat/completions"
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

(* ── complete_stream: SSE ─────────────────────────────── *)

(* llama-server (OpenAI-compat SSE) attaches a [timings] object — including
   [cache_n], the KV-cache-reused prompt tokens — to the final chunk without
   opt-in. The stream path must land it in response telemetry and emit
   [Prefill_complete], exactly like the Ollama NDJSON done line does. *)
let openai_sse_with_llama_timings =
  "data: \
   {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"pong\"},\"finish_reason\":null}],\"id\":\"c-t\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\"}\n\n\
   data: \
   {\"choices\":[{\"finish_reason\":\"stop\",\"index\":0,\"delta\":{}}],\"id\":\"c-t\",\"model\":\"qwen3.8-27b\",\"object\":\"chat.completion.chunk\",\"timings\":{\"cache_n\":1741,\"prompt_n\":26,\"prompt_ms\":709.5,\"predicted_n\":2,\"predicted_ms\":122.7,\"predicted_per_second\":16.3}}\n\n\
   data: [DONE]\n\n"
;;

let anthropic_sse_response text =
  Printf.sprintf
    "event: message_start\n\
     data: \
     {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"mock\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0}}}\n\n\
     event: content_block_start\n\
     data: \
     {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n\
     event: content_block_delta\n\
     data: \
     {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"%s\"}}\n\n\
     event: content_block_stop\n\
     data: {\"type\":\"content_block_stop\",\"index\":0}\n\n\
     event: message_delta\n\
     data: \
     {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":5}}\n\n\
     event: message_stop\n\
     data: {\"type\":\"message_stop\"}\n\n"
    text
;;

let anthropic_sse_frame_message_start =
  "event: message_start\n\
   data: \
   {\"type\":\"message_start\",\"message\":{\"id\":\"msg-1\",\"type\":\"message\",\"role\":\"assistant\",\"model\":\"mock\",\"content\":[],\"stop_reason\":null,\"usage\":{\"input_tokens\":10,\"output_tokens\":0,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0}}}\n\n"
;;

let anthropic_sse_frame_content_block_start =
  "event: content_block_start\n\
   data: \
   {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"text\",\"text\":\"\"}}\n\n"
;;

let anthropic_sse_frame_delta text =
  Printf.sprintf
    "event: content_block_delta\n\
     data: \
     {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"text_delta\",\"text\":\"%s\"}}\n\n"
    text
;;

let anthropic_sse_frame_block_stop =
  "event: content_block_stop\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\n"
;;

let anthropic_sse_frame_usage_only =
  "event: message_delta\n\
   data: \
   {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"},\"usage\":{\"output_tokens\":5}}\n\n"
;;

let anthropic_sse_frame_message_stop = "event: message_stop\ndata: {\"type\":\"message_stop\"}\n\n"

(* The tail every Anthropic turn ends with, in the order the wire sends it. *)
let anthropic_sse_frame_stop =
  anthropic_sse_frame_block_stop ^ anthropic_sse_frame_usage_only ^ anthropic_sse_frame_message_stop
;;

let read_http_request flow =
  let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
  let _request_line = Eio.Buf_read.line reader in
  let rec read_headers content_length =
    match Eio.Buf_read.line reader with
    | "" -> content_length
    | line ->
      let lower = String.lowercase_ascii line in
      let content_length =
        if String.starts_with ~prefix:"content-length:" lower
        then (
          let value = String.sub line 15 (String.length line - 15) |> String.trim in
          match int_of_string_opt value with
          | Some n -> n
          | None -> content_length)
        else content_length
      in
      read_headers content_length
    | exception End_of_file -> content_length
  in
  let content_length = read_headers 0 in
  if content_length > 0 then ignore (Eio.Buf_read.take content_length reader : string)
;;

let start_raw_sse_server ~sw ~net ~clock delayed_frames =
  let port = fresh_port () in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:8
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Net.accept_fork
      ~sw
      socket
      ~on_error:(fun _ -> ())
      (fun flow _addr ->
         try
           read_http_request flow;
           Eio.Flow.copy_string
             "HTTP/1.1 200 OK\r\n\
              Content-Type: text/event-stream\r\n\
              Connection: close\r\n\
              \r\n"
             flow;
           List.iter
             (fun (delay_sec, frame) ->
                if delay_sec > 0.0 then Eio.Time.sleep clock delay_sec;
                Eio.Flow.copy_string frame flow)
             delayed_frames
         with
         | _ -> ()));
  Printf.sprintf "http://127.0.0.1:%d" port
;;

let start_sse_server
      ~sw
      ~net
      ?capture_body
      ?capture_path
      ?on_request
      ?(content_type = "text/event-stream")
      response_body
  =
  let port = fresh_port () in
  let handler _conn req body =
    let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    (match capture_body with
     | Some seen -> seen := Some request_body
     | None -> ());
    (match capture_path with
     | Some seen -> seen := Some (Cohttp.Request.uri req |> Uri.path)
     | None -> ());
    Option.iter (fun on_request -> on_request ()) on_request;
    let headers = Cohttp.Header.of_list [ "content-type", content_type ] in
    Cohttp_eio.Server.respond_string ~status:`OK ~headers ~body:response_body ()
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

let text_of_response (resp : Types.api_response) =
  List.filter_map
    (function
      | Llm_provider.Types.Text s -> Some s
      | _ -> None)
    resp.content
  |> String.concat ""
;;

let check_kimi_anthropic_request ~expected_path ~stream ~captured_body ~captured_path =
  (match captured_path with
   | Some path -> check string "Kimi request path" expected_path path
   | None -> fail "server did not capture Kimi request path");
  match captured_body with
  | Some body ->
    let json = Yojson.Safe.from_string body in
    let open Yojson.Safe.Util in
    check string "Kimi model" "kimi-for-coding" (json |> member "model" |> to_string);
    check
      string
      "Anthropic top-level system"
      "Kimi system"
      (json |> member "system" |> to_string);
    check bool "stream flag" stream (json |> member "stream" |> to_bool);
    (match json |> member "stream_options" with
     | `Null -> ()
     | _ -> fail "Anthropic Messages request must not carry OpenAI stream_options")
  | None -> fail "server did not capture Kimi request body"
;;

let responses_sse_frame_created =
  "event: response.created\n\
   data: \
   {\"type\":\"response.created\",\"response\":{\"id\":\"resp-prelude-1\",\"model\":\"gpt-5.5\",\"status\":\"in_progress\",\"usage\":null}}\n\n"
;;

let responses_sse_frame_text_delta text =
  Printf.sprintf
    "event: response.output_text.delta\n\
     data: \
     {\"type\":\"response.output_text.delta\",\"output_index\":0,\"item_id\":\"msg_1\",\"delta\":%S}\n\n"
    text
;;

let gemini_observation_config endpoint =
  Provider_config.make
    ~kind:Provider_config.Gemini
    ~model_id:"fixture-gemini"
    ~base_url:(endpoint ^ "/v1/projects/fixture/locations/global/publishers/google")
    ~auth_scheme:Provider_config.Bearer_token
    ~api_key:"fixture-key"
    ~model_capabilities_override:Capabilities.gemini_capabilities
    ()
;;
