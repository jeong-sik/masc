(** Keeper_chat_slack — Slack delivery adapter for keeper chat events. *)

type error =
  | Network of string
  | Http_status of { code : int; body : string }
  | Slack_api of { error : string }
  | Other of string

let pp_error fmt = function
  | Network msg -> Format.fprintf fmt "Network: %s" msg
  | Http_status { code; body } ->
      Format.fprintf fmt "HTTP %d: %s" code body
  | Slack_api { error } ->
      Format.fprintf fmt "Slack API error: %s" error
  | Other msg -> Format.fprintf fmt "Other: %s" msg

let effect_disposition = function
  | Slack_api _ -> Tool_result.Proven_pre_effect
  | Network _ | Http_status _ -> Tool_result.Effect_outcome_unknown
  | Other _ ->
    (* [Other] carries two facts the wire type does not separate: a
       non-JSON response (nothing proven) and [ok=true] with no [ts]
       (the message was posted). Reporting the weaker
       [Effect_outcome_unknown] is sound for both — it only ever
       withholds correction, never permits a retry of a committed send.
       Separating them belongs with a split of the [Other] constructor in
       {!Slack_rest_client}. *)
    Tool_result.Effect_outcome_unknown
;;

let slack_message_limit = 4000
let slack_max_blocks = 50
let slack_block_text_limit = 3000
let slack_markdown_limit = 12_000
let min_edit_interval_s = Slack_rest_client.streaming_update_min_interval_sec

let redact content = Observability_redact.redact_text content

let split_at_codepoint s ~limit =
  let len = String.length s in
  if limit <= 0 || len = 0 then ("", s)
  else
    let rec walk pos count =
      if pos >= len then (s, "")
      else if count >= limit then
        (String.sub s 0 pos, String.sub s pos (len - pos))
      else
        let dec = String.get_utf_8_uchar s pos in
        let step = max 1 (Uchar.utf_decode_length dec) in
        let step = min step (len - pos) in
        walk (pos + step) (count + 1)
    in
    walk 0 0

let truncate_to_limit s limit = fst (split_at_codepoint s ~limit)

let is_ascii_space = function
  | ' ' | '\n' | '\r' | '\t' -> true
  | _ -> false

let stable_stream_prefix content =
  let len = String.length content in
  let rec find index =
    if index < 0 then 0
    else if is_ascii_space content.[index] then index + 1
    else find (index - 1)
  in
  let stable_len = find (len - 1) in
  if stable_len = 0 then "" else String.sub content 0 stable_len

let escape_mrkdwn_text s =
  let buf = Buffer.create (String.length s) in
  String.iter
    (function
      | '&' -> Buffer.add_string buf "&amp;"
      | '<' -> Buffer.add_string buf "&lt;"
      | '>' -> Buffer.add_string buf "&gt;"
      | c -> Buffer.add_char buf c)
    s;
  Buffer.contents buf

let stream_content content =
  content
  |> stable_stream_prefix
  |> redact
  |> escape_mrkdwn_text
  |> fun value -> truncate_to_limit value slack_message_limit

let final_stream_content content =
  content
  |> redact
  |> escape_mrkdwn_text
  |> fun value -> truncate_to_limit value slack_message_limit

let truncate_block_text s = truncate_to_limit s slack_block_text_limit

let redacted_http_url_opt url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun reason ->
      Log.Keeper.warn
        "keeper_chat_slack: dropped non-http(s) chat block URL reason=%s"
        (Keeper_chat_blocks.dropped_http_url_reason_to_string reason))
    url

(* Same rule as the Discord adapter, reached the same way: resolve first, then
   fold. This file used to strip one trailing slash off the argument and leave
   the env value alone, so the same server produced a different link depending
   on which branch ran (#30476). *)
let public_voice_audio_url ?base_url token =
  let base =
    match base_url with
    | Some b -> b
    | None -> Env_config_core.masc_http_base_url ()
  in
  Host_address.normalize_loopback_base_url base
  ^ Voice_bridge_core.voice_audio_path token

(* ── Rich block builders ─────────────────────────────────────────── *)

let link_block_json ~url ~title ~description =
  let url = escape_mrkdwn_text url in
  let title = redact title |> escape_mrkdwn_text in
  let desc =
    match description with
    | None -> ""
    | Some d -> "\n" ^ (redact d |> escape_mrkdwn_text)
  in
  let text =
    Printf.sprintf "*<%s|%s>*%s" url title desc |> truncate_block_text
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String text) ])
    ]

let image_block_json ~url ~caption =
  let alt_text =
    match caption with
    | Some caption -> redact caption
    | None -> ""
  in
  `Assoc
    [ ("type", `String "image")
    ; ("image_url", `String url)
    ; ("alt_text", `String alt_text)
    ]

