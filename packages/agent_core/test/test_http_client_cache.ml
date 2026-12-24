(** Connection cache tests for Http_client.

    These tests exercise the reusable TCP/TLS connection cache through both
    the high-level {!Complete} API and direct {!Http_client} calls. *)

open Agent_core
open Llm_provider

exception Lifecycle_watchdog

let await_promise ~clock ~label promise =
  try Eio.Time.with_timeout_exn clock 1.0 (fun () -> Eio.Promise.await promise) with
  | Eio.Time.Timeout -> Alcotest.failf "%s timed out after 1 second" label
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

let start_mock_server ~sw ~net ?(status = `OK) ?capture_headers ?capture_bodies response_body =
  let port = fresh_port () in
  let handler _conn req body =
    let request_body = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    (match capture_headers with
     | Some seen -> seen := Cohttp.Request.headers req
     | None -> ());
    Option.iter (fun seen -> seen := request_body :: !seen) capture_bodies;
    Cohttp_eio.Server.respond_string ~status ~body:response_body ()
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

let anthropic_response text =
  Printf.sprintf
    {|{"id":"msg-1","type":"message","role":"assistant","model":"mock","content":[{"type":"text","text":"%s"}],"stop_reason":"end_turn","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}|}
    text
;;

let make_anthropic_config base_url =
  Provider_config.make
    ~kind:Provider_config.Anthropic
    ~model_id:"test-model"
    ~base_url
    ~request_path:"/v1/messages"
    ~temperature:0.0
    ~max_tokens:100
    ()
;;

let test_complete_reuses_connection () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net (anthropic_response "cached") in
    let config = make_anthropic_config url in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    (match
       (Complete.complete ~sw ~net:env#net ~config ~messages:[] ~connection_cache:cache ()).Llm_provider.Completion_outcome.result
     with
     | Ok _ -> ()
     | Error _ -> Alcotest.fail "expected Ok first call");
    let stats_after_first = Http_connection.cache_stats cache in
    Alcotest.(check int) "one create after first" 1 stats_after_first.create_count_total;
    Alcotest.(check int) "no reuse yet" 0 stats_after_first.reuse_count_total;
    Alcotest.(check int) "one idle connection" 1 stats_after_first.total_idle;
    (match
       (Complete.complete ~sw ~net:env#net ~config ~messages:[] ~connection_cache:cache ()).Llm_provider.Completion_outcome.result
     with
     | Ok _ -> ()
     | Error _ -> Alcotest.fail "expected Ok second call");
    let stats_after_second = Http_connection.cache_stats cache in
    Alcotest.(check int) "still one create" 1 stats_after_second.create_count_total;
    Alcotest.(check int) "one reuse" 1 stats_after_second.reuse_count_total;
    Alcotest.(check int) "still one idle" 1 stats_after_second.total_idle;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_omits_connection_close_header () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let captured = ref (Cohttp.Header.of_list []) in
    let url =
      start_mock_server
        ~sw
        ~net:env#net
        ~capture_headers:captured
        (anthropic_response "cached")
    in
    let config = make_anthropic_config url in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    (match
       (Complete.complete ~sw ~net:env#net ~config ~messages:[] ~connection_cache:cache ()).Llm_provider.Completion_outcome.result
     with
     | Ok _ -> ()
     | Error _ -> Alcotest.fail "expected Ok");
    let conn = Cohttp.Header.get !captured "connection" in
    Alcotest.(check (option string)) "no connection close" None conn;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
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

let start_sse_server ~sw ~net response_body =
  let port = fresh_port () in
  let handler _conn _req body =
    let _ = Eio.Buf_read.(of_flow ~max_size:max_int body |> take_all) in
    let headers = Cohttp.Header.of_list [ "content-type", "text/event-stream" ] in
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

let drain_request_headers reader =
  let rec consume () =
    match Eio.Buf_read.line reader with
    | "" -> ()
    | _ -> consume ()
    | exception End_of_file -> ()
  in
  consume ()
;;

let resolve_once promise resolver =
  if not (Eio.Promise.is_resolved promise) then Eio.Promise.resolve resolver ()
;;

let observe_client_eof reader promise resolver =
  let rec consume () =
    match Eio.Buf_read.line reader with
    | _ -> consume ()
    | exception End_of_file -> resolve_once promise resolver
    | exception Eio.Io _ -> resolve_once promise resolver
  in
  consume ()
;;

let start_one_shot_lifecycle_server ~sw ~net ~clock ?body_delay_s body =
  let port = fresh_port () in
  let disconnected, notify_disconnected = Eio.Promise.create () in
  let handler flow _addr =
    let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
    drain_request_headers reader;
    let response_headers =
      Printf.sprintf
        "HTTP/1.1 200 OK\r\n\
         Content-Length: %d\r\n\
         Content-Type: text/plain\r\n\
         Connection: keep-alive\r\n\
         \r\n"
        (String.length body)
    in
    try
      Eio.Flow.copy_string response_headers flow;
      (match body_delay_s with
       | Some delay_s -> Eio.Time.sleep clock delay_s
       | None -> ());
      Eio.Flow.copy_string body flow;
      observe_client_eof reader disconnected notify_disconnected
    with
    | End_of_file | Eio.Io _ | Unix.Unix_error _ ->
      resolve_once disconnected notify_disconnected
  in
  let socket =
    Eio.Net.listen
      net
      ~sw
      ~backlog:1
      ~reuse_addr:true
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Net.accept_fork ~sw socket ~on_error:(fun _ -> ()) handler);
  Printf.sprintf "http://127.0.0.1:%d/one-shot" port, disconnected
;;

let with_lifecycle_watchdog ~clock ~label f =
  try
    Eio.Fiber.first f (fun () ->
      Eio.Time.sleep clock 1.0;
      raise Lifecycle_watchdog)
  with
  | Lifecycle_watchdog -> Alcotest.failf "%s did not complete within 1 second" label
;;

let await_client_disconnect ~clock ~label disconnected =
  with_lifecycle_watchdog ~clock ~label (fun () -> Eio.Promise.await disconnected)
;;

let test_cache_switch_releases_idle_connection () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun server_sw ->
  let url, disconnected =
    start_one_shot_lifecycle_server ~sw:server_sw ~net:env#net ~clock:env#clock "cached"
  in
  let cache =
    with_lifecycle_watchdog ~clock:env#clock ~label:"cache-owning switch" (fun () ->
      Eio.Switch.run
      @@ fun cache_sw ->
      let cache = Http_connection.create_cache ~sw:cache_sw ~mono_clock:env#mono_clock () in
      (match
         Http_client.get_sync ~cache ~sw:cache_sw ~net:env#net ~url ~headers:[] ()
       with
       | Ok { status = 200; body = "cached"; _ } -> ()
       | Ok { status; body; _ } ->
         Alcotest.failf "expected 200/cached, got %d/%S" status body
       | Error _ -> Alcotest.fail "expected cached response");
      Alcotest.(check int)
        "one idle connection before cache switch release"
        1
        (Http_connection.cache_stats cache).total_idle;
      cache)
  in
  Alcotest.(check int)
    "cache switch release drains idle connections"
    0
    (Http_connection.cache_stats cache).total_idle;
  await_client_disconnect
    ~clock:env#clock
    ~label:"cache switch release closes idle connection"
    disconnected
;;

let test_stream_reuses_connection () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_sse_server ~sw ~net:env#net (anthropic_sse_response "streamed") in
    let config = make_anthropic_config url in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    let got = ref [] in
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config
         ~messages:[]
         ~connection_cache:cache
         ~on_event:(function
           | Types.ContentBlockDelta { delta = Types.TextDelta s; _ } -> got := s :: !got
           | _ -> ())
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok _ -> ()
     | Error _ -> Alcotest.fail "expected Ok stream");
    Alcotest.(check (list string)) "received text" [ "streamed" ] (List.rev !got);
    let stats_after_first = Http_connection.cache_stats cache in
    Alcotest.(check int) "one create after stream" 1 stats_after_first.create_count_total;
    Alcotest.(check int) "one idle after stream" 1 stats_after_first.total_idle;
    got := [];
    (match
       (Complete.complete_stream
         ~sw
         ~net:env#net
         ~config
         ~messages:[]
         ~connection_cache:cache
         ~on_event:(function
           | Types.ContentBlockDelta { delta = Types.TextDelta s; _ } -> got := s :: !got
           | _ -> ())
         ()).Llm_provider.Completion_outcome.result
     with
     | Ok _ -> ()
     | Error _ -> Alcotest.fail "expected Ok stream second");
    let stats_after_second = Http_connection.cache_stats cache in
    Alcotest.(check int) "one reuse" 1 stats_after_second.reuse_count_total;
    Alcotest.(check int) "still one create" 1 stats_after_second.create_count_total;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_per_host_cap_closes_excess () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net (anthropic_response "cached") in
    let config = make_anthropic_config url in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock ~max_idle_per_host:1 () in
    let once () =
      match
        (Complete.complete ~sw ~net:env#net ~config ~messages:[] ~connection_cache:cache ()).Llm_provider.Completion_outcome.result
      with
      | Ok _ -> ()
      | Error _ -> Alcotest.fail "expected Ok concurrent"
    in
    Eio.Fiber.both once once;
    let stats = Http_connection.cache_stats cache in
    Alcotest.(check int) "two creates for concurrent" 2 stats.create_count_total;
    Alcotest.(check int) "only one idle due to cap" 1 stats.total_idle;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_one_shot_get_closes_after_response () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url, disconnected =
      start_one_shot_lifecycle_server ~sw ~net:env#net ~clock:env#clock "ok"
    in
    (match Http_client.get_sync ~sw ~net:env#net ~url ~headers:[] () with
     | Ok { status = 200; body = "ok"; _ } -> ()
     | Ok { status; body; _ } -> Alcotest.failf "expected 200/ok, got %d/%S" status body
     | Error _ -> Alcotest.fail "expected Ok response");
    await_client_disconnect ~clock:env#clock ~label:"normal response" disconnected;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_one_shot_get_timeout_closes_connection () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url, disconnected =
      start_one_shot_lifecycle_server
        ~sw
        ~net:env#net
        ~clock:env#clock
        ~body_delay_s:0.2
        "ok"
    in
    (match
       Http_client.get_sync
         ~clock:env#clock
         ~timeout_s:0.05
         ~sw
         ~net:env#net
         ~url
         ~headers:[]
         ()
     with
     | Error (Http_error.TimeoutError { phase = Http_error.Http_operation; _ }) -> ()
     | Error _ -> Alcotest.fail "expected Http_operation timeout"
     | Ok { status; body; _ } ->
       Alcotest.failf "expected timeout, got %d/%S" status body);
    await_client_disconnect ~clock:env#clock ~label:"timed-out response" disconnected;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_create_cache_rejects_invalid_params () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let expect_invalid_arg f =
      try
        ignore (f ());
        Alcotest.fail "expected Invalid_argument"
      with
      | Invalid_argument _ -> ()
    in
    expect_invalid_arg (fun () -> Http_connection.create_cache ~sw ~mono_clock:env#mono_clock ~max_idle_per_host:0 ());
    expect_invalid_arg (fun () -> Http_connection.create_cache ~sw ~mono_clock:env#mono_clock ~max_idle_per_host:(-1) ());
    expect_invalid_arg (fun () -> Http_connection.create_cache ~sw ~mono_clock:env#mono_clock ~idle_ttl_seconds:0.0 ());
    expect_invalid_arg (fun () ->
      Http_connection.create_cache ~sw ~mono_clock:env#mono_clock ~idle_ttl_seconds:(-1.0) ());
    expect_invalid_arg (fun () ->
      Http_connection.create_cache ~sw ~mono_clock:env#mono_clock ~idle_ttl_seconds:Float.nan ());
    expect_invalid_arg (fun () ->
      Http_connection.create_cache ~sw ~mono_clock:env#mono_clock
        ~idle_ttl_seconds:Float.infinity ());
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_stream_cancellation_closes_connection () =
  (* Slow SSE server: cancel the fiber mid-body and assert the cached
     connection is closed, not parked back into the cache. *)
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_sse_server ~sw ~net:env#net (anthropic_sse_response "never") in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    let stream () =
      Http_client.with_post_stream
        ~cache
        ~net:env#net
        ~url
        ~headers:[]
        ~body:""
        ~f:(fun ~pre_header_elapsed_s:_ reader ->
          (* Read one line then block forever, simulating a stuck consumer. *)
          ignore (Eio.Buf_read.line reader);
          Eio.Time.sleep env#clock 60.0;
          Ok ())
        ()
    in
    (try ignore (Eio.Time.with_timeout_exn env#clock 0.2 stream) with
     | Eio.Time.Timeout -> ());
    let stats = Http_connection.cache_stats cache in
    Alcotest.(check int) "cancelled stream does not park connection" 0 stats.total_idle;
    Alcotest.(check int) "one create" 1 stats.create_count_total;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_stream_typed_error_closes_unconsumed_connection () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url = start_sse_server ~sw ~net:env#net "unconsumed stream body" in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    (match
       Http_client.with_post_stream
         ~cache
         ~net:env#net
         ~url
         ~headers:[]
         ~body:""
         ~f:(fun ~pre_header_elapsed_s:_ _reader -> Error `Stop)
         ()
     with
     | Ok (Error `Stop) -> ()
     | Ok (Ok _) -> Alcotest.fail "expected typed stream error"
     | Error _ -> Alcotest.fail "expected body callback result");
    let stats = Http_connection.cache_stats cache in
    Alcotest.(check int) "typed error does not park connection" 0 stats.total_idle;
    Alcotest.(check int) "one create" 1 stats.create_count_total;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* A close-delimited stream reaches EOF precisely BECAUSE the peer went away.
   Draining it proves the body was fully read; it proves nothing about whether
   the socket may serve another request. Parking it would hand the next caller
   a dead connection. *)
let pp_verdict fmt (verdict : Reuse_verdict.t) =
  Format.pp_print_string
    fmt
    (match verdict with
     | Park -> "Park"
     | Close Request_failed -> "Close Request_failed"
     | Close Request_not_delivered -> "Close Request_not_delivered"
     | Close Not_persistent -> "Close Not_persistent"
     | Close Body_not_drained -> "Close Body_not_drained"
     | Close Transport_ended -> "Close Transport_ended")
;;

let verdict = Alcotest.testable pp_verdict ( = )

(* RFC-0492 §3.2: only a persistent exchange whose body was read to its end
   parks, and a body that did not end closes for its own reason whatever the
   headers say. *)
let test_reuse_verdict_cases () =
  let framed = [ "content-length", "2" ] in
  let closing = ("connection", "close") :: framed in
  let decide ?(request = []) ~response body =
    Reuse_verdict.decide
      ~request_headers:(Http.Header.of_list request)
      ~response:(Http.Response.make ~headers:(Http.Header.of_list response) ())
      ~body
  in
  Alcotest.check verdict "drained and persistent" Park (decide ~response:framed `Drained);
  Alcotest.check verdict "the response closes" (Close Not_persistent)
    (decide ~response:closing `Drained);
  Alcotest.check verdict "the request closes" (Close Not_persistent)
    (decide ~request:[ "connection", "close" ] ~response:framed `Drained);
  Alcotest.check verdict "no framing" (Close Not_persistent) (decide ~response:[] `Drained);
  let decide_drained ?(version = `HTTP_1_1) ?(status = `OK) headers =
    Reuse_verdict.decide
      ~request_headers:(Http.Header.init ())
      ~response:(Http.Response.make ~version ~status ~headers:(Http.Header.of_list headers) ())
      ~body:`Drained
  in
  Alcotest.check verdict "an interim 1xx answer" (Close Not_persistent)
    (decide_drained ~status:(`Code 103) []);
  Alcotest.check verdict "an interim 1xx answer with a length" (Close Not_persistent)
    (decide_drained ~status:(`Code 103) [ "content-length", "0" ]);
  Alcotest.check verdict "HTTP/1.0 with keep-alive" Park
    (decide_drained ~version:`HTTP_1_0 (("connection", "keep-alive") :: framed));
  Alcotest.check verdict "HTTP/1.0 without keep-alive" (Close Not_persistent)
    (decide_drained ~version:`HTTP_1_0 framed);
  Alcotest.check verdict "101 Switching Protocols" (Close Not_persistent)
    (decide_drained ~status:`Switching_protocols framed);
  Alcotest.check verdict "an upgrade header" (Close Not_persistent)
    (decide_drained (("upgrade", "websocket") :: framed));
  Alcotest.check verdict "204 needs no framing" Park (decide_drained ~status:`No_content []);
  Alcotest.check verdict "304 needs no framing" Park (decide_drained ~status:`Not_modified []);
  Alcotest.check verdict "close on an earlier connection line" (Close Not_persistent)
    (decide_drained (("connection", "close") :: ("connection", "keep-alive") :: framed));
  Alcotest.check verdict "close in any case" (Close Not_persistent)
    (decide_drained (("connection", "Close") :: framed));
  List.iter
    (fun response ->
       Alcotest.check verdict "a failed read" (Close Request_failed) (decide ~response `Failed);
       Alcotest.check verdict "an unread body" (Close Body_not_drained)
         (decide ~response `Not_drained);
       Alcotest.check verdict "a transport end of file" (Close Transport_ended)
         (decide ~response `Transport_ended))
    [ framed; closing ]
