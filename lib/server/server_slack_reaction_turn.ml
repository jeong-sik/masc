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

let thread_root ~message_ts (page : Slack_rest_client.conversations_replies_ok) =
  let root_of (message : Slack_rest_client.history_message) =
    Option.value message.thread_ts ~default:message.ts
  in
  let is_the_message ({ message; _ } : Slack_rest_client.thread_message) =
    String.equal message.ts message_ts
  in
  match List.find_opt is_the_message page.messages, page.messages with
  | Some { message; _ }, _ -> Some (root_of message)
  | None, { message; _ } :: _ ->
    (* Another message of the same thread names the same root. *)
    Some (root_of message)
  | None, [] -> None

let content { message_ts; emoji; _ } =
  Printf.sprintf "Reacted :%s: to your message (ts %s)." emoji message_ts

type reads =
  { channel :
      channel_id:string -> (Slack_rest_client.conversation_info_ok, string) result
  ; message :
      channel_id:string ->
      ts:string ->
      (Slack_rest_client.conversations_replies_ok, string) result
  }
