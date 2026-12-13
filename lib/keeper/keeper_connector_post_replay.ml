let connector_post_gate_input ~connector ~channel_id ~content ~mention_user_ids
    ?thread_ts ?blocks ?reply_to_message_id
    ?(discord_files = Keeper_surface_post.Text_only)
    ?(slack_files = Keeper_surface_post.Slack_text_only) () =
  let thread_ts_fields =
    match thread_ts with
    | None -> []
    | Some thread_ts -> [ "thread_ts", `String thread_ts ]
  in
  let block_fields =
    match blocks with
    | None -> []
    | Some blocks -> [ "blocks", `List blocks ]
  in
  let reply_fields =
    match reply_to_message_id with
    | None -> []
    | Some message_id -> [ "reply_to_message_id", `String message_id ]
  in
  (* No fields for a text-only post, so its approved input is the one it was
     before files existed. *)
  let attachment_fields =
    match discord_files, slack_files with
    | Keeper_surface_post.Text_only, Keeper_surface_post.Slack_text_only -> []
    | (Keeper_surface_post.Files _ | Keeper_surface_post.Voice_message _),
      (Keeper_surface_post.Slack_text_only | Keeper_surface_post.Slack_files _) ->
      Keeper_surface_post.discord_files_to_fields discord_files
    | Keeper_surface_post.Text_only, Keeper_surface_post.Slack_files _ ->
      Keeper_surface_post.slack_files_to_fields slack_files
  in
  `Assoc
    ([ "connector", `String connector
     ; "channel_id", `String channel_id
     ; "content", `String content
     ; "mention_user_ids", Json_util.json_string_list mention_user_ids
     ]
     @ thread_ts_fields
     @ block_fields
     @ reply_fields
     @ attachment_fields)
;;

type connector_post_replay =
  | Replay_native_post of
      { input : Yojson.Safe.t; route : Keeper_native_origin_reply.t; content : string }
  | Replay_discord_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; content : string
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.discord_files
      ; reply_to_message_id : string option
      }
  | Replay_slack_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; thread_ts : string option
      ; content : string
      ; blocks : Yojson.Safe.t list
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.slack_files
      }

let connector_post_replay_of_gate_input input =
  let required_string key fields =
    match
      List.filter_map
        (fun (name, value) ->
           if String.equal name key then Some value else None)
        fields
    with
    | [ `String value ] when not (String.equal (String.trim value) "") ->
      Ok value
    | [ `String _ ] ->
      Error (Printf.sprintf "approved connector_post %s is blank" key)
    | [ _ ] ->
      Error
        (Printf.sprintf "approved connector_post %s must be a string" key)
    | [] ->
      Error (Printf.sprintf "approved connector_post is missing %s" key)
    | _ ->
      Error (Printf.sprintf "approved connector_post repeats %s" key)
  in
  (* An absent optional thread coordinate stays absent; a present coordinate
     must be a usable value. *)
  let optional_string key fields =
    match
      List.filter_map
        (fun (name, value) ->
           if String.equal name key then Some value else None)
        fields
    with
    | [] -> Ok None
    | [ `String value ] when not (String.equal (String.trim value) "") ->
      Ok (Some value)
    | [ `String _ ] ->
      Error (Printf.sprintf "approved connector_post %s is blank" key)
    | [ _ ] ->
      Error
        (Printf.sprintf "approved connector_post %s must be a string" key)
    | _ ->
      Error (Printf.sprintf "approved connector_post repeats %s" key)
  in
  let required_string_list key fields =
    match
      List.filter_map
        (fun (name, value) -> if String.equal name key then Some value else None)
        fields
    with
    | [ `List values ] ->
      let rec decode acc = function
        | [] -> Ok (List.rev acc)
        | `String value :: rest when String.trim value <> "" ->
          decode (String.trim value :: acc) rest
        | `String _ :: _ ->
          Error (Printf.sprintf "approved connector_post %s contains a blank id" key)
        | _ :: _ ->
          Error
            (Printf.sprintf
               "approved connector_post %s must contain only strings"
               key)
      in
      decode [] values
    | [ _ ] ->
      Error (Printf.sprintf "approved connector_post %s must be an array" key)
    | [] -> Error (Printf.sprintf "approved connector_post is missing %s" key)
    | _ -> Error (Printf.sprintf "approved connector_post repeats %s" key)
  in
  let reject_unknown ~allowed fields =
    match
      fields
      |> List.filter_map (fun (name, _) ->
        if List.mem name allowed then None else Some name)
      |> List.sort_uniq String.compare
    with
    | [] -> Ok ()
    | names ->
      Error
        (Printf.sprintf
           "approved connector_post has unknown field(s): %s"
           (String.concat ", " names))
  in
  match input with
  | `Assoc fields ->
    let open Result.Syntax in
    let* connector = required_string "connector" fields in
    let connector_kind =
      Keeper_continuation_channel.kind_of_channel_word connector
    in
    let* channel_id = required_string "channel_id" fields in
    let* content = required_string "content" fields in
    (* [connector_post_gate_input] always writes the list (empty when there
       are no mentions), so an absent field is a malformed request. *)
    let* mention_user_ids = required_string_list "mention_user_ids" fields in
    let* validated_mention_user_ids =
      Keeper_surface_post.user_mentions_of_args
        ~surface:connector
        (`Assoc [ "mention_user_ids", Json_util.json_string_list mention_user_ids ])
    in
    let* mention_user_ids =
      if validated_mention_user_ids = mention_user_ids then Ok mention_user_ids
      else
        Error
          "approved connector_post mention_user_ids must be sorted and unique"
    in
    if
      (match connector_kind with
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
    then (
      let* () = reject_unknown
        ~allowed:["connector";"channel_id";"content";"mention_user_ids";"native_route"] fields in
      let* route = match List.filter (fun (name,_) -> name="native_route") fields with
        | [(_,value)] -> Keeper_native_origin_reply.of_yojson value
        | [] | _::_ -> Error "approved native post requires one exact native_route" in
      if connector_kind <> Keeper_continuation_channel.kind_of_channel_word (Keeper_native_origin_reply.connector route)
         || channel_id <> Keeper_native_origin_reply.channel_id route then
        Error "approved native post connector/channel differs from its route"
      else Ok (Replay_native_post {input;route;content}))
    else if connector_kind = Keeper_continuation_channel.Kind_discord
    then (
      let* () =
        reject_unknown
          ~allowed:
            [ "connector"; "channel_id"; "content"; "mention_user_ids"
            ; "attachment_ids"; "as_voice_message"; "reply_to_message_id"
            ]
          fields
      in
      let* reply_to_message_id = optional_string "reply_to_message_id" fields in
      let* validated_reply =
        Keeper_surface_post.reply_to_message_id_of_args
          ~surface:connector
          (`Assoc
              (Option.to_list
                 (Option.map (fun id -> "reply_to_message_id", `String id) reply_to_message_id)))
      in
      let* () =
        if validated_reply = reply_to_message_id then Ok ()
        else Error "approved connector_post reply_to_message_id is not canonical"
      in
      let* files =
        Keeper_surface_post.discord_files_of_fields fields
        |> Result.map_error (fun detail -> "approved connector_post " ^ detail)
      in
      Ok
        (Replay_discord_post
           { input; channel_id; content; mention_user_ids; files; reply_to_message_id }))
    else if connector_kind = Keeper_continuation_channel.Kind_slack
    then (
      let* () =
        reject_unknown
          ~allowed:
            [ "connector"
            ; "channel_id"
            ; "thread_ts"
            ; "content"
            ; "blocks"
            ; "mention_user_ids"
            ; "attachment_ids"
            ]
          fields
      in
      let* thread_ts = optional_string "thread_ts" fields in
      let* files =
        Keeper_surface_post.slack_files_of_fields fields
        |> Result.map_error (fun detail -> "approved connector_post " ^ detail)
      in
      match
        List.filter_map
          (fun (name, value) ->
             if String.equal name "blocks" then Some value else None)
          fields
      with
      | [ `List blocks ] ->
        (match files, blocks with
         | Keeper_surface_post.Slack_files _, _ :: _ ->
           Error
             "approved Slack connector_post cannot combine blocks with \
              attachment_ids"
         | Keeper_surface_post.Slack_files _, []
         | Keeper_surface_post.Slack_text_only, _ ->
           Ok
             (Replay_slack_post
                { input
                ; channel_id
                ; thread_ts
                ; content
                ; blocks
                ; mention_user_ids
                ; files
                }))
      | [ _ ] ->
        Error "approved connector_post blocks must be an array"
      | [] ->
        Error "approved Slack connector_post is missing blocks"
      | _ ->
        Error "approved connector_post repeats blocks")
    else
      Error
        (Printf.sprintf
           "approved connector_post connector %S is unsupported"
           connector)
  | _ -> Error "approved connector_post input must be an object"
;;

let connector_post_replay_target = function
  | Replay_native_post {route;_} -> Keeper_surface_post.To_native route
  | Replay_discord_post { channel_id; _ } ->
    Keeper_surface_post.To_discord { channel_id }
  | Replay_slack_post { channel_id; thread_ts; blocks; files; _ } ->
    Keeper_surface_post.To_slack
      { channel_id
      ; thread_ts
      ; blocks =
          (match files with
           | Keeper_surface_post.Slack_files _ -> None
           | Keeper_surface_post.Slack_text_only -> Some blocks)
      }
;;

(* What a connector_post approval is about, in one line: where the post
   goes and the first line of what it says, both from the typed request. *)
let connector_post_call_summary replay =
  let line ~connector ~channel_id ~content =
    Option.map
      (fun first_line ->
         Printf.sprintf "%s %s: %s" connector channel_id first_line)
      (String_util.first_nonblank_line content)
  in
  match replay with
  | Replay_native_post {route;content;_} ->
    line ~connector:(Keeper_native_origin_reply.connector route)
      ~channel_id:(Keeper_native_origin_reply.destination_id route) ~content
  | Replay_discord_post { channel_id; content; files; reply_to_message_id; _ } ->
    let channel_id =
      match reply_to_message_id with
      | None -> channel_id
      | Some message_id -> Printf.sprintf "%s reply to %s" channel_id message_id
    in
    let files =
      match files with
      | Keeper_surface_post.Text_only -> ""
      | Keeper_surface_post.Files (_, []) -> " (+1 file)"
      | Keeper_surface_post.Files (_, rest) ->
        Printf.sprintf " (+%d files)" (1 + List.length rest)
      | Keeper_surface_post.Voice_message _ -> " (+voice message)"
    in
    Option.map
      (fun summary -> summary ^ files)
      (line ~connector:Keeper_surface_post.discord_label ~channel_id ~content)
  | Replay_slack_post { channel_id; content; files; _ } ->
    let files_suffix =
      match files with
      | Keeper_surface_post.Slack_text_only -> ""
      | Keeper_surface_post.Slack_files (_, []) -> " (+1 file)"
      | Keeper_surface_post.Slack_files (_, rest) ->
        Printf.sprintf " (+%d files)" (1 + List.length rest)
    in
    Option.map
      (fun summary -> summary ^ files_suffix)
      (line ~connector:Keeper_surface_post.slack_label ~channel_id ~content)
;;
