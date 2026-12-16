(** See keeper_oauth_registration.mli. *)

type error =
  | Transport of string
  | Refused of { status : int; body : string }
  | Malformed of string

type rfc7591_error =
  | Invalid_redirect_uri
  | Invalid_client_metadata
  | Invalid_software_statement
  | Unapproved_software_statement
  | Other_error of string

type refusal_detail = {
  oauth_error : rfc7591_error option;
  description : string option;
  raw_summary : string;
}

type refusal_reason =
  | Redirect_uri_rejected
  | Metadata_rejected
  | Client_not_admitted
  | Registration_auth_required
  | Registration_unsupported
  | Rate_limited
  | Server_unavailable
  | Other_refusal

let rfc7591_error_to_string = function
  | Invalid_redirect_uri -> "invalid_redirect_uri"
  | Invalid_client_metadata -> "invalid_client_metadata"
  | Invalid_software_statement -> "invalid_software_statement"
  | Unapproved_software_statement -> "unapproved_software_statement"
  | Other_error code -> code

let max_raw_summary_bytes = 240

(* Collapse runs of ASCII whitespace, drop C0/C1/BiDi control characters, replace
   invalid UTF-8 bytes with U+FFFD, and truncate on a valid UTF-8 codepoint
   boundary so an HTML error page never buries the actionable diagnosis or
   injects terminal escape sequences. *)
let summarize_text text =
  let len = String.length text in
  let buf = Buffer.create (min len max_raw_summary_bytes) in
  let is_dropped_codepoint cp =
    (cp >= 0x80 && cp <= 0x9F)
    || cp = 0x061C
    || cp = 0x200E
    || cp = 0x200F
    || (cp >= 0x202A && cp <= 0x202E)
    || (cp >= 0x2066 && cp <= 0x2069)
  in
  let rec loop i in_space =
    if i >= len then false
    else
      let decode = String.get_utf_8_uchar text i in
      let step = max 1 (Uchar.utf_decode_length decode) in
      let valid = Uchar.utf_decode_is_valid decode in
      let cp = if valid then Uchar.to_int (Uchar.utf_decode_uchar decode) else -1 in
      let is_ascii_ws =
        (step = 1 && Char.Ascii.is_white text.[i])
        || (valid && (cp = 0x2028 || cp = 0x2029))
      in
      let is_dropped_control =
        if step = 1 then (not is_ascii_ws) && Char.Ascii.is_control text.[i]
        else valid && is_dropped_codepoint cp
      in
      if is_ascii_ws then
        loop (i + step) (Buffer.length buf > 0)
      else if is_dropped_control then
        loop (i + step) in_space
      else
        let need_space = in_space && Buffer.length buf > 0 in
        (* U+FFFD replacement character encodes as 3 bytes in UTF-8. *)
        let emitted_bytes = if valid then step else 3 in
        let added = emitted_bytes + if need_space then 1 else 0 in
        if Buffer.length buf + added > max_raw_summary_bytes then true
        else (
          if need_space then Buffer.add_char buf ' ';
          if valid then Buffer.add_substring buf text i step
          else Buffer.add_utf_8_uchar buf Uchar.rep;
          loop (i + step) false)
  in
  let truncated = loop 0 false in
  if truncated then Buffer.add_string buf "...";
  Buffer.contents buf

let strict_rfc7591_error pairs =
  match List.assoc_opt "error" pairs with
  | Some (`String "invalid_redirect_uri") -> Some Invalid_redirect_uri
  | Some (`String "invalid_client_metadata") -> Some Invalid_client_metadata
  | Some (`String "invalid_software_statement") -> Some Invalid_software_statement
  | Some (`String "unapproved_software_statement") -> Some Unapproved_software_statement
  | Some (`String raw) ->
    let cleaned = summarize_text raw in
    if String.equal cleaned "" then None else Some (Other_error cleaned)
  | Some _ | None -> None

let description_member pairs =
  match List.assoc_opt "error_description" pairs with
  | Some (`String value) ->
    let cleaned = summarize_text value in
    if String.equal cleaned "" then None else Some cleaned
  | Some _ | None -> None

