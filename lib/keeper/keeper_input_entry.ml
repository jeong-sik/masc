module Input = Keeper_multimodal_input
module Channel = Keeper_continuation_channel
module Laws = Outside_text_laws

type writer =
  | Spoken of Outside_text_writer.identity
  | Keeper_row

type quoted =
  | Host_note of string
  | Speaker_line of string
  | Written_by of Outside_text_writer.identity * string

let quoted_text = function
  | Host_note line | Speaker_line line | Written_by ((_ : Outside_text_writer.identity), line) ->
    line

let map_quoted_text f = function
  | Host_note line -> Host_note (f line)
  | Speaker_line line -> Speaker_line (f line)
  | Written_by (writer, line) -> Written_by (writer, f line)

type t =
  { speaker : Keeper_input_speaker.t
  ; writer : writer
  ; surface : Surface_ref.t
  ; received_at : float
  ; reply_to : Channel.t
  ; quoted : quoted list
  ; blocks : Input.user_input_block list
  }

let speaker_writer ?slack_bot_id ~accounts_off ~dashboard_sender ~surface ~reply_to = function
  | Keeper_input_speaker.Owner ->
    (match dashboard_sender with
     | Some person -> Spoken (Laws.Masc_person person)
     | None -> Spoken (if accounts_off () then Laws.Operator_console else Laws.Unknown_writer))
  (* The owner's account and a guest wrote in the same chat as any other
     account, so the writer comes from the same account facts. *)
  | Keeper_input_speaker.Owner_account
      { Keeper_input_speaker.user_id; channel = (_ : string); user_name = (_ : string option) }
  | Keeper_input_speaker.External
      { Keeper_input_speaker.user_id; channel = (_ : string); user_name = (_ : string option) }
  | Keeper_input_speaker.Guest
      { Keeper_input_speaker.user_id; channel = (_ : string); user_name = (_ : string option) } ->
    (match surface, user_id with
     | Surface_ref.Slack _, (Some _ | None) ->
       Spoken
         (Outside_text_writer.slack_writer
            ~team_id:(Channel.slack_sender_team_id reply_to)
            ~user_id
            ~bot_id:(Option.map Authz_types.Slack_bot_id.to_string slack_bot_id))
     | Surface_ref.Discord _, Some user -> Spoken (Laws.Discord_account user)
     | Surface_ref.Discord _, None
     | ( ( Surface_ref.Dashboard _ | Surface_ref.Webhook _ | Surface_ref.Agent
         | Surface_ref.Broadcast | Surface_ref.Gate _ )
       , (Some _ | None) ) ->
       Spoken Laws.Unknown_writer)
  | Keeper_input_speaker.Agent_session (_ : string) -> Spoken Laws.Unknown_writer
  | Keeper_input_speaker.Keeper (_ : Keeper_identity.Keeper_id.t) -> Keeper_row

(* Each kind of text goes through the proved [entry_writers]: a message as
   [Spoken], a Keeper's row as a row without its field, the quoted lines as
   [Embedded]. *)
let writers entries =
  let entry_writers entry =
    let own =
      match entry.writer with
      | Spoken identity -> Laws.Spoken identity
      | Keeper_row -> Laws.Carried_row None
    in
    let quoted =
      List.filter_map
        (function
          | Host_note (_ : string) | Speaker_line (_ : string) -> None
          | Written_by (identity, (_ : string)) -> Some identity)
        entry.quoted
    in
    Laws.entry_writers own @ Laws.entry_writers (Laws.Embedded quoted)
  in
  let held acc writer = Laws.mem_identity Authz_types.User_id.equal String.equal acc writer in
  List.rev
    (List.fold_left
       (fun acc writer -> if held acc writer then acc else writer :: acc)
       []
       (List.concat_map entry_writers entries))

(* Every value is quoted, ids included, so no value can end the tag or
   start a line. *)
let field label = function
  | None -> []
  | Some value -> [ Printf.sprintf "%s=%S" label value ]

let required label value = [ Printf.sprintf "%s=%S" label value ]

