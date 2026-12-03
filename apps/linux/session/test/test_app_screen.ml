(* App_screen: connecting, the Keeper list, and the chats it opens. *)

open Masc_desktop_chat
open Masc_desktop_session
open Masc_desktop_store
module A = App_screen

let settings : Settings.t = { server = Uri.of_string "http://127.0.0.1:8935/"; token = "t-1" }
let server = Worker.server_of settings
let saved_records ?(for_settings = settings) records unreadable =
  Worker.Saved_records { destination = Settings.destination for_settings; loaded = Ok { records; unreadable } }


let command_names commands =
  List.map
    (function
      | Worker.Load_settings -> "load settings"
      | Connect _ -> "connect"
      | Read_roster _ -> "roster"
      | Chat { keeper; request = Read_history _; server = _ } -> "history " ^ keeper
      | Chat { keeper; request = Send _; server = _ } -> "send " ^ keeper
      | Chat { keeper; request = Run { record; _ }; server = _ } -> Printf.sprintf "run %s %s" keeper record.request_id
      | Quit -> "quit")
    commands

let check name expected (_, commands) = Alcotest.(check (list string)) name expected (command_names commands)

let is_form (t : A.t) =
  match A.connection t with
  | Disconnected _ -> true
  | Loading | Connected _ -> false

let problem (t : A.t) =
  match A.connection t with
  | Disconnected { problem; server_text = _ } -> problem
  | Loading | Connected _ -> None

let connected () =
  let t, first = A.start () in
  Alcotest.(check (list string)) "reads the settings" [ "load settings" ] (command_names first);
  let t, read = A.answer t (Settings_loaded (Ok settings)) in
  Alcotest.(check (list string)) "reads the list" [ "roster" ] (command_names read);
  t

let the_form () =
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Error No_server)) in
  Alcotest.(check bool) "the form" true (is_form t);
  Alcotest.(check (option string)) "nothing to say the first time" None (problem t);
  let t', none = A.connect t ~server_text:"ftp://x" ~token:"t" in
  Alcotest.(check (list string)) "a bad address" [] (command_names none);
  Alcotest.(check bool) "says so" true (problem t' <> None);
  check "a blank token" [] (A.connect t ~server_text:"http://h:1" ~token:"  ");
  check "both" [ "connect" ] (A.connect t ~server_text:" http://h:1 " ~token:" t ");
  let t, _ = A.answer t (Connected (Ok settings)) in
  Alcotest.(check bool) "connected" false (is_form t)

let form_address (t : A.t) =
  match A.connection t with
  | Disconnected { server_text; problem = _ } -> Some server_text
  | Loading | Connected _ -> None

(* Without a token the form keeps the address that was saved. *)
let saved_address_without_token () =
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Error (No_token (Uri.of_string "https://masc.example:9443/")))) in
  Alcotest.(check (option string)) "the saved address" (Some "https://masc.example:9443/") (form_address t);
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Error No_server)) in
  Alcotest.(check (option string)) "masc's own without one" (Some A.default_server) (form_address t)

let reply ?(server = server) keeper reply = Worker.Chat_reply { destination = Worker.destination_of server; keeper; reply }
let event ?server keeper request_id event = reply ?server keeper (Chat_screen.Event { request_id; event })
let send t keeper text = A.act t keeper (fun chat -> Chat_screen.send (Chat_screen.edit_draft chat text))

let record keeper request_id : Chat_operation.record =
  let body = Stream_request.body (Stream_request.make ~keeper ~request_id ~message:"hi") ~since_seq:None in
  { keeper; request_id; body; accepted = true }

let activity t keeper =
  match Option.map (fun (chat : Chat_screen.t) -> chat.activity) (A.chat t keeper) with
  | Some Idle -> "idle"
  | Some (Saving _) -> "saving"
  | Some (Running request_id) -> "running " ^ request_id
  | Some Reloading_after_end -> "reloading"
  | None -> "no chat"

