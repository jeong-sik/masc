(* See keeper_surface_slack_session.mli. *)

let max_title_codepoints = 120

let utf8_codepoint_count text =
  let len = String.length text in
  let rec loop pos count =
    if pos >= len then count
    else
      let dec = String.get_utf_8_uchar text pos in
      let step = min (max 1 (Uchar.utf_decode_length dec)) (len - pos) in
      loop (pos + step) (count + 1)
  in
  loop 0 0
;;

let normalize_title raw =
  if not (String.is_valid_utf_8 raw) then
    Error "title must be valid UTF-8"
  else
    let len = String.length raw in
    let buf = Buffer.create (min len 128) in
    let rec walk i in_space =
      if i >= len then Ok ()
      else
        match raw.[i] with
        | ' ' | '\t' | '\n' | '\r' ->
          if not in_space then Buffer.add_char buf ' ';
          walk (i + 1) true
        | ch ->
          let code = Char.code ch in
          if code < 0x20 || code = 0x7f then
            Error "title must not contain control characters"
          else begin
            Buffer.add_char buf ch;
            walk (i + 1) false
          end
    in
    match walk 0 true with
    | Error _ as err -> err
    | Ok () ->
      let normalized = String.trim (Buffer.contents buf) in
      if String.equal normalized "" then Error "title must not be empty"
      else if utf8_codepoint_count normalized > max_title_codepoints then
        Error
          (Printf.sprintf "title must be at most %d characters" max_title_codepoints)
      else Ok normalized
;;

type action =
  | Rename of { title : string }
  | Close

type request =
  { channel_id : string option
  ; thread_ts : string option
  ; action : action
  }

let allowed_arg_keys = [ "action"; "channel_id"; "thread_ts"; "title" ]

let validate_arg_fields fields =
  let rec walk seen = function
    | [] -> Ok ()
    | (key, _) :: rest ->
      if List.mem key seen then
        Error (Printf.sprintf "duplicate argument %S" key)
      else if not (List.mem key allowed_arg_keys) then
        Error (Printf.sprintf "unknown argument %S" key)
      else walk (key :: seen) rest
  in
  walk [] fields
;;

let request_of_args args =
  let open Result.Syntax in
  let* fields =
    match args with
    | `Assoc fields -> Ok fields
    | _ -> Error "keeper_surface_slack_session arguments must be an object"
  in
  let* () = validate_arg_fields fields in
  let text field =
    match List.assoc_opt field fields with
    | None | Some `Null -> Ok None
    | Some (`String value) ->
      (match String.trim value with
       | "" -> Ok None
       | value -> Ok (Some value))
    | Some _ -> Error (field ^ " must be a string")
  in
  let required field =
    let* value = text field in
    match value with
    | Some value -> Ok value
    | None -> Error (field ^ " is required")
  in
  let* action_name = required "action" in
  let* channel_id = text "channel_id" in
  let* thread_ts = text "thread_ts" in
  let* action =
    match action_name with
    | "rename" ->
      let* raw_title =
        match List.assoc_opt "title" fields with
        | Some (`String value) -> Ok value
        | None | Some `Null -> Error "title is required when action is \"rename\""
        | Some _ -> Error "title must be a string"
      in
      let* title = normalize_title raw_title in
      Ok (Rename { title })
    | "close" ->
      (match List.assoc_opt "title" fields with
       | None | Some `Null -> Ok Close
       | Some _ -> Error "title is only valid when action is \"rename\"")
    | other ->
      Error
        (Printf.sprintf "action %S is invalid; expected \"rename\" or \"close\""
           other)
  in
  Ok { channel_id; thread_ts; action }
;;

type session_control =
  { channel_id : string
  ; thread_ts : string
  ; action : action
  }

let gate_input { channel_id; thread_ts; action } =
  match action with
  | Rename { title } ->
    `Assoc
      [ "connector", `String Keeper_surface_post.slack_label
      ; "action", `String "rename"
      ; "channel_id", `String channel_id
      ; "thread_ts", `String thread_ts
      ; "title", `String title
      ]
  | Close ->
    `Assoc
      [ "connector", `String Keeper_surface_post.slack_label
      ; "action", `String "close"
      ; "channel_id", `String channel_id
      ; "thread_ts", `String thread_ts
      ]
;;

let non_empty_slack_target ~channel_id ~thread_ts =
  if String.equal (String.trim channel_id) "" || String.equal (String.trim thread_ts) "" then
    Error "approved connector_slack_session names no Slack channel or thread"
  else if not (String.equal channel_id (String.trim channel_id))
          || not (String.equal thread_ts (String.trim thread_ts))
  then
    Error "approved connector_slack_session channel_id/thread_ts are not canonical"
  else Ok ()
;;

let of_gate_input input =
  let open Result.Syntax in
  match input with
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "action", `String "rename"
       ; "channel_id", `String channel_id
       ; "connector", `String connector
       ; "thread_ts", `String thread_ts
       ; "title", `String title
       ]
       when String.equal connector Keeper_surface_post.slack_label ->
       let* () = non_empty_slack_target ~channel_id ~thread_ts in
       let* canonical = normalize_title title in
       if String.equal canonical title then
         Ok { channel_id; thread_ts; action = Rename { title = canonical } }
       else Error "approved connector_slack_session title is not canonical"
     | [ "action", `String "close"
       ; "channel_id", `String channel_id
       ; "connector", `String connector
       ; "thread_ts", `String thread_ts
       ]
       when String.equal connector Keeper_surface_post.slack_label ->
       let* () = non_empty_slack_target ~channel_id ~thread_ts in
       Ok { channel_id; thread_ts; action = Close }
     | _ ->
       Error
         "approved connector_slack_session input must be a canonical slack \
          rename or close payload")
  | _ -> Error "approved connector_slack_session input must be an object"
;;

let call_summary { channel_id; thread_ts; action } =
  match action with
  | Rename { title } ->
    Printf.sprintf "%s %s thread %s rename session to \"%s\""
      Keeper_surface_post.slack_label channel_id thread_ts title
  | Close ->
    Printf.sprintf "%s %s thread %s close session"
      Keeper_surface_post.slack_label channel_id thread_ts
;;

let result_json { channel_id; thread_ts; action } =
  let fields =
    [ "ok", `Bool true
    ; "surface", `String Keeper_surface_post.slack_label
    ; "channel_id", `String channel_id
    ; "thread_ts", `String thread_ts
    ]
    @
    match action with
    | Rename { title } ->
      [ "action", `String "rename"; "title", `String title ]
    | Close ->
      [ "action", `String "close"
      ; "status", `String (Slack_chat_stream.session_status_wire Slack_chat_stream.Session_closed)
      ]
  in
  Yojson.Safe.to_string (`Assoc fields)
;;
