(* Discord REST send_message.

   Thin wrapper over Masc_http_client.request. Splits into pure
   build_request and parse_response helpers so the wire-format
   contract can be unit-tested without a network round trip. *)

type denial = Withdrawn | Unverifiable
type authorization = unit -> (unit, denial) result

type error =
  | Request_refused of string
  | Delivery_withdrawn
  | Delivery_unverified
  | Network of string
  | Http_status of { request_id : string; code : int; body_bytes : int }
  | Discord_api of { request_id : string; http_status : int; code : int }
  | Rate_limited of { request_id : string; retry_after_sec : float }
  | Other of { request_id : string; reason : string; body_bytes : int }

let pp_error fmt = function
  | Request_refused detail -> Format.pp_print_string fmt detail
  | Delivery_withdrawn -> Format.pp_print_string fmt "Discord delivery no longer authorized"
  | Delivery_unverified -> Format.pp_print_string fmt "Discord delivery authorization could not be verified"
  | Network msg -> Format.fprintf fmt "network: %s" msg
  | Http_status { request_id; code; body_bytes } ->
      Format.fprintf fmt "http request=%s status=%d body_bytes=%d"
        request_id code body_bytes
  | Discord_api { request_id; http_status; code } ->
      Format.fprintf fmt "discord request=%s status=%d code=%d" request_id
        http_status code
  | Rate_limited { request_id; retry_after_sec } ->
      Format.fprintf fmt "rate limited request=%s retry_after=%.1fs" request_id
        retry_after_sec
  | Other { request_id; reason; body_bytes } ->
      Format.fprintf fmt "other request=%s reason=%s body_bytes=%d"
        request_id reason body_bytes

let http_too_many_requests = 429
let http_request_timeout = 408

let rejected_before_effect = function
  | Request_refused _ | Delivery_withdrawn | Delivery_unverified | Rate_limited _ -> true
  | Http_status { code = status; _ } | Discord_api { http_status = status; _ } ->
    status >= 400 && status < 500 && status <> http_request_timeout
  | Network _ | Other _ -> false

let post_status = function
  | Ok id -> Connector_laws.Shared id
  | Error error when rejected_before_effect error -> Unshared
  | Error _ -> Share_unknown

let permission allowed = if allowed then Ok () else Error Withdrawn

let if_authorized ~authorize send =
  match authorize () with
  | Ok () -> send ()
  | Error Withdrawn -> Error Delivery_withdrawn
  | Error Unverifiable -> Error Delivery_unverified

type rate_limit_wait = Deliver_reply | Best_effort

let wait_after_limit ?clock ?sleep policy seconds =
  let allowed =
    match policy with
    | Deliver_reply -> true
    | Best_effort -> seconds <= Masc_http_client.default_request_timeout_sec
  in
  if not (allowed && Float.is_finite seconds && seconds >= 0.) then false
  else
    match sleep, clock with
    | Some pause, _ -> pause seconds; true
    | None, Some clock -> Eio.Time.sleep clock seconds; true
    | None, None -> false

let with_rate_limit_wait ?(authorize = fun () -> Ok ()) ?clock ?sleep
      ?(wait = Best_effort) request =
  let send () = if_authorized ~authorize request in
  match send () with
  | Ok value -> Ok value
  | Error (Rate_limited { retry_after_sec; _ } as limited) ->
    (* Only an explicit rate-limit refusal proves the request had no effect. *)
    if wait_after_limit ?clock ?sleep wait retry_after_sec then send ()
    else Error limited
  | Error ((Request_refused _ | Delivery_withdrawn | Delivery_unverified | Network _ | Http_status _ | Discord_api _ | Other _) as error) -> Error error

let request_sequence = Atomic.make 0

let next_request_id operation =
  let sequence = Atomic.fetch_and_add request_sequence 1 in
  Printf.sprintf "discord-%s-%d" operation sequence

type snowflake = Discord_wire.Snowflake.t

let snowflake_of_string value =
  match Discord_wire.Snowflake.of_string value with
  | Some id -> Ok id
  | None -> Error "Discord snowflake must be a positive unsigned 64-bit ID in canonical decimal form"

let snowflake_to_string = Discord_wire.Snowflake.to_string
let is_canonical_snowflake = Discord_wire.Snowflake.is_valid

type reaction_emoji = Reaction_emoji of string

let custom_emoji_name_min = 2
let custom_emoji_name_max = 32

(* A Unicode emoji is at most a few code points joined; this bounds a string
   that is not one before Discord is asked. *)
let unicode_emoji_max_bytes = 64

let is_custom_emoji_name name =
  let length = String.length name in
  length >= custom_emoji_name_min
  && length <= custom_emoji_name_max
  && String.for_all
       (function
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true
         | _ -> false)
       name

let reaction_emoji_of_string source =
  let value = String.trim source in
  (* The form a message carries a server emoji in: <:name:id> or <a:name:id>. *)
  let value =
    let length = String.length value in
    if length > 2 && value.[0] = '<' && value.[length - 1] = '>' then
      let inner = String.sub value 1 (length - 2) in
      match String.split_on_char ':' inner with
      | [ ("" | "a"); name; id ] -> name ^ ":" ^ id
      | _ -> value
    else value
  in
  let unusable =
    Error
      "emoji must be one Unicode emoji, or a server emoji written name:id (the \
       <:name:id> form is accepted)"
  in
  match String.split_on_char ':' value with
  | [ name; id ] ->
    if is_custom_emoji_name name && is_canonical_snowflake id
    then Ok (Reaction_emoji value)
    else unusable
  | [ _ ] ->
    let ascii_letter_or_space = function
      | 'a' .. 'z' | 'A' .. 'Z' | ' ' | '\t' | '\n' | '\r' | '<' | '>' -> true
      | _ -> false
    in
    if value <> ""
       && String.length value <= unicode_emoji_max_bytes
       && String.is_valid_utf_8 value
       && String.exists (fun c -> Char.code c >= 0x80) value
       && not (String.exists ascii_letter_or_space value)
    then Ok (Reaction_emoji value)
    else unusable
  | _ -> unusable

let reaction_emoji_to_string (Reaction_emoji value) = value

(* Discord Start Thread from Message: name is "1-100 character channel name". *)
type thread_name = Thread_name of string

let thread_name_max_characters = 100

let utf_8_characters value =
  let rec count index characters =
    if index >= String.length value then characters
    else
      let decoded = String.get_utf_8_uchar value index in
      count (index + Uchar.utf_decode_length decoded) (characters + 1)
  in
  count 0 0

let thread_name_of_string source =
  let value = String.trim source in
  if value = "" then Error "thread name must not be blank"
  else if not (String.is_valid_utf_8 value) then
    Error "thread name must be valid UTF-8"
  else if String.exists (fun c -> Char.code c < 0x20 || Char.code c = 0x7f) value
  then Error "thread name must not contain control characters"
  else if utf_8_characters value > thread_name_max_characters then
    Error
      (Printf.sprintf "thread name must be at most %d characters"
         thread_name_max_characters)
  else Ok (Thread_name value)

