(** Keeper_chat_slack — Slack delivery adapter for keeper chat events. *)

type error = Slack_rest_client.error =
  | Network of Masc_http_client.failure
  | Http_status of { code : int; body : string }
  | Slack_api of
      { error : string
      ; messages : string list
      ; outcome : Slack_rest_client.refusal_outcome
      }
  | Other of string

(* One line, code only: log lines and delivery records read this. *)
let pp_error fmt = function
  | Network failure ->
    Format.fprintf fmt "Network: %s" (Masc_http_client.failure_to_string failure)
  | Http_status { code; body } ->
      Format.fprintf fmt "HTTP %d: %s" code body
  | Slack_api { error; _ } -> Format.fprintf fmt "Slack API error: %s" error
  | Other msg -> Format.fprintf fmt "Other: %s" msg

(* Slack's sentences go on their own lines under the code, so a Keeper reads
   which block Slack refused and why:
   Slack API error: invalid_blocks
   [ERROR] Block type is not supported in this container [json-pointer:/blocks/0] *)
let keeper_reason = function
  | Slack_api { messages; outcome; _ } as error ->
    let outcome_line =
      match outcome with
      | Slack_rest_client.Applied_nothing | Slack_rest_client.Refused_request -> []
      | Slack_rest_client.May_have_applied ->
        [ "Slack says part of the call may have been applied." ]
    in
    String.concat "\n" ((Format.asprintf "%a" pp_error error :: messages) @ outcome_line)
  | (Network _ | Http_status _ | Other _) as error -> Format.asprintf "%a" pp_error error

(* [Other] carries two facts the wire type does not separate: a non-JSON
   response (nothing proven) and [ok=true] with no [ts] (the message was
   posted). {!Slack_rest_client.send_effect} reads it as [Maybe_sent], which
   is sound for both: it only withholds correction, never permits a retry of
   a committed send. *)
let effect_disposition error =
  match Slack_rest_client.send_effect error with
  | Slack_rest_client.Not_sent | Slack_rest_client.Refused { code = _ } ->
    Tool_result.Proven_pre_effect
  | Slack_rest_client.Maybe_sent -> Tool_result.Effect_outcome_unknown
;;

let slack_message_limit = 4000
let slack_max_blocks = 50

module Pacing = Keeper_chat_reply_draft.Pacing

let redact content = Observability_redact.redact_text content

let utf8_codepoint_count s =
  let len = String.length s in
  let rec walk pos count =
    if pos >= len then count
    else
      let dec = String.get_utf_8_uchar s pos in
      let step = min (max 1 (Uchar.utf_decode_length dec)) (len - pos) in
      walk (pos + step) (count + 1)
  in
  walk 0 0

let is_ascii_space = function
  | ' ' | '\n' | '\r' | '\t' -> true
  | _ -> false

let without_trailing_space content =
  let rec trim_end i =
    if i < 0 then 0
    else if is_ascii_space content.[i] then trim_end (i - 1)
    else i + 1
  in
  String.sub content 0 (trim_end (String.length content - 1))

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

let truncate_block_text s = truncate_to_limit s Slack_limits.section_text_chars

let redacted_http_url_opt url =
  Keeper_chat_blocks.redacted_http_url_opt
    ~on_drop:(fun reason ->
      Log.Keeper.warn
        "keeper_chat_slack: dropped non-http(s) chat block URL reason=%s"
        (Keeper_chat_blocks.dropped_http_url_reason_to_string reason))
    url

