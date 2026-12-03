(* App_screen: connecting, the Keeper list, and the chats it opens. *)

open Masc_desktop_chat
open Masc_desktop_session
open Masc_desktop_store
module A = App_screen

let settings : Settings.t = { server = Uri.of_string "http://127.0.0.1:8935/"; token = "t-1" }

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
  match t.connection with
  | Disconnected _ -> true
  | Loading | Connected _ -> false

let problem (t : A.t) =
  match t.connection with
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
  match t.connection with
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

let saved_records_resume () =
  let t = connected () in
  let body = Stream_request.body (Stream_request.make ~keeper:"imp" ~request_id:"op-1" ~message:"hi") ~since_seq:None in
  let record : Chat_operation.record = { keeper = "imp"; request_id = "op-1"; body; accepted = true } in
  let unreadable : Operation_store.unreadable = { name = "bad.json"; problem = Not_read "EACCES" } in
  let t, commands = A.answer t (Saved_records (Ok { records = [ record ]; unreadable = [ unreadable ] })) in
  Alcotest.(check (list string)) "opens the chat and runs" [ "history imp"; "run imp op-1" ] (command_names commands);
  Alcotest.(check bool) "says what it left, and why" true
    (match t.notice with
     | Some notice -> String.ends_with ~suffix:"bad.json(읽지 못했어요: EACCES)" notice
     | None -> false)

let token_refused_once () =
  let t = connected () in
  let t, _ = A.select t "imp" in
  let t, _ = A.act t "imp" (fun chat -> Chat_screen.send (Chat_screen.edit_draft chat "hi")) in
  let t, _ = A.answer t (Chat_reply { keeper = "imp"; reply = Started { request_id = "op-1"; text = "hi" } }) in
  let t, _ =
    A.answer t (Chat_reply { keeper = "imp"; reply = Event { request_id = "op-1"; event = Sign_in Chat_operation.nothing_shown } })
  in
  Alcotest.(check bool) "back to the form" true (is_form t);
  let t, _ = A.answer t (Connected (Ok settings)) in
  let t, _ =
    A.answer t
      (Chat_reply
         { keeper = "imp"; reply = History { read = Latest; page = Error (No_answer Chat_operation.Went_quiet) } })
  in
  Alcotest.(check bool) "a later reply does not send it back" false (is_form t)

let roster_refused () =
  let t = connected () in
  let t, _ = A.answer t (Roster (Error Token_refused)) in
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
          Alcotest.test_case "roster refused" `Quick roster_refused;
          Alcotest.test_case "not connected" `Quick not_connected;
        ] );
    ]
