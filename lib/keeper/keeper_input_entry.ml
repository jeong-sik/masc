module Input = Keeper_multimodal_input
module Channel = Keeper_continuation_channel

type t =
  { speaker : Keeper_input_speaker.t
  ; surface : Surface_ref.t
  ; received_at : float
  ; reply_to : Channel.t
  ; quoted : string list
  ; blocks : Input.user_input_block list
  }

let field label = function
  | None -> []
  | Some value -> [ Printf.sprintf "%s=%s" label value ]

let words kind fields = String.concat " " (kind :: fields)

let surface_value = function
  | Surface_ref.Dashboard _ -> "dashboard"
  | Surface_ref.Slack { team_id; channel_id; channel_name; thread_ts } ->
    words "slack"
      (field "team" team_id
       @ [ "channel=" ^ channel_id ]
       @ field "name" (Option.map (Printf.sprintf "%S") channel_name)
       @ field "thread_ts" thread_ts)
  | Surface_ref.Discord { guild_id; channel_id; channel_name; parent_channel_id; thread_id } ->
    words "discord"
      (field "guild" guild_id
       @ [ "channel=" ^ channel_id ]
       @ field "name" (Option.map (Printf.sprintf "%S") channel_name)
       @ field "parent_channel" parent_channel_id
       @ field "thread" thread_id)
  | Surface_ref.Webhook { source; event_id = _ } -> Printf.sprintf "webhook source=%S" source
  | Surface_ref.Agent -> "agent"
  | Surface_ref.Broadcast -> "broadcast"
  | Surface_ref.Gate { label; address } ->
    words (Printf.sprintf "gate:%S" label)
      (List.map (fun (key, value) -> Printf.sprintf "%s=%S" key value) address)

let reply_value (channel : Channel.t) =
  match channel with
  | Dashboard _ -> "dashboard"
  | Slack { channel_id; thread_ts; team_id = _; user_id = _; sender_team_id = _; direct_messages_team_id = _ } ->
    words "slack" ([ "channel=" ^ channel_id ] @ field "thread_ts" thread_ts)
  | Discord { channel_id; thread_id; guild_id = _; parent_channel_id = _; reply_to_message_id = _; user_id = _ } ->
    words "discord" ([ "channel=" ^ channel_id ] @ field "thread" thread_id)
  | Telegram { chat_id; message_thread_id; bot_user_id = _; direct_messages_topic_id = _; reply_to_message_id = _; user_id = _ } ->
    words "telegram"
      ([ "chat=" ^ Int64.to_string chat_id ]
       @ field "thread" (Option.map string_of_int message_thread_id))
  | Imessage { chat_identifier; chat_guid = _; user_id = _ } ->
    Printf.sprintf "imessage chat=%S" chat_identifier
  | Gate { channel; conversation_id; workspace_id = _; user_id = _ } ->
    words (Printf.sprintf "gate:%S" channel)
      (field "conversation" (Option.map (Printf.sprintf "%S") conversation_id))
  | Keeper { keeper_name } -> Printf.sprintf "keeper:%S" keeper_name
  | Unrouted { reason } -> Printf.sprintf "unrouted(%S)" reason

(* The words the model already reads for an admitted request
   ([context.direct_input_source]): a request with no sender, connector
   speaker or agent session is a [local_request], not a proven operator. *)
let speaker_value = function
  | Keeper_input_speaker.Person Keeper_input_speaker.Owner -> "local_request"
  | Keeper_input_speaker.Person
      (Keeper_input_speaker.Keeper _ | Keeper_input_speaker.External _ | Keeper_input_speaker.Agent_session _)
  | Keeper_input_speaker.Host_prompt _ as speaker ->
    Keeper_input_speaker.header_value (Keeper_input_speaker.Present speaker)

let tag ~index ~total entry =
  let key = Prompt_names.keeper_context_input_entry_tag in
  match
    Prompt_registry.render_prompt_template key
      [ "index", string_of_int index
      ; "total", string_of_int total
      ; "speaker", speaker_value entry.speaker
      ; "surface", surface_value entry.surface
      ; "received_at", Masc_domain.iso8601_of_unix_seconds entry.received_at
      ; "reply_to", reply_value entry.reply_to
      ]
  with
  | Ok text -> String.trim text
  | Error detail ->
    Log.Keeper.warn "keeper context prompt %s did not render: %s" key detail;
    key ^ ": " ^ detail

(* The tag and quoted lines open the input. A text block that opens it
   carries them; an input that opens with media gets its own. *)
let entry_blocks ~index ~total entry =
  let head = String.concat "\n" (tag ~index ~total entry :: entry.quoted) in
  match entry.blocks with
  | Input.User_text text :: rest -> Input.User_text (head ^ "\n" ^ text) :: rest
  | (Input.User_image _ | Input.User_document _ | Input.User_audio _ | Input.User_attachment _) :: _
  | [] -> Input.User_text head :: entry.blocks

let join_touching_text blocks =
  List.fold_right (fun block acc ->
    match block, acc with
    | Input.User_text left, Input.User_text right :: rest -> Input.User_text (left ^ "\n\n" ^ right) :: rest
    | Input.User_text _, ([] | (Input.User_image _ | Input.User_document _ | Input.User_audio _ | Input.User_attachment _) :: _)
    | (Input.User_image _ | Input.User_document _ | Input.User_audio _ | Input.User_attachment _), _ ->
      block :: acc) blocks []

let render ?host_preface entries =
  let total = List.length entries in
  let inputs = List.concat (List.mapi (fun i entry -> entry_blocks ~index:(i + 1) ~total entry) entries) in
  let preface = match host_preface with
    | None -> []
    | Some text when String.equal (String.trim text) "" -> []
    | Some text -> [ Input.User_text text ] in
  join_touching_text (preface @ inputs)

let text blocks =
  blocks
  |> List.filter_map (function
    | Input.User_text text -> Some text
    | Input.User_image _ | Input.User_document _ | Input.User_audio _ | Input.User_attachment _ -> None)
  |> String.concat "\n\n"

let prompt_and_blocks blocks =
  let only_text =
    match blocks with
    | [ block ] ->
      (match block with
       | Input.User_text text -> Some text
       | Input.User_image _ | Input.User_document _ | Input.User_audio _ | Input.User_attachment _ -> None)
    | [] | _ :: _ :: _ -> None
  in
  match only_text with
  | Some text -> text, []
  | None -> text blocks, blocks
