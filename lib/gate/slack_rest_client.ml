(* Slack_rest_client — outbound Slack Web API (chat.postMessage, reactions.add,
   auth.test, users.info, files.info, conversations.info,
   conversations.history and conversations.replies).

   Thin wrapper over {!Masc_http_client.request}, mirroring
   {!Discord_rest_client}. Slack uses a bot token ([xoxb-...]) for outbound
   REST, distinct from the app token ([xapp-...]) the Socket Mode client
   ({!Slack_socket_client}) uses for [apps.connections.open].

   Slack's response model differs from Discord's: every Web API call returns
   JSON [{ ok: bool, error?: string, ... }] with HTTP 200 even on logical
   failure. So the failure mode is [{ ok: false, error }] (typed as
   [Slack_api]), not HTTP status. *)

type refusal_outcome =
  | Applied_nothing
  | Refused_request
  | May_have_applied

type error =
  | Delivery_withdrawn
  | Network of Masc_http_client.failure
  | Http_status of { code : int; body : string }
  | Slack_api of
      { error : string
      ; messages : string list
      ; outcome : refusal_outcome
      }
  | Other of string

let pp_error fmt = function
  | Delivery_withdrawn -> Format.pp_print_string fmt "Slack delivery no longer authorized"
  | Network failure ->
    Format.fprintf fmt "network: %s" (Masc_http_client.failure_to_string failure)
  | Http_status { code; body } -> Format.fprintf fmt "http %d: %s" code body
  | Slack_api { error; _ } -> Format.fprintf fmt "slack api: %s" error
  | Other msg -> Format.fprintf fmt "other: %s" msg

(* Slack's own rule: of all [ok=false] codes, only these two may leave a call
   partly applied. Of the rest, the codes below say what is wrong is the
   request's own arguments or encoding, so the same request is refused again
   whatever the token, the channel or Slack's state; they are taken from the
   chat.postMessage error table (https://docs.slack.dev/reference/methods/chat.postMessage,
   read 2026-12-21). Every other code, an unknown one included, refused this
   time for a cause outside the request. Slack's codes are an open set, so
   this is the one place a code becomes a typed fact. *)
let refusal_outcome_of_code = function
  | "fatal_error" | "internal_error" -> May_have_applied
  | "agent_prompt_display_not_allowed" | "attachment_payload_limit_exceeded"
  | "cannot_reply_to_message" | "invalid_arg_name" | "invalid_arguments"
  | "invalid_array_arg" | "invalid_blocks" | "invalid_blocks_format"
  | "invalid_charset" | "invalid_form_data" | "invalid_metadata_format"
  | "invalid_metadata_schema" | "invalid_post_type" | "markdown_text_conflict"
  | "metadata_too_large" | "missing_argument" | "missing_post_type"
  | "msg_blocks_too_long" | "no_text" | "too_many_attachments"
  | "too_many_contact_cards" ->
    Refused_request
  | _ -> Applied_nothing

(* Slack's sentences add to its code and never replace it, so an answer
   whose metadata is missing or malformed has none: the code alone stands. *)
let response_messages json =
  match
    Option.bind
      (Gate_rest_json.object_field "response_metadata" json)
      (Gate_rest_json.string_list_field "messages")
  with
  | Some lines -> lines
  | None -> []

let refusal_of_code ?(messages = []) code =
  Slack_api { error = code; messages; outcome = refusal_outcome_of_code code }

(* An answer without Slack's code is not Slack's verdict: [Other], so a send
   that may have landed is never reported as refused. *)
let refusal_of_answer json =
  match Gate_rest_json.string_field "error" json with
  | Some code -> refusal_of_code ~messages:(response_messages json) code
  | None -> Other "ok=false without an error code"

(* Default outbound-request timeout. [Masc_http_client.request] applies a
   deadline only when a clock {b and} [timeout_sec > 0.0] are both supplied, so
   this default takes effect once a caller threads [~clock] (the in-process
   gateway does); clock-less callers keep the prior unbounded behavior. The
   socket client's [fetch_wss_url] uses it too. A file's download and upload
   take their time from runtime.toml's [slack_files] instead, passed in by
   their callers. *)
let default_http_timeout_sec = Masc_http_client.default_request_timeout_sec

let user_agent =
  Printf.sprintf
    "masc-slack-bot/%s (https://github.com/jeong-sik/masc)"
    Build_version.current
;;

let auth_headers ~token =
  [ ("Authorization", "Bearer " ^ token); ("User-Agent", user_agent) ]

(* [Safe_ops.parse_json_safe] is the parser for this shape: it trims, treats an
   empty body as an empty object, repairs UTF-8, and hands back the decoder's
   message. The copy that used to sit here did none of that and dropped the
   message, so a malformed connector response arrived as a bare [None]. *)
let parse_json_safe s = Gate_rest_json.parse ~context:"slack_rest_client" s

