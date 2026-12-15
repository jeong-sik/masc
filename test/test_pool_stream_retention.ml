(* What a streaming request returns of a successful body. Under [Keep_body]
   the caller gets the whole body at the end as well as every chunk on the
   way; under [Discard_body] it gets the chunks and [()]: the reader keeps
   nothing, and its type gives it no way to return a body. No test here can
   see that no buffer is held. A refused request is read whole either way:
   its body is not in the stream's protocol. *)

module Pool = Masc_http_client.Pool

(* Several reads of Piaf's 16KB read buffer, so the body arrives in pieces. *)
let body_bytes = 64 * 1024

let streamed_body = String.init body_bytes (fun index -> Char.chr (Char.code 'a' + (index mod 26)))

let refusal_body = {|{"error":"refused"}|}

let start_server ~sw ~net =
  let listener = Eio.Net.listen ~sw ~backlog:8 net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let callback _ request body =
    match Cohttp.Request.resource request with
    | "/framing" ->
      let headers = Cohttp.Request.headers request in
      let header key = Option.value (Cohttp.Header.get headers key) ~default:"absent" in
      let data = Eio.Buf_read.(of_flow ~max_size:4096 body |> take_all) in
      Cohttp_eio.Server.respond_string ~status:`OK
        ~body:(String.concat "|" [ header "content-length"; header "transfer-encoding"; data ]) ()
    | "/refused" -> Cohttp_eio.Server.respond_string ~status:`Unauthorized ~body:refusal_body ()
    | _ -> Cohttp_eio.Server.respond_string ~status:`OK ~body:streamed_body ()
  in
  let server = Cohttp_eio.Server.make ~callback () in
  Eio.Fiber.fork_daemon ~sw (fun () -> Cohttp_eio.Server.run listener server ~on_error:raise);
  match Eio.Net.listening_addr listener with
  | `Tcp (_, port) -> Printf.sprintf "http://127.0.0.1:%d" port
  | `Unix _ -> Alcotest.fail "expected a TCP listener"

(* One stream against a fresh server and pool, with a fixture deadline outside
   every pool API. Returns the outcome and the bytes [on_chunk] received. *)
let stream ~retention path =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
      Eio.Switch.run (fun sw ->
        let base = start_server ~sw ~net:env#net in
        let pool = Pool.create ~sw ~env () in
        let chunks = Buffer.create body_bytes in
        let outcome =
          Pool.request_streaming pool ~retention ~clock:env#clock ~idle_timeout_sec:5.0
            ~method_:`GET ~url:(base ^ path) ~on_chunk:(Buffer.add_string chunks) ()
        in
        Pool.shutdown pool;
        outcome, Buffer.contents chunks)))

let test_bodyless_get_framing () =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn env#clock 10.0 (fun () ->
      Eio.Switch.run (fun sw ->
        let url = start_server ~sw ~net:env#net ^ "/framing" in
        let pool = Pool.create ~sw ~env () in
        let send ?headers ?body method_ =
          match Pool.request pool ?headers ?body ~method_ ~url () with
          | Ok response -> response.body
          | Error err -> Alcotest.fail (Pool.request_error_to_string err)
        in
        Alcotest.(check string) "GET without a body" "absent|absent|" (send `GET);
        Alcotest.(check string) "the caller can specify a length" "0|absent|"
          (send ~headers:[ "Content-Length", "0" ] `GET);
        Alcotest.(check string) "explicit payload keeps its length" "4|absent|data"
          (send ~body:"data" `POST);
        Alcotest.(check string) "GET after POST has no framing from the previous request"
          "absent|absent|" (send `GET);
        let stats = Pool.stats pool in
        Alcotest.(check int) "one pooled client serves the sequence" 1 stats.create_count_total;
        Alcotest.(check int) "the remaining requests reuse the client" 3 stats.reuse_count_total;
        Pool.shutdown pool)));
  match stream ~retention:Pool.Keep_body "/framing" with
  | Ok (Pool.Streamed { body; _ }), _ ->
    Alcotest.(check string) "streaming GET without a body" "absent|absent|" body
  | Ok (Pool.Buffered response), _ -> Alcotest.failf "refused with %d" response.status
  | Error error, _ -> Alcotest.fail (Pool.request_error_to_string error)

let test_keep_body_returns_the_whole_body () =
  match stream ~retention:Pool.Keep_body "/stream" with
  | Ok (Pool.Streamed { status; body; progress; _ }), chunks ->
    Alcotest.(check int) "status" 200 status;
    Alcotest.(check bool) "the whole body" true (String.equal streamed_body body);
    Alcotest.(check bool) "and every chunk on the way" true (String.equal streamed_body chunks);
    Alcotest.(check int) "every byte counted" body_bytes progress.bytes_received
  | Ok (Pool.Buffered response), _ -> Alcotest.failf "refused with %d" response.status
  | Error error, _ -> Alcotest.fail (Pool.request_error_to_string error)

