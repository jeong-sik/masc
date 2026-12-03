open Masc_desktop_store

type connection =
  | Loading
  | Disconnected of { problem : string option; server_text : string }
  | Connected of Settings.t

type session = {
  roster : (Masc_desktop_net.Server_reads.roster, Masc_desktop_net.Server_reads.failure) result option;
  chats : (string * Chat_screen.t) list;
  selected : string option;
  notice : string option;
  waiting : (string * Chat_screen.request) list;
}

type t = {
  connection : connection;
  destination : Settings.destination option;
  active : session;
  parked : (Settings.destination * session) list;
}

let empty_session = { roster = None; chats = []; selected = None; notice = None; waiting = [] }
let connection t = t.connection
let roster t = t.active.roster
let selected t = t.active.selected
let notice t = t.active.notice

let default_server = "http://127.0.0.1:8935"

let start () =
  ({ connection = Loading; destination = None; active = empty_session; parked = [] }, [ Worker.Load_settings ])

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

let commands_for settings requests =
  let server = Worker.server_of settings in
  List.map (fun (keeper, request) -> Worker.Chat { server; keeper; request }) requests

let refresh_roster t =
  match t.connection with
  | Connected settings -> (t, [ Worker.Read_roster (Worker.server_of settings) ])
  | Loading | Disconnected _ -> (t, [])

let find_chat session keeper = List.assoc_opt keeper session.chats
let chat t keeper = find_chat t.active keeper

let set_chat session keeper chat =
  if List.mem_assoc keeper session.chats then
    { session with chats = List.map (fun (name, old) -> if name = keeper then (name, chat) else (name, old)) session.chats }
  else { session with chats = session.chats @ [ (keeper, chat) ] }

let opened session keeper =
  match find_chat session keeper with
  | Some chat -> (chat, [])
  | None -> Chat_screen.create ~keeper

let queue session requests = { session with waiting = session.waiting @ requests }

let route t active requests =
  match t.connection with
  | Connected settings -> ({ t with active }, commands_for settings requests)
  | Loading | Disconnected _ -> ({ t with active = queue active requests }, [])

let with_chat session keeper change =
  let chat, opening = opened session keeper in
  let chat, requests = change chat in
  (set_chat session keeper chat, List.map (fun request -> (keeper, request)) (opening @ requests))

let select t keeper =
  match t.connection with
  | Connected _ ->
    let active, requests = with_chat t.active keeper (fun chat -> (chat, [])) in
    route t { active with selected = Some keeper } requests
  | Loading | Disconnected _ -> (t, [])

let act t keeper action =
  match (t.connection, chat t keeper) with
  | Connected _, Some _ ->
    let active, requests = with_chat t.active keeper action in
    route t active requests
  | (Loading | Disconnected _), _ | Connected _, None -> (t, [])

let token_refused : Chat_screen.reply -> bool = function
  | Event { event = Sign_in _; request_id = _ }
  | History { page = Error Token_refused; read = _ } -> true
  | History { page = Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _); read = _ }
  | Event { event = Show _ | Reload_history | Record_changed _ | Ended _ | Interrupted _; request_id = _ }
  | Started _ | Send_refused _ | Store_failed _ | Run_stopped _ ->
    false

let is_connected_to t destination =
  match t.connection with
  | Connected _ -> t.destination = Some destination
  | Loading | Disconnected _ -> false

let token_refused_problem = "토큰이 거절됐어요. 다시 연결해 주세요."

let unreadable_text ({ name; problem } : Operation_store.unreadable) =
  match problem with
  | Not_a_record message -> Printf.sprintf "%s(기록 모양이 아니에요: %s)" name message
  | Under_another_name request_id -> Printf.sprintf "%s(다른 이름에 든 %s 의 기록이에요)" name request_id
  | Not_read message -> Printf.sprintf "%s(읽지 못했어요: %s)" name message

let connected t settings =
  let destination = Settings.destination settings in
  let active, parked =
    match t.destination with
    | Some previous when previous = destination -> (t.active, t.parked)
    | previous ->
      let active = Option.value ~default:empty_session (List.assoc_opt destination t.parked) in
      let parked = List.remove_assoc destination t.parked in
      let parked = match previous with Some previous -> (previous, t.active) :: parked | None -> parked in
      (active, parked)
  in
  ( { connection = Connected settings; destination = Some destination; active = { active with waiting = [] }; parked },
    Worker.Read_roster (Worker.server_of settings) :: commands_for settings active.waiting )

let chat_reply t ~destination ~keeper reply =
  let change chat = Chat_screen.handle chat reply in
  if t.destination = Some destination then
    match chat t keeper with
    | None -> (t, [])
    | Some _ ->
      let active, requests = with_chat t.active keeper change in
      let t, commands = route t active requests in
      if is_connected_to t destination && token_refused reply then
        (disconnected ~problem:token_refused_problem t, commands)
      else (t, commands)
  else
    (* A running operation can finish while its connection is parked. Its
       replies and any follow-up reads belong to the original chat. *)
    match List.assoc_opt destination t.parked with
    | Some session when Option.is_some (find_chat session keeper) ->
      let session, requests = with_chat session keeper change in
      let parked = (destination, queue session requests) :: List.remove_assoc destination t.parked in
      ({ t with parked }, [])
    | Some _ | None -> (t, [])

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
  | Saved_records { destination; loaded = _ } when not (is_connected_to t destination) -> (t, [])
  | Saved_records { loaded = Ok loaded; destination = _ } ->
    let active =
      match loaded.unreadable with
      | [] -> t.active
      | unreadable ->
        {
          t.active with
          notice =
            Some
              (Printf.sprintf "읽지 못한 메시지 기록 %d개는 그대로 두었어요: %s" (List.length unreadable)
                 (String.concat ", " (List.map unreadable_text unreadable)));
        }
    in
    let active, requests =
      List.fold_left
        (fun (active, requests) (record : Masc_desktop_chat.Chat_operation.record) ->
          let active, more = with_chat active record.keeper (fun chat -> Chat_screen.resume chat record) in
          (active, requests @ more))
        (active, []) loaded.records
    in
    route t active requests
  | Saved_records { loaded = Error message; destination = _ } ->
    ({ t with active = { t.active with notice = Some (Printf.sprintf "저장된 메시지 기록을 읽지 못했어요: %s" message) } }, [])
  | Roster { destination; roster = _ } when not (is_connected_to t destination) -> (t, [])
  | Roster { roster = Error Token_refused; destination = _ } ->
    (disconnected ~problem:token_refused_problem { t with active = { t.active with roster = None } }, [])
  | Roster { roster = (Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _)) as roster; destination = _ } ->
    ({ t with active = { t.active with roster = Some roster } }, [])
  | Chat_reply { destination; keeper; reply } -> chat_reply t ~destination ~keeper reply
