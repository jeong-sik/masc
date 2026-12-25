(* App_screen: connecting, whom the token belongs to, the Keeper list, and
   the chats each connection's scope opens. *)

open Masc_desktop_chat
open Masc_desktop_net
open Masc_desktop_session
open Masc_desktop_store
module A = App_screen

let settings : Settings.t = { server = Uri.of_string "http://127.0.0.1:8935/"; credential = Token "t-1" }

(* What a token's requests carry. A workspace's come from its sign-in. *)
let server_of (settings : Settings.t) : Http_exchange.server =
  match settings.credential with
  | Token token -> { base_uri = settings.server; credential = Bearer token }
  | Workspace _ -> Alcotest.fail "a workspace's credential comes from its sign-in"

let server = server_of settings

let scope_of (server : Http_exchange.server) id =
  Connection_scope.make ~server:server.base_uri { kind = Human; id }

(* The window's first connection: account u-1 on masc's own address. *)
let mine : Worker.connection = { server; scope = scope_of server "u-1" }

let command_names commands =
  List.map
    (function
      | Worker.Load_settings -> "load settings"
      | Connect _ -> "connect"
      | Identify _ -> "identify"
      | Load_records _ -> "load records"
      | Read_roster _ -> "roster"
      | Chat { keeper; request = Read_history _; connection = _ } -> "history " ^ keeper
      | Chat { keeper; request = Send _; connection = _ } -> "send " ^ keeper
      | Chat { keeper; request = Run { record; _ }; connection = _ } -> Printf.sprintf "run %s %s" keeper record.request_id
      | Quit -> "quit")
    commands

(* The token each chat command goes with. *)
let chat_tokens commands =
  List.filter_map
    (function
      | Worker.Chat { connection; keeper = _; request = _ } -> (
        match connection.server.credential with
        | Bearer token -> Some token
        | Session { cookie; csrf = _ } -> Some cookie)
      | Load_settings | Connect _ | Identify _ | Load_records _ | Read_roster _ | Quit -> None)
    commands

(* What the form saves, as text. *)
let saved commands =
  List.filter_map
    (function
      | Worker.Connect { server; credential = Workspace folder } ->
        Some (Printf.sprintf "%s workspace %s" (Uri.to_string server) folder)
      | Connect { server; credential = Token token } -> Some (Printf.sprintf "%s token %s" (Uri.to_string server) token)
      | Load_settings | Identify _ | Load_records _ | Read_roster _ | Chat _ | Quit -> None)
    commands

let check name expected (_, commands) = Alcotest.(check (list string)) name expected (command_names commands)

let state t =
  match A.connection t with
  | Loading -> "loading"
  | Disconnected _ -> "form"
  | Identifying _ -> "identifying"
  | Unidentified _ -> "unidentified"
  | Connected _ -> "connected"

let is_form t = state t = "form"

let problem t =
  match A.connection t with
  | Disconnected { problem; server_text = _ } -> problem
  | Loading | Identifying _ | Unidentified _ | Connected _ -> None

(* Settings saved for [settings], then whoami names [id]. *)
let connect_as ?(settings = settings) t id =
  let t, asked = A.answer t (Settings_saved (Ok settings)) in
  Alcotest.(check (list string)) "asks whom the token belongs to" [ "identify" ] (command_names asked);
  let server = server_of settings in
  A.answer t (Identified { settings; result = Ok { server; scope = scope_of server id } })

let connected () =
  let t, first = A.start () in
  Alcotest.(check (list string)) "reads the settings" [ "load settings" ] (command_names first);
  let t, asked = A.answer t (Settings_loaded (Ok settings)) in
  Alcotest.(check (list string)) "asks whom the token belongs to" [ "identify" ] (command_names asked);
  let t, read = A.answer t (Identified { settings; result = Ok mine }) in
  Alcotest.(check (list string)) "reads the list and the records" [ "roster"; "load records" ] (command_names read);
  t

let the_form () =
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Error No_server)) in
  Alcotest.(check bool) "the form" true (is_form t);
  Alcotest.(check (option string)) "nothing to say the first time" None (problem t);
  let t', none = A.connect t ~server_text:"ftp://x" ~credential:(Token "t") in
  Alcotest.(check (list string)) "a bad address" [] (command_names none);
  Alcotest.(check bool) "says so" true (problem t' <> None);
  let stays name credential server_text =
    let t', none = A.connect t ~server_text ~credential in
    Alcotest.(check (list string)) name [] (command_names none);
    Alcotest.(check bool) (name ^ ": says so") true (problem t' <> None)
  in
  stays "a blank token" (Token "  ") "http://h:1";
  stays "a blank workspace" (Workspace " ") "http://127.0.0.1:8935";
  stays "a relative workspace" (Workspace "me/work") "http://127.0.0.1:8935";
  stays "a workspace for another computer" (Workspace "/w") "http://h:1";
  let saves name credential server_text expected =
    Alcotest.(check (list string)) name [ expected ] (saved (snd (A.connect t ~server_text ~credential)))
  in
  saves "a token" (Token " t ") " http://h:1 " "http://h:1 token t";
  saves "a workspace" (Workspace " /home/me/work ") "http://localhost:8935" "http://localhost:8935 workspace /home/me/work";
  let t, _ = connect_as t "u-1" in
  Alcotest.(check string) "connected" "connected" (state t)

let form_address t =
  match A.connection t with
  | Disconnected { server_text; problem = _ } -> Some server_text
  | Loading | Identifying _ | Unidentified _ | Connected _ -> None

(* Without a usable credential the form keeps the address that was saved. *)
let saved_address_without_token () =
  let saved_address = Uri.of_string "https://masc.example:9443/" in
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Error (Bad_credential { server = saved_address; problem = Blank_token }))) in
  Alcotest.(check (option string)) "the saved address" (Some "https://masc.example:9443/") (form_address t);
  Alcotest.(check (option string)) "nothing to say about a blank one" None (problem t);
  let t, _ = A.start () in
  let t, _ =
    A.answer t (Settings_loaded (Error (Bad_credential { server = saved_address; problem = Relative_workspace "w" })))
  in
  Alcotest.(check (option string)) "the saved address, again" (Some "https://masc.example:9443/") (form_address t);
  Alcotest.(check bool) "says why the folder is not used" true (problem t <> None);
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Error No_server)) in
  Alcotest.(check (option string)) "masc's own without one" (Some A.default_server) (form_address t)

