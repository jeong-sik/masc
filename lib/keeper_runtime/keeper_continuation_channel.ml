type t =
  | Dashboard of { thread_id : string }
  | Discord of {
      guild_id : string option;
      channel_id : string;
      parent_channel_id : string option;
      thread_id : string option;
      reply_to_message_id : string option;
      user_id : string;
    }
  | Slack of {
      team_id : string option;
      channel_id : string;
      thread_ts : string option;
      user_id : string;
      sender_team_id : string option;
      direct_messages_team_id : string option;
      registration : string option;
    }
  | Telegram of {
      bot_user_id : int64;
      chat_id : int64;
      direct_messages_topic_id : int64 option;
      message_thread_id : int option;
      reply_to_message_id : int option;
      user_id : int64;
    }
  | Imessage of {
      chat_identifier : string;
      chat_guid : string option;
      user_id : string;
    }
  | Gate of {
      channel : string;
      workspace_id : string option;
      conversation_id : string option;
      user_id : string;
    }
  | Keeper of { keeper_name : string }
  | Unrouted of { reason : string }

open Result.Syntax

let validate_nonblank field value =
  if String.equal (String.trim value) ""
  then Error (Printf.sprintf "continuation_channel: field %s must not be blank" field)
  else Ok value
;;

let validate_optional_nonblank field = function
  | None -> Ok None
  | Some value ->
    let* value = validate_nonblank field value in
    Ok (Some value)
;;

let dashboard ~thread_id =
  let* thread_id = validate_nonblank "thread_id" thread_id in
  Ok (Dashboard { thread_id })
;;

let keeper ~keeper_name =
  let* keeper_name = validate_nonblank "keeper_name" keeper_name in
  Ok (Keeper { keeper_name })
;;

let discord ~guild_id ~channel_id ~parent_channel_id ~thread_id
      ?reply_to_message_id ~user_id () =
  let* guild_id = validate_optional_nonblank "guild_id" guild_id in
  let* channel_id = validate_nonblank "channel_id" channel_id in
  let* parent_channel_id =
    validate_optional_nonblank "parent_channel_id" parent_channel_id
  in
  let* thread_id = validate_optional_nonblank "thread_id" thread_id in
  let* reply_to_message_id =
    validate_optional_nonblank "reply_to_message_id" reply_to_message_id
  in
  let* user_id = validate_nonblank "user_id" user_id in
  Ok
    (Discord
       { guild_id
       ; channel_id
       ; parent_channel_id
       ; thread_id
       ; reply_to_message_id
       ; user_id
       })
;;

let discord_thread_parent t ~parent_channel_id =
  match t with
  | Discord { guild_id; channel_id; reply_to_message_id; user_id; _ } ->
    Discord
      { guild_id
      ; channel_id
      ; parent_channel_id = Some parent_channel_id
      ; thread_id = Some channel_id
      ; reply_to_message_id
      ; user_id
      }
  | Dashboard _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _ -> t
;;

let make_slack ~direct_messages_team_id ~team_id ~channel_id ~thread_ts ~user_id
    ~sender_team_id =
  let* team_id = validate_optional_nonblank "team_id" team_id in
  let* channel_id = validate_nonblank "channel_id" channel_id in
  let* thread_ts = validate_optional_nonblank "thread_ts" thread_ts in
  let* user_id = validate_nonblank "user_id" user_id in
  let* sender_team_id = validate_optional_nonblank "sender_team_id" sender_team_id in
  let* direct_messages_team_id =
    validate_optional_nonblank "direct_messages_team_id" direct_messages_team_id
  in
  Ok
    (Slack
       { team_id; channel_id; thread_ts; user_id; sender_team_id; direct_messages_team_id
       ; registration = None })
;;

