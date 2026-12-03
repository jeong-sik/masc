open Masc_desktop_net
open Masc_desktop_store

type connection =
  | Loading
  | Disconnected of { problem : string option; server_text : string }
  | Identifying of Http_exchange.server
  | Unidentified of { server : Http_exchange.server; failure : Server_reads.failure }
  | Connected of Worker.connection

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
  desks : desk list;  (* One per scope connected, in the order first connected. *)
}

let default_server = "http://127.0.0.1:8935"
let start () = ({ connection = Loading; desks = [] }, [ Worker.Load_settings ])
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
  | Connected connection -> Connection_scope.equal connection.scope scope
  | Loading | Disconnected _ | Identifying _ | Unidentified _ -> false

(* The desk of the scope connected now. *)
let shown t =
  match t.connection with
  | Connected connection -> Some (desk_of t connection.scope)
  | Loading | Disconnected _ | Identifying _ | Unidentified _ -> None

let connection t = t.connection
let roster t = Option.bind (shown t) (fun desk -> desk.roster)
let selected t = Option.bind (shown t) (fun desk -> desk.selected)
let notice t = Option.bind (shown t) (fun desk -> desk.notice)
let chat t keeper = Option.bind (shown t) (fun desk -> List.assoc_opt keeper desk.chats)

let server_text t =
  match t.connection with
  | Connected { server; scope = _ } | Identifying server | Unidentified { server; failure = _ } ->
    Uri.to_string server.base_uri
  | Disconnected { server_text; problem = _ } -> server_text
  | Loading -> default_server

let disconnected ?problem t = { t with connection = Disconnected { problem; server_text = server_text t } }

let connect t ~server_text ~token =
  match (Settings.parse_server (String.trim server_text), String.trim token) with
  | Error _, _ -> ({ t with connection = Disconnected { problem = Some "서버 주소를 읽지 못했어요."; server_text } }, [])
  | Ok _, "" -> ({ t with connection = Disconnected { problem = Some "Worker 토큰을 넣어 주세요."; server_text } }, [])
  | Ok server, token -> (t, [ Worker.Connect { server; token } ])

let disconnect t = (disconnected t, [])
let identify t server = ({ t with connection = Identifying server }, [ Worker.Identify server ])

let refresh_roster t =
  match t.connection with
  | Connected connection -> (t, [ Worker.Read_roster connection ])
  | Unidentified { server; failure = _ } -> identify t server
  | Loading | Disconnected _ | Identifying _ -> (t, [])

let set_chat desk keeper chat =
  if List.mem_assoc keeper desk.chats then
    { desk with chats = List.map (fun (name, old) -> if name = keeper then (name, chat) else (name, old)) desk.chats }
  else { desk with chats = desk.chats @ [ (keeper, chat) ] }

(* A desk's requests go with the connection when it is its scope's;
   otherwise they wait until that scope is connected again. *)
let route t desk ~keeper requests =
  match t.connection with
  | Connected connection when Connection_scope.equal connection.scope desk.scope ->
    (desk, List.map (fun request -> Worker.Chat { connection; keeper; request }) requests)
  | Connected _ | Loading | Disconnected _ | Identifying _ | Unidentified _ ->
    ({ desk with waiting = desk.waiting @ List.map (fun request -> (keeper, request)) requests }, [])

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
  | Run_refused  (** The run stopped for sign-in; its record waits on disk. *)

let refusal : Chat_screen.reply -> refusal = function
  | Event { event = Sign_in _; request_id = _ } -> Run_refused
  | History { page = Error Token_refused; read = _ } -> Read_refused
  | History { page = Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _); read = _ }
  | Event { event = Show _ | Reload_history | Record_changed _ | Ended _ | Interrupted _; request_id = _ }
  | Started _ | Send_refused _ | Store_failed _ | Run_stopped _ ->
    Not_refused

(* The address and token the window uses now. *)
let is_current t server =
  match t.connection with
  | Connected connection -> Http_exchange.same connection.server server
  | Loading | Disconnected _ | Identifying _ | Unidentified _ -> false

let is_identifying t server =
  match t.connection with
  | Identifying identifying -> Http_exchange.same identifying server
  | Loading | Disconnected _ | Unidentified _ | Connected _ -> false