let audio_block_json ~base_url ~token ~message_text =
  let url = public_voice_audio_url ?base_url token |> escape_mrkdwn_text in
  let message_text = redact message_text |> escape_mrkdwn_text in
  let text =
    Printf.sprintf "🎙 <%s|Voice message> (%s)" url message_text
    |> truncate_block_text
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String text) ])
    ]

let code_block_json ~source ~caption =
  let language = Option.value caption ~default:"code" in
  let body =
    Printf.sprintf "```%s\n%s\n```" (redact language) (redact source)
    |> truncate_block_text
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String body) ])
    ]

let mermaid_block_json ~source =
  let body = Printf.sprintf "```mermaid\n%s\n```" (redact source) |> truncate_block_text in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String body) ])
    ]

let status_block_json ({ Keeper_chat_blocks.kind } : Keeper_chat_blocks.status_block) =
  let body =
    Keeper_chat_blocks.status_kind_connector_text kind
    |> redact
    |> escape_mrkdwn_text
    |> truncate_block_text
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String body) ])
    ]

let escape_markdown_mentions text =
  let length = String.length text in
  let buffer = Buffer.create length in
  let rec copy index =
    if index < length then
      if
        text.[index] = '<'
        && index + 1 < length
        && (text.[index + 1] = '@' || text.[index + 1] = '!')
      then (
        Buffer.add_string buffer "&lt;";
        copy (index + 1)
      ) else (
        Buffer.add_char buffer text.[index];
        copy (index + 1)
      )
  in
  copy 0;
  Buffer.contents buffer

let markdown_block_json text =
  let text =
    redact text
    |> escape_markdown_mentions
    |> fun value -> truncate_to_limit value slack_markdown_limit
  in
  `Assoc [ "type", `String "markdown"; "text", `String text ]

let mention_block_json user_ids =
  let text =
    user_ids
    |> List.map (Printf.sprintf "<@%s>")
    |> String.concat " "
  in
  `Assoc
    [ "type", `String "section"
    ; "text", `Assoc [ "type", `String "mrkdwn"; "text", `String text ]
    ]

(* ── Content → Slack blocks ──────────────────────────────────────── *)

let slack_block_of_chat_block = function
  | Keeper_chat_blocks.Image { src; cap; mime_type = _ } ->
      Option.map
        (fun url -> image_block_json ~url ~caption:cap)
        (redacted_http_url_opt src)
  | Keeper_chat_blocks.Link { url; title; meta = _ } ->
      Option.map
        (fun url -> link_block_json ~url ~title ~description:None)
        (redacted_http_url_opt url)
  | Keeper_chat_blocks.Code { cap; html; source } ->
    let source =
      match source with
      | Some source -> source
      | None -> html
    in
    if String.trim source = "" then None else Some (code_block_json ~source ~caption:cap)
  | Keeper_chat_blocks.Mermaid { source; caption = _ } -> Some (mermaid_block_json ~source)
  | Keeper_chat_blocks.Text _
  | Keeper_chat_blocks.Heading _
  | Keeper_chat_blocks.Unordered_list _
  | Keeper_chat_blocks.Callout _
  | Keeper_chat_blocks.Table _
  | Keeper_chat_blocks.Chart _
  | Keeper_chat_blocks.Svg _
  | Keeper_chat_blocks.Voice _
  | Keeper_chat_blocks.Attach _
  | Keeper_chat_blocks.Fusion _
  | Keeper_chat_blocks.Status _
  | Keeper_chat_blocks.Trace _
  | Keeper_chat_blocks.Thinking _ -> None

let content_blocks_of_text text =
  if String.trim text = "" then []
  else
    let media_blocks =
      text
      |> Keeper_chat_blocks.parse_text_to_blocks
      |> List.filter_map (function
        | Keeper_chat_blocks.Image _ as block -> slack_block_of_chat_block block
        | Keeper_chat_blocks.Text _
        | Keeper_chat_blocks.Heading _
        | Keeper_chat_blocks.Unordered_list _
        | Keeper_chat_blocks.Callout _
        | Keeper_chat_blocks.Table _
        | Keeper_chat_blocks.Code _
        | Keeper_chat_blocks.Mermaid _
        | Keeper_chat_blocks.Chart _
        | Keeper_chat_blocks.Svg _
        | Keeper_chat_blocks.Voice _
        | Keeper_chat_blocks.Attach _
        | Keeper_chat_blocks.Link _
        | Keeper_chat_blocks.Fusion _
        | Keeper_chat_blocks.Status _
        | Keeper_chat_blocks.Trace _
        | Keeper_chat_blocks.Thinking _ -> None)
    in
    markdown_block_json text :: media_blocks

let message_blocks_of_text ~mention_user_ids text =
  let mention_blocks =
    match mention_user_ids with
    | [] -> []
    | user_ids -> [ mention_block_json user_ids ]
  in
  mention_blocks @ content_blocks_of_text text

let final_message_blocks ~content ~event_blocks =
  content_blocks_of_text content @ event_blocks