let with_slack_registration channel registration =
  match channel with
  | Slack route ->
    (* The admission reference is a canonical lowercase SHA-256 value.
       This layer checks their representation only. *)
    if not (String_util.is_lowercase_sha256_hex registration)
    then Error "continuation_channel: invalid Slack registration"
    else
      (match route.registration with
       | None -> Ok (Slack { route with registration = Some registration })
       | Some previous when String.equal registration previous -> Ok channel
       | Some _ -> Error "continuation_channel: Slack registration changed")
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ ->
    Error "continuation_channel: a Slack registration requires a Slack route"
;;

let slack ~sender_team_id ~team_id ~channel_id ~thread_ts ~user_id =
  make_slack ~direct_messages_team_id:None ~team_id ~channel_id ~thread_ts ~user_id
    ~sender_team_id
;;

let slack_direct_message ~sender_team_id ~direct_messages_team_id ~team_id ~channel_id
    ~thread_ts ~user_id =
  make_slack ~direct_messages_team_id:(Some direct_messages_team_id) ~team_id
    ~channel_id ~thread_ts ~user_id ~sender_team_id
;;

(* [chat_guid] is optional because it is only needed to reply into the source
   conversation; in the default self-chat reply mode the target is the
   note-to-self chat, which the connector resolves for itself. [chat_identifier]
   is required either way — it is the binding key, so without it the reply has
   no keeper to belong to. *)
let imessage ~chat_identifier ~chat_guid ~user_id =
  let* chat_identifier = validate_nonblank "chat_identifier" chat_identifier in
  let* chat_guid = validate_optional_nonblank "chat_guid" chat_guid in
  let* user_id = validate_nonblank "user_id" user_id in
  Ok (Imessage { chat_identifier; chat_guid; user_id })
;;

let gate ~channel ~workspace_id ~conversation_id ~user_id =
  let* channel = validate_nonblank "channel" channel in
  let* workspace_id = validate_optional_nonblank "workspace_id" workspace_id in
  let* conversation_id =
    validate_optional_nonblank "conversation_id" conversation_id
  in
  let* user_id = validate_nonblank "user_id" user_id in
  Ok (Gate { channel; workspace_id; conversation_id; user_id })
;;

let telegram ~bot_user_id ~chat_id ~message_thread_id ~direct_messages_topic_id ~reply_to_message_id ~user_id =
  if bot_user_id<=0L || user_id<=0L || chat_id=0L then Error "telegram continuation: invalid identity"
  else if Option.fold ~none:false ~some:(fun n->n<=0L) direct_messages_topic_id then Error "telegram continuation: invalid direct topic"
  else if Option.fold ~none:false ~some:(fun n -> n<=0) message_thread_id
       || Option.fold ~none:false ~some:(fun n -> n<=0) reply_to_message_id
  then Error "telegram continuation: invalid topic/reply identity"
  else Ok (Telegram {bot_user_id;chat_id;message_thread_id;direct_messages_topic_id;reply_to_message_id;user_id})
;;

let unrouted reason =
  match validate_nonblank "reason" reason with
  | Ok reason -> Unrouted { reason }
  | Error message -> invalid_arg message
;;

let is_routable = function
  | Unrouted _ -> false
  | Dashboard _ | Discord _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ -> true

let has_own_turn = function
  | Slack _ | Discord _ -> true
  | Dashboard _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _ -> false

let is_lane_of ~keeper_name = function
  | Keeper { keeper_name = lane } -> String.equal lane keeper_name
  | Dashboard _ | Discord _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Unrouted _ -> false

type kind =
  | Kind_dashboard
  | Kind_discord
  | Kind_slack
  | Kind_telegram
  | Kind_imessage
  | Kind_keeper
  | Kind_gate_label of string
  | Kind_blank

let kind_of_channel_word word =
  let trimmed = String.trim word in
  match String.lowercase_ascii trimmed with
  | "" -> Kind_blank
  | "dashboard" -> Kind_dashboard
  | "discord" -> Kind_discord
  | "slack" -> Kind_slack
  | "telegram" -> Kind_telegram
  | "imessage" -> Kind_imessage
  | "keeper" -> Kind_keeper
  | _ -> Kind_gate_label trimmed

