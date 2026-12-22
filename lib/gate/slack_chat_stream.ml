(* See slack_chat_stream.mli. *)

type session_status = Connector_laws.session_status =
  | Session_processing
  | Session_active
  | Session_suspended
  | Session_closed

let session_status_wire = function
  | Session_processing -> "processing"
  | Session_active -> "active"
  | Session_suspended -> "suspended"
  | Session_closed -> "closed"

type task_display_mode =
  | Task_display_plan

let task_display_mode_wire = function
  | Task_display_plan -> "plan"

type task_status = Task_in_progress | Task_complete | Task_error

type task = { id : string; title : string; status : task_status }

type chunk =
  | Markdown_text of string
  | Task_update of task
  | Plan_update of { title : string }

type recipient =
  | Direct_message
  | Channel_member of { user_id : string; team_id : string }

type error =
  | Not_in_streaming_state
  | Stopped_by_user
  | Streaming_mode_mismatch
  | Rate_limited of { retry_after_sec : float option }
  | Server_error of { error : string }
  | Rejected of { error : string; messages : string list }
  | Transport of Slack_rest_client.error

let pp_error fmt = function
  | Not_in_streaming_state ->
    Format.fprintf fmt "slack api: message_not_in_streaming_state"
  | Stopped_by_user -> Format.fprintf fmt "slack api: stopped_by_user"
  | Streaming_mode_mismatch ->
    Format.fprintf fmt "slack api: streaming_mode_mismatch"
  | Rate_limited { retry_after_sec = Some retry_after_sec } ->
    Format.fprintf fmt "slack api: ratelimited, retry after %.0fs" retry_after_sec
  | Rate_limited { retry_after_sec = None } ->
    Format.fprintf fmt "slack api: ratelimited, no Retry-After given"
  | Server_error { error } ->
    Format.fprintf fmt "slack api: %s (Slack may have applied part of the call)"
      error
  | Rejected { error; _ } -> Format.fprintf fmt "slack api: %s" error
  | Transport error -> Slack_rest_client.pp_error fmt error

let keeper_reason = function
  | Rejected { messages; _ } as error ->
    String.concat "\n" (Format.asprintf "%a" pp_error error :: messages)
  | ( Not_in_streaming_state | Stopped_by_user | Streaming_mode_mismatch
    | Rate_limited _ | Server_error _ | Transport _ ) as error ->
    Format.asprintf "%a" pp_error error

let task_status_wire = function
  | Task_in_progress -> "in_progress"
  | Task_complete -> "complete"
  | Task_error -> "error"

let chunk_json = function
  | Markdown_text text ->
    `Assoc [ "type", `String "markdown_text"; "text", `String text ]
  | Task_update { id; title; status } ->
    `Assoc
      [ "type", `String "task_update"
      ; "id", `String id
      ; "title", `String title
      ; "status", `String (task_status_wire status)
      ]
  | Plan_update { title } ->
    `Assoc [ "type", `String "plan_update"; "title", `String title ]

let chunks_field = function
  | [] -> []
  | chunks -> [ "chunks", `List (List.map chunk_json chunks) ]

let recipient_fields = function
  | Direct_message -> []
  | Channel_member { user_id; team_id } ->
    [ "recipient_user_id", `String user_id; "recipient_team_id", `String team_id ]

let classify_refusal ~retry_after_sec ~messages ~outcome = function
  | "message_not_in_streaming_state" -> Not_in_streaming_state
  | "stopped_by_user" -> Stopped_by_user
  | "streaming_mode_mismatch" -> Streaming_mode_mismatch
  | "ratelimited" -> Rate_limited { retry_after_sec }
  | error ->
    (match outcome with
     | Slack_rest_client.May_have_applied -> Server_error { error }
     | Slack_rest_client.Applied_nothing | Slack_rest_client.Refused_request ->
       Rejected { error; messages })

