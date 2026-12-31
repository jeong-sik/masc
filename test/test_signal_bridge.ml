(* lib/signal_bridge with real sockets of this computer: a signal reaches the
   server that stands for masc, a caller without the token does not get in, and
   a token does not follow a redirect to another server. *)

module B = Signal_bridge
module Buf_read = Eio.Buf_read
module Mqtt = Signal_triggers.Mqtt
module Websocket = Signal_triggers.Websocket

let json text = Yojson.Safe.from_string text
let member name = function `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null | _ -> `Null
let check_json name expected actual =
  Alcotest.(check string) name (Yojson.Safe.to_string expected) (Yojson.Safe.to_string actual)

(* -- Servers. -- *)

let clock env = Eio.Stdenv.clock env

let listen ~sw env =
  let socket = Eio.Net.listen ~reuse_addr:true ~backlog:8 ~sw (Eio.Stdenv.net env)
      (`Tcp (Eio.Net.Ipaddr.V4.loopback, 0)) in
  match Eio.Net.listening_addr socket with
  | `Tcp (_, port) -> socket, port
  | `Unix _ -> Alcotest.fail "a port"

(* Ports that nothing listens on now. They stay open until [take] has them all,
   so that no number comes twice. *)
let free_ports env take = Eio.Switch.run (fun sw -> take (fun () -> snd (listen ~sw env)))
let free_port env = free_ports env (fun port -> port ())

let serve ~sw env client =
  let socket, port = listen ~sw env in
  Eio.Fiber.fork_daemon ~sw (fun () ->
      while true do
        Eio.Net.accept_fork ~sw socket ~on_error:(fun problem -> prerr_endline (Printexc.to_string problem))
          (fun flow _ -> client flow (Buf_read.of_flow ~max_size:1_000_000 flow))
      done;
      `Stop_daemon);
  port

let head reader = match B.Doors.read_head reader with
  | Ok head -> head
  | Error why -> Alcotest.fail why

let field name (head : B.Doors.head) = List.assoc_opt name head.fields

(* A server that stands for masc: the signals that came, and its port. It hangs
   up on a letter that it has no answer for. *)
let masc ~sw ?(answer = fun _ -> Some "202 Accepted") env =
  let came = Eio.Stream.create 1000 in
  let port = serve ~sw env (fun flow reader ->
      let head = head reader in
      let body = Buf_read.take (int_of_string (Option.get (field "content-length" head))) reader in
      Alcotest.(check bool) "it is signed" true (Option.is_some (field "x-masc-signature" head));
      let letter = json body in
      let answer = answer letter in
      Eio.Stream.add came (member "payload" letter);
      Option.iter (fun status ->
          Eio.Flow.copy_string
            (Printf.sprintf "HTTP/1.1 %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" status) flow) answer) in
  came, port

(* -- One bridge. -- *)

let secret = "a secret of this test that is long enough"
let token = "a-token-of-this-test"

let route port kind ?(more = []) arg =
  `Assoc ([ "id", `String kind; "kind", `String kind; "secret_env", `String "MASC_TEST_SECRET"; "arg", `String arg;
            "url", `String (Printf.sprintf "http://127.0.0.1:%d/api/v1/lane-webhooks/signals/in" port) ] @ more)

