open Masc_desktop_net
open Masc_desktop_store

type connection =
  | Loading
  | Disconnected of { problem : string option; server_text : string }
  | Identifying of { settings : Settings.t; after_refusal : bool }
  | Unidentified of { settings : Settings.t; failure : Worker.identify_failure }
  | Connected of { settings : Settings.t; connection : Worker.connection; after_refusal : bool }

(* What one scope has open. *)
type desk = {
  scope : Connection_scope.t;
  roster : (Server_reads.roster, Server_reads.failure) result option;
  chats : (string * Chat_screen.t) list;  (* By Keeper, in the order opened. *)
  selected : string option;
  notice : string option;
  waiting : (string * Chat_screen.request) list;
      (* By Keeper, what the chats asked for while their scope was not
         connected, oldest first. *)
}

type t = {
  connection : connection;
  renewed_run : (string * string) option;
      (* A successful roster read can precede a second refusal of the same
         saved POST. Keep its Keeper and request ID until the run advances. *)
  desks : desk list;  (* One per scope connected, in the order first connected. *)
}

let default_server = "http://127.0.0.1:8935"
let start () = ({ connection = Loading; renewed_run = None; desks = [] }, [ Worker.Load_settings ])
let empty_desk scope = { scope; roster = None; chats = []; selected = None; notice = None; waiting = [] }

let desk_of t scope =
  match List.find_opt (fun desk -> Connection_scope.equal desk.scope scope) t.desks with
  | Some desk -> desk
  | None -> empty_desk scope

let set_desk t desk =
  if List.exists (fun old -> Connection_scope.equal old.scope desk.scope) t.desks then
    { t with desks = List.map (fun old -> if Connection_scope.equal old.scope desk.scope then desk else old) t.desks }
  else { t with desks = t.desks @ [ desk ] }

let is_shown t scope =
  match t.connection with
  | Connected { connection; settings = _; after_refusal = _ } -> Connection_scope.equal connection.scope scope
  | Loading | Disconnected _ | Identifying _ | Unidentified _ -> false

(* The desk of the scope connected now. *)
let shown t =
  match t.connection with
  | Connected { connection; settings = _; after_refusal = _ } -> Some (desk_of t connection.scope)
  | Loading | Disconnected _ | Identifying _ | Unidentified _ -> None

let connection t = t.connection
let roster t = Option.bind (shown t) (fun desk -> desk.roster)
let selected t = Option.bind (shown t) (fun desk -> desk.selected)
let notice t = Option.bind (shown t) (fun desk -> desk.notice)
let chat t keeper = Option.bind (shown t) (fun desk -> List.assoc_opt keeper desk.chats)

let server_text t =
  match t.connection with
  | Connected { settings; connection = _; after_refusal = _ }
  | Identifying { settings; after_refusal = _ }
  | Unidentified { settings; failure = _ } ->
    Uri.to_string settings.server
  | Disconnected { server_text; problem = _ } -> server_text
  | Loading -> default_server

let disconnected ?problem t = { t with connection = Disconnected { problem; server_text = server_text t } }

(* The form checks what it can without the server: the address, a blank
   or relative value, and a workspace for an address that is not this
   computer's, whose key Local_login would not send. *)
let connect t ~server_text ~credential =
  let stay problem = ({ t with connection = Disconnected { problem = Some problem; server_text } }, []) in
  match Settings.parse_server (String.trim server_text) with
  | Error _ -> stay "서버 주소를 읽지 못했습니다."
  | Ok server -> (
    let save credential = (t, [ Worker.Connect { server; credential } ]) in
    match Settings.parse_credential credential with
    | Error problem -> stay (Notice_text.credential_problem problem)
    | Ok (Workspace _ as credential) ->
      if Local_login.is_loopback server then save credential else stay (Notice_text.sign_in_failure Not_loopback)
    | Ok (Token _ as credential) -> save credential)

let disconnect t = (disconnected t, [])

let identify ?(after_refusal = false) ?renewed_run t settings =
  ({ t with connection = Identifying { settings; after_refusal }; renewed_run }, [ Worker.Identify settings ])

let refresh_roster t =
  match t.connection with
  | Connected { connection; settings = _; after_refusal = _ } -> (t, [ Worker.Read_roster connection ])
  | Unidentified { settings; failure = _ } -> identify t settings
  | Loading | Disconnected _ | Identifying _ -> (t, [])

let set_chat desk keeper chat =
  if List.mem_assoc keeper desk.chats then
    { desk with chats = List.map (fun (name, old) -> if name = keeper then (name, chat) else (name, old)) desk.chats }
  else { desk with chats = desk.chats @ [ (keeper, chat) ] }

(* A desk's requests go with the connection when it is its scope's;
   otherwise they wait until that scope is connected again. *)
let route t desk ~keeper requests =
  match t.connection with
  | Connected { connection; settings = _; after_refusal = _ } when Connection_scope.equal connection.scope desk.scope ->
    (desk, List.map (fun request -> Worker.Chat { connection; keeper; request }) requests)
  | Connected _ | Loading | Disconnected _ | Identifying _ | Unidentified _ ->
    (* Outstanding history lives in the chat and is reissued on connection. *)
    let waiting = List.filter_map (function
      | Chat_screen.Read_history _ -> None
      | (Send _ | Run _) as request -> Some (keeper, request)) requests in
    ({ desk with waiting = desk.waiting @ waiting }, [])

(* The chat takes every change, connected or not: a reply of a run that
   goes on after a disconnect still moves it on. A chat opened here reads
   its first page. *)
let with_chat t desk keeper change =
  let chat, opening =
    match List.assoc_opt keeper desk.chats with
    | Some chat -> (chat, [])
    | None -> Chat_screen.create ~keeper
  in
  let chat, requests = change chat in
  route t (set_chat desk keeper chat) ~keeper (opening @ requests)

let select t keeper =
  match shown t with
  | Some desk ->
    let desk, commands = with_chat t desk keeper (fun chat -> (chat, [])) in
    (set_desk t { desk with selected = Some keeper }, commands)
  | None -> (t, [])

let act t keeper action =
  match shown t with
  | Some desk when List.mem_assoc keeper desk.chats ->
    let desk, commands = with_chat t desk keeper action in
    (set_desk t desk, commands)
  | Some _ | None -> (t, [])

type refusal =
  | Not_refused
  | Read_refused
  | Run_progress of string
  | Run_refused of string  (** The run stopped for sign-in; its record waits on disk. *)

let refusal : Chat_screen.reply -> refusal = function
  | Event { event = Sign_in _; request_id } -> Run_refused request_id
  | Event { event = Show _ | Record_changed _ | Ended _; request_id } -> Run_progress request_id
  | History { page = Error Token_refused; read = _ } -> Read_refused
  | History { page = Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _); read = _ }
  | Event { event = Reload_history | Interrupted _; request_id = _ }
  | Started _ | Send_refused _ | Store_failed _ | Run_stopped _ ->
    Not_refused