let channel_word_of_kind = function
  | Kind_dashboard -> "dashboard"
  | Kind_discord -> "discord"
  | Kind_slack -> "slack"
  | Kind_telegram -> "telegram"
  | Kind_imessage -> "imessage"
  | Kind_keeper -> "keeper"
  | Kind_gate_label label -> label
  | Kind_blank -> ""

let kind_label = function
  | Dashboard _ -> "dashboard"
  | Discord _ -> "discord"
  | Slack _ -> "slack"
  | Telegram _ -> "telegram"
  | Imessage _ -> "imessage"
  | Gate _ -> "gate"
  | Keeper _ -> "keeper"
  | Unrouted _ -> "unrouted"

let slack_sender_team_id = function
  | Slack { sender_team_id; _ } -> sender_team_id
  | Dashboard _ | Discord _ | Telegram _ | Imessage _ | Gate _ | Keeper _ | Unrouted _ -> None

let describe = function
  | Dashboard { thread_id } -> Printf.sprintf "dashboard thread=%s" thread_id
  | Discord
      { guild_id
      ; channel_id
      ; parent_channel_id
      ; thread_id
      ; reply_to_message_id
      ; user_id
      } ->
    let opt label = function
      | None -> ""
      | Some value -> Printf.sprintf " %s=%s" label value
    in
    Printf.sprintf "discord%s channel=%s%s%s%s user=%s"
      (opt "guild" guild_id)
      channel_id
      (opt "parent_channel" parent_channel_id)
      (opt "thread" thread_id)
      (opt "reply_to_message" reply_to_message_id)
      user_id
  | Slack { team_id; channel_id; thread_ts; user_id; sender_team_id; direct_messages_team_id; _ } ->
    let opt label = function
      | None -> ""
      | Some value -> Printf.sprintf " %s=%s" label value
    in
    Printf.sprintf "slack%s channel=%s%s user=%s%s%s"
      (opt "team" team_id)
      channel_id
      (opt "thread_ts" thread_ts)
      user_id
      (opt "sender_team" sender_team_id)
      (opt "direct_messages_team" direct_messages_team_id)
  | Telegram {bot_user_id;chat_id;message_thread_id;direct_messages_topic_id;reply_to_message_id;user_id} ->
    let opt name value = match value with None -> "" | Some n -> Printf.sprintf " %s=%d" name n in
    Printf.sprintf "telegram bot=%Ld chat=%Ld%s%s user=%Ld" bot_user_id chat_id
      (opt "topic" message_thread_id ^ (match direct_messages_topic_id with None -> "" | Some n -> Printf.sprintf " direct_topic=%Ld" n)) (opt "reply" reply_to_message_id) user_id
  | Imessage { chat_identifier; chat_guid; user_id } ->
    let opt label = function
      | None -> ""
      | Some value -> Printf.sprintf " %s=%s" label value
    in
    Printf.sprintf "imessage chat=%s%s user=%s"
      chat_identifier
      (opt "chat_guid" chat_guid)
      user_id
  | Gate { channel; workspace_id; conversation_id; user_id } ->
    let opt label = function
      | None -> ""
      | Some value -> Printf.sprintf " %s=%s" label value
    in
    Printf.sprintf "gate channel=%s%s%s user=%s"
      channel
      (opt "workspace" workspace_id)
      (opt "conversation" conversation_id)
      user_id
  | Keeper { keeper_name } -> Printf.sprintf "keeper name=%s" keeper_name
  | Unrouted { reason } -> Printf.sprintf "unrouted (%s)" reason

let same_string_option = Option.equal String.equal

