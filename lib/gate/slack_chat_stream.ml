(* See slack_chat_stream.mli. *)

type session_status =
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

let http_too_many_requests = 429

let classify_refusal ~retry_after_sec ~messages = function
  | "message_not_in_streaming_state" -> Not_in_streaming_state
  | "stopped_by_user" -> Stopped_by_user
  | "streaming_mode_mismatch" -> Streaming_mode_mismatch
  | "ratelimited" -> Rate_limited { retry_after_sec }
  | error ->
    (match Slack_rest_client.refusal_outcome_of_code error with
     | Slack_rest_client.May_have_applied -> Server_error { error }
     | Slack_rest_client.Applied_nothing -> Rejected { error; messages })

(* [Ok json] is Slack's [ok=true] answer. *)
let parse_response (response : Masc_http_client.response) =
  let retry_after_sec = Slack_rest_client.retry_after_sec response.headers in
  if response.status = http_too_many_requests
  then Error (Rate_limited { retry_after_sec })
  else if response.status < 200 || response.status >= 300
  then
    Error
      (Transport
         (Slack_rest_client.Http_status
            { code = response.status; body = response.body }))
  else
    match Gate_rest_json.parse ~context:"slack_chat_stream" response.body with
    | Error message ->
      Error
        (Transport
           (Slack_rest_client.Other
              (Printf.sprintf "response rejected (%s): %s" message response.body)))
    | Ok json ->
      (match
         Gate_rest_json.bool_field "ok" json, Gate_rest_json.string_field "error" json
       with
       | Some true, _ -> Ok json
       | (Some false | None), Some error ->
         Error
           (classify_refusal ~retry_after_sec
              ~messages:(Slack_rest_client.response_messages json) error)
       | (Some false | None), None ->
         Error
           (Transport (Slack_rest_client.Other "ok=false without an error code")))

type rate_limit_wait =
  | Wait_once
  | Return_at_once

let call ?clock ?(timeout_sec = Slack_rest_client.default_http_timeout_sec) ~wait
    ~token ~meth fields =
  let url = "https://slack.com/api/" ^ meth in
  let headers =
    ("Content-Type", "application/json") :: Slack_rest_client.auth_headers ~token
  in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  let send () =
    match
      Masc_http_client.post_response_sync ?clock ~timeout_sec ~url ~headers ~body ()
    with
    | Error message -> Error (Transport (Slack_rest_client.Network message))
    | Ok response -> parse_response response
  in
  match send () with
  | Error (Rate_limited { retry_after_sec = Some retry_after_sec } as limited) ->
    (match wait, clock with
     | Wait_once, Some clock
       when retry_after_sec <= Slack_rest_client.default_http_timeout_sec ->
       (* Slack named the wait and applied nothing, so the same call goes once
          more. *)
       Eio.Time.sleep clock retry_after_sec;
       send ()
     | Wait_once, (Some _ | None) | Return_at_once, (Some _ | None) -> Error limited)
  | ( Ok _
    | Error
        ( Rate_limited { retry_after_sec = None }
        | Not_in_streaming_state | Stopped_by_user | Streaming_mode_mismatch
        | Server_error _ | Rejected _ | Transport _ ) ) as result -> result

let task_display_mode_field = function
  | None -> []
  | Some mode -> [ "task_display_mode", `String (task_display_mode_wire mode) ]

let start_fields ~channel_id ~thread_ts ~recipient ?task_display_mode ~chunks () =
  [ "channel", `String channel_id; "thread_ts", `String thread_ts ]
  @ recipient_fields recipient
  @ task_display_mode_field task_display_mode
  @ chunks_field chunks

let start ?clock ?timeout_sec ~wait ~token ~channel_id ~thread_ts ~recipient
    ?task_display_mode ~chunks () =
  let fields =
    start_fields ~channel_id ~thread_ts ~recipient ?task_display_mode ~chunks ()
  in
  match call ?clock ?timeout_sec ~wait ~token ~meth:"chat.startStream" fields with
  | Error _ as error -> error
  | Ok json ->
    (match Gate_rest_json.string_field "ts" json with
     | Some ts when not (String.equal ts "") -> Ok ts
     | Some _ | None ->
       Error
         (Transport
            (Slack_rest_client.Other
               "chat.startStream answered ok=true without the message ts")))

let append ?clock ?timeout_sec ~wait ~token ~channel_id ~ts ~chunks () =
  let fields = [ "channel", `String channel_id; "ts", `String ts ] @ chunks_field chunks in
  Result.map ignore
    (call ?clock ?timeout_sec ~wait ~token ~meth:"chat.appendStream" fields)

let stop ?clock ?timeout_sec ~wait ~token ~channel_id ~ts ~chunks ~blocks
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
    (call ?clock ?timeout_sec ~wait ~token ~meth:"chat.stopStream" fields)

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

let set_session_status ?clock ?timeout_sec ~wait ~token ~channel_id ~thread_ts
    ?title ~status () =
  let fields =
    set_session_status_fields ~channel_id ~thread_ts ?title ~status ()
  in
  Result.map ignore
    (call ?clock ?timeout_sec ~wait ~token ~meth:"agents.sessions.setStatus" fields)

let rename_session_fields ~channel_id ~thread_ts ~title =
  [ "channel_id", `String channel_id
  ; "thread_ts", `String thread_ts
  ; "title", `String title
  ]

let rename_session ?clock ?timeout_sec ~wait ~token ~channel_id ~thread_ts
    ~title () =
  let fields = rename_session_fields ~channel_id ~thread_ts ~title in
  Result.map ignore
    (call ?clock ?timeout_sec ~wait ~token ~meth:"agents.sessions.rename" fields)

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

let set_suggested_prompts ?clock ?timeout_sec ~wait ~token ~channel_id ?title
    ~prompts () =
  match normalize_suggested_prompts prompts with
  | [] -> Error (Rejected { error = "empty_prompts"; messages = [] })
  | normalized ->
    let fields =
      set_suggested_prompts_fields ~channel_id ?title ~prompts:normalized ()
    in
    Result.map ignore
      (call ?clock ?timeout_sec ~wait ~token
         ~meth:"assistant.threads.setSuggestedPrompts" fields)

let session_title_max_codepoints = 80

let truncate_utf8_codepoints text max_codepoints =
  let len = String.length text in
  let rec scan byte_idx count =
    if byte_idx >= len then text
    else if count >= max_codepoints then String.sub text 0 byte_idx
    else
      let dec = String.get_utf_8_uchar text byte_idx in
      let step = max 1 (Uchar.utf_decode_length dec) in
      scan (byte_idx + step) (count + 1)
  in
  scan 0 0

let session_title_of_prompt text =
  let buf = Buffer.create (min (String.length text) 128) in
  let in_space = ref true in
  String.iter
    (fun ch ->
       match ch with
       | ' ' | '\t' | '\n' | '\r' ->
         if not !in_space then (
           Buffer.add_char buf ' ';
           in_space := true)
       | _ ->
         Buffer.add_char buf ch;
         in_space := false)
    text;
  let normalized = String.trim (Buffer.contents buf) in
  if String.equal normalized "" then None
  else
    let title = truncate_utf8_codepoints normalized session_title_max_codepoints in
    if String.length title < String.length normalized then
      let prefix =
        truncate_utf8_codepoints normalized (session_title_max_codepoints - 1)
      in
      Some (String.trim prefix ^ "…")
    else Some title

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