(* whoami refuses the token, or does not answer; an answer for a connect
   the window has left changes nothing. *)
let identify_failures () =
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Ok settings)) in
  let t, _ = A.answer t (Identified { settings; result = Error (Whoami (No_answer Chat_operation.Went_quiet)) }) in
  Alcotest.(check string) "the server did not say" "unidentified" (state t);
  Alcotest.(check (option string)) "no list" None (Option.map (fun _ -> "list") (A.roster t));
  let t, again = A.refresh_roster t in
  Alcotest.(check (list string)) "refresh asks again" [ "identify" ] (command_names again);
  let t, _ = A.answer t (Identified { settings; result = Error (Whoami Token_refused) }) in
  Alcotest.(check bool) "a refused token goes back to the form" true (is_form t);
  Alcotest.(check (option string)) "says it was the token" (Some (Notice_text.credential_refused settings.credential))
    (problem t);
  let other : Settings.t = { server = Uri.of_string "http://127.0.0.1:9935/"; credential = Token "t-9" } in
  let t, _ = A.answer t (Settings_saved (Ok other)) in
  let t, none = A.answer t (Identified { settings; result = Ok mine }) in
  Alcotest.(check (list string)) "the old connect's answer" [] (command_names none);
  Alcotest.(check string) "still asking the new server" "identifying" (state t)

let reply ?(connection = mine) keeper reply = Worker.Chat_reply { connection; keeper; reply }
let asked_history kind commands =
  match List.filter_map (function
    | Worker.Chat { request = Read_history read; connection; keeper } when read.page_kind = kind ->
      Some (fun page -> reply ~connection keeper (History { read; page }))
    | Chat { request = Read_history _ | Send _ | Run _; _ }
    | Load_settings | Connect _ | Identify _ | Load_records _ | Read_roster _ | Quit -> None) commands with
  | [ answer ] -> answer
  | _ -> Alcotest.fail "expected exactly one request for this history page"

let event ?connection keeper request_id event = reply ?connection keeper (Chat_screen.Event { request_id; event })
let send t keeper text = A.act t keeper (fun chat -> Chat_screen.send (Chat_screen.edit_draft chat text))

