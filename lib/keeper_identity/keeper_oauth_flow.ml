(** See keeper_oauth_flow.mli. Every provider-specific value here comes from
    the declaration; there is no branch that names a service. *)

module Provider = Keeper_oauth_provider

type tokens = {
  access_token : string;
  refresh_token : string option;
  expires_at : float option;
}

type pending = {
  provider_id : string;
  keeper : string;
  account : Keeper_oauth_account.t;
  verifier : string;
  state : string;
  redirect_uri : string;
  authorize_url : string;
}

type oauth_token_error =
  | Invalid_request
  | Invalid_client
  | Invalid_grant
  | Unauthorized_client
  | Unsupported_grant_type
  | Invalid_scope
  | Other_token_error of string

let oauth_token_error_to_string = function
  | Invalid_request -> "invalid_request"
  | Invalid_client -> "invalid_client"
  | Invalid_grant -> "invalid_grant"
  | Unauthorized_client -> "unauthorized_client"
  | Unsupported_grant_type -> "unsupported_grant_type"
  | Invalid_scope -> "invalid_scope"
  | Other_token_error code -> code

type token_error_detail = {
  oauth_error : oauth_token_error option;
  description : string option;
  raw_summary : string;
}

type exchange_error =
  | Transport of string
  | Provider_rejected of { status : int; body : string }
  | Malformed_response of string
  | State_mismatch
  | Issuer_mismatch of { expected : string; actual : string }
  | Missing_issuer of string

let max_error_summary_bytes = 240

let ascii_starts_with_ci ~haystack ~pos ~needle =
  let hlen = String.length haystack and nlen = String.length needle in
  if pos + nlen > hlen then false
  else
    let rec loop j =
      if j >= nlen then true
      else if Char.equal (Char.lowercase_ascii haystack.[pos + j]) (Char.lowercase_ascii needle.[j])
      then loop (j + 1)
      else false
    in
    loop 0

let is_tag_boundary c =
  Char.Ascii.is_white c || Char.equal c '>' || Char.equal c '/'

let find_close_tag_ci ~haystack ~from ~tag =
  let needle = "</" ^ tag in
  let hlen = String.length haystack and nlen = String.length needle in
  let rec scan i =
    if i + nlen > hlen then None
    else if
      ascii_starts_with_ci ~haystack ~pos:i ~needle
      && i + nlen < hlen
      && is_tag_boundary haystack.[i + nlen]
    then
      match String.index_from_opt haystack (i + nlen) '>' with
      | Some close_idx -> Some (close_idx + 1)
      | None -> Some hlen
    else scan (i + 1)
  in
  scan from

let strip_html_tags text =
  let len = String.length text in
  let max_extracted = max_error_summary_bytes * 4 in
  let buf = Buffer.create (min len max_extracted) in
  let is_tag_start i =
    i + 1 < len
    &&
    let next = text.[i + 1] in
    Char.Ascii.is_letter next || Char.equal next '/' || Char.equal next '!'
  in
  let rec loop i in_space =
    if i >= len || Buffer.length buf >= max_extracted then ()
    else if Char.equal text.[i] '<' && is_tag_start i then
      match String.index_from_opt text (i + 1) '>' with
      | None -> ()
      | Some close_idx ->
        let after_open = close_idx + 1 in
        let is_raw_block tag =
          let tlen = String.length tag in
          ascii_starts_with_ci ~haystack:text ~pos:(i + 1) ~needle:tag
          && i + 1 + tlen < len
          && is_tag_boundary text.[i + 1 + tlen]
        in
        let next_space = Buffer.length buf > 0 in
        if is_raw_block "script" then
          (match find_close_tag_ci ~haystack:text ~from:after_open ~tag:"script" with
           | Some next_i -> loop next_i next_space
           | None -> ())
        else if is_raw_block "style" then
          (match find_close_tag_ci ~haystack:text ~from:after_open ~tag:"style" with
           | Some next_i -> loop next_i next_space
           | None -> ())
        else loop after_open next_space
    else if Char.Ascii.is_white text.[i] then
      loop (i + 1) (Buffer.length buf > 0)
    else (
      if in_space && Buffer.length buf > 0 then Buffer.add_char buf ' ';
      Buffer.add_char buf text.[i];
      loop (i + 1) false)
  in
  loop 0 false;
  Buffer.contents buf

