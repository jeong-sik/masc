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
   answers 200 with an empty body. The pool opens one connection before the
   request's own and sends no HTTP on it, so a connection can end with no
   line. The second value returns what was noted, oldest first. *)
let start_server ~sw env =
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
          Eio.Flow.copy_string "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n" flow;
          request () in
        (try request () with End_of_file -> ()));
      accept () in
    accept ());
  let port =
    match Eio.Net.listening_addr listener with
    | `Tcp (_, port) -> port
    | `Unix _ -> Alcotest.fail "expected TCP listener" in
  Printf.sprintf "http://127.0.0.1:%d" port, fun () -> List.rev !request_lines

(* The path and the query of the request. One segment holds each of
   + / ? # & escaped, the way an argument's value arrives already encoded, and
   the query holds each of & = + and a space escaped. Another segment and
   another value are written with unreserved characters only. *)
let target =
  "/teams/a%2Bb%2Fc%3Fd%23e%26f/plain-._~/folders?first=%26&second=%3D&third=%2B&fourth=%20&fifth=plain-._~"

let require_status_200 = function
  | Ok response -> Alcotest.(check int) "status" 200 response.Pool.status
  | Error error -> Alcotest.fail (Pool.request_error_to_string error)

(* One request, with [`Unreserved] as its path encoding. The listener notes a
   line before it answers, so the lines are complete once the request has
   returned and nothing is waited for. *)
let test_escaped_punctuation_stays_escaped =
  with_runtime (fun env sw ->
    let base, lines = start_server ~sw env in
    let pool = Pool.create ~sw ~env () in
    Pool.request pool ~path_encoding:`Unreserved ~method_:`GET ~url:(base ^ target) ()
    |> require_status_200;
    Alcotest.(check (list string)) "the request target as it was written"
      [ "GET " ^ target ^ " HTTP/1.1" ] (lines ());
    Pool.shutdown pool)

let () =
  Alcotest.run "Pool unreserved path"
    [ "real HTTP",
      [ Alcotest.test_case "escaped punctuation stays escaped" `Quick
          test_escaped_punctuation_stays_escaped ] ]