(* A chat with message [request_id] streaming. *)
let streaming t keeper request_id =
  let t, _ = A.select t keeper in
  let t, _ = send t keeper "hi" in
  let t, _ = A.answer t (reply keeper (Started { request_id; text = "hi" })) in
  Alcotest.(check string) "streaming" ("running " ^ request_id) (activity t keeper);
  t

(* Review P1, case A: the message ends while the form is up. The chat
   takes the end, its page read waits, and goes with the next connect. *)
let ended_while_disconnected () =
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.disconnect t in
  let t, none = A.answer t (event "imp" "op-1" (Ended Finished)) in
  Alcotest.(check (list string)) "nothing goes without a connection" [] (command_names none);
  Alcotest.(check string) "the chat took the end" "reloading" (activity t "imp");
  let t, flushed = A.answer t (Connected (Ok settings)) in
  Alcotest.(check (list string)) "the page read goes with the connect" [ "roster"; "history imp" ] (command_names flushed);
  let page =
    Keeper_chat_wire_j.keeper_chat_history_page_of_string
      {|{"schema":"masc.keeper_chat_history.page.v2","messages":[],"has_more":false,"next_cursor":null}|}
  in
  let t, _ = A.answer t (reply "imp" (History { read = After_end; page = Ok page })) in
  Alcotest.(check string) "idle again" "idle" (activity t "imp");
  check "and it sends" [ "send imp" ] (send t "imp" "next")

(* Review P1, case B: two runs stop for sign-in. The second refusal comes
   with the form up and still stops its chat, so both resume after the
   connect. *)
let two_refusals () =
  let t = streaming (streaming (connected ()) "imp" "op-1") "elf" "op-2" in
  let t, _ = A.answer t (event "imp" "op-1" (Sign_in Chat_operation.nothing_shown)) in
  Alcotest.(check bool) "back to the form" true (is_form t);
  let t, _ = A.answer t (event "elf" "op-2" (Sign_in Chat_operation.nothing_shown)) in
  Alcotest.(check string) "the second chat stopped too" "idle" (activity t "elf");
  let t, _ = A.answer t (Connected (Ok settings)) in
  let _, resumed = A.answer t (saved_records [ record "imp" "op-1"; record "elf" "op-2" ] []) in
  Alcotest.(check (list string)) "both resume" [ "run imp op-1"; "run elf op-2" ] (command_names resumed)

let old_token_refused () =
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.disconnect t in
  let newer : Settings.t = { settings with token = "t-2" } in
  let t, _ = A.answer t (Connected (Ok newer)) in
  let t, again = A.answer t (event "imp" "op-1" (Sign_in Chat_operation.nothing_shown)) in
  Alcotest.(check bool) "still connected" false (is_form t);
  Alcotest.(check (list string)) "a different credential never adopts the old run" [] (command_names again);
  Alcotest.(check string) "the old chat is parked" "no chat" (activity t "imp");
  let newer_server = Worker.server_of newer in
  let t, _ = A.answer t (Roster { destination = Worker.destination_of server; roster = Error Token_refused }) in
  Alcotest.(check bool) "an old list read does not either" false (is_form t);
  let t, _ = A.answer t (Roster { destination = Worker.destination_of newer_server; roster = Error Token_refused }) in
  Alcotest.(check bool) "the token in use does" true (is_form t);
  let t, _ = A.answer t (Connected (Ok settings)) in
  check "the original credential can still resume" [ "run imp op-1" ]
    (A.answer t (saved_records [ record "imp" "op-1" ] []))

