module Rest = Slack_rest_client

let error_code_of_rest_error (error : Rest.error) : Tool_args.error_code =
  match error with
  | Rest.Network _ -> Tool_args.External_service_unavailable
  | Rest.Http_status { code; _ } when code = Rest.http_too_many_requests ->
    Tool_args.Rate_limited
  | Rest.Http_status _ -> Tool_args.External_service_unavailable
  | Rest.Delivery_withdrawn | Rest.Slack_api _ -> Tool_args.Precondition_failed
  | Rest.Other _ -> Tool_args.Internal_error
;;

let optional name = function
  | Some value -> [ name, `String value ]
  | None -> []
;;

let list_field name to_json = function
  | [] -> []
  | items -> [ name, `List (List.map to_json items) ]
;;

(* What the file is, not where it is: its private URL needs the app's token,
   which a Keeper does not hold. *)
let file_json (file : Slack_file_object.t) : Yojson.Safe.t =
  `Assoc
    ([ "id", `String file.if_id ]
     @ optional "name" file.if_name
     @ optional "mimetype" file.if_mimetype
     @
     match file.if_size with
     | Some bytes -> [ "size", `Int bytes ]
     | None -> [])
;;

let reaction_json (reaction : Rest.message_reaction) : Yojson.Safe.t =
  `Assoc
    [ "name", `String reaction.Rest.reaction
    ; "count", `Int reaction.Rest.count
    ; "users", `List (List.map (fun user -> `String user) reaction.Rest.users)
    ]
;;

(* Slack history also includes control messages skipped by the live gateway.
   Omit their authors, mentions, files and reactions along with the text. *)
let conversation_messages (page : Rest.conversations_replies_ok) =
  List.filter
    (fun ({ message; _ } : Rest.thread_message) ->
      not (Slack_control_code.is_control message.text))
    page.Rest.messages
;;

type file_absence = Message_not_in_thread | File_not_on_message

let file_on_message ~thread_ts ~message_ts ~file_id page =
  let ts = Slack_ts.to_string message_ts in
  match List.filter (fun (item : Rest.thread_message) -> item.message.ts = ts)
          (conversation_messages page) with
  | [ ({ message; files; _ } : Rest.thread_message) ]
    when Option.value message.thread_ts ~default:ts = Slack_ts.to_string thread_ts ->
    (match List.find_opt (fun (f : Slack_file_object.t) -> f.if_id = file_id) files with
     | Some file -> Ok (message, file)
     | None -> Error File_not_on_message)
  | [] | [_] | _ :: _ :: _ -> Error Message_not_in_thread
;;

(* Slack is asked at most once for each user in [kinds]. *)
let kind_of_user kinds ~kind_of user_id =
  match Hashtbl.find_opt kinds user_id with
  | Some kind -> kind
  | None ->
    let kind = kind_of ~user_id in
    Hashtbl.replace kinds user_id kind;
    kind
;;

let with_writer_teams ~kind_of (page : Rest.conversations_replies_ok) =
  let kinds = Hashtbl.create 8 in
  let team_of_writer user_id =
    match kind_of_user kinds ~kind_of user_id with
    | Slack_user_kind.Person { team_id } -> Some team_id
    | Slack_user_kind.Bot | Slack_user_kind.Unknown -> None
  in
  let fill ({ Rest.message; _ } as item : Rest.thread_message) =
    match message.Rest.user_id, message.Rest.bot_id, message.Rest.team_id with
    | Some user_id, None, None when not (String.equal (String.trim user_id) "") ->
      { item with message = { message with team_id = team_of_writer user_id } }
    | Some _, None, None | None, (Some _ | None), (Some _ | None)
    | Some _, Some _, (Some _ | None) | Some _, None, Some _ -> item
  in
  { page with Rest.messages = List.map fill (conversation_messages page) }
;;

(* A bot has a user id as well, and reacts under it. Without [Bot] here it
   would be on record as a person whose workspace nobody knows. *)
let user_writer ~user_id kind =
  let team_id, bot_id =
    match kind with
    | Slack_user_kind.Person { team_id } -> Some team_id, None
    | Slack_user_kind.Bot -> None, Some user_id
    | Slack_user_kind.Unknown -> None, None
  in
  Outside_text_writer.slack_writer ~team_id ~user_id:(Some user_id) ~bot_id
