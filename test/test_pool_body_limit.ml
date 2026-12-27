module Pool = Masc_http_client.Pool

let payload = "complete"
let limit = String.length payload

let with_runtime f () =
  Eio_main.run (fun env ->
    (* Same outer fixture deadline as the neighbouring actual pool tests. *)
    Eio.Time.with_timeout_exn env#clock 5.0 (fun () ->
      Eio.Switch.run (fun sw -> f env sw)))

(* Probe connections contain no HTTP. Completion is published after a real
   request's socket closes, so a refused body cannot leave a hidden client. *)
let start_server ~sw env respond =
  let listener = Eio.Net.listen ~sw ~backlog:8 env#net
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let completed = Eio.Stream.create 1 in
  let requests = ref 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept () =
      let handled = Eio.Switch.run (fun connection_sw ->
        let flow, _ = Eio.Net.accept ~sw:connection_sw listener in
        let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
        let handled = ref false in
        let rec headers () =
          if Eio.Buf_read.line reader <> "" then headers () in
        let rec request () =
          let _request_line = Eio.Buf_read.line reader in
          headers ();
          handled := true;
          incr requests;
          respond !requests flow;
          request () in
        (try request () with End_of_file -> ());
        !handled) in
      if handled then Eio.Stream.add completed ();
      accept () in
    accept ());
  let port = match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener" in
  Printf.sprintf "http://127.0.0.1:%d/body" port, completed, requests

let fixed_response ?(status = "200 OK") flow body =
  Eio.Flow.copy_string
    (Printf.sprintf "HTTP/1.1 %s\r\nContent-Length: %d\r\n\r\n%s"
       status (String.length body) body) flow

let require_response = function
  | Ok response -> response
  | Error error -> Alcotest.fail (Pool.request_error_to_string error)

let gzip_compress data =
  let length = String.length data in
  let input = De.bigstring_create De.io_buffer_size in
  let output = De.bigstring_create De.io_buffer_size in
  let window = De.Lz77.make_window ~bits:15 in
  let queue = De.Queue.create 0x1000 in
  let encoded = Buffer.create (max 64 (length / 4)) in
  let consumed = ref 0 in
  let refill buffer =
    let take = min (Bigstringaf.length buffer) (length - !consumed) in
    Bigstringaf.blit_from_string data ~src_off:!consumed buffer ~dst_off:0 ~len:take;
    consumed := !consumed + take;
    take
  in
  let flush buffer written =
    Buffer.add_string encoded (Bigstringaf.substring buffer ~off:0 ~len:written)
  in
  Gz.Higher.compress ~level:4 ~w:window ~q:queue ~refill ~flush ()
    (Gz.Higher.configuration Gz.Unix (fun () -> 0l))
    input output;
  Buffer.contents encoded

type oversized = Fixed | Chunked | Close_delimited

