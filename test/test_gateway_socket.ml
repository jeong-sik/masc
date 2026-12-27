(* Which connection a gateway listens to and answers on. The deadline for HELLO
   and the reconnects are held through the clients, in
   [test_discord_gateway_client] and [test_slack_gateway_state]. *)

open Alcotest
module Socket = Gateway_socket

type connection =
  { incoming : Wss_connection.inbound Eio.Stream.t
  ; sent : string Eio.Stream.t
  ; closed : unit Eio.Promise.t
  ; close : unit -> unit
  }

let reading : string Socket.reading =
  { Socket.message = (fun text -> "message " ^ text)
  ; closed = (fun ~code ~reason:_ -> "closed " ^ string_of_int code)
  ; broken = (fun _ -> "broken")
  ; refused = (fun _ -> "refused")
  ; silent = "silent"
  }

(* [handshake] holds every connection back until it returns. *)
let with_socket ?(handshake = ignore) f =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let opened = Eio.Stream.create 4 in
  let transport : connection Socket.transport =
    { connect =
        (fun ~sw:_ ~url:_ ->
          handshake ();
          let closed, resolve = Eio.Promise.create () in
          let connection =
            { incoming = Eio.Stream.create 4
            ; sent = Eio.Stream.create 4
            ; closed
            ; close = Eio.Promise.resolve resolve
            }
          in
          Eio.Stream.add opened connection;
          connection)
    ; read =
        (fun connection ->
          Eio.Fiber.first
            (fun () -> Eio.Stream.take connection.incoming)
            (fun () ->
              Eio.Promise.await connection.closed;
              raise End_of_file))
    ; send_text = (fun connection text -> Eio.Stream.add connection.sent text)
    ; close = (fun connection -> connection.close ())
    ; spawn =
        (fun _ f ->
          Eio.Fiber.fork_daemon ~sw (fun () ->
            f ();
            `Stop_daemon))
    }
  in
  let socket = Socket.create ~sw ~env ~hello_timeout_s:60. transport reading in
  let connect () =
    Socket.connect socket ~url:"wss://gateway.example/";
    Eio.Stream.take opened
  in
  f socket connect opened

let say connection text = Eio.Stream.add connection.incoming (Wss_connection.Message text)

let test_a_new_attempt_silences_the_one_before () =
  with_socket @@ fun socket connect _ ->
  let first = connect () in
  say first "one";
  check string "the connection in hand is heard" "message one" (Socket.next socket);
  say first "late";
  (* The reader puts the late message in the mailbox before the next attempt. *)
  Eio.Fiber.yield ();
  Eio.Fiber.yield ();
  let second = connect () in
  Eio.Promise.await first.closed;
  say second "two";
  check string "an earlier connection is not" "message two" (Socket.next socket)

let test_a_late_handshake_is_closed () =
  let release, let_go = Eio.Promise.create () in
  with_socket ~handshake:(fun () -> Eio.Promise.await release) @@ fun socket _ opened ->
  Socket.connect socket ~url:"wss://gateway.example/";
  Socket.close socket;
  Eio.Promise.resolve let_go ();
  let late = Eio.Stream.take opened in
  Eio.Promise.await late.closed;
  check bool "nothing is open" false (Socket.is_open socket)

let test_an_answer_stays_on_its_connection () =
  with_socket @@ fun socket connect _ ->
  let _first = connect () in
  let answer_first = Socket.sender socket in
  check bool "sent while it is open" true (answer_first "one");
  let second = connect () in
  check bool "not sent on another connection" false (answer_first "late");
  check bool "the open connection still sends" true (Socket.send socket "two");
  check string "and carries only its own text" "two" (Eio.Stream.take second.sent);
  Socket.close socket;
  check bool "nothing is sent after the close" false (Socket.send socket "three")

let test_reading_ends_with_the_close () =
  with_socket @@ fun socket connect _ ->
  let connection = connect () in
  Eio.Stream.add connection.incoming (Wss_connection.Closed { code = 4000; reason = "" });
  say connection "after";
  check string "the close is told" "closed 4000" (Socket.next socket);
  Eio.Fiber.yield ();
  Eio.Fiber.yield ();
  Socket.submit socket "own";
  check string "and nothing after it" "own" (Socket.next socket)

let () =
  run "gateway_socket"
    [ ( "attempts"
      , [ test_case "a new attempt silences the one before" `Quick
            test_a_new_attempt_silences_the_one_before
        ; test_case "a handshake that ends too late is closed" `Quick
            test_a_late_handshake_is_closed
        ; test_case "an answer stays on its connection" `Quick
            test_an_answer_stays_on_its_connection
        ; test_case "reading ends with the close" `Quick test_reading_ends_with_the_close
        ] )
    ]