;;

let file_writer ~kind_of (file : Slack_file_object.t) =
  match file.if_access, file.if_creator with
  | Some (Check_file_info | Unknown_access _), (Some _ | None) -> Outside_text_laws.Unknown_writer
  | (Some Visible | None), Some (Bot id) -> Outside_text_laws.Bot_app id
  | (Some Visible | None), Some (User { user_id; team_id })
    when Keeper_surface_post.valid_slack_user_id user_id ->
    (match team_id with
     | Some team -> Outside_text_laws.Slack_account (Some team, user_id)
     | None -> user_writer ~user_id (kind_of ~user_id))
  | (Some Visible | None), (Some (User _) | None) -> Outside_text_laws.Unknown_writer
;;

let message_writer ~kind_of (message : Rest.history_message) =
  match message.Rest.user_id, message.Rest.bot_id, message.Rest.team_id with
  | Some user_id, None, None when not (String.equal (String.trim user_id) "") ->
    user_writer ~user_id (kind_of ~user_id)
  | Some _, None, None | None, (Some _ | None), (Some _ | None)
  | Some _, Some _, (Some _ | None) | Some _, None, Some _ ->
    Outside_text_writer.slack_writer
      ~team_id:message.Rest.team_id
      ~user_id:message.Rest.user_id
      ~bot_id:message.Rest.bot_id
;;

let page_writers ~kind_of (page : Rest.conversations_replies_ok) =
  let messages = conversation_messages page in
  let kinds = Hashtbl.create 8 in
  let kind_of ~user_id = kind_of_user kinds ~kind_of user_id in
  List.iter
    (fun ({ Rest.message; _ } : Rest.thread_message) ->
       match message.Rest.user_id, message.Rest.bot_id, message.Rest.team_id with
       | Some user_id, None, Some team_id ->
         Hashtbl.replace kinds user_id (Slack_user_kind.Person { team_id })
       | Some _, None, None | Some _, Some _, (Some _ | None) | None, (Some _ | None), (Some _ | None)
         -> ())
    messages;
  let reactors (reaction : Rest.message_reaction) =
    List.map (fun user_id -> user_writer ~user_id (kind_of ~user_id)) reaction.Rest.users
    @ if reaction.Rest.count > List.length reaction.Rest.users then [ Outside_text_laws.Unknown_writer ] else []
  in
  List.concat_map
    (fun ({ Rest.message; reactions; files = (_ : Slack_file_object.t list) } : Rest.thread_message) ->
       message_writer ~kind_of message :: List.concat_map reactors reactions)
    messages
;;

let subteam_ids text =
  let seen = Hashtbl.create 4 in
  List.filter_map
    (function
      | Slack_wire_text.Usergroup_mention { usergroup_id; _ }
        when Keeper_surface_post.valid_slack_subteam_id usergroup_id
             && not (Hashtbl.mem seen usergroup_id) ->
        Hashtbl.replace seen usergroup_id ();
        Some usergroup_id
      | Slack_wire_text.Usergroup_mention _
      | Slack_wire_text.Text _
      | Slack_wire_text.User_mention _
      | Slack_wire_text.Channel_mention _
      | Slack_wire_text.Broadcast _
      | Slack_wire_text.Date _
      | Slack_wire_text.Link _
      | Slack_wire_text.Unknown_special _ ->
        None)
    (Slack_wire_text.pieces text)
;;

let mentions_wire (message : Rest.history_message) =
  Keeper_chat_slack_blocks.mentions_wire ~text:message.Rest.text message.Rest.blocks
;;

let observed_user_ids (page : Rest.conversations_replies_ok) =
  let seen = Hashtbl.create 16 in
  let add acc id =
    let trimmed = String.trim id in
    if Keeper_surface_post.valid_slack_user_id trimmed
       && not (Hashtbl.mem seen trimmed)
    then (
      Hashtbl.replace seen trimmed ();
      trimmed :: acc)
    else acc
  in
  List.fold_left
    (fun acc
      ({ Rest.message; reactions; files = (_ : Slack_file_object.t list) } :
        Rest.thread_message) ->
       let acc =
         match message.Rest.bot_id, message.Rest.user_id with
         | None, Some uid -> add acc uid
         | Some _, (Some _ | None) | None, None -> acc
       in
       let acc =
         List.fold_left
           (fun acc (r : Rest.message_reaction) ->
              List.fold_left add acc r.Rest.users)
           acc reactions
       in
       List.fold_left add acc (Slack_wire_text.user_ids (mentions_wire message)))
    []
    (conversation_messages page)
  |> List.rev
