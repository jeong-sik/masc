type t =
  { channel_id : string
  ; message_ts : string
  ; user_id : string
  ; emoji : string
  ; event_ts : string
  }

let attention_key { channel_id; message_ts; user_id; emoji; event_ts } =
  Printf.sprintf "slack:reaction:%s:%s:%s:%s:%s" channel_id message_ts user_id event_ts emoji

let operation_id reaction =
  "slack-reaction-" ^ Agent_core_sha256.(digest_string (attention_key reaction) |> to_hex)

type reactor =
  | Person of { team_id : string }
  | Bot
  | Unknown

let reactor (info : Slack_rest_client.user_info_ok) =
  match info.is_bot, info.team_id with
  | Some true, (Some _ | None) -> Bot
  | Some false, Some team_id -> Person { team_id }
  | Some false, None | None, (Some _ | None) -> Unknown

type place =
  { root_ts : string
  ; text : string option
  }

let place ~message_ts (page : Slack_rest_client.conversations_replies_ok) =
  let root_of (message : Slack_rest_client.history_message) =
    Option.value message.thread_ts ~default:message.ts
  in
  let is_the_message ({ message; _ } : Slack_rest_client.thread_message) =
    String.equal message.ts message_ts
  in
  match List.find_opt is_the_message page.messages, page.messages with
  | Some { message; _ }, _ ->
    let text = if String.trim message.text = "" then None else Some message.text in
    Some { root_ts = root_of message; text }
  | None, { message; _ } :: _ ->
    (* Another message of the same thread names the same root. *)
    Some { root_ts = root_of message; text = None }
  | None, [] -> None

(* Enough to tell which message it is; the thread has the rest. *)
let quoted_bytes = 300

let content { message_ts; emoji; _ } ~message_text =
  let reacted = Printf.sprintf "Reacted :%s: to your message (ts %s)" emoji message_ts in
  match message_text with
  | None -> reacted ^ "."
  | Some text ->
    let start =
      String_util.to_string
        (String_util.utf8_safe ~max_bytes:quoted_bytes ~suffix:"…" (String.trim text))
    in
    let quoted = String.split_on_char '\n' start |> List.map (fun line -> "> " ^ line) in
    String.concat "\n" ((reacted ^ ":") :: quoted)

type reads =
  { channel :
      channel_id:string -> (Slack_rest_client.conversation_info_ok, string) result
  ; message :
      channel_id:string ->
      ts:string ->
      (Slack_rest_client.conversations_replies_ok, string) result
  }

let read_deadline_sec = 2.0