let with_token = [ "inbound_token_env", `String "MASC_TEST_TOKEN" ]
let hub env routes = B.hub env [ "--routes"; Yojson.Safe.to_string (`Assoc [ "routes", `List routes ]) ]

let longest_test = 30.

let running env routes test =
  Eio.Time.with_timeout_exn (clock env) longest_test (fun () ->
      Eio.Fiber.first (fun () -> Alcotest.failf "the bridge ended with %d" (hub env routes)) test)

(* Rings again and again until a signal of this kind comes: the bridge may not
   listen yet. *)
let ring env came kind send =
  let rec next () =
    match Eio.Time.with_timeout (clock env) 0.3 (fun () -> Ok (Eio.Stream.take came)) with
    | Ok signal -> if member "trigger_kind" signal = `String kind then signal else next ()
    | Error `Timeout -> again ()
  and again () = send (); next () in
  again ()

let sent env arguments () = let (_ : int) = B.send env arguments in ()

let test_ports env () =
  Eio.Switch.run (fun sw ->
      let came, port = masc ~sw env in
      let udp, osc, tcp, midi, websocket, knock, knock' =
        free_ports env (fun port -> port (), port (), port (), port (), port (), port (), port ()) in
      let folder = Filename.temp_dir "signal-bridge" "" in
      let socket = Filename.concat folder "made/signal.sock" in
      let at = Printf.sprintf "127.0.0.1:%d" in
      running env [ route port "udp" (at udp); route port "osc" (at osc); route port "tcp" (at tcp);
                    route port "midi" (at midi); route port "unix" socket;
                    route port "websocket" (at websocket) ~more:with_token;
                    route port "port_knock" (Printf.sprintf "127.0.0.1:%d,%d" knock knock') ] (fun () ->
          let ring_with = ring env came in
          let ring kind arguments = ring_with kind (sent env arguments) in
          let hello = json {|{"hello":"there"}|} in
          check_json "udp" hello (member "data" (ring "udp" [ "udp"; at udp; {|{"hello":"there"}|} ]));
          check_json "tcp" hello (member "data" (ring "tcp" [ "tcp"; at tcp; {|{"hello":"there"}|} ]));
          check_json "unix" (`String "hi") (member "text" (ring "unix" [ "unix"; socket; "hi" ]));
          check_json "the socket is for this user" (`Int 0o600) (`Int ((Unix.stat socket).st_perm land 0o777));
          check_json "osc" (json {|[{"address":"/masc/wake","args":[440,0.5,"go"]}]|})
            (member "messages" (ring "osc" [ "osc"; at osc; "/masc/wake"; "440"; "0.5"; "go" ]));
          let midi = ring "midi" [ "midi"; at midi; "note_on"; "1"; "60"; "127" ] in
          check_json "midi" (`Int 1)
            (match member "messages" midi with `List (one :: _) -> member "channel" one | _ -> `Null);
          check_json "websocket" hello
            (member "data" (ring "websocket" [ "websocket"; "ws://" ^ at websocket; {|{"hello":"there"}|} ]));
          (* A line to a port is a knock like any other connection. *)
          let knocks () = List.iter (fun port -> sent env [ "tcp"; at port; "" ] ()) [ knock; knock' ] in
          check_json "port_knock" (`List [ `Int knock; `Int knock' ])
            (member "sequence" (ring_with "port_knock" knocks))))

let test_call env () =
  Eio.Switch.run (fun sw ->
      let came, port = masc ~sw env in
      let _, broken = masc ~sw ~answer:(fun _ -> Some "500 Internal Server Error") env in
      let web = B.Web.create env in
      let door, other = free_ports env (fun port -> port (), port ()) in
      let post port headers body =
        let url = Result.get_ok (B.Web.url (Printf.sprintf "http://127.0.0.1:%d/call?who=me" port)) in
        let rec go () = match B.Web.post web url ~headers body with
          | status -> status
          | exception Eio.Io _ -> Eio.Time.sleep (clock env) 0.05; go () in
        go () in
      let known = [ "Authorization", "Bearer " ^ token; "Content-Type", "application/json" ] in
      running env [ route port "call_poke" (Printf.sprintf "127.0.0.1:%d" door) ~more:with_token;
                    `Assoc (List.map (function "id", _ -> "id", `String "broken" | field -> field)
                              (match route broken "call_poke" (Printf.sprintf "127.0.0.1:%d" other) ~more:with_token
                               with `Assoc fields -> fields | _ -> [])) ] (fun () ->
          let check name status headers = Alcotest.(check int) name status (post door headers {|{"a":1}|}) in
          check "without the token" 401 [];
          check "with another token" 401 [ "Authorization", "Bearer something-else" ];
          check "one right and one wrong" 401 (("X-Signal-Token", "something-else") :: known);
          check "from a web page" 403 (("Origin", "https://example.com") :: known);
          Alcotest.(check int) "nothing came so far" 0 (Eio.Stream.length came);
          check "with the token" 202 known;
          let signal = Eio.Stream.take came in
          check_json "the body" (json {|{"a":1}|}) (member "data" signal);
          check_json "the path" (`String "/call") (member "path" signal);
          Alcotest.(check int) "masc refused" 502 (post other known {|{"a":1}|})))

