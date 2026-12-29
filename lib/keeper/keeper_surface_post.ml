type rich_block = Yojson.Safe.t

type post_target =
  | To_native of Keeper_native_origin_reply.t
  | To_dashboard
  | To_discord of { channel_id : string }
  | To_slack of
      { channel_id : string
      ; thread_ts : string option
      ; blocks : rich_block list option
      }

let discord_label = "discord"
let slack_label = "slack"

(* A channel reference from the model is either a bound channel id itself or
   the channel's name, optionally "#" prefixed. Names resolve against the
   (id, name) projection the caller supplies — the connector_names store,
   which a gateway fills automatically when a channel's first inbound event
   arrives, with names stored trimmed. Resolution is deliberately confined
   to bound channels: a name that matches some other channel's id in the
   store does not post there. A reference that matches more than one bound
   channel's name stays unresolved — an ambiguous "#general" must not pick
   a channel silently. [None] returns nothing; the caller passes the
   reference through unchanged so [resolve_target] answers with its
   binding error, as it always did for an unknown id. *)
let resolve_bound_channel_reference ~names ~bound requested =
  let requested = String.trim requested in
  if List.exists (String.equal requested) bound then Some requested
  else
    let bare =
      if String.length requested > 1 && requested.[0] = '#'
      then String.sub requested 1 (String.length requested - 1)
      else requested
    in
    let bare = String.trim bare in
    (match
       List.filter_map
         (fun (id, name) ->
            if String.equal name bare && List.exists (String.equal id) bound
            then Some id
            else None)
         names
     with
    | [ id ] -> Some id
    | _ -> None)
;;

let max_user_mentions = 100

(* Count the whole Block Kit tree against the shared message limit. *)
let max_rich_blocks = Tool_shard_types.max_rich_blocks

let valid_slack_user_id = Slack_wire_text.valid_user_id
let valid_slack_subteam_id = Slack_wire_text.valid_subteam_id
let valid_slack_channel_id value = Slack_wire_text.valid_channel_id (String.trim value)

let valid_discord_user_id = Discord_wire.Snowflake.is_valid

let validated_mentions ~surface values =
  let values = List.sort_uniq String.compare values in
  if List.length values > max_user_mentions then
    Error
      (Printf.sprintf
         "mention_user_ids supports at most %d users"
         max_user_mentions)
  else if values = [] then Ok []
  else (
    match Keeper_continuation_channel.kind_of_channel_word surface with
    | Keeper_continuation_channel.Kind_slack ->
      (match
         List.find_opt
           (fun value ->
              not (valid_slack_user_id value || valid_slack_subteam_id value))
           values
       with
       | None -> Ok values
       | Some value ->
         Error
           (Printf.sprintf
              "Slack mention_user_ids must be stable U.../W... user ids of the channel's participants or members, or S... user-group ids; invalid id %S"
              value))
    | Keeper_continuation_channel.Kind_discord ->
      (match List.find_opt (fun value -> not (valid_discord_user_id value)) values with
       | None -> Ok values
       | Some value ->
         Error
           (Printf.sprintf
              "Discord mention_user_ids must be decimal user snowflakes from the participant roster; invalid id %S"
              value))
    | Keeper_continuation_channel.Kind_dashboard
    | Kind_telegram
    | Kind_imessage
    | Kind_keeper
    | Kind_gate_label _
    | Kind_blank ->
      Error
        "mention_user_ids is supported only for Slack and Discord posts")
;;

let user_mentions_of_args ~surface args =
  let values =
    match args with
    | `Assoc fields ->
      (match List.filter (fun (name, _) -> name = "mention_user_ids") fields with
       | [] -> Ok []
       | [ (_, `List values) ] ->
         let rec strings acc = function
           | [] -> Ok (List.rev acc)
           | `String value :: rest when String.trim value <> "" ->
             strings (String.trim value :: acc) rest
           | `String _ :: _ -> Error "mention_user_ids cannot contain blank ids"
           | _ :: _ -> Error "mention_user_ids must contain only strings"
         in
         strings [] values
       | [ _ ] -> Error "mention_user_ids must be an array of strings"
       | _ -> Error "mention_user_ids must not be repeated")
    | _ -> Error "keeper_surface_post arguments must be an object"
  in
  Result.bind values (validated_mentions ~surface)