(* Same rule as the Discord adapter, reached the same way: resolve first, then
   fold. This file used to strip one trailing slash off the argument and leave
   the configured value alone, so the same server produced a different link depending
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

let escaped_angle = "&lt;"

let mention_of_user_id = Printf.sprintf "<@%s>"

let mention_of_slack_id id =
  if Keeper_surface_post.valid_slack_subteam_id id
  then Printf.sprintf "<!subteam^%s>" id
  else mention_of_user_id id

(* Matches a strict Slack user-group wire token [<!subteam^S...>] or
   [<!subteam^S...|label>] at [pos]. Labels must be non-empty and free of
   whitespace, controls, [&], [<], and [>] so live word-boundary streaming
   never splits a mention across chunks and entities cannot smuggle markup. *)
let subteam_mention_len_at text pos =
  let prefix = "<!subteam^" in
  let prefix_len = String.length prefix in
  let len = String.length text in
  if pos + prefix_len >= len
     || not (String.equal (String.sub text pos prefix_len) prefix)
  then None
  else
    let is_id_char = function 'A' .. 'Z' | '0' .. '9' -> true | _ -> false in
    let is_label_char c =
      let code = Char.code c in
      code > 0x20 && code <> 0x7f && c <> '&' && c <> '<' && c <> '>' && c <> '|'
    in
    let rec scan_id i =
      if i >= len then None
      else if is_id_char text.[i] then scan_id (i + 1)
      else Some i
    in
    let id_start = pos + prefix_len in
    match scan_id id_start with
    | None -> None
    | Some id_end ->
      let id_len = id_end - id_start in
      if id_len < 2 || text.[id_start] <> 'S' then None
      else
        match text.[id_end] with
        | '>' -> Some (id_end + 1 - pos)
        | '|' ->
          let rec scan_label i =
            if i >= len then None
            else if text.[i] = '>' then
              if i > id_end + 1 then Some (i + 1 - pos) else None
            else if is_label_char text.[i] then scan_label (i + 1)
            else None
          in
          scan_label (id_end + 1)
        | _ -> None

(* [text] with [escape] applied to all of it but the people (and, when
   [allow_subteam] is true, Slack user-group tokens [<!subteam^S...>]) it may
   mention. [mentionable] holds allowed Slack user ids; non-user ids such as
   [S...] are excluded from [<@ID>] matching. Only bare [<@ID>] and strict
   whitespace-free [<!subteam^S...>] tokens are kept, so a live flush never
   carries half of one. *)
let escape_keeping_mentions ?(allow_subteam = false) ~mentionable ~escape text =
  let mentions =
    List.filter_map
      (fun id ->
         if Keeper_surface_post.valid_slack_user_id id
         then Some (mention_of_user_id id)
         else None)
      mentionable
  in
  let length = String.length text in
  let buffer = Buffer.create length in
  let mention_at pos mention =
    let width = String.length mention in
    pos + width <= length && String.equal (String.sub text pos width) mention
  in
  let add_escaped first stop =
    Buffer.add_string buffer (escape (String.sub text first (stop - first)))
  in
  let rec copy first pos =
    if pos >= length then add_escaped first length
    else
      let kept_len =
        if text.[pos] = '<' then
          match List.find_opt (mention_at pos) mentions with
          | Some mention -> Some (String.length mention)
          | None ->
            if allow_subteam then subteam_mention_len_at text pos else None
        else None
      in
      match kept_len with
      | None -> copy first (pos + 1)
      | Some width ->
        add_escaped first pos;
        Buffer.add_string buffer (String.sub text pos width);
        let next = pos + width in
        copy next next
  in
  copy 0 0;
  Buffer.contents buffer

let markdown_of_text ?(allow_subteam = false) ~mentionable text =
  redact text
  |> escape_keeping_mentions ~allow_subteam ~mentionable
       ~escape:Slack_wire_text.without_mentions

let markdown_wire ?(allow_subteam = false) ~mentionable text =
  truncate_to_limit
    (markdown_of_text ~allow_subteam ~mentionable text)
    Slack_limits.markdown_text_chars

let markdown_block_json ?(allow_subteam = false) ~mentionable text =
  let text = markdown_wire ~allow_subteam ~mentionable text in
  `Assoc [ "type", `String "markdown"; "text", `String text ]

(* An answer that is only charts has no text to stream. *)
let text_chunks wire =
  if String.equal wire "" then [] else [ Slack_chat_stream.Markdown_text wire ]

let mention_block_json user_ids =
  let text =
    user_ids
    |> List.map mention_of_slack_id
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

(* The images a reply's text names, as blocks of their own: a markdown block
   or chunk shows the link, not the picture. *)
let media_blocks_of_text ?(expand_images = true) text =
  if not expand_images || String.trim text = "" then []
  else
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

(* The answer's text, then its pictures, then the charts Slack draws
   (RFC a-keeper-uses-slack-to-the-full §3.6 R2). *)
let content_blocks_of_text ?(expand_images = true) ?(allow_subteam = true) ~mentionable text =
  if String.trim text = "" then []
  else
    let { Keeper_chat_slack_chart.text = drawn; charts } =
      Keeper_chat_slack_chart.split ~open_fence:Keep text
    in
    let text_blocks =
      if String.trim drawn = "" then []
      else [ markdown_block_json ~allow_subteam ~mentionable drawn ]
    in
    text_blocks @ media_blocks_of_text ~expand_images text @ charts

let message_blocks_of_text ~mention_user_ids text =
  let mention_blocks =
    match mention_user_ids with
    | [] -> []
    | user_ids -> [ mention_block_json user_ids ]
  in
  mention_blocks @ content_blocks_of_text ~mentionable:mention_user_ids text

let file_comment_text ~mention_user_ids content =
  let text =
    redact content
    |> escape_keeping_mentions ~allow_subteam:true ~mentionable:mention_user_ids
         ~escape:escape_mrkdwn_text
  in
  match mention_user_ids with
  | [] -> text
  | user_ids ->
    (user_ids |> List.map mention_of_slack_id |> String.concat " ") ^ "\n" ^ text

let final_message_blocks ~expand_images ~allow_subteam ~mentionable ~content ~event_blocks =
  content_blocks_of_text ~expand_images ~allow_subteam ~mentionable content @ event_blocks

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
  let fields =
    [ ("channel", `String channel); ("text", `String content) ]
    @ Slack_rest_client.no_unfurl_fields
  in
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

type session_status = Slack_chat_stream.session_status =
  | Session_processing
  | Session_active
  | Session_suspended
  | Session_closed

(* [thread_ts] is required in a DM as well as in a channel: without it Slack
   answers [thread_ts_required] (RFC a-slack-app-is-one-keepers-agent §6).
   [title] is optional and applies when [agents.sessions.setStatus] creates a
   new thread session. *)
let build_session_status_body ~channel ~thread_ts ?title ~status () =
  Slack_chat_stream.build_set_session_status_body
    ~channel_id:channel ~thread_ts ?title ~status ()
  |> Yojson.Safe.to_string

let error_of_stream = function
  | Slack_chat_stream.Transport error -> error
  | Slack_chat_stream.Server_error { error } -> Slack_rest_client.refusal_of_code error
  | Slack_chat_stream.Not_in_streaming_state ->
    Slack_rest_client.refusal_of_code "message_not_in_streaming_state"
  | Slack_chat_stream.Stopped_by_user -> Slack_rest_client.refusal_of_code "stopped_by_user"
  | Slack_chat_stream.Streaming_mode_mismatch ->
    Slack_rest_client.refusal_of_code "streaming_mode_mismatch"
  | Slack_chat_stream.Rate_limited _ -> Slack_rest_client.refusal_of_code "ratelimited"
  | Slack_chat_stream.Rejected { error; messages } ->
    Slack_rest_client.refusal_of_code ~messages error

let set_session_status ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ?title ~token ~channel ~thread_ts ~status () =
  Slack_chat_stream.set_session_status ?clock ~timeout_sec
    ~wait:Slack_chat_stream.Return_at_once ~token ~channel_id:channel
    ~thread_ts ?title ~status ()
  |> Result.map_error error_of_stream

module Closed_session_key = struct
  type t = string * string * string

  let compare (k1, c1, t1) (k2, c2, t2) =
    match String.compare k1 k2 with
    | 0 ->
      (match String.compare c1 c2 with
       | 0 -> String.compare t1 t2
       | c -> c)
    | c -> c
end

module Closed_session_map = Map.Make (Closed_session_key)

let max_closed_session_markers = 256
let closed_sessions_mu = Mutex.create ()
let closed_sessions : int Closed_session_map.t ref = ref Closed_session_map.empty
let closed_sessions_seq = ref 0

let mark_session_closed ~keeper_name ~channel_id ~thread_ts =
  let key = (keeper_name, channel_id, thread_ts) in
  Mutex.protect closed_sessions_mu (fun () ->
    if not (Closed_session_map.mem key !closed_sessions)
       && Closed_session_map.cardinal !closed_sessions >= max_closed_session_markers
    then begin
      let oldest =
        Closed_session_map.fold
          (fun k seq best ->
             match best with
             | None -> Some (k, seq)
             | Some (_, best_seq) when seq < best_seq -> Some (k, seq)
             | Some _ -> best)
          !closed_sessions None
      in
      match oldest with
      | Some (victim, _) ->
        closed_sessions := Closed_session_map.remove victim !closed_sessions
      | None -> ()
    end;
    incr closed_sessions_seq;
    closed_sessions := Closed_session_map.add key !closed_sessions_seq !closed_sessions)

let is_session_closed ~keeper_name ~channel_id ~thread_ts =
  Mutex.protect closed_sessions_mu (fun () ->
    Closed_session_map.mem (keeper_name, channel_id, thread_ts) !closed_sessions)

let clear_session_closed ~keeper_name ~channel_id ~thread_ts =
  Mutex.protect closed_sessions_mu (fun () ->
    closed_sessions :=
      Closed_session_map.remove (keeper_name, channel_id, thread_ts) !closed_sessions)

let merge_mentionable base extra =
  match extra with
  | [] -> base
  | _ :: _ -> List.sort_uniq String.compare (base @ extra)

let send_message_with_blocks ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ?thread_ts ?(allow_subteam = false) ?(mention_user_ids = []) ?(mentionable = [])
    ~token ~channel ~content ~blocks () =
  let effective_mentionable = merge_mentionable mentionable mention_user_ids in
  let fallback_content =
    redact content
    |> escape_keeping_mentions ~allow_subteam ~mentionable:effective_mentionable
         ~escape:escape_mrkdwn_text
    |> fun s -> truncate_to_limit s slack_message_limit
  in
  let content =
    match mention_user_ids with
    | [] -> fallback_content
    | user_ids ->
      let mentions =
        user_ids |> List.map mention_of_slack_id |> String.concat " "
      in
      truncate_to_limit (mentions ^ "\n" ^ fallback_content) slack_message_limit
  in
  let blocks = limit_blocks_for_slack blocks in
  let body_json = build_message_body ~channel ~content ~blocks ?thread_ts () in
  match Slack_rest_client.post_message_body ?clock ~timeout_sec ~token body_json with
  | Ok (Some _ | None) -> Ok ()
  | Error error ->
      Log.Keeper.warn "keeper_chat_slack: post failed: %s"
        (Format.asprintf "%a" pp_error error);
      Error error

let send_message ?clock ?timeout_sec ?thread_ts ~token ~channel ~content () =
  send_message_with_blocks ?clock ?timeout_sec ?thread_ts
    ~token ~channel ~content ~blocks:[] ()

let post_message_with_blocks_ts ?wait ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ?thread_ts ~token ~channel ~content ~blocks () =
  let content =
    redact content |> escape_mrkdwn_text |> fun s ->
    truncate_to_limit s slack_message_limit
  in
  let blocks = limit_blocks_for_slack blocks in
  let body_json = build_message_body ~channel ~content ~blocks ?thread_ts () in
  match Slack_rest_client.post_message_body ?wait ?clock ~timeout_sec ~token body_json with
  | Ok (Some ts) -> Ok ts
  | Ok None ->
      Log.Keeper.warn "keeper_chat_slack: approval prompt ok=true missing ts";
      Error (Other "ok=true but missing 'ts'")
  | Error error ->
      Log.Keeper.warn "keeper_chat_slack: approval prompt %s"
        (Format.asprintf "%a" pp_error error);
      Error error

let edit_message_with_blocks ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel ~ts ~content ~blocks () =
  let content =
    redact content |> fun s -> truncate_to_limit s slack_message_limit
  in
  let blocks = limit_blocks_for_slack blocks in
  Slack_rest_client.edit_message ?clock ~timeout_sec ~token ~channel_id:channel
    ~ts ~text:content ~blocks ()

let delete_message ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel ~message_id () =
  Slack_rest_client.delete_message ?clock ~timeout_sec ~token ~channel_id:channel
    ~ts:message_id ()

(* ── Adapter loop ────────────────────────────────────────────────── *)

let add_block acc block = block :: acc

(* Slack keeps at most this many distinct task cards on one message and drops
   the rest with only a warning (chat.startStream, Limits). *)
let max_cards_per_message = 50

(* What a failed stream call left on Slack. *)
type stream_refusal =
  | Ended_by_slack
      (* Slack ends a stream 10 minutes after it starts, however often it was
         appended to. *)
  | Method_paused
      (* Slack applied nothing and a smaller payload cannot lift a 429. *)
  | Applied_nothing
      (* Slack refused the call and applied none of it, so what it carried can
         still go out another way. *)
  | Maybe_applied of error
      (* Slack may have applied part of the call, so it is not sent again. *)

let stream_refusal = function
  | Slack_chat_stream.Not_in_streaming_state -> Ended_by_slack
  | Slack_chat_stream.Rate_limited _ -> Method_paused
  | Slack_chat_stream.Stopped_by_user
  | Slack_chat_stream.Streaming_mode_mismatch
  | Slack_chat_stream.Rejected _ -> Applied_nothing
  | (Slack_chat_stream.Server_error _ | Slack_chat_stream.Transport _) as error ->
    Maybe_applied (error_of_stream error)

type stream_transport =
  { start_stream :
      chunks:Slack_chat_stream.chunk list -> (string, Slack_chat_stream.error) result
  ; append_stream :
      ts:string ->
      chunks:Slack_chat_stream.chunk list ->
      (unit, Slack_chat_stream.error) result
  ; stop_stream :
      wait:Slack_chat_stream.rate_limit_wait ->
      ts:string ->
      chunks:Slack_chat_stream.chunk list ->
      blocks:Yojson.Safe.t list ->
      session_status:session_status ->
      (unit, Slack_chat_stream.error) result
  ; delete_stream : ts:string -> (unit, error) result
  }

(* What the turn has on Slack. [card_ids]: the distinct cards a message
   holds; [has_plan] records whether [chat.startStream] opened the message in
   [Task_display_plan] mode; [text_state] tracks the exact markdown wire prefix
   already sent on this message so [Run_finished] can append only the suffix or
   replace on divergence. *)
type plan_phase =
  | Plan_working
  | Plan_awaiting_approval
  | Plan_completed

let plan_title = function
  | Plan_working -> "Working on tools"
  | Plan_awaiting_approval -> "Waiting for approval"
  | Plan_completed -> "Completed"

type stream_text_state =
  | No_text
  | Streaming_text of
      { response : Keeper_chat_events.text_response
      ; wire : string
      }
  | Text_uncertain

type open_stream =
  { ts : string
  ; card_ids : string list
  ; has_plan : bool
  ; plan_phase : plan_phase option
  ; text_state : stream_text_state
  }

type stream =
  | Not_started
  | Open of open_stream
  | Stopped_by_user of
      { ts : string
      ; has_plan : bool
      ; plan_phase : plan_phase option
      ; text_state : stream_text_state
      }
      (* The person pressed stop, and Slack takes no more appends. Stopping
         the stream still works; it carries no card (RFC §3.3). *)
  | Finished
      (* The run ended its stream, or deleted it. *)
  | Unavailable
      (* Slack refused to start a stream, or the turn has no thread or
         recipient to stream to: the reply goes out as a plain message. *)

let stream_has_markdown = function
  | Open { text_state = Streaming_text _ | Text_uncertain; _ }
  | Stopped_by_user { text_state = Streaming_text _ | Text_uncertain; _ } -> true
  | Open { text_state = No_text; _ }
  | Stopped_by_user { text_state = No_text; _ }
  | Not_started | Finished | Unavailable -> false

let same_text_response (a : Keeper_chat_events.text_response)
    (b : Keeper_chat_events.text_response) =
  match a, b with
  | Keeper_chat_events.Observed_response a, Keeper_chat_events.Observed_response b ->
    Int.equal a.response_generation b.response_generation
    && Int.equal a.response_scope b.response_scope
  | Keeper_chat_events.Server_text, Keeper_chat_events.Server_text -> true
  | Keeper_chat_events.Observed_response _, Keeper_chat_events.Server_text
  | Keeper_chat_events.Server_text, Keeper_chat_events.Observed_response _ ->
    false

(* How the run's last call on its stream went. *)
type stream_end =
  | Ended_as_asked
  | Refused
      (* Slack took none of what the call carried; the stream ended without
         it where Slack let it. *)
  | Failed of error

(* Whether the reply's first piece went out on the stream. *)
(* Why the reply's first piece goes as a plain message. *)
type plain_reason =
  | No_stream
  | After_refusal
      (* Slack refused a stream call that may have carried the feedback
         buttons, so the message goes without them. *)

type head_delivery =
  | Head_sent of (unit, error) result
  | Head_not_sent of plain_reason

(* A notice masc wrote mentions nobody. *)
let notice_chunk text =
  Slack_chat_stream.Markdown_text
    (markdown_wire ~allow_subteam:false ~mentionable:[] text)

(* The most [markdown_of_text] makes of the byte at [pos]: [<] before [@] or
   [!] becomes [&lt;], unless it opens a mention that is kept as written. *)
let escaped_width text pos =
  if
    text.[pos] = '<'
    && pos + 1 < String.length text
    && (text.[pos + 1] = '@' || text.[pos + 1] = '!')
  then String.length escaped_angle
  else 1

(* A fenced code block's opening line, as the reply wrote it, where that
   line ends, and the fence that closes the block. *)
type reply_fence =
  { opening_line : string
  ; opening_end : int
  ; closing_fence : string
  }

(* A top-level block of the reply, from byte [first] up to [stop]. *)
type reply_block =
  { first : int
  ; stop : int
  ; fence : reply_fence option
  }

let reply_blocks text =
  let length = String.length text in
  let fence_of code first =
    match Cmarkit.Block.Code_block.layout code with
    | `Indented -> None
    | `Fenced { Cmarkit.Block.Code_block.opening_fence = (fence, _); _ } ->
      (* The span keeps the spaces before the info string. *)
      let closing_fence = String.trim fence in
      let line_end =
        match String.index_from_opt text first '\n' with
        | Some newline -> newline
        | None -> length
      in
      Some
        { opening_line = String.sub text first (line_end - first)
        ; opening_end = line_end
        ; closing_fence
        }
  in
  let of_block block =
    let loc = Cmarkit.Meta.textloc (Cmarkit.Block.meta block) in
    if Cmarkit.Textloc.is_none loc || Cmarkit.Textloc.is_empty loc then None
    else
      let first = Cmarkit.Textloc.first_byte loc in
      let stop = Int.min length (Cmarkit.Textloc.last_byte loc + 1) in
      match block with
      | Cmarkit.Block.Blank_line _ -> None
      | Cmarkit.Block.Code_block (code, _) | Cmarkit.Block.Ext_math_block (code, _) ->
        Some { first; stop; fence = fence_of code first }
      | _ -> Some { first; stop; fence = None }
  in
  (* [~layout] keeps the opening fence's characters. *)
  match
    Cmarkit.Doc.block (Cmarkit.Doc.of_string ~strict:false ~layout:true ~locs:true text)
  with
  | Cmarkit.Block.Blocks (blocks, _) -> List.filter_map of_block blocks
  | block -> Option.to_list (of_block block)

(* The reply cut at Slack's markdown limit. The first piece goes on the
   stream; each other piece is a message of its own in the same thread. The
   reply is redacted before the cut, so a secret is never cut in two and
   missed.

   A cut falls between top-level blocks where it can: a block that would
   cross the cut and fits in one piece starts the next piece instead. A block
   longer than a piece is cut at the end of a line, else at a codepoint. A
   cut inside a fenced code block closes the fence at the end of the piece
   and opens it again, with the same info string, at the start of the next,
   so each piece renders on its own. Nested blocks are not looked into: a
   list longer than a piece can be cut inside a code block it holds.

   The limit is counted in codepoints as if every mention were escaped, the
   most [markdown_wire] makes of them. The escaping each piece gets later cuts
   nothing off; the pieces themselves stay unescaped for the fallback text,
   which escapes them its own way. *)
let reply_pieces text =
  let text = redact text in
  let length = String.length text in
  let blocks = reply_blocks text in
  let step_in value pos =
    min
      (max 1 (Uchar.utf_decode_length (String.get_utf_8_uchar value pos)))
      (String.length value - pos)
  in
  let width_of value =
    let rec count pos width =
      if pos >= String.length value then width
      else count (pos + step_in value pos) (width + escaped_width value pos)
    in
    count 0 0
  in
  (* Room each piece keeps for the fence a cut may close. *)
  let closing_room =
    List.fold_left
      (fun room block ->
         match block.fence with
         | None -> room
         | Some fence -> Int.max room (1 + width_of fence.closing_fence))
      0 blocks
  in
  let codepoint_step pos = step_in text pos in
  (* The furthest end from [start] whose text takes at most [room]. *)
  let piece_end start ~room =
    let rec walk pos width =
      if pos >= length then pos
      else
        let width = width + escaped_width text pos in
        if width > room then pos else walk (pos + codepoint_step pos) width
    in
    walk start 0
  in
  let block_around pos = List.find_opt (fun block -> block.first < pos && pos < block.stop) blocks in
  let fence_around pos =
    List.find_map
      (fun block ->
         match block.fence with
         | Some fence when block.first < pos && pos < block.stop -> Some fence
         | Some _ | None -> None)
      blocks
  in
  (* Where the piece from [start] stops and the next one starts. *)
  let cut_point ~start ~max_end =
    let at_line_end ~floor =
      match String.rindex_from_opt text (max_end - 1) '\n' with
      | Some newline when newline > floor -> (newline, newline + 1)
      | Some _ | None -> (max_end, max_end)
    in
    match block_around max_end with
    | None -> (max_end, max_end)
    | Some block ->
      let fits_a_piece () =
        width_of (String.sub text block.first (block.stop - block.first)) + closing_room
        <= Slack_limits.markdown_text_chars
      in
      if block.first > start && fits_a_piece () then (block.first, block.first)
      else
        match block.fence with
        | Some fence when block.first > start && max_end <= fence.opening_end + 1 ->
          (* The cut would split the fence's opening line, or leave it with
             no code under it: the block starts the next piece. *)
          (block.first, block.first)
        | Some fence -> at_line_end ~floor:(Int.max start fence.opening_end)
        | None -> at_line_end ~floor:(Int.max start block.first)
  in
  let rec cut ~start ~reopen pieces =
    if start >= length then List.rev pieces
    else
      let prefix =
        match reopen with
        | None -> ""
        | Some fence -> fence.opening_line ^ "\n"
      in
      let room = Slack_limits.markdown_text_chars - width_of prefix in
      if piece_end start ~room >= length then
        List.rev ((prefix ^ String.sub text start (length - start)) :: pieces)
      else
        let max_end =
          Int.max (piece_end start ~room:(room - closing_room)) (start + codepoint_step start)
        in
        let stop, next = cut_point ~start ~max_end in
        let body = prefix ^ String.sub text start (stop - start) in
        match fence_around next with
        | Some fence ->
          cut ~start:next ~reopen:(Some fence) ((body ^ "\n" ^ fence.closing_fence) :: pieces)
        | None -> cut ~start:next ~reopen:None (body :: pieces)
  in
  cut ~start:0 ~reopen:None []

let task_chunks tasks =
  List.map (fun task -> Slack_chat_stream.Task_update task) tasks

let card_is_open (task : Slack_chat_stream.task) =
  match task.status with
  | Slack_chat_stream.Task_in_progress -> true
  | Slack_chat_stream.Task_complete | Slack_chat_stream.Task_error -> false

let card_id (task : Slack_chat_stream.task) = task.id

let closed_cards tasks = List.filter (fun task -> not (card_is_open task)) tasks

(* Keep the wire form and the human meaning together. An image address
   or audio token is needed only to deliver the Slack block. *)
type described_block =
  { wire : Yojson.Safe.t
  ; shown : Keeper_chat_review.block
  }

type pending_media_upload =
  { dedup_key : string
  ; filename : string
  ; title : string option
  ; content_type : string
  ; bytes : string
  ; fallback_block : described_block option
  }

type outgoing_file =
  { filename : string
  ; title : string option
  ; content_type : string
  ; size_bytes : int
  ; stand_in : Keeper_chat_review.block option
  }

type outgoing_reply =
  { text : string
  ; blocks : Keeper_chat_review.block list
  ; files : outgoing_file list
  }

let shown hide block = Keeper_chat_review.map_block hide block.shown

let outgoing_file hide ({ filename; title; content_type; bytes; fallback_block; dedup_key = _ }
                   : pending_media_upload) =
  { filename = hide filename
  ; title = Option.map hide title
  ; content_type
  ; size_bytes = String.length bytes
  ; stand_in = Option.map (shown hide) fallback_block
  }

let local_media_url_prefix = "/api/v1/media/"
let max_pending_media_uploads = Slack_rest_client.max_files_per_upload

(* Why a file the reply could carry stays behind. *)
type withheld =
  | Not_an_attachment of string
  | Kept_for_explicit_post of Attachment_store.origin
  | Empty_file
  | Too_large of { bytes : int; limit : int }
  | Not_readable_by_keeper
  | Store_failed of string
  | Not_stored

let log_withheld ~keeper_name ~token = function
  | Kept_for_explicit_post origin ->
    (* Tool captures, uploads and inbound files leave only through an
       explicit keeper_surface_post. *)
    Log.Keeper.info
      "keeper_chat_slack: %s reply keeps %s behind: a %s file is sent only by keeper_surface_post"
      keeper_name token (Attachment_store.origin_to_string origin)
  | Not_an_attachment detail ->
    Log.Keeper.warn "keeper_chat_slack: %s reply skips %s: not an attachment id: %s"
      keeper_name token detail
  | Empty_file ->
    Log.Keeper.warn "keeper_chat_slack: %s reply skips %s: the file is empty" keeper_name token
  | Too_large { bytes; limit } ->
    Log.Keeper.warn
      "keeper_chat_slack: %s reply skips %s: %d bytes is over the %d byte reply limit"
      keeper_name token bytes limit
  | Not_readable_by_keeper ->
    Log.Keeper.warn "keeper_chat_slack: %s reply skips %s: the Keeper may not read it"
      keeper_name token
  | Store_failed detail ->
    Log.Keeper.warn "keeper_chat_slack: %s reply skips %s: %s" keeper_name token detail
  | Not_stored ->
    Log.Keeper.warn "keeper_chat_slack: %s reply skips %s: the file is no longer stored"
      keeper_name token

let is_valid_audio_token token =
  let len = String.length token in
  len > 0 && len <= 128
  && String.for_all
       (function
         | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' -> true
         | _ -> false)
       token

let load_bounded_regular_file ~max_bytes path =
  let rec stat_fd fd =
    match Unix.fstat fd with
    | stat -> Some stat
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> stat_fd fd
    | exception Unix.Unix_error (_, _, _) -> None
  in
  match
    Fs_compat.with_regular_file_opt path (fun fd ->
      match stat_fd fd with
      | None -> None
      | Some stat ->
        if stat.Unix.st_size <= 0 || stat.Unix.st_size > max_bytes then None
        else
          let buf = Buffer.create stat.Unix.st_size in
          let chunk = Bytes.create (min 65536 (max 1 (max_bytes + 1))) in
          let rec drain total =
            let remaining = max_bytes + 1 - total in
            if remaining <= 0 then None
            else
              let to_read = min (Bytes.length chunk) remaining in
              match Unix.read fd chunk 0 to_read with
              | 0 -> if total = 0 then None else Some (Buffer.contents buf)
              | n ->
                if total + n > max_bytes then None
                else (
                  Buffer.add_subbytes buf chunk 0 n;
                  drain (total + n))
              | exception Unix.Unix_error (Unix.EINTR, _, _) -> drain total
              | exception Unix.Unix_error (_, _, _) -> None
          in
          drain 0)
  with
  | Ok (Some (Some bytes)) -> Some bytes
  | Ok (Some None) | Ok None | Error _ -> None

let resolved_env_base_url_opt () =
  match Env_config_core.masc_http_base_url_result () with
  | Ok env_base when String.trim env_base <> "" -> Some (String.trim env_base)
  | Ok _ | Error _ -> None
  | exception Env_config_core.Config_error _ -> None

let resolved_base_url_opt ?base_url () =
  match base_url with
  | Some b when String.trim b <> "" -> Some (String.trim b)
  | Some _ | None -> resolved_env_base_url_opt ()

let fallback_audio_block_opt ~base_url ~token ~message_text =
  let trimmed = String.trim token in
  if (not (is_valid_audio_token trimmed))
     || Result.is_ok (Attachment_store.parse_id trimmed)
  then None
  else
    match resolved_base_url_opt ?base_url () with
    | Some resolved ->
      Some
        { wire = audio_block_json ~base_url:(Some resolved) ~token:trimmed ~message_text
        ; shown = Audio { message_text }
        }
    | None -> None

let effective_port uri =
  match Uri.port uri with
  | Some _ as p -> p
  | None ->
    (match Option.map String.lowercase_ascii (Uri.scheme uri) with
     | Some "http" -> Some 80
     | Some "https" -> Some 443
     | Some _ | None -> None)

let opt_string_ci_eq a b =
  match a, b with
  | Some x, Some y ->
    String.equal (String.lowercase_ascii x) (String.lowercase_ascii y)
  | Some _, None | None, (Some _ | None) -> false

let same_url_origin a b =
  opt_string_ci_eq (Uri.scheme a) (Uri.scheme b)
  && opt_string_ci_eq (Uri.host a) (Uri.host b)
  &&
  match effective_port a, effective_port b with
  | Some pa, Some pb -> Int.equal pa pb
  | Some _, None | None, (Some _ | None) -> false

let is_https_url url =
  let uri = Uri.of_string (String.trim url) in
  match Uri.scheme uri, Uri.host uri with
  | Some scheme, Some host ->
    String.equal (String.lowercase_ascii scheme) "https"
    && String.trim host <> ""
  | (Some _ | None), (Some _ | None) -> false

let resolve_https_image_url ~base_url raw_url =
  let trimmed = String.trim raw_url in
  let candidate =
    if String.starts_with ~prefix:"/" trimmed
       && not (String.starts_with ~prefix:"//" trimmed)
    then
      match resolved_base_url_opt ?base_url () with
      | Some base ->
        let base = Env_config_core.strip_trailing_slashes base in
        if String.equal base "" then None else Some (base ^ trimmed)
      | None -> None
    else Some trimmed
  in
  Option.bind candidate (fun url ->
    match redacted_http_url_opt url with
    | Some safe_url when is_https_url safe_url -> Some safe_url
    | Some _ | None -> None)

let fallback_image_block_opt ~base_url ~url ~caption =
  Option.map
    (fun url -> { wire = image_block_json ~url ~caption; shown = Image { destination = Keeper_chat_review.destination url; caption } })
    (resolve_https_image_url ~base_url url)

let extract_local_media_token_from_url ?base_url raw_url =
  let trimmed = String.trim raw_url in
  if String.equal trimmed "" then None
  else
    let uri = Uri.of_string trimmed in
    let origin_allowed =
      match Uri.scheme uri, Uri.host uri with
      | None, None ->
        String.starts_with ~prefix:"/" trimmed
        && not (String.starts_with ~prefix:"//" trimmed)
      | Some _, Some _ ->
        (match resolved_base_url_opt ?base_url () with
         | Some raw_base ->
           let normalized_uri =
             Uri.of_string (Host_address.normalize_loopback_base_url trimmed)
           in
           let normalized_base =
             Uri.of_string (Host_address.normalize_loopback_base_url raw_base)
           in
           same_url_origin uri (Uri.of_string raw_base)
           || same_url_origin normalized_uri normalized_base
         | None -> false)
      | Some _, None | None, Some _ -> false
    in
    if not origin_allowed then None
    else
      let path = Uri.path uri in
      let strip_exact_segment prefix =
        if String.starts_with ~prefix path then
          let rest =
            String.sub path (String.length prefix)
              (String.length path - String.length prefix)
          in
          if String.contains rest '/' then None
          else
            let token = String.trim rest in
            if String.equal token "" then None else Some token
        else None
      in
      match strip_exact_segment Attachment_store.url_prefix with
      | Some token when Result.is_ok (Attachment_store.parse_id token) ->
        Some token
      | Some _ | None ->
        (match strip_exact_segment local_media_url_prefix with
         | Some token when Result.is_ok (Attachment_store.parse_id_or_sha256 token) ->
           Some token
         | Some _ | None -> None)

let load_local_attachment ~base_path ~keeper_name ~title token =
  match Attachment_store.parse_id_or_sha256 (String.trim token) with
  | Error detail -> Error (Not_an_attachment detail)
  | Ok sha256 ->
    let store = Attachment_store.create ~base_path in
    (match Attachment_store.get_meta_by_sha256 store ~sha256 with
     | Ok (Some (meta : Attachment_store.meta)) ->
       (* Implicit reply-stream uploads may only ship model-generated artifacts
          readable by this keeper. Tool captures, user uploads, and inbound
          connector images stay behind explicit gated [connector_post] calls so
          private screenshots and inbound images are never silently uploaded. *)
       (match meta.origin with
        | (Attachment_store.User_upload
          | Attachment_store.Tool_capture
          | Attachment_store.Connector_inbound) as origin ->
          Error (Kept_for_explicit_post origin)
        | Attachment_store.Model_generated ->
          let limit = Attachment_store.max_video_bytes () in
          if meta.bytes <= 0 then Error Empty_file
          else if meta.bytes > limit then Error (Too_large { bytes = meta.bytes; limit })
          else
            (match
               Attachment_store.can_keeper_read store ~keeper:keeper_name
                 ~id_or_sha256:meta.sha256
             with
             | Error error -> Error (Store_failed (Attachment_store.get_error_to_string error))
             | Ok false -> Error Not_readable_by_keeper
             | Ok true ->
               (match Attachment_store.get_bytes_by_sha256 store ~sha256:meta.sha256 with
                | Error error ->
                  Error (Store_failed (Attachment_store.get_error_to_string error))
                | Ok None -> Error Not_stored
                | Ok (Some bytes) when String.length bytes = 0 -> Error Empty_file
                | Ok (Some bytes) ->
                  let filename =
                    match meta.filename with
                    | Some name when String.trim name <> "" -> name
                    | Some _ | None ->
                      meta.sha256
                      ^ (match Attachment_store.mime_of_string meta.mime_type with
                         | Some mime -> Attachment_store.extension_of_mime mime
                         | None -> "")
                  in
                  Ok
                    { dedup_key = "att:" ^ meta.sha256
                    ; filename
                    ; title
                    ; content_type = meta.mime_type
                    ; bytes
                    ; fallback_block = None
                    })))
     | Error error -> Error (Store_failed (Attachment_store.get_error_to_string error))
     | Ok None -> Error Not_stored)

(* The file the reply carries, or [None] with the reason logged. *)
let reply_attachment ~base_path ~keeper_name ~title token =
  match load_local_attachment ~base_path ~keeper_name ~title token with
  | Ok item -> Some item
  | Error withheld ->
    log_withheld ~keeper_name ~token withheld;
    None

let load_local_audio_clip ~base_path ~keeper_name ~message_text token =
  let token = String.trim token in
  if not (is_valid_audio_token token) then None
  else
    let title =
      let trimmed = String.trim message_text in
      if String.equal trimmed "" then None else Some (redact trimmed)
    in
    let dir =
      Filename.concat
        (Common.masc_dir_from_base_path ~base_path)
        Voice_bridge_core.audio_dirname
    in
    match Voice_bridge_core.find_clip ~dir ~token with
    | Some (path, format) ->
      (match load_bounded_regular_file ~max_bytes:(Attachment_store.max_bytes ()) path with
       | Some bytes ->
         Some
           { dedup_key = "audio:" ^ token
           ; filename = Filename.basename path
           ; title
           ; content_type = Voice_bridge_core.clip_content_type format
           ; bytes
           ; fallback_block = None
           }
       | None -> None)
    | None -> reply_attachment ~base_path ~keeper_name ~title token

module String_map = Map.Make (String)

type approval_context =
  { channel_id : string
  ; thread_ts : string option
  }

type posted_approval =
  { ts : string
  ; tool_call_name : string
  }

let approval_settlement_label = function
  | Keeper_chat_events.Answered_approve -> "승인됨"
  | Keeper_chat_events.Answered_deny -> "거절됨"
  | Keeper_chat_events.Remembered_approve -> "이전 승인으로 자동 승인됨"
  | Keeper_chat_events.Remembered_deny -> "이전 거절로 자동 거절됨"
  | Keeper_chat_events.Timed_out -> "시간 초과로 거절됨"
  | Keeper_chat_events.Displaced -> "대체되어 취소됨"
  | Keeper_chat_events.Cancelled -> "취소됨"
  | Keeper_chat_events.Failed -> "실패로 중단됨"

(* Catch only the review callback. The ordinary refusal path settles the
   delivery once, even when the review fails after yielding. *)
let request_release release (reply : outgoing_reply) =
  match release reply with
  | result -> result
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception _ -> Error "Slack reply review failed"

let adapter_loop_with_transport
    ~keeper_name
    ~mentionable
    ?(extra_mentionable = fun () -> [])
    ~(events : Keeper_chat_events.t)
    ?stream_transport
    ~(send_plain : content:string -> (unit, error) result)
    ~(send_blocks :
       content:string -> blocks:Yojson.Safe.t list -> (unit, error) result)
    ~post_approval
    ?update_approval
    ?approval_context
    ?set_activity_status
    ?(session_closed = fun () -> false)
    ?now
    ?base_path
    ?upload_file
    ?base_url
    ?release_reply
    ?(on_visible_reply = fun ~answer:_ _ -> ()) ?(on_send_result = fun _ -> ()) () =
  (* Patchbay sees the complete public answer once. No draft, session
     metadata, tool prompt or progress can precede that decision. *)
  let reviewing = Option.is_some release_reply in
  let stream_transport, set_activity_status,
      post_approval, update_approval, approval_context, mentionable, extra_mentionable =
    if reviewing then
      None, None, (fun () -> None), None, None, [], (fun () -> [])
    else
      stream_transport, set_activity_status,
      post_approval, update_approval, approval_context, mentionable, extra_mentionable
  in
  (* Only explicit media events appear in a review. A URL inside
     the prose cannot opt the recipient into fetching an extra image. *)
  let expand_images = not reviewing and allow_subteam = not reviewing in
  let pacing = Pacing.create ?now () in
  let start_pacing = Pacing.create ?now () in
  let stop_pacing = Pacing.create ?now () in
  (* NDT-OK: durable approval timestamps use wall time. Tests can inject
     both the pacing clock and this one. *)
  let now = Option.value now ~default:Unix.gettimeofday in
  (* Slack limits each method independently across messages. Wait_once
     already consumed the REST client's retry, so remember any 429 it
     returned without renewing the deadline on a local refusal. *)
  let with_pause pacing request =
    let remaining = Pacing.remaining pacing in
    if remaining > 0. then
      Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some remaining })
    else
      let result = request () in
      (match result with
       | Error (Slack_chat_stream.Rate_limited { retry_after_sec = Some seconds }) ->
         Pacing.defer pacing ~seconds
       | Ok _ | Error (Rate_limited { retry_after_sec = None }
                       | Not_in_streaming_state | Stopped_by_user
                       | Streaming_mode_mismatch | Rejected _
                       | Server_error _ | Transport _) -> ());
      result
  in
  (* A replacement can deliver the full answer while the original draft
     remains on Slack. Keep its deletion failure in the turn's settlement,
     separately from the visible answer receipt. *)
  let cleanup = ref (Ok ()) in
  let settle_delivery = function
    | Ok () -> on_send_result !cleanup
    | Error _ as failure -> on_send_result failure
  in
  let stream_transport =
    Option.map (fun transport ->
        let start_stream ~chunks =
          with_pause start_pacing (fun () -> transport.start_stream ~chunks)
        and append_stream ~ts ~chunks =
          with_pause pacing (fun () -> transport.append_stream ~ts ~chunks)
        and stop_stream ~wait ~ts ~chunks ~blocks ~session_status =
          with_pause stop_pacing (fun () ->
            transport.stop_stream ~wait ~ts ~chunks ~blocks ~session_status)
        and delete_stream ~ts =
          let result = transport.delete_stream ~ts in
          if Result.is_ok !cleanup then cleanup := result;
          result
        in
        { start_stream; append_stream; stop_stream; delete_stream })
      stream_transport
  in
  let tool_trail = ref (Keeper_chat_tool_trail.for_channel ()) in
  let cards = ref (Keeper_chat_slack_cards.create ()) in
  let initial_stream =
    match stream_transport with
    | Some _ -> Not_started
    | None -> Unavailable
  in
  let stream = ref initial_stream in
  let stream_mentionable = ref mentionable in
  let refresh_mentionable_if_idle () =
    if not (stream_has_markdown !stream) then
      stream_mentionable := merge_mentionable mentionable (extra_mentionable ())
  in
  (* The stream messages this run ended before the one it writes to now: past
     50 cards, or when Slack ended one. Newest first. *)
  let earlier_streams = ref [] in
  (* Card ids from a stream deleted to remove pre-tool narration or diverged
     text; carried onto the replacement stream so no card is lost. *)
  let recarry_card_ids = ref [] in
  (* The cards whose latest state Slack has not taken, because the append
     that carried it failed. The next call on their message carries them. *)
  let unsent = ref [] in
  let draft = ref Keeper_chat_reply_draft.empty in
  (* The turn Reply_details names: the feedback buttons rate it. *)
  let answer_turn = ref None in
  let acc_blocks = ref [] in
  let private_refs = ref [] in
  let protect token =
    if Option.is_some release_reply then private_refs := token :: !private_refs
  in
  let acc_media : pending_media_upload list ref = ref [] in
  (* Files no reply will carry are named in the log, never dropped unseen. *)
  let drop_pending_media ~because =
    List.iter
      (fun (item : pending_media_upload) ->
         Log.Keeper.warn "keeper_chat_slack: %s reply drops %s: %s" keeper_name
           item.filename because)
      !acc_media;
    acc_media := []
  in
  let merge_pending (existing : pending_media_upload)
      (incoming : pending_media_upload) =
    { existing with
      title =
        (match existing.title with
         | Some _ as t -> t
         | None -> incoming.title)
    ; fallback_block =
        (match existing.fallback_block with
         | Some _ as b -> b
         | None -> incoming.fallback_block)
    }
  in
  let queue_media (item : pending_media_upload) =
    let found = ref false in
    let updated =
      List.map
        (fun (existing : pending_media_upload) ->
           if String.equal existing.dedup_key item.dedup_key then (
             found := true;
             merge_pending existing item)
           else existing)
        !acc_media
    in
    if !found then acc_media := updated
    else
      let current_bytes =
        List.fold_left
          (fun acc (existing : pending_media_upload) ->
             acc + String.length existing.bytes)
          0 !acc_media
      in
      let next_bytes = current_bytes + String.length item.bytes in
      if
        List.length !acc_media >= max_pending_media_uploads
        || next_bytes > Attachment_store.max_video_bytes ()
      then (
        Log.Keeper.warn
          "keeper_chat_slack: skipping queued media %s (count=%d bytes=%d)"
          item.filename (List.length !acc_media) next_bytes;
        Option.iter
          (fun block -> acc_blocks := add_block !acc_blocks block)
          item.fallback_block)
      else acc_media := item :: !acc_media
  in
  let queue_or_emit_media_url ~url ~title ~fallback_block =
    match extract_local_media_token_from_url ?base_url url with
    | None ->
      Option.iter
        (fun block -> acc_blocks := add_block !acc_blocks block)
        fallback_block
    | Some token ->
      protect token;
      (match base_path with
       | Some bp ->
         (match reply_attachment ~base_path:bp ~keeper_name ~title token with
          | Some item ->
            (match upload_file with
             | Some _ -> queue_media { item with fallback_block }
             | None ->
               Option.iter
                 (fun block -> acc_blocks := add_block !acc_blocks block)
                 fallback_block)
          | None -> ())
       | None ->
         Option.iter
           (fun block -> acc_blocks := add_block !acc_blocks block)
           fallback_block)
  in
  let flush_pending_media () =
    let items = List.rev !acc_media in
    acc_media := [];
    match upload_file, items with
    | None, _ | Some _, [] -> ([], false, None)
    | Some upload, _ :: _ ->
      let rev_fallbacks, uploaded_any, first_error =
        List.fold_left
          (fun (fallbacks, uploaded_any, first_error) (item : pending_media_upload) ->
             match
               upload ~filename:item.filename ~title:item.title
                 ~content_type:item.content_type ~bytes:item.bytes
             with
             | Ok _ -> (fallbacks, true, first_error)
             | Error err ->
               Log.Keeper.warn
                 "keeper_chat_slack: file upload failed for %s (%s); falling \
                  back to block"
                 item.filename (Format.asprintf "%a" pp_error err);
               let fallbacks =
                 match item.fallback_block with
                 | Some block -> add_block fallbacks block.wire
                 | None -> fallbacks
               in
               let first_error =
                 match first_error with
                 | Some _ -> first_error
                 | None -> Some err
               in
               (fallbacks, uploaded_any, first_error))
          ([], false, None) items
      in
      (List.rev rev_fallbacks, uploaded_any, first_error)
  in
  let ownership = ref (Keeper_chat_response_ownership.create ()) in
  (* Reply_details said an external effect settled the turn: the effect
     delivered it, so the links, images and audio the turn produced stay out
     of this channel too. *)
  let settled_by_effect = ref false in
  (* What the run leaves for this channel. A reply that has to be released is
     what the turn made: that the turn waits is no part of one. *)
  let final_reply () =
    let final = Keeper_chat_reply_draft.final !draft in
    match release_reply with
    | None -> final
    | Some _ ->
      (match final with
       | Some (Keeper_chat_blocks.Connector_status _ | Connector_text _)
         when Option.is_none (Keeper_chat_reply_draft.answer_turn !draft) -> None
       | Some
           ( Keeper_chat_blocks.Connector_text _
           | Keeper_chat_blocks.Connector_status _
           | Keeper_chat_blocks.Connector_no_visible_reply )
       | None -> final)
  in
  let released final =
    match release_reply with
    | None -> Ok ()
    | Some _ when !settled_by_effect -> Ok ()
    | Some release ->
      let text =
        match final with
        | Some (Keeper_chat_blocks.Connector_text reply) -> redact reply
        | Some
            ( Keeper_chat_blocks.Connector_status _
            | Keeper_chat_blocks.Connector_no_visible_reply )
        | None -> ""
      in
      (match text, !acc_blocks, !acc_media with
       | "", [], [] -> Ok ()
       | text, blocks, files ->
         let hide = Keeper_chat_review.hide_refs !private_refs in
         request_release release
           { text = hide text
           ; blocks = List.rev_map (shown hide) blocks
           ; files = List.rev_map (outgoing_file hide) files
           })
  in
  let awaiting_approval = ref false in
  let open_approvals = ref [] in
  let approval_messages : posted_approval String_map.t ref =
    ref String_map.empty
  in
  let registered_approval_ids : string list ref = ref [] in
  let update_posted_approval ~ts ~tool_call_name ~outcome_label ~actor =
    match update_approval with
    | None -> ()
    | Some update ->
      let blocks =
        Slack_tool_approval.settled_blocks ~tool_call_name ~outcome_label ~actor
      in
      let content =
        Slack_tool_approval.settled_fallback_text ~tool_call_name ~outcome_label
          ~actor
      in
      (match update ~ts ~content ~blocks with
       | Ok () -> ()
       | Error error ->
         Log.Keeper.warn
           "keeper_chat_slack: approval message chat.update failed ts=%s: %s" ts
           (Format.asprintf "%a" pp_error error))
  in
  let settle_open_approval_messages ~outcome_label () =
    let pending_messages = String_map.bindings !approval_messages in
    approval_messages := String_map.empty;
    open_approvals := [];
    let remaining_registered = !registered_approval_ids in
    registered_approval_ids := [];
    List.iter
      (fun (approval_id, { ts; tool_call_name }) ->
         let global_prompt =
           match approval_context with
           | Some _ -> Slack_tool_approval.take_prompt ~approval_id
           | None -> None
         in
         let skip_update =
           match global_prompt with
           | Some { Slack_tool_approval.settlement = Settled_via_slack _; _ } ->
             true
           | Some
               { Slack_tool_approval.settlement =
                   Open | Timed_out_pending_late _
               ; _ }
           | None -> false
         in
         if not skip_update then
           update_posted_approval ~ts ~tool_call_name ~outcome_label ~actor:None)
      pending_messages;
    (match approval_context with
     | Some _ ->
       List.iter
         (fun approval_id -> Slack_tool_approval.remove_prompt ~approval_id)
         remaining_registered
     | None -> ())
  in
  let clear_approval_waits ~outcome_label () =
    awaiting_approval := false;
    settle_open_approval_messages ~outcome_label ()
  in
  let terminal_session_status () =
    if session_closed () then Session_closed
    else if !awaiting_approval then Session_suspended
    else Session_active
  in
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
     turn ends: Slack does not end it when a reply arrives. While a mid-turn
     tool approval is open the session moves to [suspended] and resumes
     [processing] once settled. [setStatus] creates a session it does not
     find, so only a turn that entered [processing] (or [suspended]) moves to
     the terminal status on exit. *)
  let end_activity () =
    match !last_activity_status with
    | Some (Session_processing | Session_suspended) ->
      update_activity (terminal_session_status ())
    | Some (Session_active | Session_closed) | None -> ()
  in
  (* [chat.stopStream] left the session in [status]. *)
  let stopped_as status = last_activity_status := Some status in
  let stream_failed ~call error =
    Log.Keeper.warn "keeper_chat_slack: %s failed: %s" call
      (Format.asprintf "%a" Slack_chat_stream.pp_error error)
  in
  let mark_unsent tasks =
    List.iter
      (fun task ->
        if not (List.mem (card_id task) !unsent) then unsent := card_id task :: !unsent)
      tasks
  in
  let mark_sent tasks =
    unsent :=
      List.filter
        (fun id -> not (List.exists (fun task -> String.equal (card_id task) id) tasks))
        !unsent
  in
  (* The cards on a message whose latest state Slack has not taken, oldest
     first. *)
  let unsent_cards card_ids =
    List.filter
      (fun task -> List.mem (card_id task) card_ids && List.mem (card_id task) !unsent)
      (Keeper_chat_slack_cards.cards !cards)
  in
  let remember_recarry ids =
    List.iter
      (fun id ->
         if not (List.mem id !recarry_card_ids) then
           recarry_card_ids := id :: !recarry_card_ids)
      ids
  in
  let rec drop_n n xs =
    if n <= 0 then xs
    else
      match xs with
      | [] -> []
      | _ :: rest -> drop_n (n - 1) rest
  in
  (* Cards to carry onto a fresh replacement stream after deleting a stream
     that held pre-tool narration or diverged text. Preserves chronological
     order from {!Keeper_chat_slack_cards.cards} and stays within Slack's
     50-card limit by keeping all open cards plus the newest closed cards. *)
  let cards_for_fresh_stream ~also =
    let open_now = Keeper_chat_slack_cards.open_cards !cards in
    let open_ids = List.map card_id open_now in
    let want_closed_id id =
      (List.mem id !recarry_card_ids
       || List.exists (fun task -> String.equal (card_id task) id) also)
      && not (List.mem id open_ids)
    in
    let all_cards = Keeper_chat_slack_cards.cards !cards in
    let closed_recarried =
      List.filter
        (fun task -> not (card_is_open task) && want_closed_id (card_id task))
        all_cards
    in
    let max_closed = max 0 (max_cards_per_message - List.length open_now) in
    let kept_closed_ids =
      let drop = max 0 (List.length closed_recarried - max_closed) in
      drop_n drop closed_recarried |> List.map card_id
    in
    List.filter
      (fun task ->
         let id = card_id task in
         List.mem id open_ids || List.mem id kept_closed_ids)
      all_cards
  in
  (* Discard the currently open/stopped stream so pre-tool narration, a
     retired attempt's text, or a diverged prefix never survives in the
     channel. Keeps the session [processing] and remembers any cards that were
     on the deleted stream so the replacement stream carries them on. *)
  let discard_stream_for_replacement () =
    Pacing.restart pacing;
    match stream_transport, !stream with
    | Some transport, Open { ts; card_ids; _ } ->
      remember_recarry card_ids;
      stream := Not_started;
      (match
         transport.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts ~chunks:[]
           ~blocks:[] ~session_status:Session_processing
       with
       | Ok () -> ()
       | Error error -> stream_failed ~call:"chat.stopStream" error);
      (match transport.delete_stream ~ts with
       | Ok () -> ()
       | Error error ->
         Log.Keeper.warn
           "keeper_chat_slack: chat.delete of replaced stream %s failed: %s" ts
           (Format.asprintf "%a" pp_error error))
    | Some transport, Stopped_by_user { ts; _ } ->
      stream := Not_started;
      (match
         transport.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts ~chunks:[]
           ~blocks:[] ~session_status:Session_processing
       with
       | Ok () -> ()
       | Error error -> stream_failed ~call:"chat.stopStream" error);
      (match transport.delete_stream ~ts with
       | Ok () -> ()
       | Error error ->
         Log.Keeper.warn
           "keeper_chat_slack: chat.delete of stopped stream %s failed: %s" ts
           (Format.asprintf "%a" pp_error error))
    | None, _
    | Some _, (Not_started | Finished | Unavailable) -> ()
  in
  (* Emit a live [Plan_update] chunk on an open [Task_display_plan] stream
     when its phase changes (e.g. entering or leaving tool approval wait). *)
  let emit_plan_update phase =
    match stream_transport, !stream with
    | Some transport, Open st ->
      if st.has_plan && st.plan_phase <> Some phase then
        (match
           transport.append_stream ~ts:st.ts
             ~chunks:[ Slack_chat_stream.Plan_update { title = plan_title phase } ]
         with
         | Ok () -> stream := Open { st with plan_phase = Some phase }
         | Error Slack_chat_stream.Stopped_by_user ->
           stream :=
             Stopped_by_user
               { ts = st.ts
               ; has_plan = st.has_plan
               ; plan_phase = st.plan_phase
               ; text_state = st.text_state
               }
         | Error
             (( Slack_chat_stream.Not_in_streaming_state
              | Slack_chat_stream.Streaming_mode_mismatch
              | Slack_chat_stream.Rate_limited _
              | Slack_chat_stream.Rejected _
              | Slack_chat_stream.Server_error _
              | Slack_chat_stream.Transport _ ) as error) ->
           stream_failed ~call:"chat.appendStream" error)
    | None, _
    | Some _, (Not_started | Finished | Unavailable | Stopped_by_user _) -> ()
  in
  (* A new stream carries every card still open, then [also] (or chronologically
     ordered recarried + open cards after a narration replacement). With none
     there is nothing to start. *)
  let start_with_cards transport ~also =
    let carried =
      match !recarry_card_ids with
      | [] -> Keeper_chat_slack_cards.open_cards !cards @ also
      | _ :: _ -> cards_for_fresh_stream ~also
    in
    match carried with
    | [] -> stream := Not_started
    | carried ->
      let phase =
        if !open_approvals <> [] || !awaiting_approval then Plan_awaiting_approval
        else Plan_working
      in
      let chunks =
        Slack_chat_stream.Plan_update { title = plan_title phase }
        :: task_chunks carried
      in
      (match transport.start_stream ~chunks with
       | Ok ts ->
         recarry_card_ids := [];
         mark_sent carried;
         stream :=
           Open
             { ts
             ; card_ids = List.map card_id carried
             ; has_plan = true
             ; plan_phase = Some phase
             ; text_state = No_text
             }
       | Error error ->
         (* A start Slack may have applied is not sent again: a second
            stream message would repeat the first. *)
         stream_failed ~call:"chat.startStream" error;
         stream := Unavailable)
  in
  (* Bring the cards [changed] onto Slack. A card closed on an earlier
     message stays there; a card still open was written again on this one. *)
  let show_cards changed =
    match stream_transport, changed with
    | None, _ | Some _, [] -> ()
    | Some transport, _ :: _ ->
      (match !stream with
       | Unavailable | Finished | Stopped_by_user _ ->
         (* The person stopped the stream: masc writes no more cards on it
            (RFC §3.3). *)
         ()
       | Not_started ->
         if List.exists card_is_open changed then start_with_cards transport ~also:[]
       | Open st ->
         let ts = st.ts and card_ids = st.card_ids in
         let on_message task = List.mem (card_id task) card_ids in
         let shown =
           List.filter (fun task -> on_message task || card_is_open task) changed
         in
         let added =
           List.filter (fun task -> not (on_message task)) shown
           |> List.map card_id
         in
         if shown = [] then ()
         else if List.length card_ids + List.length added > max_cards_per_message
         then begin
           (* Slack would drop the card past its limit: this message ends,
              with its cards as they now are, and a new one carries the open
              cards on. Keep the session [suspended] while an approval is
              pending, otherwise [processing]. *)
           mark_unsent (List.filter on_message shown);
           let held = unsent_cards card_ids in
           let rollover_status =
             if !open_approvals <> [] || !awaiting_approval then
               Session_suspended
             else Session_processing
           in
           let roll_over ~also =
             earlier_streams := ts :: !earlier_streams;
             start_with_cards transport ~also
           in
           match
             transport.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts
               ~chunks:(task_chunks held) ~blocks:[]
               ~session_status:rollover_status
           with
           | Ok () ->
             stopped_as rollover_status;
             mark_sent held;
             roll_over ~also:[]
           | Error Slack_chat_stream.Stopped_by_user ->
             stream :=
               Stopped_by_user
                 { ts
                 ; has_plan = st.has_plan
                 ; plan_phase = st.plan_phase
                 ; text_state = st.text_state
                 }
           | Error ((Slack_chat_stream.Not_in_streaming_state
                    | Slack_chat_stream.Rate_limited _) as error) ->
             stream_failed ~call:"chat.stopStream" error;
             roll_over ~also:(closed_cards held)
           | Error
               (( Slack_chat_stream.Streaming_mode_mismatch
                | Slack_chat_stream.Rejected _ ) as error) ->
             (* Slack took none of it: a stop with no card still ends the
                message, which would show streaming until Slack ends it. *)
             stream_failed ~call:"chat.stopStream" error;
             (match
                transport.stop_stream ~wait:Slack_chat_stream.Return_at_once ~ts
                  ~chunks:[] ~blocks:[] ~session_status:rollover_status
              with
              | Ok () -> stopped_as rollover_status
              | Error error -> stream_failed ~call:"chat.stopStream" error);
             roll_over ~also:(closed_cards held)
           | Error
               ((Slack_chat_stream.Server_error _ | Slack_chat_stream.Transport _) as
                error) ->
             (* The closed cards may or may not be on the ended message; a
                card shown complete twice is better than one left running. *)
             stream_failed ~call:"chat.stopStream" error;
             roll_over ~also:(closed_cards held)
         end
         else
           let plan_chunks, next_plan_phase =
             if st.has_plan
                && List.exists card_is_open shown
                && st.plan_phase <> Some Plan_working
                && !open_approvals = []
             then
               ( [ Slack_chat_stream.Plan_update { title = plan_title Plan_working } ]
               , Some Plan_working )
             else ([], st.plan_phase)
           in
           match
             transport.append_stream ~ts ~chunks:(plan_chunks @ task_chunks shown)
           with
           | Ok () ->
             mark_sent shown;
             stream :=
               Open
                 { st with
                   card_ids = card_ids @ added
                 ; plan_phase = next_plan_phase
                 }
           | Error Slack_chat_stream.Not_in_streaming_state ->
             (* Slack ends a stream 10 minutes after it starts. A card that
                closed without Slack taking it goes on the new message too:
                the ended one shows it as Slack left it. *)
             mark_unsent shown;
             earlier_streams := ts :: !earlier_streams;
             start_with_cards transport
               ~also:(closed_cards (unsent_cards (card_ids @ added)))
           | Error Slack_chat_stream.Stopped_by_user ->
             stream :=
               Stopped_by_user
                 { ts
                 ; has_plan = st.has_plan
                 ; plan_phase = st.plan_phase
                 ; text_state = st.text_state
                 }
           | Error
               (( Slack_chat_stream.Streaming_mode_mismatch
                | Slack_chat_stream.Rate_limited _
                | Slack_chat_stream.Rejected _
                | Slack_chat_stream.Server_error _
                | Slack_chat_stream.Transport _ ) as error) ->
             (* The message's last call carries these cards again. *)
             stream_failed ~call:"chat.appendStream" error;
             mark_unsent shown;
             stream := Open { st with card_ids = card_ids @ added })
  in
  (* Check the budget before rendering the growing draft, resolving
     mentions or parsing chart fences. The final write has its own path. *)
  let flush_live_text ~response () =
    match stream_transport, !stream with
    | None, _ | Some _, (Unavailable | Finished | Stopped_by_user _
                          | Open { text_state = Text_uncertain; _ }) -> ()
    | Some transport, (Not_started | Open { text_state = No_text | Streaming_text _; _ }) ->
      let method_pacing =
        match !stream with
        | Not_started -> start_pacing
        | Open _ | Finished | Unavailable | Stopped_by_user _ -> pacing
      in
      match Pacing.plan method_pacing Preview with
      | Merge | Wait _ -> ()
      | Send ->
      let flushable = without_trailing_space (Keeper_chat_reply_draft.stable_preview !draft) in
      if String.equal flushable "" then ()
      else
        let () = refresh_mentionable_if_idle () in
        (* A chart fence streams only once it is whole, and then as a chart
           at the end, not as code. *)
        let candidate_wire =
          markdown_of_text ~allow_subteam:true ~mentionable:!stream_mentionable
            (without_trailing_space
               (Keeper_chat_slack_chart.split ~open_fence:Hold flushable).text)
        in
        (* The limit as [reply_pieces] counts it, every mention escaped: text
           past the answer's first piece would not be its prefix. *)
        if String.equal candidate_wire ""
           || utf8_codepoint_count
                (markdown_of_text ~allow_subteam:false ~mentionable:[] flushable)
              > Slack_limits.markdown_text_chars
        then ()
        else
            match !stream with
            | Unavailable | Finished | Stopped_by_user _ -> ()
            | Not_started ->
              let recarried = cards_for_fresh_stream ~also:[] in
              let chunks, has_plan, plan_phase =
                match recarried with
                | [] ->
                  [ Slack_chat_stream.Markdown_text candidate_wire ], false, None
                | _ :: _ ->
                  let phase =
                    if Keeper_chat_slack_cards.open_cards !cards = []
                       && !open_approvals = []
                    then Plan_completed
                    else Plan_working
                  in
                  ( Slack_chat_stream.Plan_update { title = plan_title phase }
                    :: task_chunks recarried
                    @ [ Slack_chat_stream.Markdown_text candidate_wire ]
                  , true
                  , Some phase )
              in
              (match transport.start_stream ~chunks with
               | Ok ts ->
                 recarry_card_ids := [];
                 mark_sent recarried;
                 Pacing.sent pacing;
                 stream :=
                   Open
                     { ts
                     ; card_ids = List.map card_id recarried
                     ; has_plan
                     ; plan_phase
                     ; text_state =
                         Streaming_text { response; wire = candidate_wire }
                     }
               | Error error ->
                 stream_failed ~call:"chat.startStream" error;
                 stream := Unavailable)
            | Open st ->
              (match st.text_state with
               | Text_uncertain -> ()
               | No_text ->
                 let plan_chunks, next_plan_phase =
                   if st.has_plan
                      && Keeper_chat_slack_cards.open_cards !cards = []
                      && !open_approvals = []
                      && st.plan_phase <> Some Plan_completed
                   then
                     ( [ Slack_chat_stream.Plan_update
                           { title = plan_title Plan_completed }
                       ]
                     , Some Plan_completed )
                   else ([], st.plan_phase)
                 in
                 let chunks =
                   plan_chunks @ [ Slack_chat_stream.Markdown_text candidate_wire ]
                 in
                 (match transport.append_stream ~ts:st.ts ~chunks with
                  | Ok () ->
                    Pacing.sent pacing;
                    stream :=
                      Open
                        { st with
                          plan_phase = next_plan_phase
                        ; text_state =
                            Streaming_text { response; wire = candidate_wire }
                        }
                  | Error Slack_chat_stream.Stopped_by_user ->
                    stream :=
                      Stopped_by_user
                        { ts = st.ts
                        ; has_plan = st.has_plan
                        ; plan_phase = st.plan_phase
                        ; text_state = st.text_state
                        }
                  | Error Slack_chat_stream.Not_in_streaming_state ->
                    let carried = closed_cards (unsent_cards st.card_ids) in
                    earlier_streams := st.ts :: !earlier_streams;
                    stream := Not_started;
                    let start_chunks, has_plan, plan_phase =
                      match carried with
                      | [] ->
                        ( [ Slack_chat_stream.Markdown_text candidate_wire ]
                        , false
                        , None )
                      | _ :: _ ->
                        ( Slack_chat_stream.Plan_update
                            { title = plan_title Plan_completed }
                          :: task_chunks carried
                          @ [ Slack_chat_stream.Markdown_text candidate_wire ]
                        , true
                        , Some Plan_completed )
                    in
                    (match transport.start_stream ~chunks:start_chunks with
                     | Ok ts ->
                       mark_sent carried;
                       Pacing.sent pacing;
                       stream :=
                         Open
                           { ts
                           ; card_ids = List.map card_id carried
                           ; has_plan
                           ; plan_phase
                           ; text_state =
                               Streaming_text { response; wire = candidate_wire }
                           }
                     | Error error ->
                       stream_failed ~call:"chat.startStream" error;
                       stream := Unavailable)
                  | Error
                      (( Slack_chat_stream.Rate_limited _
                       | Slack_chat_stream.Rejected _
                       | Slack_chat_stream.Streaming_mode_mismatch ) as error) ->
                    stream_failed ~call:"chat.appendStream" error;
                    Pacing.sent pacing
                  | Error
                      (( Slack_chat_stream.Server_error _
                       | Slack_chat_stream.Transport _ ) as error) ->
                    stream_failed ~call:"chat.appendStream" error;
                    Pacing.sent pacing;
                    stream := Open { st with text_state = Text_uncertain })
               | Streaming_text { response = streamed_response; wire = streamed_wire } ->
                 if not (same_text_response streamed_response response) then ()
                 else if
                   String.length candidate_wire <= String.length streamed_wire
                   || not (String.starts_with ~prefix:streamed_wire candidate_wire)
                 then ()
                 else
                   let delta =
                     String.sub candidate_wire (String.length streamed_wire)
                       (String.length candidate_wire - String.length streamed_wire)
                   in
                   (match
                      transport.append_stream ~ts:st.ts
                        ~chunks:[ Slack_chat_stream.Markdown_text delta ]
                    with
                    | Ok () ->
                      Pacing.sent pacing;
                      stream :=
                        Open
                          { st with
                            text_state =
                              Streaming_text { response; wire = candidate_wire }
                          }
                    | Error Slack_chat_stream.Stopped_by_user ->
                      stream :=
                        Stopped_by_user
                          { ts = st.ts
                          ; has_plan = st.has_plan
                          ; plan_phase = st.plan_phase
                          ; text_state = st.text_state
                          }
                    | Error Slack_chat_stream.Not_in_streaming_state ->
                      remember_recarry st.card_ids;
                      stream := Not_started;
                      Pacing.restart pacing;
                      (match transport.delete_stream ~ts:st.ts with
                       | Ok () -> ()
                       | Error error ->
                         Log.Keeper.warn
                           "keeper_chat_slack: chat.delete of expired text stream %s failed: %s"
                           st.ts (Format.asprintf "%a" pp_error error))
                    | Error
                        (( Slack_chat_stream.Rate_limited _
                         | Slack_chat_stream.Rejected _
                         | Slack_chat_stream.Streaming_mode_mismatch ) as error) ->
                      stream_failed ~call:"chat.appendStream" error;
                      Pacing.sent pacing
                    | Error
                        (( Slack_chat_stream.Server_error _
                         | Slack_chat_stream.Transport _ ) as error) ->
                      stream_failed ~call:"chat.appendStream" error;
                      Pacing.sent pacing;
                      stream := Open { st with text_state = Text_uncertain }))
  in
  let current_stream () =
    match !stream with
    | Open { ts; card_ids; _ } -> Some (ts, card_ids)
    | Stopped_by_user { ts; _ } ->
      (* No card goes on a stream the person stopped. *)
      Some (ts, [])
    | Not_started | Finished | Unavailable -> None
  in
  (* The run leaves no message: every stream message it made goes. Each
     failure is logged; the first settles the run. *)
  let discard_streams () =
    recarry_card_ids := [];
    Pacing.restart pacing;
    match stream_transport with
    | None -> Ok ()
    | Some transport ->
      let current =
        match current_stream () with
        | Some (ts, _) ->
          stream := Finished;
          (* Slack refuses to delete a message that is still streaming
             ([cant_delete_message]) and deletes it once the stream stops,
             right after (RFC §6). The messages before it were stopped when
             the run moved on from them. *)
          (match
             transport.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts ~chunks:[]
               ~blocks:[] ~session_status:(terminal_session_status ())
           with
           | Ok () -> stopped_as (terminal_session_status ())
           | Error error -> stream_failed ~call:"chat.stopStream" error);
          [ ts ]
        | None -> []
      in
      let messages = List.rev_append !earlier_streams current in
      earlier_streams := [];
      List.fold_left
        (fun settled ts ->
          match transport.delete_stream ~ts with
          | Ok () -> settled
          | Error error ->
            Log.Keeper.warn "keeper_chat_slack: chat.delete of stream %s failed: %s" ts
              (Format.asprintf "%a" pp_error error);
            (match settled with
             | Ok () -> Error error
             | Error _ -> settled))
        (Ok ()) messages
  in
  (* The run's last call on its stream: [chunks] end it, after the cards
     whose latest state Slack has not taken, with [blocks] under them. *)
  let finish_stream transport ~ts ~card_ids ~chunks ~blocks =
    let held = task_chunks (unsent_cards card_ids) in
    let final_status = terminal_session_status () in
    match
      transport.stop_stream ~wait:Slack_chat_stream.Wait_once ~ts
        ~chunks:(held @ chunks) ~blocks ~session_status:final_status
    with
    | Ok () ->
      stream := Finished;
      stopped_as final_status;
      Ended_as_asked
    | Error error ->
      stream_failed ~call:"chat.stopStream" error;
      (match stream_refusal error with
       | Ended_by_slack ->
         stream := Finished;
         Refused
       | Method_paused -> Refused
       | Applied_nothing ->
         (* What the call carried goes out another way. The stream still
            ends, with its cards as they now are, or it would show streaming
            until Slack ends it. *)
         (match
            transport.stop_stream ~wait:Slack_chat_stream.Return_at_once ~ts
              ~chunks:held ~blocks:[] ~session_status:final_status
          with
          | Ok () ->
            stream := Finished;
            stopped_as final_status
          | Error error -> stream_failed ~call:"chat.stopStream" error);
         Refused
       | Maybe_applied error -> Failed error)
  in
  let post_piece ~mentionable ~event_blocks piece =
    let content = Keeper_chat_slack_chart.fallback_text piece in
    let blocks =
      final_message_blocks ~expand_images ~allow_subteam ~mentionable
        ~content:piece ~event_blocks
    in
    send_blocks ~content ~blocks
  in
  let terminal_plan_chunks ~has_plan ~plan_phase ~target_phase =
    if has_plan && plan_phase <> Some target_phase then
      [ Slack_chat_stream.Plan_update { title = plan_title target_phase } ]
    else []
  in
  (* A reply with no text: a status, or the links and media the turn made. *)
  let deliver_blocks ~blocks =
    if stream_has_markdown !stream then discard_stream_for_replacement ();
    let target_phase =
      if !awaiting_approval then Plan_awaiting_approval else Plan_completed
    in
    match stream_transport, !stream with
    | Some transport, Open { ts; card_ids; has_plan; plan_phase; text_state = _ } ->
      let chunks = terminal_plan_chunks ~has_plan ~plan_phase ~target_phase in
      (match finish_stream transport ~ts ~card_ids ~chunks ~blocks with
       | Ended_as_asked -> Ok ()
       | Refused -> send_blocks ~content:"" ~blocks
       | Failed error -> Error error)
    | Some transport, Stopped_by_user { ts; has_plan; plan_phase; text_state = _ } ->
      let chunks = terminal_plan_chunks ~has_plan ~plan_phase ~target_phase in
      (match finish_stream transport ~ts ~card_ids:[] ~chunks ~blocks with
       | Ended_as_asked -> Ok ()
       | Refused -> send_blocks ~content:"" ~blocks
       | Failed error -> Error error)
    | Some transport, Not_started ->
      (match cards_for_fresh_stream ~also:[] with
       | [] -> send_blocks ~content:"" ~blocks
       | recarried ->
         let start_chunks =
           Slack_chat_stream.Plan_update { title = plan_title target_phase }
           :: task_chunks recarried
         in
         (match transport.start_stream ~chunks:start_chunks with
          | Ok ts ->
            recarry_card_ids := [];
            mark_sent recarried;
            (match finish_stream transport ~ts ~card_ids:[] ~chunks:[] ~blocks with
             | Ended_as_asked -> Ok ()
             | Refused -> send_blocks ~content:"" ~blocks
             | Failed error -> Error error)
          | Error error ->
            stream_failed ~call:"chat.startStream" error;
            send_blocks ~content:"" ~blocks))
    | None, _ | Some _, (Finished | Unavailable) -> send_blocks ~content:"" ~blocks
  in
  (* [feedback] goes under the answer's last piece. *)
  let deliver_reply ~reply ~event_blocks ~feedback =
    match reply_pieces reply with
    | [] -> deliver_blocks ~blocks:event_blocks
    | head :: rest ->
      refresh_mentionable_if_idle ();
      let turn_mentionable = !stream_mentionable in
      let drawn = Keeper_chat_slack_chart.split ~open_fence:Keep head in
      let target_wire =
        markdown_wire ~allow_subteam ~mentionable:turn_mentionable drawn.text
      in
      let blocks = media_blocks_of_text ~expand_images head @ drawn.charts @ event_blocks in
      let head_feedback =
        match rest with
        | [] -> feedback
        | _ :: _ -> []
      in
      let deliver_on_fresh_stream transport =
        let recarried = cards_for_fresh_stream ~also:[] in
        let start_chunks, has_plan, plan_phase =
          match recarried with
          | [] -> text_chunks target_wire, false, None
          | _ :: _ ->
            ( Slack_chat_stream.Plan_update { title = plan_title Plan_completed }
              :: task_chunks recarried
              @ text_chunks target_wire
            , true
            , Some Plan_completed )
        in
        match start_chunks with
        | [] -> Head_not_sent No_stream
        | _ :: _ ->
          (match transport.start_stream ~chunks:start_chunks with
          | Ok ts ->
            recarry_card_ids := [];
            mark_sent recarried;
            stream :=
              Open
                { ts
                ; card_ids = List.map card_id recarried
                ; has_plan
                ; plan_phase
                ; text_state =
                    Streaming_text
                      { response = Keeper_chat_events.Server_text
                      ; wire = target_wire
                      }
                };
            (match
               finish_stream transport ~ts ~card_ids:[] ~chunks:[]
                 ~blocks:(blocks @ head_feedback)
             with
             | Ended_as_asked -> Head_sent (Ok ())
             | Refused ->
               (* The answer is on the message; the blocks Slack did not
                  take go on their own, without the buttons it may have
                  refused. *)
               (match blocks with
                | [] -> Head_sent (Ok ())
                | _ :: _ -> Head_sent (send_blocks ~content:"" ~blocks))
             | Failed error ->
               (* The answer is on the message already, and the blocks may
                  be too: they are not sent again. Slack ends the stream
                  within 10 minutes. *)
               Log.Keeper.warn
                 "keeper_chat_slack: the answer's stream did not stop: %s"
                 (Format.asprintf "%a" pp_error error);
               Head_sent (Ok ()))
          | Error error ->
            (match stream_refusal error with
             | Ended_by_slack | Method_paused | Applied_nothing ->
               stream_failed ~call:"chat.startStream" error;
               Head_not_sent No_stream
             | Maybe_applied error -> Head_sent (Error error)))
      in
      let finish_existing transport ~ts ~card_ids ~has_plan ~plan_phase ~text_state =
        let plan_chunks =
          terminal_plan_chunks ~has_plan ~plan_phase ~target_phase:Plan_completed
        in
        match text_state with
        | No_text ->
          (match
             finish_stream transport ~ts ~card_ids
               ~chunks:(plan_chunks @ text_chunks target_wire)
               ~blocks:(blocks @ head_feedback)
           with
           | Ended_as_asked -> Head_sent (Ok ())
           | Refused -> Head_not_sent After_refusal
           | Failed error -> Head_sent (Error error))
        | Streaming_text { wire; response = _ }
          when String.starts_with ~prefix:wire target_wire ->
          let suffix =
            String.sub target_wire (String.length wire)
              (String.length target_wire - String.length wire)
          in
          let text_chunks =
            if String.equal suffix "" then []
            else [ Slack_chat_stream.Markdown_text suffix ]
          in
          (match
             finish_stream transport ~ts ~card_ids
               ~chunks:(plan_chunks @ text_chunks)
               ~blocks:(blocks @ head_feedback)
           with
           | Ended_as_asked -> Head_sent (Ok ())
           | Refused ->
             if String.equal suffix "" then
               (match blocks with
                | [] -> Head_sent (Ok ())
                | _ :: _ -> Head_sent (send_blocks ~content:"" ~blocks))
             else begin
               (match transport.delete_stream ~ts with
                | Ok () -> ()
                | Error error ->
                  Log.Keeper.warn
                    "keeper_chat_slack: chat.delete of partial stream %s failed: %s"
                    ts (Format.asprintf "%a" pp_error error));
               Head_not_sent After_refusal
             end
           | Failed error -> Head_sent (Error error))
        | Streaming_text _ | Text_uncertain ->
          discard_stream_for_replacement ();
          deliver_on_fresh_stream transport
      in
      let head_delivery =
        match stream_transport, !stream with
        | Some transport, Open { ts; card_ids; has_plan; plan_phase; text_state } ->
          finish_existing transport ~ts ~card_ids ~has_plan ~plan_phase ~text_state
        | Some transport, Stopped_by_user { ts; has_plan; plan_phase; text_state } ->
          finish_existing transport ~ts ~card_ids:[] ~has_plan ~plan_phase ~text_state
        | Some transport, Not_started -> deliver_on_fresh_stream transport
        | None, _ | Some _, (Finished | Unavailable) ->
          Head_not_sent No_stream
      in
      let kept_feedback =
        match head_delivery with
        | Head_sent _ | Head_not_sent No_stream -> feedback
        | Head_not_sent After_refusal -> []
      in
      let post_piece = post_piece ~mentionable:turn_mentionable in
      let rec post_rest result pieces =
        match result, pieces with
        | Error _, _ | Ok (), [] -> result
        | Ok (), [ last ] -> post_piece ~event_blocks:kept_feedback last
        | Ok (), piece :: more -> post_rest (post_piece ~event_blocks:[] piece) more
      in
      (match head_delivery with
       | Head_sent result -> post_rest result rest
       | Head_not_sent reason ->
         let head_feedback =
           match reason, rest with
           | No_stream, [] -> feedback
           | No_stream, _ :: _ | After_refusal, ([] | _ :: _) -> []
         in
         post_rest (post_piece ~event_blocks:(event_blocks @ head_feedback) head) rest)
  in
  let deliver_notice notice =
    mark_unsent (Keeper_chat_slack_cards.fail_open !cards);
    if stream_has_markdown !stream then discard_stream_for_replacement ();
    match stream_transport, !stream with
    | Some transport, Open { ts; card_ids; _ } ->
      (match
         finish_stream transport ~ts ~card_ids ~chunks:[ notice_chunk notice ]
           ~blocks:[]
       with
       | Ended_as_asked -> Ok ()
       | Refused -> send_plain ~content:notice
       | Failed error -> Error error)
    | Some transport, Stopped_by_user { ts; _ } ->
      (match
         finish_stream transport ~ts ~card_ids:[] ~chunks:[ notice_chunk notice ]
           ~blocks:[]
       with
       | Ended_as_asked -> Ok ()
       | Refused -> send_plain ~content:notice
       | Failed error -> Error error)
    | Some transport, Not_started ->
      (match cards_for_fresh_stream ~also:[] with
       | [] -> send_plain ~content:notice
       | recarried ->
         let start_chunks =
           Slack_chat_stream.Plan_update { title = plan_title Plan_working }
           :: task_chunks recarried
           @ [ notice_chunk notice ]
         in
         (match transport.start_stream ~chunks:start_chunks with
          | Ok ts ->
            recarry_card_ids := [];
            mark_sent recarried;
            (match finish_stream transport ~ts ~card_ids:[] ~chunks:[] ~blocks:[] with
             | Ended_as_asked -> Ok ()
             | Refused -> send_plain ~content:notice
             | Failed error -> Error error)
          | Error error ->
            stream_failed ~call:"chat.startStream" error;
            send_plain ~content:notice))
    | None, _ | Some _, (Finished | Unavailable) -> send_plain ~content:notice
  in
  (* An interrupted turn -- the session's stop button, a dashboard stop, a
     Steer -- fails the switch this fiber runs on, so it leaves mid-wait
     without a terminal event. Its open cards end as errors and its stream
     stops; Slack would otherwise show it streaming until its 10 minutes run
     out. Slack does not move a session out of [processing] by itself, so
     the session is set [active] (or [closed] if explicitly closed) either way.
     Nothing here waits out a rate limit: each call ends within its request
     timeout. *)
  let close_interrupted () =
    clear_approval_waits ~outcome_label:"중단됨" ();
    let final_status = terminal_session_status () in
    (match stream_transport, current_stream () with
     | Some transport, Some (ts, card_ids) ->
       mark_unsent (Keeper_chat_slack_cards.fail_open !cards);
       (match
          transport.stop_stream ~wait:Slack_chat_stream.Return_at_once ~ts
            ~chunks:(task_chunks (unsent_cards card_ids))
            ~blocks:[] ~session_status:final_status
        with
        | Ok () ->
          stream := Finished;
          stopped_as final_status
        | Error error -> stream_failed ~call:"chat.stopStream" error)
     | None, _ | Some _, None -> ());
    end_activity ()
  in
  let rec loop () =
    match Keeper_chat_events.subscribe events with
    | Keeper_chat_events.Closed ->
        (* The turn closed the bus before any terminal event: there is no
           reply to deliver, so the stream goes away, and the turn layer is
           waiting on this result. The settlement names the missing terminal
           whatever the cleanup returns; a failed cleanup is logged. *)
        clear_approval_waits ~outcome_label:"연결 종료로 취소됨" ();
        (match discard_streams () with
         | Ok () -> ()
         | Error error ->
           Log.Keeper.warn
             "keeper_chat_slack: stream cleanup after a closed bus failed: %s"
             (Format.asprintf "%a" pp_error error));
        on_send_result
          (Error (Other "Keeper turn closed its event bus without a terminal event"));
        end_activity ()
    | Keeper_chat_events.Next event ->
    (* The internal bus retains private diagnostics. Project errors before
       formatting anything that can reach a channel or an accepted reply. *)
    let event = Keeper_chat_events.public_content ~redact_text:Fun.id event in
    (* Discard any live markdown narration stream before [show_cards] runs so
       pre-tool narration or a retired attempt's text never shares a stream
       with new tool cards. *)
    (match event with
     | Tool_call_start _ | Native_tool_start _
     | Agent_core_runtime_attempt_started _ ->
       if stream_has_markdown !stream then discard_stream_for_replacement ()
     | Text_delta _ | Text_message_start _ | Text_message_end | Reply_details _
     | Run_started _ | Run_finished _ | Event_error _
     | External_effect_completed _ | Provider_retry_observed _
     | Batch_bound _ | Continuation_checkpoint _
     | Agent_core_stream_connected | Agent_core_stream_message_start _
     | Agent_core_stream_message_delta _ | Agent_core_stream_message_stop _
     | Agent_core_stream_ping | Agent_core_content_block_start _
     | Model_content_activity _ | Agent_core_content_block_stop _
     | Agent_core_thinking_delta _ | Agent_core_thinking_snapshot _
     | Agent_core_thinking_signature_delta _ | Agent_core_media_delta _
     | Agent_core_stream_protocol_error _
     | Tool_call_admitted _ | Tool_call_args _ | Tool_call_args_snapshot _
     | Tool_call_end _ | Tool_result_ready _ | Native_tool_end _
     | Native_tool_progress _ | Tool_approval_requested _
     | Tool_approval_settled _ | Tool_transcript_committed _
     | Link_block _ | Attachment_emitted _ | Image_block _ | Status_block _
     | Audio_block _ | Tool_context_block _ -> ());
    Keeper_chat_tool_trail.on_event !tool_trail event;
    show_cards (Keeper_chat_slack_cards.on_event !cards ~trail:!tool_trail event);
    match event with
    | Text_delta {text; response} ->
        (match Keeper_chat_response_ownership.admit !ownership response with
         | Keeper_chat_response_ownership.Stale -> ()
         | Admitted admitted | Server_written admitted ->
           ownership := admitted;
           (match !stream with
            | Open { text_state = Streaming_text { response = prev; _ }; _ }
            | Stopped_by_user { text_state = Streaming_text { response = prev; _ }; _ }
              when not (same_text_response prev response) ->
              discard_stream_for_replacement ()
            | Open { text_state = Streaming_text _ | No_text | Text_uncertain; _ }
            | Stopped_by_user { text_state = Streaming_text _ | No_text | Text_uncertain; _ }
            | Not_started | Finished | Unavailable -> ());
           draft := Keeper_chat_reply_draft.append_text !draft ~response text;
           flush_live_text ~response ());
        loop ()
    | Text_message_end ->
        (* The reply is settled once, at Run_finished, from Reply_details. *)
        loop ()
    | Reply_details details ->
        (settled_by_effect :=
           match details.turn_outcome with
           | Keeper_turn_outcome.Terminal_effect_settled -> true
           | Keeper_turn_outcome.Visible_reply
           | Keeper_turn_outcome.No_visible_reply
           | Keeper_turn_outcome.Continuation_checkpoint
           | Keeper_turn_outcome.Input_restart
           | Keeper_turn_outcome.Awaiting_gate_approval -> false);
        (awaiting_approval :=
           match details.turn_outcome with
           | Keeper_turn_outcome.Awaiting_gate_approval -> true
           | Keeper_turn_outcome.Terminal_effect_settled
           | Keeper_turn_outcome.Visible_reply
           | Keeper_turn_outcome.No_visible_reply
           | Keeper_turn_outcome.Continuation_checkpoint
           | Keeper_turn_outcome.Input_restart -> false);
        draft := Keeper_chat_reply_draft.settle !draft details;
        answer_turn := Some details.turn_ref;
        loop ()
    | Run_finished { run_id = _ } ->
        settle_open_approval_messages ~outcome_label:"실행 종료로 취소됨" ();
        let final = final_reply () in
        let release = released final in
        let media_fallbacks, uploaded_media, first_media_error =
          match release with
          | Error _ ->
            drop_pending_media ~because:"the reply they go with was not released";
            ([], false, None)
          | Ok () when !settled_by_effect ->
            drop_pending_media
              ~because:"keeper_surface_post ended the turn; that post names the files it sends";
            ([], false, None)
          | Ok () -> flush_pending_media ()
        in
        let event_blocks = List.rev_map (fun block -> block.wire) !acc_blocks @ media_fallbacks in
        let result, visible =
          match release, final with
          | Error detail, _ -> Error (Other detail), false
          | Ok (), Some (Keeper_chat_blocks.Connector_text reply) ->
            (* The answer, and only the answer, can be rated. *)
            let feedback =
              match !answer_turn with
              | Some _ when reviewing -> []
              | None -> []
              | Some turn ->
                (match Slack_feedback.buttons_block ~keeper_name ~turn with
                 | Some block -> [ block ]
                 | None ->
                   Log.Keeper.warn
                     "keeper_chat_slack: no feedback buttons for %s: the value passes Slack's limit"
                     (Ids.Turn_ref.to_string turn);
                   [])
            in
            deliver_reply ~reply ~event_blocks ~feedback, true
          | Ok (), Some (Keeper_chat_blocks.Connector_status status) ->
            (* The status stands in for the turn's text as a block of its
               own. *)
            deliver_blocks ~blocks:(event_blocks @ [ status_block_json status ]), true
          | Ok (), (Some Keeper_chat_blocks.Connector_no_visible_reply | None) ->
            (match !settled_by_effect, event_blocks, uploaded_media, first_media_error with
             | false, _ :: _, _, _ ->
               (* Links, images and audio the turn produced still go out,
                  as Discord sends them when they arrive. *)
               deliver_blocks ~blocks:event_blocks, true
             | false, [], true, _ ->
               (* Local media files were already uploaded directly into the
                  thread; remove any empty tool-card stream. *)
               discard_streams (), true
             | false, [], false, Some err ->
               (* Every queued media upload failed with no fallback block and no
                  reply text: clean up any open stream and propagate the upload
                  failure instead of silently settling [Ok ()]. *)
               (match discard_streams () with
                | Ok () -> ()
                | Error cleanup_err ->
                  Log.Keeper.warn
                    "keeper_chat_slack: stream cleanup failed after media upload error: %s"
                    (Format.asprintf "%a" pp_error cleanup_err));
               Error err, true
             | true, _, _, _ | false, [], false, None ->
               (* The turn left no answer here: an external effect
                  delivered it, the Keeper chose silence, or the run ended
                  without one. The stream messages and their cards go away. *)
               discard_streams (), false)
        in
        settle_delivery result;
        (* Only text the channel received in full names the answer; a failed
           or partial send reports its result without it. *)
        (if visible then
           let answer =
             match result with
             | Ok () -> Keeper_chat_reply_draft.answer_turn !draft
             | Error _ -> None
           in
           on_visible_reply ~answer result);
        end_activity ();
        Keeper_chat_events.reader_gone events
    | External_effect_completed _ ->
        (* Reply_details names what the run delivers. A settled effect left
           nothing for this channel; a checkpoint that also posted still
           leaves its status here. *)
        loop ()
    | Event_error _ when reviewing ->
        drop_pending_media ~because:"the reviewed turn failed";
        settle_delivery (Error (Other "Slack turn ended before releasing an answer"));
        Keeper_chat_events.reader_gone events
    | Event_error { issue; _ } ->
        clear_approval_waits ~outcome_label:"오류로 취소됨" ();
        let result = deliver_notice (Keeper_chat_run_signal.failure_notice issue) in
        settle_delivery result;
        on_visible_reply ~answer:None result;
        end_activity ();
        Keeper_chat_events.reader_gone events
    | Run_started { run_id = _; thread_id = _ } ->
        clear_approval_waits ~outcome_label:"새 실행으로 취소됨" ();
        (match discard_streams () with
         | Ok () -> ()
         | Error error ->
           Log.Keeper.warn "keeper_chat_slack: stale stream cleanup failed: %s"
             (Format.asprintf "%a" pp_error error));
        stream := initial_stream;
        unsent := [];
        recarry_card_ids := [];
        Pacing.restart pacing;
        settled_by_effect := false;
        update_activity Session_processing;
        (* A new run's work is its own. *)
        tool_trail := Keeper_chat_tool_trail.for_channel ();
        cards := Keeper_chat_slack_cards.create ();
        draft := Keeper_chat_reply_draft.empty;
        answer_turn := None;
        acc_blocks := [];
        private_refs := [];
        drop_pending_media ~because:"a new run started before this one finished";
        ownership := Keeper_chat_response_ownership.create ();
        loop ()
    | Agent_core_runtime_attempt_started _ ->
        (* The interrupted attempt's text and blocks are dropped; its open
           cards ended as errors above. *)
        clear_approval_waits ~outcome_label:"재시도로 취소됨" ();
        (match !last_activity_status with
         | Some Session_suspended -> update_activity Session_processing
         | Some (Session_processing | Session_active | Session_closed) | None -> ());
        settled_by_effect := false;
        Pacing.restart pacing;
        ownership := Keeper_chat_response_ownership.retire_attempt !ownership;
        draft := Keeper_chat_reply_draft.attempt_restarted !draft;
        acc_blocks := [];
        private_refs := [];
        drop_pending_media ~because:"the runtime attempt restarted";
        loop ()
    | Tool_call_start _ | Native_tool_start _ ->
        (* The open response turned into a tool call: its text was narration
           and leaves the draft (any streamed narration was discarded above). *)
        draft := Keeper_chat_reply_draft.tool_call_started !draft;
        loop ()
    | Provider_retry_observed _ -> loop ()
    | Text_message_start { message_id = _; role = _ } -> loop ()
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
        loop ()
    | Agent_core_media_delta { media_type; media_ref; _ } ->
        let fallback_block =
          match
            Option.map Attachment_store.media_kind_of_mime
              (Attachment_store.mime_of_string media_type)
          with
          | Some Attachment_store.Image ->
            fallback_image_block_opt ~base_url ~url:media_ref ~caption:None
          | Some (Attachment_store.Audio | Attachment_store.Video | Attachment_store.Document)
          | None -> None
        in
        queue_or_emit_media_url ~url:media_ref ~title:None ~fallback_block;
        loop ()
    | Agent_core_stream_protocol_error error ->
        (* Interim stream diagnostics belong in the operator event journal /
           Dashboard / TUI and live task-card status, not as permanent plain
           messages in the user's Slack thread. *)
        Log.Keeper.warn ~keeper_name
          "keeper_chat_slack: stream protocol diagnostic: %s"
          (Keeper_chat_events.stream_protocol_error_summary error);
        loop ()
    | Tool_call_admitted _ | Tool_call_args _ | Tool_call_args_snapshot _
    | Tool_call_end _ | Tool_result_ready _ | Native_tool_end _
    | Native_tool_progress _ ->
        (* The task cards took these above. *)
        loop ()
    (* Move the agent session to [suspended] on [Tool_approval_requested].
       Recheck [post_approval] before handling any arguments or registering
       the prompt. Shared conversations use the dashboard or TUI.
       Replace the buttons via [chat.update] once settled unless the Slack
       gateway already claimed the single settlement update. *)
    | Tool_approval_requested
        { tool_call_id; approval_id; tool_call_name; args; question; because } ->
        if not (List.mem approval_id !open_approvals) then
          open_approvals := approval_id :: !open_approvals;
        emit_plan_update Plan_awaiting_approval;
        if not (String_map.mem approval_id !approval_messages) then begin
          match post_approval () with
          | None -> ()
          | Some post ->
            let redacted_args = redact args in
            let redacted_question = redact question in
            let redacted_because = redact because in
            (match
               Slack_tool_approval.prompt_blocks ~keeper_name ~approval_id
                 ~tool_call_name ~args:redacted_args ~question:redacted_question
                 ~because:redacted_because
             with
             | None ->
               Log.Keeper.warn
                 "keeper_chat_slack: approval prompt omitted (value passes Slack limit) approval_id=%s"
                 approval_id
             | Some blocks ->
               (match approval_context with
                | Some { channel_id; thread_ts } ->
                  Slack_tool_approval.register_prompt ~approval_id ~tool_call_id
                    ~keeper_name ~tool_call_name ~channel_id ?thread_ts
                    ~now:(now ()) ();
                  registered_approval_ids :=
                    approval_id :: !registered_approval_ids
                | None -> ());
               let content =
                 Slack_tool_approval.prompt_fallback_text ~tool_call_name
                   ~question:redacted_question
               in
               (* This authorization covers one attempt. A 429 leaves the
                  request available through the Dashboard or TUI. *)
               (match post ~wait:Slack_rest_client.Return_at_once ~content ~blocks with
                | Ok ts ->
                  approval_messages :=
                    String_map.add approval_id { ts; tool_call_name }
                      !approval_messages;
                  (match approval_context with
                   | Some _ ->
                     Slack_tool_approval.attach_message_ts ~approval_id
                       ~message_ts:ts
                   | None -> ())
                | Error error ->
                  (match approval_context with
                   | Some _ ->
                     Slack_tool_approval.remove_prompt ~approval_id;
                     registered_approval_ids :=
                       List.filter
                         (fun id -> not (String.equal id approval_id))
                         !registered_approval_ids
                   | None -> ());
                  Log.Keeper.warn
                    "keeper_chat_slack: failed to post tool approval prompt approval_id=%s: %s"
                    approval_id (Format.asprintf "%a" pp_error error)))
        end;
        update_activity Session_suspended;
        loop ()
    | Tool_approval_settled { tool_call_id = _; approval_id; outcome } ->
        open_approvals :=
          List.filter (fun id -> not (String.equal id approval_id)) !open_approvals;
        let global_prompt =
          match approval_context with
          | Some _ ->
            registered_approval_ids :=
              List.filter
                (fun id -> not (String.equal id approval_id))
                !registered_approval_ids;
            (match outcome with
             | Keeper_chat_events.Timed_out ->
               Slack_tool_approval.mark_timed_out ~now:(now ())
                 ~ttl_sec:Keeper_late_approval.ttl_sec ~approval_id
             | Keeper_chat_events.Answered_approve
             | Keeper_chat_events.Answered_deny
             | Keeper_chat_events.Remembered_approve
             | Keeper_chat_events.Remembered_deny
             | Keeper_chat_events.Displaced
             | Keeper_chat_events.Cancelled
             | Keeper_chat_events.Failed ->
               Slack_tool_approval.take_prompt ~approval_id)
          | None -> None
        in
        (match String_map.find_opt approval_id !approval_messages with
         | None -> ()
         | Some { ts; tool_call_name } ->
           approval_messages := String_map.remove approval_id !approval_messages;
           let skip_update =
             match global_prompt with
             | Some { Slack_tool_approval.settlement = Settled_via_slack _; _ } ->
               true
             | Some
                 { Slack_tool_approval.settlement =
                     Open | Timed_out_pending_late _
                 ; _ }
             | None -> false
           in
           if not skip_update then
             update_posted_approval ~ts ~tool_call_name
               ~outcome_label:(approval_settlement_label outcome) ~actor:None);
        (match !open_approvals with
         | [] ->
           emit_plan_update Plan_working;
           (match !last_activity_status with
            | Some Session_suspended -> update_activity Session_processing
            | Some (Session_processing | Session_active | Session_closed) | None -> ())
         | _ :: _ -> ());
        loop ()
    | Tool_transcript_committed _ ->
        loop ()
    | Link_block { url; title; description; image = _ } ->
        acc_blocks :=
          add_block !acc_blocks
            { wire = link_block_json ~url ~title ~description
            ; shown = Link { destination = Keeper_chat_review.destination url; title; description }
            };
        loop ()
    | Attachment_emitted { attachment_id; role; tool_call_id = _; caption } ->
        protect attachment_id;
        (* A tool's files come from the call's own record of what it stored,
           so the reply carries the images, voice and music this turn made.
           The asker's upload is never sent back. *)
        (match role with
         | Keeper_chat_events.Attachment_user -> ()
         | Keeper_chat_events.Attachment_tool
         | Keeper_chat_events.Attachment_assistant ->
           (match upload_file, base_path with
            | Some _, Some bp ->
              let title = Option.map redact caption in
              (match
                 reply_attachment ~base_path:bp ~keeper_name ~title
                   attachment_id
               with
               | Some item -> queue_media item
               | None -> ())
            | Some _, None | None, (Some _ | None) -> ()));
        loop ()
    | Image_block { url; caption } ->
        let fallback_block = fallback_image_block_opt ~base_url ~url ~caption in
        let title = Option.map redact caption in
        queue_or_emit_media_url ~url ~title ~fallback_block;
        loop ()
    | Status_block { kind = _ } ->
        (* The server sends a status block only after Reply_details with the
           same outcome, and Run_finished delivers that outcome's status from
           {!Keeper_chat_blocks.connector_projection}. *)
        loop ()
    | Audio_block { token; mime = _; message_text; duration_sec = _ } ->
        protect token;
        let fallback_block =
          fallback_audio_block_opt ~base_url ~token ~message_text
        in
        let local_item =
          match upload_file, base_path with
          | Some _, Some bp ->
            load_local_audio_clip ~base_path:bp ~keeper_name ~message_text token
          | Some _, None | None, (Some _ | None) -> None
        in
        (match local_item with
         | Some item -> queue_media { item with fallback_block }
         | None ->
           Option.iter
             (fun block -> acc_blocks := add_block !acc_blocks block)
             fallback_block);
        loop ()
    | Tool_context_block _ -> loop ()
  in
  match loop () with
  | () -> ()
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    Eio.Cancel.protect close_interrupted;
    Printexc.raise_with_backtrace exn backtrace

let stream_recipient ~direct_messages_team_id ~team_id ~user_id =
  match direct_messages_team_id, team_id with
  | Some _, (Some _ | None) -> Some Slack_chat_stream.Direct_message
  | None, Some team_id when not (String.equal user_id "") ->
    Some (Slack_chat_stream.Channel_member { user_id; team_id })
  | None, (Some _ | None) -> None

let initial_session_title_of_turn ~direct_messages_team_id ~thread_ts
    ~external_message_id ~prompt =
  match direct_messages_team_id, thread_ts, external_message_id with
  | Some _, Some t_ts, Some msg_ts when String.equal t_ts msg_ts ->
    Slack_chat_stream.session_title_of_prompt prompt
  | (Some _ | None), (Some _ | None), (Some _ | None) -> None

let task_display_mode_of_chunks chunks =
  if
    List.exists
      (function
        | Slack_chat_stream.Task_update _ | Slack_chat_stream.Plan_update _ -> true
        | Slack_chat_stream.Markdown_text _ -> false)
      chunks
  then Some Slack_chat_stream.Task_display_plan
  else None

let make_initial_title_status_sender ?initial_session_title ~send () =
  let pending_initial_title = ref initial_session_title in
  fun ~status ->
    let title =
      match status, !pending_initial_title with
      | Session_processing, Some value ->
        pending_initial_title := None;
        Some value
      | (Session_active | Session_suspended | Session_closed), (Some _ | None)
      | Session_processing, None ->
        None
    in
    send ?title ~status ()

let adapter_loop ~clock ~token ~channel ?thread_ts ?recipient
    ?initial_session_title ?(interactive_tool_approval = fun () -> false) ~keeper_name
    ~mentionable ?(extra_mentionable = fun () -> []) ~events ?base_path
    ?base_url ~release_reply ?on_visible_reply ?on_send_result () =
  let current_mentionable () =
    merge_mentionable mentionable (extra_mentionable ())
  in
  let session_closed, clear_closed =
    match release_reply, thread_ts with
    | None, Some thread_ts ->
      clear_session_closed ~keeper_name ~channel_id:channel ~thread_ts;
      ( (fun () -> is_session_closed ~keeper_name ~channel_id:channel ~thread_ts)
      , fun () -> clear_session_closed ~keeper_name ~channel_id:channel ~thread_ts )
    | Some _, _ | None, None -> (fun () -> false), fun () -> ()
  in
  let upload_file =
    match base_path with
    | None -> None
    | Some _ ->
      Some
        (fun ~filename ~title ~content_type ~bytes ->
           Slack_rest_client.upload_file ~clock
             ~timeout_sec:(Env_config_slack.upload_timeout_sec ()) ~token
             ~channel_id:channel ?thread_ts ?title ~content_type ~filename ~bytes ())
  in
  let set_activity_status =
    match thread_ts with
    | Some thread_ts ->
        Some
          (make_initial_title_status_sender ?initial_session_title
             ~send:(fun ?title ~status () ->
               set_session_status ~clock ~token ~channel ~thread_ts ?title ~status ())
             ())
    | None ->
        Log.Keeper.debug
          "keeper_chat_slack: agent session status unavailable without thread_ts";
        None
  in
  let stream_transport =
    match thread_ts, recipient with
    | Some thread_ts, Some recipient ->
      Some
        { start_stream =
            (fun ~chunks ->
              let task_display_mode = task_display_mode_of_chunks chunks in
              Slack_chat_stream.start ~clock ~wait:Slack_chat_stream.Wait_once ~token
                ~channel_id:channel ~thread_ts ~recipient ?task_display_mode ~chunks ())
        ; append_stream =
            (fun ~ts ~chunks ->
              Slack_chat_stream.append ~clock ~wait:Slack_chat_stream.Return_at_once
                ~token ~channel_id:channel ~ts ~chunks ())
        ; stop_stream =
            (fun ~wait ~ts ~chunks ~blocks ~session_status ->
              Slack_chat_stream.stop ~clock ~wait ~token ~channel_id:channel ~ts
                ~chunks ~blocks:(limit_blocks_for_slack blocks) ~session_status ())
        ; delete_stream =
            (fun ~ts -> delete_message ~clock ~token ~channel ~message_id:ts ())
        }
    | None, _ | Some _, None ->
      (* Slack streams only as a reply in a thread, and a channel stream
         names its recipient; without them the reply is a plain message. *)
      Log.Keeper.debug
        "keeper_chat_slack: no stream without a thread_ts and a recipient";
      None
  in
  let post_approval () =
    if interactive_tool_approval () then
      Some (fun ~wait ~content ~blocks ->
        post_message_with_blocks_ts ~wait ~clock ?thread_ts ~token ~channel ~content ~blocks ())
    else None
  in
  let update_approval ~ts ~content ~blocks =
    edit_message_with_blocks ~clock ~token ~channel ~ts ~content ~blocks ()
  in
  Fun.protect ~finally:clear_closed (fun () ->
    adapter_loop_with_transport ?stream_transport
      ~send_plain:(fun ~content ->
        send_message ~clock ?thread_ts ~token ~channel ~content ())
      ~send_blocks:(fun ~content ~blocks ->
        send_message_with_blocks ~clock ?thread_ts ~allow_subteam:(Option.is_none release_reply)
          ~mentionable:(if Option.is_none release_reply then current_mentionable () else []) ~token ~channel ~content
          ~blocks ())
      ~post_approval ~update_approval ~approval_context:{ channel_id = channel; thread_ts }
      ~keeper_name ~mentionable ~extra_mentionable ~events ?set_activity_status
      ~session_closed
      ?base_path ?upload_file ?base_url ?release_reply ?on_visible_reply
      ?on_send_result ())

module For_testing = struct
  type nonrec stream_transport = stream_transport =
    { start_stream :
        chunks:Slack_chat_stream.chunk list -> (string, Slack_chat_stream.error) result
    ; append_stream :
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        (unit, Slack_chat_stream.error) result
    ; stop_stream :
        wait:Slack_chat_stream.rate_limit_wait ->
        ts:string ->
        chunks:Slack_chat_stream.chunk list ->
        blocks:Yojson.Safe.t list ->
        session_status:session_status ->
        (unit, Slack_chat_stream.error) result
    ; delete_stream : ts:string -> (unit, error) result
    }

  let escape_mrkdwn_text = escape_mrkdwn_text
  let truncate_to_limit = truncate_to_limit
  let limit_blocks_for_slack = limit_blocks_for_slack
  let public_voice_audio_url = public_voice_audio_url
  let link_block_json = link_block_json
  let image_block_json = image_block_json
  let audio_block_json = audio_block_json
  let content_blocks_of_text ?(allow_subteam = true) ?(mentionable = []) text =
    content_blocks_of_text ~allow_subteam ~mentionable text
  let message_blocks_of_text = message_blocks_of_text
  let final_message_blocks =
    final_message_blocks ~expand_images:true ~allow_subteam:true ~mentionable:[]
  let build_session_status_body = build_session_status_body
  let task_display_mode_of_chunks = task_display_mode_of_chunks
  let make_initial_title_status_sender = make_initial_title_status_sender
  let build_message_body = build_message_body
  let is_session_closed = is_session_closed
  let clear_session_closed = clear_session_closed

  let adapter_loop ~keeper_name ?(mentionable = []) ?extra_mentionable ~events
      ?stream_transport ~send_plain
      ~send_blocks ?post_approval ?update_approval ?approval_channel_id
      ?set_activity_status ?session_closed ?now ?base_path ?upload_file
      ?base_url ?release_reply ?on_visible_reply ?on_send_result () =
    let approval_context =
      Option.map
        (fun channel_id -> { channel_id; thread_ts = None })
        approval_channel_id
    in
    adapter_loop_with_transport ~keeper_name ~mentionable ?extra_mentionable
      ~events ?stream_transport
      ~send_plain ~send_blocks ~post_approval:(fun () -> post_approval) ?update_approval
      ?approval_context ?set_activity_status ?session_closed ?now ?base_path
      ?upload_file ?base_url ?release_reply ?on_visible_reply ?on_send_result ()
end