(* Whoever sent a message that masc did not take is told to try again later. *)
let test_a_message_that_masc_refuses env () =
  Eio.Switch.run (fun sw ->
      let _, port = masc ~sw ~answer:(fun _ -> Some "500 Internal Server Error") env in
      let door = free_port env in
      let frame = Result.get_ok (Websocket.encode ?mask:(Websocket.mask "mask") Websocket.Text "hello") in
      let call () = Eio.Switch.run (fun sw ->
          let flow = Eio.Net.connect ~sw (Eio.Stdenv.net env) (`Tcp (Eio.Net.Ipaddr.V4.loopback, door)) in
          Eio.Flow.copy_string
            (Printf.sprintf "GET / HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\
                             Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\
                             Authorization: Bearer %s\r\n\r\n" door token) flow;
          let reader = Buf_read.of_flow ~max_size:65_536 flow in
          while Buf_read.line reader <> "" do () done;
          Eio.Flow.copy_string frame flow;
          Buf_read.take_all reader) in
      let rec said () = match call () with
        | said -> said
        | exception Eio.Io _ -> Eio.Time.sleep (clock env) 0.05; said () in
      running env [ route port "websocket" (Printf.sprintf "127.0.0.1:%d" door) ~more:with_token ] (fun () ->
          Alcotest.(check string) "a close frame with 1013" "\x88\x02\x03\xf5" (said ())))

(* -- Streams. -- *)

let test_mqtt env () =
  Eio.Switch.run (fun sw ->
      let came, port = masc ~sw env in
      let connections = ref 0 in
      let broker = serve ~sw env (fun flow reader ->
          incr connections;
          let packet () =
            let first = Buf_read.any_char reader in
            let length = Char.code (Buf_read.any_char reader) in
            Char.code first lsr 4, Buf_read.take length reader in
          Alcotest.(check int) "CONNECT" 1 (fst (packet ()));
          Eio.Flow.copy_string "\x20\x02\x00\x00" flow;
          Alcotest.(check int) "SUBSCRIBE" 8 (fst (packet ()));
          let say topic = Result.get_ok (Mqtt.encode_publish ~topic (string_of_int !connections)) in
          (* Then it hangs up, and the bridge comes back. *)
          Eio.Flow.copy_string ("\x90\x03\x00\x01\x00" ^ say "home/door" ^ say "garden/door") flow) in
      running env [ route port "mqtt" (Printf.sprintf "127.0.0.1:%d home/#" broker) ] (fun () ->
          let signal () = let signal = Eio.Stream.take came in member "topic" signal, member "data" signal in
          let check name (topic, data) (topic', data') = check_json name topic topic'; check_json name data data' in
          check "the first connection" (`String "home/door", `Int 1) (signal ());
          check "the next one" (`String "home/door", `Int 2) (signal ())))

let user = "keeper"
let password = " the door's key "

let test_a_login_to_a_broker env () =
  let first_words more =
    Eio.Switch.run (fun sw ->
        let heard = Eio.Stream.create 100 in
        let broker = serve ~sw env (fun _ reader ->
            Buf_read.ensure reader 1;
            Eio.Stream.add heard (Buf_read.take (Buf_read.buffered_bytes reader) reader)) in
        let more = more @ [ "user_env", `String "MASC_TEST_USER"; "password_env", `String "MASC_TEST_PASSWORD" ] in
        running env [ route 1 "mqtt" (Printf.sprintf "127.0.0.1:%d" broker) ~more ] (fun () ->
            Eio.Stream.take heard)) in
  let written text = Printf.sprintf "\000%c%s" (Char.chr (String.length text)) text in
  Alcotest.(check bool) "the name and the password, as they are" true
    (String.ends_with ~suffix:(written user ^ written password) (first_words []));
  (* A TLS record with a handshake in it, and nothing of MQTT. *)
  Alcotest.(check string) "TLS comes first" "\x16\x03" (String.sub (first_words [ "tls", `Bool true ]) 0 2)

let test_sse env () =
  Eio.Switch.run (fun sw ->
      let came, port = masc ~sw env in
      let asked = Eio.Stream.create 10 in
      let events ~of_ flow reader =
        let head = head reader in
        Eio.Stream.add asked (of_, field "authorization" head, field "last-event-id" head);
        Eio.Flow.copy_string
          ("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n"
           ^ "id: 7\ndata: {\"n\":1}\n\n") flow in
      let elsewhere = serve ~sw env (events ~of_:"elsewhere") in
      let first = ref true in
      let home = serve ~sw env (fun flow reader ->
          if !first then begin first := false; events ~of_:"home" flow reader end
          else begin
            let head = head reader in
            Eio.Stream.add asked ("home", field "authorization" head, field "last-event-id" head);
            Eio.Flow.copy_string
              (Printf.sprintf
                 "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:%d/\r\nContent-Length: 0\r\n\r\n"
                 elsewhere) flow
          end) in
      running env [ route port "sse" (Printf.sprintf "http://127.0.0.1:%d/events" home) ~more:with_token ] (fun () ->
          let bearer = Some ("Bearer " ^ token) in
          let asked name expected =
            Alcotest.(check (triple string (option string) (option string))) name expected (Eio.Stream.take asked) in
          asked "at first" ("home", bearer, None);
          check_json "an event" (json {|{"n":1}|}) (member "data" (Eio.Stream.take came));
          asked "again, after the last event" ("home", bearer, Some "7");
          asked "another server gets neither" ("elsewhere", None, None)))

(* -- Watching. -- *)