;;

(* A server that answers every request on a connection with [response] and
   counts the connections it accepted. With [close_after_first] it closes each
   connection after its first answer. *)
(* Answers every request on a connection with [response]. With
   [close_after_first] the connection closes after the first answer; with
   [cut_second] the second request gets that instead, and then the close. *)
let start_raw_server ?(close_after_first = false) ?cut_second ~sw ~net response =
  let port = fresh_port () in
  let accepted = ref 0 in
  let handler flow _addr =
    incr accepted;
    let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
    let rec serve ~first =
      drain_request_headers reader;
      match first, cut_second with
      | true, _ ->
        Eio.Flow.copy_string response flow;
        if close_after_first then Eio.Flow.shutdown flow `All else serve ~first:false
      | false, Some cut ->
        Eio.Flow.copy_string cut flow;
        Eio.Flow.shutdown flow `All
      | false, None ->
        Eio.Flow.copy_string response flow;
        serve ~first:false
    in
    try serve ~first:true with
    | End_of_file | Eio.Io _ | Unix.Unix_error _ -> ()
  in
  let socket =
    Eio.Net.listen net ~sw ~backlog:8 ~reuse_addr:true (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
  in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Net.run_server socket handler ~on_error:(fun _ -> ()) ~max_connections:4);
  Printf.sprintf "http://127.0.0.1:%d" port, accepted
;;

let get_ok ~sw ~net ~cache url =
  match Http_client.get_sync ~cache ~sw ~net ~url ~headers:[] () with
  | Ok { status = 200; body = "ok"; _ } -> ()
  | Ok { status; body; _ } -> Alcotest.failf "expected 200/ok, got %d/%S" status body
  | Error _ -> Alcotest.fail "expected Ok response"
;;