let same_record a b =
  match a, b with
  | Dashboard { thread_id = left }, Dashboard { thread_id = right } ->
    String.equal left right
  | ( Discord
        { guild_id = left_guild
        ; channel_id = left_channel
        ; parent_channel_id = left_parent
        ; thread_id = left_thread
        ; reply_to_message_id = left_reply
        ; user_id = left_user
        }
    , Discord
        { guild_id = right_guild
        ; channel_id = right_channel
        ; parent_channel_id = right_parent
        ; thread_id = right_thread
        ; reply_to_message_id = right_reply
        ; user_id = right_user
        } ) ->
    same_string_option left_guild right_guild
    && String.equal left_channel right_channel
    && same_string_option left_parent right_parent
    && same_string_option left_thread right_thread
    && same_string_option left_reply right_reply
    && String.equal left_user right_user
  | ( Slack
        { team_id = left_team
        ; channel_id = left_channel
        ; thread_ts = left_thread
        ; user_id = left_user
        ; sender_team_id = left_sender_team
        ; direct_messages_team_id = left_dm_team
        ; registration = left_registration
        }
    , Slack
        { team_id = right_team
        ; channel_id = right_channel
        ; thread_ts = right_thread
        ; user_id = right_user
        ; sender_team_id = right_sender_team
        ; direct_messages_team_id = right_dm_team
        ; registration = right_registration
        } ) ->
    same_string_option left_team right_team
    && String.equal left_channel right_channel
    && same_string_option left_thread right_thread
    && String.equal left_user right_user
    && same_string_option left_sender_team right_sender_team
    && same_string_option left_dm_team right_dm_team
    && same_string_option left_registration right_registration
  | ( Imessage
        { chat_identifier = left_chat
        ; chat_guid = left_guid
        ; user_id = left_user
        }
    , Imessage
        { chat_identifier = right_chat
        ; chat_guid = right_guid
        ; user_id = right_user
        } ) ->
    String.equal left_chat right_chat
    && same_string_option left_guid right_guid
    && String.equal left_user right_user
  | Telegram a, Telegram b ->
    a.bot_user_id=b.bot_user_id && a.chat_id=b.chat_id
    && a.message_thread_id=b.message_thread_id && a.direct_messages_topic_id=b.direct_messages_topic_id && a.reply_to_message_id=b.reply_to_message_id && a.user_id=b.user_id
  | Gate a, Gate b ->
    String.equal a.channel b.channel
    && same_string_option a.workspace_id b.workspace_id
    && same_string_option a.conversation_id b.conversation_id
    && String.equal a.user_id b.user_id
  | Keeper { keeper_name = left }, Keeper { keeper_name = right } ->
    String.equal left right
  | Unrouted left, Unrouted right -> String.equal left.reason right.reason
  (* Distinct constructors never identify the same record. Listing the constructors
     explicitly (not [_]) keeps this exhaustive: a new variant forces a
     compile error here rather than silently defaulting to [false]. *)
  | ( (Dashboard _ | Discord _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _)
    , (Dashboard _ | Discord _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _) )
    -> false

let same_route a b = is_routable a && same_record a b

(* The delivery location is enough to hold the order of a Slack thread
   while its app is being verified. It never authorizes another message. *)
type slack_location = string option * string * string option * string option

let slack_location = function
  | Slack s -> Some (s.team_id, s.channel_id, s.thread_ts, s.direct_messages_team_id)
  | Dashboard _ | Discord _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _ ->
    None
;;

(* [conversation_id] groups Slack history at channel level. A batch has
   one reply destination, so its Slack root and DM workspace also matter.
   Discord gives each thread its own globally unique channel id. *)