let often = [ "interval_sec", `Float 0.05 ]

(* Half a page is not a page, and what a server writes in a header does not
   end the bridge. *)
let test_http env () =
  Eio.Switch.run (fun sw ->
      let came, port = masc ~sw env in
      let page text =
        Printf.sprintf "HTTP/1.1 200 OK\r\nETag: caf\xe9\r\nContent-Length: %d\r\n\r\n%s" (String.length text) text in
      let looks = ref 0 in
      let server = serve ~sw env (fun flow reader ->
          let (_ : B.Doors.head) = head reader in
          incr looks;
          Eio.Flow.copy_string
            (match !looks with
             | 1 | 4 -> page "one"
             | 2 -> "HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\none"
             | 3 -> "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\none"
             | _ -> page "two") flow) in
      running env [ route port "http_poll" (Printf.sprintf "http://127.0.0.1:%d/" server) ~more:often ] (fun () ->
          let check name event status etag =
            let signal = Eio.Stream.take came in
            check_json name (`List [ `String event; status; etag ])
              (`List [ member "event" signal; member "status" signal; member "etag" signal ]) in
          check "a page that is cut off" "status_changed" `Null `Null;
          check "the whole page" "status_changed" (`Int 200) `Null;
          check "another page" "content_changed" (`Int 200) (`String "caf\xc3\xa9")))

let commit folder () =
  let git = Printf.sprintf "git -C %s -c user.name=test -c user.email=test@example.com" (Filename.quote folder) in
  Alcotest.(check int) "git commit" 0 (Sys.command (git ^ " commit -q --allow-empty -m one >/dev/null"))

let repository () =
  let folder = Filename.temp_dir "signal-bridge" "" in
  Alcotest.(check int) "git init" 0 (Sys.command (Printf.sprintf "git init -q %s" (Filename.quote folder)));
  commit folder ();
  folder

let test_git env () =
  Eio.Switch.run (fun sw ->
      let came, port = masc ~sw env in
      let folder = repository () in
      running env [ route port "git_watch" folder ~more:often ] (fun () ->
          let signal = ring env came "git_watch" (commit folder) in
          check_json "what changed" (`String "commit_changed") (member "event" signal);
          Alcotest.(check bool) "it names both" true
            (member "head" signal <> member "previous_head" signal && member "head" signal <> `Null)))

let head_of folder =
  let input = Unix.open_process_in (Printf.sprintf "git -C %s rev-parse HEAD" (Filename.quote folder)) in
  let said = input_line input in
  Alcotest.(check bool) "git rev-parse" true (Unix.close_process_in input = Unix.WEXITED 0);
  `String said

(* The first signal from here on that has this in the field. *)
let rec until came field expected signal =
  if member field signal = expected then signal else until came field expected (Eio.Stream.take came)

let hears came field expected = until came field expected (Eio.Stream.take came)

(* Two commits come while masc refuses. Then it hears once where things stand,
   against the head that it knows. *)
let test_masc_catches_up env () =
  Eio.Switch.run (fun sw ->
      let refuses = ref false and taken = ref 0 in
      let came, port = masc ~sw env ~answer:(fun _ ->
          if !refuses then Some "500 Internal Server Error" else begin incr taken; Some "202 Accepted" end) in
      let folder = repository () in
      running env [ route port "git_watch" folder ~more:often ] (fun () ->
          let first = ring env came "git_watch" (commit folder) in
          let known = head_of folder in
          let (_ : Yojson.Safe.t) = until came "head" known first in
          refuses := true;
          commit folder ();
          let (_ : Yojson.Safe.t) = hears came "head" (head_of folder) in
          commit folder ();
          let last = head_of folder in
          check_json "while it refuses" known (member "previous_head" (hears came "head" last));
          taken := 0;
          refuses := false;
          while !taken = 0 do Eio.Time.sleep (clock env) 0.02 done;
          Eio.Time.sleep (clock env) 0.5;
          Alcotest.(check int) "it takes it once" 1 !taken;
          let rec all () = match Eio.Stream.take_nonblocking came with
            | None -> ()
            | Some signal ->
              check_json "from what it knows" (`List [ known; last ])
                (`List [ member "previous_head" signal; member "head" signal ]);
              all () in
          all ()))

(* masc took the signal, but the bridge did not hear so. The next one is the
   same letter, by which masc knows that it has it. *)
let test_a_lost_answer env () =
  Eio.Switch.run (fun sw ->
      let hangs_up = ref false and letters = ref [] in
      let came, port = masc ~sw env ~answer:(fun letter ->
          letters := letter :: !letters;
          if !hangs_up then begin hangs_up := false; None end else Some "202 Accepted") in
      let folder = repository () in
      running env [ route port "git_watch" folder ~more:often ] (fun () ->
          let first = ring env came "git_watch" (commit folder) in
          let (_ : Yojson.Safe.t) = until came "head" (head_of folder) first in
          letters := [];
          hangs_up := true;
          commit folder ();
          let head = head_of folder in
          let (_ : Yojson.Safe.t) = hears came "head" head in
          let (_ : Yojson.Safe.t) = hears came "head" head in
          Eio.Time.sleep (clock env) 0.5;
          match !letters with
          | [ again; once ] ->
            Alcotest.(check bool) "it has an id" true (member "delivery_id" once <> `Null);
            check_json "the same letter" once again
          | letters -> Alcotest.failf "%d letters" (List.length letters)))