let record keeper request_id : Chat_operation.record =
  let body = Stream_request.body (Stream_request.make ~keeper ~request_id ~message:"hi") ~since_seq:None in
  { keeper; request_id; body; accepted = true }

let records scope list = Worker.Saved_records { scope; loaded = Ok { records = list; unreadable = [] } }

let activity t keeper =
  match Option.map (fun (chat : Chat_screen.t) -> chat.activity) (A.chat t keeper) with
  | Some Idle -> "idle"
  | Some (Saving _) -> "saving"
  | Some (Running request_id) -> "running " ^ request_id
  | Some Reloading_after_end -> "reloading"
  | None -> "no chat"

let draft t keeper = Option.map (fun (chat : Chat_screen.t) -> chat.draft) (A.chat t keeper)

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
  Alcotest.(check string) "no chat shown on the form" "no chat" (activity t "imp");
  let t, flushed = connect_as t "u-1" in
  Alcotest.(check (list string))
    "the page read goes with the connect" [ "roster"; "history imp"; "load records" ] (command_names flushed);
  Alcotest.(check string) "the chat took the end" "reloading" (activity t "imp");
  let page =
    Keeper_chat_wire_j.keeper_chat_history_page_of_string
      {|{"schema":"masc.keeper_chat_history.page.v2","messages":[],"has_more":false,"next_cursor":null}|}
  in
  let t, _ = A.answer t (asked_history After_end flushed (Ok page)) in
  Alcotest.(check string) "idle again" "idle" (activity t "imp");
  check "and it sends" [ "send imp" ] (send t "imp" "next")

(* Review P1, case B: two runs stop for sign-in. The second refusal comes
   with the form up and still stops its chat, so both resume after the
   connect. *)
let two_refusals () =
  let t = streaming (streaming (connected ()) "imp" "op-1") "elf" "op-2" in
  let t, _ = A.answer t (event "imp" "op-1" (Sign_in (Replay_after_lookup Chat_operation.nothing_shown))) in
  Alcotest.(check bool) "back to the form" true (is_form t);
  let t, _ = A.answer t (event "elf" "op-2" (Sign_in (Replay_after_lookup Chat_operation.nothing_shown))) in
  let t, _ = connect_as t "u-1" in
  Alcotest.(check string) "the second chat stopped too" "idle" (activity t "elf");
  let _, resumed = A.answer t (records mine.scope [ record "imp" "op-1"; record "elf" "op-2" ]) in
  Alcotest.(check (list string)) "both resume" [ "run imp op-1"; "run elf op-2" ] (command_names resumed)

(* Review P3: a refusal of the token the window left does not send it back
   to the form; the stopped run resumes with the token of the same
   account it has now. *)
let old_token_refused () =
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.disconnect t in
  let newer : Settings.t = { settings with credential = Token "t-2" } in
  let t, _ = connect_as ~settings:newer t "u-1" in
  Alcotest.(check string) "the same account's chat" "running op-1" (activity t "imp");
  let t, again = A.answer t (event "imp" "op-1" (Sign_in (Replay_after_lookup Chat_operation.nothing_shown))) in
  Alcotest.(check bool) "still connected" false (is_form t);
  Alcotest.(check (list string)) "reads the records again" [ "load records" ] (command_names again);
  let t, _ = A.answer t (Roster { connection = mine; roster = Error Token_refused }) in
  Alcotest.(check bool) "an old list read does not either" false (is_form t);
  let now : Worker.connection = { mine with server = server_of newer } in
  let t, _ = A.answer t (event ~connection:now "imp" "op-1" (Sign_in (Replay_after_lookup Chat_operation.nothing_shown))) in
  Alcotest.(check bool) "the token in use does" true (is_form t)

(* Review P2 of #56877: another server with a Keeper of the same name
   shows none of the first one's chat, draft or records. The first one's
   run goes on; its reply and its records stay with its chat, and come
   back with that server. *)