(* Before RFC-0492, [get_sync] parked its connection whenever the request
   succeeded, without reading the response's [connection] header. *)
let test_get_sync_does_not_park_a_closing_response () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url, accepted =
      start_raw_server ~sw ~net:env#net
        "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok"
    in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    get_ok ~sw ~net:env#net ~cache url;
    let stats = Http_connection.cache_stats cache in
    Alcotest.(check int) "nothing parked" 0 stats.total_idle;
    Alcotest.(check int) "closed as not persistent" 1 stats.closed_total.not_persistent;
    get_ok ~sw ~net:env#net ~cache url;
    Alcotest.(check int) "the second request opened a connection" 2
      (Http_connection.cache_stats cache).create_count_total;
    Alcotest.(check int) "the server saw two connections" 2 !accepted;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let test_get_sync_reuses_a_persistent_response () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url, accepted =
      start_raw_server ~sw ~net:env#net "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
    in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    get_ok ~sw ~net:env#net ~cache url;
    get_ok ~sw ~net:env#net ~cache url;
    let stats = Http_connection.cache_stats cache in
    Alcotest.(check int) "one connection opened" 1 stats.create_count_total;
    Alcotest.(check int) "reused once" 1 stats.reuse_count_total;
    Alcotest.(check int) "the server saw one connection" 1 !accepted;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* The TTL the two tests below give the cache. They move a mock monotonic
   clock in fractions of it, so its length does not change what they wait. *)
let mock_idle_ttl_s = 20.0

let set_mock_time mono_clock fraction_of_ttl =
  Eio_mock.Clock.Mono.set_time
    mono_clock
    (Mtime.of_uint64_ns (Int64.of_float (fraction_of_ttl *. mock_idle_ttl_s *. 1e9)))
;;

(* The eviction daemon sleeps half a TTL after each scan, so the clock is
   moved to an instant where the parked connection is past the TTL and the
   daemon is asleep: only checkout can keep the request from taking it. *)
let test_checkout_skips_a_connection_idle_past_the_ttl () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url, accepted =
      start_raw_server ~sw ~net:env#net "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
    in
    let mono_clock = Eio_mock.Clock.Mono.make () in
    let cache =
      Http_connection.create_cache ~sw ~mono_clock ~idle_ttl_seconds:mock_idle_ttl_s ()
    in
    set_mock_time mono_clock 0.4;
    get_ok ~sw ~net:env#net ~cache url;
    Alcotest.(check int) "the first connection is parked" 1
      (Http_connection.cache_stats cache).total_idle;
    (* Each move wakes the daemon; the yield lets it scan and sleep again. At
       0.5 and 1.0 TTL the connection is idle 0.1 and 0.6 TTL, and the daemon
       next wakes at 1.5 TTL. *)
    set_mock_time mono_clock 0.5;
    Eio.Fiber.yield ();
    set_mock_time mono_clock 1.0;
    Eio.Fiber.yield ();
    Alcotest.(check int) "the daemon left the young connection parked" 1
      (Http_connection.cache_stats cache).total_idle;
    set_mock_time mono_clock 1.45;
    get_ok ~sw ~net:env#net ~cache url;
    let stats = Http_connection.cache_stats cache in
    Alcotest.(check int) "the expired connection was not reused" 0 stats.reuse_count_total;
    Alcotest.(check int) "a second connection was opened" 2 stats.create_count_total;
    Alcotest.(check int) "only the new connection is parked" 1 stats.total_idle;
    Alcotest.(check int) "the server saw two connections" 2 !accepted;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* The connection is parked at mock time 0 and the daemon sleeps until half a
   TTL. Moving the clock to 1.5 TTL wakes it with the connection past the
   TTL, and the server then sees the client close. *)
let test_eviction_fiber_closes_idle () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun server_sw ->
  let url, disconnected =
    start_one_shot_lifecycle_server ~sw:server_sw ~net:env#net ~clock:env#clock "cached"
  in
  try
    Eio.Switch.run
    @@ fun sw ->
    let mono_clock = Eio_mock.Clock.Mono.make () in
    let cache =
      Http_connection.create_cache ~sw ~mono_clock ~idle_ttl_seconds:mock_idle_ttl_s ()
    in
    (match Http_client.get_sync ~cache ~sw ~net:env#net ~url ~headers:[] () with
     | Ok { status = 200; body = "cached"; _ } -> ()
     | Ok { status; body; _ } -> Alcotest.failf "expected 200/cached, got %d/%S" status body
     | Error _ -> Alcotest.fail "expected cached response");
    Alcotest.(check int) "one idle before eviction" 1 (Http_connection.cache_stats cache).total_idle;
    set_mock_time mono_clock 1.5;
    await_client_disconnect
      ~clock:env#clock
      ~label:"the eviction daemon closes the expired connection"
      disconnected;
    Alcotest.(check int) "idle evicted by fiber" 0 (Http_connection.cache_stats cache).total_idle;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

(* The body is delimited by the peer's close, so reading it to its end makes
   the transport report end of file. The stream's fiber is cancelled after
   that; [with_post_stream] must raise the cancellation, not return the end
   of file as a network error. *)
