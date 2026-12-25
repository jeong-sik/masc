module D = Keeper_fork_dialogue
module Payload = Keeper_chat_operation_payload
module Operation = Keeper_chat_operation
module Channel = Keeper_continuation_channel

let ( let* ) = Result.bind

let slack_conversation_id ~channel_id = "slack:channel:" ^ channel_id

let coordinates (a:D.address) (s:Payload.decoded_source) =
  let at conversation = s.conversation_id = Some conversation in
  match a.route,s.continuation_channel with
  | Slack {root;sender_team;_}, Channel.Slack c ->
    c.team_id = Some a.workspace && c.sender_team_id = sender_team &&
    c.direct_messages_team_id = None && c.channel_id = a.channel &&
    c.user_id = a.speaker && c.thread_ts = Some root &&
    at (slack_conversation_id ~channel_id:a.channel)
  | Discord {parent;_}, Channel.Discord c ->
    c.guild_id = Some a.workspace && c.channel_id = a.channel &&
    c.user_id = a.speaker && c.parent_channel_id = parent &&
    c.thread_id = Option.map (fun _ -> a.channel) parent &&
    c.reply_to_message_id = Some a.message &&
    at (Keeper_discord_conversation.id ~guild_id:c.guild_id ~channel_id:a.channel)
  | Slack _, Discord _ | Discord _, Slack _
  | (Slack _ | Discord _), (Dashboard _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _) ->
    false
;;

let input ~message =
  Payload.input_to_json ~message ~user_blocks:[] ~attachments:[]
    ~turn_instructions:None ~surface_context:None
;;

let checked ~keeper ~(address:D.address) ~source ~message =
  let* source = Operation.canonical_json source
    |> Result.map_error (fun _ -> "invalid connector source") in
  let* s = Payload.source_of_json source in
  if String.trim message = "" || s.thread_id <> Ag_ui.keeper_thread_id keeper
     || s.channel_user_id <> address.speaker || s.workspace_id <> Some address.workspace
     || s.external_message_id <> Some address.message || s.connector_attachments <> []
     || s.sender_keeper <> None || s.person_caller <> None || s.user_row_origin <> Needs_append
     || not (coordinates address s)
  then Error "channel input does not match the original text message"
  else
    let* digest = Operation.admission_digest ~source ~input:(input ~message) in
    Ok (source,s,digest)
;;

let make ~keeper ~address ~uid ~source ~message =
  let* source,_,digest = checked ~keeper ~address ~source ~message in
  D.make address ~uid:(Keeper_id.Uid.to_string uid) ~digest ~source
;;

let validate ~keeper ~message (d:D.t) =
  let* source,s,digest = checked ~keeper ~address:d.address ~source:d.source ~message in
  if Agent_core_sha256.equal digest d.digest && source=d.source then Ok s
  else Error "channel request changed after admission"
;;
