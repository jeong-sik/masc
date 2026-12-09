(* The HTTP/1.1 listener reads a request into a buffer of
   [transport.h1_read_buffer_size] bytes. httpun frees the bytes after the
   request line and after each header line, so each of those lines must fit
   and the whole head may be larger. The largest GET the dashboard sends,
   with the headers a browser adds, is served; a request line longer than the
   buffer is refused with 400 before any route runs. *)
open Alcotest

let patience_s = 10.0

(* A status line, read with room to spare. *)
let response_read_max = 65536

(* dashboard/src/core/relay-environment.ts GRAPHQL_GET_URL_LIMIT: the
   dashboard sends a GraphQL read as GET while its URL is at most this long. *)
let dashboard_get_url_limit = 7_500

(* A browser sends every cookie of the host, so cookies of other local
   services on 127.0.0.1 ride along with the session cookie. *)
let other_local_cookies = String.make 1024 'c'

let browser_headers =
  [ "Host", "127.0.0.1"
  ; ( "User-Agent"
    , "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) \
       Chrome/131.0.0.0 Safari/537.36" )
  ; "Accept", "application/json"
  ; "Accept-Language", "ko-KR,ko;q=0.9,en-US;q=0.8,en;q=0.7"
  ; "Accept-Encoding", "gzip, deflate, br, zstd"
  ; "Referer", "http://127.0.0.1/dashboard/work/tasks"
  ; "Sec-Fetch-Dest", "empty"
  ; "Sec-Fetch-Mode", "cors"
  ; "Sec-Fetch-Site", "same-origin"
  ; "If-None-Match", "W/\"" ^ String.make 64 'e' ^ "\""
  ; "Cookie", "__Host-masc_session=" ^ String.make 100 's' ^ "; other=" ^ other_local_cookies
  ]
;;

let graphql_get_target ~length =
  let prefix = "/graphql?query=" in
  prefix ^ String.make (length - String.length prefix) 'q'
;;

let request_line target = "GET " ^ target ^ " HTTP/1.1\r\n"

let request_head ?(extra_headers = []) target =
  let headers =
    List.map (fun (name, value) -> name ^ ": " ^ value ^ "\r\n") (browser_headers @ extra_headers)
    |> String.concat ""
  in
  request_line target ^ headers ^ "\r\n"
;;

(* Five header lines of a quarter buffer each: every line fits in [buffer],
   and together they outgrow it. *)
let fill_lines = 5
let fill_line_share = 4

let headers_together_longer_than buffer =
  let line_value = String.make (buffer / fill_line_share) 'h' in
  List.init fill_lines (fun index -> Printf.sprintf "X-Fill-%d" index, line_value)
;;

(* A header line is [name ^ ": " ^ value ^ "\r\n"]. *)
let header_line_length (name, value) = String.length name + 2 + String.length value + 2

let answer_ok _addr (gluten_reqd : Httpun.Reqd.t Gluten.Reqd.t) =
  let reqd = gluten_reqd.Gluten.Reqd.reqd in
  let headers = Httpun.Headers.of_list [ "content-length", "2"; "connection", "close" ] in
  Httpun.Reqd.respond_with_string reqd (Httpun.Response.create ~headers `OK) "ok"
;;

(* The real accept loop and httpun connection on a loopback port; returns the
   status line the server answers [head] with. *)
let status_line_for head =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let socket =
    Eio.Net.listen ~reuse_addr:true ~backlog:4 ~sw (Eio.Stdenv.net env)
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  let port =
    match Eio.Net.listening_addr socket with
    | `Tcp (_, port) -> port
    | `Unix _ -> fail "the test listens on TCP"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Server_bootstrap_http.serve ~sw ~clock ~socket ~addr_label:"h1 read buffer test"
      ~request_handler:answer_ok;
    `Stop_daemon);
  Eio.Time.with_timeout_exn clock patience_s (fun () ->
    Eio.Switch.run (fun client_sw ->
      let flow =
        Eio.Net.connect ~sw:client_sw (Eio.Stdenv.net env)
          (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
      in
      Eio.Flow.copy_string head flow;
      Eio.Buf_read.line (Eio.Buf_read.of_flow flow ~max_size:response_read_max)))
;;

let test_the_dashboards_largest_get_is_served () =
  let head = request_head (graphql_get_target ~length:dashboard_get_url_limit) in
  check string "status" "HTTP/1.1 200 OK" (status_line_for head)
;;

let test_a_head_whose_lines_each_fit_is_served () =
  let buffer = Env_config_runtime.Transport.h1_read_buffer_size () in
  let extra_headers = headers_together_longer_than buffer in
  let head = request_head ~extra_headers "/graphql" in
  check bool "the head is larger than the buffer" true (String.length head > buffer);
  check bool "each header line fits" true
    (List.for_all (fun header -> header_line_length header < buffer) extra_headers);
  check string "status" "HTTP/1.1 200 OK" (status_line_for head)
;;

let test_a_request_line_longer_than_the_buffer_is_refused () =
  let buffer = Env_config_runtime.Transport.h1_read_buffer_size () in
  let target = graphql_get_target ~length:buffer in
  check bool "the request line is longer than the buffer" true
    (String.length (request_line target) > buffer);
  check string "status" "HTTP/1.1 400 Bad Request" (status_line_for (request_head target))
;;

let () =
  run
    "h1_read_buffer"
    [ ( "request head"
      , [ test_case "the dashboard's largest GET is served" `Quick
            test_the_dashboards_largest_get_is_served
        ; test_case "a head whose lines each fit is served" `Quick
            test_a_head_whose_lines_each_fit_is_served
        ; test_case "a request line longer than the buffer is refused" `Quick
            test_a_request_line_longer_than_the_buffer_is_refused
        ] )
    ]
;;