(* ---- One way to send a Slack Web API call ----
   Slack refuses a call past its rate limit with HTTP 429 and a Retry-After
   header in whole seconds, and applies nothing of a call it refused
   (https://docs.slack.dev/apis/web-api/rate-limits). So a call whose wait
   fits in its time waits once and goes again: the rule RFC
   a-slack-app-is-one-keepers-agent §3.8 set for reactions, now every
   call's. *)

let http_too_many_requests = 429

type send_effect =
  | Not_sent
  | Maybe_sent
  | Refused of { code : string }

let send_effect = function
  | Delivery_withdrawn -> Not_sent
  | Network failure ->
    (match Masc_http_client.reach_of_failure failure with
     | Masc_http_client.Not_sent -> Not_sent
     | Masc_http_client.Maybe_sent -> Maybe_sent)
  | Http_status { code; body = _ } ->
    (* Slack answers 429 before it runs the method. *)
    if code = http_too_many_requests then Not_sent else Maybe_sent
  | Slack_api { outcome = Applied_nothing; _ } -> Not_sent
  | Slack_api { outcome = Refused_request; error = code; messages = _ } -> Refused { code }
  | Slack_api { outcome = May_have_applied; _ } -> Maybe_sent
  | Other _ -> Maybe_sent

(* Retry-After holds whole seconds. *)
let retry_after_sec headers =
  List.find_map
    (fun (key, value) ->
       if String.equal (String.lowercase_ascii key) "retry-after" then
         match int_of_string_opt (String.trim value) with
         | Some seconds when seconds >= 0 -> Some (float_of_int seconds)
         | Some _ | None -> None
       else None)
    headers

type rate_limit_wait =
  | Wait_once
  | Return_at_once

type pause =
  { now : unit -> float
  ; sleep : float -> unit
  }

let resend_after_rate_limit ?authorize ~wait ~pause ~timeout_sec post =
  let post ~timeout_sec =
    match authorize with
    | Some allowed when not (allowed ()) -> Error Delivery_withdrawn
    | Some _ | None -> post ~timeout_sec
  in
  match pause with
  | None -> post ~timeout_sec
  | Some pause ->
    let started = pause.now () in
    (match post ~timeout_sec with
     | Ok (response : Masc_http_client.response)
       when response.status = http_too_many_requests ->
       (match wait, retry_after_sec response.headers with
        | Wait_once, Some seconds ->
          (* The second try gets what the first try and the wait left of the
             call's time, so a caller's deadline holds. It goes only when that
             is as long as the first try took: a shorter one would end as a
             timeout, which reads as "maybe applied", where the 429 says
             "applied nothing" and lets the caller send another way. *)
          let took = pause.now () -. started in
          let left = timeout_sec -. took -. seconds in
          if left > 0. && left >= took then (
            pause.sleep seconds;
            post ~timeout_sec:left)
          else Ok response
        | (Wait_once | Return_at_once), (Some _ | None) -> Ok response)
     | (Ok _ | Error _) as answer -> answer)
;;

let send ?authorize ?clock ~wait ~timeout_sec (url, headers, body) =
  resend_after_rate_limit ?authorize ~wait ~timeout_sec
    ~pause:
      (Option.map
         (fun clock ->
            { now = (fun () -> Eio.Time.now clock); sleep = Eio.Time.sleep clock })
         clock)
    (fun ~timeout_sec ->
       Masc_http_client.request ?clock ~timeout_sec ~method_:`POST ~url ~headers ~body ()
       |> Result.map_error (fun failure -> Network failure))
;;

let call ?authorize ?(wait = Wait_once) ?clock ~timeout_sec ~parse request =
  match send ?authorize ?clock ~wait ~timeout_sec request with
  | Error _ as error -> error
  | Ok (response : Masc_http_client.response) ->
    parse ~status:response.status ~body:response.body
;;

(* Slack fetches every link in a message an app posts unless the post says
   not to. A Keeper writes what masc posts, and a Keeper steered by a prompt
   injection can put workspace data in a URL; Slack's fetch would carry it out
   the moment the message lands, with no click. Slack's security guide asks
   for unfurling off on LLM-written messages ("Control outbound connections
   and link unfurling"). [unfurl_app_links] follows [unfurl_links] when
   omitted. Streamed messages are never unfurled by Slack. *)
let no_unfurl_fields =
  [ ("unfurl_links", `Bool false); ("unfurl_media", `Bool false) ]

let build_post_message_request ~token ~channel_id ~text ?thread_ts () =
  let url = Slack_web_method.(url Chat_post_message) in
  let headers = ("Content-Type", "application/json") :: auth_headers ~token in
  (* Slack owns Markdown parsing at this protocol boundary. Using its native
     [markdown_text] field preserves the authored document without a local,
     incomplete Markdown-to-mrkdwn heuristic. Slack rejects combining this
     field with [text] or [blocks], so this builder emits exactly one content
     representation.

     Slack reads [<@U…>] in Markdown as a mention. What goes out here answers
     a Slack guest, who can ask the Keeper to write one, so it calls nobody. *)
  let fields =
    [ ("channel", `String channel_id)
    ; ("markdown_text", `String (Slack_wire_text.without_mentions text)) ]
    @ no_unfurl_fields
  in
  let fields =
    match thread_ts with
    | None -> fields
    | Some ts -> ("thread_ts", `String ts) :: fields
  in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  (url, headers, body)

(* Slack returns HTTP 200 with [{ ok }] even on logical failure; after the
   transport-level 2xx check, branch on Slack's [ok] flag. *)
let parse_post_json_response ~body =
  match parse_json_safe body with
  | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
  | Ok json ->
    let ok =
      match Gate_rest_json.bool_field "ok" json with Some b -> b | None -> false
    in
    if not ok then
      Error (refusal_of_answer json)
    else
      (match Gate_rest_json.string_field "ts" json with
       | Some ts -> Ok ts
       | None -> Error (Other "ok=true but missing 'ts'"))

let parse_post_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else parse_post_json_response ~body

let send_message ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ~text ?thread_ts () =
  let (url, headers, body) =
    build_post_message_request ~token ~channel_id ~text ?thread_ts ()
  in
  call ?authorize ?clock ~timeout_sec ~parse:parse_post_response (url, headers, body)

let build_edit_message_request ~token ~channel_id ~ts ~text ?blocks () =
  let url = Slack_web_method.(url Chat_update) in
  let headers = ("Content-Type", "application/json") :: auth_headers ~token in
  let fields =
    [ ("channel", `String channel_id)
    ; ("ts", `String ts)
    ; ("text", `String text)
    ]
  in
  let fields =
    match blocks with
    | None -> fields
    | Some blocks -> fields @ [ ("blocks", `List blocks) ]
  in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  (url, headers, body)

let parse_ok_unit_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      let ok =
        match Gate_rest_json.bool_field "ok" json with Some b -> b | None -> false
      in
      if ok then Ok () else Error (refusal_of_answer json)

let parse_edit_message_response ~status ~body =
  parse_ok_unit_response ~status ~body

(* A body its caller built, as the Keeper builds blocks with a text
   fallback. Slack names the posted message by its [ts]. *)
let parse_post_body_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      (match Gate_rest_json.bool_field "ok" json with
       | Some true ->
         Ok
           (match Gate_rest_json.string_field "ts" json with
            | Some ts when String.trim ts <> "" -> Some ts
            | Some _ | None -> None)
       | Some false -> Error (refusal_of_answer json)
       | None -> Error (Other "missing ok in response"))

let post_message_body ?authorize ?wait ?clock ?(timeout_sec = default_http_timeout_sec) ~token body =
  let headers = ("Content-Type", "application/json") :: auth_headers ~token in
  call ?authorize ?wait ?clock ~timeout_sec ~parse:parse_post_body_response
    (Slack_web_method.(url Chat_post_message), headers, body)

let delete_message ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token ~channel_id
    ~ts () =
  let headers = ("Content-Type", "application/json") :: auth_headers ~token in
  let body =
    Yojson.Safe.to_string (`Assoc [ ("channel", `String channel_id); ("ts", `String ts) ])
  in
  call ?authorize ?clock ~timeout_sec ~parse:parse_ok_unit_response
    (Slack_web_method.(url Chat_delete), headers, body)

let edit_message ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ~ts ~text ?blocks () =
  let (url, headers, body) =
    build_edit_message_request ~token ~channel_id ~ts ~text ?blocks ()
  in
  call ?authorize ?clock ~timeout_sec ~parse:parse_edit_message_response (url, headers, body)

let build_post_ephemeral_request ~token ~channel_id ~user_id ~text ?thread_ts () =
  let url = Slack_web_method.(url Chat_post_ephemeral) in
  let headers = ("Content-Type", "application/json") :: auth_headers ~token in
  let fields =
    [ ("channel", `String channel_id)
    ; ("user", `String user_id)
    ; ("text", `String text)
    ]
  in
  let fields =
    match thread_ts with
    | None -> fields
    | Some ts -> fields @ [ ("thread_ts", `String ts) ]
  in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  (url, headers, body)

let parse_post_ephemeral_response ~status ~body =
  parse_ok_unit_response ~status ~body

let post_ephemeral ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ~user_id ~text ?thread_ts () =
  let (url, headers, body) =
    build_post_ephemeral_request ~token ~channel_id ~user_id ~text ?thread_ts ()
  in
  call ?authorize ?clock ~timeout_sec ~parse:parse_post_ephemeral_response (url, headers, body)

(* auth.test — resolve the bot's own identity. [user_id] gates inbound mention
   detection ([Slack_gateway_state.parse_envelope ~bot_user_id]) and [team_id]
   fills the Slack surface. Called at gateway start with the bot token
   ([xoxb-...]), and again while the failure may pass
   ([Slack_app.retryable]). Any other failure is non-fatal (the gateway still
   triggers on [app_mention] events, which are mentions by construction). *)
type auth_test_ok = {
  user_id : string;
  team_id : string option;
  team_name : string option;
  bot_id : string option;
  granted_scopes : string list option;
}

(* Slack names a token's scopes in the [x-oauth-scopes] header of its answer,
   comma-separated. No header is not the same as no scopes, so it stays
   [None]. *)
let granted_scopes_of_headers headers =
  List.find_map
    (fun (key, value) ->
       if String.equal (String.lowercase_ascii key) "x-oauth-scopes" then
         Some
           (String.split_on_char ',' value
            |> List.filter_map (fun scope ->
                 match String.trim scope with
                 | "" -> None
                 | scope -> Some scope))
       else None)
    headers

let build_auth_test_request ~token =
  let url = Slack_web_method.(url Auth_test) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  (url, headers, "")

let parse_auth_test_response ~status ~headers ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      match Gate_rest_json.bool_field "ok" json with
      | None -> Error (Other "auth.test requires a boolean 'ok'")
      | Some false ->
        Error (refusal_of_answer json)
      | Some true ->
        (match Gate_rest_json.string_field "user_id" json with
         | Some user_id ->
           let team_id = Gate_rest_json.string_field "team_id" json in
           let team_name =
             match Gate_rest_json.string_field "team" json with
             | Some name when String.trim name <> "" -> Some (String.trim name)
             | Some _ | None -> None
           in
           Ok
             { user_id
             ; team_id
             ; team_name
             ; bot_id = Gate_rest_json.string_field "bot_id" json
             ; granted_scopes = granted_scopes_of_headers headers
             }
         | None -> Error (Other "ok=true but missing 'user_id'"))

let auth_test ?(wait = Wait_once) ?clock ?(timeout_sec = default_http_timeout_sec) ~token () =
  match send ?clock ~wait ~timeout_sec (build_auth_test_request ~token) with
  | Error _ as error -> error
  | Ok (response : Masc_http_client.response) ->
    parse_auth_test_response ~status:response.status ~headers:response.headers
      ~body:response.body

(* users.info — resolve one user's profile names for inbound identity
   rendering (issue #28376). Slack Web API accepts form-encoded POST for this
   method; ids come from Slack's own events ([A-Z0-9], no URL escaping
   needed). A missing [users:read] scope surfaces as [Slack_api]. *)
type user_info_ok = {
  user_id : string;
  name : string option;
  real_name : string option;
  display_name : string option;
  team_id : string option;
  is_bot : bool option;
}

let is_form_unreserved = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '.' | '_' | '~' -> true
  | _ -> false

(* Percent-encode every byte outside RFC 3986 unreserved characters so
   application/x-www-form-urlencoded bodies never turn base64 '+', '/', or '='
   in Slack pagination cursors into spaces or parameter delimiters. *)
let form_pct_encode text =
  let buf = Buffer.create (String.length text) in
  String.iter
    (fun c ->
      if is_form_unreserved c then Buffer.add_char buf c
      else Buffer.add_string buf (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents buf

let form_encode params =
  params
  |> List.map (fun (k, v) -> form_pct_encode k ^ "=" ^ form_pct_encode v)
  |> String.concat "&"

let build_users_info_request ~token ~user_id =
  let url = Slack_web_method.(url Users_info) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  (url, headers, form_encode [ ("user", user_id) ])

let parse_users_info_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      let ok =
        match Gate_rest_json.bool_field "ok" json with Some b -> b | None -> false
      in
      if not ok then
        Error (refusal_of_answer json)
      else
        (match Gate_rest_json.object_field "user" json with
         | Some user ->
           (match Gate_rest_json.string_field "id" user with
            | Some user_id ->
              (* Blank profile fields are represented as absent, not as empty
                 labels a renderer would print verbatim. *)
              let non_blank = function
                | Some s when String.trim s <> "" -> Some s
                | Some _ | None -> None
              in
              let profile = Gate_rest_json.object_field "profile" user in
              let profile_field key =
                Option.bind profile (fun p ->
                  non_blank (Gate_rest_json.string_field key p))
              in
              Ok
                { user_id
                ; name = non_blank (Gate_rest_json.string_field "name" user)
                ; real_name = profile_field "real_name"
                ; display_name = profile_field "display_name"
                ; team_id = non_blank (Gate_rest_json.string_field "team_id" user)
                ; is_bot = Gate_rest_json.bool_field "is_bot" user
                }
            | None -> Error (Other "ok=true but missing user.id"))
         | None -> Error (Other "ok=true but missing 'user'"))

type conversation_info_ok = {
  channel_id : string;
  channel_name : string option;
  is_im : bool option;
}

let build_conversations_info_request ~token ~channel_id =
  let url = Slack_web_method.(url Conversations_info) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  (url, headers, form_encode [ ("channel", channel_id) ])

let parse_conversations_info_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      let ok =
        match Gate_rest_json.bool_field "ok" json with Some b -> b | None -> false
      in
      if not ok then
        Error (refusal_of_answer json)
      else
        (match Gate_rest_json.object_field "channel" json with
         | Some channel ->
           (match Gate_rest_json.string_field "id" channel with
            | Some channel_id ->
              (* A direct message has no [name]. Absent rather than blank, so a
                 renderer never prints an empty label where a channel goes. *)
              let channel_name =
                match Gate_rest_json.string_field "name" channel with
                | Some name when String.trim name <> "" -> Some name
                | Some _ | None -> None
              in
              Ok { channel_id; channel_name; is_im = Gate_rest_json.bool_field "is_im" channel }
            | None -> Error (Other "ok=true but missing channel.id"))
         | None -> Error (Other "ok=true but missing 'channel'"))

let conversations_info ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id () =
  let (url, headers, body) =
    build_conversations_info_request ~token ~channel_id
  in
  call ?clock ~timeout_sec ~parse:parse_conversations_info_response (url, headers, body)

type custom_emoji =
  { emoji_name : string
  ; alias_of : string option
  }

let build_emoji_list_request ~token =
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  (Slack_web_method.(url Emoji_list), headers, form_encode [])

(* Slack writes an alias as this and the other emoji's name, where any other
   emoji has the address of its image. *)
let emoji_alias_prefix = "alias:"

let custom_emoji_of_field (emoji_name, value) =
  match value with
  | `String value when String.starts_with ~prefix:emoji_alias_prefix value ->
    let start = String.length emoji_alias_prefix in
    Ok { emoji_name; alias_of = Some (String.sub value start (String.length value - start)) }
  | `String _ -> Ok { emoji_name; alias_of = None }
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    Error (Other (Printf.sprintf "ok=true but emoji %S is neither an image nor an alias" emoji_name))

let parse_emoji_list_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s)" msg))
    | Ok json ->
      (match Gate_rest_json.bool_field "ok" json with
       | Some true ->
         (match
            Option.map Gate_rest_json.to_yojson (Gate_rest_json.object_field "emoji" json)
          with
          | Some (`Assoc fields) ->
            List.fold_right
              (fun field rest ->
                 Result.bind rest (fun rest ->
                   Result.map (fun emoji -> emoji :: rest) (custom_emoji_of_field field)))
              fields (Ok [])
          | Some (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | None ->
            Error (Other "ok=true but missing 'emoji'"))
       | Some false | None -> Error (refusal_of_answer json))

let emoji_list ?clock ?(timeout_sec = default_http_timeout_sec) ~token () =
  let (url, headers, body) = build_emoji_list_request ~token in
  call ?clock ~timeout_sec ~parse:parse_emoji_list_response (url, headers, body)

let build_files_info_request ~token ~file_id =
  let url = Slack_web_method.(url Files_info) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  (url, headers, form_encode [ ("file", file_id) ])

let parse_files_info_response ~file_id ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s)" msg))
    | Ok json ->
      (match Gate_rest_json.bool_field "ok" json with
       | Some true ->
         (match Gate_rest_json.object_field "file" json with
          | None -> Error (Other "ok=true but missing 'file'")
          | Some file ->
            (match Slack_file_object.decode (Gate_rest_json.to_yojson file) with
             | Some file when String.equal file.if_id file_id -> Ok file
             | Some _ -> Error (Other "files.info returned a different file")
             | None -> Error (Other "ok=true but missing file.id")))
       | Some false | None -> Error (refusal_of_answer json))

let files_info ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token ~file_id () =
  let (url, headers, body) = build_files_info_request ~token ~file_id in
  call ?authorize ?clock ~timeout_sec ~parse:(parse_files_info_response ~file_id) (url, headers, body)

let users_info ?clock ?(timeout_sec = default_http_timeout_sec) ~token ~user_id
    () =
  let (url, headers, body) = build_users_info_request ~token ~user_id in
  call ?clock ~timeout_sec ~parse:parse_users_info_response (url, headers, body)

type bots_info_ok = {
  app_id : string;
  name : string option;
}

let parse_bots_info_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      let ok =
        match Gate_rest_json.bool_field "ok" json with Some b -> b | None -> false
      in
      if not ok then
        Error (refusal_of_answer json)
      else
        let bot = Gate_rest_json.object_field "bot" json in
        match Option.bind bot (Gate_rest_json.string_field "app_id") with
        | Some app_id when not (String.equal (String.trim app_id) "") ->
          let name =
            match Option.bind bot (Gate_rest_json.string_field "name") with
            | Some name when not (String.equal (String.trim name) "") -> Some (String.trim name)
            | Some _ | None -> None
          in
          Ok { app_id; name }
        | Some _ | None -> Error (Other "ok=true but missing bot.app_id")

let bots_info ?wait ?clock ?(timeout_sec = default_http_timeout_sec) ~token ~bot_id () =
  let url = Slack_web_method.(url Bots_info) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  let body = form_encode [ ("bot", bot_id) ] in
  call ?wait ?clock ~timeout_sec ~parse:parse_bots_info_response (url, headers, body)

(* ── conversations.history and conversations.replies: one message ──── *)

type history_message = {
  ts : string;
  user_id : string option;   (* Absent when the author is an app/bot. *)
  team_id : string option;   (* The writer's workspace: Slack_writer_team. *)
  bot_id : string option;    (* Present for app/bot authors. *)
  subtype : string option;   (* Present for message_changed, joins, … *)
  thread_ts : string option; (* Present when this is a thread reply. *)
  text : string;
  figures : string list;
}

type 'message messages_page = {
  messages : 'message list;
  (* The order Slack returns, which the type does not enforce.
     conversations.history is newest first. Slack's conversations.replies
     example shows the thread root first and the replies oldest first. *)
  has_more : bool;
  next_cursor : string option;      (* response_metadata.next_cursor. *)
}

type message_reaction = {
  reaction : string;
  count : int;
  users : string list;
}

type thread_message = {
  message : history_message;
  files : Slack_file_object.t list;
  reactions : message_reaction list;
}

type conversations_replies_ok = thread_message messages_page

let build_conversations_history_request ~token ~channel_id ?limit ?cursor () =
  let url = Slack_web_method.(url Conversations_history) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  let params = [ ("channel", channel_id) ] in
  let params =
    match limit with Some limit -> params @ [ ("limit", string_of_int limit) ] | None -> params
  in
  let params =
    match cursor with Some cursor -> params @ [ ("cursor", cursor) ] | None -> params
  in
  (url, headers, form_encode params)

(* Gate_rest_json exposes no array field; messages are destructured over
   Yojson with a local string extractor rather than widening the shared
   gate JSON surface for one caller. *)
let yojson_string_field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`String value) -> Some value
     | _ -> None)
  | _ -> None
;;

let yojson_list_field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`List items) -> items
     | Some _ | None -> [])
  | _ -> []