;;

let string_list_field name = function
  | [] -> []
  | values -> [ name, `List (List.map (fun value -> `String value) values) ]
;;

let message_json ~writer ~user_name ~channel ~usergroup { Rest.message; files; reactions }
  : Yojson.Safe.t =
  let author_name =
    match message.Rest.bot_id, message.Rest.user_id with
    | None, Some uid ->
      (match user_name ~team_id:message.Rest.team_id ~user_id:uid with
       | Some name when not (String.equal (String.trim name) "") ->
         [ "user_name", `String name ]
       | Some _ | None -> [])
    | Some _, (Some _ | None) | None, None -> []
  in
  let mentions = mentions_wire message in
  let mentioned_users = Slack_wire_text.user_ids mentions in
  let mentioned_groups = subteam_ids mentions in
  let render =
    Slack_wire_text.render
      ~user:(fun ~user_id ~label ->
        match label with
        | Some _ -> label
        | None -> user_name ~team_id:None ~user_id)
      ~channel
      ~usergroup
  in
  `Assoc
    ([ "ts", `String message.Rest.ts ]
     @ optional "user_id" message.Rest.user_id
     @ author_name
     @ optional "team_id" message.Rest.team_id
     @ [ "writer", `String (writer message) ]
     @ optional "bot_id" message.Rest.bot_id
     @ optional "subtype" message.Rest.subtype
     @ optional "thread_ts" message.Rest.thread_ts
     (* As a person reads it in Slack, entities decoded and links as Markdown.
        A mention Slack labelled reads as [@label]; one without a label falls
        back to [user_name] when known, else keeps its wire form so the
        mentioned user's id stays readable. A channel mention without a label
        reads by the name [channel] knows. *)
     @ [ ( "text"
         , `String
             (Keeper_chat_slack_blocks.shown_text ~render ~text:message.Rest.text message.Rest.blocks) ) ]
     @ string_list_field "mentioned_user_ids" mentioned_users
     @ string_list_field "subteam_ids" mentioned_groups
     @ list_field "files" file_json files
     @ list_field "reactions" reaction_json reactions)
;;

(* A thread page and a channel page share every field but the one naming
   the thread. *)
let page_fields ~mode ~channel_id ~read_of ~writer ~user_name ~channel ~usergroup
    (page : Rest.conversations_replies_ok) =
  let messages = conversation_messages page in
  [ "surface", `String "slack"; "mode", `String mode; "channel_id", `String channel_id ]
  @ read_of
  @ [ "data", `List (List.map (message_json ~writer ~user_name ~channel ~usergroup) messages)
    ; "data_count", `Int (List.length messages)
    ; "has_more", `Bool page.Rest.has_more
    ; ( "next_cursor"
      , match page.Rest.next_cursor with
        | Some cursor -> `String cursor
        | None -> `Null )
    ]
;;

let result_fields ~channel_id ~thread_ts ~writer
    ?(user_name = fun ~team_id:_ ~user_id:_ -> None)
    ?(usergroup = fun ~usergroup_id:_ -> None) ~channel page
  : (string * Yojson.Safe.t) list
  =
  page_fields
    ~mode:"thread"
    ~channel_id
    ~read_of:[ "thread_ts", `String (Slack_ts.to_string thread_ts) ]
    ~writer
    ~user_name
    ~channel
    ~usergroup
    page
;;

let channel_result_fields ~channel_id ~writer
    ?(user_name = fun ~team_id:_ ~user_id:_ -> None)
    ?(usergroup = fun ~usergroup_id:_ -> None) ~channel (page : Rest.channel_messages_ok)
  : (string * Yojson.Safe.t) list
  =
  page_fields ~mode:"messages" ~channel_id ~read_of:[] ~writer ~user_name ~channel
    ~usergroup page
;;