(* ── HTTP delivery ───────────────────────────────────────────────── *)

let omitted_blocks_notice omitted =
  let text =
    Printf.sprintf
      ":warning: %d Slack block(s) omitted because Slack allows at most %d \
       blocks per message."
      omitted slack_max_blocks
  in
  `Assoc
    [ ("type", `String "section")
    ; ("text", `Assoc [ ("type", `String "mrkdwn"); ("text", `String text) ])
    ]

let rec take n xs =
  if n <= 0 then []
  else
    match xs with
    | [] -> []
    | x :: rest -> x :: take (n - 1) rest

let limit_blocks_for_slack blocks =
  let count = List.length blocks in
  if count <= slack_max_blocks then blocks
  else
    let keep = max 0 (slack_max_blocks - 1) in
    take keep blocks @ [ omitted_blocks_notice (count - keep) ]

let build_message_body ~channel ~content ~blocks ?thread_ts () =
  let fields = [ ("channel", `String channel); ("text", `String content) ] in
  let fields =
    match blocks with
    | [] -> fields
    | _ -> fields @ [ ("blocks", `List blocks) ]
  in
  let fields =
    match thread_ts with
    | None -> fields
    | Some thread_ts -> fields @ [ "thread_ts", `String thread_ts ]
  in
  `Assoc fields |> Yojson.Safe.to_string

let build_update_message_body ~channel ~message_id ~content ~blocks =
  let fields =
    [ "channel", `String channel
    ; "ts", `String message_id
    ; "text", `String content
    ]
  in
  let fields =
    match blocks with
    | [] -> fields
    | _ -> fields @ [ "blocks", `List blocks ]
  in
  `Assoc fields |> Yojson.Safe.to_string

type session_status = Session_processing | Session_active

let session_status_wire = function
  | Session_processing -> "processing"
  | Session_active -> "active"

(* [thread_ts] is required in a DM as well as in a channel: without it Slack
   answers [thread_ts_required] (RFC a-slack-app-is-one-keepers-agent §6). *)
let build_session_status_body ~channel ~thread_ts ~status =
  `Assoc
    [ "channel_id", `String channel
    ; "thread_ts", `String thread_ts
    ; "status", `String (session_status_wire status)
    ]
  |> Yojson.Safe.to_string

let set_session_status ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel ~thread_ts ~status () =
  let body = build_session_status_body ~channel ~thread_ts ~status in
  match
    Masc_http_client.post_sync ?clock ~timeout_sec
      ~url:"https://slack.com/api/agents.sessions.setStatus"
      ~headers:
        [ "Authorization", "Bearer " ^ token
        ; "Content-Type", "application/json"
        ]
      ~body ()
  with
  | Error err -> Error (Network err)
  | Ok (code, response_body) when code < 200 || code >= 300 ->
      Error (Http_status { code; body = response_body })
  | Ok (_, response_body) ->
      (try
         let json = Yojson.Safe.from_string response_body in
         match Json_util.get_bool json "ok" with
         | Some true -> Ok ()
         | Some false ->
             (match Json_util.get_string json "error" with
              | Some error -> Error (Slack_api { error })
              | None -> Error (Other "Slack setStatus returned ok=false"))
         | None -> Error (Other "Slack setStatus response is missing ok")
       with
       | Yojson.Json_error msg ->
           Error (Other ("Slack setStatus JSON parse error: " ^ msg)))

let send_message_with_blocks ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ?thread_ts ?(mention_user_ids = []) ~token ~channel ~content ~blocks () =
  let fallback_content =
    redact content |> escape_mrkdwn_text |> fun s ->
    truncate_to_limit s slack_message_limit
  in
  let content =
    match mention_user_ids with
    | [] -> fallback_content
    | user_ids ->
      let mentions =
        user_ids |> List.map (Printf.sprintf "<@%s>") |> String.concat " "
      in
      truncate_to_limit (mentions ^ "\n" ^ fallback_content) slack_message_limit
  in
  let blocks = limit_blocks_for_slack blocks in
  let body_json = build_message_body ~channel ~content ~blocks ?thread_ts () in
  match
    Masc_http_client.post_sync ?clock ~timeout_sec
      ~url:"https://slack.com/api/chat.postMessage"
      ~headers:
        [ ("Authorization", "Bearer " ^ token)
        ; ("Content-Type", "application/json")
        ]
      ~body:body_json ()
  with
  | Error err ->
      Log.Keeper.warn "keeper_chat_slack: post failed: %s" err;
      Error (Network err)
  | Ok (code, response_body) ->
      if code < 200 || code >= 300 then (
        Log.Keeper.warn "keeper_chat_slack: HTTP %d: %s" code response_body;
        Error (Http_status { code; body = response_body }))
      else
        try
          let json = Yojson.Safe.from_string response_body in
          match Json_util.get_bool json "ok" with
          | Some true -> Ok ()
          | Some false -> (
              match Json_util.get_string json "error" with
              | Some err ->
                  Log.Keeper.warn "keeper_chat_slack: Slack API error: %s" err;
                  Error (Slack_api { error = err })
              | None ->
                  Log.Keeper.warn "keeper_chat_slack: Slack ok=false";
                  Error (Other "Slack ok=false"))
          | None ->
              Log.Keeper.warn "keeper_chat_slack: missing ok in response";
              Error (Other "missing ok in response")
        with
        | Yojson.Json_error msg ->
            Log.Keeper.warn "keeper_chat_slack: JSON parse error: %s" msg;
            Error (Other ("JSON parse error: " ^ msg))

let send_message ?clock ?timeout_sec ?thread_ts ~token ~channel ~content () =
  send_message_with_blocks ?clock ?timeout_sec ?thread_ts
    ~token ~channel ~content ~blocks:[] ()

let error_of_slack_rest = function
  | Slack_rest_client.Network message -> Network message
  | Slack_rest_client.Http_status { code; body } -> Http_status { code; body }
  | Slack_rest_client.Slack_api { error } -> Slack_api { error }
  | Slack_rest_client.Other message -> Other message

let edit_message_with_blocks ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel ~message_id ~content ~blocks () =
  let content = final_stream_content content in
  let blocks = limit_blocks_for_slack blocks in
  let body = build_update_message_body ~channel ~message_id ~content ~blocks in
  match
    Masc_http_client.post_sync ?clock ~timeout_sec
      ~url:"https://slack.com/api/chat.update"
      ~headers:
        [ "Authorization", "Bearer " ^ token
        ; "Content-Type", "application/json"
        ]
      ~body ()
  with
  | Error error -> Error (Network error)
  | Ok (code, response_body) when code < 200 || code >= 300 ->
    Error (Http_status { code; body = response_body })
  | Ok (_, response_body) ->
    (try
       let json = Yojson.Safe.from_string response_body in
       match Json_util.get_bool json "ok" with
       | Some true -> Ok ()
       | Some false ->
         (match Json_util.get_string json "error" with
          | Some error -> Error (Slack_api { error })
          | None -> Error (Other "Slack chat.update returned ok=false"))
       | None -> Error (Other "Slack chat.update response is missing ok")
     with
     | Yojson.Json_error message ->
       Error (Other ("Slack chat.update JSON parse error: " ^ message)))

let delete_message ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel ~message_id () =
  let body =
    `Assoc [ "channel", `String channel; "ts", `String message_id ]
    |> Yojson.Safe.to_string
  in
  match
    Masc_http_client.post_sync ?clock ~timeout_sec
      ~url:"https://slack.com/api/chat.delete"
      ~headers:
        [ "Authorization", "Bearer " ^ token
        ; "Content-Type", "application/json"
        ]
      ~body ()
  with
  | Error error -> Error (Network error)
  | Ok (code, response_body) when code < 200 || code >= 300 ->
    Error (Http_status { code; body = response_body })
  | Ok (_, response_body) ->
    (try
       let json = Yojson.Safe.from_string response_body in
       match Json_util.get_bool json "ok" with
       | Some true -> Ok ()
       | Some false ->
         (match Json_util.get_string json "error" with
          | Some error -> Error (Slack_api { error })
          | None -> Error (Other "Slack chat.delete returned ok=false"))
       | None -> Error (Other "Slack chat.delete response is missing ok")
     with
     | Yojson.Json_error message ->
       Error (Other ("Slack chat.delete JSON parse error: " ^ message)))

(* The live draft carries the preview's stable text with the tool trail
   under it, like the Discord draft (keeper_chat_discord.ml). When the two
   pass Slack's limit only the text gives way, so the trail's fence stays
   whole. The draft never holds only narration once a tool call starts. *)
let live_content ~preview ~trail =
  let text = stream_content preview in
  match trail with
  | None -> text
  | Some block ->
    let block = final_stream_content block in
    let room = slack_message_limit - String_util.utf8_length block - 1 in
    (match truncate_to_limit text room with
     | "" -> block
     | text -> text ^ "\n" ^ block)

(* ── Adapter loop ────────────────────────────────────────────────── *)

let add_block acc block = block :: acc

type streaming_transport =
  { post_stream : content:string -> (string, error) result
  ; edit_stream : message_id:string -> content:string -> (unit, error) result
  ; edit_blocks :
      message_id:string ->
      content:string ->
      blocks:Yojson.Safe.t list ->
      (unit, error) result
  ; delete_stream : message_id:string -> (unit, error) result
  }

let adapter_loop_with_transport
    ~(events : Keeper_chat_events.t)
    ?streaming_transport
    (* NDT-OK: wall time only paces external Slack edits; tests inject [now]. *)
    ?(now = Unix.gettimeofday)
    ?(sleep = fun _ -> ())
    ~(send_plain : content:string -> (unit, error) result)
    ~(send_blocks :
       content:string -> blocks:Yojson.Safe.t list -> (unit, error) result)
    ?set_activity_status
    ?base_url
    ?(on_send_result = fun _ -> ()) () =
  let tool_trail = ref (Keeper_chat_tool_trail.create ()) in
  (* Reply_details said an external effect settled the turn: the effect
     delivered it, so the links, images and audio the turn produced stay out
     of this channel too. *)
  let settled_by_effect = ref false in
  let activity_error_logged = ref false in
  let last_activity_status = ref None in
  let update_activity status =
    if !last_activity_status <> Some status then begin
      last_activity_status := Some status;
      match set_activity_status with
      | None -> ()
      | Some set_status ->
          (match set_status ~status with
           | Ok () -> ()
           | Error error when not !activity_error_logged ->
               activity_error_logged := true;
               Log.Keeper.warn
                 "keeper_chat_slack: agent session status update failed: %s"
                 (Format.asprintf "%a" pp_error error)
           | Error _ -> ())
    end
  in
  (* The session stays [processing], and its stop button shown, until the
     turn ends: Slack does not end it when a reply arrives. [setStatus]
     creates a session it does not find, so only a turn that set
     [processing] sets [active]. *)
  let end_activity () =
    match !last_activity_status with
    | Some Session_processing -> update_activity Session_active
    | Some Session_active | None -> ()
  in
  let pace_edit last_edit_time =
    let remaining = min_edit_interval_s -. (now () -. last_edit_time) in
    if remaining > 0.0 then sleep remaining
  in
  (* [held_narration]: what Slack holds for the draft includes preview text,
     so a tool call start has narration to take out. *)
  let rec loop ~draft ~acc_blocks ~run_id_opt ~message_id
      ~last_edit_time ~last_edited_text ~held_narration ~post_attempts_left
      ~ownership =
    let continue ?(draft = draft) ?(acc_blocks = acc_blocks)
        ?(run_id_opt = run_id_opt) ?(message_id = message_id)
        ?(last_edit_time = last_edit_time)
        ?(last_edited_text = last_edited_text)
        ?(held_narration = held_narration)
        ?(post_attempts_left = post_attempts_left)
        ?(ownership = ownership) () =
      loop ~draft ~acc_blocks ~run_id_opt ~message_id ~last_edit_time
        ~last_edited_text ~held_narration ~post_attempts_left ~ownership
    in
    (* Bring the Slack draft in line with [draft]'s preview and the trail.
       The draft is posted only once the preview holds stable text, so a turn
       that only calls tools posts nothing. Edits are paced by
       [min_edit_interval_s]; [~wait_for_turn:true] waits out the interval
       instead of skipping, for the edit that takes narration out when its
       tool call starts. *)
    let show ?(wait_for_turn = false) ?(acc_blocks = acc_blocks) ~ownership
        ~draft () =
      let preview = Keeper_chat_reply_draft.preview draft in
      let shows_preview = String.length (stable_stream_prefix preview) > 0 in
      let content =
        live_content ~preview ~trail:(Keeper_chat_tool_trail.fenced !tool_trail)
      in
      match streaming_transport, message_id with
      | None, _ -> continue ~acc_blocks ~ownership ~draft ()
      | Some _, None when String.length (stable_stream_prefix preview) = 0 ->
        continue ~acc_blocks ~ownership ~draft ()
      | Some { post_stream; _ }, None when post_attempts_left > 0 ->
        (match post_stream ~content with
         | Ok created_id ->
           continue ~acc_blocks ~ownership ~draft ~message_id:(Some created_id)
             ~last_edit_time:(now ()) ~last_edited_text:content
             ~held_narration:true ()
         | Error error ->
           (* A failed POST may still have landed server-side (network
              error after send, or ok=true with a missing ts), and Slack
              offers no idempotency key for chat.postMessage. One bounded
              retry, then this turn degrades to log-only streaming rather
              than risk a duplicate channel message; Run_finished still
              delivers the reply as a fresh message. *)
           Log.Keeper.warn
             "keeper_chat_slack: streaming POST failed: %s"
             (Format.asprintf "%a" pp_error error);
           continue ~acc_blocks ~ownership ~draft
             ~post_attempts_left:(post_attempts_left - 1) ())
      | Some _, None ->
        (* The POST retry budget is spent; skip live edits until the final
           send. *)
        continue ~acc_blocks ~ownership ~draft ()
      | Some { edit_stream; _ }, Some message_id ->
        let elapsed = now () -. last_edit_time in
        if String.length content = 0
           || String.equal content last_edited_text
           || ((not wait_for_turn) && elapsed < min_edit_interval_s)
        then continue ~acc_blocks ~ownership ~draft ()
        else begin
          if wait_for_turn then pace_edit last_edit_time;
          match edit_stream ~message_id ~content with
          | Ok () ->
            continue ~acc_blocks ~ownership ~draft ~last_edit_time:(now ())
              ~last_edited_text:content ~held_narration:shows_preview ()
          | Error error ->
            Log.Keeper.warn
              "keeper_chat_slack: streaming PATCH failed (message_id=%s): %s"
              message_id
              (Format.asprintf "%a" pp_error error);
            (* A failed edit consumed the rate budget just like a
               successful one; leaving last_edit_time stale let every
               incoming token retry immediately, deepening a 429 window.
               Retry-After is unavailable here (the HTTP client discards
               response headers), so re-arming the plain interval is the
               honest bound. *)
            continue ~acc_blocks ~ownership ~draft ~last_edit_time:(now ()) ()
        end
    in
    (* The open response turned into a tool call: its text was narration and
       leaves the draft now, not after the tool has run. When Slack holds
       narration, that edit waits out the interval instead of being skipped;
       otherwise the call is paced like any other edit. A native tool adds no
       trail row, and Slack refuses an empty text, so after a native tool
       start with no trail the narration stays until the next response or
       Run_finished replaces it. *)
    let take_out_narration ~ownership ~draft =
      show ~wait_for_turn:held_narration ~ownership
        ~draft:(Keeper_chat_reply_draft.tool_call_started draft) ()
    in
    match Keeper_chat_events.subscribe events with
    | Keeper_chat_events.Closed ->
        (* The turn closed the bus before any terminal event: there is no
           reply to deliver, so a draft holding its preview goes away, and the
           turn layer is waiting on this result. The settlement names the
           missing terminal whatever the cleanup returns; a failed cleanup is
           logged. *)
        (match streaming_transport, message_id with
         | Some { delete_stream; _ }, Some draft_id ->
           (match delete_stream ~message_id:draft_id with
            | Ok () -> ()
            | Error error ->
              Log.Keeper.warn
                "keeper_chat_slack: draft cleanup after a closed bus failed \
                 (message_id=%s): %s"
                draft_id
                (Format.asprintf "%a" pp_error error))
         | None, _ | Some _, None -> ());
        on_send_result
          (Error (Other "Keeper turn closed its event bus without a terminal event"));
        end_activity ()
    | Keeper_chat_events.Next event ->
    (* The internal bus retains private diagnostics. Project errors before
       formatting anything that can reach a channel or an accepted reply. *)
    let event = Keeper_chat_events.public_content ~redact_text:Fun.id event in
    (* The trail keeps tool events so the delivered reply can name the work.
       See keeper_chat_tool_trail.mli. *)
    Keeper_chat_tool_trail.on_event !tool_trail event;
    match event with
    | Text_delta {text; response} ->
        (match Keeper_chat_response_ownership.admit ownership response with
         | Keeper_chat_response_ownership.Stale -> continue ~ownership ()
         | Admitted ownership | Server_written ownership ->
           show ~ownership
             ~draft:(Keeper_chat_reply_draft.append_text draft ~response text)
             ())
    | Text_message_end ->
        (* The reply is settled once, at Run_finished, from Reply_details. *)
        continue ()
    | Reply_details details ->
        (settled_by_effect :=
           match details.turn_outcome with
           | Keeper_turn_outcome.Terminal_effect_settled -> true
           | Keeper_turn_outcome.Visible_reply
           | Keeper_turn_outcome.No_visible_reply
           | Keeper_turn_outcome.Continuation_checkpoint
           | Keeper_turn_outcome.Input_restart
           | Keeper_turn_outcome.Awaiting_gate_approval -> false);
        continue ~draft:(Keeper_chat_reply_draft.settle draft details) ()
    | Run_finished { run_id = _ } ->
        begin
          let deliver ~text ~event_blocks =
            let blocks = final_message_blocks ~content:text ~event_blocks in
            match streaming_transport, message_id with
            | Some { edit_blocks; _ }, Some message_id ->
              let final_content = final_stream_content text in
              if final_content = last_edited_text && blocks = []
              then Ok ()
              else begin
                pace_edit last_edit_time;
                edit_blocks ~message_id ~content:text ~blocks
              end
            | None, _ | Some _, None -> send_blocks ~content:text ~blocks
          in
          let event_blocks = List.rev acc_blocks in
          let result =
            match Keeper_chat_reply_draft.final draft with
            | Some (Keeper_chat_blocks.Connector_text reply) ->
              deliver
                ~text:(Keeper_chat_tool_trail.append_to !tool_trail ~text:reply)
                ~event_blocks
            | Some (Keeper_chat_blocks.Connector_status status) ->
              (* The status stands in for the turn's text as a block of its
                 own, under the trail of the work the turn did. *)
              deliver
                ~text:(Option.value ~default:"" (Keeper_chat_tool_trail.fenced !tool_trail))
                ~event_blocks:(event_blocks @ [ status_block_json status ])
            | Some Keeper_chat_blocks.Connector_no_visible_reply | None ->
              (match !settled_by_effect, event_blocks with
               | false, _ :: _ ->
                 (* Links, images and audio the turn produced still go out,
                    as Discord sends them when they arrive. *)
                 deliver ~text:"" ~event_blocks
               | true, _ | false, [] ->
                 (* The turn left no answer here: an external effect
                    delivered it, the Keeper chose silence, or the run ended
                    without one. A draft holding narration goes away. *)
                 (match streaming_transport, message_id with
                  | Some { delete_stream; _ }, Some draft_id ->
                    delete_stream ~message_id:draft_id
                  | None, _ | Some _, None -> Ok ()))
          in
          on_send_result result
        end;
        end_activity ();
        Keeper_chat_events.reader_gone events
    | External_effect_completed _ ->
        (* Reply_details names what the run delivers. A settled effect left
           nothing for this channel; a checkpoint that also posted still
           leaves its status here. *)
        continue ()
    | Event_error { message } ->
        let content = Keeper_chat_run_signal.failure_notice message in
        let result =
          match streaming_transport, message_id with
          | Some { edit_stream; _ }, Some message_id ->
            pace_edit last_edit_time;
            edit_stream ~message_id ~content:(final_stream_content content)
          | _ -> send_plain ~content
        in
        on_send_result result;
        end_activity ();
        Keeper_chat_events.reader_gone events
    | Run_started { run_id; thread_id = _ } ->
        (match streaming_transport, message_id with
         | Some { delete_stream; _ }, Some prior_message_id ->
           (match delete_stream ~message_id:prior_message_id with
            | Ok () -> ()
            | Error error ->
              Log.Keeper.warn
                "keeper_chat_slack: stale stream cleanup failed (message_id=%s): %s"
                prior_message_id
                (Format.asprintf "%a" pp_error error))
         | _ -> ());
        settled_by_effect := false;
        update_activity Session_processing;
        (* A new run's work is its own; the previous run's trail went out with
           the previous run's reply. *)
        tool_trail := Keeper_chat_tool_trail.create ();
        loop ~draft:Keeper_chat_reply_draft.empty ~acc_blocks:[]
          ~run_id_opt:(Some run_id)
          ~message_id:None ~last_edit_time:0.0 ~last_edited_text:""
          ~held_narration:false ~post_attempts_left:2
          ~ownership:(Keeper_chat_response_ownership.create ())
    | Agent_core_runtime_attempt_started _ ->
        (* The interrupted attempt's text leaves the screen now, by the same
           rule as a tool call start, rather than when the next attempt
           first writes or calls a tool. *)
        let ownership = Keeper_chat_response_ownership.retire_attempt ownership in
        show ~wait_for_turn:held_narration ~acc_blocks:[] ~ownership
          ~draft:(Keeper_chat_reply_draft.attempt_restarted draft) ()
    | Provider_retry_observed _ -> continue ()
    | Text_message_start { message_id = _; role = _ } ->
        continue ()
    | Batch_bound _
    | Continuation_checkpoint _
    | Agent_core_stream_connected
    | Agent_core_stream_message_start _
    | Agent_core_stream_message_delta _
    | Agent_core_stream_message_stop _
    | Agent_core_stream_ping
    | Agent_core_content_block_start _
    | Model_content_activity _
    | Agent_core_content_block_stop _
    | (Agent_core_thinking_delta _ | Agent_core_thinking_snapshot _)
    | Agent_core_thinking_signature_delta _ ->
        continue ()
    | Agent_core_media_delta { media_type; media_ref; _ } ->
        (match Keeper_chat_media_store.category_of_media_type media_type with
         | Keeper_chat_media_store.Image ->
           let url =
             if String.starts_with ~prefix:"/" media_ref
             then
               match base_url with
               | Some base when String.trim base <> "" ->
                 String.trim base ^ media_ref
               | Some _ | None -> media_ref
             else media_ref
           in
           let block = image_block_json ~url ~caption:None in
           continue ~acc_blocks:(add_block acc_blocks block) ()
         | Keeper_chat_media_store.Audio
         | Keeper_chat_media_store.Midi
         | Keeper_chat_media_store.Document
         | Keeper_chat_media_store.Other -> continue ())
    | Agent_core_stream_protocol_error error ->
        (* This is an interim diagnostic, not the terminal queued-message
           delivery receipt. Reporting it through [on_send_result] could let a
           successful diagnostic mask a later final-send failure. *)
        (match
           send_plain
             ~content:
               ("Keeper stream protocol: "
                ^ Keeper_chat_events.stream_protocol_error_summary error)
         with
         | Ok () -> ()
         | Error error ->
           Log.Keeper.warn
             "keeper_chat_slack: protocol diagnostic delivery failed: %s"
             (Format.asprintf "%a" pp_error error));
        continue ()
    | Tool_call_start _ | Native_tool_start _ ->
        take_out_narration ~ownership ~draft
    | Tool_call_admitted _ | Tool_call_args _ | Tool_call_args_snapshot _
    | Tool_call_end _ ->
        (* The trail row gains its name and subject as these arrive. *)
        show ~ownership ~draft ()
    (* An approval prompt has no operator on a connector channel: nobody is
       sitting there to answer y/n, and posting the question would ask a room
       to decide something it cannot. Approval is offered on the operator's
       own surface, so this never arrives here -- it is spelled out rather
       than left to a catch-all so a future surface has to make the same
       decision deliberately. *)
    | Native_tool_progress _
    | Native_tool_end _
    | Tool_approval_requested _ | Tool_approval_settled _
    | Tool_result_ready _ | Tool_transcript_committed _ ->
        continue ()
    | Link_block { url; title; description; image = _ } ->
        let block = link_block_json ~url ~title ~description in
        continue ~acc_blocks:(add_block acc_blocks block) ()
    | Attachment_emitted _ ->
        continue ()
    | Image_block { url; caption } ->
        let block = image_block_json ~url ~caption in
        continue ~acc_blocks:(add_block acc_blocks block) ()
    | Status_block { kind = _ } ->
        (* The server sends a status block only after Reply_details with the
           same outcome, and Run_finished delivers that outcome's status from
           {!Keeper_chat_blocks.connector_projection}. *)
        continue ()
    | Audio_block { token; mime = _; message_text; duration_sec = _ } ->
        let block = audio_block_json ~base_url ~token ~message_text in
        continue ~acc_blocks:(add_block acc_blocks block) ()
    | Tool_context_block _ ->
        continue ()
  in
  (* An interrupted turn -- the session's stop button, a dashboard stop, a
     Steer -- fails the switch this fiber runs on, so it leaves mid-wait
     without a terminal event. Slack does not move a session out of
     [processing] by itself, so the way out sets [active], shielded from the
     cancellation that is ending the fiber. *)
  match
    loop ~draft:Keeper_chat_reply_draft.empty ~acc_blocks:[] ~run_id_opt:None
      ~message_id:None
      ~last_edit_time:0.0 ~last_edited_text:"" ~held_narration:false
      ~post_attempts_left:2
      ~ownership:(Keeper_chat_response_ownership.create ())
  with
  | () -> ()
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect end_activity;
    Printexc.raise_with_backtrace exn backtrace

let adapter_loop ~clock ~token ~channel ?thread_ts ~events ?base_url
    ?on_send_result () =
  let set_activity_status =
    match thread_ts with
    | Some thread_ts ->
        Some
          (fun ~status ->
             set_session_status ~clock ~token ~channel ~thread_ts ~status ())
    | None ->
        Log.Keeper.debug
          "keeper_chat_slack: agent session status unavailable without thread_ts";
        None
  in
  adapter_loop_with_transport
    ~streaming_transport:
      { post_stream =
          (fun ~content ->
            Slack_rest_client.send_message ~clock ~token ~channel_id:channel
              ~text:content ?thread_ts ()
            |> Result.map_error error_of_slack_rest)
      ; edit_stream =
          (fun ~message_id ~content ->
            Slack_rest_client.edit_message ~clock ~token ~channel_id:channel
              ~ts:message_id ~text:content ()
            |> Result.map_error error_of_slack_rest)
      ; edit_blocks =
          (fun ~message_id ~content ~blocks ->
            edit_message_with_blocks ~clock ~token ~channel ~message_id ~content
              ~blocks ())
      ; delete_stream =
          (fun ~message_id ->
            delete_message ~clock ~token ~channel ~message_id ())
      }
    ~sleep:(Eio.Time.sleep clock)
    ~send_plain:(fun ~content ->
      send_message ~clock ?thread_ts ~token ~channel ~content ())
    ~send_blocks:(fun ~content ~blocks ->
      send_message_with_blocks ~clock ?thread_ts ~token ~channel ~content ~blocks ())
    ~events ?set_activity_status ?base_url ?on_send_result ()

module For_testing = struct
  type nonrec streaming_transport = streaming_transport =
    { post_stream : content:string -> (string, error) result
    ; edit_stream : message_id:string -> content:string -> (unit, error) result
    ; edit_blocks :
        message_id:string ->
        content:string ->
        blocks:Yojson.Safe.t list ->
        (unit, error) result
    ; delete_stream : message_id:string -> (unit, error) result
    }

  let escape_mrkdwn_text = escape_mrkdwn_text
  let truncate_to_limit = truncate_to_limit
  let limit_blocks_for_slack = limit_blocks_for_slack
  let public_voice_audio_url = public_voice_audio_url
  let link_block_json = link_block_json
  let image_block_json = image_block_json
  let audio_block_json = audio_block_json
  let content_blocks_of_text = content_blocks_of_text
  let message_blocks_of_text = message_blocks_of_text
  let final_message_blocks = final_message_blocks
  let live_content = live_content
  let build_message_body = build_message_body

  let adapter_loop = adapter_loop_with_transport
end