(* The address and credential the window uses now. *)
let is_current t server =
  match t.connection with
  | Connected { connection; settings = _; after_refusal = _ } -> Http_exchange.same connection.server server
  | Loading | Disconnected _ | Identifying _ | Unidentified _ -> false

(* The server refused (401) the credential the window uses. A workspace's
   session signs in again: masc ends a session a week after it gave it
   (lib/auth/authz_session_state.ml), and a new one comes from the same
   key. A refusal of the session that sign-in gave, before a Keeper list
   read with it worked (proven), or of a token, goes to the form; so a
   server that refuses a session it has just given gets one sign-in, not
   a loop. *)
let refused ?run t =
  let to_form (settings : Settings.t) =
    (disconnected ~problem:(Notice_text.credential_refused settings.credential) t, [])
  in
  match t.connection with
  | Connected { settings = { credential = Workspace _; server = _ } as settings; after_refusal = false; connection = _ } ->
    if Option.is_some run && t.renewed_run = run then to_form settings
    else identify ~after_refusal:true ?renewed_run:run t settings
  | Connected { settings = { credential = Token _; server = _ } as settings; after_refusal = false; connection = _ }
  | Connected { settings; after_refusal = true; connection = _ } ->
    to_form settings
  | Loading | Disconnected _ | Identifying _ | Unidentified _ -> (t, [])

(* A Keeper list read with the connection in use worked: its session is
   good, so a later refusal of it is one that signs in again. *)
let proven t =
  match t.connection with
  | Connected { settings; connection; after_refusal = true } ->
    { t with connection = Connected { settings; connection; after_refusal = false } }
  | Connected { after_refusal = false; settings = _; connection = _ }
  | Loading | Disconnected _ | Identifying _ | Unidentified _ ->
    t

let unreadable_text ({ name; problem } : Operation_store.unreadable) =
  match problem with
  | Not_a_record message -> Printf.sprintf "%s(기록 형식이 아닙니다: %s)" name message
  | Under_another_name request_id -> Printf.sprintf "%s(다른 이름에 든 %s의 기록입니다)" name request_id
  | Not_read message -> Printf.sprintf "%s(읽지 못했습니다: %s)" name message

(* The scope's desk, opened on its first connect. What its chats asked for
   meanwhile goes now, and its saved records are read again, so a message
   the app quit during, or one a refused token stopped, resumes. *)
let connected t ~settings ~after_refusal (connection : Worker.connection) =
  let desk = desk_of t connection.scope in
  let chats, reads = List.split (List.map (fun (keeper, chat) ->
    let chat, reads = Chat_screen.reconnect chat in
    ((keeper, chat), List.map (fun request -> (keeper, request)) reads)) desk.chats) in
  let waited = List.map (fun (keeper, request) -> Worker.Chat { connection; keeper; request })
      (List.concat reads @ desk.waiting) in
  ( set_desk { t with connection = Connected { settings; connection; after_refusal } } { desk with chats; waiting = [] },
    (Worker.Read_roster connection :: waited) @ [ Worker.Load_records connection.scope ] )

