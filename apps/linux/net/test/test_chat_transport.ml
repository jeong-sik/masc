(* The runner and Chat_transport against a local HTTP/1.1 server that
   answers each connection with the next scripted bytes and closes it. *)

open Masc_desktop_chat
module C = Chat_operation
module R = Operation_runner

let fixture name =
  In_channel.with_open_bin
    (Filename.concat "../../../fixtures/keeper_chat/agui_responses" name)
    In_channel.input_all

open Http_test_server

(* The shared server, with this file's transport. *)
let with_server ?timeouts script test =
  Http_test_server.with_server script (fun env server requests closed_by_client ->
      test (Masc_desktop_net.Chat_transport.make ?timeouts env server) requests closed_by_client)

let record ?(accepted = false) () : C.record =
  { keeper = "imp"; request_id = "op-1"; body = {|{"message":"hi"}|}; accepted }

let body = function
  | None -> {|{"message":"hi"}|}
  | Some since -> Printf.sprintf {|{"message":"hi","since_seq":%d}|} since

let run transport start =
  let events = ref [] in
  R.run transport ~body ~on_event:(fun event -> events := !events @ [ event ]) start;
  !events

let shown events =
  List.length
    (List.filter
       (function
         | R.Show _ -> true
         | Reload_history | Record_changed _ | Sign_in _ | Ended _ | Interrupted _ -> false)
       events)

let interruption =
  Alcotest.testable
    (fun ppf -> function
      | C.Stream_ended -> Format.pp_print_string ppf "Stream_ended"
      | Went_quiet -> Format.pp_print_string ppf "Went_quiet"
      | Unavailable status -> Format.fprintf ppf "Unavailable %d" status
      | Unreachable message -> Format.fprintf ppf "Unreachable %S" message)
    ( = )

let interruptions events =
  List.filter_map
    (function
      | R.Interrupted why -> Some why
      | Show _ | Reload_history | Record_changed _ | Sign_in _ | Ended _ -> None)
    events

let last events = List.nth events (List.length events - 1)

let ended_with expected events =
  match last events with
  | R.Ended ending -> ending = expected
  | Show _ | Reload_history | Record_changed _ | Sign_in _ | Interrupted _ -> false

let frame_count bytes = List.length (Sse.feed (Sse.create ()) bytes)

let a_whole_response () =
  let bytes = fixture "one_turn.sse" in
  with_server [ Close (event_stream_head ^ bytes) ] @@ fun transport requests _ ->
  let events = run transport (C.submit (record ())) in
  Alcotest.(check int) "every frame shown" (frame_count bytes) (shown events);
  Alcotest.(check bool) "finished" true (ended_with C.Finished events);
  match requests () with
  | [ request ] ->
    Alcotest.(check string) "path" "POST /base/api/v1/keepers/chat/stream HTTP/1.1" request.line;
    Alcotest.(check (option string)) "bearer" (Some "Bearer worker-token") (List.assoc_opt "authorization" request.headers);
    Alcotest.(check (option string)) "accept" (Some "text/event-stream") (List.assoc_opt "accept" request.headers);
    (* The server listens on a port of its own; piaf alone writes the bare
       host, which masc reads as port 80 and refuses with 400. *)
    Alcotest.(check bool) "host names the port" true
      (match List.assoc_opt "host" request.headers with
       | Some host -> String.starts_with ~prefix:"127.0.0.1:" host
       | None -> false);
    Alcotest.(check string) "body" {|{"message":"hi"}|} request.body
  | requests -> Alcotest.failf "%d requests" (List.length requests)

(* The connection closes halfway; the resume asks from the largest seq shown
   and the server replays the whole journal again; each frame shows once. *)
(* The first half of a response's events, cut at an event boundary and
   written again, and the number of events in the whole response. *)
let first_half bytes =
  let events = Sse.feed (Sse.create ()) bytes in
  let half = List.length events / 2 in
  let serialize (event : Sse.event) =
    (match event.id with Some id -> "id: " ^ id ^ "\n" | None -> "")
    ^ String.concat "" (List.map (fun line -> "data: " ^ line ^ "\n") (String.split_on_char '\n' event.data))
    ^ "\n"
  in
  (String.concat "" (List.map serialize (List.filteri (fun index _ -> index < half) events)), List.length events)

let a_cut_and_a_resume () =
  let bytes = fixture "one_turn.sse" in
  let head, event_count = first_half bytes in
  with_server [ Close (event_stream_head ^ head); Close (event_stream_head ^ bytes) ] @@ fun transport requests _ ->
  let events_seen = run transport (C.submit (record ())) in
  Alcotest.(check int) "each frame once but the second RUN_STARTED" (event_count + 1) (shown events_seen);
  Alcotest.(check bool) "finished" true (ended_with C.Finished events_seen);
  Alcotest.(check (list interruption)) "says why" [ C.Stream_ended ] (interruptions events_seen);
  match requests () with
  | [ _; resume ] ->
    Alcotest.(check bool) "resume carries since_seq" true
      (String.starts_with ~prefix:{|{"message":"hi","since_seq":|} resume.body)
  | requests -> Alcotest.failf "%d requests" (List.length requests)

let refused_token () =
  with_server [ Close (answer "401 Unauthorized" "{}") ] @@ fun transport _ _ ->
  match last (run transport (C.submit (record ()))) with
  | R.Sign_in _ -> ()
  | Show _ | Reload_history | Record_changed _ | Ended _ | Interrupted _ -> Alcotest.fail "no sign-in"

let not_an_event_stream () =
  with_server [ Close (answer "200 OK" "{}") ] @@ fun transport _ _ ->
  Alcotest.(check bool) "not sent" true (ended_with C.Not_sent (run transport (C.submit (record ()))))

let lookup_unknown () =
  let envelope =
    {|{"absent_operation":{"keeper_name":"imp","operation_id":"op-1"},"schema":"masc.keeper_chat_operation.error.v1","error":"unknown_operation","message":"gone","incident_id":"inc"}|}
  in
  with_server [ Close (answer "404 Not Found" envelope) ] @@ fun transport requests _ ->
  Alcotest.(check bool) "unconfirmed" true
    (ended_with C.Unconfirmed (run transport (C.restore (record ~accepted:true ()))));
  match requests () with
  | [ request ] -> Alcotest.(check string) "path" "GET /base/api/v1/keepers/imp/chat/operations/op-1 HTTP/1.1" request.line
  | requests -> Alcotest.failf "%d requests" (List.length requests)

(* A session's lookup is a read and its POST a change: both carry the
   cookie and masc's origin, and only the POST the CSRF token, which masc
   wants on a change made with a session cookie (403 without it). *)
let a_session_run () =
  Http_test_server.with_server [ Close (answer "200 OK" "{}"); Close (event_stream_head ^ fixture "one_turn.sse") ]
  @@ fun env server requests _ ->
  let server = Masc_desktop_net.Http_exchange.{ server with credential = Session { cookie = "c-1"; csrf = "x-1" } } in
  let events = run (Masc_desktop_net.Chat_transport.make env server) (C.restore (record ~accepted:true ())) in
  Alcotest.(check bool) "finished" true (ended_with C.Finished events);
  let origin =
    match Uri.port server.Masc_desktop_net.Http_exchange.base_uri with
    | Some port -> Printf.sprintf "http://127.0.0.1:%d" port
    | None -> Alcotest.fail "the test server names no port"
  in
  let header name (request : request) = List.assoc_opt name request.headers in
  match requests () with
  | [ lookup; post ] ->
    Alcotest.(check string) "the lookup" "GET /base/api/v1/keepers/imp/chat/operations/op-1 HTTP/1.1" lookup.line;
    Alcotest.(check string) "the POST" "POST /base/api/v1/keepers/chat/stream HTTP/1.1" post.line;
    List.iter
      (fun (request : request) ->
        Alcotest.(check (option string)) "the cookie" (Some "__Host-masc_session=c-1") (header "cookie" request);
        Alcotest.(check (option string)) "the origin" (Some origin) (header "origin" request);
        Alcotest.(check (option string)) "no bearer" None (header "authorization" request))
      [ lookup; post ];
    Alcotest.(check (option string)) "no CSRF on the lookup" None (header "x-masc-csrf-token" lookup);
    Alcotest.(check (option string)) "CSRF on the POST" (Some "x-1") (header "x-masc-csrf-token" post)
  | requests -> Alcotest.failf "%d requests" (List.length requests)

let quick = { Masc_desktop_net.Chat_transport.idle_s = 0.3; read_s = 0.3 }

(* The stream stops sending without closing: after [idle_s] the client
   closes the connection itself and resumes. *)
let a_quiet_stream () =
  let bytes = fixture "one_turn.sse" in
  let head, _ = first_half bytes in
  with_server ~timeouts:quick [ Hold (event_stream_head ^ head); Close (event_stream_head ^ bytes) ]
  @@ fun transport requests closed_by_client ->
  let events = run transport (C.submit (record ())) in
  Alcotest.(check bool) "finished" true (ended_with C.Finished events);
  Alcotest.(check int) "resumed once" 2 (List.length (requests ()));
  Alcotest.(check int) "the client closed the quiet connection" 1 (closed_by_client ());
  Alcotest.(check (list interruption)) "says why" [ C.Went_quiet ] (interruptions events)

(* The lookup gets no answer: after [read_s] it fails and is asked again. *)
let a_quiet_lookup () =
  with_server ~timeouts:quick [ Hold ""; Close (answer "200 OK" "{}"); Close (event_stream_head ^ fixture "one_turn.sse") ]
  @@ fun transport requests closed_by_client ->
  let events = run transport (C.restore (record ~accepted:true ())) in
  Alcotest.(check bool) "finished" true (ended_with C.Finished events);
  Alcotest.(check int) "two lookups and a POST" 3 (List.length (requests ()));
  Alcotest.(check int) "the client closed the quiet lookup" 1 (closed_by_client ());
  Alcotest.(check (list interruption)) "says why" [ C.Went_quiet ] (interruptions events)

(* An address where nothing listens: a port the system gave out and took
   back. *)
let closed_port env =
  Eio.Switch.run @@ fun sw ->
  let socket =
    Eio.Net.listen ~sw ~backlog:1 ~reuse_addr:true (Eio.Stdenv.net env) (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0))
  in
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) -> port
  | `Unix _ -> Alcotest.fail "not a TCP socket"

let connection_refused () =
  Eio_posix.run @@ fun env ->
  let server : Masc_desktop_net.Chat_transport.server =
    { base_uri = Uri.of_string (Printf.sprintf "http://127.0.0.1:%d/" (closed_port env)); credential = Bearer "t" }
  in
  let transport = Masc_desktop_net.Chat_transport.make (env :> Eio_unix.Stdenv.base) server in
  (match transport.with_post ~body:"{}" (fun pull -> pull ()) with
   | Some (C.Disconnected (Unreachable _)) -> ()
   | Some
       ( Frame _ | Unrecognized_frame _ | Malformed_event _
       | Disconnected (Stream_ended | Went_quiet | Unavailable _)
       | Unauthorized | Refused | Looked_up _ )
   | None ->
     Alcotest.fail "a POST to nobody is Unreachable");
  match transport.look_up ~keeper:"imp" ~request_id:"op-1" with
  | C.No_answer (Unreachable _) -> ()
  | Known | Unknown | No_answer (Stream_ended | Went_quiet | Unavailable _) | Token_refused | Lookup_refused ->
    Alcotest.fail "a lookup to nobody is Unreachable"

(* The server takes the POST and sends no head: after [idle_s] the client
   gives up on it and sends the POST again. *)
let a_quiet_head () =
  with_server ~timeouts:quick [ Hold ""; Close (event_stream_head ^ fixture "one_turn.sse") ]
  @@ fun transport requests closed_by_client ->
  let events = run transport (C.submit (record ())) in
  Alcotest.(check bool) "finished" true (ended_with C.Finished events);
  Alcotest.(check int) "sent again once" 2 (List.length (requests ()));
  Alcotest.(check int) "the client closed the quiet connection" 1 (closed_by_client ());
  Alcotest.(check (list interruption)) "says why" [ C.Went_quiet ] (interruptions events)

let unavailable_then_whole () =
  with_server [ Close (answer "503 Service Unavailable" ""); Close (event_stream_head ^ fixture "one_turn.sse") ]
  @@ fun transport requests _ ->
  let events = run transport (C.submit (record ())) in
  Alcotest.(check bool) "finished" true (ended_with C.Finished events);
  Alcotest.(check int) "sent again once" 2 (List.length (requests ()));
  Alcotest.(check (list interruption)) "says why" [ C.Unavailable 503 ] (interruptions events)

let malformed_event () =
  with_server [ Close (event_stream_head ^ "data: not a frame\n\n") ] @@ fun transport requests _ ->
  let events = run transport (C.submit (record ())) in
  (match last events with
   | R.Ended (C.Malformed _) -> ()
   | Ended (Finished | Not_sent | Unconfirmed | Other_operation _)
   | Show _ | Reload_history | Record_changed _ | Sign_in _ | Interrupted _ ->
     Alcotest.fail "ends Malformed");
  Alcotest.(check int) "not sent again" 1 (List.length (requests ()))

(* A 404 that names no operation is the server starting up: ask again. *)
let lookup_unconfirmed_404 () =
  with_server
    [ Close (answer "404 Not Found" "not found"); Close (answer "200 OK" "{}");
      Close (event_stream_head ^ fixture "one_turn.sse") ]
  @@ fun transport requests _ ->
  let events = run transport (C.restore (record ~accepted:true ())) in
  Alcotest.(check bool) "finished" true (ended_with C.Finished events);
  Alcotest.(check int) "two lookups and a POST" 3 (List.length (requests ()));
  Alcotest.(check (list interruption)) "says why" [ C.Unavailable 404 ] (interruptions events)

(* Ids with "/", "?", ":" and "%" go out as one segment each, on the wire. *)
let segments_on_the_wire () =
  with_server [ Close (answer "403 Forbidden" "") ] @@ fun transport requests _ ->
  let record : C.record = { keeper = "a/b:c"; request_id = "op?1%x"; body = "{}"; accepted = true } in
  let events = run transport (C.restore record) in
  Alcotest.(check bool) "refused lookup" true (ended_with C.Unconfirmed events);
  match requests () with
  | [ request ] ->
    Alcotest.(check string) "request line" "GET /base/api/v1/keepers/a%2Fb%3Ac/chat/operations/op%3F1%25x HTTP/1.1"
      request.line
  | requests -> Alcotest.failf "%d requests" (List.length requests)

let target_keeps_the_base () =
  let server : Masc_desktop_net.Chat_transport.server =
    { base_uri = Uri.of_string "http://127.0.0.1:1/a%20b/?q=1"; credential = Bearer "t" }
  in
  Alcotest.(check string) "base kept encoded, query dropped" "/a%20b/api/x%3Ay"
    (Masc_desktop_net.Http_exchange.target server [ "api"; "x:y" ])

let () =
  Alcotest.run "chat_transport"
    [
      ( "http",
        [
          Alcotest.test_case "a whole response" `Quick a_whole_response;
          Alcotest.test_case "a session run" `Quick a_session_run;
          Alcotest.test_case "a cut and a resume" `Quick a_cut_and_a_resume;
          Alcotest.test_case "refused token" `Quick refused_token;
          Alcotest.test_case "not an event stream" `Quick not_an_event_stream;
          Alcotest.test_case "lookup unknown" `Quick lookup_unknown;
          Alcotest.test_case "a quiet stream" `Quick a_quiet_stream;
          Alcotest.test_case "a quiet lookup" `Quick a_quiet_lookup;
          Alcotest.test_case "connection refused" `Quick connection_refused;
          Alcotest.test_case "a quiet head" `Quick a_quiet_head;
          Alcotest.test_case "unavailable, then whole" `Quick unavailable_then_whole;
          Alcotest.test_case "malformed event" `Quick malformed_event;
          Alcotest.test_case "lookup unconfirmed 404" `Quick lookup_unconfirmed_404;
          Alcotest.test_case "segments on the wire" `Quick segments_on_the_wire;
          Alcotest.test_case "target keeps the base" `Quick target_keeps_the_base;
        ] );
    ]