let another_server () =
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.act t "imp" (fun chat -> (Chat_screen.edit_draft chat "half typed", [])) in
  let t, _ = A.disconnect t in
  let elsewhere : Settings.t = { server = Uri.of_string "http://127.0.0.1:9935/"; credential = Token "t-9" } in
  let t, _ = connect_as ~settings:elsewhere t "u-1" in
  Alcotest.(check string) "no chat of the first server" "no chat" (activity t "imp");
  let t, opened = A.select t "imp" in
  Alcotest.(check (list string)) "a new chat reads this server's page" [ "history imp" ] (command_names opened);
  Alcotest.(check (list string)) "with this server's token" [ "t-9" ] (chat_tokens opened);
  Alcotest.(check (option string)) "an empty draft" (Some "") (draft t "imp");
  let t, none = A.answer t (event "imp" "op-1" (Ended Finished)) in
  Alcotest.(check (list string)) "the first server's page read waits for it" [] (command_names none);
  Alcotest.(check string) "this server's chat did not take the end" "idle" (activity t "imp");
  let t, none = A.answer t (records mine.scope [ record "imp" "op-2" ]) in
  Alcotest.(check (list string)) "the first server's records do not run here" [] (command_names none);
  let t, _ = A.disconnect t in
  let t, back = connect_as t "u-1" in
  Alcotest.(check (list string))
    "back on the first server, its page read goes" [ "roster"; "history imp"; "load records" ] (command_names back);
  Alcotest.(check (list string)) "with its token" [ "t-1" ] (chat_tokens back);
  Alcotest.(check (option string)) "its draft" (Some "half typed") (draft t "imp");
  Alcotest.(check string) "its chat" "reloading" (activity t "imp")