let test_discard_body_hands_every_chunk_on () =
  match stream ~retention:Pool.Discard_body "/stream" with
  | Ok (Pool.Streamed { status; body = (); progress; _ }), chunks ->
    Alcotest.(check int) "status" 200 status;
    Alcotest.(check bool) "every chunk reached on_chunk" true (String.equal streamed_body chunks);
    Alcotest.(check int) "every byte counted" body_bytes progress.bytes_received
  | Ok (Pool.Buffered response), _ -> Alcotest.failf "refused with %d" response.status
  | Error error, _ -> Alcotest.fail (Pool.request_error_to_string error)

let test_a_refused_stream_is_read_whole_under_discard () =
  match stream ~retention:Pool.Discard_body "/refused" with
  | Ok (Pool.Buffered response), chunks ->
    Alcotest.(check int) "status" 401 response.status;
    Alcotest.(check string) "the refusal body" refusal_body response.body;
    Alcotest.(check string) "no chunk was handed on" "" chunks
  | Ok (Pool.Streamed _), _ -> Alcotest.fail "a 401 was streamed"
  | Error error, _ -> Alcotest.fail (Pool.request_error_to_string error)

let start_silent_header_server ~sw ~net =
  let listener =
    Eio.Net.listen ~sw ~backlog:8 net (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept_loop () =
      let _flow, _addr = Eio.Net.accept ~sw listener in
      accept_loop ()
    in
    accept_loop ());
  match Eio.Net.listening_addr listener with
  | `Tcp (_, port) -> Printf.sprintf "http://127.0.0.1:%d" port
  | `Unix _ -> Alcotest.fail "expected a TCP listener"

let test_streaming_header_timeout_fires_and_closes_socket () =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn env#clock 5.0 (fun () ->
      Eio.Switch.run (fun sw ->
        let base = start_silent_header_server ~sw ~net:env#net in
        let pool = Pool.create ~sw ~env () in
        let response_seen = ref false in
        let chunk_seen = ref false in
        (* 1. Explicit header_timeout_seconds bounds even infinite-idle streams *)
        let res1 =
          Pool.request_streaming pool ~retention:Pool.Discard_body
            ~clock:env#clock ~idle_timeout_sec:Float.infinity
            ~header_timeout_seconds:0.15 ~method_:`GET ~url:(base ^ "/hang")
            ~on_response:(fun ~status:_ ~headers:_ -> response_seen := true)
            ~on_chunk:(fun _ -> chunk_seen := true) ()
        in
        (match res1 with
         | Error (Pool.Timed_out { after_seconds }) ->
           Alcotest.(check bool) "timed out at explicit header bound" true
             (after_seconds >= 0.1 && after_seconds <= 0.25)
         | Error err ->
           Alcotest.failf "expected Timed_out, got %s"
             (Pool.request_error_to_string err)
         | Ok _ -> Alcotest.fail "expected timeout on silent server");
        Alcotest.(check bool) "on_response not called on header timeout" false
          !response_seen;
        Alcotest.(check bool) "on_chunk not called on header timeout" false
          !chunk_seen;
        let st1 = Pool.stats pool in
        Alcotest.(check int) "inflight cleaned up after header timeout" 0
          st1.total_inflight;
        Alcotest.(check int) "timed-out socket closed, not parked" 0
          st1.total_idle;
        (* 2. Omitting header_timeout_seconds defaults to Float.min idle_timeout_sec 30.0 *)
        let res2 =
          Pool.request_streaming pool ~retention:Pool.Discard_body
            ~clock:env#clock ~idle_timeout_sec:0.15 ~method_:`GET
            ~url:(base ^ "/hang-default")
            ~on_chunk:(fun _ -> chunk_seen := true) ()
        in
        (match res2 with
         | Error (Pool.Timed_out { after_seconds }) ->
           Alcotest.(check bool) "default header timeout uses min(idle, 30s)" true
             (after_seconds >= 0.1 && after_seconds <= 0.25)
         | Error err ->
           Alcotest.failf "expected default Timed_out, got %s"
             (Pool.request_error_to_string err)
         | Ok _ -> Alcotest.fail "expected default timeout on silent server");
        let st2 = Pool.stats pool in
        Alcotest.(check int) "inflight cleaned up after default header timeout" 0
          st2.total_inflight;
        Alcotest.(check int) "default timed-out socket closed, not parked" 0
          st2.total_idle;
        Pool.shutdown pool)))

let () =
  Alcotest.run "Pool stream retention"
    [ "real HTTP/1",
      [ Alcotest.test_case "bodyless GET omits payload headers" `Quick
          test_bodyless_get_framing
      ; Alcotest.test_case "Keep_body returns the whole body" `Quick
          test_keep_body_returns_the_whole_body
      ; Alcotest.test_case "Discard_body hands every chunk on" `Quick
          test_discard_body_hands_every_chunk_on
      ; Alcotest.test_case "a refused stream is read whole under Discard_body" `Quick
          test_a_refused_stream_is_read_whole_under_discard
      ; Alcotest.test_case "stalled response headers time out cleanly and close socket" `Quick
          test_streaming_header_timeout_fires_and_closes_socket
      ]
    ]