let test_oversized ?(status = 200) kind = with_runtime (fun env sw ->
  let oversized = payload ^ "!" in
  let url, completed, requests = start_server ~sw env (fun index flow ->
    if index > 1 then fixed_response flow payload
    else
      (* No body/end marker/EOF: refusal must precede whole-body completion. *)
      Eio.Flow.copy_string
        (match kind with
         | Fixed -> Printf.sprintf
             "HTTP/1.1 %d fixture\r\nContent-Length: %d\r\n\r\n"
             status (String.length oversized)
         | Chunked -> Printf.sprintf
             "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n%x\r\n%s\r\n"
             (String.length oversized) oversized
         | Close_delimited ->
             "HTTP/1.1 200 OK\r\nConnection: close\r\n\r\n" ^ oversized)
        flow) in
  let pool = Pool.create ~sw ~env () in
  (match Pool.request pool ~max_body_bytes:limit ~method_:`GET ~url () with
   | Ok _ -> Alcotest.fail "oversized response was returned as success"
   | Error (Pool.Body_limit_exceeded { status = refused_status; limit = refused_limit }) ->
     Alcotest.(check int) "receive refusal names the response status" status refused_status;
     Alcotest.(check int) "receive refusal names its bound" limit refused_limit
   | Error error ->
     Alcotest.failf "oversized response failed as something other than its limit: %s"
       (Pool.request_error_to_string error));
  Eio.Stream.take completed;
  Alcotest.(check int) "partial connection was not parked" 0
    (Pool.stats pool).total_idle;
  let response = Pool.request pool ~max_body_bytes:limit ~method_:`GET ~url ()
      |> require_response in
  Alcotest.(check string) "subsequent complete response" payload response.body;
  Alcotest.(check int) "a new connection replaces the refused one" 2
    (Pool.stats pool).create_count_total;
  Alcotest.(check int) "no hidden replay" 2 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

let test_complete_and_http_error = with_runtime (fun env sw ->
  let url, completed, requests = start_server ~sw env (fun index flow ->
    fixed_response ~status:(if index = 1 then "200 OK" else "503 Unavailable")
      flow payload) in
  let pool = Pool.create ~sw ~env () in
  List.iter (fun status ->
    let response = Pool.request pool ~max_body_bytes:limit ~method_:`GET ~url ()
        |> require_response in
    Alcotest.(check int) "original HTTP status" status response.status;
    Alcotest.(check string) "exact-bound body preserved" payload response.body)
    [200; 503];
  Alcotest.(check int) "complete connection remains reusable" 1
    (Pool.stats pool).reuse_count_total;
  Alcotest.(check int) "one request per response" 2 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

let test_unlimited_default = with_runtime (fun env sw ->
  let body = payload ^ "!" in
  let url, completed, _ = start_server ~sw env (fun _ flow -> fixed_response flow body) in
  let pool = Pool.create ~sw ~env () in
  let response = Pool.request pool ~method_:`GET ~url () |> require_response in
  Alcotest.(check string) "omitting the bound keeps the full response" body response.body;
  Pool.shutdown pool;
  Eio.Stream.take completed)

let test_cancellation_closes_partial_body ~observe = with_runtime (fun env sw ->
  let body_started, start_body = Eio.Promise.create () in
  let url, closed, _ = start_server ~sw env (fun _ flow ->
    Eio.Flow.copy_string
      (Printf.sprintf "HTTP/1.1 200 OK\r\nContent-Length: %d\r\n\r\nx" limit) flow;
    Eio.Promise.resolve start_body ()) in
  let pool = Pool.create ~sw ~env () in
  let received, publish = Eio.Promise.create () in
  let read () =
    if observe then
      Pool.request_with_completion pool ~completed:publish ~max_body_bytes:limit
        ~method_:`GET ~url ~headers:[] ()
    else Pool.request pool ~max_body_bytes:limit ~method_:`GET ~url ()
  in
  let request_scope, give_scope = Eio.Promise.create () in
  let cancelled = ref false in
  let exception Fixture_cancel in
  Eio.Fiber.both
    (fun () ->
      try
        Eio.Cancel.sub (fun context ->
          Eio.Promise.resolve give_scope context;
          try
            let _result = read () in
            Alcotest.fail "cancelled partial response became a result"
          with Eio.Cancel.Cancelled Fixture_cancel -> cancelled := true)
      with Eio.Cancel.Cancelled Fixture_cancel when !cancelled -> ())
    (fun () ->
      Eio.Promise.await body_started;
      Eio.Cancel.cancel (Eio.Promise.await request_scope) Fixture_cancel);
  Eio.Stream.take closed;
  Alcotest.(check bool) "caller cancellation propagated" true !cancelled;
  if observe then
    Alcotest.(check bool) "no receipt for a prefix" false (Eio.Promise.is_resolved received);
  Alcotest.(check int) "cancelled connection was closed" 0 (Pool.stats pool).total_idle;
  Alcotest.(check int) "no request remains in flight" 0 (Pool.stats pool).total_inflight;
  Pool.shutdown pool)

(* Arm the competing fiber first. Publishing a decoded body wakes it before
   the client-scope watcher can finish cancelling. The request itself must
   still be interrupted, even though its caller can now inspect the body. *)
let test_completion_under_cancellation ~cancel_parent = with_runtime (fun env sw ->
  let plain = String.make 512 'r' in
  let gz = gzip_compress plain in
  let url, closed, requests = start_server ~sw env (fun _ flow ->
    Eio.Flow.copy_string
      (Printf.sprintf
         "HTTP/1.1 202 Accepted\r\nContent-Encoding: gzip\r\nContent-Length: %d\r\n\r\n%s"
         (String.length gz) gz) flow) in
  let received, completed = Eio.Promise.create () in
  let exception Parent_cancel in
  Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
    let request () =
      match Masc_http_client.request_with_completion ~completed ~max_body_bytes:(String.length plain)
              ~method_:`GET ~url ~headers:[ "Accept-Encoding", "gzip" ] () with
      | Ok _ -> Alcotest.fail "request returned before its scope was cancelled"
      | Error error -> Alcotest.fail (Masc_http_client.failure_to_string error)
    in
    let parent_cancelled =
      try
        Eio.Cancel.sub (fun parent ->
          Eio.Fiber.first
            (fun () ->
              ignore (Eio.Promise.await received);
              if cancel_parent then Eio.Cancel.cancel parent Parent_cancel)
            request);
        false
      with Eio.Cancel.Cancelled Parent_cancel -> true
    in
    Alcotest.(check bool) "only direct parent cancellation escapes the race"
      cancel_parent parent_cancelled;
    (* Shutdown must not be what closes the cancelled request's socket. *)
    Eio.Stream.take closed;
    match Eio.Promise.peek received with
    | None -> Alcotest.fail "lost the completed response during watcher cleanup"
    | Some response ->
      Alcotest.(check int) "published HTTP status" 202 response.status;
      Alcotest.(check string) "published decoded body" plain response.body);
  Alcotest.(check int) "no replay" 1 !requests)

let test_stream_callback_rejection_closes_open_response = with_runtime (fun env sw ->
  let url, completed, requests = start_server ~sw env (fun index flow ->
    if index = 1 then
      (* The server does not send the terminating chunk. Only the callback
         rejection can end this request before the fixture deadline. *)
      Eio.Flow.copy_string
        "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nfirst\r\n" flow
    else fixed_response flow payload) in
  let pool = Pool.create ~sw ~env () in
  let saw_chunk = ref false in
  let exception Reject_stream in
  let rejected =
    try
      match Pool.request_streaming pool ~retention:Pool.Keep_body ~clock:env#clock
          ~idle_timeout_sec:30.0 ~method_:`GET ~url
          ~on_chunk:(fun _ -> saw_chunk := true; raise Reject_stream) () with
      | Error _ -> true
      | Ok _ -> false
    with
    | Eio.Cancel.Cancelled _ as exn -> raise exn
    | Eio.Time.Timeout as exn -> raise exn
    | _ -> true in
  Alcotest.(check bool) "the callback saw a chunk and stopped the open response" true
    (!saw_chunk && rejected);
  Eio.Stream.take completed;
  Alcotest.(check int) "the rejected client was not parked" 0 (Pool.stats pool).total_idle;
  Alcotest.(check int) "no rejected request remains in flight" 0 (Pool.stats pool).total_inflight;
  let response = Pool.request pool ~method_:`GET ~url () |> require_response in
  Alcotest.(check string) "a replacement connection can read the next response" payload response.body;
  Alcotest.(check int) "only the explicit requests reached the server" 2 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

(* An answer of length 0: [Content-Length: 0], and a 204, which has no body
   whatever its headers say. Piaf gives each an empty body whose chunk
   iterator does not return, so neither reader may walk it. The fixture
   deadline fails a read that waits. *)
let test_empty_bodies = with_runtime (fun env sw ->
  let answers =
    [ 200, "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n"
    ; 416, "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Length: 0\r\n\r\n"
    ; 204, "HTTP/1.1 204 No Content\r\n\r\n"
    ] in
  let url, completed, requests = start_server ~sw env (fun index flow ->
    Eio.Flow.copy_string (snd (List.nth answers (index - 1))) flow) in
  let pool = Pool.create ~sw ~env () in
  List.iter (fun (status, _) ->
    let response = Pool.request pool ~max_body_bytes:limit ~method_:`GET ~url ()
        |> require_response in
    Alcotest.(check int) "status" status response.status;
    Alcotest.(check string) "no body" "" response.body)
    answers;
  Alcotest.(check int) "one connection reads all three" 2
    (Pool.stats pool).reuse_count_total;
  Alcotest.(check int) "one request per answer" 3 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

(* A streaming request reads a failure status whole. With an empty body it
   ends with that status, not at the idle window. *)
let test_empty_failure_ends_a_stream = with_runtime (fun env sw ->
  let url, completed, requests = start_server ~sw env (fun _ flow ->
    Eio.Flow.copy_string
      "HTTP/1.1 429 Too Many Requests\r\nContent-Length: 0\r\n\r\n" flow) in
  let pool = Pool.create ~sw ~env () in
  let chunks = ref 0 in
  (match Pool.request_streaming pool ~retention:Pool.Keep_body ~clock:env#clock
      ~idle_timeout_sec:30.0 ~method_:`GET ~url
      ~on_chunk:(fun _ -> incr chunks) () with
   | Ok (Pool.Buffered response) ->
     Alcotest.(check int) "the status" 429 response.status;
     Alcotest.(check string) "no body" "" response.body
   | Ok (Pool.Streamed _) -> Alcotest.fail "a failure status was streamed"
   | Error error -> Alcotest.fail (Pool.request_error_to_string error));
  Alcotest.(check int) "no chunk" 0 !chunks;
  Alcotest.(check int) "one request" 1 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

(* A streaming request reads a success chunk by chunk. With an empty body it
   ends as a stream of no chunks, not at the idle window, which is longer than
   the fixture deadline. *)
let test_empty_success_ends_a_stream = with_runtime (fun env sw ->
  let url, completed, requests = start_server ~sw env (fun _ flow ->
    Eio.Flow.copy_string "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n" flow) in
  let pool = Pool.create ~sw ~env () in
  let chunks = ref 0 in
  (match Pool.request_streaming pool ~retention:Pool.Keep_body ~clock:env#clock
      ~idle_timeout_sec:30.0 ~method_:`GET ~url
      ~on_chunk:(fun _ -> incr chunks) () with
   | Ok (Pool.Streamed { status; headers = _; body; progress }) ->
     Alcotest.(check int) "the status" 200 status;
     Alcotest.(check string) "no body" "" body;
     Alcotest.(check int) "no byte" 0 progress.Pool.bytes_received
   | Ok (Pool.Buffered _) -> Alcotest.fail "a success status was buffered"
   | Error error -> Alcotest.fail (Pool.request_error_to_string error));
  Alcotest.(check int) "no chunk" 0 !chunks;
  Alcotest.(check int) "one request" 1 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

let test_gzip_decoded_when_requested = with_runtime (fun env sw ->
  let plain = String.concat "," (List.init 120 (fun i -> Printf.sprintf {|{"idx":%d}|} i)) in
  let gz = gzip_compress plain in
  Alcotest.(check bool) "gzip fixture shrinks payload" true (String.length gz < String.length plain);
  let url, completed, requests = start_server ~sw env (fun index flow ->
    let enc = if index = 1 then "gzip" else "x-gzip" in
    Eio.Flow.copy_string
      (Printf.sprintf
         "HTTP/1.1 200 OK\r\nContent-Encoding: %s\r\nContent-Length: %d\r\nX-Test: ok\r\n\r\n%s"
         enc (String.length gz) gz)
      flow) in
  let pool = Pool.create ~sw ~env () in
  let has_header target hdrs =
    List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) target) hdrs in
  List.iter (fun label ->
    let response =
      Pool.request pool ~max_body_bytes:(String.length plain)
        ~method_:`GET ~url ~headers:[ "Accept-Encoding", "gzip" ] ()
      |> require_response in
    Alcotest.(check int) (label ^ " status") 200 response.status;
    Alcotest.(check string) (label ^ " body") plain response.body;
    Alcotest.(check bool) (label ^ " strips content-encoding") false
      (has_header "content-encoding" response.headers);
    Alcotest.(check bool) (label ^ " strips content-length") false
      (has_header "content-length" response.headers);
    Alcotest.(check bool) (label ^ " keeps other headers") true
      (has_header "x-test" response.headers))
    [ "gzip"; "x-gzip" ];
  Alcotest.(check int) "decoded gzip keeps connection reusable" 1
    (Pool.stats pool).reuse_count_total;
  Alcotest.(check int) "two requests" 2 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

let test_gzip_passthrough_when_not_requested = with_runtime (fun env sw ->
  let plain = String.make 256 'a' in
  let gz = gzip_compress plain in
  let url, completed, _ = start_server ~sw env (fun _ flow ->
    Eio.Flow.copy_string
      (Printf.sprintf
         "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: %d\r\n\r\n%s"
         (String.length gz) gz)
      flow) in
  let pool = Pool.create ~sw ~env () in
  let response = Pool.request pool ~method_:`GET ~url () |> require_response in
  Alcotest.(check string) "raw gzip preserved without Accept-Encoding" gz response.body;
  Alcotest.(check bool) "content-encoding header preserved" true
    (List.exists (fun (k, v) ->
       String.equal (String.lowercase_ascii k) "content-encoding"
       && String.equal (String.lowercase_ascii (String.trim v)) "gzip")
       response.headers);
  Pool.shutdown pool;
  Eio.Stream.take completed)

let test_gzip_decompressed_body_limit = with_runtime (fun env sw ->
  let expanded = String.make 4096 'z' in
  let gz = gzip_compress expanded in
  let max_bytes = 512 in
  Alcotest.(check bool) "wire gzip fits below decompressed limit" true
    (String.length gz < max_bytes);
  let url, completed, requests = start_server ~sw env (fun index flow ->
    if index = 1 then
      Eio.Flow.copy_string
        (Printf.sprintf
           "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: %d\r\n\r\n%s"
           (String.length gz) gz)
        flow
    else fixed_response flow payload) in
  let pool = Pool.create ~sw ~env () in
  let received, publish = Eio.Promise.create () in
  (match Pool.request_with_completion pool ~completed:publish ~max_body_bytes:max_bytes ~method_:`GET ~url
           ~headers:[ "Accept-Encoding", "gzip" ] () with
   | Ok _ -> Alcotest.fail "oversized decompressed gzip body succeeded"
   | Error (Pool.Body_limit_exceeded { status = 200; limit = l }) ->
     Alcotest.(check int) "decompressed limit reported" max_bytes l
   | Error error ->
     Alcotest.failf "unexpected error for gzip bomb: %s"
       (Pool.request_error_to_string error));
  Alcotest.(check bool) "no receipt for an oversized decoded body" false
    (Eio.Promise.is_resolved received);
  Eio.Stream.take completed;
  Alcotest.(check int) "refused gzip connection was not parked" 0
    (Pool.stats pool).total_idle;
  let recovery = Pool.request pool ~max_body_bytes:max_bytes ~method_:`GET ~url ()
    |> require_response in
  Alcotest.(check string) "fresh connection recovers" payload recovery.body;
  Alcotest.(check int) "two requests" 2 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

let test_gzip_corrupt_and_bodyless = with_runtime (fun env sw ->
  let bad = "not-a-valid-gzip-stream" in
  let url, completed, requests = start_server ~sw env (fun index flow ->
    match index with
    | 1 ->
      Eio.Flow.copy_string
        (Printf.sprintf
           "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\nContent-Length: %d\r\n\r\n%s"
           (String.length bad) bad)
        flow
    | 2 ->
      Eio.Flow.copy_string
        "HTTP/1.1 304 Not Modified\r\nContent-Encoding: gzip\r\nETag: W/\"v1\"\r\n\r\n"
        flow
    | _ ->
      Eio.Flow.copy_string
        "HTTP/1.1 204 No Content\r\nContent-Encoding: gzip\r\n\r\n"
        flow) in
  let pool = Pool.create ~sw ~env () in
  let received, publish = Eio.Promise.create () in
  (match Pool.request_with_completion pool ~completed:publish ~max_body_bytes:(String.length bad)
           ~method_:`GET ~url
           ~headers:[ "Accept-Encoding", "gzip" ] () with
   | Error (Pool.Exchange_failed msg) ->
     Alcotest.(check bool) "mentions gzip decode failure" true
       (String.starts_with ~prefix:"gzip decode failed:" msg)
   | Ok _ -> Alcotest.fail "corrupt gzip body succeeded"
   | Error error ->
     Alcotest.failf "unexpected error for corrupt gzip: %s"
       (Pool.request_error_to_string error));
  Alcotest.(check bool) "no receipt for an undecodable body" false
    (Eio.Promise.is_resolved received);
  Eio.Stream.take completed;
  Alcotest.(check int) "corrupt gzip connection was closed" 0
    (Pool.stats pool).total_idle;
  let r304 = Pool.request pool ~method_:`GET ~url
      ~headers:[ "Accept-Encoding", "gzip" ] () |> require_response in
  Alcotest.(check int) "304 status" 304 r304.status;
  Alcotest.(check string) "304 empty body" "" r304.body;
  let r204 = Pool.request pool ~method_:`GET ~url
      ~headers:[ "Accept-Encoding", "gzip" ] () |> require_response in
  Alcotest.(check int) "204 status" 204 r204.status;
  Alcotest.(check string) "204 empty body" "" r204.body;
  Alcotest.(check int) "304 and 204 reuse connection" 1
    (Pool.stats pool).reuse_count_total;
  Alcotest.(check int) "three requests" 3 !requests;
  Pool.shutdown pool;
  Eio.Stream.take completed)

let () =
  Alcotest.run "Pool response body limit"
    [ "real HTTP", [
        Alcotest.test_case "fixed length refused before body" `Quick (test_oversized Fixed)
      ; Alcotest.test_case "oversized HTTP error keeps status" `Quick (test_oversized ~status:503 Fixed)
      ; Alcotest.test_case "chunked body refused before end" `Quick (test_oversized Chunked)
      ; Alcotest.test_case "close-delimited body refused before EOF" `Quick (test_oversized Close_delimited)
      ; Alcotest.test_case "exact limit and HTTP failure preserve status/body" `Quick test_complete_and_http_error
      ; Alcotest.test_case "omission adds no default bound" `Quick test_unlimited_default
      ; Alcotest.test_case "cancellation closes partial body" `Quick
          (test_cancellation_closes_partial_body ~observe:false)
      ; Alcotest.test_case "a cancelled prefix never completes a response" `Quick
          (test_cancellation_closes_partial_body ~observe:true)
      ; Alcotest.test_case "a competing fiber can recover the completed body" `Quick
          (test_completion_under_cancellation ~cancel_parent:false)
      ; Alcotest.test_case "a completed body cannot suppress parent cancellation" `Quick
          (test_completion_under_cancellation ~cancel_parent:true)
      ; Alcotest.test_case "stream callback rejection closes an open response" `Quick
          test_stream_callback_rejection_closes_open_response
      ; Alcotest.test_case "answers of length 0 are read" `Quick test_empty_bodies
      ; Alcotest.test_case "an empty failure ends a stream" `Quick
          test_empty_failure_ends_a_stream
      ; Alcotest.test_case "an empty success ends a stream" `Quick
          test_empty_success_ends_a_stream
      ; Alcotest.test_case "gzip and x-gzip decoded when requested" `Quick
          test_gzip_decoded_when_requested
      ; Alcotest.test_case "gzip left raw when Accept-Encoding not requested" `Quick
          test_gzip_passthrough_when_not_requested
      ; Alcotest.test_case "decompressed gzip enforces max_body_bytes" `Quick
          test_gzip_decompressed_body_limit
      ; Alcotest.test_case "corrupt gzip fails and bodyless 304/204 skip gunzip" `Quick
          test_gzip_corrupt_and_bodyless
      ] ]