let test_stream_cancelled_after_transport_eof_raises_the_cancellation () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let url, _ =
      start_raw_server ~close_after_first:true ~sw ~net:env#net
        "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n\
         data: one\n\n"
    in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    let drained, notify_drained = Eio.Promise.create () in
    let outcome = ref `Not_finished in
    Eio.Fiber.first
      (fun () ->
         match
           Http_client.with_post_stream ~cache ~net:env#net ~url ~headers:[] ~body:""
             ~f:(fun ~pre_header_elapsed_s:_ reader ->
               let body = Eio.Buf_read.take_all reader in
               Eio.Promise.resolve notify_drained ();
               Eio.Fiber.await_cancel () |> ignore;
               body)
             ()
         with
         | result -> outcome := `Returned result
         | exception (Eio.Cancel.Cancelled _ as exn) ->
           outcome := `Cancelled;
           raise exn)
      (fun () ->
         await_promise ~clock:env#clock ~label:"the stream body is read to its end" drained);
    (match !outcome with
     | `Cancelled -> ()
     | `Returned (Error _) ->
       Alcotest.fail "the cancellation was returned as an error after the transport's end"
     | `Returned (Ok _) -> Alcotest.fail "the cancelled stream returned its body"
     | `Not_finished -> Alcotest.fail "the stream fiber did not finish");
    Alcotest.(check int) "the connection is not parked" 0
      (Http_connection.cache_stats cache).total_idle;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let with_cache_switch f =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    f ~sw ~env ~cache:(Http_connection.create_cache ~sw ~mono_clock:env#mono_clock ());
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let failed_request_timeout_s = 0.2

(* The body never ends, so the request fails at its deadline. A failed
   request's connection is closed even though it came from the cache. *)
let test_get_sync_closes_a_failed_request () =
  with_cache_switch
  @@ fun ~sw ~env ~cache ->
  let url, _ =
    start_raw_server ~sw ~net:env#net "HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nok"
  in
  (match
     Http_client.get_sync ~cache ~clock:env#clock ~timeout_s:failed_request_timeout_s ~sw
       ~net:env#net ~url ~headers:[] ()
   with
   | Error (Http_error.TimeoutError _) -> ()
   | Ok _ | Error _ -> Alcotest.fail "a body that never ends should time out");
  let stats = Http_connection.cache_stats cache in
  Alcotest.(check int) "nothing parked" 0 stats.total_idle;
  Alcotest.(check int) "closed as a failed request" 1 stats.closed_total.request_failed;
  Alcotest.(check int) "a new connection's failure is not counted as reused" 0
    stats.closed_after_reuse.request_failed
;;

(* The server closes the connection after answering, while the cache holds
   it. Reusing it ends in a network error, not an exception (RFC-0492 §3.3). *)
let test_get_sync_on_a_connection_the_peer_closed () =
  with_cache_switch
  @@ fun ~sw ~env ~cache ->
  let url, _ =
    start_raw_server ~close_after_first:true ~sw ~net:env#net
      "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
  in
  get_ok ~sw ~net:env#net ~cache url;
  Alcotest.(check int) "the answered connection is parked" 1
    (Http_connection.cache_stats cache).total_idle;
  (match Http_client.get_sync ~cache ~sw ~net:env#net ~url ~headers:[] () with
   | Error (Http_error.NetworkError _) -> ()
   | Ok _ -> Alcotest.fail "a closed connection answered"
   | Error _ -> Alcotest.fail "expected a network error"
   | exception exn -> Alcotest.failf "the peer's close escaped as %s" (Printexc.to_string exn));
  let stats = Http_connection.cache_stats cache in
  Alcotest.(check int) "the parked connection was reused" 1 stats.reuse_count_total;
  Alcotest.(check int) "nothing parked" 0 stats.total_idle;
  Alcotest.(check int) "closed as a failed request" 1 stats.closed_total.request_failed;
  Alcotest.(check int) "and counted as a reused connection's failure" 1
    stats.closed_after_reuse.request_failed
;;

(* The second answer on a parked connection declares no length, so the
   peer's close is its end (RFC 9112 §6.3 rule 8). The reused connection ends
   as transport ended, which RFC-0492 §6 counts apart from a new connection's. *)
let test_a_reused_connection_the_close_ends_counts_as_reused () =
  with_cache_switch
  @@ fun ~sw ~env ~cache ->
  let url, _ =
    start_raw_server ~sw ~net:env#net
      ~cut_second:"HTTP/1.1 200 OK\r\n\r\nok"
      "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
  in
  get_ok ~sw ~net:env#net ~cache url;
  get_ok ~sw ~net:env#net ~cache url;
  let stats = Http_connection.cache_stats cache in
  Alcotest.(check int) "the second request reused the connection" 1 stats.reuse_count_total;
  Alcotest.(check int) "closed as transport ended" 1 stats.closed_total.transport_ended;
  Alcotest.(check int) "and counted as a reused connection's close" 1
    stats.closed_after_reuse.transport_ended
;;

let expect_peer_close label = function
  | Error (Http_error.NetworkError { kind = Http_error.End_of_file; _ }) -> ()
  | Ok (response : Http_client.raw_sync_response) ->
    Alcotest.failf "%s: answered %d/%S" label response.status response.body
  | Error _ -> Alcotest.failf "%s: expected the peer's close as a network error" label
;;

(* The peer closes before the body its framing promised has arrived: two of
   five bytes, or a chunk without the zero-sized chunk that ends the coding.
   The body is incomplete (RFC 9112 §8), so the request fails and what
   arrived is not handed over as the answer. *)
let test_get_sync_fails_on_a_body_the_peer_cut_short () =
  List.iter
    (fun (label, response) ->
       with_cache_switch
       @@ fun ~sw ~env ~cache ->
       let url, _ = start_raw_server ~close_after_first:true ~sw ~net:env#net response in
       expect_peer_close
         (label ^ ", cached")
         (Http_client.get_sync ~cache ~sw ~net:env#net ~url ~headers:[] ());
       let stats = Http_connection.cache_stats cache in
       Alcotest.(check int) (label ^ ": nothing parked") 0 stats.total_idle;
       Alcotest.(check int)
         (label ^ ": closed as a failed request")
         1
         stats.closed_total.request_failed;
       expect_peer_close
         (label ^ ", no cache")
         (Http_client.get_sync ~sw ~net:env#net ~url ~headers:[] ()))
    [ "Content-Length", "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nok"
    ; "chunked", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nok"
    ]
;;

(* A response that declares neither a length nor the chunked coding ends
   where the server closes the connection (RFC 9112 §6.3 rule 8), so the
   close is the body's end and not a cut. *)
let test_get_sync_reads_a_body_the_close_ends () =
  with_cache_switch
  @@ fun ~sw ~env ~cache ->
  let url, _ =
    start_raw_server ~close_after_first:true ~sw ~net:env#net "HTTP/1.1 200 OK\r\n\r\nok"
  in
  get_ok ~sw ~net:env#net ~cache url;
  let stats = Http_connection.cache_stats cache in
  Alcotest.(check int) "nothing parked" 0 stats.total_idle;
  Alcotest.(check int) "closed as transport ended" 1 stats.closed_total.transport_ended
;;

(* The peer closes without answering. Without a cache the close used to leave
   [get_sync] and [post_sync] as cohttp's [Failure]. *)
let test_sync_without_a_cache_on_a_peer_that_closes () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let net = env#net in
    let url, _ = start_raw_server ~close_after_first:true ~sw ~net "" in
    let request label call =
      match call () with
      | result -> expect_peer_close label result
      | exception exn ->
        Alcotest.failf "%s: the peer's close escaped as %s" label (Printexc.to_string exn)
    in
    request "get_sync" (fun () -> Http_client.get_sync ~sw ~net ~url ~headers:[] ());
    request "post_sync" (fun () ->
      Http_client.post_sync ~sw ~net ~url ~headers:[] ~body:"" ());
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let interim_then_final =
  "HTTP/1.1 100 Continue\r\n\r\n\
   HTTP/1.1 103 Early Hints\r\nLink: </style.css>\r\n\r\n\
   HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
;;

(* Interim 1xx responses come before the final one (RFC 9110 §15.2). The
   request answers with the final response, and the connection, read to that
   response's end, is parked and reused. *)
let test_get_sync_reads_past_interim_answers () =
  with_cache_switch
  @@ fun ~sw ~env ~cache ->
  let url, accepted = start_raw_server ~sw ~net:env#net interim_then_final in
  get_ok ~sw ~net:env#net ~cache url;
  Alcotest.(check int) "parked" 1 (Http_connection.cache_stats cache).total_idle;
  get_ok ~sw ~net:env#net ~cache url;
  Alcotest.(check int) "the second request reused the connection" 1 !accepted;
  match Http_client.get_sync ~sw ~net:env#net ~url ~headers:[] () with
  | Ok { status = 200; body = "ok"; _ } -> ()
  | Ok { status; body; _ } -> Alcotest.failf "no cache: got %d/%S" status body
  | Error _ -> Alcotest.fail "no cache: expected the final response"
;;

let test_stream_connection_close_does_not_park () =
  Eio_main.run
  @@ fun env ->
  try
    Eio.Switch.run
    @@ fun sw ->
    let port = fresh_port () in
    let body = "data: one\n\ndata: two\n\n" in
    let handler flow _addr =
      let reader = Eio.Buf_read.of_flow flow ~max_size:8192 in
      drain_request_headers reader;
      try
        Eio.Flow.copy_string
          ("HTTP/1.1 200 OK\r\n\
            Content-Type: text/event-stream\r\n\
            Connection: close\r\n\
            \r\n"
           ^ body)
          flow
      with
      | End_of_file | Eio.Io _ | Unix.Unix_error _ -> ()
    in
    let socket =
      Eio.Net.listen
        env#net
        ~sw
        ~backlog:8
        ~reuse_addr:true
        (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
    in
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Net.run_server socket handler ~on_error:(fun _ -> ()) ~max_connections:4);
    let url = Printf.sprintf "http://127.0.0.1:%d" port in
    let cache = Http_connection.create_cache ~sw ~mono_clock:env#mono_clock () in
    let seen = ref 0 in
    (match
       Http_client.with_post_stream
         ~cache
         ~net:env#net
         ~url
         ~headers:[]
         ~body:""
         ~f:(fun ~pre_header_elapsed_s:_ reader ->
           Http_stream_reader.read_sse ~reader ~on_data:(fun ~event_type:_ _ ->
             incr seen;
             Http_stream_reader.Continue Http_stream_reader.Output) ();
           Ok ())
         ()
     with
     | Ok (Ok ()) -> ()
     | Ok (Error _) | Error _ -> Alcotest.fail "close-delimited stream should drain");
    Alcotest.(check int) "stream fully drained" 2 !seen;
    let stats = Http_connection.cache_stats cache in
    Alcotest.(check int) "connection-close stream is not parked" 0 stats.total_idle;
    Eio.Switch.fail sw Exit
  with
  | Exit -> ()
;;

let with_raw_one_dispatch_server
      ?(http_version = "HTTP/1.1")
      ?(status = "200 OK")
      ?(response_headers = fun length -> [ Printf.sprintf "Content-Length: %d" length ])
      ?(encode_body = Fun.id)
      ?(keep_connection = false)
      ?(on_request = fun ~request_index:_ -> ())
      ?(before_response = fun ~clock:_ ~request_index:_ -> ())
      ~response_body
      f
  =
  let exception Raw_server_complete in
  let posts = Atomic.make 0 in
  let result = ref None in
  Eio_main.run
  @@ fun env ->
  (try
     Eio.Switch.run
     @@ fun sw ->
     let net = Eio.Stdenv.net env in
     let clock = Eio.Stdenv.clock env in
     let mono_clock = Eio.Stdenv.mono_clock env in
     let port = fresh_port () in
     let socket =
       Eio.Net.listen
         net
         ~sw
         ~backlog:8
         ~reuse_addr:true
         (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
     in
     let read_request reader =
       ignore (Eio.Buf_read.line reader : string);
       let rec read_headers content_length =
         let line = Eio.Buf_read.line reader |> String.trim in
         if String.equal line ""
         then content_length
         else (
           let content_length =
             match String.index_opt line ':' with
             | None -> content_length
             | Some separator ->
               let name = String.sub line 0 separator |> String.lowercase_ascii in
               if String.equal name "content-length"
               then
                 String.sub line (separator + 1) (String.length line - separator - 1)
                 |> String.trim
                 |> int_of_string
               else content_length
           in
           read_headers content_length)
       in
       ignore (Eio.Buf_read.take (read_headers 0) reader : string)
     in
     let handle flow _addr =
       let reader = Eio.Buf_read.of_flow ~max_size:max_int flow in
       let rec serve () =
         read_request reader;
         Atomic.incr posts;
         let request_index = Atomic.get posts in
         on_request ~request_index;
         before_response ~clock ~request_index;
         let encoded_body = encode_body response_body in
         let headers =
           "Content-Type: text/plain" :: response_headers (String.length response_body)
         in
         Eio.Flow.copy_string
           (Printf.sprintf
              "%s %s\r\n%s\r\n\r\n%s"
              http_version
              status
              (String.concat "\r\n" headers)
              encoded_body)
           flow;
         if keep_connection then serve ()
       in
       try serve () with
       | End_of_file | Eio.Io _ | Unix.Unix_error _ -> ()
     in
     Eio.Fiber.fork_daemon ~sw (fun () ->
       while true do
         Eio.Net.accept_fork socket ~sw ~on_error:(fun _ -> ()) handle
       done);
     result
     := Some
          (f
             ~sw
             ~net
             ~clock
             ~mono_clock
             ~url:(Printf.sprintf "http://127.0.0.1:%d/one-dispatch" port));
     Eio.Switch.fail sw Raw_server_complete
   with
   | Raw_server_complete -> ());
  let result =
    match !result with
    | Some result -> result
    | None -> Alcotest.fail "raw one-dispatch server completed without a result"
  in
  result, Atomic.get posts
;;

let exercise_raw_one_dispatch_cache
      ?http_version
      ?status
      ?response_headers
      ?encode_body
      ?keep_connection
      ?(response_body = "ok")
      ()
  =
  with_raw_one_dispatch_server
    ?http_version
    ?status
    ?response_headers
    ?encode_body
    ?keep_connection
    ~response_body
  @@ fun ~sw ~net ~clock:_ ~mono_clock ~url ->
  let cache = Http_connection.create_cache ~sw ~mono_clock () in
  let post () =
    Http_client.post_sync_once
      ~cache
      ~net
      ~url
      ~headers:[ "Content-Type", "application/json"; "Content-Length", "2" ]
      ~body:"{}"
      ()
  in
  let first = post () in
  let second = post () in
  first, second, Http_connection.cache_stats cache
;;

let exercise_raw_stream_cache
      ?http_version
      ?status
      ?response_headers
      ?encode_body
      ?keep_connection
      ?(response_body = "ok")
      ()
  =
  with_raw_one_dispatch_server
    ?http_version
    ?status
    ?response_headers
    ?encode_body
    ?keep_connection
    ~response_body
  @@ fun ~sw ~net ~clock:_ ~mono_clock ~url ->
  let cache = Http_connection.create_cache ~sw ~mono_clock () in
  let post () =
    Http_client.with_post_stream
      ~cache
      ~net
      ~url
      ~headers:[]
      ~body:"{}"
      ~f:(fun ~pre_header_elapsed_s:_ reader -> Eio.Buf_read.take_all reader)
      ()
  in
  let first = post () in
  let second = post () in
  first, second, Http_connection.cache_stats cache
;;

let expect_stream_ok label = function
  | Ok body -> Alcotest.(check string) (label ^ " body") "ok" body
  | Error _ -> Alcotest.fail (label ^ " expected streamed 200 response")
;;

let test_stream_response_cache_eligibility () =
  let close_headers length =
    [ Printf.sprintf "Content-Length: %d" length; "Connection: close" ]
  in
  let (close_first, close_second, close_stats), close_posts =
    exercise_raw_stream_cache ~response_headers:close_headers ()
  in
  expect_stream_ok "connection-close first" close_first;
  expect_stream_ok "connection-close second" close_second;
  Alcotest.(check int) "connection-close POSTs" 2 close_posts;
  Alcotest.(check int) "connection-close creates fresh" 2 close_stats.create_count_total;
  Alcotest.(check int) "connection-close never reuses" 0 close_stats.reuse_count_total;
  Alcotest.(check int) "connection-close never parks" 0 close_stats.total_idle;
  let (unframed_first, unframed_second, unframed_stats), unframed_posts =
    exercise_raw_stream_cache ~response_headers:(fun _ -> []) ()
  in
  expect_stream_ok "unframed first" unframed_first;
  expect_stream_ok "unframed second" unframed_second;
  Alcotest.(check int) "unframed POSTs" 2 unframed_posts;
  Alcotest.(check int) "unframed creates fresh" 2 unframed_stats.create_count_total;
  Alcotest.(check int) "unframed never reuses" 0 unframed_stats.reuse_count_total;
  Alcotest.(check int) "unframed never parks" 0 unframed_stats.total_idle;
  let (http10_first, http10_second, http10_stats), http10_posts =
    exercise_raw_stream_cache ~http_version:"HTTP/1.0" ()
  in
  expect_stream_ok "HTTP/1.0 first" http10_first;
  expect_stream_ok "HTTP/1.0 second" http10_second;
  Alcotest.(check int) "HTTP/1.0 POSTs" 2 http10_posts;
  Alcotest.(check int) "HTTP/1.0 creates fresh" 2 http10_stats.create_count_total;
  Alcotest.(check int) "HTTP/1.0 never reuses" 0 http10_stats.reuse_count_total;
  Alcotest.(check int) "HTTP/1.0 never parks" 0 http10_stats.total_idle;
  let upgrade_headers length =
    [ Printf.sprintf "Content-Length: %d" length
    ; "Connection: upgrade"
    ; "Upgrade: websocket"
    ]
  in
  let (upgrade_first, upgrade_second, upgrade_stats), upgrade_posts =
    exercise_raw_stream_cache ~response_headers:upgrade_headers ()
  in
  expect_stream_ok "Upgrade first" upgrade_first;
  expect_stream_ok "Upgrade second" upgrade_second;
  Alcotest.(check int) "Upgrade POSTs" 2 upgrade_posts;
  Alcotest.(check int) "Upgrade creates fresh" 2 upgrade_stats.create_count_total;
  Alcotest.(check int) "Upgrade never reuses" 0 upgrade_stats.reuse_count_total;
  Alcotest.(check int) "Upgrade never parks" 0 upgrade_stats.total_idle;
  let truncated_length_headers length =
    [ Printf.sprintf "Content-Length: %d" (length + 3) ]
  in
  let (fixed_first, fixed_second, fixed_stats), fixed_posts =
    exercise_raw_stream_cache ~response_headers:truncated_length_headers ()
  in
  expect_stream_ok "truncated content-length first" fixed_first;
  expect_stream_ok "truncated content-length second" fixed_second;
  Alcotest.(check int) "truncated content-length POSTs" 2 fixed_posts;
  Alcotest.(check int)
    "truncated content-length creates fresh"
    2
    fixed_stats.create_count_total;
  Alcotest.(check int)
    "truncated content-length never reuses"
    0
    fixed_stats.reuse_count_total;
  Alcotest.(check int) "truncated content-length never parks" 0 fixed_stats.total_idle;
  Alcotest.(check int)
    "truncated content-length closes as transport ended"
    2
    fixed_stats.closed_total.transport_ended;
  let truncated_chunked_headers _ = [ "Transfer-Encoding: chunked" ] in
  let encode_truncated_chunk body = Printf.sprintf "5\r\n%s" body in
  let (chunked_first, chunked_second, chunked_stats), chunked_posts =
    exercise_raw_stream_cache
      ~response_headers:truncated_chunked_headers
      ~encode_body:encode_truncated_chunk
      ()
  in
  expect_stream_ok "truncated chunked first" chunked_first;
  expect_stream_ok "truncated chunked second" chunked_second;
  Alcotest.(check int) "truncated chunked POSTs" 2 chunked_posts;
  Alcotest.(check int)
    "truncated chunked creates fresh"
    2
    chunked_stats.create_count_total;
  Alcotest.(check int) "truncated chunked never reuses" 0 chunked_stats.reuse_count_total;
  Alcotest.(check int) "truncated chunked never parks" 0 chunked_stats.total_idle;
  let final_chunked_headers _ = [ "Transfer-Encoding: chunked" ] in
  let encode_final_chunk body =
    Printf.sprintf "%x\r\n%s\r\n0\r\n\r\n" (String.length body) body
  in
  let (final_first, final_second, final_stats), final_posts =
    exercise_raw_stream_cache
      ~response_headers:final_chunked_headers
      ~encode_body:encode_final_chunk
      ~keep_connection:true
      ()
  in
  expect_stream_ok "final chunked first" final_first;
  expect_stream_ok "final chunked second" final_second;
  Alcotest.(check int) "final chunked POSTs" 2 final_posts;
  Alcotest.(check int) "final chunked creates once" 1 final_stats.create_count_total;
  Alcotest.(check int) "final chunked reuses once" 1 final_stats.reuse_count_total;
  Alcotest.(check int) "final chunked remains parked" 1 final_stats.total_idle
;;

let expect_raw_ok label = function
  | Ok response ->
    Alcotest.(check int) (label ^ " status") 200 response.Http_client.status;
    Alcotest.(check string) (label ^ " body") "ok" response.body
  | Error _ -> Alcotest.fail (label ^ " expected raw 200 response")
;;

(* The peer closes before the five bytes its header promised. The status
   line arrived, so each request fails as a response whose body was cut. *)
let test_one_dispatch_fails_on_a_body_cut_short () =
  let (first, second, stats), _posts =
    exercise_raw_one_dispatch_cache
      ~response_headers:(fun _ -> [ "Content-Length: 5" ])
      ~keep_connection:false
      ()
  in
  let expect_cut label = function
    | Error
        (Http_client.Response_received_error
          { status = 200
          ; error = Http_error.NetworkError { kind = Http_error.End_of_file; _ }
          }) -> ()
    | Ok _ | Error _ -> Alcotest.fail (label ^ " expected a response whose body was cut")
  in
  expect_cut "first" first;
  expect_cut "second" second;
  Alcotest.(check int) "nothing parked" 0 stats.Http_connection.total_idle;
  Alcotest.(check int) "each request opened a connection" 2 stats.create_count_total;
  Alcotest.(check int) "both closed as failed requests" 2 stats.closed_total.request_failed
;;

(* The stream and one-dispatch paths read past interim answers as [get_sync]
   does. *)
let test_post_reads_past_interim_answers () =
  with_cache_switch
  @@ fun ~sw ~env ~cache ->
  let net = env#net in
  let url, _ = start_raw_server ~sw ~net interim_then_final in
  (match
     Http_client.with_post_stream ~cache ~net ~url ~headers:[] ~body:"{}"
       ~f:(fun ~pre_header_elapsed_s:_ reader -> Eio.Buf_read.take_all reader)
       ()
   with
   | Ok body -> Alcotest.(check string) "stream body" "ok" body
   | Error _ -> Alcotest.fail "stream: the interim answer was read as the response");
  expect_raw_ok
    "one dispatch"
    (Http_client.post_sync_once ~cache ~net ~url ~headers:[] ~body:"{}" ())
;;

(* A refusal read to its end on a persistent connection is parked like an
   answer (RFC-0492 §3.2), and the second refusal reuses it. *)
let test_stream_refusal_read_to_its_end_is_parked () =
  let (first, second, stats), posts =
    exercise_raw_stream_cache ~status:"429 Too Many Requests" ~keep_connection:true ()
  in
  let expect_refusal label = function
    | Error (Http_error.HttpError { code = 429; _ }) -> ()
    | Ok _ | Error _ -> Alcotest.fail (label ^ " expected the 429 refusal")
  in
  expect_refusal "first" first;
  expect_refusal "second" second;
  Alcotest.(check int) "refusal POSTs" 2 posts;
  Alcotest.(check int) "one connection opened" 1 stats.Http_connection.create_count_total;
  Alcotest.(check int) "reused once" 1 stats.reuse_count_total;
  Alcotest.(check int) "parked after the second refusal" 1 stats.total_idle
;;

let test_one_dispatch_stale_cache_has_no_hidden_retry () =
  let (first, second, stats), posts = exercise_raw_one_dispatch_cache () in
  expect_raw_ok "stale setup" first;
  (* A parked connection the peer closed fails as a network error, the way a
     fresh connection's close does (RFC-0492 §3.3). *)
  (match second with
   | Error (Http_client.Dispatch_started_error (Http_error.NetworkError _)) -> ()
   | Ok _ | Error _ ->
     Alcotest.fail "stale cached connection was retried or misclassified");
  Alcotest.(check int) "stale server sees one POST" 1 posts;
  Alcotest.(check int) "stale cache creates once" 1 stats.Http_connection.create_count_total;
  Alcotest.(check int) "stale cache attempts once" 1 stats.reuse_count_total;
  Alcotest.(check int) "failed stale connection is not parked" 0 stats.total_idle;
  (* RFC-0492 §6 test 1(가): a request this small leaves in one write, which the
     kernel takes. The reset shows on the read, so the request may have been
     delivered. *)
  Alcotest.(check int) "a failed read is a failed request" 1 stats.closed_total.request_failed;
  Alcotest.(check int)
    "and not a request that was not delivered"
    0
    stats.closed_total.request_not_delivered
;;

let test_one_dispatch_connection_close_and_final_chunked () =
  let close_headers length =
    [ Printf.sprintf "Content-Length: %d" length; "Connection: close" ]
  in
  let (close_first, close_second, close_stats), close_posts =
    exercise_raw_one_dispatch_cache ~response_headers:close_headers ()
  in
  expect_raw_ok "connection-close first" close_first;
  expect_raw_ok "connection-close second" close_second;
  Alcotest.(check int) "connection-close POSTs" 2 close_posts;
  Alcotest.(check int) "connection-close creates fresh" 2 close_stats.create_count_total;
  Alcotest.(check int) "connection-close never reuses" 0 close_stats.reuse_count_total;
  Alcotest.(check int) "connection-close never parks" 0 close_stats.total_idle;
  let chunked_headers _ = [ "Transfer-Encoding: chunked" ] in
  let encode_chunked body =
    Printf.sprintf "%x\r\n%s\r\n0\r\n\r\n" (String.length body) body
  in
  let (chunked_first, chunked_second, chunked_stats), chunked_posts =
    exercise_raw_one_dispatch_cache
      ~response_headers:chunked_headers
      ~encode_body:encode_chunked
      ~keep_connection:true
      ()
  in
  expect_raw_ok "final-chunked first" chunked_first;
  expect_raw_ok "final-chunked second" chunked_second;
  Alcotest.(check int) "final-chunked POSTs" 2 chunked_posts;
  Alcotest.(check int) "final-chunked creates once" 1 chunked_stats.create_count_total;
  Alcotest.(check int) "final-chunked reuses once" 1 chunked_stats.reuse_count_total;
  Alcotest.(check int) "final-chunked remains parked" 1 chunked_stats.total_idle
;;

let test_one_dispatch_ambiguous_framing_quarantines_connection () =
  let cases =
    [ ( "Content-Length plus Transfer-Encoding"
      , fun length ->
          [ Printf.sprintf "Content-Length: %d" length; "Transfer-Encoding: identity" ] )
    ; ( "conflicting Content-Length"
      , fun length ->
          [ Printf.sprintf "Content-Length: %d" (length + 1)
          ; Printf.sprintf "Content-Length: %d" length
          ] )
    ; ("invalid Content-Length", fun _ -> [ "Content-Length: invalid" ])
    ; ("non-final chunked", fun _ -> [ "Transfer-Encoding: chunked, gzip" ])
    ; ("malformed chunked", fun _ -> [ "Transfer-Encoding: gzip,,chunked" ])
    ]
  in
  List.iter
    (fun (label, response_headers) ->
       let (first, second, stats), posts =
         exercise_raw_one_dispatch_cache ~response_headers ()
       in
       expect_raw_ok (label ^ " first") first;
       expect_raw_ok (label ^ " second") second;
       Alcotest.(check int) (label ^ " POSTs") 2 posts;
       Alcotest.(check int) (label ^ " creates fresh") 2 stats.create_count_total;
       Alcotest.(check int) (label ^ " never reuses") 0 stats.reuse_count_total;
       Alcotest.(check int) (label ^ " never parks") 0 stats.total_idle)
    cases
;;

let test_one_dispatch_http_1_0_and_upgrade_semantics () =
  let (http10_first, http10_second, http10_stats), http10_posts =
    exercise_raw_one_dispatch_cache ~http_version:"HTTP/1.0" ()
  in
  expect_raw_ok "HTTP/1.0 first" http10_first;
  expect_raw_ok "HTTP/1.0 second" http10_second;
  Alcotest.(check int) "HTTP/1.0 POSTs" 2 http10_posts;
  Alcotest.(check int) "HTTP/1.0 creates fresh" 2 http10_stats.create_count_total;
  Alcotest.(check int) "HTTP/1.0 never reuses" 0 http10_stats.reuse_count_total;
  Alcotest.(check int) "HTTP/1.0 never parks" 0 http10_stats.total_idle;
  let upgrade_headers length =
    [ Printf.sprintf "Content-Length: %d" length
    ; "Connection: upgrade"
    ; "Upgrade: websocket"
    ]
  in
  let (upgrade_first, upgrade_second, upgrade_stats), upgrade_posts =
    exercise_raw_one_dispatch_cache ~response_headers:upgrade_headers ()
  in
  expect_raw_ok "Upgrade 200 first" upgrade_first;
  expect_raw_ok "Upgrade 200 second" upgrade_second;
  Alcotest.(check int) "Upgrade POSTs" 2 upgrade_posts;
  Alcotest.(check int) "Upgrade creates fresh" 2 upgrade_stats.create_count_total;
  Alcotest.(check int) "Upgrade never reuses" 0 upgrade_stats.reuse_count_total;
  Alcotest.(check int) "Upgrade never parks" 0 upgrade_stats.total_idle;
  let switching_headers _ = [ "Connection: upgrade"; "Upgrade: websocket" ] in
  let (switch_first, switch_second, switch_stats), switch_posts =
    exercise_raw_one_dispatch_cache
      ~status:"101 Switching Protocols"
      ~response_headers:switching_headers
      ~response_body:""
      ()
  in
  let expect_response_received_101 label = function
    | Ok (response : Http_client.raw_sync_response) ->
      Alcotest.(check int) (label ^ " status") 101 response.status
    | Error _ -> Alcotest.fail (label ^ ": expected typed response-received result")
  in
  expect_response_received_101 "101 first" switch_first;
  expect_response_received_101 "101 second" switch_second;
  Alcotest.(check int) "101 POSTs" 2 switch_posts;
  Alcotest.(check int) "101 creates fresh" 2 switch_stats.create_count_total;
  Alcotest.(check int) "101 never reuses" 0 switch_stats.reuse_count_total;
  Alcotest.(check int) "101 never parks" 0 switch_stats.total_idle
;;

(* A refusing status line whose body never arrives: the status and its
   Retry-After are the provider's answer, so the total deadline ends the wait
   for the body with that answer and an empty body, not with a timeout that
   says the provider was silent. The connection, with the unread body on it,
   is released and never parked. *)
let refusal_retry_after_s = 60

let test_one_dispatch_refusal_whose_body_never_arrives_is_still_the_refusal () =
  let body_timeout_s = 0.3 in
  let (outcome, stats, elapsed), posts =
    with_raw_one_dispatch_server
      ~status:"429 Too Many Requests"
      ~response_headers:(fun _ ->
        [ "Content-Length: 64"; Printf.sprintf "Retry-After: %d" refusal_retry_after_s ])
      ~keep_connection:true
      ~response_body:""
    @@ fun ~sw ~net ~clock ~mono_clock ~url ->
    let cache = Http_connection.create_cache ~sw ~mono_clock () in
    let started = Eio.Time.now clock in
    let outcome =
      Http_client.post_sync_once_with_evidence
        ~cache
        ~clock
        ~net
        ~url
        ~headers:[ "Content-Type", "application/json"; "Content-Length", "2" ]
        ~body:"{}"
        ~body_timeout_s
        ()
    in
    outcome, Http_connection.cache_stats cache, Eio.Time.now clock -. started
  in
  (match outcome with
   | Ok (receipt : Http_client.sync_transport_receipt) ->
     let response = receipt.response in
     Alcotest.(check int) "the status the peer sent" 429 response.status;
     Alcotest.(check string) "no body arrived, none is reported" "" response.body;
     (match receipt.body_receipt with
      | Http_error.Not_received_in_window -> ()
      | Http_error.Received _ | Http_error.Received_not_json _ ->
        Alcotest.fail "a body outside the caller window was reported as received");
     Alcotest.(check (option (float 0.001)))
       "the Retry-After the peer sent is kept"
       (Some (float_of_int refusal_retry_after_s))
       response.retry_after_header
   | Error _ -> Alcotest.fail "a refusal whose body never came was reported as something else");
  if elapsed < body_timeout_s
  then Alcotest.failf "returned at %.2fs, before the %.1fs body deadline" elapsed body_timeout_s;
  Alcotest.(check int) "refusal POSTs" 1 posts;
  Alcotest.(check int) "refusal creates once" 1 stats.create_count_total;
  Alcotest.(check int) "refusal never parks" 0 stats.total_idle;
  Alcotest.(check int) "refusal closes as an unread body" 1 stats.closed_total.body_not_drained
;;

let test_one_dispatch_body_timeout_covers_response_headers () =
  let (outcome, stats), posts =
    with_raw_one_dispatch_server
      ~before_response:(fun ~clock ~request_index:_ -> Eio.Time.sleep clock 0.25)
      ~response_body:"ok"
    @@ fun ~sw ~net ~clock ~mono_clock ~url ->
    let cache = Http_connection.create_cache ~sw ~mono_clock () in
    let outcome =
      Http_client.post_sync_once
        ~cache
        ~clock
        ~net
        ~url
        ~headers:[ "Content-Type", "application/json"; "Content-Length", "2" ]
        ~body:"{}"
        ~body_timeout_s:0.05
        ()
    in
    outcome, Http_connection.cache_stats cache
  in
  (match outcome with
   | Error
       (Http_client.Dispatch_started_error
          (Http_error.TimeoutError { phase = Http_error.Wall_clock; _ })) -> ()
   | Ok _ -> Alcotest.fail "header stall: expected total body-timeout failure"
   | Error _ -> Alcotest.fail "header stall: timeout was reclassified");
  Alcotest.(check int) "header stall POSTs" 1 posts;
  Alcotest.(check int) "header stall creates once" 1 stats.create_count_total;
  Alcotest.(check int) "header stall never reuses" 0 stats.reuse_count_total;
  Alcotest.(check int) "header stall never parks" 0 stats.total_idle
;;

let test_one_dispatch_caller_cancellation_identity_and_cache () =
  let exception Caller_cancelled in
  let observation_events = ref [] in
  let observation = Http_request_observer.create (fun event ->
    observation_events := event :: !observation_events; Ok ()) in
  let request_seen, notify_request_seen = Eio.Promise.create () in
  let (outcome, after_cancel, fresh, after_fresh), posts =
    with_raw_one_dispatch_server
      ~on_request:(fun ~request_index ->
        if request_index = 1 then resolve_once request_seen notify_request_seen)
      ~before_response:(fun ~clock ~request_index ->
        if request_index = 1 then Eio.Time.sleep clock 0.25)
      ~response_body:"ok"
    @@ fun ~sw ~net ~clock ~mono_clock ~url ->
    let cache = Http_connection.create_cache ~sw ~mono_clock () in
    let post () =
      Http_client.post_sync_once
        ~cache
        ~net
        ~url
        ~headers:[ "Content-Type", "application/json"; "Content-Length", "2" ]
        ~body:"{}"
        ()
    in
    let cancel_context, notify_cancel_context = Eio.Promise.create () in
    let client_outcome, notify_client_outcome = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      let outcome =
        try
          `Returned
            (Eio.Cancel.sub
             @@ fun context ->
             Eio.Promise.resolve notify_cancel_context context;
             Http_request_observer.with_observer observation post)
        with
        | Eio.Cancel.Cancelled Caller_cancelled -> `Cancelled
        | _ -> `Wrong_exception
      in
      Eio.Promise.resolve notify_client_outcome outcome);
    let context = await_promise ~clock ~label:"cancel context" cancel_context in
    await_promise ~clock ~label:"first request dispatch" request_seen;
    Eio.Cancel.cancel context Caller_cancelled;
    let outcome = await_promise ~clock ~label:"cancelled client outcome" client_outcome in
    let after_cancel = Http_connection.cache_stats cache in
    let fresh = post () in
    outcome, after_cancel, fresh, Http_connection.cache_stats cache
  in
  (match outcome with
   | `Cancelled -> ()
   | `Returned (Ok _) -> Alcotest.fail "caller cancellation returned success"
   | `Returned (Error _) ->
     Alcotest.fail "caller cancellation was reclassified as transport/timeout error"
   | `Wrong_exception -> Alcotest.fail "caller cancellation lost exception identity");
  (match List.rev_map (fun (event : Http_request_observer.event) -> event.phase) !observation_events with
   | [Client_entered _;Dispatch_entered;Client_finished Cancelled] -> ()
   | _ -> Alcotest.fail "observed cancellation lost its actual call or became a returned result");
  Alcotest.(check int)
    "caller cancellation creates once"
    1
    after_cancel.create_count_total;
  Alcotest.(check int) "caller cancellation never reuses" 0 after_cancel.reuse_count_total;
  Alcotest.(check int) "caller cancellation never parks" 0 after_cancel.total_idle;
  expect_raw_ok "fresh request after caller cancellation" fresh;
  Alcotest.(check int) "caller cancellation plus fresh POSTs" 2 posts;
  Alcotest.(check int)
    "fresh request creates a new connection"
    2
    after_fresh.create_count_total;
  Alcotest.(check int)
    "cancelled connection was not reused"
    0
    after_fresh.reuse_count_total