let summarize_text text =
  let len = String.length text in
  let buf = Buffer.create (min len max_error_summary_bytes) in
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
        let emitted_bytes = if valid then step else 3 in
        let added = emitted_bytes + if need_space then 1 else 0 in
        if Buffer.length buf + added > max_error_summary_bytes then true
        else (
          if need_space then Buffer.add_char buf ' ';
          if valid then Buffer.add_substring buf text i step
          else Buffer.add_utf_8_uchar buf Uchar.rep;
          loop (i + step) false)
  in
  let truncated = loop 0 false in
  if truncated then Buffer.add_string buf "...";
  Buffer.contents buf

let strict_token_error pairs =
  match List.assoc_opt "error" pairs with
  | Some (`String "invalid_request") -> Some Invalid_request
  | Some (`String "invalid_client") -> Some Invalid_client
  | Some (`String "invalid_grant") -> Some Invalid_grant
  | Some (`String "unauthorized_client") -> Some Unauthorized_client
  | Some (`String "unsupported_grant_type") -> Some Unsupported_grant_type
  | Some (`String "invalid_scope") -> Some Invalid_scope
  | Some (`String raw) ->
    let cleaned = summarize_text raw in
    if String.equal cleaned "" then None else Some (Other_token_error cleaned)
  | Some _ | None -> None

let description_member pairs =
  match List.assoc_opt "error_description" pairs with
  | Some (`String value) ->
    let cleaned = summarize_text value in
    if String.equal cleaned "" then None else Some cleaned
  | Some _ | None -> None

