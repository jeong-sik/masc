(** Keeper_chat_slack — Slack delivery adapter for keeper chat events. *)

type error = Slack_rest_client.error =
  | Delivery_withdrawn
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
  | Delivery_withdrawn -> Slack_rest_client.pp_error fmt Delivery_withdrawn
  | Network failure ->
    Format.fprintf fmt "Network: %s" (Masc_http_client.failure_to_string failure)
  | Http_status { code; _ } -> Format.fprintf fmt "HTTP %d" code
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
  | (Delivery_withdrawn | Network _ | Http_status _ | Other _) as error -> Format.asprintf "%a" pp_error error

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

let message_body_json ~channel ~content ~blocks ?thread_ts () =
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

let set_session_status ?authorize ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ?title ~token ~channel ~thread_ts ~status () =
  Slack_chat_stream.set_session_status ?authorize ?clock ~timeout_sec
    ~wait:Slack_chat_stream.Return_at_once ~token ~channel_id:channel
    ~thread_ts ?title ~status ()
  |> Result.map_error error_of_stream

let merge_mentionable base extra =
  match extra with
  | [] -> base
  | _ :: _ -> List.sort_uniq String.compare (base @ extra)

let build_message_body
    ?thread_ts ?(allow_subteam = false) ?(mention_user_ids = []) ?(mentionable = [])
    ~channel ~content ~blocks () =
  let fallback_content, first_line =
    (* A chart label can be a literal Slack id. The fallback combines
       data with prose. Only the authored block can address a reader, so
       the first line names everyone. *)
    if List.exists (fun block ->
        Json_util.assoc_string_opt "type" block = Some "data_visualization") blocks
    then (Keeper_chat_slack_text.escape_mrkdwn_text content, mention_user_ids)
    else
      let mentionable = merge_mentionable mentionable mention_user_ids in
      ( Keeper_chat_slack_text.escape_keeping_mentions ~allow_subteam ~mentionable ~escape:Keeper_chat_slack_text.escape_mrkdwn_text content
      , Keeper_chat_slack_text.uncalled ~mention_user_ids content )
  in
  let content =
    match first_line with
    | [] -> fallback_content
    | user_ids ->
      let mentions =
        user_ids |> List.map Keeper_chat_slack_text.mention_of_slack_id |> String.concat " "
      in
      mentions ^ "\n" ^ fallback_content
  in
  let content = Slack_limits.cut ~limit:Keeper_chat_slack_text.slack_post_text_limit content in
  let blocks = Keeper_chat_slack_blocks.limit_blocks_for_slack blocks in
  message_body_json ~channel ~content ~blocks ?thread_ts ()

let send_message_with_blocks ?on_post ?authorize ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ?thread_ts ?allow_subteam ?mention_user_ids ?mentionable
    ~token ~channel ~content ~blocks () =
  let body_json =
    build_message_body ?thread_ts ?allow_subteam ?mention_user_ids ?mentionable
      ~channel ~content:(Keeper_chat_slack_text.redact content) ~blocks ()
  in
  match Slack_rest_client.post_message_body ?on_post ?authorize ?clock ~timeout_sec ~token body_json with
  | Ok ts -> Ok ts
  | Error error ->
      Log.Keeper.warn "keeper_chat_slack: post failed: %s"
        (Format.asprintf "%a" pp_error error);
      Error error

let send_message ~on_post ?authorize ?clock ?timeout_sec ?thread_ts ~token ~channel ~content () =
  send_message_with_blocks ~on_post ?authorize ?clock ?timeout_sec ?thread_ts
    ~token ~channel ~content ~blocks:[] ()
  |> Result.map ignore

let post_message_with_blocks_ts ?on_post ?authorize ?wait ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ?thread_ts ~token ~channel ~content ~blocks () =
  let body_json = build_message_body ~channel ~content ~blocks ?thread_ts () in
  match Slack_rest_client.post_message_body ?on_post ?authorize ?wait ?clock ~timeout_sec ~token body_json with
  | Ok ts -> Slack_rest_client.require_message_ts ts
  | Error error ->
      Log.Keeper.warn "keeper_chat_slack: interactive message %s"
        (Format.asprintf "%a" pp_error error);
      Error error

let edit_message_with_blocks ?authorize ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel ~ts ~content ~blocks () =
  let content =
    Keeper_chat_slack_text.redact content |> Slack_limits.cut ~limit:Keeper_chat_slack_text.slack_status_limit
  in
  let blocks = Keeper_chat_slack_blocks.limit_blocks_for_slack blocks in
  Slack_rest_client.edit_message ?authorize ?clock ~timeout_sec ~token ~channel_id:channel
    ~ts ~text:content ~blocks ()

let delete_message ?authorize ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel ~message_id () =
  Slack_rest_client.delete_message ?authorize ?clock ~timeout_sec ~token ~channel_id:channel
    ~ts:message_id ()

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