;;

let test_post_observation_matches_actual_native_calls () =
  let module Observe = Http_request_observer in
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    let bodies = ref [] and events = ref [] in
    let url = start_mock_server ~sw ~net:env#net ~capture_bodies:bodies "complete" in
    let observer = Observe.create (fun event -> events := event :: !events; Ok ()) in
    Observe.with_observer observer (fun () ->
      (match Http_client.post_sync ~sw ~net:env#net ~url ~headers:[] ~body:"sync" () with
       | Ok response -> Alcotest.(check string) "sync body retained" "complete" response.body
       | Error _ -> Alcotest.fail "observed sync failed");
      (match Http_client.post_sync_once ~net:env#net ~url ~headers:[] ~body:"once" () with
       | Ok response -> Alcotest.(check string) "one dispatch body retained" "complete" response.body
       | Error _ -> Alcotest.fail "observed one-dispatch sync failed");
      (match Http_client.with_post_stream ~net:env#net ~url ~headers:[] ~body:"stream"
          ~f:(fun ~pre_header_elapsed_s:_ reader -> Eio.Buf_read.take_all reader) () with
       | Ok response -> Alcotest.(check string) "stream body retained" "complete" response
       | Error _ -> Alcotest.fail "observed stream failed"));
    let events = List.rev !events in
    let entered = List.filter_map (fun (event : Observe.event) -> match event.phase with
      | Client_entered {body_bytes;body_sha256;_} -> Some (event.call_id,body_bytes,body_sha256)
      | Dispatch_entered | Response_headers_received _ | Client_finished _ -> None) events in
    Alcotest.(check int) "each actual server request has one native call" (List.length !bodies) (List.length entered);
    List.iter2 (fun (_,bytes,digest) body ->
      Alcotest.(check int) "metadata measures the received body" (String.length body) bytes;
      Alcotest.(check string) "metadata hashes the received body"
        Agent_core_sha256.(digest_string body |> to_hex) digest) entered (List.rev !bodies);
    List.iter (fun (id,_,_) ->
      let phases = List.filter_map (fun (event : Observe.event) ->
        if event.call_id=id then Some event.phase else None) events in
      match phases with
      | [Client_entered _;Dispatch_entered;Response_headers_received {status=200};Client_finished Returned_ok] -> ()
      | _ -> Alcotest.fail "native request lost its dispatch/header/return identity") entered;
    Alcotest.(check int) "complete observer coverage" 0 (Observe.delivery_failure_count observer);
    let refused = start_mock_server ~sw ~net:env#net ~status:`Bad_request "refused" in
    let refusal_events = ref [] in
    let refusal_observer = Observe.create (fun event -> refusal_events := event :: !refusal_events; Ok ()) in
    (match Observe.with_observer refusal_observer (fun () ->
        Http_client.with_post_stream ~net:env#net ~url:refused ~headers:[] ~body:"refusal"
          ~f:(fun ~pre_header_elapsed_s:_ _ -> Alcotest.fail "refusal entered the stream body") ()) with
     | Error (Http_error.HttpError {code=400;_}) -> ()
     | Ok _ | Error _ -> Alcotest.fail "observation changed the HTTP refusal");
    (match List.rev_map (fun (event : Observe.event) -> event.phase) !refusal_events with
     | [Client_entered _;Dispatch_entered;Response_headers_received {status=400};Client_finished Returned_error] -> ()
     | _ -> Alcotest.fail "refusal was not retained as actual headers plus failed client return");
    let rejected_metadata = ref None in
    let failing = Observe.create (fun (event : Observe.event) -> match event.phase with
      | Client_entered {tool_inventory;request_components;_} ->
          rejected_metadata := Some (tool_inventory,request_components); Error ()
      | Response_headers_received _ -> failwith "synthetic observer store unavailable"
      | Dispatch_entered | Client_finished _ -> Ok ()) in
    (match Observe.with_observer failing (fun () ->
        Observe.with_request_metadata ~body:"observer-failure"
          ~metadata:(fun () -> failwith "synthetic request metadata unavailable") (fun () ->
        Http_client.with_post_stream ~net:env#net ~url ~headers:[] ~body:"observer-failure"
          ~f:(fun ~pre_header_elapsed_s:_ reader -> Eio.Buf_read.take_all reader) ())) with
     | Ok response -> Alcotest.(check string) "observer failure did not rewrite response" "complete" response
     | Error _ -> Alcotest.fail "diagnostic observer failure blocked HTTP");
    Alcotest.(check int) "both unavailable deliveries are explicit" 2 (Observe.delivery_failure_count failing);
    (match !rejected_metadata with Some (Some Tools_unavailable,Some Components_unavailable) -> ()
     | _ -> Alcotest.fail "failed request metadata was converted to an empty observation");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let test_post_observers_are_owned_across_concurrent_fibers () =
  let module Observe = Http_request_observer in
  Eio_main.run @@ fun env ->
  try Eio.Switch.run @@ fun sw ->
    let url = start_mock_server ~sw ~net:env#net "observed" in
    let outer_events = ref [] and inner_events = ref [] in
    let make events = Observe.create (fun event -> events := event :: !events; Ok ()) in
    let outer = make outer_events and inner = make inner_events in
    let post body = match Http_client.with_post_stream ~net:env#net ~url ~headers:[] ~body
        ~f:(fun ~pre_header_elapsed_s:_ reader -> Eio.Buf_read.take_all reader) () with
      | Ok _ -> () | Error _ -> Alcotest.fail "concurrent observed POST failed" in
    let module Counts = Observe.Dispatch_counts in
    let all = Counts.create () and nested = Counts.create () and receiver = Counts.create () in
    let transferred = Observe.with_dispatch_counter all (fun () ->
      Observe.with_observer outer (fun () ->
        Observe.with_request_metadata ~body:"outer-first"
          ~metadata:(fun () -> {tool_inventory=No_tools_member;components=Components_unavailable}) (fun () ->
        Eio.Fiber.both (fun () -> post "outer-first")
          (fun () -> Observe.with_dispatch_counter nested (fun () ->
            Observe.with_observer inner (fun () -> post "inner"))));
        post "outer-second");
      Observe.with_dispatch_counter nested (fun () -> Observe.with_dispatch_counter nested (fun () ->
        Observe.capture (fun () ->
          Observe.with_request_metadata ~body:"unbound"
            ~metadata:(fun () -> Alcotest.fail "count-only HTTP evaluated request metadata")
            (fun () -> post "unbound"))))) in
    let receiver_events = ref [] in
    Observe.with_observer (make receiver_events) (fun () ->
      Observe.with_dispatch_counter receiver transferred);
    Alcotest.(check int) "count-only handoff keeps the receiving actor's diagnostics out"
      0 (List.length !receiver_events);
    let phases count =
      let s = Counts.snapshot count in s.dispatched, s.response_headers_received
    in
    Alcotest.(check (pair int int)) "original counter follows every POST" (4, 4) (phases all);
    Alcotest.(check (pair int int)) "nested counter sees each owned POST once" (2, 2) (phases nested);
    Alcotest.(check (pair int int)) "actor work keeps its captured owner" (0, 0) (phases receiver);
    let hashes events = List.filter_map (fun (event : Observe.event) -> match event.phase with
      | Client_entered {body_sha256;_} -> Some body_sha256
      | Dispatch_entered | Response_headers_received _ | Client_finished _ -> None) (List.rev !events) in
    let sha body = Agent_core_sha256.(digest_string body |> to_hex) in
    Alcotest.(check (list string)) "outer ownership survives concurrent nested binding"
      (List.map sha ["outer-first";"outer-second"]) (hashes outer_events);
    Alcotest.(check (list string)) "nested owner receives only its request" [sha "inner"] (hashes inner_events);
    let inventories events = List.filter_map (fun (event : Observe.event) -> match event.phase with
      | Client_entered {tool_inventory;_} -> Some tool_inventory
      | Dispatch_entered | Response_headers_received _ | Client_finished _ -> None) (List.rev !events) in
    (match inventories outer_events,inventories inner_events with
     | [Some No_tools_member;None],[None] -> ()
     | _ -> Alcotest.fail "Tool metadata escaped its exact body or request scope");
    let components events = List.filter_map (fun (event : Observe.event) -> match event.phase with
      | Client_entered {request_components;_} -> Some request_components
      | Dispatch_entered | Response_headers_received _ | Client_finished _ -> None) (List.rev !events) in
    (match components outer_events,components inner_events with
     | [Some Components_unavailable;None],[None] -> ()
     | _ -> Alcotest.fail "component metadata escaped its exact body or request scope");
    Eio.Switch.fail sw Exit
  with Exit -> ()