let parse_token_error_body body =
  match Yojson.Safe.from_string body with
  | `Assoc pairs ->
    let oauth_error = strict_token_error pairs in
    let description = description_member pairs in
    { oauth_error; description; raw_summary = summarize_text body }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _
  | exception Yojson.Json_error _ ->
    { oauth_error = None; description = None; raw_summary = summarize_text (strip_html_tags body) }

let refused_with = function
  | Provider_rejected { body; _ } -> (parse_token_error_body body).oauth_error
  | Transport _ | Malformed_response _ | State_mismatch
  | Issuer_mismatch _ | Missing_issuer _ -> None

let is_invalid_client error =
  match refused_with error with
  | Some Invalid_client -> true
  | Some
      ( Invalid_request | Invalid_grant | Unauthorized_client
      | Unsupported_grant_type | Invalid_scope | Other_token_error _ )
  | None -> false

let is_invalid_grant error =
  match refused_with error with
  | Some Invalid_grant -> true
  | Some
      ( Invalid_request | Invalid_client | Unauthorized_client
      | Unsupported_grant_type | Invalid_scope | Other_token_error _ )
  | None -> false

let token_error_summary detail =
  match detail.oauth_error, detail.description with
  | Some code, Some desc -> Printf.sprintf "%s (%s)" (oauth_token_error_to_string code) desc
  | Some code, None -> oauth_token_error_to_string code
  | None, Some desc -> desc
  | None, None ->
    if String.equal detail.raw_summary "" then "empty response body" else detail.raw_summary

let token_error_guidance ~status (detail : token_error_detail) =
  match detail.oauth_error with
  | Some Invalid_client ->
    Some
      "The provider rejected the OAuth client credentials (a dynamic client registration may have expired/been purged, or the saved app credentials/auth method do not match). Re-attach the provider or check Keeper Identity ('앱 설정')."
  | Some Invalid_grant ->
    Some
      "The authorization code or refresh token is expired, revoked, or already spent. Start a new login to re-attach this Keeper."
  | Some Invalid_scope ->
    Some
      "The provider rejected the requested scopes. Check [oauth].scope in the provider declaration or the saved app's scopes."
  | Some Unauthorized_client ->
    Some
      "This OAuth client is not permitted to perform this grant type. Check the app configuration at the provider."
  | Some (Invalid_request | Unsupported_grant_type | Other_token_error _) -> None
  | None ->
    if status = 403 then
      Some
        "The token endpoint returned HTTP 403 without an OAuth error payload (often a WAF or proxy block). Check keeper_oauth.user_agent_product in runtime.toml and network egress."
    else if status = 429 then
      Some "The token endpoint rate-limited this request. Wait briefly and retry."
    else if status >= 500 then
      Some "The provider's token endpoint returned a server error. Retry shortly."
    else None

let exchange_error_to_string = function
  | Transport detail -> Printf.sprintf "the token request did not complete: %s" detail
  | Provider_rejected { status; body } ->
    let detail = parse_token_error_body body in
    let base =
      Printf.sprintf "the provider refused the exchange (HTTP %d): %s"
        status (token_error_summary detail)
    in
    (match token_error_guidance ~status detail with
     | Some guidance -> base ^ ". " ^ guidance
     | None -> base)
  | Malformed_response detail ->
    Printf.sprintf "the provider's answer could not be read: %s" detail
  | State_mismatch ->
    "the callback echoed a state this exchange did not send"
  | Issuer_mismatch { expected; actual } ->
    Printf.sprintf
      "the callback named issuer %s, which does not match expected authorization server %s (RFC 9207)"
      (summarize_text actual) (summarize_text expected)
  | Missing_issuer expected ->
    Printf.sprintf
      "the callback omitted the iss parameter that authorization server %s advertised (RFC 9207)"
      (summarize_text expected)

let select_token_auth_method ?preferred ~(discovered : Keeper_oauth_discovery.t) ~client_secret () =
  match client_secret with
  | None -> Provider.Public_client
  | Some _ ->
    (match preferred with
     | Some Provider.Client_secret_basic -> Provider.Client_secret_basic
     | Some Provider.Client_secret_post -> Provider.Client_secret_post
     | Some Provider.Public_client | None ->
       let methods = discovered.Keeper_oauth_discovery.token_endpoint_auth_methods_supported in
       if List.mem "client_secret_basic" methods && not (List.mem "client_secret_post" methods)
       then Provider.Client_secret_basic
       else Provider.Client_secret_post)

type post =
  url:string -> headers:(string * string) list -> body:string ->
  (int * string, string) result

(* The production transport to the token endpoint: one short JSON round
   trip, bounded by [timeout_sec] on [clock]. There is no default, because
   the shared client's default arm is unbounded and a token endpoint that
   never answers would hold whichever turn was renewing. *)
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

(* RFC 7636 wants 43-128 unreserved characters. Hex from the process crypto
   source is unreserved by construction, so no escaping question arises at
   the point where a mistake would silently weaken the proof. *)
let fresh_verifier () = Random_id.hex ~bytes:32
let fresh_state () = Random_id.hex ~bytes:16

let query pairs =
  pairs
  |> List.map (fun (key, value) ->
       Printf.sprintf "%s=%s" (Uri.pct_encode key) (Uri.pct_encode value))
  |> String.concat "&"

let begin_authorization
      ~(provider : Provider.t)
      ~(discovered : Keeper_oauth_discovery.t)
      ~client_id
      ~scopes
      ~redirect_uri
      ~keeper
      ~account
  =
  let verifier = fresh_verifier () in
  let state = fresh_state () in
  (* A server that names no scopes gets no scope parameter. "scope=" is not
     an empty list, it is a malformed one, and some servers answer it with
     invalid_scope. *)
  let scope =
    match
      match scopes with
      (* The selected client can specify its own scopes. *)
      | [] -> discovered.Keeper_oauth_discovery.scopes_supported
      | asked -> asked
    with
    | [] -> []
    | scopes -> [ "scope", String.concat " " scopes ]
  in
  let parameters =
    let base =
      [ "response_type", "code"
      ; "client_id", client_id
      ; "redirect_uri", redirect_uri
      ]
      @ scope
      @ [ "state", state
      ; "code_challenge", Pkce.s256 verifier
      ; "code_challenge_method", "S256"
        (* RFC 8707: name the resource the token is for, so a token minted for
           one MCP server cannot be presented to another. *)
      ; "resource", discovered.Keeper_oauth_discovery.resource
      ; "prompt", "consent"
      ]
    in
    let overrides = provider.Provider.authorize_params in
    let overridden_keys = List.map fst overrides in
    let filtered_base =
      List.filter (fun (k, _) -> not (List.mem k overridden_keys)) base
    in
    filtered_base @ overrides
  in
  let merge_authorize_url base_url generated_params =
    let base_uri = Uri.of_string base_url in
    let existing_params =
      List.concat_map
        (fun (k, vs) ->
          if String.equal k "" then []
          else
            match vs with
            | [] -> [ k, "" ]
            | values -> List.map (fun v -> k, v) values)
        (Uri.query base_uri)
    in
    let existing_resources =
      List.filter_map
        (fun (k, v) -> if String.equal k "resource" then Some v else None)
        existing_params
    in
    let deduped_generated =
      List.filter
        (fun (k, v) -> not (String.equal k "resource" && List.mem v existing_resources))
        generated_params
    in
    let replaced_keys =
      List.filter_map
        (fun (k, _) -> if String.equal k "resource" then None else Some k)
        deduped_generated
    in
    let kept_existing =
      List.filter (fun (k, _) -> not (List.mem k replaced_keys)) existing_params
    in
    let merged = kept_existing @ deduped_generated in
    let base_clean =
      Uri.to_string (Uri.with_fragment (Uri.with_query base_uri []) None)
    in
    let with_query =
      match merged with
      | [] -> base_clean
      | params -> base_clean ^ "?" ^ query params
    in
    match Uri.fragment base_uri with
    | None -> with_query
    | Some frag -> with_query ^ "#" ^ Uri.pct_encode ~component:`Fragment frag
  in
  { provider_id = provider.Provider.id
  ; keeper
  ; account
  ; verifier
  ; state
  ; redirect_uri
  ; authorize_url = merge_authorize_url discovered.Keeper_oauth_discovery.authorize_url parameters
  }

