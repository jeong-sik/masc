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
}

let default_server = "http://127.0.0.1:8935"

let start () =
  ({ connection = Loading; roster = None; chats = []; selected = None; notice = None }, [ Worker.Load_settings ])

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

let with_chat t keeper change =
  match t.connection with
  | Connected settings ->
    let chat, opening = opened t keeper in
    let chat, requests = change chat in
    (set_chat t keeper chat, commands_for settings ~keeper (opening @ requests))
  | Loading | Disconnected _ -> (t, [])

let select t keeper =
  let t, commands = with_chat t keeper (fun chat -> (chat, [])) in
  ({ t with selected = Some keeper }, commands)

let act t keeper action =
  match chat t keeper with
  | Some _ -> with_chat t keeper action
  | None -> (t, [])

(* Only the reply that brings the refusal goes back to the form; the chat
   keeps its notice after a new connect. *)
let refuses_token : Chat_screen.reply -> bool = function
  | Event { event = Sign_in _; request_id = _ } | History { page = Error Token_refused; cursor = _ } -> true
  | History { page = Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _); cursor = _ }
  | Event { event = Show _ | Reload_history | Record_changed _ | Ended _ | Interrupted _; request_id = _ }
  | Started _ | Send_refused _ | Store_failed _ | Run_stopped _ ->
    false

let token_refused_problem = "토큰이 거절됐어요. 다시 연결해 주세요."

let unreadable_text ({ name; problem } : Operation_store.unreadable) =
  match problem with
  | Not_a_record message -> Printf.sprintf "%s(기록 모양이 아니에요: %s)" name message
  | Under_another_name request_id -> Printf.sprintf "%s(다른 이름에 든 %s 의 기록이에요)" name request_id
  | Not_read message -> Printf.sprintf "%s(읽지 못했어요: %s)" name message

let connected t settings =
  ({ t with connection = Connected settings }, [ Worker.Read_roster (Worker.server_of settings) ])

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
  | Roster (Error Token_refused) -> (disconnected ~problem:token_refused_problem { t with roster = None }, [])
  | Roster ((Ok _ | Error (No_answer _ | Refused _ | Unreadable _ | Raised _)) as roster) -> ({ t with roster = Some roster }, [])
  | Chat_reply { keeper; reply } -> (
    match chat t keeper with
    | None -> (t, [])
    | Some _ ->
      let t, commands = with_chat t keeper (fun chat -> Chat_screen.handle chat reply) in
      if refuses_token reply then (disconnected ~problem:token_refused_problem t, commands) else (t, commands))
