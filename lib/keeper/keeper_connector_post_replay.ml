(* The field names of a connector post's approved input. The encoders, the
   decoder and each form's allowed list name them from here, so the ordinary
   post form and the question post form cannot spell one field two ways.
   The file fields ([attachment_ids], [as_voice_message]) are
   {!Keeper_surface_post}'s. *)
module Field = struct
  let connector = "connector"
  let channel_id = "channel_id"
  let content = "content"
  let mention_user_ids = "mention_user_ids"
  let reply_to_message_id = "reply_to_message_id"
  let thread_ts = "thread_ts"
  let blocks = "blocks"
  let components = "components"
  let native_route = "native_route"
  let ask_id = "ask_id"
end

let reply_fields = function
  | None -> []
  | Some message_id -> [ Field.reply_to_message_id, `String message_id ]
;;

let discord_document_of_args ~surface ~content ~mention_user_ids ~files
    ~question ~redact args =
  let open Result.Syntax in
  let fields = match args with
    | `Assoc fields -> fields
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
  in
  if List.mem_assoc "flags" fields then Error "Discord flags are assigned by MASC"
  else match List.filter (fun (k, _) -> String.equal k Field.components) fields with
  | [] -> Ok None
  | _ :: _ :: _ -> Error "components must not be repeated"
  | [ _, components ] ->
    if question || Keeper_continuation_channel.kind_of_channel_word surface
                   <> Keeper_continuation_channel.Kind_discord
    then Error "components require an ordinary Discord post"
    else
      match files with
      | Keeper_surface_post.Voice_message _ ->
        Error "Discord voice messages cannot contain components"
      | Text_only | Files _ ->
        let attachment_ids =
          List.map Attachment_store.id_of_sha256 (Keeper_post_uploads.discord_ids files)
        in
        let decode = Discord_document.make ~content ~mention_user_ids ~attachment_ids in
        let* declared = decode components in
        let redacted = redact components in
        if Yojson.Safe.equal components redacted then Ok (Some declared)
        else Result.map Option.some (decode redacted)
;;

let connector_post_gate_input ~connector ~channel_id ~content ~mention_user_ids
    ?thread_ts ?ask_id ?blocks ?reply_to_message_id ?document
    ?(approved = Keeper_post_uploads.positional)
    ?(discord_files = Keeper_surface_post.Text_only)
    ?(slack_files = Keeper_surface_post.Slack_text_only) () =
  let thread_ts_fields =
    match thread_ts with
    | None -> []
    | Some thread_ts -> [ Field.thread_ts, `String thread_ts ]
  in
  let block_fields =
    match blocks with
    | None -> []
    | Some blocks -> [ Field.blocks, `List blocks ]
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
    ([ Field.connector, `String connector
     ; Field.channel_id, `String channel_id
     ; Field.content, `String content
     ; Field.mention_user_ids, Json_encode.string_list mention_user_ids
     ]
     @ (match ask_id with Some id -> [ Field.ask_id, `String id ] | None -> [])
     @ thread_ts_fields
     @ block_fields
     @ (match document with
        | None -> []
        | Some doc -> [ Field.components, `List (Discord_document.authored doc) ])
     @ reply_fields reply_to_message_id
     @ attachment_fields
     @ Keeper_post_uploads.fields approved)
;;

(* Marks a question post. Only the native question paths write it, and
   keeper_surface_post refuses it in a Keeper's arguments, so an approved
   input with it was made by masc's question path. *)
let ask_id_field = Field.ask_id

let discord_ask_post_gate_input ~ask_id ~channel_id ~content ?reply_to_message_id ?question () =
  `Assoc
    ([ Field.connector, `String Keeper_surface_post.discord_label
     ; Field.channel_id, `String channel_id
     ; Field.content, `String content
     ; Field.mention_user_ids, `List []
     ]
     @ reply_fields reply_to_message_id
     @ [ Field.ask_id, `String ask_id ]
     @ (match question with None -> [] | Some q -> Discord_question.fields q))
;;

type connector_post_replay =
  | Replay_native_post of
      { input : Yojson.Safe.t; route : Keeper_native_origin_reply.t; content : string }
  | Replay_discord_post of
      { input : Yojson.Safe.t
      ; channel_id : string
      ; content : string
      ; mention_user_ids : string list
      ; document : Discord_document.t option
      ; files : Keeper_surface_post.discord_files
      ; approved : Keeper_post_uploads.t
      ; reply_to_message_id : string option
      }
  | Replay_discord_ask_post of
      { input : Yojson.Safe.t
      ; ask_id : string
      ; channel_id : string
      ; content : string
      ; reply_to_message_id : string option
      }
  | Replay_slack_post of
      { input : Yojson.Safe.t
      ; ask_id : string option
      ; channel_id : string
      ; thread_ts : string option
      ; content : string
      ; blocks : Yojson.Safe.t list
      ; mention_user_ids : string list
      ; files : Keeper_surface_post.slack_files
      ; approved : Keeper_post_uploads.t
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
    let* connector = required_string Field.connector fields in
    let connector_kind =
      Keeper_continuation_channel.kind_of_channel_word connector
    in
    let* channel_id = required_string Field.channel_id fields in
    let* content = required_string Field.content fields in
    (* [connector_post_gate_input] always writes the list (empty when there
       are no mentions), so an absent field is a malformed request. *)
    let* mention_user_ids = required_string_list Field.mention_user_ids fields in
    let* validated_mention_user_ids =
      Keeper_surface_post.user_mentions_of_args
        ~surface:connector
        (`Assoc [ Field.mention_user_ids, Json_encode.string_list mention_user_ids ])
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
        ~allowed:[Field.connector;Field.channel_id;Field.content;Field.mention_user_ids;Field.native_route] fields in
      let* route = match List.filter (fun (name,_) -> String.equal name Field.native_route) fields with
        | [(_,value)] -> Keeper_native_origin_reply.of_yojson value
        | [] | _::_ -> Error "approved native post requires one exact native_route" in
      if connector_kind <> Keeper_continuation_channel.kind_of_channel_word (Keeper_native_origin_reply.connector route)
         || channel_id <> Keeper_native_origin_reply.channel_id route then
        Error "approved native post connector/channel differs from its route"
      else Ok (Replay_native_post {input;route;content}))
    else if connector_kind = Keeper_continuation_channel.Kind_discord
    then (
      let reply_to_message_id () =
        let* reply_to_message_id = optional_string Field.reply_to_message_id fields in
        let* validated_reply =
          Keeper_surface_post.reply_to_message_id_of_args
            ~surface:connector
            (`Assoc (reply_fields reply_to_message_id))
        in
        if validated_reply = reply_to_message_id then Ok reply_to_message_id
        else Error "approved connector_post reply_to_message_id is not canonical"
      in
      if List.mem_assoc Field.ask_id fields
      then (
        (* A question post: what [discord_ask_post_gate_input] writes and
           nothing else. *)
        let* () =
          reject_unknown
            ~allowed:
              [ Field.connector; Field.channel_id; Field.content; Field.mention_user_ids
              ; Field.reply_to_message_id; Field.ask_id; Field.components; "flags"
              ]
            fields
        in
        let* ask_id = required_string Field.ask_id fields in
        let* () =
          (* Only allow the two fields together. The sender compares the
             entire approval to the open record before sending. *)
          match List.filter (fun (name, _) -> name = Field.components || name = "flags") fields
                |> List.sort (fun (a, _) (b, _) -> String.compare a b) with
          | [] -> Ok ()
          | [ "components", `List (_ :: _); "flags", `Int flags ]
            when flags = Discord_question.components_v2 -> Ok ()
          | _ -> Error "invalid approved Discord question components"
        in
        let* () =
          match mention_user_ids with
          | [] -> Ok ()
          | _ :: _ -> Error "approved question post must mention no one"
        in
        let* reply_to_message_id = reply_to_message_id () in
        Ok
          (Replay_discord_ask_post
             { input; ask_id; channel_id; content; reply_to_message_id }))
      else (
        let* () =
          reject_unknown
            ~allowed:
              ([ Field.connector; Field.channel_id; Field.content; Field.mention_user_ids
               ; Field.reply_to_message_id; Field.components; Keeper_post_uploads.field
               ]
               @ Keeper_surface_post.discord_file_keys)
            fields
        in
        let* reply_to_message_id = reply_to_message_id () in
        let* files =
          Keeper_surface_post.discord_files_of_fields fields
          |> Result.map_error (fun detail -> "approved connector_post " ^ detail)
        in
        let* document = discord_document_of_args ~surface:connector ~content
          ~mention_user_ids ~files ~question:false ~redact:Fun.id input in
        let ids = match document with
          | None -> Keeper_post_uploads.discord_ids files
          | Some _ -> []
        in
        let* approved = Keeper_post_uploads.decode ~ids fields in
        Ok
          (Replay_discord_post
             { input; channel_id; content; mention_user_ids; document; files; approved; reply_to_message_id })))
    else if connector_kind = Keeper_continuation_channel.Kind_slack
    then (
      let* () =
        reject_unknown
          ~allowed:
            [ Field.connector
            ; Field.channel_id
            ; Field.thread_ts
            ; Field.ask_id
            ; Field.content
            ; Field.blocks
            ; Field.mention_user_ids
            ; "attachment_ids"
            ; Keeper_post_uploads.field
            ]
          fields
      in
      let* thread_ts = optional_string Field.thread_ts fields in
      let* ask_id = optional_string Field.ask_id fields in
      let* files =
        Keeper_surface_post.slack_files_of_fields fields
        |> Result.map_error (fun detail -> "approved connector_post " ^ detail)
      in
      let* approved = Keeper_post_uploads.decode ~ids:(Keeper_post_uploads.slack_ids files) fields in
      match
        List.filter_map
          (fun (name, value) ->
             if String.equal name Field.blocks then Some value else None)
          fields
      with
      | [ `List blocks ] ->
        let* () =
          Keeper_surface_post.validate_slack_blocks ~question:(Option.is_some ask_id) blocks
          |> Result.map_error (fun detail -> "approved connector_post " ^ detail)
        in
        let prose = match ask_id with None -> Some content | Some _ -> None in
        let* targets = Keeper_surface_post.slack_mention_targets ?content:prose ~mention_user_ids blocks in
        let* () =
          if targets = mention_user_ids then Ok ()
          else Error "approved connector_post calls recipients missing from the approved list"
        in
        let* () =
          match ask_id, files, mention_user_ids with
          | None, _, _ | Some _, Keeper_surface_post.Slack_text_only, [] -> Ok ()
          | Some _, (Slack_files _ | Slack_text_only), _ ->
            Error "a question post cannot mention people or carry files"
        in
        Ok
          (Replay_slack_post
             { input
             ; ask_id
             ; channel_id
             ; thread_ts
             ; content
             ; blocks
             ; mention_user_ids
             ; files
             ; approved
             })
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
  | Replay_discord_post { channel_id; _ } | Replay_discord_ask_post { channel_id; _ } ->
    Keeper_surface_post.To_discord { channel_id }
  | Replay_slack_post { channel_id; thread_ts; blocks; files; _ } ->
    Keeper_surface_post.To_slack
      { channel_id
      ; thread_ts
      ; blocks =
          (match files, blocks with
           | Keeper_surface_post.Slack_files _, [] -> None
           | Keeper_surface_post.Slack_files _, _ :: _
           | Keeper_surface_post.Slack_text_only, _ -> Some blocks)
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
  | Replay_discord_post { channel_id; content; document; files; reply_to_message_id; _ } ->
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
      (fun summary ->
        let format = if Option.is_some document then " (Discord Components V2)" else "" in
        summary ^ format ^ files)
      (line ~connector:Keeper_surface_post.discord_label ~channel_id ~content)
  | Replay_discord_ask_post { ask_id; channel_id; content; reply_to_message_id; _ } ->
    let channel_id =
      match reply_to_message_id with
      | None -> channel_id
      | Some message_id -> Printf.sprintf "%s reply to %s" channel_id message_id
    in
    Option.map
      (fun summary -> Printf.sprintf "%s (question %s)" summary ask_id)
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