let form_headers =
  [ "Content-Type", "application/x-www-form-urlencoded"
  ; "Accept", "application/json"
  ]

(* [expires_in] is seconds from now, so the answer is only meaningful next to
   the moment it was read. Storing the instant rather than the duration means
   a later reader does not have to know when the exchange happened. *)
let tokens_of_response ~now body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error detail -> Error (Malformed_response detail)
  | json ->
    let member key =
      match json with
      | `Assoc pairs -> List.assoc_opt key pairs
      | _ -> None
    in
    (match member "access_token" with
     | Some (`String access_token) when String.trim access_token <> "" ->
       let refresh_token =
         match member "refresh_token" with
         | Some (`String value) when String.trim value <> "" -> Some value
         | Some _ | None -> None
       in
       let expires_in =
         match member "expires_in" with
         | Some (`Int seconds) -> Some (float_of_int seconds)
         | Some (`Float seconds) -> Some seconds
         | Some (`String s) -> float_of_string_opt s
         | Some _ | None -> None
       in
       (* RFC 6749 5.1 makes both optional, and neither absence is a failure
          to read the answer. A token that states no expiry is what Slack
          issues for an app without token rotation; refusing it here read as
          a parsing bug to an operator whose app was simply configured that
          way. What a Keeper can do with what came back is a question for
          whoever stores it, so both absences are carried rather than
          decided here. *)
       Ok
         { access_token
         ; refresh_token
         ; expires_at = Option.map (fun seconds -> now +. seconds) expires_in
         }
     | Some _ | None ->
       Error (Malformed_response "the answer carries no non-empty access_token"))

(* RFC 6749 §2.3.1 / Appendix B: application/x-www-form-urlencoded encoding for
   HTTP Basic client credentials. Unreserved characters stay verbatim, space
   becomes '+', and every other octet (including ':') is percent-encoded so the
   "username:password" delimiter is never ambiguous. *)
let form_urlencoded_encode s =
  let len = String.length s in
  let buf = Buffer.create len in
  for i = 0 to len - 1 do
    match s.[i] with
    | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' | '_' | '.' | '~' as c ->
      Buffer.add_char buf c
    | ' ' -> Buffer.add_char buf '+'
    | c -> Printf.bprintf buf "%%%02X" (Char.code c)
  done;
  Buffer.contents buf

(* RFC 6749 §2.3.1: client_secret_basic carries form-urlencoded client_id and
   client_secret in the HTTP Authorization Basic header and omits them from the
   form body; client_secret_post carries them in the form body. *)
let client_auth_headers_and_params ~auth_method ~client_id ~client_secret parameters =
  match auth_method, client_secret with
  | Provider.Client_secret_basic, Some secret ->
    let raw = form_urlencoded_encode client_id ^ ":" ^ form_urlencoded_encode secret in
    ("Authorization", "Basic " ^ Base64.encode_string raw) :: form_headers, parameters
  | Provider.Client_secret_post, Some secret ->
    form_headers, parameters @ [ "client_id", client_id; "client_secret", secret ]
  | Provider.Public_client, (Some _ | None)
  | (Provider.Client_secret_post | Provider.Client_secret_basic), None ->
    form_headers, parameters @ [ "client_id", client_id ]

(* RFC 6749 5.2 puts a refusal in an "error" member and asks for a 4xx to
   carry it. Not every server sends the status: Slack's token endpoint
   answers a rejected code with 200 and {"ok":false,"error":"invalid_code"}.
   Reading the status alone turns that into "the answer cannot be read",
   which sends an operator looking for a parsing bug instead of at the
   reason the server gave them. The member is what says no; the status only
   says so when it does. *)
let refusal body =
  match Yojson.Safe.from_string body with
  | exception Yojson.Json_error _ -> None
  | `Assoc pairs ->
    (match List.assoc_opt "error" pairs with
     | Some (`String reason) when String.trim reason <> "" -> Some reason
     | Some _ | None -> None)
  | _ -> None

