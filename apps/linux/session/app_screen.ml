open Masc_desktop_store

type connection =
  | Loading
  | Disconnected of { problem : string option; server_text : string }
  | Connected of Settings.t

type t = {
  connection : connection;
  roster : (Masc_desktop_net.Server_reads.roster, Masc_desktop_net.Server_reads.failure) result option;
  chats : (string * Chat_screen.t) list;
  selected : string option;
  notice : string option;
  waiting : (string * Chat_screen.request) list;
}

let connection t = t.connection
let roster t = t.roster
let selected t = t.selected
let notice t = t.notice
let default_server = "http://127.0.0.1:8935"

let start () =
  ({ connection = Loading; roster = None; chats = []; selected = None; notice = None; waiting = [] }, [ Worker.Load_settings ])

let server_text t =
  match t.connection with
  | Connected settings -> Uri.to_string settings.server
  | Disconnected { server_text; problem = _ } -> server_text
  | Loading -> default_server

let disconnected ?problem t = { t with connection = Disconnected { problem; server_text = server_text t } }

let connect t ~server_text ~token =
  match (Settings.parse_server (String.trim server_text), String.trim token) with
  | Error _, _ -> ({ t with connection = Disconnected { problem = Some "서버 주소를 읽지 못했어요."; server_text } }, [])
  | Ok _, "" -> ({ t with connection = Disconnected { problem = Some "Worker 토큰을 넣어 주세요."; server_text } }, [])
  | Ok server, token -> (t, [ Worker.Connect { server; token } ])

let disconnect t = (disconnected t, [])

let commands_for settings ~keeper requests =
  List.map (fun request -> Worker.Chat { server = Worker.server_of settings; keeper; request }) requests

let refresh_roster t =
  match t.connection with
  | Connected settings -> (t, [ Worker.Read_roster (Worker.server_of settings) ])
  | Loading | Disconnected _ -> (t, [])

let chat t keeper = List.assoc_opt keeper t.chats

let set_chat t keeper chat =
  if List.mem_assoc keeper t.chats then
    { t with chats = List.map (fun (name, old) -> if name = keeper then (name, chat) else (name, old)) t.chats }
  else { t with chats = t.chats @ [ (keeper, chat) ] }

(* The Keeper's chat, opened with its first page read when it is new. *)
let opened t keeper =
  match chat t keeper with
  | Some chat -> (chat, [])
  | None -> Chat_screen.create ~keeper

(* A chat's requests go to the worker with the connection's server; made
   while there is none, they wait for the next. *)
let route t ~keeper requests =
  match t.connection with
  | Connected settings -> (t, commands_for settings ~keeper requests)
  | Loading | Disconnected _ -> ({ t with waiting = t.waiting @ List.map (fun request -> (keeper, request)) requests }, [])

(* The chat takes every change, connected or not: a reply of a run that
   goes on after a disconnect still moves it on. *)
let with_chat t keeper change =
  let chat, opening = opened t keeper in
  let chat, requests = change chat in
  route (set_chat t keeper chat) ~keeper (opening @ requests)

let select t keeper =
  match t.connection with
  | Connected _ ->
    let t, commands = with_chat t keeper (fun chat -> (chat, [])) in
    ({ t with selected = Some keeper }, commands)
  | Loading | Disconnected _ -> (t, [])

let act t keeper action =
  match (t.connection, chat t keeper) with
  | Connected _, Some _ -> with_chat t keeper action
  | (Loading | Disconnected _), _ | Connected _, None -> (t, [])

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

let is_current t server =
  match t.connection with
  | Connected settings -> Masc_desktop_net.Http_exchange.same (Worker.server_of settings) server
  | Loading | Disconnected _ -> false

let token_refused_problem = "토큰이 거절됐어요. 다시 연결해 주세요."

let unreadable_text ({ name; problem } : Operation_store.unreadable) =
  match problem with
  | Not_a_record message -> Printf.sprintf "%s(기록 모양이 아니에요: %s)" name message
  | Under_another_name request_id -> Printf.sprintf "%s(다른 이름에 든 %s 의 기록이에요)" name request_id
  | Not_read message -> Printf.sprintf "%s(읽지 못했어요: %s)" name message

(* What the chats asked for while there was no connection goes now. *)
let connected t settings =
  let server = Worker.server_of settings in
  ( { t with connection = Connected settings; waiting = [] },
    Worker.Read_roster server :: List.map (fun (keeper, request) -> Worker.Chat { server; keeper; request }) t.waiting )

let answer t (answer : Worker.answer) =
  match answer with
  | Settings_loaded (Ok settings) -> connected t settings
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
  | Connected (Ok settings) -> connected t settings
  | Connected (Error message) -> (disconnected ~problem:(Printf.sprintf "설정을 저장하지 못했어요: %s" message) t, [])
  | Saved_records (Ok loaded) ->
    let t =
      match loaded.unreadable with
      | [] -> t
      | unreadable ->
        {
          t with
          notice =
            Some
              (Printf.sprintf "읽지 못한 메시지 기록 %d개는 그대로 두었어요: %s" (List.length unreadable)
                 (String.concat ", " (List.map unreadable_text unreadable)));
        }
    in
    let t, commands =
      List.fold_left
        (fun (t, commands) (record : Masc_desktop_chat.Chat_operation.record) ->
          let t, more = with_chat t record.keeper (fun chat -> Chat_screen.resume chat record) in
          (t, commands @ more))
        (t, []) loaded.records
    in
    (t, commands)
  | Saved_records (Error message) ->
    ({ t with notice = Some (Printf.sprintf "저장된 메시지 기록을 읽지 못했어요: %s" message) }, [])
  | Roster { server; roster = _ } when not (is_current t server) ->
    (* A list read for a connection the window has left. *)
    (t, [])
  | Roster { roster = Error Token_refused; server = _ } ->
    (disconnected ~problem:token_refused_problem { t with roster = None }, [])
  | Roster { roster = (Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _)) as roster; server = _ } ->
    ({ t with roster = Some roster }, [])
  | Chat_reply { server; keeper; reply } -> (
    match chat t keeper with
    | None -> (t, [])
    | Some _ -> (
      let t, commands = with_chat t keeper (fun chat -> Chat_screen.handle chat reply) in
      (* Only a refusal of the token the window uses sends it back to the
         form; the chat keeps its notice after a new connect. A run an
         older token started and the server stopped for sign-in resumes
         with the one the window has now. *)
      match (refusal reply, is_current t server, t.connection) with
      | Not_refused, _, _ -> (t, commands)
      | (Read_refused | Run_refused), true, _ -> (disconnected ~problem:token_refused_problem t, commands)
      | Run_refused, false, Connected _ -> (t, commands @ [ Worker.Load_records ])
      | Read_refused, false, _ | Run_refused, false, (Loading | Disconnected _) -> (t, commands)))