let saved_records t scope = function
  | Error message ->
    (set_desk t { (desk_of t scope) with notice = Some (Printf.sprintf "저장된 메시지 기록을 읽지 못했습니다: %s" message) }, [])
  | Ok (loaded : Operation_store.loaded) ->
    let desk = desk_of t scope in
    let desk =
      match loaded.unreadable with
      | [] -> desk
      | unreadable ->
        {
          desk with
          notice =
            Some
              (Printf.sprintf "읽지 못한 메시지 기록 %d개는 그대로 두었습니다: %s" (List.length unreadable)
                 (String.concat ", " (List.map unreadable_text unreadable)));
        }
    in
    let desk, commands =
      List.fold_left
        (fun (desk, commands) (record : Masc_desktop_chat.Chat_operation.record) ->
          let desk, more = with_chat t desk record.keeper (fun chat -> Chat_screen.resume chat record) in
          (desk, commands @ more))
        (desk, []) loaded.records
    in
    (set_desk t desk, commands)

let chat_reply t (connection : Worker.connection) keeper reply =
  let desk = desk_of t connection.scope in
  match List.assoc_opt keeper desk.chats, reply with
  | None, _ -> (t, [])
  | Some chat, Chat_screen.History { read; page = _ }
    when not (is_current t connection.server && is_shown t connection.scope && Chat_screen.reads_current chat read) ->
    (t, [])
  | Some _, (History _ | Started _ | Send_refused _ | Event _ | Store_failed _ | Run_stopped _) ->
    let t, recovery =
      match refusal reply with
      | Run_progress id when is_current t connection.server && t.renewed_run = Some (keeper, id) ->
        (proven { t with renewed_run = None }, [])
      | Run_refused id when is_current t connection.server -> refused ~run:(keeper, id) t
      | Read_refused -> refused t
      | Run_refused _ when is_shown t connection.scope -> (t, [ Worker.Load_records connection.scope ])
      | Not_refused | Run_refused _ | Run_progress _ -> (t, [])
    in
    let desk, commands = with_chat t desk keeper (fun chat -> Chat_screen.handle chat reply) in
    (set_desk t desk, recovery @ commands)

let answer t (answer : Worker.answer) =
  match answer with
  | Settings_loaded (Ok settings) | Settings_saved (Ok settings) -> identify t settings
  | Settings_loaded (Error problem) ->
    (* The form shows the saved address when there is one. *)
    let problem, server_text =
      match problem with
      | No_server -> (None, default_server)
      | Bad_credential { server; problem = Blank_workspace | Blank_token } -> (None, Uri.to_string server)
      | Bad_credential { server; problem = Relative_workspace _ as problem } ->
        (Some (Notice_text.credential_problem problem), Uri.to_string server)
      | Bad_server text -> (Some (Printf.sprintf "저장된 서버 주소 %S를 읽지 못했습니다." text), default_server)
      | Unreadable message -> (Some (Printf.sprintf "설정 파일을 읽지 못했습니다: %s" message), default_server)
    in
    ({ t with connection = Disconnected { problem; server_text } }, [])
  | Settings_saved (Error message) -> (disconnected ~problem:(Printf.sprintf "설정을 저장하지 못했습니다: %s" message) t, [])
  | Identified { settings; result } -> (
    match t.connection with
    | Identifying { settings = asked; after_refusal } when Settings.same asked settings -> (
      match result with
      | Ok connection -> connected t ~settings ~after_refusal connection
      | Error (Whoami Token_refused) ->
        (* A credential the server refused at once: a new session too. *)
        (disconnected ~problem:(Notice_text.credential_refused settings.credential) t, [])
      | Error (Sign_in Not_loopback) ->
        (* A saved workspace for another computer's address: trying again
           gives the same, so the form says why. *)
        (disconnected ~problem:(Notice_text.sign_in_failure Not_loopback) t, [])
      | Error
          (( Sign_in (Key_missing _ | Key_unreadable _ | Refused _ | No_session | Unreadable _ | No_answer _ | Raised _)
           | Whoami (No_answer _ | Refused _ | Unreadable _ | Raised _) ) as failure) ->
        ({ t with connection = Unidentified { settings; failure } }, []))
    | Identifying _ | Loading | Disconnected _ | Unidentified _ | Connected _ ->
      (* An answer for a connect the window has left. *)
      (t, []))
  | Saved_records { scope; loaded } -> saved_records t scope loaded
  | Roster { connection; roster = _ } when not (is_current t connection.server) ->
    (* A list read for a connection the window has left. *)
    (t, [])
  | Roster { roster = Error Token_refused; connection = _ } -> refused t
  | Roster { connection; roster = Ok _ as roster } ->
    (set_desk (proven t) { (desk_of t connection.scope) with roster = Some roster }, [])
  | Roster { connection; roster = Error (No_answer _ | Refused _ | Unreadable _ | Raised _) as roster } ->
    (set_desk t { (desk_of t connection.scope) with roster = Some roster }, [])
  | Chat_reply { connection; keeper; reply } -> chat_reply t connection keeper reply