let parse_refusal_body body =
  let raw_summary = summarize_text body in
  match Yojson.Safe.from_string body with
  | `Assoc pairs ->
    let oauth_error = strict_rfc7591_error pairs in
    let description = description_member pairs in
    { oauth_error; description; raw_summary }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _
  | exception Yojson.Json_error _ ->
    { oauth_error = None; description = None; raw_summary }

let classify_refusal ~status ~body =
  let detail = parse_refusal_body body in
  let reason =
    match detail.oauth_error with
    | Some Invalid_redirect_uri -> Redirect_uri_rejected
    | Some (Invalid_client_metadata | Invalid_software_statement) -> Metadata_rejected
    | Some Unapproved_software_statement -> Client_not_admitted
    | Some (Other_error _) ->
      if status = 403 then Client_not_admitted
      else if status = 401 then Registration_auth_required
      else if status = 404 || status = 405 || status = 501 then Registration_unsupported
      else if status = 429 then Rate_limited
      else if status >= 500 then Server_unavailable
      else Other_refusal
    | None ->
      if status = 403 then Client_not_admitted
      else if status = 401 then Registration_auth_required
      else if status = 404 || status = 405 || status = 501 then Registration_unsupported
      else if status = 400 then Metadata_rejected
      else if status = 429 then Rate_limited
      else if status >= 500 then Server_unavailable
      else Other_refusal
  in
  reason, detail

let refusal_summary detail =
  match detail.oauth_error, detail.description with
  | Some code, Some desc ->
    Printf.sprintf "%s (%s)" (rfc7591_error_to_string code) desc
  | Some code, None -> rfc7591_error_to_string code
  | None, Some desc -> desc
  | None, None ->
    if String.equal detail.raw_summary "" then "empty response body" else detail.raw_summary

let error_to_string = function
  | Transport detail ->
    Printf.sprintf "the registration request did not complete: %s" detail
  | Refused { status; body } ->
    let detail = parse_refusal_body body in
    Printf.sprintf "the server declined to register a client (HTTP %d): %s"
      status (refusal_summary detail)
  | Malformed detail ->
    Printf.sprintf "the registration answer could not be read: %s" detail

type registered = {
  client_id : string;
  client_secret : string option;
  secret_expires_at : float option;
  issued_at : float;
}

type post =
  url:string -> headers:(string * string) list -> body:string ->
  (int * string, string) result

(* The production transport: one registration request bounded by
   [timeout_sec] on [clock]. No default, for the same reason as the other
   OAuth hops: the shared client's default arm is unbounded. *)
let with_user_agent user_agent headers =
  match user_agent with
  | Some ua when String.trim ua <> "" ->
    let has_ua =
      List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) "user-agent") headers
    in
    if has_ua then headers else ("User-Agent", String.trim ua) :: headers
  | Some _ | None -> headers

let http_post ?user_agent ~clock ~timeout_sec () : post =
  fun ~url ~headers ~body ->
    let headers = with_user_agent user_agent headers in
    Masc_http_client.post_sync ~clock ~timeout_sec ~url ~headers ~body ()

type application_type = Native | Web

module Provider = Keeper_oauth_provider

let client_metadata ~client_name ~redirect_uris =
  [ "client_name", `String client_name
  ; "redirect_uris", `List (List.map (fun uri -> `String uri) redirect_uris)
  ; "grant_types", `List [ `String "authorization_code"; `String "refresh_token" ]
  ; "response_types", `List [ `String "code" ]
  ]
;;

let request_body ~(oauth : Provider.oauth) ~application_type ~client_name ~redirect_uri =
  let auth_method =
    match oauth.token_endpoint_auth_method with
    | Provider.Public_client -> "none"
    | Provider.Client_secret_post -> "client_secret_post"
    | Provider.Client_secret_basic -> "client_secret_basic"
  in
  let scope =
    match oauth.scopes with
    | [] -> []
    | scopes -> [ "scope", `String (String.concat " " scopes) ]
  in
  Yojson.Safe.to_string
    (`Assoc
       (client_metadata ~client_name ~redirect_uris:[ redirect_uri ]
       @ [ "application_type", `String (match application_type with Native -> "native" | Web -> "web")
       ; "token_endpoint_auth_method", `String auth_method
       ] @ scope))

let register
      ~post
      ~oauth
      ~application_type
      ~registration_url
      ~client_name
      ~redirect_uri
      ()
  =
  match
    post ~url:registration_url
      ~headers:[ "Content-Type", "application/json"; "Accept", "application/json" ]
      ~body:(request_body ~oauth ~application_type ~client_name ~redirect_uri)
  with
  | Error detail -> Error (Transport detail)
  | Ok (status, body) when status < 200 || status >= 300 ->
    Error (Refused { status; body })
  | Ok (_, body) ->
    (match Yojson.Safe.from_string body with
     | exception Yojson.Json_error detail -> Error (Malformed detail)
     | `Assoc pairs ->
       (match List.assoc_opt "client_id" pairs with
        | Some (`String raw_client_id) when String.trim raw_client_id <> "" ->
          (* Trimmed once, here, so the code exchange and every later renewal
             present the same string the client record holds. *)
          let client_id = String.trim raw_client_id in
          let issued_at =
            match List.assoc_opt "client_id_issued_at" pairs with
            | Some (`Int seconds) -> float_of_int seconds
            | Some (`Float seconds) -> seconds
            | Some _ | None -> 0.0
          in
          (* A secret here is the server saying its token endpoint wants
             one. Metadata cannot be trusted for this either way: Vercel and
             Hugging Face both omit "none" from the methods they list and
             both register a public client. *)
          let client_secret =
            match List.assoc_opt "client_secret" pairs with
            | Some (`String value) when String.trim value <> "" -> Some (String.trim value)
            | Some _ | None -> None
          in
          (* RFC 7591 section 3.2.1 requires this beside an issued secret and
             gives 0 the meaning "will not expire". Reading it is what lets a
             renewal stop before presenting a secret the server has said it
             will forget. A server that issues a secret and omits the field
             has stated no deadline; that is recorded as [None] and the
             server's own answer decides. *)
          let secret_expires_at =
            match client_secret, List.assoc_opt "client_secret_expires_at" pairs with
            | None, _ -> None
            | Some _, Some (`Int seconds) -> Some (float_of_int seconds)
            | Some _, Some (`Float seconds) -> Some seconds
            | Some _, (Some _ | None) -> None
          in
          (match oauth.token_endpoint_auth_method, client_secret with
           | Provider.Client_secret_post, None ->
             Error (Malformed "registration requested client_secret_post but received no client secret")
           | Provider.Client_secret_basic, None ->
             Error (Malformed "registration requested client_secret_basic but received no client secret")
           | (Provider.Client_secret_post | Provider.Client_secret_basic), Some _
           | Provider.Public_client, _ ->
             Ok { client_id; client_secret; secret_expires_at; issued_at })
        | Some _ | None ->
          Error (Malformed "the answer carries no non-empty client_id"))
     | _ -> Error (Malformed "the answer is not an object"))
