(* See slack_chat_stream.mli. *)

type session_status = Session_processing | Session_active

let session_status_wire = function
  | Session_processing -> "processing"
  | Session_active -> "active"

type task_status = Task_in_progress | Task_complete | Task_error

type task = { id : string; title : string; status : task_status }

type chunk =
  | Markdown_text of string
  | Task_update of task

type recipient =
  | Direct_message
  | Channel_member of { user_id : string; team_id : string }

type error =
  | Not_in_streaming_state
  | Stopped_by_user
  | Streaming_mode_mismatch
  | Rate_limited of { retry_after_sec : float option }
  | Server_error of { error : string }
  | Rejected of { error : string }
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
  | Rejected { error } -> Format.fprintf fmt "slack api: %s" error
  | Transport error -> Slack_rest_client.pp_error fmt error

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

let chunks_field = function
  | [] -> []
  | chunks -> [ "chunks", `List (List.map chunk_json chunks) ]

let recipient_fields = function
  | Direct_message -> []
  | Channel_member { user_id; team_id } ->
    [ "recipient_user_id", `String user_id; "recipient_team_id", `String team_id ]

let http_too_many_requests = 429

let classify_refusal ~retry_after_sec = function
  | "message_not_in_streaming_state" -> Not_in_streaming_state
  | "stopped_by_user" -> Stopped_by_user
  | "streaming_mode_mismatch" -> Streaming_mode_mismatch
  | "ratelimited" -> Rate_limited { retry_after_sec }
  | ("fatal_error" | "internal_error") as error -> Server_error { error }
  | error -> Rejected { error }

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
         Error (classify_refusal ~retry_after_sec error)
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

let start ?clock ?timeout_sec ~wait ~token ~channel_id ~thread_ts ~recipient ~chunks
    () =
  let fields =
    [ "channel", `String channel_id; "thread_ts", `String thread_ts ]
    @ recipient_fields recipient
    @ chunks_field chunks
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