(* masc took that a file is there, but the bridge did not hear so. Then the file
   is gone, and masc takes nothing while it starts again. It still hears each
   change, and each once. *)
let test_a_lost_answer_about_what_goes env () =
  Eio.Switch.run (fun sw ->
      let folder = Filename.temp_dir "signal-bridge" "" in
      let make name = Out_channel.with_open_bin (Filename.concat folder name) ignore in
      let is_lost letter = member "path" (member "payload" letter) = `String "lost" in
      let letters = ref [] in
      let came, port = masc ~sw env ~answer:(fun letter ->
          if is_lost letter then letters := letter :: !letters;
          match !letters with
          | [ _ ] when is_lost letter ->
            Sys.remove (Filename.concat folder "lost");
            make "other";
            None
          | [ _; _ ] when is_lost letter -> Some "503 Service Unavailable"
          | _ -> Some "202 Accepted") in
      let files = ref 0 in
      running env [ route port "fs_watch" folder ] (fun () ->
          let another () = incr files; make (Printf.sprintf "a%d" !files) in
          let (_ : Yojson.Safe.t) = ring env came "fs_watch" another in
          make "lost";
          let (_ : Yojson.Safe.t) = hears came "path" (`String "other") in
          make "lost";
          let (_ : Yojson.Safe.t) = hears came "path" (`String "lost") in
          match List.rev !letters with
          | [ once; while_it_starts; again; gone; back ] ->
            check_json "the same letter" once while_it_starts;
            check_json "the same letter once more" once again;
            check_json "each change" (json {|["created","deleted","created"]|})
              (`List (List.map (fun letter -> member "event" (member "payload" letter)) [ once; gone; back ]));
            Alcotest.(check bool) "another letter when it is back" true
              (member "delivery_id" once <> member "delivery_id" back)
          | letters -> Alcotest.failf "%d letters" (List.length letters)))

(* More signals are refused in each look than pass in a second. The one after
   them still comes. *)
