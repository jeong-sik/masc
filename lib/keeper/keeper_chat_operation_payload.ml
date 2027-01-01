type person_caller =
  { user_id : Authz_types.User_id.t
  ; stored_scope : Authz_types.Authorization_scope.t
  }

let equal_person_caller left right =
  match left, right with
  | None, None -> true
  | Some left, Some right ->
    Authz_types.User_id.equal left.user_id right.user_id
    && Authz_types.Authorization_scope.equal left.stored_scope right.stored_scope
  | Some _, None | None, Some _ -> false
;;

let admit_person_caller ~engine_name ~user_id ~channel ~pat =
  Runtime_account_access.admit_by_engine_name
    ~engine_name
    ~owner:user_id
    ~channel
    ~pat
  |> Result.map (fun stored_scope -> { user_id; stored_scope })
;;

type slack_file =
  { file_id : string
  ; name : string option
  ; mimetype : string option
  ; size : int option
  }

type connector_attachment =
  | Discord_file of { attachment_id : string }
  | Slack_file of slack_file

type discord_selection =
  { question_message_id : string
  ; preferred : Keeper_model_choice.t option
  }

type decoded_source =
  { submitted_by : string
  ; thread_id : string
  ; continuation_channel : Keeper_continuation_channel.t
  ; surface : Surface_ref.t
  ; channel : string
  ; channel_user_id : string
  ; channel_user_name : string
  ; channel_workspace_id : string
  ; conversation_id : string option
  ; external_message_id : string option
  ; workspace_id : string option
  ; connector_attachments : connector_attachment list
  ; model_choice : discord_selection option
  ; extra_mentions : Keeper_identity.Keeper_id.t list
  ; sender_keeper : Keeper_identity.Keeper_id.t option
  ; user_row_origin : Keeper_chat_store.user_row_origin
  ; person_caller : person_caller option
  ; dashboard_sender : Authz_types.User_id.t option
  ; origin_turn_ref : Ids.Turn_ref.t option
  }

type guidance = Ordinary of string option | Side_question

type decoded_input =
  { message : string
  ; user_blocks : Keeper_multimodal_input.user_input_block list
  ; guidance : guidance
  ; surface_context : Yojson.Safe.t option
  ; attachments : Keeper_chat_store.attachment list
  }

let mention_policy = function
  | Surface_ref.Discord _ | Surface_ref.Slack _ -> Keeper_chat_store.Supplied_mentions
  | Surface_ref.Dashboard _ | Surface_ref.Gate _
  | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Webhook _ ->
    Keeper_chat_store.Parse_mentions
;;

let source_schema = "masc.keeper_chat_operation.source.v5"
let attachment_source_schema = "masc.keeper_chat_operation.source.v6"
let choice_source_schema = "masc.keeper_chat_operation.source.v7"
let input_schema = "masc.keeper_chat_operation.input.v1"

let guidance_of_fields ~mode ~instructions =
  match mode, instructions with
  | None, custom -> Ok (Ordinary custom)
  | Some (`String "side_question"), None -> Ok Side_question
  | Some (`String "side_question"), Some _ ->
      Error "side_question cannot be combined with turn_instructions"
  | Some _, _ -> Error "unsupported Keeper chat reply_mode"
;;

let render_guidance = function
  | Ordinary custom -> Ok custom
  | Side_question ->
      Prompt_registry.render_prompt_template Prompt_names.keeper_side_question []
      |> Result.map Option.some
;;