let same_conversation a b =
  match a, b with
  | Dashboard { thread_id = left }, Dashboard { thread_id = right } ->
    String.equal left right
  | ( Discord { channel_id = left_channel; _ }
    , Discord { channel_id = right_channel; _ } ) ->
    String.equal left_channel right_channel
  | Slack left, Slack right ->
    slack_location a = slack_location b
    && same_string_option left.registration right.registration
  (* Group follow-ups by [chat_identifier]. A number can have different
     [chat_guid] reply routes for iMessage and SMS. [user_id] names the author. *)
  | ( Imessage { chat_identifier = left_chat; _ }
    , Imessage { chat_identifier = right_chat; _ } ) ->
    String.equal left_chat right_chat
  | Telegram a, Telegram b ->
    a.bot_user_id=b.bot_user_id && a.chat_id=b.chat_id && a.message_thread_id=b.message_thread_id && a.direct_messages_topic_id=b.direct_messages_topic_id
  | Gate a, Gate b ->
    String.equal a.channel b.channel
    && same_string_option a.workspace_id b.workspace_id
    &&
    (match a.conversation_id, b.conversation_id with
     | Some left_cid, Some right_cid -> String.equal left_cid right_cid
     | None, None ->
       (match a.workspace_id with
        | Some _ -> true
        | None -> String.equal a.user_id b.user_id)
     | Some _, None | None, Some _ -> false)
  | Keeper { keeper_name = left }, Keeper { keeper_name = right } ->
    String.equal left right
  | Unrouted _, Unrouted _ -> false
  (* Distinct-constructor pairs share no conversation. Listing the
     constructors explicitly (not [_]) keeps this exhaustive: a new
     connector forces a compile error here rather than silently
     defaulting to [false]. *)
  | ( (Dashboard _ | Discord _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _)
    , (Dashboard _ | Discord _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _) )
    -> false

let receives_delivery_notice ~failed ~incoming ~external_message_id =
  match failed, incoming with
  | Slack original, Slack reply when Option.is_some reply.direct_messages_team_id ->
    (* Ingress gives a top-level message its own timestamp as the reply root.
       Keep the DM identity, installation and author when crossing roots. *)
    (match reply.thread_ts, external_message_id with
     | Some root, Some id when String.equal root id ->
       same_route (Slack { original with thread_ts = reply.thread_ts }) incoming
     | None, _ | Some _, _ -> same_conversation failed incoming)
  | (Dashboard _ | Discord _ | Slack _ | Imessage _ | Telegram _ | Gate _ | Keeper _ | Unrouted _), _ ->
    same_conversation failed incoming
;;