let test_refused_signals_hold_nobody env () =
  Eio.Switch.run (fun sw ->
      let is_refused letter = match member "path" (member "payload" letter) with
        | `String path -> String.starts_with ~prefix:"refused" path
        | _ -> false in
      let came, port = masc ~sw env ~answer:(fun letter ->
          Some (if is_refused letter then "500 Internal Server Error" else "202 Accepted")) in
      let folder = Filename.temp_dir "signal-bridge" "" in
      let make name = Out_channel.with_open_bin (Filename.concat folder name) ignore in
      let files = ref 0 in
      running env [ route port "fs_watch" folder ] (fun () ->
          let another () = incr files; make (Printf.sprintf "a%d" !files) in
          let (_ : Yojson.Safe.t) = ring env came "fs_watch" another in
          for number = 1 to 60 do make (Printf.sprintf "refused-%02d" number) done;
          make "the last";
          let last = hears came "path" (`String "the last") in
          check_json "the one after them" (`String "created") (member "event" last)))

(* A link is not a file of the folder: what it leads to may be anywhere. *)
let test_a_link_does_not_ring env () =
  Eio.Switch.run (fun sw ->
      let came, port = masc ~sw env in
      let folder = Filename.temp_dir "signal-bridge" "" and elsewhere = Filename.temp_dir "signal-bridge" "" in
      let make folder name = Out_channel.with_open_bin (Filename.concat folder name) ignore in
      let files = ref 0 in
      running env [ route port "fs_watch" folder ] (fun () ->
          let another () = incr files; make folder (Printf.sprintf "a%d" !files) in
          let (_ : Yojson.Safe.t) = ring env came "fs_watch" another in
          make elsewhere "file";
          Unix.symlink (Filename.concat elsewhere "file") (Filename.concat folder "link");
          (* A look tells its changes by name, so the link would come first. *)
          make folder "z";
          let rec until_z () = match member "path" (Eio.Stream.take came) with
            | `String "z" -> []
            | path -> path :: until_z () in
          Alcotest.(check bool) "the link is not told" false (List.mem (`String "link") (until_z ()))))

(* The bridge takes away the socket that a killed one left, and no other. *)
let test_a_socket_in_use_stays env () =
  let path = Filename.concat (Filename.temp_dir "signal-bridge" "") "signal.sock" in
  Eio.Switch.run (fun sw ->
      let _listening = Eio.Net.listen ~backlog:1 ~sw (Eio.Stdenv.net env) (`Unix path) in
      Alcotest.(check int) "the exit status" 1 (hub env [ route 1 "unix" path ]);
      Alcotest.(check bool) "the socket is still there" true (Sys.file_exists path))

(* A pipe that nobody writes to waits in open, as a serial line does until its
   other side is there. *)
let test_a_silent_device_does_not_hold_the_bridge env () =
  let device = Filename.concat (Filename.temp_dir "signal-bridge" "") "line" in
  Unix.mkfifo device 0o600;
  Alcotest.(check int) "the exit status" 1 (hub env [ route 1 "serial_uart" device ])

let test_no_repository env () =
  Alcotest.(check int) "the exit status" 1
    (hub env [ route 1 "git_watch" (Filename.temp_dir "signal-bridge" "") ])

(* -- Configuration. -- *)

let test_configuration () =
  let env = function
    | "SECRET" -> Some secret
    | "TOKEN" -> Some token
    | _ -> None in
  let read text = Result.is_ok (B.Config.of_text ~env text) in
  let route ?(id = "a") ?(kind = "udp") ?(more = "") () =
    Printf.sprintf {|{"id":%S,"kind":%S,"url":"http://127.0.0.1:8935/x","secret_env":"SECRET"%s}|} id kind more in
  let list routes = "[" ^ String.concat "," routes ^ "]" in
  let check name expected routes = Alcotest.(check bool) name expected (read (list routes)) in
  check "one route" true [ route () ];
  check "two routes" true [ route (); route ~id:"b" () ];
  check "no route" false [];
  check "one id twice" false [ route (); route () ];
  check "an unknown setting" false [ route ~more:{|,"colour":"red"|} () ];
  check "the secret itself" false [ route ~more:{|,"secret":"abc"|} () ];
  check "a secret that is not set" false [ route ~more:{|,"inbound_token_env":"NOTHING"|} () ];
  check "a token that nobody asks for" false [ route ~more:{|,"inbound_token_env":"TOKEN"|} () ];
  check "a password without a name" false [ route ~kind:"mqtt" ~more:{|,"password_env":"SECRET"|} () ];
  check "a password with one" true [ route ~kind:"mqtt" ~more:{|,"user_env":"TOKEN","password_env":"SECRET"|} () ];
  check "a name that nobody asks for" false [ route ~more:{|,"user_env":"TOKEN"|} () ];
  check "TLS that nobody speaks" false [ route ~more:{|,"tls":true|} () ];
  check "a call without a token" false [ route ~kind:"call_poke" () ];
  check "a call with one" true [ route ~kind:"call_poke" ~more:{|,"inbound_token_env":"TOKEN"|} () ];
  check "a call without one, on purpose" true
    [ route ~kind:"call_poke" ~more:{|,"allow_unauthenticated_local":true|} () ];
  Alcotest.(check (result unit string)) "a secret in the place of its name is not repeated"
    (Error {|route "a": secret_env does not name an environment variable|})
    (Result.map ignore (B.Config.of_text ~env
                          {|[{"id":"a","kind":"udp","url":"http://127.0.0.1:8935/x","secret_env":"whsec+/="}]|}));
  check "one input for two" false [ route ~kind:"stdin_pipe" (); route ~id:"b" ~kind:"stdin_pipe" () ]

(* Without a token only this computer gets in, whatever the route allows. *)
let test_an_open_door_stays_here env () =
  Alcotest.(check int) "the exit status" 1
    (hub env [ route 1 "call_poke" "0.0.0.0:0"
                 ~more:[ "allow_unauthenticated_local", `Bool true; "allow_remote_bind", `Bool true ] ])

(* -- What programs tell. -- *)

let test_readings () =
  let devices = List.map (fun (device : B.Readings.device) -> device.id, device.name) in
  let check name expected found = Alcotest.(check (list (pair string string))) name expected (devices found) in
  check "USB on macOS 26" [ "usb|0x05ac|0x1234|S1", "Keyboard" ]
    (B.Readings.ports_of_system_profiler
       {|{"SPUSBHostDataType":[{"_items":[{"_name":"Keyboard","USBDeviceKeyVendorID":"0x05ac",
          "USBDeviceKeyProductID":"0x1234","USBDeviceKeySerialNumber":"S1","USBKeyLocationID":"0x01"}]}]}|});
  check "Bluetooth" [ "AA:BB", "Headphones" ]
    (B.Readings.bluetooth_of_system_profiler
       {|{"SPBluetoothDataType":[{"device_connected":[{"Headphones":{"device_address":"AA:BB"}}]}]}|});
  check "lsusb" [ "usb|1d6b:0002|001:002", "Linux Foundation 2.0 root hub" ]
    (B.Readings.ports_of_lsusb "Bus 001 Device 002: ID 1d6b:0002 Linux Foundation 2.0 root hub\n");
  let power = Alcotest.testable (fun out (power : B.Readings.power) ->
      Format.fprintf out "%s %s %s" (match power.mains with None -> "?" | Some mains -> string_of_bool mains)
        (match power.percent with None -> "?" | Some percent -> string_of_int percent)
        (Option.value power.charging ~default:"?")) ( = ) in
  Alcotest.check power "pmset" { mains = Some false; percent = Some 90; charging = Some "discharging" }
    (B.Readings.power_of_pmset
       "Now drawing from 'Battery Power'\n -InternalBattery-0 (id=1)\t90%; discharging; 1:30 remaining present: true");
  Alcotest.(check (option string)) "Wi-Fi" (Some "home") (B.Readings.wifi_of_ipconfig "  BSSID : a\n  SSID : home\n");
  Alcotest.(check (list (pair int string))) "programs" [ 12, "ffmpeg" ]
    (B.Readings.processes ~own:3 ~name:"FFmpeg"
       ("1 /sbin/launchd\n3 ffmpeg\n4 masc-addon-worker signal-hub --routes ffmpeg\n"
        ^ "5 sudo masc-addon-worker signal-hub --routes ffmpeg\n12 /opt/bin/ffmpeg -i x\n"))

(* A public page that sends the request on to a private address. *)
let test_a_redirect_comes_no_nearer () =
  let place own text ip =
    match B.Web.url text with
    | Error why -> Alcotest.fail why
    | Ok url ->
      B.Web.place ~own:(fun () -> own) url [ Eio.Net.Ipaddr.of_raw ip ] in
  let first own = place own "https://page.example/" "\008\008\008\008" in
  let request = { Signal_follow_laws.at_place = first (Ok []); carries = true; hops = 5 } in
  let next = place (Ok []) "https://inside.example/" "\010\000\000\001" in
  Alcotest.(check bool) "not followed" true
    (Signal_follow_laws.follow String.equal request next = Signal_follow_laws.(Refuse Comes_nearer));
  Alcotest.check_raises "own addresses unread"
    (Failure "the addresses of this computer could not be read")
    (fun () -> ignore (first (Error ()) : string Signal_follow_laws.place));
  let own = Ok [ Own_addresses.V4 (Ipaddr.V4.of_string_exn "8.8.4.4") ] in
  Alcotest.(check bool) "nor from inside to a public address of this computer" true
    (Signal_follow_laws.follow String.equal { request with at_place = next }
       (place own "https://own.example/" "\008\008\004\004") = Signal_follow_laws.(Refuse Comes_nearer));
  let own = Ok [ Own_addresses.V4 (Ipaddr.V4.of_string_exn "10.0.0.9") ] in
  let from_inside ip =
    Signal_follow_laws.follow String.equal { request with at_place = next } (place own "https://lan.example/" ip) in
  Alcotest.(check bool) "nor to a private one" true
    (from_inside "\010\000\000\009" = Signal_follow_laws.(Refuse Comes_nearer));
  Alcotest.(check bool) "but to a neighbour" true
    (match from_inside "\010\000\000\002" with
     | Signal_follow_laws.Follow _ -> true
     | Signal_follow_laws.Refuse _ -> false)

(* The network of this computer, but a name stands for what [names] says and an
   address leads to the port here that [ports] says, or refuses. *)
module Arranged_net = struct
  type tag = [ `Generic | `Unix ]
  type t = { here : tag Eio.Net.ty Eio.Resource.t;
             names : (string * Eio.Net.Ipaddr.v4v6 list) list;
             ports : (Eio.Net.Ipaddr.v4v6 * int) list }

  let listen t ~reuse_addr ~reuse_port ~backlog ~sw address =
    Eio.Net.listen ~reuse_addr ~reuse_port ~backlog ~sw t.here address

  let connect t ~sw = function
    | `Unix _ as address -> Eio.Net.connect ~sw t.here address
    | `Tcp (ip, _) ->
      (match List.assoc_opt ip t.ports with
       | Some port -> Eio.Net.connect ~sw t.here (`Tcp (Eio.Net.Ipaddr.V4.loopback, port))
       | None -> raise (Unix.Unix_error (Unix.ECONNREFUSED, "connect", "")))

  let datagram_socket t ~reuse_addr ~reuse_port ~sw address =
    Eio.Net.datagram_socket ~reuse_addr ~reuse_port ~sw t.here address

  let getaddrinfo t ~service name =
    List.map (fun ip -> `Tcp (ip, int_of_string service)) (List.assoc name t.names)

  let getnameinfo t address = Eio.Net.getnameinfo t.here address
end

let with_net (env : Eio_unix.Stdenv.base) net : Eio_unix.Stdenv.base = object
  method stdin = env#stdin
  method stdout = env#stdout
  method stderr = env#stderr
  method net = net
  method domain_mgr = env#domain_mgr
  method process_mgr = env#process_mgr
  method clock = env#clock
  method mono_clock = env#mono_clock
  method fs = env#fs
  method cwd = env#cwd
  method secure_random = env#secure_random
  method debug = env#debug
  method backend_id = env#backend_id
end

(* A name that stands for a public and a private address: what counts is the one
   that the request reached. *)
let test_a_redirect_from_the_address_reached env () =
  let ip raw : Eio.Net.Ipaddr.v4v6 = Eio.Net.Ipaddr.of_raw raw in
  let outside = ip "\008\008\008\008" and inside = ip "\010\000\000\001" and further_in = ip "\010\000\000\002" in
  Eio.Switch.run (fun sw ->
      let answers text = serve ~sw env (fun flow reader ->
          let (_ : B.Doors.head) = head reader in
          Eio.Flow.copy_string text flow) in
      let redirects =
        answers "HTTP/1.1 302 Found\r\nLocation: http://inside.example/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" in
      let page = answers "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" in
      let get reached =
        let net = Eio.Resource.T
            ({ Arranged_net.here = env#net;
               names = [ "both.example", [ outside; inside ]; "inside.example", [ further_in ] ];
               ports = (further_in, page) :: List.map (fun ip -> ip, redirects) reached },
             Eio.Net.Pi.network (module Arranged_net)) in
        match B.Web.url "http://both.example/" with
        | Error why -> Alcotest.fail why
        | Ok url ->
          B.Web.get (B.Web.create (with_net env net)) url ~headers:[] ~own:[]
            (fun (answer : B.Web.answer) -> answer.status) in
      Alcotest.check_raises "reached outside, it stays outside"
        (Failure "a redirect leads to an address nearer to this computer")
        (fun () -> ignore (get [ outside; inside ] : int));
      Alcotest.(check int) "reached inside, it may stay inside" 200 (get [ inside ]))

(* The server sends / on to [location] and answers 200 to /next. What stands at the
   private address of the same name answers 500. *)
let test_a_redirect_leaves_out_the_nearer_address env () =
  let outside = Eio.Net.Ipaddr.of_raw "\008\008\008\008" and inside = Eio.Net.Ipaddr.of_raw "\010\000\000\001" in
  Eio.Switch.run (fun sw ->
      let answers answer = serve ~sw env (fun flow reader ->
          Eio.Flow.copy_string
            (Printf.sprintf "HTTP/1.1 %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" (answer (head reader)))
            flow) in
      let get ~location ~private_one first =
        let public = answers (fun (head : B.Doors.head) ->
            if String.equal head.target "/next" then "200 OK" else "302 Found\r\nLocation: " ^ location) in
        let ports = (outside, public)
                    :: (if private_one then [ inside, answers (fun _ -> "500 Internal Server Error") ] else []) in
        let net = Eio.Resource.T
            ({ Arranged_net.here = env#net; ports;
               names = [ "both.example", [ inside; outside ]; "outside.example", [ outside ] ] },
             Eio.Net.Pi.network (module Arranged_net)) in
        match B.Web.url first with
        | Error why -> Alcotest.fail why
        | Ok url ->
          B.Web.get (B.Web.create (with_net env net)) url ~headers:[] ~own:[]
            (fun (answer : B.Web.answer) -> answer.status) in
      Alcotest.(check int) "within the server that was reached outside" 200
        (get ~location:"/next" ~private_one:false "http://both.example/");
      Alcotest.(check int) "to another name, at its public address alone" 200
        (get ~location:"http://both.example/next" ~private_one:true "http://outside.example/"))

let () =
  Unix.putenv "MASC_TEST_SECRET" secret;
  Unix.putenv "MASC_TEST_TOKEN" token;
  Unix.putenv "MASC_SIGNAL_HTTP_TOKEN" token;
  Unix.putenv "MASC_TEST_USER" user;
  Unix.putenv "MASC_TEST_PASSWORD" password;
  Eio_main.run (fun env ->
      let case name test = Alcotest.test_case name `Quick test in
      Alcotest.run "signal_bridge"
        [ "configuration", [ case "routes" test_configuration;
                             case "an open door stays on this computer" (test_an_open_door_stays_here env) ];
          "signals", [ case "ports and sockets" (test_ports env); case "a call" (test_call env);
                       case "a message that masc refuses" (test_a_message_that_masc_refuses env);
                       case "a socket in use" (test_a_socket_in_use_stays env);
                       case "MQTT comes back" (test_mqtt env);
                       case "a login to a broker" (test_a_login_to_a_broker env);
                       case "events and a redirect" (test_sse env);
                       case "a redirect comes no nearer" test_a_redirect_comes_no_nearer;
                       case "a redirect from the address reached" (test_a_redirect_from_the_address_reached env);
                       case "a redirect leaves out the nearer address"
                         (test_a_redirect_leaves_out_the_nearer_address env) ];
          "watching", [ case "a page" (test_http env); case "a commit" (test_git env);
                        case "no repository" (test_no_repository env);
                        case "a silent device" (test_a_silent_device_does_not_hold_the_bridge env);
                        case "what masc missed" (test_masc_catches_up env);
                        case "a lost answer" (test_a_lost_answer env);
                        case "a lost answer about what goes" (test_a_lost_answer_about_what_goes env);
                        case "refused signals" (test_refused_signals_hold_nobody env);
                        case "a link" (test_a_link_does_not_ring env) ];
          "readings", [ case "what programs tell" test_readings ] ])