;;

let slack_mention_targets ?content ~mention_user_ids blocks =
  let open Result.Syntax in
  let* recipients = Slack_block_text.notification_targets blocks in
  let mention_user_ids = match content with
    | None -> mention_user_ids
    | Some prose -> List.rev_append (Keeper_chat_slack_text.called_ids prose) mention_user_ids in
  validated_mentions ~surface:"slack" (List.rev_append recipients mention_user_ids)
;;

let thread_ts_of_args ~surface args =
  match args with
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> name = "thread_ts") fields with
     | [] -> Ok None
     | [ (_, `String value) ] ->
       let value = String.trim value in
       if value = "" then
         Error "thread_ts must be a non-empty Slack thread timestamp"
       else if
         Keeper_continuation_channel.kind_of_channel_word surface
         = Keeper_continuation_channel.Kind_slack
       then Ok (Some value)
       else Error "thread_ts is supported only for Slack posts"
     | [ _ ] -> Error "thread_ts must be a string"
     | _ -> Error "thread_ts must not be repeated")
  | _ -> Error "keeper_surface_post arguments must be an object"

let reply_to_message_id_of_args ~surface args =
  match args with
  | `Assoc fields ->
    (match List.filter (fun (name, _) -> name = "reply_to_message_id") fields with
     | [] -> Ok None
     | [ (_, `String value) ] ->
       if
         Keeper_continuation_channel.kind_of_channel_word surface
         <> Keeper_continuation_channel.Kind_discord
       then Error "reply_to_message_id is supported only for Discord posts"
       else (
         match Discord_rest_client.snowflake_of_string value with
         | Ok id -> Ok (Some (Discord_rest_client.snowflake_to_string id))
         | Error _ -> Error "reply_to_message_id must be a Discord message id")
     | [ _ ] -> Error "reply_to_message_id must be a string"
     | _ -> Error "reply_to_message_id must not be repeated")
  | _ -> Error "keeper_surface_post arguments must be an object"

(* The files a Discord or Slack post attaches, in the order given. Each is
   named by a canonical attachment id; a repeat would upload the same file
   twice. *)
let attachment_ids_of_json ~max_files ~surface_label = function
  | `List [] ->
    Error "attachment_ids must not be empty; omit it to post text only"
  | `List items when List.length items > max_files ->
    Error
      (Printf.sprintf "attachment_ids names %d files; a %s post carries at most %d"
         (List.length items) surface_label max_files)
  | `List (first_item :: rest_items) ->
    let decode_id seen index = function
      | `String id ->
        (match Attachment_store.parse_id id with
         | Error detail -> Error (Printf.sprintf "attachment_ids[%d] %s" index detail)
         | Ok sha256 when List.exists (Agent_core_sha256.equal sha256) seen ->
           Error (Printf.sprintf "attachment_ids[%d] repeats %s" index id)
         | Ok sha256 -> Ok sha256)
      | _ -> Error (Printf.sprintf "attachment_ids[%d] must be a string" index)
    in
    let rec decode seen acc index = function
      | [] -> Ok (List.rev acc)
      | item :: rest ->
        Result.bind (decode_id seen index item) (fun sha256 ->
          decode (sha256 :: seen) (sha256 :: acc) (index + 1) rest)
    in
    Result.bind (decode_id [] 0 first_item) (fun first ->
      Result.map (fun rest -> (first, rest)) (decode [ first ] [] 1 rest_items))
  | _ -> Error "attachment_ids must be an array of attachment ids"

let attachment_ids_field files =
  "attachment_ids", Json_encode.string_list (List.map Attachment_store.id_of_sha256 files)

type discord_files =
  | Text_only
  | Files of Agent_core_sha256.t * Agent_core_sha256.t list
  | Voice_message of Agent_core_sha256.t

let discord_file_keys = [ "attachment_ids"; "as_voice_message" ]

let discord_files_of_fields fields =
  let open Result.Syntax in
  let only name =
    match List.filter (fun (field, _) -> String.equal field name) fields with
    | [] -> Ok None
    | [ (_, value) ] -> Ok (Some value)
    | _ :: _ :: _ -> Error (name ^ " must not be repeated")
  in
  let* ids = only "attachment_ids" in
  let* voice =
    match only "as_voice_message" with
    | Error _ as error -> error
    | Ok (None | Some (`Bool false)) -> Ok false
    | Ok (Some (`Bool true)) -> Ok true
    | Ok (Some _) -> Error "as_voice_message must be a boolean"
  in
  let decode_discord_ids =
    attachment_ids_of_json
      ~max_files:Discord_rest_client.max_files_per_message
      ~surface_label:"Discord"
  in
  match ids, voice with
  | None, false -> Ok Text_only
  | None, true -> Error "as_voice_message needs attachment_ids naming one audio file"
  | Some value, false ->
    let* first, rest = decode_discord_ids value in
    Ok (Files (first, rest))
  | Some value, true ->
    let* ids = decode_discord_ids value in
    (match ids with
     | sha256, [] -> Ok (Voice_message sha256)
     | _, _ :: _ -> Error "a voice message carries exactly one attachment")

let discord_files_of_args ~surface args =
  match args with
  | `Assoc fields ->
    (match
       List.filter (fun (name, _) -> List.mem name discord_file_keys) fields
     with
     | [] -> Ok Text_only
     | _ :: _
       when Keeper_continuation_channel.kind_of_channel_word surface
            <> Keeper_continuation_channel.Kind_discord ->
       Error "attachment_ids and as_voice_message are supported only for Discord posts"
     | _ :: _ -> discord_files_of_fields fields)
  | _ -> Error "keeper_surface_post arguments must be an object"

let discord_files_to_fields = function
  | Text_only -> []
  | Files (first, rest) -> [ attachment_ids_field (first :: rest) ]
  | Voice_message sha256 ->
    [ attachment_ids_field [ sha256 ]; "as_voice_message", `Bool true ]

type slack_files =
  | Slack_text_only
  | Slack_files of Agent_core_sha256.t * Agent_core_sha256.t list

let slack_files_of_fields fields =
  let open Result.Syntax in
  let has_voice =
    List.exists (fun (field, _) -> String.equal field "as_voice_message") fields
  in
  if has_voice then Error "as_voice_message is supported only for Discord posts"
  else
    let* ids =
      match List.filter (fun (field, _) -> String.equal field "attachment_ids") fields with
      | [] -> Ok None
      | [ (_, value) ] -> Ok (Some value)
      | _ :: _ :: _ -> Error "attachment_ids must not be repeated"
    in
    match ids with
    | None -> Ok Slack_text_only
    | Some value ->
      let* first, rest =
        attachment_ids_of_json
          ~max_files:Slack_rest_client.max_files_per_upload
          ~surface_label:"Slack"
          value
      in
      Ok (Slack_files (first, rest))

let slack_files_of_args ~surface args =
  match args with
  | `Assoc fields ->
    (match
       List.filter (fun (name, _) -> List.mem name discord_file_keys) fields
     with
     | [] -> Ok Slack_text_only
     | _ :: _
       when Keeper_continuation_channel.kind_of_channel_word surface
            <> Keeper_continuation_channel.Kind_slack ->
       Error "attachment_ids is supported only for Discord and Slack posts"
     | _ :: _ -> slack_files_of_fields fields)
  | _ -> Error "keeper_surface_post arguments must be an object"

let validate_slack_blocks ~question blocks =
  let open Result.Syntax in
  let* () =
    let reserved action =
      String.equal action Slack_feedback.action_id
      || Option.is_some (Slack_tool_approval.button_kind_of_action_id action)
    in
    match List.find_mapi (fun index block ->
      match Slack_block_structure.find_action_id reserved block with
      | Some id -> Some (Printf.sprintf "blocks[%d] carries reserved Keeper action_id %S" index id)
      | None when question -> None
      | None -> Option.map (Printf.sprintf
          "blocks[%d] carries reserved question action_id %S. Ask with masc_ask" index)
          (Slack_ask_choice.first_action_id block)) blocks with
    | None -> Ok ()
    | Some reason -> Error reason
  in
  let* count = Slack_block_structure.message_block_count blocks in
  if count > max_rich_blocks then
    Error (Printf.sprintf "blocks carries %d blocks including nested children, Slack takes at most %d"
             count max_rich_blocks)
  else
    Ok ()

let slack_files_to_fields = function
  | Slack_text_only -> []
  | Slack_files (first, rest) -> [ attachment_ids_field (first :: rest) ]

let blocks_of_template ~id values =
  let { Slack_template_catalog.templates; refused = _ } = Slack_template_catalog.shipped () in
  match List.find_opt (fun template -> String.equal (Slack_template.id template) id) templates with
  | None ->
    Error
      (Printf.sprintf "there is no template %S; the templates are %s" id
         (String.concat ", " (List.map Slack_template.id templates)))
  | Some template ->
    Slack_template.fill template values
    |> Result.map_error (fun error ->
      Printf.sprintf "template %s: %s" id (Slack_template.fill_error_to_string error))

let blocks_of_args ~surface args =
  let open Result.Syntax in
  match args with
  | `Assoc fields ->
    let once name =
      match List.filter (fun (field, _) -> String.equal field name) fields with
      | [] -> Ok None
      | [ (_, value) ] -> Ok (Some value)
      | _ :: _ :: _ -> Error (name ^ " must not be repeated")
    in
    let* blocks = once "blocks" in
    let* template = once "template" in
    let* values = once "values" in
    (match blocks, template, values with
     | None, None, None -> Ok None
     | (Some _, _, _ | _, Some _, _ | _, _, Some _)
       when Keeper_continuation_channel.kind_of_channel_word surface
            <> Keeper_continuation_channel.Kind_slack ->
       Error "blocks, template and values are supported only for Slack posts"
     | Some (`List []), None, None ->
       Error "blocks must not be empty; omit it to render content instead"
     | Some (`List items), None, None -> Ok (Some items)
     | Some _, None, None -> Error "blocks must be an array of Block Kit block objects"
     | Some _, _, _ ->
       Error "blocks cannot be given together with template or values"
     | None, Some (`String id), Some (`Assoc values) ->
       Result.map Option.some (blocks_of_template ~id values)
     | None, _, _ ->
       Error "a template needs its id in template and an object of its slots' values in values")
  | _ -> Error "keeper_surface_post arguments must be an object"

let message_matches_target target (message : Keeper_chat_store.chat_message) =
  match target, message.surface with
  | To_discord { channel_id = target_channel },
    Some (Surface_ref.Discord { channel_id; _ }) ->
    String.equal target_channel channel_id
  | To_slack
      { channel_id = target_channel; thread_ts = _; blocks = _ },
    Some (Surface_ref.Slack { channel_id; thread_ts = _; _ }) ->
    String.equal target_channel channel_id
  | To_native _, _ | To_dashboard, _ -> false
  | To_discord _,
    ( None
    | Some
        ( Surface_ref.Dashboard _ | Surface_ref.Slack _ | Surface_ref.Webhook _
        | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ) ) ->
    false
  | To_slack _,
    ( None
    | Some
        ( Surface_ref.Dashboard _ | Surface_ref.Discord _ | Surface_ref.Webhook _
        | Surface_ref.Agent | Surface_ref.Broadcast | Surface_ref.Gate _ ) ) ->
    false

module Roster_set = Set.Make (String)

let roster ~target messages =
  List.fold_left
    (fun acc (message : Keeper_chat_store.chat_message) ->
       if
         Keeper_chat_store.Role.equal message.role Keeper_chat_store.Role.User
         && message_matches_target target message
       then
         match message.speaker with
         | Some { speaker_id = Some id; _ } ->
           let trimmed = String.trim id in
           if trimmed <> "" then Roster_set.add trimmed acc else acc
         | Some { speaker_id = None; _ }
         | None -> acc
       else acc)
    Roster_set.empty
    messages

let add_valid_slack_user acc id =
  let trimmed = String.trim id in
  if valid_slack_user_id trimmed then Roster_set.add trimmed acc else acc

let max_observed_channels = 256

let observed_slack_channel_users_mu = Stdlib.Mutex.create ()

let observed_slack_channel_users_tbl : (string * string, Roster_set.t) Hashtbl.t =
  Hashtbl.create 16

let observed_slack_channel_users_order : (string * string) Queue.t = Queue.create ()

let rec evict_observed_channels () =
  if Hashtbl.length observed_slack_channel_users_tbl > max_observed_channels then
    match Queue.take_opt observed_slack_channel_users_order with
    | None -> ()
    | Some old_key ->
      Hashtbl.remove observed_slack_channel_users_tbl old_key;
      evict_observed_channels ()

let record_observed_slack_channel_users ~keeper_name ~channel_id user_ids =
  let keeper_name = String.trim keeper_name in
  let channel_id = String.trim channel_id in
  if keeper_name <> "" && channel_id <> "" then
    let valid_ids = List.fold_left add_valid_slack_user Roster_set.empty user_ids in
    if not (Roster_set.is_empty valid_ids) then
      Stdlib.Mutex.protect observed_slack_channel_users_mu (fun () ->
        let key = keeper_name, channel_id in
        let existing =
          match Hashtbl.find_opt observed_slack_channel_users_tbl key with
          | Some set -> set
          | None ->
            Queue.add key observed_slack_channel_users_order;
            Roster_set.empty
        in
        Hashtbl.replace
          observed_slack_channel_users_tbl key
          (Roster_set.union existing valid_ids);
        evict_observed_channels ())

let observed_slack_channel_users ~keeper_name ~channel_id =
  let keeper_name = String.trim keeper_name in
  let channel_id = String.trim channel_id in
  if keeper_name = "" || channel_id = "" then []
  else
    Stdlib.Mutex.protect observed_slack_channel_users_mu (fun () ->
      match Hashtbl.find_opt observed_slack_channel_users_tbl (keeper_name, channel_id) with
      | Some set -> Roster_set.elements set
      | None -> [])

let slack_mentionable ?(additional_user_ids = []) ~channel_id ~thread_ts ~asker messages =
  let base =
    roster ~target:(To_slack { channel_id; thread_ts; blocks = None }) messages
  in
  List.fold_left add_valid_slack_user base additional_user_ids
  |> Roster_set.add asker
  |> Roster_set.elements

type 'error mention_refusal =
  | Outside_roster of string
  | Member_lookup_failed of 'error

let validate_user_mentions_against_roster
    ?(additional_user_ids = []) ?slack_channel_members ~target ~messages mention_user_ids =
  if mention_user_ids = [] then Ok ()
  else
    let base = roster ~target messages in
    let is_allowed =
      match target with
      | To_slack _ ->
        let expanded = List.fold_left add_valid_slack_user base additional_user_ids in
        fun id -> valid_slack_subteam_id id || Roster_set.mem id expanded
      | To_native _ | To_dashboard | To_discord _ ->
        fun id -> Roster_set.mem id base
    in
    let reject ?(reason = "") ids =
      Error
        (Outside_roster
           (Printf.sprintf
              "mention_user_ids are not in the current participant roster for the resolved target: %s%s"
              (String.concat ", " ids) reason))
    in
    match List.filter (fun id -> not (is_allowed id)) mention_user_ids with
    | [] -> Ok ()
    | _ :: _ as missing ->
      (* A member of the Slack channel who has not spoken where the Keeper
         saw it is still someone the post reaches, so the channel's members
         are asked about only the ids the roster lacks. *)
      (match target, slack_channel_members with
       | To_slack _, Some members_among ->
         (match members_among missing with
          | Ok members ->
            (match List.filter (fun id -> not (List.mem id members)) missing with
             | [] -> Ok ()
             | _ :: _ as outside -> reject
                 ~reason:
                   " (nor members of the channel). <@ID> in content counts as one: write their \
                    name there instead"
                 outside)
          | Error reason -> Error (Member_lookup_failed reason))
       | To_slack _, None
       | (To_native _ | To_dashboard | To_discord _), (Some _ | None) -> reject missing)

type delivery_target =
  | Delivered_to_native of Keeper_native_origin_reply.t
  | Delivered_to_dashboard
  | Delivered_to_discord of { channel_id : string }
  | Delivered_to_slack of { channel_id : string; thread_ts : string option }

let delivery_target_of_post_target = function
  | To_native route -> Delivered_to_native route
  | To_dashboard -> Delivered_to_dashboard
  | To_discord { channel_id } -> Delivered_to_discord { channel_id }
  | To_slack { channel_id; thread_ts; blocks = _ } ->
    Delivered_to_slack { channel_id; thread_ts }

let delivery_target_to_yojson = function
  | Delivered_to_native route -> `Assoc [
      "kind", `String (Keeper_native_origin_reply.connector route);
      "channel_id", `String (Keeper_native_origin_reply.destination_id route);
      "native_route", Keeper_native_origin_reply.to_yojson route]
  | Delivered_to_dashboard ->
    `Assoc
      [
        "kind"
        , `String
            (Keeper_continuation_channel.channel_word_of_kind
               Keeper_continuation_channel.Kind_dashboard);
      ]
  | Delivered_to_discord { channel_id } ->
    `Assoc
      [ "kind"
        , `String
            (Keeper_continuation_channel.channel_word_of_kind
               Keeper_continuation_channel.Kind_discord)
      ; "channel_id", `String channel_id
      ]
  | Delivered_to_slack { channel_id; thread_ts } ->
    `Assoc
      ( [ "kind"
        , `String
            (Keeper_continuation_channel.channel_word_of_kind
               Keeper_continuation_channel.Kind_slack)
        ; "channel_id", `String channel_id
        ]
       @ match thread_ts with
         | None -> []
         | Some thread_ts -> [ "thread_ts", `String thread_ts ])

let delivery_target_of_yojson json =
  let field key fields =
    match List.assoc_opt key fields with
    | Some (`String value) when String.trim value <> "" -> Ok value
    | Some _ ->
      Error
        (Printf.sprintf "delivery target %s must be a non-empty string" key)
    | None -> Error (Printf.sprintf "delivery target is missing %s" key)
  in
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "kind" fields with
     | Some (`String kind) -> (
         match Keeper_continuation_channel.kind_of_channel_word kind with
         | Keeper_continuation_channel.Kind_dashboard ->
           Ok Delivered_to_dashboard
         | Keeper_continuation_channel.Kind_discord ->
           Result.map
             (fun channel_id -> Delivered_to_discord { channel_id })
             (field "channel_id" fields)
         | Keeper_continuation_channel.Kind_slack ->
           Result.bind (field "channel_id" fields) (fun channel_id ->
               match List.assoc_opt "thread_ts" fields with
               | None -> Ok (Delivered_to_slack { channel_id; thread_ts = None })
               | Some (`String thread_ts) when String.trim thread_ts <> "" ->
                 Ok (Delivered_to_slack { channel_id; thread_ts = Some thread_ts })
               | Some _ ->
                 Error "delivery target thread_ts must be a non-empty string")
         | Keeper_continuation_channel.Kind_telegram
         | Keeper_continuation_channel.Kind_imessage ->
           (let kind = Keeper_continuation_channel.channel_word_of_kind
                (Keeper_continuation_channel.kind_of_channel_word kind) in
            let open Result.Syntax in
            let* () =
              Json_decode_fields.object_members ~context:"native delivery metadata"
                ~required:["kind";"channel_id";"native_route"] fields in
            let* route = Keeper_native_origin_reply.of_yojson (List.assoc "native_route" fields) in
            let* channel_id = field "channel_id" fields in
            if
              Keeper_continuation_channel.kind_of_channel_word kind
              = Keeper_continuation_channel.kind_of_channel_word
                  (Keeper_native_origin_reply.connector route)
              && channel_id = Keeper_native_origin_reply.destination_id route
            then Ok (Delivered_to_native route)
            else Error "native delivery metadata differs from its route")
         | Keeper_continuation_channel.Kind_keeper
         | Keeper_continuation_channel.Kind_gate_label _
         | Keeper_continuation_channel.Kind_blank ->
           Error (Printf.sprintf "unknown delivery target kind %S" kind))
     | Some _ -> Error "delivery target kind must be a string"
     | None -> Error "delivery target is missing kind")
  | _ -> Error "delivery target must be a JSON object"

let resolve_target ~surface ~channel_id ?continuation_channel
    ?requested_thread_ts ?native_reply
    ?(discord_thread_parent = fun (_ : string) -> None)
    ?discord_server_covers
    ?(bound_discord_channels = [])
    ~slack_reach () : (post_target, string) result =
  let surface = String.trim surface in
  let surface_kind = Keeper_continuation_channel.kind_of_channel_word surface in
  let ( continuation_channel_id
      , continuation_parent_channel_id
      , continuation_slack_thread_ts )
    =
    match continuation_channel with
    | Some
        (Keeper_continuation_channel.Discord
           { channel_id; parent_channel_id; thread_id; _ })
      when surface_kind = Keeper_continuation_channel.Kind_discord ->
      ( Some channel_id
      , (match thread_id, parent_channel_id with
         | Some thread_id, Some parent_channel_id
           when String.equal thread_id channel_id -> Some parent_channel_id
         | _ -> None)
      , None )
    | Some (Keeper_continuation_channel.Slack { channel_id; thread_ts; _ })
      when surface_kind = Keeper_continuation_channel.Kind_slack ->
      Some channel_id, None, thread_ts
    (* A Keeper route carries no connector coordinates, so it contributes
       none here, same as Dashboard. *)
    | Some
        ( Keeper_continuation_channel.Dashboard _
        | Keeper_continuation_channel.Discord _
        | Keeper_continuation_channel.Slack _
        | Keeper_continuation_channel.Telegram _
        | Keeper_continuation_channel.Imessage _
        | Keeper_continuation_channel.Gate _
        | Keeper_continuation_channel.Keeper _
        | Keeper_continuation_channel.Unrouted _ )
    | None ->
      None, None, None
  in
  (* An explicit [thread_ts] from the tool call names the destination thread
     directly and wins. Otherwise the continuation's [thread_ts] only travels
     with a post that lands on the continuation's own channel; an explicit
     different channel gets a root post (a foreign thread_ts would be rejected
     by Slack). *)
  let slack_thread_ts_for ~channel_id =
    match requested_thread_ts with
    | Some _ -> requested_thread_ts
    | None ->
      (match continuation_channel_id with
       | Some continuation_id when String.equal channel_id continuation_id ->
         continuation_slack_thread_ts
       | Some _ | None -> None)
  in
  let channel_id =
    match channel_id with
    | Some _ as explicit -> explicit
    | None -> continuation_channel_id
  in
  if surface_kind = Keeper_continuation_channel.Kind_dashboard then Ok To_dashboard
  else if surface_kind = Keeper_continuation_channel.Kind_discord then
    let bound = List.map String.trim bound_discord_channels in
    (* A server binding covers the channels Discord has named a guild for. *)
    let in_bound_server id =
      match discord_server_covers with
      | Some covers -> covers id
      | None -> false
    in
    let is_bound_channel requested =
      List.exists (String.equal requested) bound
      || in_bound_server requested
      (* A binding covers the threads under its channel, including one that is
         also bound to another Keeper; the Gate still approves the post. *)
      || Option.fold ~none:false
           ~some:(fun parent ->
             List.exists (String.equal parent) bound || in_bound_server parent)
           (discord_thread_parent requested)
      ||
      match continuation_channel_id, continuation_parent_channel_id with
      | Some continuation_id, Some parent_id
        when String.equal requested continuation_id ->
        List.exists (String.equal parent_id) bound || in_bound_server parent_id
      | _ -> false
    in
    match (channel_id, bound, discord_server_covers) with
    | _, [], None ->
        Error
          "this keeper has no Discord channel binding; bind a channel first \
           (posting to an unbound surface is an error, not a no-op)"
    | None, [ only ], None -> Ok (To_discord { channel_id = only })
    | None, _ :: _ :: _, None ->
        Error
          (Printf.sprintf
             "multiple Discord channels are bound (%s); pass channel_id to \
              pick one"
             (String.concat ", " bound))
    | None, _, Some _ ->
        Error
          (Printf.sprintf
             "this keeper is bound to a Discord server%s; pass channel_id to \
              pick the channel"
             (match bound with
              | [] -> ""
              | _ :: _ ->
                Printf.sprintf " and to the channels %s" (String.concat ", " bound)))
    | Some requested, bound, _ ->
        let requested = String.trim requested in
        if is_bound_channel requested then
          Ok (To_discord { channel_id = requested })
        else
          Error
            (Printf.sprintf
               "channel_id %s is not bound to this keeper (bound: %s%s)"
               requested
               (match bound with [] -> "no channel" | _ :: _ -> String.concat ", " bound)
               (match discord_server_covers with
                | Some _ ->
                  "; nor in a bound server, which covers a channel once \
                   Discord has named its guild"
                | None -> ""))
  else if surface_kind = Keeper_continuation_channel.Kind_slack then
    let to_slack channel_id =
      Ok
        (To_slack
           { channel_id
           ; thread_ts = slack_thread_ts_for ~channel_id
           ; blocks = None
           })
    in
    match (slack_reach : Channel_gate_slack_state.reach) with
    | Channel_gate_slack_state.Unreachable reason ->
      Error (Slack_app.unreachable_to_string reason)
    | Channel_gate_slack_state.Through_own_app _ ->
      (match channel_id with
       | None ->
         Error
           "this keeper uses its own Slack app; pass channel_id (a Slack \
            channel or DM id such as C… or D…) to choose the destination"
       | Some requested ->
         let requested = String.trim requested in
         if valid_slack_channel_id requested then to_slack requested
         else
           Error
             (Printf.sprintf
                "channel_id %S is not a Slack channel or DM id; a keeper with \
                 its own Slack app must pass an id (C…, G…, or D…) from this \
                 turn's context or keeper_surface_read rather than a channel name"
                requested))
  else if
    (match surface_kind with
     | Keeper_continuation_channel.Kind_telegram
     | Keeper_continuation_channel.Kind_imessage ->
       true
     | Kind_dashboard
     | Kind_discord
     | Kind_slack
     | Kind_keeper
     | Kind_gate_label _
     | Kind_blank ->
       false)
  then
    (match native_reply with
     | Some route when surface_kind = Keeper_continuation_channel.kind_of_channel_word (Keeper_native_origin_reply.connector route)
         && Option.fold ~none:true ~some:(String.equal (Keeper_native_origin_reply.channel_id route)) channel_id ->
       Ok (To_native route)
     | Some _ | None -> Error "native post requires the exact originating continuation and current binding")
  else Error (Printf.sprintf "unsupported post surface %S" surface)

let set_blocks target blocks_opt =
  match target with
  | To_slack s -> To_slack { s with blocks = blocks_opt }
  | (To_native _ | To_dashboard | To_discord _) as other -> other

let ok_json ~surface ?message_id () =
  let fields =
    [ ("status", `String "posted"); ("surface", `String surface) ]
    @ match message_id with
      | Some id -> [ ("message_id", `String id) ]
      | None -> []
  in
  Yojson.Safe.to_string (`Assoc fields)

type posted = { service : string; has_receipt : bool }

let recorded_post row =
  (* The model-facing reply can be cut or replaced by a blob marker. Never
     parse a preview or rely on a host's success tag alone. *)
  let text key = Safe_ops.json_string_opt key row in
  match text "record_kind", text "tool", text "disposition", text "output" with
  | Some "tool_call", Some "keeper_surface_post", Some "completed", Some output
    when Option.is_none (Safe_ops.json_member_opt "truncated_to" row)
         && Tool_result.recorded_call_outcome row = Tool_result.Recorded_succeeded ->
      (match Yojson.Safe.from_string output with
       | `Assoc fields ->
           let service = List.assoc_opt "surface" fields in
           let receipt = List.assoc_opt "message_id" fields in
           (match service, receipt with
            | Some (`String service), (None | Some (`String _))
              when (String.equal service discord_label || String.equal service slack_label)
                   && List.assoc_opt "status" fields = Some (`String "posted")
                   && List.length fields = (if Option.is_some receipt then 3 else 2) ->
                (match receipt with
                 | None -> Some { service; has_receipt = false }
                 | Some (`String id) when String.trim id <> "" ->
                     Some { service; has_receipt = true }
                 | Some _ -> None)
            | _ -> None)
       | _ -> None
       | exception Yojson.Json_error _ -> None)
  | _ -> None

let error_json message =
  Yojson.Safe.to_string (`Assoc [ ("error", `String message) ])

module For_testing = struct
  let clear_observed_slack_channel_users () =
    Stdlib.Mutex.protect observed_slack_channel_users_mu (fun () ->
      Hashtbl.clear observed_slack_channel_users_tbl;
      Queue.clear observed_slack_channel_users_order)
end