(* [Ok json] is Slack's [ok=true] answer. *)
let parse_response (response : Masc_http_client.response) =
  let retry_after_sec = Slack_rest_client.retry_after_sec response.headers in
  if response.status = Slack_rest_client.http_too_many_requests
  then Error (Rate_limited { retry_after_sec })
  else
    match Slack_rest_client.parse_web_response ~status:response.status ~body:response.body with
    | Ok _ as answer -> answer
    | Error (Slack_rest_client.Slack_api { error; messages; outcome }) ->
      Error (classify_refusal ~retry_after_sec ~messages ~outcome error)
    | Error ((Slack_rest_client.Delivery_withdrawn | Network _ | Http_status _ | Other _) as error) ->
      Error (Transport error)

type rate_limit_wait = Slack_rest_client.rate_limit_wait =
  | Wait_once
  | Return_at_once

let call ?on_post ?authorize ?clock ?(timeout_sec = Slack_rest_client.default_http_timeout_sec) ~wait
    ~token ~meth fields =
  let headers =
    ("Content-Type", "application/json") :: Slack_rest_client.auth_headers ~token
  in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  match
    Slack_rest_client.send ?on_post ?authorize ?clock ~wait ~timeout_sec
      (Slack_web_method.url meth, headers, body)
  with
  | Error error -> Error (Transport error)
  | Ok response -> parse_response response

let task_display_mode_field = function
  | None -> []
  | Some mode -> [ "task_display_mode", `String (task_display_mode_wire mode) ]

let start_fields ~channel_id ~thread_ts ~recipient ?task_display_mode ~chunks () =
  [ "channel", `String channel_id; "thread_ts", `String thread_ts ]
  @ recipient_fields recipient
  @ task_display_mode_field task_display_mode
  @ chunks_field chunks

let start ?on_post ?authorize ?clock ?timeout_sec ~wait ~token ~channel_id ~thread_ts ~recipient
    ?task_display_mode ~chunks () =
  let fields =
    start_fields ~channel_id ~thread_ts ~recipient ?task_display_mode ~chunks ()
  in
  match call ?on_post ?authorize ?clock ?timeout_sec ~wait ~token ~meth:Slack_web_method.Chat_start_stream fields with
  | Error _ as error -> error
  | Ok json ->
    (match Slack_rest_client.message_ts json with
     | Some ts -> Ok ts
     | None ->
       Error
         (Transport
            (Slack_rest_client.Other
               "chat.startStream answered ok=true without the message ts")))

let append ?authorize ?clock ?timeout_sec ~wait ~token ~channel_id ~ts ~chunks () =
  let fields = [ "channel", `String channel_id; "ts", `String ts ] @ chunks_field chunks in
  Result.map ignore
    (call ?authorize ?clock ?timeout_sec ~wait ~token ~meth:Slack_web_method.Chat_append_stream fields)

let stop ?on_post ?authorize ?clock ?timeout_sec ~wait ~token ~channel_id ~ts ~chunks ~blocks
    ~session_status () =
  let blocks_field =
    match blocks with
    | [] -> []
    | blocks -> [ "blocks", `List blocks ]
  in
  let fields =
    [ "channel", `String channel_id
    ; "ts", `String ts
    ; "session_status", `String (session_status_wire session_status)
    ]
    @ chunks_field chunks
    @ blocks_field
  in
  Result.map ignore
    (call ?on_post ?authorize ?clock ?timeout_sec ~wait ~token ~meth:Slack_web_method.Chat_stop_stream fields)

let set_session_status_fields ~channel_id ~thread_ts ?title ~status () =
  let title_field =
    match title with
    | Some value ->
      let trimmed = String.trim value in
      if String.equal trimmed "" then [] else [ "title", `String value ]
    | None -> []
  in
  [ "channel_id", `String channel_id
  ; "thread_ts", `String thread_ts
  ; "status", `String (session_status_wire status)
  ]
  @ title_field

let build_set_session_status_body ~channel_id ~thread_ts ?title ~status () =
  `Assoc (set_session_status_fields ~channel_id ~thread_ts ?title ~status ())

let set_session_status ?authorize ?clock ?timeout_sec ~wait ~token ~channel_id ~thread_ts
    ?title ~status () =
  let fields =
    set_session_status_fields ~channel_id ~thread_ts ?title ~status ()
  in
  Result.map ignore
    (call ?authorize ?clock ?timeout_sec ~wait ~token ~meth:Slack_web_method.Agents_sessions_set_status fields)

let rename_session_fields ~channel_id ~thread_ts ~title =
  [ "channel_id", `String channel_id
  ; "thread_ts", `String thread_ts
  ; "title", `String title
  ]

let rename_session ?authorize ?clock ?timeout_sec ~wait ~token ~channel_id ~thread_ts
    ~title () =
  let fields = rename_session_fields ~channel_id ~thread_ts ~title in
  Result.map ignore
    (call ?authorize ?clock ?timeout_sec ~wait ~token ~meth:Slack_web_method.Agents_sessions_rename fields)

type suggested_prompt =
  { title : string
  ; message : string
  }

let max_suggested_prompts = 4

let normalize_suggested_prompts prompts =
  let rec take_valid remaining acc = function
    | [] -> List.rev acc
    | _ when remaining <= 0 -> List.rev acc
    | { title; message } :: rest ->
      let title = String.trim title in
      let message = String.trim message in
      if String.equal title "" || String.equal message "" then
        take_valid remaining acc rest
      else
        take_valid (remaining - 1) ({ title; message } :: acc) rest
  in
  take_valid max_suggested_prompts [] prompts

let suggested_prompt_json { title; message } =
  `Assoc [ "title", `String title; "message", `String message ]

let set_suggested_prompts_fields ~channel_id ?title ~prompts () =
  let normalized = normalize_suggested_prompts prompts in
  let title_field =
    match title with
    | Some value ->
      let trimmed = String.trim value in
      if String.equal trimmed "" then [] else [ "title", `String trimmed ]
    | None -> []
  in
  [ "channel_id", `String channel_id ]
  @ title_field
  @ [ "prompts", `List (List.map suggested_prompt_json normalized) ]

let set_suggested_prompts ?authorize ?clock ?timeout_sec ~wait ~token ~channel_id ?title
    ~prompts () =
  match normalize_suggested_prompts prompts with
  | [] -> Error (Rejected { error = "empty_prompts"; messages = [] })
  | normalized ->
    let fields =
      set_suggested_prompts_fields ~channel_id ?title ~prompts:normalized ()
    in
    Result.map ignore
      (call ?authorize ?clock ?timeout_sec ~wait ~token
         ~meth:Slack_web_method.Assistant_threads_set_suggested_prompts fields)

type title_source = Opening_message | Rename

(* Both agents.sessions methods accept 200 characters. Never shorten a
   requested rename, including a replay of an approved title. The default
   DM title only needs the prefix that can actually be displayed. *)
let session_title source raw =
  let limit = Slack_limits.session_title_chars in
  let length = String.length raw in
  let buffer = Buffer.create (min length limit) in
  let overflow last_start =
    match source with
    | Rename -> Error (Printf.sprintf "title must be at most %d characters" limit)
    | Opening_message ->
      let prefix = Buffer.sub buffer 0 last_start in
      Ok (String.trim prefix ^ "…")
  in
  let rec scan pos count space last_start =
    if pos >= length then
      if count = 0 then Error "title must not be empty"
      else Ok (Buffer.contents buffer)
    else
      match raw.[pos] with
      | ' ' | '\t' | '\n' | '\r' -> scan (pos + 1) count (count > 0) last_start
      | c when Char.code c < 0x20 || Char.code c = 0x7f ->
        Error "title must not contain control characters"
      | _ ->
        let decoded = String.get_utf_8_uchar raw pos in
        if not (Uchar.utf_decode_is_valid decoded) then Error "title must be valid UTF-8"
        else if count = limit then overflow last_start
        else if space && count + 1 = limit then overflow (Buffer.length buffer)
        else
          let size = Uchar.utf_decode_length decoded in
          let start = Buffer.length buffer in
          if space then Buffer.add_char buffer ' ';
          Buffer.add_substring buffer raw pos size;
          scan (pos + size) (count + if space then 2 else 1) false start
  in
  scan 0 0 false 0

let normalize_session_title raw = session_title Rename raw
let session_title_of_prompt raw = Result.to_option (session_title Opening_message raw)

module For_testing = struct
  let build_start_body ~channel_id ~thread_ts ~recipient ?task_display_mode
      ~chunks () =
    `Assoc
      (start_fields ~channel_id ~thread_ts ~recipient ?task_display_mode ~chunks ())

  let build_rename_session_body ~channel_id ~thread_ts ~title =
    `Assoc (rename_session_fields ~channel_id ~thread_ts ~title)

  let build_set_suggested_prompts_body ~channel_id ?title ~prompts () =
    `Assoc (set_suggested_prompts_fields ~channel_id ?title ~prompts ())
end