(* Another account's token on the same server starts with none of the
   first account's chats, and the first account's refusal neither sends
   the window back nor reads this account's records. *)
let another_account () =
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.disconnect t in
  let theirs : Settings.t = { settings with credential = Token "t-other" } in
  let t, _ = connect_as ~settings:theirs t "u-2" in
  Alcotest.(check string) "no chat of the first account" "no chat" (activity t "imp");
  let t, none = A.answer t (event "imp" "op-1" (Sign_in (Replay_after_lookup Chat_operation.nothing_shown))) in
  Alcotest.(check bool) "still connected" false (is_form t);
  Alcotest.(check (list string)) "nothing read for it" [] (command_names none)

let saved_records_resume () =
  let t = connected () in
  let unreadable : Operation_store.unreadable = { name = "bad.json"; problem = Not_read "EACCES" } in
  let t, commands =
    A.answer t (Saved_records { scope = mine.scope; loaded = Ok { records = [ record "imp" "op-1" ]; unreadable = [ unreadable ] } })
  in
  Alcotest.(check (list string)) "opens the chat and runs" [ "history imp"; "run imp op-1" ] (command_names commands);
  Alcotest.(check bool) "says what it left, and why" true
    (match A.notice t with
     | Some notice -> String.ends_with ~suffix:"bad.json(읽지 못했습니다: EACCES)" notice
     | None -> false)

let token_refused_once () =
  let t = streaming (connected ()) "imp" "op-1" in
  let t, _ = A.answer t (event "imp" "op-1" (Sign_in (Replay_after_lookup Chat_operation.nothing_shown))) in
  Alcotest.(check bool) "back to the form" true (is_form t);
  let t, commands = connect_as t "u-1" in
  let t, _ = A.answer t (asked_history Latest commands (Error (No_answer Chat_operation.Went_quiet))) in
  Alcotest.(check bool) "a later reply does not send it back" false (is_form t)

let roster_refused () =
  let t = connected () in
  let t, _ = A.answer t (Roster { connection = mine; roster = Error Token_refused }) in
  Alcotest.(check bool) "back to the form" true (is_form t);
  Alcotest.(check bool) "says why" true (problem t <> None)

(* A workspace on this computer: the worker signs in and the requests
   carry the session it gave. *)
let workspace : Settings.t = { server = Uri.of_string "http://127.0.0.1:8935/"; credential = Workspace "/home/me/work" }

let session cookie : Worker.connection =
  let server : Http_exchange.server =
    { base_uri = workspace.server; credential = Session { cookie; csrf = "x-" ^ cookie } }
  in
  { server; scope = scope_of server "u-1" }

let signed_in t cookie =
  let t, asked = A.answer t (Settings_saved (Ok workspace)) in
  Alcotest.(check (list string)) "signs in" [ "identify" ] (command_names asked);
  let t, read = A.answer t (Identified { settings = workspace; result = Ok (session cookie) }) in
  Alcotest.(check (list string)) "reads the list and the records" [ "roster"; "load records" ] (command_names read);
  t

(* A session the server refused signs in again once, and the chats stay;
   a refusal of the new session goes to the form. *)
let session_refused_signs_in_again () =
  let t, _ = A.start () in
  let first = session "c-1" and second = session "c-2" in
  let t = streaming (signed_in t "c-1") "imp" "op-1" in
  let t, again = A.answer t (event ~connection:first "imp" "op-1" (Sign_in First_post_refused)) in
  Alcotest.(check string) "signs in again, not the form" "identifying" (state t);
  Alcotest.(check (list string)) "asks the worker" [ "identify" ] (command_names again);
  let t, read = A.answer t (Identified { settings = workspace; result = Ok second }) in
  Alcotest.(check (list string)) "the same scope resumes the pending page and reads its records" [ "roster"; "history imp"; "load records" ] (command_names read);
  let t, resumed = A.answer t (records second.scope [ { (record "imp" "op-1") with accepted = false } ]) in
  Alcotest.(check (list string)) "the stopped run resumes" [ "run imp op-1" ] (command_names resumed);
  Alcotest.(check (list string)) "with the new session" [ "c-2" ] (chat_tokens resumed);
  let first_post_refused = function
    | Worker.Chat { request = Run { after_sign_in; _ }; _ } ->
      after_sign_in = Some Chat_operation.First_post_refused
    | Chat { request = Read_history _ | Send _; _ }
    | Load_settings | Connect _ | Identify _ | Load_records _ | Read_roster _ | Quit -> false
  in
  Alcotest.(check (list bool)) "the renewed session retains the first POST refusal"
    [ true ] (List.map first_post_refused resumed);
  let with_roster, _ = A.answer t (Roster { connection = second; roster = Ok { rows = []; unreadable = [] } }) in
  let twice_refused, commands =
    A.answer with_roster (event ~connection:second "imp" "op-1" (Sign_in First_post_refused))
  in
  Alcotest.(check bool) "a successful roster cannot restart the same refused POST" true (is_form twice_refused);
  Alcotest.(check (list string)) "no further login for that POST" [] (command_names commands);
  let following, _ = A.answer with_roster (event ~connection:second "imp" "op-1" (Ended Finished)) in
  let following = streaming following "other" "op-2" in
  let later, commands = A.answer following (event ~connection:second "other" "op-2" (Sign_in First_post_refused)) in
  Alcotest.(check string) "another expired request can renew the session" "identifying" (state later);
  Alcotest.(check (list string)) "new login for the later POST" [ "identify" ] (command_names commands);
  let t, none = A.answer t (Roster { connection = first; roster = Error Token_refused }) in
  Alcotest.(check (list string)) "the old session's refusal changes nothing" [] (command_names none);
  Alcotest.(check string) "still connected" "connected" (state t);
  let t, _ = A.answer t (Roster { connection = second; roster = Error Token_refused }) in
  Alcotest.(check bool) "a refusal of the new session goes to the form" true (is_form t);
  Alcotest.(check (option string)) "says it was the workspace's session"
    (Some (Notice_text.credential_refused workspace.credential))
    (problem t)

(* A fresh session whoami refuses goes to the form; a sign-in that did not
   work waits for refresh, which signs in again. *)
let session_identify_failures () =
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Ok workspace)) in
  let t, _ = A.answer t (Identified { settings = workspace; result = Error (Sign_in (Key_missing "/k")) }) in
  Alcotest.(check string) "no key" "unidentified" (state t);
  let t, again = A.refresh_roster t in
  Alcotest.(check (list string)) "refresh signs in again" [ "identify" ] (command_names again);
  let t, _ = A.answer t (Identified { settings = workspace; result = Error (Whoami Token_refused) }) in
  Alcotest.(check bool) "a new session refused goes to the form" true (is_form t)

(* Sessions end a week after masc gives them. An app left running signs
   in again each time, as long as the session it got last worked for a
   Keeper list read; one that never worked goes to the form. *)