let saved_records_resume () =
  let t = connected () in
  let body = Stream_request.body (Stream_request.make ~keeper:"imp" ~request_id:"op-1" ~message:"hi") ~since_seq:None in
  let record : Chat_operation.record = { keeper = "imp"; request_id = "op-1"; body; accepted = true } in
  let unreadable : Operation_store.unreadable = { name = "bad.json"; problem = Not_read "EACCES" } in
  let t, commands = A.answer t (saved_records [ record ] [ unreadable ]) in
  Alcotest.(check (list string)) "opens the chat and runs" [ "history imp"; "run imp op-1" ] (command_names commands);
  Alcotest.(check bool) "says what it left, and why" true
    (match A.notice t with
     | Some notice -> String.ends_with ~suffix:"bad.json(읽지 못했어요: EACCES)" notice
     | None -> false)

let switch_server () =
  let other : Settings.t = { settings with server = Uri.of_string "http://127.0.0.1:8936/" } in
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.act t "imp" (fun chat -> (Chat_screen.edit_draft chat "A's draft", [])) in
  let t, _ = A.disconnect t in
  let t, _ = A.answer t (Connected (Ok other)) in
  Alcotest.(check (option string)) "selection stays on its own server" None (A.selected t);
  let t, read = A.select t "imp" in
  Alcotest.(check (list string)) "same-named Keeper gets its own history" [ "history imp" ] (command_names read);
  let draft t = Option.map (fun (chat : Chat_screen.t) -> chat.draft) (A.chat t "imp") in
  Alcotest.(check (option string)) "new server never shows the old draft" (Some "") (draft t);
  let t, ended = A.answer t (event "imp" "op-1" (Ended Finished)) in
  Alcotest.(check (list string)) "old run does not request history from this server" [] (command_names ended);
  Alcotest.(check string) "old run does not change new chat" "idle" (activity t "imp");
  let t, _ = A.answer t (Roster { destination = Worker.destination_of server; roster = Error Token_refused }) in
  Alcotest.(check bool) "old auth error leaves B connected" false (is_form t);
  let t, stale = A.answer t (saved_records [ record "imp" "op-1" ] []) in
  Alcotest.(check (list string)) "stale record load cannot resume on this server" [] (command_names stale);
  let t, _ = A.disconnect t in
  let t, flushed = A.answer t (Connected (Ok settings)) in
  Alcotest.(check (list string)) "A's deferred read stays with A" [ "roster"; "history imp" ] (command_names flushed);
  Alcotest.(check (option string)) "A retains its draft on return" (Some "A's draft") (draft t)

let token_refused_once () =
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.answer t (event "imp" "op-1" (Sign_in Chat_operation.nothing_shown)) in
  Alcotest.(check bool) "back to the form" true (is_form t);
  let t, _ = A.answer t (Connected (Ok settings)) in
  let t, _ = A.answer t (reply "imp" (History { read = Latest; page = Error (No_answer Chat_operation.Went_quiet) })) in
  Alcotest.(check bool) "a later reply does not send it back" false (is_form t)

let roster_refused () =
  let t = connected () in
  let t, _ = A.answer t (Roster { destination = Worker.destination_of server; roster = Error Token_refused }) in
  Alcotest.(check bool) "back to the form" true (is_form t);
  Alcotest.(check bool) "says why" true (problem t <> None)

let not_connected () =
  let t, _ = A.start () in
  check "no chat before connecting" [] (A.select t "imp");
  check "no roster" [] (A.refresh_roster t)

let () =
  Alcotest.run "app_screen"
    [
      ( "app",
        [
          Alcotest.test_case "the form" `Quick the_form;
          Alcotest.test_case "saved address without a token" `Quick saved_address_without_token;
          Alcotest.test_case "saved records resume" `Quick saved_records_resume;
          Alcotest.test_case "token refused once" `Quick token_refused_once;
          Alcotest.test_case "ended while disconnected" `Quick ended_while_disconnected;
          Alcotest.test_case "two refusals" `Quick two_refusals;
          Alcotest.test_case "an old token refused" `Quick old_token_refused;
          Alcotest.test_case "server switches isolate chats, replies and saved work" `Quick switch_server;
          Alcotest.test_case "roster refused" `Quick roster_refused;
          Alcotest.test_case "not connected" `Quick not_connected;
        ] );
    ]