let option_string_fields fields =
  List.filter_map
    (fun (name, value) -> Option.map (fun value -> name, `String value) value)
    fields

let to_yojson = function
  | Dashboard { thread_id } ->
    `Assoc [ ("kind", `String "dashboard"); ("thread_id", `String thread_id) ]
  | Discord
      { guild_id
      ; channel_id
      ; parent_channel_id
      ; thread_id
      ; reply_to_message_id
      ; user_id
      } ->
    `Assoc
      ([ ("kind", `String "discord")
       ; ("channel_id", `String channel_id)
       ; ("user_id", `String user_id)
       ]
       @ option_string_fields
           [ ("guild_id", guild_id)
           ; ("parent_channel_id", parent_channel_id)
           ; ("thread_id", thread_id)
           ; ("reply_to_message_id", reply_to_message_id)
           ])
  | Slack { team_id; channel_id; thread_ts; user_id; sender_team_id; direct_messages_team_id; registration } ->
    `Assoc
      ([ ("kind", `String "slack")
       ; ("channel_id", `String channel_id)
       ; ("user_id", `String user_id)
       ]
       @ option_string_fields
           [ ("team_id", team_id)
           ; ("thread_ts", thread_ts)
           ; ("sender_team_id", sender_team_id)
           ; ("direct_messages_team_id", direct_messages_team_id)
           ; ("registration", registration)
           ])
  | Telegram {bot_user_id;chat_id;message_thread_id;direct_messages_topic_id;reply_to_message_id;user_id} ->
    let int64 n = `Intlit (Int64.to_string n) in
    let optional_int name = function None -> [] | Some n -> [name,`Int n] in
    `Assoc (["kind",`String "telegram";"bot_user_id",int64 bot_user_id;
      "chat_id",int64 chat_id;"user_id",int64 user_id]
      @ optional_int "message_thread_id" message_thread_id
      @ optional_int "reply_to_message_id" reply_to_message_id
      @ (match direct_messages_topic_id with None -> [] | Some n -> ["direct_messages_topic_id",int64 n]))
  | Imessage { chat_identifier; chat_guid; user_id } ->
    `Assoc
      ([ ("kind", `String "imessage")
       ; ("chat_identifier", `String chat_identifier)
       ; ("user_id", `String user_id)
       ]
       @ option_string_fields [ ("chat_guid", chat_guid) ])
  | Gate { channel; workspace_id; conversation_id; user_id } ->
    `Assoc
      ([ ("kind", `String "gate")
       ; ("channel", `String channel)
       ; ("user_id", `String user_id)
       ]
       @ option_string_fields
           [ ("workspace_id", workspace_id)
           ; ("conversation_id", conversation_id)
           ])
  | Keeper { keeper_name } ->
    `Assoc [ ("kind", `String "keeper"); ("keeper_name", `String keeper_name) ]
  | Unrouted { reason } ->
    `Assoc [ ("kind", `String "unrouted"); ("reason", `String reason) ]

(* Some read surfaces carry a stored route inside an opaque JSON record.
   Only visit the schema's channel field. An unrelated user payload can
   legitimately have its own [registration] key. *)
let rec public_yojson_at path (json : Yojson.Safe.t) =
  match path, json with
  | [], `Assoc fields ->
    `Assoc (List.filter (fun (key, _) -> not (String.equal key "registration")) fields)
  | key :: rest, `Assoc fields ->
    `Assoc (List.map (fun ((name, value) as field) ->
      if String.equal name key then name, public_yojson_at rest value else field) fields)
  | _, _ -> json
;;

let public_yojson route = public_yojson_at [] (to_yojson route)

let assoc_fields = function
  | `Assoc fields -> Ok fields
  | _ -> Error "continuation_channel must be a JSON object"

let validate_unique_fields fields =
  let rec loop seen = function
    | [] -> Ok ()
    | (name, _) :: rest ->
      if List.mem name seen
      then Error (Printf.sprintf "continuation_channel: duplicate field %s" name)
      else loop (name :: seen) rest
  in
  loop [] fields
;;

let validate_allowed_fields ~kind allowed fields =
  match List.find_opt (fun (name, _) -> not (List.mem name allowed)) fields with
  | None -> Ok ()
  | Some (name, _) ->
    Error
      (Printf.sprintf
         "continuation_channel: field %s is not allowed for kind %s"
         name
         kind)
;;

let string_field name fields =
  match List.assoc_opt name fields with
  | Some (`String s) when not (String.equal (String.trim s) "") -> Ok s
  | Some (`String _) ->
    Error (Printf.sprintf "continuation_channel: field %s must not be blank" name)
  | Some _ -> Error (Printf.sprintf "continuation_channel: field %s must be a string" name)
  | None -> Error (Printf.sprintf "continuation_channel: missing field %s" name)

let optional_string_field name fields =
  match List.assoc_opt name fields with
  | Some (`String s) when not (String.equal (String.trim s) "") -> Ok (Some s)
  | Some (`String _) ->
    Error (Printf.sprintf "continuation_channel: field %s must not be blank" name)
  | Some `Null | None -> Ok None
  | Some _ ->
    Error (Printf.sprintf "continuation_channel: field %s must be a string or null" name)

let int64_field name fields =
  match List.assoc_opt name fields with
  | Some (`Int n) -> Ok (Int64.of_int n)
  | Some (`Intlit n) -> (match Int64.of_string_opt n with
    | Some n -> Ok n | None -> Error ("continuation_channel: invalid integer " ^ name))
  | Some _ | None -> Error ("continuation_channel: missing/invalid integer " ^ name)
let optional_int_field name fields =
  match List.assoc_opt name fields with
  | None -> Ok None
  | Some (`Int n) when n>0 -> Ok (Some n)
  | Some _ -> Error ("continuation_channel: invalid optional integer " ^ name)

let of_yojson json =
  let* fields = assoc_fields json in
  let* () = validate_unique_fields fields in
  let* kind = string_field "kind" fields in
  match kind with
  | "dashboard" ->
    let* () = validate_allowed_fields ~kind [ "kind"; "thread_id" ] fields in
    let* thread_id = string_field "thread_id" fields in
    dashboard ~thread_id
  | "discord" ->
    let* () =
      validate_allowed_fields
        ~kind
        [ "kind"
        ; "guild_id"
        ; "channel_id"
        ; "parent_channel_id"
        ; "thread_id"
        ; "reply_to_message_id"
        ; "user_id"
        ]
        fields
    in
    let* channel_id = string_field "channel_id" fields in
    let* user_id = string_field "user_id" fields in
    let* guild_id = optional_string_field "guild_id" fields in
    let* parent_channel_id = optional_string_field "parent_channel_id" fields in
    let* thread_id = optional_string_field "thread_id" fields in
    let* reply_to_message_id =
      optional_string_field "reply_to_message_id" fields
    in
    discord
      ~guild_id
      ~channel_id
      ~parent_channel_id
      ~thread_id
      ?reply_to_message_id
      ~user_id
      ()
  | "slack" ->
    let* () =
      validate_allowed_fields
        ~kind
        [ "kind"; "team_id"; "channel_id"; "thread_ts"; "user_id"; "sender_team_id"
        ; "direct_messages_team_id"; "registration" ]
        fields
    in
    let* channel_id = string_field "channel_id" fields in
    let* user_id = string_field "user_id" fields in
    let* team_id = optional_string_field "team_id" fields in
    let* thread_ts = optional_string_field "thread_ts" fields in
    let* sender_team_id = optional_string_field "sender_team_id" fields in
    let* direct_messages_team_id =
      optional_string_field "direct_messages_team_id" fields
    in
    let* channel =
      make_slack ~direct_messages_team_id ~team_id ~channel_id ~thread_ts ~user_id
        ~sender_team_id
    in
    let* registration = optional_string_field "registration" fields in
    (match registration with
     | None -> Ok channel
     | Some reference -> with_slack_registration channel reference)
  | "telegram" ->
    let* () = validate_allowed_fields ~kind
      ["kind";"bot_user_id";"chat_id";"message_thread_id";"direct_messages_topic_id";"reply_to_message_id";"user_id"] fields in
    let* bot_user_id=int64_field "bot_user_id" fields in
    let* chat_id=int64_field "chat_id" fields in
    let* user_id=int64_field "user_id" fields in
    let* message_thread_id=optional_int_field "message_thread_id" fields in
    let* reply_to_message_id=optional_int_field "reply_to_message_id" fields in
    let* direct_messages_topic_id=match List.assoc_opt "direct_messages_topic_id" fields with
      | None -> Ok None | Some _ -> Result.map Option.some (int64_field "direct_messages_topic_id" fields) in
    telegram ~bot_user_id ~chat_id ~message_thread_id ~direct_messages_topic_id ~reply_to_message_id ~user_id
  | "imessage" ->
    let* () =
      validate_allowed_fields
        ~kind
        [ "kind"; "chat_identifier"; "chat_guid"; "user_id" ]
        fields
    in
    let* chat_identifier = string_field "chat_identifier" fields in
    let* user_id = string_field "user_id" fields in
    let* chat_guid = optional_string_field "chat_guid" fields in
    imessage ~chat_identifier ~chat_guid ~user_id
  | "gate" ->
    let* () =
      validate_allowed_fields
        ~kind
        [ "kind"; "channel"; "workspace_id"; "conversation_id"; "user_id" ]
        fields
    in
    let* channel = string_field "channel" fields in
    let* user_id = string_field "user_id" fields in
    let* workspace_id = optional_string_field "workspace_id" fields in
    let* conversation_id = optional_string_field "conversation_id" fields in
    gate ~channel ~workspace_id ~conversation_id ~user_id
  | "keeper" ->
    let* () = validate_allowed_fields ~kind [ "kind"; "keeper_name" ] fields in
    let* keeper_name = string_field "keeper_name" fields in
    keeper ~keeper_name
  | "unrouted" ->
    let* () = validate_allowed_fields ~kind [ "kind"; "reason" ] fields in
    let* reason = string_field "reason" fields in
    Ok (unrouted reason)
  | other -> Error (Printf.sprintf "continuation_channel: unknown kind: %s" other)