let session_expires_again () =
  let t, _ = A.start () in
  let empty : Server_reads.roster = { rows = []; unreadable = [] } in
  let refused t (connection : Worker.connection) =
    A.answer t (Roster { connection; roster = Error Token_refused })
  in
  let t = signed_in t "c-1" in
  let t, _ = refused t (session "c-1") in
  Alcotest.(check string) "the first week's end signs in again" "identifying" (state t);
  let t, _ = A.answer t (Identified { settings = workspace; result = Ok (session "c-2") }) in
  let t, _ = A.answer t (Roster { connection = session "c-2"; roster = Ok empty }) in
  let t, _ = refused t (session "c-2") in
  Alcotest.(check string) "the second week's end, after a read worked, too" "identifying" (state t);
  let t, _ = A.answer t (Identified { settings = workspace; result = Ok (session "c-3") }) in
  let t, _ = refused t (session "c-3") in
  Alcotest.(check bool) "a session refused before any read worked goes to the form" true (is_form t)

(* A saved workspace for another computer's address: the sign-in refuses
   it before reading the key, and trying again would give the same. *)
let saved_remote_workspace () =
  let remote : Settings.t = { server = Uri.of_string "http://masc.example:8935/"; credential = Workspace "/w" } in
  let t, _ = A.start () in
  let t, _ = A.answer t (Settings_loaded (Ok remote)) in
  let t, _ = A.answer t (Identified { settings = remote; result = Error (Sign_in Not_loopback) }) in
  Alcotest.(check bool) "the form" true (is_form t);
  Alcotest.(check (option string)) "says why" (Some (Notice_text.sign_in_failure Not_loopback)) (problem t);
  Alcotest.(check (option string)) "with the saved address" (Some "http://masc.example:8935/") (form_address t)

let history_refused_signs_in_again () =
  let verify read (t, issued) =
    let second = session "c-2" in
    let t, commands =
      A.answer t (asked_history read issued (Error Token_refused))
    in
    Alcotest.(check (list string)) "only re-identifies with the stale credential" ["identify"] (command_names commands);
    let t, commands = A.answer t (Identified { settings = workspace; result = Ok second }) in
    Alcotest.(check (list string)) "reloads the exact history request for this scope"
      ["roster"; "history imp"; "load records"] (command_names commands);
    let paired =
      List.exists (function
        | Worker.Chat { request = Read_history retried; connection; _ } ->
          retried.page_kind = read && Http_exchange.same connection.server second.server
        | Chat { request = Send _ | Run _; _ }
        | Load_settings | Connect _ | Identify _ | Load_records _ | Read_roster _ | Quit -> false) commands
    in
    Alcotest.(check bool) "same read, renewed cookie" true paired;
    let page =
      Keeper_chat_wire_j.keeper_chat_history_page_of_string
        {|{"schema":"masc.keeper_chat_history.page.v2","messages":[],"has_more":false,"next_cursor":null}|}
    in
    let t, _ = A.answer t (asked_history read commands (Ok page)) in
    Alcotest.(check bool) "recovered history clears its notice" true
      (Option.exists (fun (chat : Chat_screen.t) -> chat.notice = None && chat.activity = Idle) (A.chat t "imp"))
  in
  let initial, _ = A.start () in
  let connected = signed_in initial "c-1" in
  verify Latest (A.select connected "imp");
  let streaming = streaming connected "imp" "op-1" in
  verify After_end (A.answer streaming (event ~connection:(session "c-1") "imp" "op-1" (Ended Finished)))

