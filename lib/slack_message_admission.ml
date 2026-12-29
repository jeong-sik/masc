type route =
  | Triggered_route
  | Ambient_route
  | Owner_mention_route
[@@deriving enumerate]

let route_name = function
  | Triggered_route -> "triggered"
  | Ambient_route -> "ambient"
  | Owner_mention_route -> "owner_mention"
;;

let route (item : Keeper_external_attention.item) =
  let unknown = Error "original Slack attention has no unique known admission route" in
  match List.filter (fun (name, _) -> String.equal name "route") item.metadata with
  | [ (_, name) ] ->
    List.find_opt (fun route -> String.equal (route_name route) name) all_of_route
    |> Option.fold ~none:unknown ~some:Result.ok
  | [] | _ :: _ :: _ -> unknown
;;

let key = "slack_admission"

let fields metadata =
  let open Result.Syntax in
  let invalid = Error "incomplete or invalid Slack message admission" in
  let read fields =
    let* () =
      Json_util.reject_unknown_fields ~surface:key
        ~allowed:[ "app_team_id"; "sender_team_id"; "channel_type"; "is_app_mention"
                 ; "viewing_context"; "registration" ] fields
      |> Result.map_error (fun _ -> "ambiguous Slack message admission")
    in
    match List.assoc_opt "registration" fields with
    | Some `Null -> Ok (fields, None)
    | Some (`String value) when Option.is_some (Authz_record.Hash.of_hex value) ->
      Ok (fields, Some value)
    | None | Some _ -> invalid
  in
  match List.filter (fun (name, _) -> String.equal name key) metadata with
  | [ _, encoded ] ->
    (match Yojson.Safe.from_string encoded with
     | `Assoc fields -> read fields
     | _ | exception Yojson.Json_error _ -> invalid)
  | [] | _ :: _ :: _ -> invalid
;;

let bot_thread_key ~team_id ~channel_id ~thread_ts ~ts =
  Printf.sprintf "slack:bot-mention:%s:%s:%s"
    team_id channel_id (Option.value thread_ts ~default:ts)
;;

let bot_thread_operation (item : Keeper_external_attention.item) =
  let open Option.Syntax in
  let* group = Keeper_external_attention.reserved_group item in
  let* message = item.external_message in
  match item.conversation.surface with
  | Surface_ref.Slack { team_id = Some team_id; channel_id; thread_ts; _ } ->
    let ts = message.message_id in
    if not (String.equal group (bot_thread_key ~team_id ~channel_id ~thread_ts ~ts))
       || route item <> Ok Triggered_route
    then None
    else
      let* admission, registration = Result.to_option (fields item.metadata) in
      if Option.is_some registration
         && List.assoc_opt "is_app_mention" admission = Some (`Bool true)
         && List.assoc_opt "app_team_id" admission = Some (`String team_id)
      then Some (Keeper_fork_dialogue.slack_operation ~team:team_id ~channel:channel_id ~message:ts)
      else None
  | Surface_ref.Slack { team_id = None; _ }
  | Dashboard _ | Discord _ | Webhook _ | Agent | Broadcast | Gate _ -> None
;;

let bot_key = "slack.bot_id"

let bot_id_metadata = function
  | None -> []
  | Some id -> [bot_key, Authz_types.Slack_bot_id.to_string id]
;;

let bot_id (item : Keeper_external_attention.item) =
  match List.filter (fun (key, _) -> String.equal key bot_key) item.metadata with
  | [] -> Ok None
  | [_, raw] ->
    Authz_types.Slack_bot_id.of_string raw
    |> Result.map Option.some
    |> Result.map_error Authz_id.error_to_string
  | _ :: _ :: _ -> Error "duplicate Slack bot ID"
;;

let writer (item : Keeper_external_attention.item) =
  match item.conversation.surface, item.external_message with
  | Surface_ref.Slack _, Some _ ->
    (match fields item.metadata, bot_id item with
     | Ok (fields, _), Ok bot ->
       let team_id =
         match List.assoc_opt "sender_team_id" fields with
         | Some (`String team_id) -> Some team_id
         | Some _ | None -> None
       in
       Outside_text_writer.slack_writer ~team_id ~user_id:item.actor.actor_id
         ~bot_id:(Option.map Authz_types.Slack_bot_id.to_string bot)
     | Error _, _ | Ok _, Error _ -> Outside_text_laws.Unknown_writer)
  | Surface_ref.Slack _, None
  | ( Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
    | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ), (Some _ | None) ->
    Outside_text_laws.Unknown_writer
;;

let secondary_content_key = "slack.has_secondary_content"

let secondary_content metadata =
  match List.filter (fun (key, _) -> String.equal key secondary_content_key) metadata with
  | [ _, "false" ] -> Some false
  | [ _, "true" ] -> Some true
  | [] | _ :: _ -> None
;;

let secondary_writers = function
  | Some false -> []
  | Some true | None -> [ Outside_text_laws.Unknown_writer ]
;;

let content_writers ~sender ~secondary =
  if sender = Outside_text_laws.Unknown_writer then [ sender ]
  else sender :: secondary_writers secondary
;;

let writers item =
  content_writers ~sender:(writer item) ~secondary:(secondary_content item.metadata)
;;

let owner_mention_channel (item : Keeper_external_attention.item) =
  match item.conversation.surface with
  | Surface_ref.Slack { channel_id; _ } ->
    (match route item with
     | Ok Owner_mention_route -> Some channel_id
     | Ok (Triggered_route | Ambient_route) | Error _ -> None)
  | Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
  | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ->
    None
;;