;;

let () =
  Alcotest.run
    "HTTP Client Connection Cache"
    [ ( "request observation"
      , [ Alcotest.test_case "actual POST metadata, refusal and observer failure" `Quick
            test_post_observation_matches_actual_native_calls
        ; Alcotest.test_case "concurrent and nested observer ownership" `Quick
            test_post_observers_are_owned_across_concurrent_fibers ] )
    ; ( "reuse"
      , [ Alcotest.test_case
            "sync connection reused"
            `Quick
            test_complete_reuses_connection
        ; Alcotest.test_case
            "per-host cap closes excess"
            `Quick
            test_per_host_cap_closes_excess
        ] )
    ; ( "lifecycle"
      , [ Alcotest.test_case
            "eviction fiber closes idle"
            `Quick
            test_eviction_fiber_closes_idle
        ; Alcotest.test_case
            "checkout skips a connection idle past the TTL"
            `Quick
            test_checkout_skips_a_connection_idle_past_the_ttl
        ; Alcotest.test_case
            "cache switch releases idle connection"
            `Quick
            test_cache_switch_releases_idle_connection
        ; Alcotest.test_case
            "one-shot closes after response"
            `Quick
            test_one_shot_get_closes_after_response
        ; Alcotest.test_case
            "one-shot timeout closes connection"
            `Quick
            test_one_shot_get_timeout_closes_connection
        ] )
    ; ( "reuse verdict"
      , [ Alcotest.test_case "every body state and persistence" `Quick test_reuse_verdict_cases
        ; Alcotest.test_case "get_sync does not park a closing response" `Quick
            test_get_sync_does_not_park_a_closing_response
        ; Alcotest.test_case "get_sync closes a failed request" `Quick
            test_get_sync_closes_a_failed_request
        ; Alcotest.test_case "get_sync on a connection the peer closed" `Quick
            test_get_sync_on_a_connection_the_peer_closed
        ; Alcotest.test_case "get_sync fails on a body cut short" `Quick
            test_get_sync_fails_on_a_body_the_peer_cut_short
        ; Alcotest.test_case "get_sync reads a body the close ends" `Quick
            test_get_sync_reads_a_body_the_close_ends
        ; Alcotest.test_case "sync without a cache on a peer that closes" `Quick
            test_sync_without_a_cache_on_a_peer_that_closes
        ; Alcotest.test_case "a reused connection the close ends counts as reused" `Quick
            test_a_reused_connection_the_close_ends_counts_as_reused
        ; Alcotest.test_case "get_sync reads past interim answers" `Quick
            test_get_sync_reads_past_interim_answers
        ; Alcotest.test_case "one dispatch fails on a body cut short" `Quick
            test_one_dispatch_fails_on_a_body_cut_short
        ; Alcotest.test_case "POST reads past interim answers" `Quick
            test_post_reads_past_interim_answers
        ; Alcotest.test_case "a stream refusal read to its end is parked" `Quick
            test_stream_refusal_read_to_its_end_is_parked
        ; Alcotest.test_case "get_sync reuses a persistent response" `Quick
            test_get_sync_reuses_a_persistent_response
        ] )
    ; ( "headers"
      , [ Alcotest.test_case
            "omits connection close"
            `Quick
            test_omits_connection_close_header
        ] )
    ; ( "stream"
      , [ Alcotest.test_case
            "reuses streaming connection"
            `Quick
            test_stream_reuses_connection
        ; Alcotest.test_case
            "cancellation closes connection"
            `Quick
            test_stream_cancellation_closes_connection
        ; Alcotest.test_case
            "typed error closes unconsumed connection"
            `Quick
            test_stream_typed_error_closes_unconsumed_connection
        ; Alcotest.test_case
            "connection-close stream is not parked"
            `Quick
            test_stream_connection_close_does_not_park
        ; Alcotest.test_case
            "cancelled after transport EOF raises the cancellation"
            `Quick
            test_stream_cancelled_after_transport_eof_raises_the_cancellation
        ; Alcotest.test_case
            "response cache eligibility"
            `Quick
            test_stream_response_cache_eligibility
        ] )
    ; ( "validation"
      , [ Alcotest.test_case
            "create_cache rejects invalid params"
            `Quick
            test_create_cache_rejects_invalid_params
        ] )
    ; ( "one-dispatch framing"
      , [ Alcotest.test_case
            "stale cache has no hidden retry"
            `Quick
            test_one_dispatch_stale_cache_has_no_hidden_retry
        ; Alcotest.test_case
            "connection-close and final chunked"
            `Quick
            test_one_dispatch_connection_close_and_final_chunked
        ; Alcotest.test_case
            "ambiguous framing quarantines connection"
            `Quick
            test_one_dispatch_ambiguous_framing_quarantines_connection
        ; Alcotest.test_case
            "HTTP/1.0 and Upgrade semantics"
            `Quick
            test_one_dispatch_http_1_0_and_upgrade_semantics
        ; Alcotest.test_case
            "body timeout covers response headers"
            `Quick
            test_one_dispatch_body_timeout_covers_response_headers
        ; Alcotest.test_case
            "a refusal whose body never arrives is still the refusal"
            `Quick
            test_one_dispatch_refusal_whose_body_never_arrives_is_still_the_refusal
        ; Alcotest.test_case
            "caller cancellation identity and cache"
            `Quick
            test_one_dispatch_caller_cancellation_identity_and_cache
        ] )
    ]
;;