let token_refused_problem = "토큰이 거절됐어요. 다시 연결해 주세요."

let unreadable_text ({ name; problem } : Operation_store.unreadable) =
  match problem with
  | Not_a_record message -> Printf.sprintf "%s(기록 모양이 아니에요: %s)" name message
  | Under_another_name request_id -> Printf.sprintf "%s(다른 이름에 든 %s 의 기록이에요)" name request_id
  | Not_read message -> Printf.sprintf "%s(읽지 못했어요: %s)" name message

(* The scope's desk, opened on its first connect. What its chats asked for
   meanwhile goes now, and its saved records are read again, so a message
   the app quit during, or one a refused token stopped, resumes. *)
let connected t (connection : Worker.connection) =
  let desk = desk_of t connection.scope in
  let waited = List.map (fun (keeper, request) -> Worker.Chat { connection; keeper; request }) desk.waiting in
  ( set_desk { t with connection = Connected connection } { desk with waiting = [] },
    (Worker.Read_roster connection :: waited) @ [ Worker.Load_records connection.scope ] )

let saved_records t scope = function
  | Error message ->
    (set_desk t { (desk_of t scope) with notice = Some (Printf.sprintf "저장된 메시지 기록을 읽지 못했어요: %s" message) }, [])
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
              (Printf.sprintf "읽지 못한 메시지 기록 %d개는 그대로 두었어요: %s" (List.length unreadable)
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
  if not (List.mem_assoc keeper desk.chats) then (t, [])
  else
    let desk, commands = with_chat t desk keeper (fun chat -> Chat_screen.handle chat reply) in
    let t = set_desk t desk in
    (* Only a refusal of the token the window uses sends it back to the
       form; the chat keeps its notice after a new connect. A run an older
       token of the scope shown started, and the server stopped for
       sign-in, resumes with the token the window has now. One of a scope
       not shown waits for that scope's next connect, which reads its
       records again. *)
    match refusal reply with
    | Not_refused -> (t, commands)
    | (Read_refused | Run_refused) when is_current t connection.server ->
      (disconnected ~problem:token_refused_problem t, commands)
    | Run_refused when is_shown t connection.scope -> (t, commands @ [ Worker.Load_records connection.scope ])
    | Read_refused | Run_refused -> (t, commands)

let answer t (answer : Worker.answer) =
  match answer with
  | Settings_loaded (Ok settings) | Settings_saved (Ok settings) -> identify t (Worker.server_of settings)
  | Settings_loaded (Error problem) ->
    (* The form shows the saved address when there is one. *)
    let problem, server_text =
      match problem with
      | No_server -> (None, default_server)
      | No_token server -> (None, Uri.to_string server)
      | Bad_server text -> (Some (Printf.sprintf "저장된 서버 주소 %S 를 읽지 못했어요." text), default_server)
      | Unreadable message -> (Some (Printf.sprintf "설정 파일을 읽지 못했어요: %s" message), default_server)
    in
    ({ t with connection = Disconnected { problem; server_text } }, [])
  | Settings_saved (Error message) -> (disconnected ~problem:(Printf.sprintf "설정을 저장하지 못했어요: %s" message) t, [])
  | Identified { server; scope = _ } when not (is_identifying t server) ->
    (* An answer for a connect the window has left. *)
    (t, [])
  | Identified { server; scope = Ok scope } -> connected t { server; scope }
  | Identified { scope = Error Token_refused; server = _ } -> (disconnected ~problem:token_refused_problem t, [])
  | Identified { server; scope = Error ((No_answer _ | Refused _ | Unreadable _ | Raised _) as failure) } ->
    ({ t with connection = Unidentified { server; failure } }, [])
  | Saved_records { scope; loaded } -> saved_records t scope loaded
  | Roster { connection; roster = _ } when not (is_current t connection.server) ->
    (* A list read for a connection the window has left. *)
    (t, [])
  | Roster { roster = Error Token_refused; connection = _ } -> (disconnected ~problem:token_refused_problem t, [])
  | Roster { connection; roster = (Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _)) as roster } ->
    (set_desk t { (desk_of t connection.scope) with roster = Some roster }, [])
  | Chat_reply { connection; keeper; reply } -> chat_reply t connection keeper reply