let words kind fields = String.concat " " (kind :: fields)

let surface_value = function
  | Surface_ref.Dashboard _ -> "dashboard"
  | Surface_ref.Slack { team_id; channel_id; channel_name; thread_ts } ->
    words "slack"
      (field "team" team_id
       @ required "channel" channel_id
       @ field "name" channel_name
       @ field "thread_ts" thread_ts)
  | Surface_ref.Discord { guild_id; channel_id; channel_name; parent_channel_id; thread_id } ->
    words "discord"
      (field "guild" guild_id
       @ required "channel" channel_id
       @ field "name" channel_name
       @ field "parent_channel" parent_channel_id
       @ field "thread" thread_id)
  | Surface_ref.Webhook { source; event_id = _ } -> Printf.sprintf "webhook source=%S" source
  | Surface_ref.Agent -> "agent"
  | Surface_ref.Broadcast -> "broadcast"
  | Surface_ref.Gate { label; address } ->
    words (Printf.sprintf "gate:%S" label)
      (List.map (fun (key, value) -> Printf.sprintf "%S=%S" key value) address)

let reply_value (channel : Channel.t) =
  match channel with
  | Dashboard _ -> "dashboard"
  | Slack { channel_id; thread_ts; _ } ->
    words "slack" (required "channel" channel_id @ field "thread_ts" thread_ts)
  | Discord { channel_id; thread_id; guild_id = _; parent_channel_id = _; reply_to_message_id = _; user_id = _ } ->
    words "discord" (required "channel" channel_id @ field "thread" thread_id)
  | Telegram { chat_id; message_thread_id; bot_user_id = _; direct_messages_topic_id = _; reply_to_message_id = _; user_id = _ } ->
    words "telegram"
      (required "chat" (Int64.to_string chat_id)
       @ field "thread" (Option.map string_of_int message_thread_id))
  | Imessage { chat_identifier; chat_guid = _; user_id = _ } ->
    Printf.sprintf "imessage chat=%S" chat_identifier
  | Gate { channel; conversation_id; workspace_id = _; user_id = _ } ->
    words (Printf.sprintf "gate:%S" channel)
      (field "conversation" conversation_id)
  | Keeper { keeper_name } -> Printf.sprintf "keeper:%S" keeper_name
  | Unrouted { reason } -> Printf.sprintf "unrouted(%S)" reason

(* The words the model already reads for an admitted request
   ([context.direct_input_source]): a request with no sender, connector
   speaker or agent session is a [local_request], not a proven operator. *)
let speaker_value = function
  | Keeper_input_speaker.Person Keeper_input_speaker.Owner -> "local_request"
  | Keeper_input_speaker.Person
      ( Keeper_input_speaker.Owner_account _ | Keeper_input_speaker.Keeper _
      | Keeper_input_speaker.External _ | Keeper_input_speaker.Guest _
      | Keeper_input_speaker.Agent_session _ )
  | Keeper_input_speaker.Host_prompt _ as speaker ->
    Keeper_input_speaker.header_value (Keeper_input_speaker.Present speaker)

let host_line key values =
  match Prompt_registry.render_prompt_template key values with
  | Ok text -> String.trim text
  | Error detail ->
    Log.Keeper.warn "keeper context prompt %s did not render: %s" key detail;
    key ^ ": " ^ detail

let tag ~index ~total entry =
  host_line Prompt_names.keeper_context_input_entry_tag
    [ "index", string_of_int index
    ; "total", string_of_int total
    ; "speaker", speaker_value entry.speaker
    ; "surface", surface_value entry.surface
    ; "received_at", Masc_domain.iso8601_of_unix_seconds entry.received_at
    ; "reply_to", reply_value entry.reply_to
    ]

(* The other kinds do not say whether a reply was written. A restart or a stop
   can cut a delivery short after the history took the reply, and that gives no
   line. *)