let thread_name_to_string (Thread_name value) = value

(* RFC 3986 unreserved characters pass; every other byte is %XX, so a name:id
   or a multi-byte emoji is one path segment. *)
let percent_encode_segment value =
  let buffer = Buffer.create (String.length value * 3) in
  String.iter
    (function
      | ('a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '.' | '_' | '~') as c ->
        Buffer.add_char buffer c
      | c -> Printf.bprintf buffer "%%%02X" (Char.code c))
    value;
  Buffer.contents buffer

type nonce = Nonce of string

(* Discord Create Message: nonce is "up to 25 characters". Accepting only
   visible ASCII (no spaces or control bytes) makes the byte count the
   character count, so the limit is checked exactly. *)
let nonce_max_length = 25

let nonce_of_string value =
  let length = String.length value in
  if length = 0 || length > nonce_max_length then
    Error
      (Printf.sprintf "Discord nonce must be 1 to %d characters"
         nonce_max_length)
  else if not (String.for_all (fun c -> c > ' ' && c <= '~') value) then
    Error "Discord nonce must be visible ASCII"
  else Ok (Nonce value)

let nonce_to_string (Nonce value) = value

(* 12 random bytes are 24 hex characters, inside [nonce_max_length]. *)
let nonce_random_bytes = 12

let fresh_nonce () = Nonce (Random_id.hex ~bytes:nonce_random_bytes)

(* Discord text-message content limit, in Unicode scalar units.
   Messages longer than this must be split into multiple payloads. *)
let message_content_limit = 2000
let max_files_per_message = Discord_wire.max_files_per_message
let max_message_request_bytes = 25 * 1024 * 1024

(* Discord takes the API version in the request path. Built from the
   shared constant so the gateway and REST surfaces cannot drift apart. *)
let api_base =
  Printf.sprintf "https://discord.com/api/v%d" Discord_api_version.current

(* Discord requires a specific User-Agent format:
   "DiscordBot ($url, $version)". *)
let user_agent =
  Printf.sprintf
    "DiscordBot (https://github.com/jeong-sik/masc, %s)"
    Build_version.current

let auth_headers ~token =
  [ "Authorization", "Bot " ^ token
  ; "User-Agent", user_agent
  ]

let allowed_mentions_json ~is_reply user_ids =
  let fields =
    match user_ids with
    | [] -> [ "parse", `List [] ]
    | user_ids ->
      [ "users", `List (List.map (fun id -> `String (snowflake_to_string id)) user_ids) ]
  in
  `Assoc (if is_reply then fields @ [ "replied_user", `Bool false ] else fields)

let add_message_reference reply_to_message_id fields =
  match reply_to_message_id with
  | None -> fields
  | Some ref_id ->
    ( "message_reference"
    , `Assoc
        [ "message_id", `String (snowflake_to_string ref_id)
        ; "fail_if_not_exists", `Bool true
        ] )
    :: fields

let build_request ~token ~channel_id ~content ?reply_to_message_id
    ?(allowed_user_mentions = []) ?nonce () =
  let url =
    Printf.sprintf
      "%s/channels/%s/messages"
      api_base (snowflake_to_string channel_id)
  in
  let headers =
    ("Content-Type", "application/json") :: auth_headers ~token
  in
  let fields =
    [ "content", `String content
    ; "allowed_mentions",
      allowed_mentions_json ~is_reply:(Option.is_some reply_to_message_id) allowed_user_mentions
    ]
  in
  (* Discord checks a nonce for uniqueness only when enforce_nonce is true;
     without it the nonce only reappears in the Message Create event. *)
  let fields =
    match nonce with
    | None -> fields
    | Some nonce ->
        fields
        @ [ "nonce", `String (nonce_to_string nonce)
          ; "enforce_nonce", `Bool true
          ]
  in
  let fields = add_message_reference reply_to_message_id fields in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  (url, headers, body)

let build_create_reaction_request ~token ~channel_id ~message_id ~emoji () =
  let url =
    Printf.sprintf
      "%s/channels/%s/messages/%s/reactions/%s/@me"
      api_base
      (snowflake_to_string channel_id)
      (snowflake_to_string message_id)
      (percent_encode_segment (reaction_emoji_to_string emoji))
  in
  (url, auth_headers ~token, "")

let build_typing_request ~token ~channel_id () =
  let url =
    Printf.sprintf
      "%s/channels/%s/typing"
      api_base (snowflake_to_string channel_id)
  in
  (url, auth_headers ~token, "")

let build_channel_request ~token ~channel_id () =
  let url =
    Printf.sprintf "%s/channels/%s" api_base (snowflake_to_string channel_id)
  in
  (url, auth_headers ~token, "")

let build_guild_request ~token ~guild_id () =
  let url =
    Printf.sprintf "%s/guilds/%s" api_base (snowflake_to_string guild_id)
  in
  (url, auth_headers ~token, "")

let build_guild_channels_request ~token ~guild_id () =
  let url =
    Printf.sprintf "%s/guilds/%s/channels" api_base
      (snowflake_to_string guild_id)
  in
  (url, auth_headers ~token, "")

let build_guild_emojis_request ~token ~guild_id () =
  let url =
    Printf.sprintf "%s/guilds/%s/emojis" api_base (snowflake_to_string guild_id)
  in
  (url, auth_headers ~token, "")

let build_guild_roles_request ~token ~guild_id () =
  let url =
    Printf.sprintf "%s/guilds/%s/roles" api_base (snowflake_to_string guild_id)
  in
  (url, auth_headers ~token, "")

let add_query_params url params =
  Uri.of_string url
  |> fun uri -> Uri.add_query_params' uri params
  |> Uri.to_string

let build_channel_messages_request
      ~token
      ~channel_id
      ?limit
      ?before
      ?after
  ()
  =
  let url =
    Printf.sprintf "%s/channels/%s/messages" api_base
      (snowflake_to_string channel_id)
  in
  let params =
    (match limit with Some value -> [ "limit", string_of_int value ] | None -> [])
    @ (match before with
       | Some value -> [ "before", snowflake_to_string value ]
       | None -> [])
    @ (match after with
       | Some value -> [ "after", snowflake_to_string value ]
       | None -> [])
  in
  (add_query_params url params, auth_headers ~token, "")

let build_guild_members_request
      ~token
      ~guild_id
      ?query
      ?limit
      ?after
      ()
  =
  let path =
    match query with
    | Some value when String.trim value <> "" -> "members/search"
    | Some _ | None -> "members"
  in
  let url =
    Printf.sprintf "%s/guilds/%s/%s" api_base (snowflake_to_string guild_id)
      path
  in
  let params =
    (match query with
     | Some value when String.trim value <> "" -> [ "query", value ]
     | Some _ | None -> [])
    @ (match limit with Some value -> [ "limit", string_of_int value ] | None -> [])
    @ (match query with
       | Some value when String.trim value <> "" -> []
       | Some _ | None ->
         (match after with
          | Some value -> [ "after", snowflake_to_string value ]
          | None -> []))
  in
  (add_query_params url params, auth_headers ~token, "")

let build_guild_member_request ~token ~guild_id ~user_id () =
  let url =
    Printf.sprintf "%s/guilds/%s/members/%s" api_base
      (snowflake_to_string guild_id) (snowflake_to_string user_id)
  in
  (url, auth_headers ~token, "")

let parse_json_safe s =
  Gate_rest_json.parse ~context:"discord_rest_client" s

let error_of_non2xx ~request_id ~status ~body =
  match parse_json_safe body with
  | Error _ ->
    Http_status { request_id; code = status; body_bytes = String.length body }
  | Ok json ->
      let code =
        match Gate_rest_json.int_field "code" json with
        | Some c -> c
        | None -> status
      in
      let retry_after =
        if status = http_too_many_requests
        then
          (match Gate_rest_json.to_yojson json with
           | `Assoc fields ->
             (match List.assoc_opt "retry_after" fields with
              | Some (`Float seconds) when Float.is_finite seconds && seconds >= 0.0 -> Some seconds
              | Some (`Int seconds) when seconds >= 0 -> Some (float_of_int seconds)
              | _ -> None)
           | _ -> None)
        else None
      in
      (match retry_after, Gate_rest_json.string_field "message" json with
       | Some retry_after_sec, _ -> Rate_limited { request_id; retry_after_sec }
       | None, Some _ -> Discord_api { request_id; http_status = status; code }
       | None, None ->
         Http_status
           { request_id; code = status; body_bytes = String.length body })

let parse_response ?request_id ~status ~body () =
  let request_id =
    match request_id with Some value -> value | None -> next_request_id "parse"
  in
  if status >= 200 && status < 300 then
    match parse_json_safe body with
    | Error msg ->
        Error
          (Other
             { request_id
             ; reason = Printf.sprintf "2xx response body rejected: %s" msg
             ; body_bytes = String.length body
             })
    | Ok json ->
        (match Gate_rest_json.string_field "id" json with
         | Some id when is_canonical_snowflake id -> Ok id
         | Some _ | None ->
           Error
             (Other
                { request_id
                ; reason = "2xx response missing a valid Discord 'id' snowflake"
                ; body_bytes = String.length body
                }))
  else
    Error (error_of_non2xx ~request_id ~status ~body)

let parse_json_response ?request_id ~status ~body () =
  let request_id =
    match request_id with Some value -> value | None -> next_request_id "parse"
  in
  if status >= 200 && status < 300 then
    match parse_json_safe body with
    | Ok json -> Ok (Gate_rest_json.to_yojson json)
    | Error msg ->
      Error
        (Other
           { request_id
           ; reason = Printf.sprintf "2xx response body rejected: %s" msg
           ; body_bytes = String.length body
           })
  else
    Error (error_of_non2xx ~request_id ~status ~body)

let parse_empty_response ?request_id ~status ~body () =
  let request_id =
    match request_id with Some value -> value | None -> next_request_id "parse"
  in
  if status >= 200 && status < 300 then Ok ()
  else Error (error_of_non2xx ~request_id ~status ~body)

let with_retry_after ~request_id ~status ~headers result =
  if status <> http_too_many_requests then result
  else
    let header =
      List.find_map
        (fun (name, value) ->
          if String.equal (String.lowercase_ascii name) "retry-after" then
            match float_of_string_opt (String.trim value) with
            | Some s when Float.is_finite s && s >= 0. -> Some s
            | None | Some _ -> None
          else None)
        headers
    in
    match header, result with
    | None, _ | Some _, Ok _ -> result
    | Some seconds, Error error ->
      let retry_after_sec =
        match error with
        | Rate_limited { retry_after_sec; _ } -> max seconds retry_after_sec
        | Request_refused _ | Delivery_withdrawn | Delivery_unverified | Network _ | Http_status _ | Discord_api _ | Other _ -> seconds
      in
      Error (Rate_limited { request_id; retry_after_sec })
;;

let request ?clock ?max_body_bytes ~timeout_sec ~method_ ~url ~headers ?body
    ~request_id parse =
  match
    Masc_http_client.request ?clock ?max_body_bytes ~timeout_sec ~method_ ~url ~headers ?body ()
  with
  | Error failure -> Error (Network (Masc_http_client.failure_to_string failure))
  | Ok { status; body; headers } ->
    parse ?request_id:(Some request_id) ~status ~body ()
    |> with_retry_after ~request_id ~status ~headers
;;

let question_fields ~reply_to_message_id fields =
  ("allowed_mentions", allowed_mentions_json ~is_reply:(Option.is_some reply_to_message_id) [])
  :: add_message_reference reply_to_message_id fields
;;

let post_question ~authorize ~clock ~token ~channel_id ?reply_to_message_id question =
  let reply =
    match reply_to_message_id with
    | None -> Ok None
    | Some s -> Result.map Option.some (snowflake_of_string s)
  in
  match snowflake_of_string channel_id, reply with
  | Error detail, _ | _, Error detail -> Error (Request_refused detail)
  | Ok channel, Ok reply_to_message_id ->
    let url = Printf.sprintf "%s/channels/%s/messages" api_base (snowflake_to_string channel) in
    let headers = ("Content-Type", "application/json") :: auth_headers ~token in
    let body = question_fields ~reply_to_message_id
      ([ "nonce", `String (nonce_to_string (fresh_nonce ())); "enforce_nonce", `Bool true ]
       @ Discord_question.fields question) |> fun fields -> Yojson.Safe.to_string (`Assoc fields) in
    (* Reuse the same nonce if Discord requests a rate-limit retry. *)
    with_rate_limit_wait ~authorize ~clock (fun () ->
      request ~clock ~timeout_sec:Masc_http_client.default_request_timeout_sec
        ~url ~headers ~body ~method_:`POST
        ~request_id:(next_request_id "question") parse_response)
;;

let settle_question ~authorize ~clock ~token ~channel_id ~message_id ~body ~notice =
  match snowflake_of_string channel_id, snowflake_of_string message_id with
  | Error detail, _ | _, Error detail -> Error (Request_refused detail)
  | Ok channel, Ok message ->
    let url = Printf.sprintf "%s/channels/%s/messages/%s" api_base
        (snowflake_to_string channel) (snowflake_to_string message) in
    let headers = ("Content-Type", "application/json") :: auth_headers ~token in
    let fields = question_fields ~reply_to_message_id:None (Discord_question.settled ~body ~notice) in
    let body = Yojson.Safe.to_string (`Assoc fields) in
    with_rate_limit_wait ~authorize ~clock (fun () ->
      request ~clock ~timeout_sec:Masc_http_client.default_request_timeout_sec
        ~url ~headers ~body ~method_:`PATCH
        ~request_id:(next_request_id "settle") parse_empty_response)
;;

let send_message ?clock ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel_id ~content ?reply_to_message_id
    ?(allowed_user_mentions = []) ?nonce () =
  match snowflake_of_string channel_id with
  | Error message -> Error (Request_refused message)
  | Ok channel_id ->
    let rec decode_mentions acc = function
      | [] -> Ok (List.rev acc)
      | value :: rest ->
        (match snowflake_of_string value with
         | Ok id -> decode_mentions (id :: acc) rest
         | Error message -> Error (Request_refused message))
    in
    (match decode_mentions [] allowed_user_mentions with
     | Error _ as error -> error
     | Ok allowed_user_mentions ->
       let reply =
         match reply_to_message_id with
         | None -> Ok None
         | Some value -> Result.map Option.some (snowflake_of_string value)
       in
       match reply with
       | Error detail -> Error (Request_refused detail)
       | Ok reply_to_message_id ->
         let url, headers, body =
           build_request ~token ~channel_id ~content ?reply_to_message_id
             ~allowed_user_mentions ?nonce ()
         in
         request ?clock ~timeout_sec ~method_:`POST ~url ~headers ~body
           ~request_id:(next_request_id "send") parse_response)

(* Scan a UTF-8 string by index so cutting a long response never makes
   a copy of everything after the cut. *)
let chunk_end text ~start ~limit =
  let size = String.length text in
  let rec walk pos remaining =
    if pos >= size || remaining = 0 then pos
    else
      let width = String.get_utf_8_uchar text pos |> Uchar.utf_decode_length in
      walk (pos + width) (remaining - 1)
  in
  if limit <= 0 || size - start <= limit then size else walk start limit
;;

let split_at_codepoint text ~limit =
  let size = String.length text in
  let cut = chunk_end text ~start:0 ~limit in
  if cut = size then text, ""
  else String.sub text 0 cut, String.sub text cut (size - cut)
;;

let chunks text ~limit =
  let size = String.length text in
  let next start =
    if start >= size then None
    else
      let stop = chunk_end text ~start ~limit in
      let part =
        if start = 0 && stop = size then text else String.sub text start (stop - start)
      in
      Some (part, stop)
  in
  Seq.unfold next 0
;;

(* Truncate content to Discord's message_content_limit for PATCH edits,
   on a codepoint boundary so the result is valid UTF-8.
   Discord rejects messages exceeding 2000 Unicode scalar units. *)
let truncate_to_limit content =
  fst (split_at_codepoint content ~limit:message_content_limit)

let build_edit_request ~token ~channel_id ~message_id ~content () =
  let url =
    Printf.sprintf
      "%s/channels/%s/messages/%s"
      api_base (snowflake_to_string channel_id) (snowflake_to_string message_id)
  in
  let headers =
    ("Content-Type", "application/json") :: auth_headers ~token
  in
  let truncated = truncate_to_limit content in
  let body =
    Yojson.Safe.to_string (`Assoc
      [ "content", `String truncated
      ; "allowed_mentions", allowed_mentions_json ~is_reply:false [] ])
  in
  (url, headers, body)

let edit_message ?clock ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel_id ~message_id ~content () =
  match snowflake_of_string channel_id, snowflake_of_string message_id with
  | Error message, _ | _, Error message -> Error (Request_refused message)
  | Ok channel_id, Ok message_id ->
    let (url, headers, body) =
      build_edit_request ~token ~channel_id ~message_id ~content ()
    in
    request ?clock ~timeout_sec ~url ~headers ~body ~method_:`PATCH
      ~request_id:(next_request_id "edit") parse_empty_response

let build_delete_request ~token ~channel_id ~message_id () =
  let url =
    Printf.sprintf
      "%s/channels/%s/messages/%s"
      api_base (snowflake_to_string channel_id) (snowflake_to_string message_id)
  in
  (url, auth_headers ~token)

let delete_message ?clock ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel_id ~message_id () =
  match snowflake_of_string channel_id, snowflake_of_string message_id with
  | Error message, _ | _, Error message -> Error (Request_refused message)
  | Ok channel_id, Ok message_id ->
    let (url, headers) = build_delete_request ~token ~channel_id ~message_id () in
    request ?clock ~timeout_sec ~url ~headers ~method_:`DELETE
      ~request_id:(next_request_id "delete") parse_empty_response

let trigger_typing ?clock ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel_id () =
  match snowflake_of_string channel_id with
  | Error message -> Error (Request_refused message)
  | Ok channel_id ->
    let url, headers, body = build_typing_request ~token ~channel_id () in
    request ?clock ~timeout_sec ~url ~headers ~body ~method_:`POST
      ~request_id:(next_request_id "typing") parse_empty_response

let create_reaction ?clock ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel_id ~message_id ~emoji () =
  let url, headers, body =
    build_create_reaction_request ~token ~channel_id ~message_id ~emoji ()
  in
  request ?clock ~timeout_sec ~url ~headers ~body ~method_:`PUT
    ~request_id:(next_request_id "reaction") parse_empty_response

let build_start_thread_request ~token ~channel_id ~message_id ~name () =
  let url =
    Printf.sprintf "%s/channels/%s/messages/%s/threads" api_base
      (snowflake_to_string channel_id) (snowflake_to_string message_id)
  in
  let body =
    Yojson.Safe.to_string
      (`Assoc [ ("name", `String (thread_name_to_string name)) ])
  in
  ( url,
    ("Content-Type", "application/json") :: auth_headers ~token,
    body )

(* The response is the new channel; its id is the thread's. *)
let parse_thread_response ?request_id ~status ~body () =
  let open Result.Syntax in
  let* json = parse_json_response ?request_id ~status ~body () in
  let unusable reason =
    Error
      (Other
         { request_id = Option.value request_id ~default:"thread"
         ; reason
         ; body_bytes = String.length body
         })
  in
  match json with
  | `Assoc fields ->
    (match List.assoc_opt "id" fields with
     | Some (`String id) ->
       (match snowflake_of_string id with
        | Ok id -> Ok id
        | Error message -> unusable ("2xx thread id: " ^ message))
     | Some _ | None -> unusable "2xx thread response has no 'id' string")
  | _ -> unusable "2xx thread response is not an object"

let start_thread_from_message ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec) ~token
    ~channel_id ~message_id ~name () =
  let url, headers, body =
    build_start_thread_request ~token ~channel_id ~message_id ~name ()
  in
  request ?clock ~timeout_sec ~url ~headers ~body ~method_:`POST
    ~request_id:(next_request_id "thread") parse_thread_response

let get_json ?clock ?max_body_bytes ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~request_id ~url ~headers () =
  request ?clock ?max_body_bytes ~timeout_sec ~url ~headers ~method_:`GET
    ~request_id parse_json_response

let get_current_user ?clock ?timeout_sec ~token () =
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "current-user")
    ~url:(api_base ^ "/users/@me") ~headers:(auth_headers ~token) ()

let get_channel ?clock ?timeout_sec ~token ~channel_id () =
  let url, headers, _ = build_channel_request ~token ~channel_id () in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "channel") ~url
    ~headers ()

let get_guild ?clock ?timeout_sec ~token ~guild_id () =
  let url, headers, _ = build_guild_request ~token ~guild_id () in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "guild") ~url
    ~headers ()

let get_guild_channels ?clock ?timeout_sec ~token ~guild_id () =
  let url, headers, _ = build_guild_channels_request ~token ~guild_id () in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "guild-channels")
    ~url ~headers ()

let get_guild_emojis ?clock ?timeout_sec ~token ~guild_id () =
  let url, headers, _ = build_guild_emojis_request ~token ~guild_id () in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "guild-emojis") ~url
    ~headers ()

let get_guild_roles ?clock ?timeout_sec ~token ~guild_id () =
  let url, headers, _ = build_guild_roles_request ~token ~guild_id () in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "guild-roles") ~url
    ~headers ()

let get_message ?clock ?timeout_sec ~token ~channel_id ~message_id () =
  let url =
    Printf.sprintf "%s/channels/%s/messages/%s" api_base
      (snowflake_to_string channel_id) (snowflake_to_string message_id)
  in
  (* The response is metadata JSON, including editable embeds and message
     snapshots. Image bytes use the separate vision budget at download. *)
  get_json ?clock ?timeout_sec ~max_body_bytes:(256 * 1024)
    ~request_id:(next_request_id "message") ~url ~headers:(auth_headers ~token) ()

let get_channel_messages
      ?clock
      ?timeout_sec
      ~token
      ~channel_id
      ?limit
      ?before
      ?after
      ()
  =
  let url, headers, _ =
    build_channel_messages_request ~token ~channel_id ?limit ?before ?after ()
  in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "messages") ~url
    ~headers ()

let get_guild_members
      ?clock
      ?timeout_sec
      ~token
      ~guild_id
      ?query
      ?limit
      ?after
      ()
  =
  let url, headers, _ =
    build_guild_members_request ~token ~guild_id ?query ?limit ?after ()
  in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "members") ~url
    ~headers ()

let get_guild_member ?clock ?timeout_sec ~token ~guild_id ~user_id () =
  let url, headers, _ = build_guild_member_request ~token ~guild_id ~user_id () in
  get_json ?clock ?timeout_sec ~request_id:(next_request_id "member") ~url
    ~headers ()

(* ── Embed support ──────────────────────────────────────────────── *)

(* Simplified Discord embed. Only the fields we use for tool
   visualization. Discord enforces: sum of all text fields ≤ 6000
   characters, max 10 embeds per message, embed title ≤ 256 chars. *)
type embed =
  { title : string
  ; description : string option
  ; url : string option
  ; color : int  (* Decimal RGB: 0xRRGGBB *)
  ; image : string option
  ; fields : (string * string * bool) list
    (* (name, value, inline) tuples. Max 25. *)
  }

(* https://docs.discord.com/developers/resources/message#embed-limits *)
let embed_title_limit = 256
let embed_description_limit = 4096

let fit_embed_text ~limit text =
  if limit <= 0 then ""
  else if String_util.utf8_length text <= limit then text
  else if limit = 1 then "…"
  else fst (split_at_codepoint text ~limit:(limit-1)) ^ "…"

let validate_embeds embeds =
  let length = String_util.utf8_length in
  let rec check total = function
    | [] -> Ok ()
    | (item : embed) :: rest ->
      let title = length item.title in
      let description = Option.fold ~none:0 ~some:length item.description in
      if title > embed_title_limit || description > embed_description_limit
      then Error "Discord embed title or description exceeds its character limit"
      else if List.compare_length_with item.fields 25 > 0 ||
        List.exists (fun (name, value, _) -> length name > 256 || length value > 1024) item.fields
      then Error "Discord embed fields exceed their count or character limits"
      else
        let next = List.fold_left (fun sum (name,value,_) -> sum + length name + length value)
          (total + title + description) item.fields in
        if next > 6000 then Error "Discord embeds exceed their shared character limit"
        else check next rest
  in
  if List.compare_length_with embeds 10 > 0 then Error "A message supports at most ten Discord embeds"
  else check 0 embeds

let embed_to_json (e : embed) : Yojson.Safe.t =
  let base =
    [ ("title", `String e.title)
    ; ("color", `Int e.color)
    ]
  in
  let base =
    match e.description with
    | None -> base
    | Some d -> ("description", `String d) :: base
  in
  let base =
    match e.url with
    | None -> base
    | Some u -> ("url", `String u) :: base
  in
  let base =
    match e.image with
    | None -> base
    | Some i -> ("image", `Assoc [ ("url", `String i) ]) :: base
  in
  let base =
    match e.fields with
    | [] -> base
    | fields ->
        let field_jsons =
          List.map (fun (name, value, inline) ->
            `Assoc
              [ ("name", `String name)
              ; ("value", `String value)
              ; ("inline", `Bool inline)
              ])
            fields
        in
        ("fields", `List field_jsons) :: base
  in
  `Assoc base

(* Embed colors *)
let color_blue = 0x3498DB    (* Running / in progress *)
let color_green = 0x2ECC71   (* Success *)

let link_embed ~url ~title ~description ~image =
  { title = fit_embed_text ~limit:embed_title_limit title
  ; description = Option.map (fit_embed_text ~limit:embed_description_limit) description
  ; url = Some url
  ; color = color_blue
  ; image
  ; fields = []
  }

let image_embed ~url ~caption =
  { title = "Image"
  ; description = Option.map (fit_embed_text ~limit:embed_description_limit) caption
  ; url = None
  ; color = color_green
  ; image = Some url
  ; fields = []
  }

let build_embed_request ~token ~channel_id ~content ?reply_to_message_id ?embeds () =
  let url =
    Printf.sprintf
      "%s/channels/%s/messages"
      api_base (snowflake_to_string channel_id)
  in
  let headers =
    ("Content-Type", "application/json") :: auth_headers ~token
  in
  let has_content =
    match content with
    | "" | " " -> false
    | _ -> true
  in
  let fields =
    if has_content then [ ("content", `String content) ] else []
  in
  let fields =
    match embeds with
    | None | Some [] -> fields
    | Some es -> ("embeds", `List (List.map embed_to_json es)) :: fields
  in
  let fields =
    match reply_to_message_id with
    | None ->
      if has_content then
        ("allowed_mentions", allowed_mentions_json ~is_reply:false []) :: fields
      else fields
    | Some _ ->
      ("allowed_mentions", allowed_mentions_json ~is_reply:true [])
      :: add_message_reference reply_to_message_id fields
  in
  let body = Yojson.Safe.to_string (`Assoc fields) in
  (url, headers, body)

let send_embed_message ?clock
    ?(timeout_sec = Masc_http_client.default_request_timeout_sec)
    ~token ~channel_id ~content ?reply_to_message_id ?embeds () =
  let open Result.Syntax in
  let parse_id id =
    snowflake_of_string id |> Result.map_error (fun detail -> Request_refused detail)
  in
  let* channel_id = parse_id channel_id in
  let* reply_to_message_id =
    match reply_to_message_id with
    | None -> Ok None
    | Some id -> parse_id id |> Result.map Option.some
  in
  let* () =
    validate_embeds (Option.value embeds ~default:[])
    |> Result.map_error (fun detail -> Request_refused detail)
  in
  let url, headers, body =
    build_embed_request ~token ~channel_id ~content ?reply_to_message_id ?embeds ()
  in
  request ?clock ~timeout_sec ~url ~headers ~body ~method_:`POST
    ~request_id:(next_request_id "embed") parse_response

(* ── File upload ────────────────────────────────────────────────── *)

(* Discord reads each file's name from its part's Content-Disposition
   header, a quoted string (RFC 7578 section 4.2). A quote, backslash, CR,
   LF or NUL would end or split that header, and a slash names a path that
   Discord does not keep. Such a name is refused rather than escaped: Discord
   documents no escape it reads back. *)
let upload_filename_forbidden = function
  | '"' | '\\' | '\r' | '\n' | '\000' | '/' -> true
  | _ -> false

let parse_upload_filename value =
  if value = "" then Error "Discord upload filename must be non-empty"
  else if String.exists upload_filename_forbidden value then
    Error
      "Discord upload filename must not contain a quote, backslash, slash, CR, \
       LF or NUL"
  else if not (String_util.is_valid_utf8 value) then
    Error "Discord upload filename must be valid UTF-8"
  else Ok value

(* RFC 6838 section 4.2 restricted-name: a letter or digit, then up to 126
   of letters, digits and "!#$&-^_.+". The same set keeps the part's
   Content-Type header to one line. *)
let media_type_name_max_length = 127

let is_restricted_name_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' -> true
  | '!' | '#' | '$' | '&' | '-' | '^' | '_' | '.' | '+' -> true
  | _ -> false

let is_restricted_name name =
  let length = String.length name in
  length > 0
  && length <= media_type_name_max_length
  && Char.Ascii.is_alphanum name.[0]
  && String.for_all is_restricted_name_char name

let parse_media_type value =
  match String.split_on_char '/' value with
  | [ type_name; subtype_name ]
    when is_restricted_name type_name && is_restricted_name subtype_name ->
    Ok value
  | _ -> Error "Discord upload media type must be type/subtype (RFC 6838)"

(* Attachment Request Structure: description is the file's alt text, "max
   1024 characters". *)
let upload_description_limit = Discord_components.description_limit

let parse_upload_description = function
  | None -> Ok None
  | Some description ->
    if not (String_util.is_valid_utf8 description) then
      Error "Discord upload description must be valid UTF-8"
    else if String_util.utf8_length description > upload_description_limit then
      Error
        (Printf.sprintf "Discord upload description exceeds %d characters"
           upload_description_limit)
    else Ok (Some description)

type 'a upload_parts =
  { upload_filename : string
  ; upload_media_type : string
  ; upload_description : string option
  ; upload_bytes : 'a
  }

type upload = string upload_parts
type upload_metadata = int upload_parts

let checked_upload ~filename ~media_type ?description bytes =
  let open Result.Syntax in
  let* upload_filename = parse_upload_filename filename in
  let* upload_media_type = parse_media_type media_type in
  let* upload_description = parse_upload_description description in
  Ok { upload_filename; upload_media_type; upload_description; upload_bytes = bytes }

let upload = checked_upload

let upload_metadata ~filename ~media_type ?description byte_size =
  if byte_size < 0 then Error "Discord upload byte count cannot be negative"
  else checked_upload ~filename ~media_type ?description byte_size

let metadata_of_upload file =
  { file with upload_bytes = String.length file.upload_bytes }
;;

let upload_filename upload = upload.upload_filename
let upload_media_type upload = upload.upload_media_type
let upload_byte_size upload = String.length upload.upload_bytes

type boundary = Boundary of string

(* RFC 2046 section 5.1.1: 1 to 70 characters. This client mints and accepts
   only letters, digits and "-", a subset of bchars that needs no quoting in
   the Content-Type parameter. *)
let boundary_max_length = 70

let boundary_of_string value =
  let length = String.length value in
  if length = 0 || length > boundary_max_length then
    Error
      (Printf.sprintf "multipart boundary must be 1 to %d characters"
         boundary_max_length)
  else if
    not (String.for_all (fun c -> Char.Ascii.is_alphanum c || c = '-') value)
  then Error "multipart boundary must use letters, digits and '-'"
  else Ok (Boundary value)

(* "masc-" and 24 random bytes as 48 hex characters: 53 characters. *)
let boundary_random_bytes = 24

let boundary_of_hex digits = Boundary ("masc-" ^ digits)
let fresh_boundary () =
  boundary_of_hex (Random_id.hex ~bytes:boundary_random_bytes)

(* Preflight counts exactly the same fixed-width hex fields as assembly.
   It has no side effects, even when testing several partitions of a reply. *)
let sizing_hex bytes = String.make (2 * bytes) '0'
let sizing_boundary = boundary_of_hex (sizing_hex boundary_random_bytes)
let sizing_nonce = Nonce (sizing_hex nonce_random_bytes)

type upload_build_error = Boundary_in_payload

let post_payload_json ~message_fields ~reply_to_message_id ~allowed_user_mentions
    ~nonce files =
  let attachment_json index file =
    `Assoc
      ([ "id", `Int index; "filename", `String file.upload_filename ]
       @
       match file.upload_description with
       | None -> []
       | Some description -> [ "description", `String description ])
  in
  let fields =
    message_fields @
    (("allowed_mentions",
       allowed_mentions_json ~is_reply:(Option.is_some reply_to_message_id)
         allowed_user_mentions) ::
     (match files with
      | [] -> []
      | _ :: _ -> [ "attachments", `List (List.mapi attachment_json files) ]))
  in
  let fields =
    match nonce with
    | None -> fields
    | Some nonce ->
      fields
      @ [ "nonce", `String (nonce_to_string nonce); "enforce_nonce", `Bool true ]
  in
  Yojson.Safe.to_string (`Assoc (add_message_reference reply_to_message_id fields))

let boundary_in_payload (Boundary boundary) ~payload files =
  (* RFC 2046 section 5.1.1: the delimiter must not occur inside a part.
     "--" and the boundary is the delimiter without its leading CRLF, so
     refusing it anywhere in a part is the conservative check. *)
  let delimiter = "--" ^ boundary in
  String_util.contains_substring payload delimiter
  || List.exists
       (fun file -> String_util.contains_substring file.upload_bytes delimiter)
       files

(* Encode the same framing as strings for sending or as byte counts for
   preflight. Each file already carries its data in the matching form. *)
let multipart_parts ~literal (Boundary boundary) ~payload files =
  let delimiter = "--" ^ boundary in
  let crlf = "\r\n" in
  let payload_part =
    List.map literal [ delimiter; crlf
    ; "Content-Disposition: form-data; name=\"payload_json\""; crlf
    ; "Content-Type: application/json"; crlf
    ; crlf
    ; payload; crlf
    ]
  in
  let file_part index file =
    List.map literal [ delimiter; crlf
    ; Printf.sprintf
        "Content-Disposition: form-data; name=\"files[%d]\"; filename=\""
        index
    ; file.upload_filename; "\""; crlf
    ; "Content-Type: "; file.upload_media_type; crlf
    ; crlf ]
    @ [ file.upload_bytes; literal crlf ]
  in
  payload_part @ List.concat (List.mapi file_part files) @ List.map literal [ delimiter; "--"; crlf ]

type message_body = Json of string | Multipart of boundary * string

let message_request ~token ~channel_id body =
  let content_type, bytes =
    match body with
    | Json payload -> "application/json", payload
    | Multipart (Boundary boundary, bytes) -> "multipart/form-data; boundary=" ^ boundary, bytes
  in
  let url = Printf.sprintf "%s/channels/%s/messages" api_base (snowflake_to_string channel_id) in
  url, ("Content-Type", content_type) :: auth_headers ~token, bytes

let multipart_message_request ~token ~channel_id ~boundary ~payload files =
  if boundary_in_payload boundary ~payload files then Error Boundary_in_payload
  else
    let body = String.concat "" (multipart_parts ~literal:Fun.id boundary ~payload files) in
    Ok (message_request ~token ~channel_id (Multipart (boundary, body)))

let build_upload_request ~token ~channel_id ~boundary ?content
    ?reply_to_message_id ?(allowed_user_mentions = []) ?nonce
    ~files:(first, rest) () =
  let files = first :: rest in
  let payload =
    let message_fields = match content with
      | None -> []
      | Some content -> [ "content", `String content ]
    in
    post_payload_json ~message_fields ~reply_to_message_id ~allowed_user_mentions
      ~nonce files
  in
  multipart_message_request ~token ~channel_id ~boundary ~payload files

type document =
  { destination : snowflake
  ; body : message_body }

let check_message_size ~length parts =
  let rec check remaining = function
    | [] -> Ok ()
    | part :: rest ->
      let bytes = length part in
      if bytes > remaining then Error "Discord Create Message request exceeds 25 MiB"
      else check (remaining - bytes) rest
  in
  check max_message_request_bytes parts

(* All Create Message variants share these checks. Metadata and bytes
   traverse identical fields. The two encoders differ only in what a
   fragment holds. Nonces and boundaries are fixed-width hex. *)
let reply_to = function
  | None -> Ok None
  | Some id -> Result.map Option.some (snowflake_of_string id)
;;

let message_payload ~message_fields ~reply_to_message_id ~allowed_user_mentions
    ~nonce files =
  let open Result.Syntax in
  let* reply_to_message_id = reply_to reply_to_message_id in
  let* allowed_user_mentions =
    List.fold_right (fun user result ->
      let* id = snowflake_of_string user in
      let* rest = result in
      Ok (id :: rest)) allowed_user_mentions (Ok [])
  in
  let* () = if List.compare_length_with files max_files_per_message > 0
    then Error "too many attachments for one Discord message" else Ok () in
  Ok (post_payload_json ~message_fields ~reply_to_message_id ~allowed_user_mentions
    ~nonce:(Some nonce) files)
;;

let checked_parts ~literal ~length ~make_boundary ~payload files =
  let open Result.Syntax in
  match files with
  | [] ->
    let* () = check_message_size ~length [literal payload] in
    Ok None
  | _ :: _ ->
    let boundary = make_boundary () in
    let parts = multipart_parts ~literal boundary ~payload files in
    let* () = check_message_size ~length parts in
    Ok (Some (boundary, parts))
;;

let preflight ~payload files =
  Result.map (fun _ -> ())
    (checked_parts ~literal:String.length ~length:Fun.id
       ~make_boundary:(fun () -> sizing_boundary) ~payload files)
;;

let rec assemble destination ~payload files =
  let open Result.Syntax in
  let* multipart = checked_parts ~literal:Fun.id ~length:String.length
    ~make_boundary:fresh_boundary ~payload files in
  match multipart with
  | None -> Ok { destination; body = Json payload }
  | Some (boundary, parts) ->
    if boundary_in_payload boundary ~payload files then assemble destination ~payload files
    else Ok { destination; body = Multipart (boundary, String.concat "" parts) }
;;

let document_payload ~nonce ~reply_to_message_id ~uploads presentation =
  let open Result.Syntax in
  let* message_fields = Discord_document.fields presentation
    ~uploads:(List.map (fun (id, file) ->
      id, upload_filename file, upload_media_type file) uploads)
  in
  let files = List.map snd uploads in
  let* payload = message_payload ~message_fields ~reply_to_message_id
    ~allowed_user_mentions:(Discord_document.mention_user_ids presentation)
    ~nonce files in
  Ok (payload, files)
;;

let preflight_document ~channel_id ?reply_to_message_id ~uploads presentation =
  let open Result.Syntax in
  let* _destination = snowflake_of_string channel_id in
  let* payload, files = document_payload ~nonce:sizing_nonce ~reply_to_message_id ~uploads presentation in
  preflight ~payload files
;;

let prepare_document ~channel_id ?reply_to_message_id ~uploads presentation =
  let open Result.Syntax in
  let* destination = snowflake_of_string channel_id in
  let* payload, files = document_payload ~nonce:(fresh_nonce ()) ~reply_to_message_id ~uploads presentation in
  assemble destination ~payload files
;;

let build_document_request ~token { destination; body } =
  message_request ~token ~channel_id:destination body
;;

let document_timeout_sec ?timeout_sec document =
  let seconds =
    match timeout_sec, document.body with
    | Some seconds, _ -> seconds
    | None, Json _ -> Masc_http_client.default_request_timeout_sec
    | None, Multipart _ -> Env_config_discord.upload_timeout_sec ()
  in
  if Float.is_finite seconds && seconds > 0. then Ok seconds
  else Error (Request_refused "Discord request timeout must be finite and positive")
;;

let post_prepared ?(on_post = ignore) ~clock ?timeout_sec ~token ~request_kind document =
  let open Result.Syntax in
  let* timeout_sec = document_timeout_sec ?timeout_sec document in
  let url, headers, body = build_document_request ~token document in
  on_post Connector_laws.Share_unknown;
  let result =
    request ~clock ~timeout_sec ~url ~headers ~body ~method_:`POST
      ~request_id:(next_request_id request_kind) parse_response
  in
  on_post (post_status result);
  result
;;

let post_document ?on_post ~authorize ~clock ~token document =
  with_rate_limit_wait ~authorize ~clock (fun () ->
    post_prepared ?on_post ~clock ~token ~request_kind:"document" document)
;;

let file_payload ~content ~reply_to_message_id ~allowed_user_mentions ~nonce
    ~files:(first, rest) =
  let open Result.Syntax in
  let files = first :: rest in
  let* message_fields = match content with
    | None -> Ok []
    | Some text when not (String.is_valid_utf_8 text) ->
      Error "Discord content must be valid UTF-8"
    | Some text when String_util.utf8_length text <= message_content_limit ->
      Ok [ "content", `String text ]
    | Some _ -> Error "content exceeds the Discord message limit"
  in
  let* payload = message_payload ~message_fields ~reply_to_message_id ~allowed_user_mentions
    ~nonce files in
  Ok (payload, files)
;;

let preflight_files ?content ?reply_to_message_id ?(allowed_user_mentions = []) ~files () =
  let open Result.Syntax in
  let* payload, files = file_payload ~content ~reply_to_message_id ~allowed_user_mentions
    ~nonce:sizing_nonce ~files in
  preflight ~payload files
;;

let prepare_files ~channel_id ?content ?reply_to_message_id ?(allowed_user_mentions = [])
    ?(nonce = fresh_nonce ()) ~files () =
  let open Result.Syntax in
  let* destination = snowflake_of_string channel_id in
  let* payload, files = file_payload ~content ~reply_to_message_id ~allowed_user_mentions
    ~nonce ~files in
  assemble destination ~payload files
;;

let post_prepared_files ~clock ?timeout_sec ~token document =
  post_prepared ~clock ?timeout_sec ~token ~request_kind:"upload" document
;;

let send_files ~clock ?timeout_sec
    ~token ~channel_id ?content ?reply_to_message_id
    ?allowed_user_mentions ?nonce ~files () =
  let open Result.Syntax in
  let* document = prepare_files ~channel_id ?content ?reply_to_message_id
    ?allowed_user_mentions ?nonce ~files ()
    |> Result.map_error (fun detail -> Request_refused detail) in
  post_prepared_files ~clock ?timeout_sec ~token document

(* ── Voice message ───────────────────────────────────────────────── *)

(* Message flag IS_VOICE_MESSAGE. A voice message carries one audio file and
   no content, and cannot be edited afterwards. *)
let voice_message_flag = 1 lsl 13

(* Voice Messages: clients downsample so that "no more than 256 datapoints
   are in the waveform", one byte per datapoint. *)
let voice_waveform_max_points = 256

(* Clients upload "a 1 channel, 48000 Hz, 32kbps Opus stream in an OGG
   container" (Voice Messages, as of 2023-04-14). The part's Content-Type
   must begin with "audio/" for Discord to read duration_secs and waveform. *)
let voice_message_filename = "voice-message.ogg"
let voice_message_media_type = "audio/ogg"

(* RFC 3533 section 6: every Ogg page begins with the capture pattern. *)
let ogg_capture_pattern = "OggS"

type voice_clip =
  { voice_ogg : string
  ; voice_duration_secs : float
  ; voice_waveform : string
  }

let voice_clip ~duration_secs ~waveform ogg =
  let points = String.length waveform in
  if not (Float.is_finite duration_secs && duration_secs > 0.0) then
    Error "Discord voice message duration must be a positive number of seconds"
  else if points = 0 || points > voice_waveform_max_points then
    Error
      (Printf.sprintf "Discord voice message waveform must have 1 to %d points"
         voice_waveform_max_points)
  else if not (String.starts_with ~prefix:ogg_capture_pattern ogg) then
    Error "Discord voice message audio must be an Ogg stream"
  else Ok { voice_ogg = ogg; voice_duration_secs = duration_secs; voice_waveform = waveform }

let voice_message_payload_json ~reply_to_message_id clip =
  let attachment =
    `Assoc
      [ "id", `Int 0
      ; "filename", `String voice_message_filename
      ; "duration_secs", `Float clip.voice_duration_secs
      ; "waveform", `String (Base64.encode_string clip.voice_waveform)
      ]
  in
  Yojson.Safe.to_string
    (`Assoc
       (add_message_reference reply_to_message_id
          [ "flags", `Int voice_message_flag
          ; "attachments", `List [ attachment ]
            (* No content, so no user to notify; a reply does not ping its
               author either, as {!send_message}'s replies do not. *)
          ; ( "allowed_mentions"
            , allowed_mentions_json ~is_reply:(Option.is_some reply_to_message_id) [] )
          ]))

let voice_clip_upload clip =
  { upload_filename = voice_message_filename
  ; upload_media_type = voice_message_media_type
  ; upload_description = None
  ; upload_bytes = clip.voice_ogg
  }

let build_voice_message_request ~token ~channel_id ~boundary
    ?reply_to_message_id ~clip () =
  let payload = voice_message_payload_json ~reply_to_message_id clip in
  multipart_message_request ~token ~channel_id ~boundary ~payload
    [ voice_clip_upload clip ]

let preflight_voice_message ?reply_to_message_id clip =
  let open Result.Syntax in
  let* reply_to_message_id = reply_to reply_to_message_id in
  let payload = voice_message_payload_json ~reply_to_message_id clip in
  preflight ~payload [metadata_of_upload (voice_clip_upload clip)]
;;

let prepare_voice_message ~channel_id ?reply_to_message_id clip =
  let open Result.Syntax in
  let* destination = snowflake_of_string channel_id in
  let* reply_to_message_id = reply_to reply_to_message_id in
  let payload = voice_message_payload_json ~reply_to_message_id clip in
  assemble destination ~payload [voice_clip_upload clip]
;;

let send_voice_message ~clock ?timeout_sec ~token
    ~channel_id ?reply_to_message_id ~clip () =
  let open Result.Syntax in
  let* document = prepare_voice_message ~channel_id ?reply_to_message_id clip
    |> Result.map_error (fun detail -> Request_refused detail) in
  post_prepared ~clock ?timeout_sec ~token ~request_kind:"voice" document