let exchange ~post ~discovered ~now ~headers parameters =
  match
    post ~url:discovered.Keeper_oauth_discovery.token_url ~headers
      ~body:(query parameters)
  with
  | Error detail -> Error (Transport detail)
  | Ok (status, body) when status >= 200 && status < 300 ->
    (match refusal body with
     | Some _ -> Error (Provider_rejected { status; body })
     | None -> tokens_of_response ~now body)
  | Ok (status, body) -> Error (Provider_rejected { status; body })

let verify_callback_iss ~(discovered : Keeper_oauth_discovery.t) ~allow_missing_iss iss =
  match iss with
  | Some raw ->
    let actual = String.trim raw in
    if String.equal actual "" then
      Error (Issuer_mismatch { expected = discovered.issuer; actual = raw })
    else if Keeper_oauth_discovery.callback_issuer_matches ~expected:discovered.issuer ~actual
    then Ok ()
    else Error (Issuer_mismatch { expected = discovered.issuer; actual })
  | None ->
    if discovered.iss_parameter_supported && not allow_missing_iss
    then Error (Missing_issuer discovered.issuer)
    else Ok ()

let complete
      ~post
      ?client_secret
      ?auth_method
      ?iss
      ?(allow_missing_iss = false)
      ~(discovered : Keeper_oauth_discovery.t)
      ~client_id
      ~pending
      ~code
      ~state
      ~now
      ()
  =
  (* Checked before anything is sent: a code that arrived under another
     exchange's state or another authorization server's iss is not this
     Keeper's to redeem. *)
  if not (String.equal state pending.state)
  then Error State_mismatch
  else
    match verify_callback_iss ~discovered ~allow_missing_iss iss with
    | Error _ as err -> err
    | Ok () ->
      let resolved_auth =
        select_token_auth_method ?preferred:auth_method ~discovered ~client_secret ()
      in
      let headers, parameters =
        client_auth_headers_and_params ~auth_method:resolved_auth ~client_id ~client_secret
          [ "grant_type", "authorization_code"
          ; "code", code
          ; "redirect_uri", pending.redirect_uri
          ; "code_verifier", pending.verifier
          ; "resource", discovered.Keeper_oauth_discovery.resource
          ]
      in
      exchange ~post ~discovered ~now ~headers parameters

let refresh
      ~post
      ?client_secret
      ?auth_method
      ~(discovered : Keeper_oauth_discovery.t)
      ~client_id
      ~refresh_token
      ~now
      ()
  =
  let resolved_auth =
    select_token_auth_method ?preferred:auth_method ~discovered ~client_secret ()
  in
  let headers, parameters =
    client_auth_headers_and_params ~auth_method:resolved_auth ~client_id ~client_secret
      [ "grant_type", "refresh_token"
      ; "refresh_token", refresh_token
      ; "resource", discovered.Keeper_oauth_discovery.resource
      ]
  in
  exchange ~post ~discovered ~now ~headers parameters

let needs_renewal ~(provider : Provider.t) ~expires_at ~now =
  now +. float_of_int provider.Provider.renew_before_sec >= expires_at

(* RFC 7009. Telling the authorization server to forget a token is a
   different act from deleting our copy of it: a refresh token that is only
   deleted here keeps working until it expires, from a client nobody can see
   any more. It is best effort because the operator cannot make a provider
   that publishes no revocation endpoint, or answers a failure, forget --
   the local deletion has already happened and is reported separately. *)
type revoke_error =
  | Revoke_transport of string
  | Revoke_rejected of { status : int; body : string }

let revoke_error_to_string = function
  | Revoke_transport detail ->
    Printf.sprintf "the revoke request did not complete: %s" detail
  | Revoke_rejected { status; body } ->
    let detail = parse_token_error_body body in
    Printf.sprintf "the revoke request was refused with %d: %s" status
      (token_error_summary detail)

let revoke ~post ?client_secret ?(auth_method = Provider.Client_secret_post) ~url ~client_id ~token
      ~token_type_hint () =
  let headers, parameters =
    client_auth_headers_and_params ~auth_method ~client_id ~client_secret
      [ "token", token; "token_type_hint", token_type_hint ]
  in
  match post ~url ~headers ~body:(query parameters) with
  | Error detail -> Error (Revoke_transport detail)
  | Ok (status, _) when status >= 200 && status < 300 -> Ok ()
  | Ok (status, body) -> Error (Revoke_rejected { status; body })