let undelivered_reply (operation : Keeper_chat_operation.t) =
  match operation.state with
  | Queued | Running _ | Succeeded _ | Cancelled _
  | Failed
      { failure =
          { kind =
              ( Interrupted_by_restart | Turn_cancelled | Turn_exception | Store_unavailable
              | No_queued_operation | Invalid_input | Turn_invariant )
          ; _
          }
      ; _
      } -> None
  | Failed { failure = { kind = Delivery_failed; detail; _ }; _ } ->
    let reply_to =
      match Keeper_chat_operation_payload.source_of_json operation.source with
      | Ok source -> reply_value source.continuation_channel
      | Error problem -> Printf.sprintf "unreadable(%S)" problem
    in
    Some
      (Host_note
         (host_line Prompt_names.keeper_context_undelivered_reply
            [ "received_at", Masc_domain.iso8601_of_unix_seconds operation.created_at
            ; "reply_to", reply_to
            ; "reason", Keeper_request_failure.sanitize_person_text detail
            ]))

(* JSON quoting ends the subject where it ends and leaves its letters readable. *)
let cut_call_text (call : Keeper_chat_tool_trail.cut_call) =
  match call.subject with
  | None -> call.tool
  | Some subject -> call.tool ^ " " ^ Yojson.Safe.to_string (`String subject)

let earlier_run_cut_off cut_calls =
  Host_note (host_line Prompt_names.keeper_context_earlier_run_cut_off [])
  :: (match cut_calls with
      | [] -> []
      | _ :: _ ->
        [ Host_note
            (host_line Prompt_names.keeper_context_cut_calls
               [ "calls", String.concat "; " (List.map cut_call_text cut_calls) ])
        ])

(* The tag and quoted lines open the input, each a host line that opens
   with the turn's marker. A quoted line carries a writer's words after its
   host prefix and stays one line. A text block that opens the input
   carries them; an input that opens with media gets its own. *)
let entry_blocks ~marker ~index ~total entry =
  let head =
    String.concat "\n"
      (List.map (Keeper_input_marker.mark_line marker)
         (tag ~index ~total entry :: List.map quoted_text entry.quoted))
  in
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

(* One final response serves the whole turn. Only describe it as a reply to
   the asking Keeper when every input has that speaker and that route. A
   Keeper acting for a person can have the person's channel instead. *)
let delegate_preface entries =
  let module Id = Keeper_identity.Keeper_id in
  let asker entry =
    match entry.surface with
    | Surface_ref.Agent ->
      let open Keeper_input_speaker in
      (match entry.speaker with
       | Person (Keeper id) ->
         if Channel.is_lane_of ~keeper_name:(Id.to_string id) entry.reply_to
         then Some id
         else None
       | Person (Owner | Owner_account _ | External _ | Guest _ | Agent_session _)
       | Host_prompt _ -> None)
    | Surface_ref.Dashboard _ | Slack _ | Discord _ | Webhook _ | Broadcast | Gate _ ->
      None
  in
  match entries with
  | [] -> None
  | first :: rest ->
    (match asker first with
     | Some id when List.for_all (fun e -> Option.equal Id.equal (Some id) (asker e)) rest ->
       Some
         [ host_line Prompt_names.keeper_context_delegate_reply
             [ "keeper", Printf.sprintf "%S" (Id.to_string id) ] ]
     | None | Some _ -> None)

let render ~marker ?host_preface entries =
  let total = List.length entries in
  let inputs =
    List.concat (List.mapi (fun i entry -> entry_blocks ~marker ~index:(i + 1) ~total entry) entries)
  in
  let guidance =
    match host_preface with
    | Some _ -> host_preface
    | None -> delegate_preface entries
  in
  let preface = match guidance with
    | None -> []
    | Some lines when List.for_all (fun line -> String.equal (String.trim line) "") lines -> []
    | Some lines ->
      (* One element is one host line: a break inside it becomes a space,
         so text a writer chose cannot open a marked line of its own. *)
      [ Input.User_text
          (String.concat "\n"
             (List.map
                (fun line -> if String.equal line "" then line else Keeper_input_marker.mark_line marker line)
                lines))
      ] in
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