;;

(* Slack names the emoji and counts everyone who added it; an entry without
   either says nothing a reader can use. *)
let message_reaction_of_item item =
  match yojson_string_field "name" item, Json_util.assoc_member_opt "count" item with
  | Some reaction, Some (`Int count) ->
    let users =
      List.filter_map
        (function `String user -> Some user | _ -> None)
        (yojson_list_field "users" item)
    in
    Some { reaction; count; users }
  | Some _, (Some _ | None) | None, (Some _ | None) -> None
;;

let thread_message_of_item item message =
  { message
  ; files = List.filter_map Slack_file_object.decode (yojson_list_field "files" item)
  ; reactions = List.filter_map message_reaction_of_item (yojson_list_field "reactions" item)
  }
;;

(* How a page continues. A Keeper's read of a thread or a channel continues
   only by cursor, so a cursor is never dropped on a time flag, and its page
   is read strictly. *)
let messages_page fields messages =
  let more = List.assoc_opt "has_more" fields in
  let cursor = match List.assoc_opt "response_metadata" fields with
    | Some (`Assoc md) -> List.assoc_opt "next_cursor" md
    | _ -> None
  in
  let page has_more next_cursor = Ok { messages; has_more; next_cursor } in
  match cursor, more with
  | Some (`String s), _ when String.trim s <> "" -> page true (Some s)
  | _, Some (`Bool true) -> Error (Other "more messages remain but no usable next_cursor")
  | Some (`String ""), (Some (`Bool false) | None)
  | (None | Some `Null), Some (`Bool false) -> page false None
  | _ -> Error (Other "invalid page continuation")

let parse_messages_page ~decode ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      let ok = Gate_rest_json.bool_field "ok" json in
      if Option.is_none ok then
        Error (Other "ok must be a boolean")
      else if ok <> Some true then
        Error (refusal_of_answer json)
      else
        match Gate_rest_json.to_yojson json with
        | `Assoc fields ->
          let parse_messages items =
            let rec loop acc = function
              | [] -> Ok (List.rev acc)
              | item :: rest ->
                (match yojson_string_field "ts" item with
                 | Some ts when String.trim ts = "" ->
                   Error (Other "message without ts")
                 | Some ts ->
                   let msg =
                     { ts
                     ; user_id = yojson_string_field "user" item
                     ; team_id = Slack_writer_team.of_message item
                     ; bot_id = yojson_string_field "bot_id" item
                     ; subtype = yojson_string_field "subtype" item
                     ; thread_ts = yojson_string_field "thread_ts" item
                     ; text = Option.value ~default:"" (yojson_string_field "text" item)
                     ; figures = Slack_block_text.figures item
                     }
                   in
                   loop (decode item msg :: acc) rest
                 | None -> Error (Other "message without ts"))
            in
            loop [] items
          in
          let messages_res =
            match List.assoc_opt "messages" fields with
            | Some (`List items) -> parse_messages items
            | _ -> Error (Other "messages must be an array")
          in
          Result.bind messages_res (messages_page fields)
        | _ -> Error (Other "ok=true but response is not an object")

(* conversations.history read for a Keeper: one page of a channel, each
   message with its files and reactions, continued only by cursor. *)
type channel_messages_ok = thread_message messages_page

let parse_channel_messages_response ~status ~body =
  parse_messages_page ~decode:thread_message_of_item ~status ~body

let channel_messages ?clock ?(timeout_sec = default_http_timeout_sec) ~token ~channel_id
    ?limit ?cursor () =
  let (url, headers, body) =
    build_conversations_history_request ~token ~channel_id ?limit ?cursor ()
  in
  call ?clock ~timeout_sec ~parse:parse_channel_messages_response (url, headers, body)

(* ---- conversations.replies ----
   https://docs.slack.dev/reference/methods/conversations.replies — one thread,
   read when a Keeper asks for it. {!parse_messages_page} shares message
   decoding with conversations.history. Each method has its own continuation
   rules. The bot token needs the history scope of the conversation kind
   ([channels:history], [groups:history], [im:history], [mpim:history]). *)

let build_conversations_replies_request ~token ~channel_id ~thread_ts ?limit ?cursor () =
  let url = Slack_web_method.(url Conversations_replies) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  let params = [ ("channel", channel_id); ("ts", thread_ts) ] in
  let params =
    match limit with Some limit -> params @ [ ("limit", string_of_int limit) ] | None -> params
  in
  let params =
    match cursor with Some cursor -> params @ [ ("cursor", cursor) ] | None -> params
  in
  (url, headers, form_encode params)

let parse_conversations_replies_response ~status ~body =
  parse_messages_page ~decode:thread_message_of_item ~status ~body

let conversations_replies ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ~thread_ts ?limit ?cursor () =
  let (url, headers, body) =
    build_conversations_replies_request ~token ~channel_id ~thread_ts ?limit ?cursor ()
  in
  call ?clock ~timeout_sec ~parse:parse_conversations_replies_response (url, headers, body)

(* [ts] may be any message of a thread, and a message without one comes back
   alone. [oldest] and [latest] keep the rest of the thread out. *)
let build_thread_message_request ~token ~channel_id ~ts =
  let (url, headers, body) =
    build_conversations_replies_request ~token ~channel_id ~thread_ts:ts ()
  in
  let window = form_encode [ ("oldest", ts); ("latest", ts); ("inclusive", "true") ] in
  (url, headers, body ^ "&" ^ window)

let thread_message_at ?clock ?(timeout_sec = default_http_timeout_sec) ~token ~channel_id ~ts () =
  let (url, headers, body) = build_thread_message_request ~token ~channel_id ~ts in
  call ?clock ~timeout_sec ~parse:parse_conversations_replies_response (url, headers, body)

(* ---- reactions.add ----
   https://docs.slack.dev/reference/methods/reactions.add (JSON body accepted,
   bot scope reactions:write). Rate limits:
   https://docs.slack.dev/apis/web-api/rate-limits — HTTP 429 with a
   Retry-After header in seconds. *)

type reaction_name = Reaction_name of string

let reaction_name_of_string value =
  let value = String.trim value in
  let length = String.length value in
  (* A Slack message writes an emoji as :name:; the method takes the name. *)
  let name =
    if length >= 2 && value.[0] = ':' && value.[length - 1] = ':' then
      String.sub value 1 (length - 2)
    else value
  in
  let is_space = function ' ' | '\t' | '\n' | '\r' -> true | _ -> false in
  if String.equal name "" then
    Error "emoji must name a Slack emoji, such as thumbsup"
  else if name.[0] = ':' || name.[String.length name - 1] = ':' then
    Error
      (Printf.sprintf
         "emoji %S is not one Slack emoji name, such as thumbsup" value)
  else if String.exists is_space name then
    Error
      (Printf.sprintf
         "emoji %S is not one Slack emoji name, such as thumbsup" value)
  else Ok (Reaction_name name)

let reaction_name_to_string (Reaction_name name) = name

type reaction_outcome =
  | Reaction_added
  | Reaction_already_present

type add_reaction_error =
  | Rate_limited of { retry_after_sec : float option }
  | Server_error of { error : string }
  | Rejected of { error : string; messages : string list }
  | Transport of error

let pp_add_reaction_error fmt = function
  | Rate_limited { retry_after_sec = Some retry_after_sec } ->
    Format.fprintf fmt "slack api: ratelimited, retry after %.0fs" retry_after_sec
  | Rate_limited { retry_after_sec = None } ->
    Format.fprintf fmt "slack api: ratelimited, no Retry-After given"
  | Server_error { error } ->
    Format.fprintf fmt "slack api: %s (Slack may have applied part of the call)" error
  | Rejected { error; _ } -> Format.fprintf fmt "slack api: %s" error
  | Transport error -> pp_error fmt error

let add_reaction_error_reason = function
  | Rejected { messages; _ } as error ->
    String.concat "\n" (Format.asprintf "%a" pp_add_reaction_error error :: messages)
  | (Rate_limited _ | Server_error _ | Transport _) as error ->
    Format.asprintf "%a" pp_add_reaction_error error

type removal_outcome =
  | Reaction_removed
  | Reaction_already_absent

let reaction_request ~meth ~token ~channel_id ~timestamp ~name =
  let url = Slack_web_method.url meth in
  let headers = ("Content-Type", "application/json") :: auth_headers ~token in
  let body =
    Yojson.Safe.to_string
      (`Assoc
         [ ("channel", `String channel_id)
         ; ("timestamp", `String timestamp)
         ; ("name", `String (reaction_name_to_string name))
         ])
  in
  (url, headers, body)

let build_add_reaction_request = reaction_request ~meth:Slack_web_method.Reactions_add
let build_remove_reaction_request = reaction_request ~meth:Slack_web_method.Reactions_remove

(* reactions.add and reactions.remove answer alike. [already] is the code by
   which Slack says the message already stands as asked: [already_reacted] for
   an add, [no_reaction] for a remove. *)
let parse_reaction_response ~already ~changed ~unchanged
    (response : Masc_http_client.response) =
  let rate_limited () =
    Rate_limited { retry_after_sec = retry_after_sec response.headers }
  in
  if response.status = http_too_many_requests then Error (rate_limited ())
  else if response.status < 200 || response.status >= 300 then
    Error (Transport (Http_status { code = response.status; body = response.body }))
  else
    match parse_json_safe response.body with
    | Error msg ->
      Error
        (Transport
           (Other (Printf.sprintf "response rejected (%s): %s" msg response.body)))
    | Ok json ->
      (match
         Gate_rest_json.bool_field "ok" json, Gate_rest_json.string_field "error" json
       with
       | Some true, _ -> Ok changed
       | (Some false | None), Some code when String.equal code already -> Ok unchanged
       | (Some false | None), Some "ratelimited" -> Error (rate_limited ())
       | (Some false | None), Some error ->
         (match refusal_outcome_of_code error with
          | May_have_applied -> Error (Server_error { error })
          | Applied_nothing | Refused_request ->
            Error (Rejected { error; messages = response_messages json }))
       | (Some false | None), None -> Error (Transport (Other "ok=false without an error code")))

let parse_add_reaction_response =
  parse_reaction_response ~already:"already_reacted" ~changed:Reaction_added
    ~unchanged:Reaction_already_present

let parse_remove_reaction_response =
  parse_reaction_response ~already:"no_reaction" ~changed:Reaction_removed
    ~unchanged:Reaction_already_absent

(* A second try that finds the message already as asked answers
   [already_reacted] or [no_reaction], so it cannot apply the change twice. *)
let send_reaction_request ?authorize ?clock ~timeout_sec ~parse request =
  match send ?authorize ?clock ~wait:Wait_once ~timeout_sec request with
  | Error error -> Error (Transport error)
  | Ok response -> parse response

let add_reaction ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ~timestamp ~name () =
  build_add_reaction_request ~token ~channel_id ~timestamp ~name
  |> send_reaction_request ?authorize ?clock ~timeout_sec ~parse:parse_add_reaction_response

let remove_reaction ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ~timestamp ~name () =
  build_remove_reaction_request ~token ~channel_id ~timestamp ~name
  |> send_reaction_request ?authorize ?clock ~timeout_sec ~parse:parse_remove_reaction_response

(* ---- users.conversations ----
   https://docs.slack.dev/reference/methods/users.conversations — the
   conversations the bot is in. A token without the read scope of one type
   ([channels:read] public, [groups:read] private) gets [missing_scope] for
   the whole call, so a caller asks for one type at a time. *)

type conversation_type =
  | Public_channel
  | Private_channel

let conversation_type_to_string = function
  | Public_channel -> "public_channel"
  | Private_channel -> "private_channel"

type users_conversations_ok = {
  channels : (string * string) list;
  next_cursor : string option;
}

let users_conversations_page_limit = 200

let build_users_conversations_request ~token ~types ~cursor =
  let url = Slack_web_method.(url Users_conversations) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  let params =
    [ ("types", conversation_type_to_string types)
    ; ("exclude_archived", "true")
    ; ("limit", string_of_int users_conversations_page_limit)
    ]
  in
  let params =
    match cursor with Some cursor -> params @ [ ("cursor", cursor) ] | None -> params
  in
  (url, headers, form_encode params)

let parse_users_conversations_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      if Gate_rest_json.bool_field "ok" json <> Some true then Error (refusal_of_answer json)
      else
        (match Gate_rest_json.to_yojson json with
         | `Assoc fields ->
           (match List.assoc_opt "channels" fields with
            | Some (`List items) ->
              (* A channel without an id or a name cannot be named; its id
                 keeps standing in, as before this read. *)
              let channels =
                List.filter_map
                  (fun item ->
                     match yojson_string_field "id" item, yojson_string_field "name" item with
                     | Some id, Some name -> Some (id, name)
                     | (Some _ | None), (Some _ | None) -> None)
                  items
              in
              let next_cursor =
                match
                  Option.bind
                    (Gate_rest_json.object_field "response_metadata" json)
                    (Gate_rest_json.string_field "next_cursor")
                with
                | Some cursor when String.trim cursor <> "" -> Some cursor
                | Some _ | None -> None
              in
              Ok { channels; next_cursor }
            | Some _ | None -> Error (Other "channels must be an array"))
         | _ -> Error (Other "ok=true but response is not an object"))

let users_conversations ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~types ~cursor () =
  build_users_conversations_request ~token ~types ~cursor
  |> call ?clock ~timeout_sec ~parse:parse_users_conversations_response

(* ---- usergroups.list ----
   https://docs.slack.dev/reference/methods/usergroups.list — every user group
   of the token's workspace, in one answer. Needs [usergroups:read]. *)
type usergroup =
  { usergroup_id : string
  ; handle : string option
  ; group_name : string option
  }

let build_usergroups_list_request ~token =
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  (Slack_web_method.(url Usergroups_list), headers, form_encode [])

let parse_usergroups_list_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s)" msg))
    | Ok json ->
      if Gate_rest_json.bool_field "ok" json <> Some true then Error (refusal_of_answer json)
      else
        (match Gate_rest_json.to_yojson json with
         | `Assoc fields ->
           (match List.assoc_opt "usergroups" fields with
            | Some (`List items) ->
              (* A group without an id cannot be looked up, so it is left out;
                 its mention keeps standing as written. *)
              (* A blank field is no field: an empty handle gives way to the
                 group's name. *)
              let field name item =
                Option.bind (yojson_string_field name item) (fun value ->
                  if String.equal (String.trim value) "" then None else Some value)
              in
              Ok
                (List.filter_map
                   (fun item ->
                      Option.map
                        (fun usergroup_id ->
                           { usergroup_id
                           ; handle = field "handle" item
                           ; group_name = field "name" item
                           })
                        (field "id" item))
                   items)
            | Some _ | None -> Error (Other "usergroups must be an array"))
         | _ -> Error (Other "ok=true but response is not an object"))

let usergroups_list ?clock ?(timeout_sec = default_http_timeout_sec) ~token () =
  build_usergroups_list_request ~token
  |> call ?clock ~timeout_sec ~parse:parse_usergroups_list_response

(* ---- conversations.members ----
   https://docs.slack.dev/reference/methods/conversations.members — the user
   ids of one conversation's members, a page at a time. The bot token needs
   the read scope of the conversation's kind ([channels:read],
   [groups:read], [im:read], [mpim:read]). *)

type conversations_members_ok = {
  members : string list;
  next_cursor : string option;
}

(* Slack asks for pages under 1000 and recommends at most 200. *)
let conversations_members_page_limit = 200

let build_conversations_members_request ~token ~channel_id ~cursor =
  let url = Slack_web_method.(url Conversations_members) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  let params =
    [ ("channel", channel_id)
    ; ("limit", string_of_int conversations_members_page_limit)
    ]
  in
  let params =
    match cursor with Some cursor -> params @ [ ("cursor", cursor) ] | None -> params
  in
  (url, headers, form_encode params)

let parse_conversations_members_response ~status ~body =
  if status < 200 || status >= 300 then Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg -> Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      if Gate_rest_json.bool_field "ok" json <> Some true then Error (refusal_of_answer json)
      else
        (match Gate_rest_json.string_list_field "members" json with
         | None -> Error (Other "ok=true but members is not a list of strings")
         | Some members ->
           (* The documentation shows no last page; an empty or absent
              cursor ends the read either way. *)
           let next_cursor =
             match
               Option.bind
                 (Gate_rest_json.object_field "response_metadata" json)
                 (Gate_rest_json.string_field "next_cursor")
             with
             | Some cursor when String.trim cursor <> "" -> Some cursor
             | Some _ | None -> None
           in
           Ok { members; next_cursor })

let conversations_members ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ~cursor () =
  build_conversations_members_request ~token ~channel_id ~cursor
  |> call ?clock ~timeout_sec ~parse:parse_conversations_members_response

(* ---- Private file download (files:read) & SSRF guard ---- *)

type downloaded_file = {
  bytes : string;
  content_type : string option;
}

let max_download_redirects = 3

let is_ascii_alnum_lower = function
  | 'a' .. 'z' | '0' .. '9' -> true
  | _ -> false

let is_dns_label_char = function
  | 'a' .. 'z' | '0' .. '9' | '-' -> true
  | _ -> false

let is_valid_dns_label label =
  let len = String.length label in
  len >= 1
  && len <= 63
  && is_ascii_alnum_lower label.[0]
  && is_ascii_alnum_lower label.[len - 1]
  && String.for_all is_dns_label_char label

let is_slack_host host =
  let host = String.lowercase_ascii host in
  let len = String.length host in
  len > 0
  && host.[0] <> '.'
  && host.[len - 1] <> '.'
  && List.for_all is_valid_dns_label (String.split_on_char '.' host)
  && (String.equal host "slack.com"
      || String.ends_with ~suffix:".slack.com" host)

let has_only_url_chars raw =
  String.length raw > 0
  && (not (String.contains raw '\\'))
  && String.for_all (fun c -> Char.code c > 32 && Char.code c <> 127) raw

let validate_slack_file_url raw =
  if not (has_only_url_chars raw) then
    Error "Slack file URL contains invalid characters or is empty"
  else
    let uri = Uri.of_string raw in
    let scheme_ok =
      match Uri.scheme uri with
      | Some s -> String.equal (String.lowercase_ascii s) "https"
      | None -> false
    in
    let port_ok =
      match Uri.port uri with
      | None | Some 443 -> true
      | Some _ -> false
    in
    let host_ok =
      match Uri.host uri with
      | Some host -> is_slack_host host
      | None -> false
    in
    if not scheme_ok then Error "Slack file URL must use https"
    else if Option.is_some (Uri.userinfo uri) then
      Error "Slack file URL must not contain userinfo"
    else if Option.is_some (Uri.fragment uri) then
      Error "Slack file URL must not contain a fragment"
    else if not port_ok then Error "Slack file URL must use default port 443"
    else if not host_ok then
      Error "Slack file URL host must be slack.com or *.slack.com"
    else if String.equal (Uri.path uri) "" then
      Error "Slack file URL must carry a non-empty path"
    else Ok raw

let resolve_redirect_url ~base_url ~location =
  match validate_slack_file_url base_url with
  | Error _ as err -> err
  | Ok _ ->
    let location = String.trim location in
    if not (has_only_url_chars location) then
      Error "Slack redirect Location contains invalid characters or is empty"
    else
      let resolved =
        Uri.resolve "https" (Uri.of_string base_url) (Uri.of_string location)
        |> Uri.to_string
      in
      validate_slack_file_url resolved

let is_redirect_status code =
  code = 301 || code = 302 || code = 303 || code = 307 || code = 308

let header_value_ci headers name =
  let target = String.lowercase_ascii name in
  List.find_map
    (fun (key, value) ->
       if String.equal (String.lowercase_ascii key) target then Some value
       else None)
    headers

let normalize_content_type raw =
  let bare =
    match String.index_opt raw ';' with
    | Some idx -> String.sub raw 0 idx
    | None -> raw
  in
  let trimmed = String.lowercase_ascii (String.trim bare) in
  if String.equal trimmed "" then None else Some trimmed

let download_private_file ?authorize ?clock ?(timeout_sec = default_http_timeout_sec)
    ~token ~url ~max_bytes () =
  if max_bytes <= 0 then Error (Other "max_bytes must be positive")
  else
    match validate_slack_file_url url with
    | Error reason -> Error (Other reason)
    | Ok initial_url ->
      let deadline =
        Option.map (fun c -> Eio.Time.now c +. timeout_sec) clock
      in
      let rec fetch ~current_url ~remaining_redirects =
        let hop_timeout =
          match clock, deadline with
          | Some c, Some dl ->
            let remaining = dl -. Eio.Time.now c in
            (* The download's own deadline, across redirects: the next hop
               is not sent. *)
            if remaining <= 0.0 then
              Error
                (Other
                   (Printf.sprintf
                      "the Slack file download deadline of %gs passed before the next request"
                      timeout_sec))
            else Ok remaining
          | Some _, None | None, (Some _ | None) -> Ok timeout_sec
        in
        match hop_timeout with
        | Error _ as err -> err
        | Ok _ when not (Option.fold ~none:true ~some:(fun check -> check ()) authorize) ->
          Error Delivery_withdrawn
        | Ok hop_timeout_sec ->
          (match
             Masc_http_client.request ?clock ~timeout_sec:hop_timeout_sec
               ~max_body_bytes:max_bytes ~method_:`GET ~url:current_url
               ~headers:(auth_headers ~token) ()
           with
           | Error failure -> Error (Network failure)
           | Ok response ->
             if is_redirect_status response.status then
               if remaining_redirects <= 0 then
                 Error (Other "too many redirects downloading Slack file")
               else
                 (match header_value_ci response.headers "location" with
                  | None ->
                    Error
                      (Http_status { code = response.status; body = response.body })
                  | Some location ->
                    (match resolve_redirect_url ~base_url:current_url ~location with
                     | Error reason ->
                       Error (Other ("refused Slack file redirect: " ^ reason))
                     | Ok next_url ->
                       fetch ~current_url:next_url
                         ~remaining_redirects:(remaining_redirects - 1)))
             else if response.status < 200 || response.status >= 300 then
               Error (Http_status { code = response.status; body = response.body })
             else if String.length response.body > max_bytes then
               Error
                 (Other
                    (Printf.sprintf "Slack file exceeds %d byte limit" max_bytes))
             else
               let content_type =
                 Option.bind
                   (header_value_ci response.headers "content-type")
                   normalize_content_type
               in
               Ok { bytes = response.body; content_type })
      in
      fetch ~current_url:initial_url ~remaining_redirects:max_download_redirects

(* ---- External 3-step file upload (files:write) ---- *)

let max_files_per_upload = 10

type upload_url_ok = {
  upload_url : string;
  file_id : string;
}

type upload_file_spec = {
  filename : string;
  title : string option;
  content_type : string;
  bytes : string;
}

type completed_file_ref = {
  file_id : string;
  title : string option;
}

type upload_message =
  | Comment of string
  | Blocks of Yojson.Safe.t * Yojson.Safe.t list

let build_get_upload_url_request ~token ~filename ~length =
  let url = Slack_web_method.(url Files_get_upload_url_external) in
  let headers =
    ("Content-Type", "application/x-www-form-urlencoded; charset=utf-8")
    :: auth_headers ~token
  in
  let body =
    form_encode
      [ ("filename", filename); ("length", string_of_int length) ]
  in
  (url, headers, body)

let parse_get_upload_url_response ~status ~body =
  if status < 200 || status >= 300 then
    Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg ->
      Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      let ok =
        match Gate_rest_json.bool_field "ok" json with
        | Some b -> b
        | None -> false
      in
      if not ok then
        Error (refusal_of_answer json)
      else
        (match
           Gate_rest_json.string_field "upload_url" json,
           Gate_rest_json.string_field "file_id" json
         with
         | Some upload_url, Some file_id
           when String.trim upload_url <> "" && String.trim file_id <> "" ->
           (match validate_slack_file_url upload_url with
            | Ok validated_url -> Ok { upload_url = validated_url; file_id }
            | Error reason -> Error (Other ("invalid upload_url: " ^ reason)))
         | Some _, (Some _ | None) | None, (Some _ | None) ->
           Error (Other "ok=true but missing 'upload_url' or 'file_id'"))

let media_type_name_max_length = 127

let is_restricted_media_type_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
  | '!' | '#' | '$' | '&' | '-' | '^' | '_' | '.' | '+' -> true
  | _ -> false

let is_restricted_media_type_name name =
  let length = String.length name in
  length > 0
  && length <= media_type_name_max_length
  && (match name.[0] with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
      | _ -> false)
  && String.for_all is_restricted_media_type_char name

let validate_upload_content_type value =
  let trimmed = String.trim value in
  if String.equal trimmed "" then Ok "application/octet-stream"
  else
    match String.split_on_char '/' trimmed with
    | [ type_name; subtype_name ]
      when is_restricted_media_type_name type_name
           && is_restricted_media_type_name subtype_name ->
      Ok trimmed
    | [] | [ _ ] | _ :: _ :: _ ->
      Error "Slack upload content_type must be type/subtype (RFC 6838)"

let build_upload_binary_request ~upload_url
    ?(content_type = "application/octet-stream") ~bytes () =
  match validate_slack_file_url upload_url with
  | Error reason -> Error (Other ("invalid upload_url: " ^ reason))
  | Ok validated_url ->
    (match validate_upload_content_type content_type with
     | Error reason -> Error (Other ("invalid content_type: " ^ reason))
     | Ok validated_content_type ->
       let headers =
         [ ("Content-Type", validated_content_type); ("User-Agent", user_agent) ]
       in
       Ok (validated_url, headers, bytes))

let build_complete_upload_request ~token ~files ~channel_id ?thread_ts
    ?message () =
  let url = Slack_web_method.(url Files_complete_upload_external) in
  let headers =
    ("Content-Type", "application/json; charset=utf-8") :: auth_headers ~token
  in
  let files_json =
    `List
      (List.map
         (fun ({ file_id; title } : completed_file_ref) ->
            let fields = [ ("id", `String file_id) ] in
            let fields =
              match title with
              | Some t when String.trim t <> "" ->
                fields @ [ ("title", `String t) ]
              | Some _ | None -> fields
            in
            `Assoc fields)
         files)
  in
  let fields =
    [ ("files", files_json); ("channel_id", `String channel_id) ]
  in
  let fields =
    match thread_ts with
    | Some ts when String.trim ts <> "" ->
      fields @ [ ("thread_ts", `String ts) ]
    | Some _ | None -> fields
  in
  let fields =
    match message with
    | Some (Comment comment) when String.trim comment <> "" ->
      fields @ [ ("initial_comment", `String comment) ]
    | Some (Blocks (first, rest)) ->
      fields
      @ [ ("blocks", `String (Yojson.Safe.to_string (`List (first :: rest)))) ]
    | Some (Comment _) | None -> fields
  in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  (url, headers, body)

let parse_complete_upload_response ~status ~body =
  if status < 200 || status >= 300 then
    Error (Http_status { code = status; body })
  else
    match parse_json_safe body with
    | Error msg ->
      Error (Other (Printf.sprintf "response rejected (%s): %s" msg body))
    | Ok json ->
      let ok =
        match Gate_rest_json.bool_field "ok" json with
        | Some b -> b
        | None -> false
      in
      if not ok then
        Error (refusal_of_answer json)
      else
        (match Gate_rest_json.to_yojson json with
         | `Assoc fields ->
           (match List.assoc_opt "files" fields with
            | Some (`List (_ :: _ as items)) ->
              let rec collect acc = function
                | [] -> Ok (List.rev acc)
                | item :: rest ->
                  (match yojson_string_field "id" item with
                   | Some id when String.trim id <> "" ->
                     collect (id :: acc) rest
                   | Some _ | None ->
                     Error (Other "completed file entry missing 'id'"))
              in
              collect [] items
            | Some (`List []) -> Error (Other "ok=true but 'files' is empty")
            | Some _ | None -> Error (Other "ok=true but missing 'files'"))
         | _ -> Error (Other "ok=true but response is not an object"))

let validate_upload_spec (spec : upload_file_spec) =
  if String.equal (String.trim spec.filename) "" then
    Error (Other "Slack file upload requires a non-empty filename")
  else if String.length spec.bytes = 0 then
    Error
      (Other
         (Printf.sprintf "Slack file upload %S must not be empty" spec.filename))
  else
    match validate_upload_content_type spec.content_type with
    | Ok _ -> Ok ()
    | Error reason -> Error (Other ("invalid content_type: " ^ reason))

let upload_files ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ?thread_ts ?message ~files () =
  if String.equal (String.trim channel_id) "" then
    Error (Other "Slack file upload requires a non-empty channel_id")
  else if files = [] then
    Error (Other "Slack file upload requires at least one file")
  else if List.length files > max_files_per_upload then
    Error
      (Other
         (Printf.sprintf "Slack file upload supports at most %d files per batch"
            max_files_per_upload))
  else
    let rec validate_all = function
      | [] -> Ok ()
      | spec :: rest ->
        Result.bind (validate_upload_spec spec) (fun () -> validate_all rest)
    in
    Result.bind (validate_all files) (fun () ->
      let upload_one (spec : upload_file_spec) =
        let url, headers, body =
          build_get_upload_url_request ~token ~filename:spec.filename
            ~length:(String.length spec.bytes)
        in
        Result.bind
          (call ?authorize ?clock ~timeout_sec ~parse:parse_get_upload_url_response
             (url, headers, body))
          (fun { upload_url; file_id } ->
             Result.bind
               (build_upload_binary_request ~upload_url
                  ~content_type:spec.content_type ~bytes:spec.bytes ())
               (fun request ->
                  (* The upload URL is not the Web API, whose rule that a
                     429 applied nothing covers a second try, so a refused
                     upload is not sent again. *)
                  match send ?authorize ?clock ~wait:Return_at_once ~timeout_sec request with
                  | Error _ as error -> error
                  | Ok (response : Masc_http_client.response) ->
                    if response.status < 200 || response.status >= 300 then
                      Error (Http_status { code = response.status; body = response.body })
                    else Ok { file_id; title = spec.title }))
      in
      let rec upload_all acc = function
        | [] -> Ok (List.rev acc)
        | spec :: rest ->
          Result.bind (upload_one spec) (fun completed ->
            upload_all (completed :: acc) rest)
      in
      Result.bind (upload_all [] files) (fun completed ->
        let url, headers, body =
          build_complete_upload_request ~token ~files:completed ~channel_id
            ?thread_ts ?message ()
        in
        call ?authorize ?clock ~timeout_sec ~parse:parse_complete_upload_response
          (url, headers, body)))

let upload_file ?authorize ?clock ?(timeout_sec = default_http_timeout_sec) ~token
    ~channel_id ?thread_ts ?message ?title
    ?(content_type = "application/octet-stream") ~filename ~bytes () =
  Result.bind
    (upload_files ?authorize ?clock ~timeout_sec ~token ~channel_id ?thread_ts
       ?message
       ~files:[ { filename; title; content_type; bytes } ]
       ())
    (function
      | file_id :: _ -> Ok file_id
      | [] -> Error (Other "files.completeUploadExternal returned no file_id"))