let encode_input {message; user_blocks; guidance; surface_context; attachments} =
  (* Keep the original encoding for ordinary messages. Their admission
     identity must survive a replay after an upgrade. *)
  let instructions, mode =
    match guidance with
    | Ordinary custom -> custom, []
    | Side_question -> None, [ "reply_mode", `String "side_question" ]
  in
  `Assoc
    ([ "schema", `String input_schema
     ; "message", `String message
     ; "user_blocks", Keeper_multimodal_input.user_blocks_to_yojson user_blocks
     ; ( "turn_instructions"
       , match instructions with None -> `Null | Some value -> `String value )
     ; ( "surface_context"
       , match surface_context with None -> `Null | Some value -> value )
     ; "attachments", Keeper_multimodal_input.attachments_to_yojson attachments
     ] @ mode)
;;

let input_to_json ~message ~user_blocks ~turn_instructions ~surface_context ~attachments =
  encode_input
    {message; user_blocks; guidance = Ordinary turn_instructions; surface_context; attachments}
;;

let string_field ~context fields name =
  match List.assoc name fields with
  | `String value -> Ok value
  | _ -> Error (Printf.sprintf "%s field %s must be a string" context name)
;;

let option_string = function None -> "" | Some value -> value

let validate_source_route ~thread_id ~continuation_channel ~surface ~channel
      ~channel_user_id ~channel_workspace_id ~conversation_id ~workspace_id =
  if String.trim thread_id = ""
  then Error "Keeper chat operation source thread_id must not be blank"
  else
    (* The stored channel word is decoded once; every arm below matches the
       connector kind instead of re-spelling (and re-casing) its word. *)
    let channel_kind =
      Keeper_continuation_channel.kind_of_channel_word channel
    in
    match continuation_channel, surface with
    | Keeper_continuation_channel.Dashboard _,
      ( Surface_ref.Dashboard _ | Surface_ref.Gate _ | Surface_ref.Agent
      | Surface_ref.Broadcast ) ->
      if String.trim channel_user_id = ""
      then Ok ()
      else Error "Dashboard Keeper chat operation cannot carry an external speaker"
    | ( Keeper_continuation_channel.Discord
          { guild_id
          ; channel_id
          ; parent_channel_id
          ; thread_id = route_thread
          ; user_id
          ; _
          }
      , Surface_ref.Discord
          { guild_id = surface_guild
          ; channel_id = surface_channel
          ; channel_name = _
          ; parent_channel_id = surface_parent
          ; thread_id = surface_thread
          } ) ->
      if channel_kind <> Keeper_continuation_channel.Kind_discord
      then Error "Discord Keeper chat operation channel must be discord"
      else if not (String.equal channel_user_id user_id)
      then Error "Discord Keeper chat operation speaker does not match continuation"
      else if not (String.equal channel_workspace_id (option_string guild_id))
      then Error "Discord Keeper chat operation workspace does not match continuation"
      else if workspace_id <> guild_id
      then Error "Discord Keeper chat operation typed workspace does not match continuation"
      else if
        guild_id <> surface_guild
        || not (String.equal channel_id surface_channel)
        || parent_channel_id <> surface_parent
        || route_thread <> surface_thread
      then Error "Discord Keeper chat operation surface does not match continuation"
      else Ok ()
    | ( Keeper_continuation_channel.Slack
          { team_id; channel_id; thread_ts; user_id }
      , Surface_ref.Slack
          { team_id = surface_team
          ; channel_id = surface_channel
          ; thread_ts = surface_thread
          } ) ->
      if channel_kind <> Keeper_continuation_channel.Kind_slack
      then Error "Slack Keeper chat operation channel must be slack"
      else if not (String.equal channel_user_id user_id)
      then Error "Slack Keeper chat operation speaker does not match continuation"
      else if not (String.equal channel_workspace_id (option_string team_id))
      then Error "Slack Keeper chat operation workspace does not match continuation"
      else if workspace_id <> team_id
      then Error "Slack Keeper chat operation typed workspace does not match continuation"
      else if
        team_id <> surface_team
        || not (String.equal channel_id surface_channel)
        || thread_ts <> surface_thread
      then Error "Slack Keeper chat operation surface does not match continuation"
      else Ok ()
    (* iMessage rides the generic gate surface ({!Surface_ref.Gate}), which
       carries its coordinates in an address assoc rather than in typed fields.
       So the pair check here is the connector label and the speaker; the
       conversation coordinate is checked where it is typed — the connector
       resolves the reply target against its own binding store at send time.
       Claiming a stronger check by reading strings out of the address would
       look like the Discord and Slack arms above without being one. *)
    | ( Keeper_continuation_channel.Telegram {bot_user_id;chat_id;message_thread_id;direct_messages_topic_id;reply_to_message_id;user_id}
      , (Surface_ref.Gate _ as actual_surface) ) ->
      if channel_kind <> Keeper_continuation_channel.Kind_telegram || channel_user_id<>Int64.to_string user_id
        || channel_workspace_id<>"" || workspace_id<>None
      then Error "Telegram Keeper operation speaker/channel/workspace differs from route"
      else if not (Keeper_telegram_coordinates.matches_surface
        ~bot_user_id ~chat_id ~message_thread_id ~direct_messages_topic_id ~reply_to_message_id actual_surface)
      then Error "Telegram Keeper operation surface differs from its exact route"
      else Ok ()
    | ( Keeper_continuation_channel.Imessage { user_id; _ }
      , Surface_ref.Gate { label = surface_label; _ } ) ->
      if channel_kind <> Keeper_continuation_channel.Kind_imessage
      then Error "iMessage Keeper chat operation channel must be imessage"
      else if
        Keeper_continuation_channel.kind_of_channel_word surface_label
        <> Keeper_continuation_channel.Kind_imessage
      then Error "iMessage Keeper chat operation surface does not match continuation"
      else if not (String.equal channel_user_id user_id)
      then Error "iMessage Keeper chat operation speaker does not match continuation"
      else Ok ()
    | ( Keeper_continuation_channel.Gate
          { channel = route_channel
          ; workspace_id = route_workspace
          ; conversation_id = route_conversation
          ; user_id
          }
      , Surface_ref.Gate { label = surface_label; _ } ) ->
      let expected_label =
        match channel_kind with
        | Keeper_continuation_channel.Kind_blank -> "gate"
        | Keeper_continuation_channel.Kind_dashboard
        | Kind_discord
        | Kind_slack
        | Kind_telegram
        | Kind_imessage
        | Kind_keeper ->
          Keeper_continuation_channel.channel_word_of_kind channel_kind
        | Keeper_continuation_channel.Kind_gate_label label -> label
      in
      if not (String.equal route_channel expected_label)
      then Error "Gate Keeper chat operation channel does not match continuation"
      else if not (String.equal surface_label route_channel)
      then Error "Gate Keeper chat operation surface does not match continuation"
      else if not (String.equal channel_user_id user_id)
      then Error "Gate Keeper chat operation speaker does not match continuation"
      else if not (String.equal (String.trim channel_workspace_id) (option_string route_workspace))
      then Error "Gate Keeper chat operation workspace does not match continuation"
      else if workspace_id <> route_workspace
      then Error "Gate Keeper chat operation typed workspace does not match continuation"
      else if conversation_id <> route_conversation
      then Error "Gate Keeper chat operation conversation does not match continuation"
      else Ok ()
    (* A Keeper reply route is internal by construction: it is created only
       when one Keeper asks another to run a turn, which is the Agent
       surface. There is no external speaker to attribute, so one carried
       here would name a person nobody routes the reply to. *)
    | Keeper_continuation_channel.Keeper _, Surface_ref.Agent ->
      if String.trim channel_user_id = ""
      then Ok ()
      else Error "Keeper-routed chat operation cannot carry an external speaker"
    | (Keeper_continuation_channel.Unrouted _, Surface_ref.Dashboard _)
    | (Keeper_continuation_channel.Unrouted _, Surface_ref.Discord _)
    | (Keeper_continuation_channel.Unrouted _, Surface_ref.Slack _)
    | (Keeper_continuation_channel.Unrouted _, Surface_ref.Webhook _)
    | (Keeper_continuation_channel.Unrouted _, Surface_ref.Agent)
    | (Keeper_continuation_channel.Unrouted _, Surface_ref.Broadcast)
    | (Keeper_continuation_channel.Unrouted _, Surface_ref.Gate _) ->
      Error "Keeper chat operation continuation must be routable"
    | (Keeper_continuation_channel.Dashboard _
      | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Slack _
      | Keeper_continuation_channel.Telegram _
      | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _
      | Keeper_continuation_channel.Keeper _), _ ->
      Error "Keeper chat operation surface kind does not match continuation"
;;

(* A sender Keeper is only ever written by the Keeper-to-Keeper submit path,
   which is the Agent surface with no connector speaker. Any other surface or
   a connector speaker beside it would name two different speakers. *)
let validate_sender_keeper ~sender_keeper ~surface ~channel_user_id =
  match sender_keeper with
  | None -> Ok ()
  | Some _ ->
    (match surface with
     | Surface_ref.Agent ->
       if String.trim channel_user_id = ""
       then Ok ()
       else Error "Keeper chat operation source cannot carry both a sender Keeper and an external speaker"
     | Surface_ref.Broadcast
     | Surface_ref.Dashboard _
     | Surface_ref.Discord _
     | Surface_ref.Slack _
     | Surface_ref.Webhook _
     | Surface_ref.Gate _ ->
       Error "Keeper chat operation source names a sender Keeper outside the Agent surface")
;;

let validate_person_caller ~person_caller ~sender_keeper ~continuation_channel ~channel_user_id =
  match person_caller with
  | None -> Ok ()
  | Some _ ->
    if Option.is_some sender_keeper
    then Error "Keeper chat operation source cannot carry both person_caller and sender_keeper"
    else if String.trim channel_user_id <> ""
    then Error "Keeper chat operation source cannot carry both person_caller and an external speaker"
    else (
      match continuation_channel with
      | Keeper_continuation_channel.Dashboard _ -> Ok ()
      | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Slack _
      | Keeper_continuation_channel.Telegram _
      | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _
      | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ ->
        Error "Keeper chat operation person_caller requires a Dashboard continuation channel")
;;

(* The route names the person who wrote a dashboard message. Any other
   speaker beside it would name two writers. *)
let validate_dashboard_sender ~dashboard_sender ~person_caller ~sender_keeper ~surface
      ~continuation_channel ~channel_user_id =
  match dashboard_sender with
  | None -> Ok ()
  | Some (_ : Authz_types.User_id.t) ->
    if Option.is_some person_caller
    then Error "Keeper chat operation source cannot carry both dashboard_sender and person_caller"
    else if Option.is_some sender_keeper
    then Error "Keeper chat operation source cannot carry both dashboard_sender and sender_keeper"
    else if String.trim channel_user_id <> ""
    then Error "Keeper chat operation source cannot carry both dashboard_sender and an external speaker"
    else (
      match continuation_channel with
      | Keeper_continuation_channel.Dashboard _ ->
        (match surface with
         | Surface_ref.Agent ->
           Error "Keeper chat operation dashboard_sender cannot name an agent session's message"
         | Surface_ref.Broadcast
         | Surface_ref.Dashboard _
         | Surface_ref.Discord _
         | Surface_ref.Slack _
         | Surface_ref.Webhook _
         | Surface_ref.Gate _ -> Ok ())
      | Keeper_continuation_channel.Discord _
      | Keeper_continuation_channel.Slack _
      | Keeper_continuation_channel.Telegram _
      | Keeper_continuation_channel.Imessage _
      | Keeper_continuation_channel.Gate _
      | Keeper_continuation_channel.Keeper _
      | Keeper_continuation_channel.Unrouted _ ->
        Error "Keeper chat operation dashboard_sender requires a Dashboard continuation channel")
;;

let person_caller_to_json = function
  | None -> Ok `Null
  | Some { user_id; stored_scope } ->
    let open Result.Syntax in
    let* scope_body =
      Authz_scope_body.to_body stored_scope
      |> Result.map_error Authz_body.error_to_string
    in
    Ok
      (`Assoc
         [ "user_id", `String (Authz_types.User_id.to_string user_id)
         ; "stored_scope", Authz_body.to_yojson scope_body
         ])
;;

let person_caller_of_json = function
  | `Null -> Ok None
  | json ->
    let open Result.Syntax in
    let context = "Keeper chat operation person_caller" in
    let* fields =
      Json_decode_fields.object_fields ~context ~required:[ "user_id"; "stored_scope" ] json
    in
    let* raw_user_id = string_field ~context fields "user_id" in
    let* user_id =
      Authz_types.User_id.of_string raw_user_id
      |> Result.map_error Authz_id.error_to_string
    in
    (* Keeper_chat_operation.canonical_json sorts every object's keys alphabetically
       before persisting to SQLite, whereas Authz_scope_body.of_body requires exact
       member order [runtimes; channels; allowed_effects]. Validate strictly and
       normalize key order before decoding the scope. *)
    let* scope_fields =
      Json_decode_fields.object_fields
        ~context:(context ^ " stored_scope")
        ~required:[ "runtimes"; "channels"; "allowed_effects" ]
        (List.assoc "stored_scope" fields)
    in
    let normalized_scope_json =
      `Assoc
        [ "runtimes", List.assoc "runtimes" scope_fields
        ; "channels", List.assoc "channels" scope_fields
        ; "allowed_effects", List.assoc "allowed_effects" scope_fields
        ]
    in
    let* scope_body =
      Authz_body.of_yojson normalized_scope_json
      |> Result.map_error Authz_body.error_to_string
    in
    let* stored_scope =
      Authz_scope_body.of_body scope_body
      |> Result.map_error Authz_scope_body.error_to_string
    in
    Ok (Some { user_id; stored_scope })
;;

let encode_source_to_json ~person_caller ~dashboard_sender ~submitted_by ~thread_id ~continuation_channel ~surface
      ~channel ~channel_user_id ~channel_user_name ~channel_workspace_id
      ~conversation_id ~external_message_id ~workspace_id
      ~extra_mentions
      ~sender_keeper
      ~user_row_origin =
  let open Result.Syntax in
  let* () =
    if String.trim submitted_by = ""
    then Error "Keeper chat operation source submitted_by must not be blank"
    else
      validate_source_route
        ~thread_id
        ~continuation_channel
        ~surface
        ~channel
        ~channel_user_id
        ~channel_workspace_id
        ~conversation_id
        ~workspace_id
  in
  let* () = validate_sender_keeper ~sender_keeper ~surface ~channel_user_id in
  let* () =
    validate_person_caller
      ~person_caller
      ~sender_keeper
      ~continuation_channel
      ~channel_user_id
  in
  let* () =
    validate_dashboard_sender
      ~dashboard_sender
      ~person_caller
      ~sender_keeper
      ~surface
      ~continuation_channel
      ~channel_user_id
  in
  let* person_caller_json = person_caller_to_json person_caller in
  let user_row_origin =
    match user_row_origin with
    | Keeper_chat_store.Needs_append -> "needs_append"
    | Keeper_chat_store.Already_persisted_upstream -> "already_persisted_upstream"
  in
  Ok
    (`Assoc
       [ "schema", `String source_schema
       ; "submitted_by", `String submitted_by
       ; "thread_id", `String thread_id
       ; "continuation_channel", Keeper_continuation_channel.to_yojson continuation_channel
       ; "surface", Surface_ref.to_json surface
       ; "channel", `String channel
       ; "channel_user_id", `String channel_user_id
       ; "channel_user_name", `String channel_user_name
       ; "channel_workspace_id", `String channel_workspace_id
       ; ( "conversation_id"
         , match conversation_id with None -> `Null | Some value -> `String value )
       ; ( "external_message_id"
         , match external_message_id with None -> `Null | Some value -> `String value )
       ; ( "workspace_id"
         , match workspace_id with None -> `Null | Some value -> `String value )
       ; "extra_mentions", Keeper_lane_mentions.ids_to_json extra_mentions
       ; ( "sender_keeper"
         , match sender_keeper with
           | None -> `Null
           | Some keeper_id -> `String (Keeper_identity.Keeper_id.to_string keeper_id) )
       ; "user_row_origin", `String user_row_origin
       ; "person_caller", person_caller_json
       ; ( "dashboard_sender"
         , match dashboard_sender with
           | None -> `Null
           | Some user_id -> `String (Authz_types.User_id.to_string user_id) )
       ])
;;

let source_to_json_with_person_caller ~person_caller =
  encode_source_to_json ~person_caller ~dashboard_sender:None
;;

let source_to_json_with_dashboard_sender ~dashboard_sender =
  encode_source_to_json ~person_caller:None ~dashboard_sender
;;

let dashboard_writer (source : decoded_source) =
  match source.person_caller with
  | Some caller -> Some caller.user_id
  | None -> source.dashboard_sender
;;

let source_to_json ~submitted_by ~thread_id ~continuation_channel ~surface
      ~channel ~channel_user_id ~channel_user_name ~channel_workspace_id
      ~conversation_id ~external_message_id ~workspace_id ~extra_mentions
      ~sender_keeper ~user_row_origin =
  encode_source_to_json
    ~person_caller:None
    ~dashboard_sender:None
    ~submitted_by
    ~thread_id
    ~continuation_channel
    ~surface
    ~channel
    ~channel_user_id
    ~channel_user_name
    ~channel_workspace_id
    ~conversation_id
    ~external_message_id
    ~workspace_id
    ~extra_mentions
    ~sender_keeper
    ~user_row_origin
;;

let canonical_discord_id = Discord_wire.Snowflake.is_valid

module File_ids = Set.Make (String)

let discord_files ids =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | id :: rest ->
      if not (canonical_discord_id id) || File_ids.mem id seen then loop seen acc rest
      else loop (File_ids.add id seen) (Discord_file { attachment_id = id } :: acc) rest
  in
  loop File_ids.empty [] ids

let discord_file_kind = "discord_file"

let slack_file_kind = "slack_file"


let nullable_string ~context fields name =
  match List.assoc name fields with
  | `Null -> Ok None
  | `String value when String.trim value <> "" -> Ok (Some value)
  | _ -> Error (Printf.sprintf "%s field %s must be a nonblank string or null" context name)
;;

let nullable_size ~context fields name =
  match List.assoc name fields with
  | `Null -> Ok None
  | `Int value when value >= 0 -> Ok (Some value)
  | _ -> Error (Printf.sprintf "%s field %s must be a non-negative integer or null" context name)
;;

let decode_connector_attachments ~continuation_channel ~external_message_id json =
  let open Result.Syntax in
  match continuation_channel, external_message_id, json with
  | Keeper_continuation_channel.Discord { reply_to_message_id; _ }, Some original,
    `List (_ :: _ as values)
    when reply_to_message_id = Some original && canonical_discord_id original ->
    let rec loop seen acc = function
    | [] -> Ok (List.rev acc)
    | value :: rest ->
      let* fields = Json_decode_fields.object_fields ~context:"Connector attachment"
        ~required:[ "kind"; "attachment_id" ] value in
      let* kind = string_field ~context:"Connector attachment" fields "kind" in
      let* id = string_field ~context:"Connector attachment" fields "attachment_id" in
      if not (String.equal kind discord_file_kind)
      then Error "Unknown Discord attachment kind"
      else if not (canonical_discord_id id) || File_ids.mem id seen
      then Error "Connector attachment ID is invalid or duplicated"
      else loop (File_ids.add id seen) (Discord_file { attachment_id = id } :: acc) rest
    in
    loop File_ids.empty [] values
  | Keeper_continuation_channel.Slack _, Some original, `List (_ :: _ as values)
    when String.trim original <> "" ->
    let context = "Connector attachment" in
    let rec loop seen acc = function
    | [] -> Ok (List.rev acc)
    | value :: rest ->
      let* fields = Json_decode_fields.object_fields ~context
        ~required:[ "kind"; "file_id"; "name"; "mimetype"; "size" ] value in
      let* kind = string_field ~context fields "kind" in
      let* file_id = string_field ~context fields "file_id" in
      let* name = nullable_string ~context fields "name" in
      let* mimetype = nullable_string ~context fields "mimetype" in
      let* size = nullable_size ~context fields "size" in
      if kind <> slack_file_kind
         || not (Slack_file_object.valid_id file_id)
         || File_ids.mem file_id seen
      then Error "Connector attachment kind or ID is invalid or duplicated"
      else
        loop (File_ids.add file_id seen) (Slack_file { file_id; name; mimetype; size } :: acc) rest
    in
    loop File_ids.empty [] values
  (* The guards above are runtime checks, so Discord/Slack with another reply
     target, original ID, or attachment shape falls through to the alternatives
     below. Every other connector is named so a new one must decide here
     whether it can carry attachments; a wildcard would reject it without a
     compile error. *)
  | ( Keeper_continuation_channel.Discord _
    | Keeper_continuation_channel.Dashboard _
    | Keeper_continuation_channel.Slack _
    | Keeper_continuation_channel.Telegram _
    | Keeper_continuation_channel.Imessage _
    | Keeper_continuation_channel.Gate _
    | Keeper_continuation_channel.Keeper _
    | Keeper_continuation_channel.Unrouted _ ), _, _ ->
    Error "Connector attachments require a matching Discord or Slack original message"
;;

let source_of_json json =
  let open Result.Syntax in
  let context = "Keeper chat operation source" in
  let* extension =
    match Json_util.assoc_member_opt "schema" json with
    | Some (`String schema) when String.equal schema source_schema -> Ok `Plain
    | Some (`String schema) when String.equal schema attachment_source_schema -> Ok `Attachments
    | Some (`String schema) when String.equal schema choice_source_schema -> Ok `Choice
    | _ -> Error "Keeper chat operation source schema is unsupported"
  in
  let* fields =
    Json_decode_fields.object_fields ~context
      ~required:
        ([ "schema"
        ; "submitted_by"
        ; "thread_id"
        ; "continuation_channel"
        ; "surface"
        ; "channel"
        ; "channel_user_id"
        ; "channel_user_name"
        ; "channel_workspace_id"
        ; "conversation_id"
        ; "external_message_id"
        ; "workspace_id"
        ; "extra_mentions"
        ; "sender_keeper"
        ; "user_row_origin"
        ; "person_caller"
        ; "dashboard_sender"
        ] @ match extension with
            | `Plain -> []
            | `Attachments -> [ "connector_attachments" ]
            | `Choice -> [ "model_choice"; "question_message_id" ])
      ~optional:[ "origin_turn_ref" ]
      json
  in
  let* submitted_by = string_field ~context fields "submitted_by" in
  let* () =
    if String.trim submitted_by = ""
    then Error "Keeper chat operation source submitted_by must not be blank"
    else Ok ()
  in
  let* thread_id = string_field ~context fields "thread_id" in
  let* continuation_channel =
    Keeper_continuation_channel.of_yojson (List.assoc "continuation_channel" fields)
  in
  let* surface = Surface_ref.of_json (List.assoc "surface" fields) in
  let* channel = string_field ~context fields "channel" in
  let* channel_user_id = string_field ~context fields "channel_user_id" in
  let* channel_user_name = string_field ~context fields "channel_user_name" in
  let* channel_workspace_id = string_field ~context fields "channel_workspace_id" in
  let optional_string name =
    match List.assoc name fields with
    | `Null -> Ok None
    | `String value when String.trim value <> "" -> Ok (Some value)
    | `String _ -> Error (Printf.sprintf "%s field %s must not be blank" context name)
    | _ -> Error (Printf.sprintf "%s field %s must be a string or null" context name)
  in
  let* conversation_id = optional_string "conversation_id" in
  let* external_message_id = optional_string "external_message_id" in
  let* workspace_id = optional_string "workspace_id" in
  let* extra_mentions =
    Keeper_lane_mentions.ids_of_json (List.assoc "extra_mentions" fields)
    |> Result.map_error (fun detail -> context ^ " extra " ^ detail)
  in
  let* sender_keeper =
    match List.assoc "sender_keeper" fields with
    | `Null -> Ok None
    | `String value ->
      (match Keeper_identity.Keeper_id.of_string value with
       | Some keeper_id -> Ok (Some keeper_id)
       | None -> Error "Keeper chat operation source sender_keeper must not be blank")
    | _ -> Error "Keeper chat operation source sender_keeper must be a string or null"
  in
  let* user_row_origin =
    match List.assoc "user_row_origin" fields with
    | `String "needs_append" -> Ok Keeper_chat_store.Needs_append
    | `String "already_persisted_upstream" ->
      Ok Keeper_chat_store.Already_persisted_upstream
    | `String _ -> Error "Keeper chat operation source user_row_origin is unsupported"
    | _ -> Error "Keeper chat operation source user_row_origin must be a string"
  in
  let* person_caller = person_caller_of_json (List.assoc "person_caller" fields) in
  let* dashboard_sender =
    match List.assoc "dashboard_sender" fields with
    | `Null -> Ok None
    | `String value ->
      Authz_types.User_id.of_string value
      |> Result.map Option.some
      |> Result.map_error (fun error ->
        "Keeper chat operation source dashboard_sender: " ^ Authz_id.error_to_string error)
    | _ -> Error "Keeper chat operation source dashboard_sender must be a string or null"
  in
  let* origin_turn_ref =
    match List.assoc_opt "origin_turn_ref" fields with
    | None | Some `Null -> Ok None
    | Some value ->
      Ids.Turn_ref.of_yojson value
      |> Result.map Option.some
      |> Result.map_error (fun detail ->
        "Keeper chat operation source origin_turn_ref: " ^ detail)
  in
  let* connector_attachments =
    if extension = `Attachments then
      decode_connector_attachments ~continuation_channel ~external_message_id
        (List.assoc "connector_attachments" fields)
    else Ok []
  in
  let* () =
    validate_source_route
      ~thread_id
      ~continuation_channel
      ~surface
      ~channel
      ~channel_user_id
      ~channel_workspace_id
      ~conversation_id
      ~workspace_id
  in
  let* () = validate_sender_keeper ~sender_keeper ~surface ~channel_user_id in
  let* () =
    validate_person_caller
      ~person_caller
      ~sender_keeper
      ~continuation_channel
      ~channel_user_id
  in
  let* () =
    validate_dashboard_sender
      ~dashboard_sender
      ~person_caller
      ~sender_keeper
      ~surface
      ~continuation_channel
      ~channel_user_id
  in
  let* model_choice =
    match extension with
    | `Plain | `Attachments -> Ok None
    | `Choice ->
      let* question_message_id = string_field ~context fields "question_message_id" in
      (match continuation_channel, external_message_id with
       | Keeper_continuation_channel.Discord { reply_to_message_id; _ }, Some id
         when reply_to_message_id = Some id
              && canonical_discord_id id && canonical_discord_id channel_user_id
              && canonical_discord_id question_message_id && question_message_id <> id ->
         let* preferred = match List.assoc "model_choice" fields with
           | `Null -> Ok None
           | value -> Keeper_model_choice.of_json value |> Result.map Option.some
         in
         Ok (Some { question_message_id; preferred })
       | Discord _, _
       | (Telegram _ | Slack _ | Imessage _ | Gate _ | Dashboard _ | Keeper _ | Unrouted _), _ ->
         Error "A model choice requires an identified Discord request")
  in
  Ok
    { submitted_by
    ; thread_id
    ; continuation_channel
    ; surface
    ; channel
    ; channel_user_id
    ; channel_user_name
    ; channel_workspace_id
    ; conversation_id
    ; external_message_id
    ; workspace_id
    ; connector_attachments
    ; model_choice
    ; extra_mentions
    ; sender_keeper
    ; user_row_origin
    ; person_caller
    ; dashboard_sender
    ; origin_turn_ref
    }
;;

let discord_context_message_id source =
  match source.model_choice with
  | Some selection -> Some selection.question_message_id
  | None -> source.external_message_id
;;

let with_model_choice ~source { question_message_id; preferred } =
  match source with
  | `Assoc fields when List.assoc_opt "schema" fields = Some (`String source_schema) ->
    let encoded =
      `Assoc (("schema", `String choice_source_schema)
              :: ("question_message_id", `String question_message_id)
              :: ("model_choice", Option.fold ~none:`Null ~some:Keeper_model_choice.to_json preferred)
              :: List.remove_assoc "schema" fields)
    in
    Result.map (fun _ -> encoded) (source_of_json encoded)
  | _ -> Error "Model choice requires an unmodified text message source"
;;

let with_origin_turn_ref ~source turn_ref =
  match source with
  | `Assoc fields ->
    let encoded =
      `Assoc
        (("origin_turn_ref", Ids.Turn_ref.to_yojson turn_ref)
         :: List.remove_assoc "origin_turn_ref" fields)
    in
    Result.map (fun _ -> encoded) (source_of_json encoded)
  | _ -> Error "Origin turn_ref source must be an object"
;;

let with_connector_attachments ~source attachments =
  match attachments, source with
  | [], source -> Ok source
  | attachments, `Assoc fields ->
    let refs =
      List.map
        (function
          | Discord_file { attachment_id } ->
            `Assoc [ "kind", `String discord_file_kind; "attachment_id", `String attachment_id ]
          | Slack_file { file_id; name; mimetype; size } ->
            let nullable = function None -> `Null | Some value -> `String value in
            `Assoc
              [ "kind", `String slack_file_kind
              ; "file_id", `String file_id
              ; "name", nullable name
              ; "mimetype", nullable mimetype
              ; "size", (match size with None -> `Null | Some bytes -> `Int bytes)
              ])
        attachments
    in
    let encoded =
      `Assoc
        (("schema", `String attachment_source_schema)
         :: ("connector_attachments", `List refs)
         :: List.remove_assoc "schema" fields)
    in
    Result.map (fun _ -> encoded) (source_of_json encoded)
  | _ -> Error "Connector attachment source must be an object"
;;

let input_of_json json =
  let open Result.Syntax in
  let context = "Keeper chat operation input" in
  let* fields =
    Json_decode_fields.object_fields ~context
      ~required:
        [ "schema"
        ; "message"
        ; "user_blocks"
        ; "turn_instructions"
        ; "surface_context"
        ; "attachments"
        ]
      ~optional:[ "reply_mode" ]
      json
  in
  let* schema = string_field ~context fields "schema" in
  let* () =
    if String.equal schema input_schema
    then Ok ()
    else Error "Keeper chat operation input schema is unsupported"
  in
  let* message = string_field ~context fields "message" in
  let* user_blocks =
    Keeper_multimodal_input.parse_user_blocks
      (`Assoc [ "user_blocks", List.assoc "user_blocks" fields ])
  in
  let* turn_instructions =
    match List.assoc "turn_instructions" fields with
    | `Null -> Ok None
    | `String value -> Ok (Some value)
    | _ -> Error "Keeper chat operation input turn_instructions must be string or null"
  in
  let* guidance =
    guidance_of_fields ~mode:(List.assoc_opt "reply_mode" fields) ~instructions:turn_instructions
  in
  let surface_context =
    match List.assoc "surface_context" fields with `Null -> None | value -> Some value
  in
  let* attachments =
    Keeper_multimodal_input.parse_attachments
      (`Assoc [ "attachments", List.assoc "attachments" fields ])
  in
  let user_blocks =
    Keeper_multimodal_input.normalize_user_blocks ~attachments user_blocks
  in
  Ok { message; user_blocks; guidance; surface_context; attachments }
;;
