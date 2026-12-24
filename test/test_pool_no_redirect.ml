module Pool = Masc_http_client.Pool

(* Bounds the whole case. A listener read that waits for a request which never
   comes, or a request which never ends, fails at the deadline instead of
   holding the run. *)
let deadline_seconds = 5.0

let with_runtime f () =
  Eio_main.run (fun env ->
    Eio.Time.with_timeout_exn env#clock deadline_seconds (fun () ->
      Eio.Switch.run (fun sw -> f env sw)))

(* One loopback HTTP/1.1 listener. It notes each request line it reads, then
   [answer] writes the response. The pool opens one connection before the
   request's own and sends no HTTP on it, so a connection can end with no
   line. The second value returns what was noted, oldest first. *)
let start_server ~sw env answer =
  let listener = Eio.Net.listen ~sw ~backlog:8 env#net
    (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  let request_lines = ref [] in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec accept () =
      Eio.Switch.run (fun connection_sw ->
        let flow, _ = Eio.Net.accept ~sw:connection_sw listener in
        let reader = Eio.Buf_read.of_flow flow ~max_size:4096 in
        let rec request () =
          let request_line = Eio.Buf_read.line reader in
          let rec headers () =
            if Eio.Buf_read.line reader <> "" then headers () in
          headers ();
          request_lines := request_line :: !request_lines;
          answer flow;
          request () in
        (try request () with End_of_file -> ()));
      accept () in
    accept ());
  let port =
    match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener" in
  Printf.sprintf "http://127.0.0.1:%d" port, fun () -> List.rev !request_lines

let ok flow =
  Eio.Flow.copy_string "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n" flow

(* A 302 whose Location names [target]. *)
let redirect_to target flow =
  Eio.Flow.copy_string
    (Printf.sprintf "HTTP/1.1 302 Found\r\nLocation: %s\r\nContent-Length: 0\r\n\r\n" target)
    flow

(* A made-up key. It stands for a credential that must not travel on. *)
let credential = "not-a-key-0000"

(* The pool comes back with the redirect and sends nothing to its target. *)
let test_a_redirect_is_answered_and_not_followed =
  with_runtime (fun env sw ->
    let landing, landing_lines = start_server ~sw env ok in
    let first, first_lines =
      start_server ~sw env (redirect_to (landing ^ "/landing")) in
    let pool = Pool.create ~sw ~env () in
    let response =
      match
        Pool.request pool ~method_:`GET ~url:(first ^ "/start")
          ~headers:[ ("Authorization", credential) ] ()
      with
      | Ok response -> response
      | Error error -> Alcotest.fail (Pool.request_error_to_string error) in
    Alcotest.(check int) "the redirect status is the answer" 302 response.Pool.status;
    (* Read once the request has returned, with no sleep before it. A client
       that follows a redirect does so inside the request and comes back with
       the last answer of the chain, never with the 302. The target gives that
       answer only after noting the request. So a followed redirect has left
       its line here by the time the call returns. Once a 302 has come back,
       nothing of this request is left that could reach the target, and
       waiting longer can neither add a line nor hide one. *)
    Alcotest.(check (list string)) "the redirect target received no request" []
      (landing_lines ());
    Alcotest.(check (list string)) "one request reached the first listener"
      [ "GET /start HTTP/1.1" ] (first_lines ());
    Pool.shutdown pool)

let () =
  Alcotest.run "Pool follows no redirect"
    [ "real HTTP",
      [ Alcotest.test_case "a redirect is answered and not followed" `Quick
          test_a_redirect_is_answered_and_not_followed ] ]