(* Review P2 (#56877): a sign-in refusal for an earlier page that a newer
   page made stale neither signs in again nor drops the connection, and the
   earlier button comes back for the new cursor. *)
let stale_earlier_refusal_keeps_the_session () =
  let first = session "c-1" in
  let page ~more cursor =
    Keeper_chat_wire_j.keeper_chat_history_page_of_string
      (Printf.sprintf {|{"schema":"masc.keeper_chat_history.page.v2","messages":[],"has_more":%b,"next_cursor":"%s"}|}
         more cursor)
  in
  let latest commands cursor = asked_history Latest commands (Ok (page ~more:true cursor)) in
  let initial, _ = A.start () in
  let t = signed_in initial "c-1" in
  let t, opened = A.select t "imp" in
  let t, _ = A.answer t (latest opened "c1") in
  let t, earlier = A.act t "imp" Chat_screen.load_earlier in
  Alcotest.(check (list string)) "asks for the earlier page" [ "history imp" ] (command_names earlier);
  let t = streaming t "imp" "op-1" in
  let t, refresh = A.answer t (event ~connection:first "imp" "op-1" Reload_history) in
  let t, _ = A.answer t (latest refresh "c2") in
  let t, commands =
    A.answer t (asked_history (Earlier "c1") earlier (Error Token_refused))
  in
  Alcotest.(check (list string)) "the stale refusal asks nothing" [] (command_names commands);
  Alcotest.(check string) "the session stays connected" "connected" (state t);
  Alcotest.(check bool) "the earlier button is back" true
    (Option.exists Chat_screen.can_load_earlier (A.chat t "imp"))

(* A roster refusal renews the connection while the initial page is in flight.
   Exercise both a fresh cookie and a re-identification with identical credentials. *)
let late_history_after_reconnect renewed_cookie () =
  let original = session "c-1" and renewed = session renewed_cookie in
  let page id cursor =
    Keeper_chat_wire_j.keeper_chat_history_page_of_string (Printf.sprintf
      {|{"schema":"masc.keeper_chat_history.page.v2","messages":[{"id":%S,"role":"assistant","content":"reply","ts":1.0}],"has_more":true,"next_cursor":%S}|}
      id cursor)
  in
  let t, _ = A.start () in
  let t, issued = A.select (signed_in t "c-1") "imp" in
  let first = asked_history Latest issued in
  let t, _ = A.answer t (Roster { connection = original; roster = Error Token_refused }) in
  let t, resumed = A.answer t (Identified { settings = workspace; result = Ok renewed }) in
  let second = asked_history Latest resumed in
  let stale t answer =
    let next, commands = A.answer t answer in
    Alcotest.(check (list string)) "a superseded read issues no commands" [] (command_names commands);
    Alcotest.(check bool) "rows, cursor, notice and connection are unchanged" true (next = t);
    next
  in
  let t = stale t (first (Error Token_refused)) in
  let t = stale t (first (Ok (page "old" "before"))) in
  let t, _ = send t "imp" "message" in
  let t, _ = A.answer t (reply ~connection:renewed "imp" (Started { request_id = "op"; text = "message" })) in
  let t, finished = A.answer t (event ~connection:renewed "imp" "op" (Ended Finished)) in
  let t, _ = A.answer t (asked_history After_end finished (Ok (page "new" "after"))) in
  Alcotest.(check bool) "the completed page is shown" true
    (Option.exists (fun (chat : Chat_screen.t) ->
       List.map (fun (row : Keeper_chat_wire_t.keeper_chat_history_row) -> row.id) chat.rows = [ "new" ]
       && chat.next_cursor = Some "after" && chat.notice = None && chat.activity = Idle) (A.chat t "imp"));
  let t = stale t (first (Ok (page "old" "before"))) in
  let t = stale t (first (Error Token_refused)) in
  let t = stale t (second (Ok (page "before-end" "obsolete"))) in
  ignore (stale t (second (Error Token_refused)))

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
          Alcotest.test_case "identify failures" `Quick identify_failures;
          Alcotest.test_case "saved records resume" `Quick saved_records_resume;
          Alcotest.test_case "token refused once" `Quick token_refused_once;
          Alcotest.test_case "ended while disconnected" `Quick ended_while_disconnected;
          Alcotest.test_case "two refusals" `Quick two_refusals;
          Alcotest.test_case "an old token refused" `Quick old_token_refused;
          Alcotest.test_case "another server" `Quick another_server;
          Alcotest.test_case "another account" `Quick another_account;
          Alcotest.test_case "roster refused" `Quick roster_refused;
          Alcotest.test_case "not connected" `Quick not_connected;
          Alcotest.test_case "a session refused signs in again" `Quick session_refused_signs_in_again;
          Alcotest.test_case "history refused signs in and reads again" `Quick history_refused_signs_in_again;
          Alcotest.test_case "late history after session renewal" `Quick (late_history_after_reconnect "c-2");
          Alcotest.test_case "late history after identical credentials are reissued" `Quick (late_history_after_reconnect "c-1");
          Alcotest.test_case "a stale earlier refusal keeps the session" `Quick stale_earlier_refusal_keeps_the_session;
          Alcotest.test_case "session identify failures" `Quick session_identify_failures;
          Alcotest.test_case "a session expires again" `Quick session_expires_again;
          Alcotest.test_case "a saved remote workspace" `Quick saved_remote_workspace;
        ] );
    ]
