(** See keeper_oauth_discovery.mli. Two public hops, no credential involved:
    this runs before anyone has one. *)

type error =
  | Bad_mcp_url of string
  | Transport of { url : string; detail : string }
  | Not_published of { url : string; status : int }
  | Rejected of { url : string; status : int }
  | Malformed of { url : string; detail : string }
  | Issuer_mismatch of { url : string; expected : string; actual : string }
  | No_authorization_server of string

let max_issuer_display_bytes = 240

let sanitize_display_value text =
  let len = String.length text in
  let buf = Buffer.create (min len max_issuer_display_bytes) in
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
      let is_ws =
        (step = 1 && Char.Ascii.is_white text.[i])
        || (valid && (cp = 0x2028 || cp = 0x2029))
      in
      let is_dropped =
        if step = 1 then (not is_ws) && Char.Ascii.is_control text.[i]
        else valid && is_dropped_codepoint cp
      in
      if is_ws then loop (i + step) (Buffer.length buf > 0)
      else if is_dropped then loop (i + step) in_space
      else
        let need_space = in_space && Buffer.length buf > 0 in
        let emitted = if valid then step else 3 in
        let added = emitted + if need_space then 1 else 0 in
        if Buffer.length buf + added > max_issuer_display_bytes then true
        else (
          if need_space then Buffer.add_char buf ' ';
          if valid then Buffer.add_substring buf text i step
          else Buffer.add_utf_8_uchar buf Uchar.rep;
          loop (i + step) false)
  in
  let truncated = loop 0 false in
  if truncated then Buffer.add_string buf "...";
  Buffer.contents buf

let error_to_string = function
  | Bad_mcp_url url -> Printf.sprintf "%S is not an https URL with a host" url
  | Transport { url; detail } ->
    Printf.sprintf "could not reach %s: %s" url detail
  | Not_published { url; status } ->
    Printf.sprintf "%s answered %d; this server publishes no such metadata" url
      status
  | Rejected { url; status } ->
    Printf.sprintf
      "%s answered %d to the metadata request; it refused the request rather \
       than reporting the document absent (a 404 would mean absent)"
      url status
  | Malformed { url; detail } ->
    Printf.sprintf "%s answered with something unreadable: %s" url detail
  | Issuer_mismatch { url; expected; actual } ->
    Printf.sprintf
      "%s returned metadata for issuer %s, which does not match expected authorization server %s"
      url (sanitize_display_value actual) (sanitize_display_value expected)
  | No_authorization_server resource ->
    Printf.sprintf
      "%s published its metadata but named no authorization server" resource

type t = {
  resource : string;
  issuer : string;
  authorize_url : string;
  token_url : string;
  supports_public_cimd : bool;
  registration_url : string option;
  revocation_endpoint : string option;
  scopes_supported : string list;
  token_endpoint_auth_methods_supported : string list;
  iss_parameter_supported : bool;
  supports_pkce_s256 : bool;
}

type get = url:string -> (int * string, string) result

(* The shared client adds a default User-Agent when none is supplied. *)
let discovery_headers user_agent =
  let base = [ "Accept", "application/json, */*" ] in
  match user_agent with
  | Some ua when String.trim ua <> "" -> ("User-Agent", String.trim ua) :: base
  | Some _ | None -> base

(* The production transports, each one short JSON round trip bounded by
   [timeout_sec] on [clock]. No defaults: the shared client's default arm is
   unbounded, and discovery runs on a keeper's turn when a token is renewed. *)
let http_get ?user_agent ~clock ~timeout_sec () : get =
  let headers = discovery_headers user_agent in
  fun ~url ->
    Masc_http_client.get_sync ~clock ~timeout_sec ~url ~headers ()

type ask_outcome =
  | Answered of (string * string) list
  | Unanswered
  | Origin_unreachable of string

type ask = url:string -> ask_outcome

let ask_outcome_of_failure (failure : Masc_http_client.failure) : ask_outcome =
  match failure with
  | Masc_http_client.Pool_unavailable ->
    Origin_unreachable (Masc_http_client.failure_to_string failure)
  | Masc_http_client.Request_failed err ->
    (match err with
     | Masc_http_client.Pool.Connect_failed _
     | Masc_http_client.Pool.Connect_held_back _
     | Masc_http_client.Pool.Invalid_request _ ->
       Origin_unreachable (Masc_http_client.failure_to_string failure)
     | Masc_http_client.Pool.Timed_out _
     | Masc_http_client.Pool.Idle_timed_out _
     | Masc_http_client.Pool.Body_limit_exceeded _
     | Masc_http_client.Pool.Exchange_failed _ ->
       Unanswered)

let http_ask ?user_agent ~clock ~timeout_sec () : ask =
  let headers = discovery_headers user_agent in
  fun ~url ->
    match
      Masc_http_client.request
        ~clock ~timeout_sec ~method_:`GET ~url ~headers ()
    with
    | Error failure -> ask_outcome_of_failure failure
    | Ok response -> Answered response.Masc_http_client.headers

open Result.Syntax

(* RFC 9728 puts the well-known segment between the origin and the resource
   path, not after it: the metadata for https://host/a/b lives at
   https://host/.well-known/oauth-protected-resource/a/b. Appending instead
   happens to work on some servers, which is exactly why it is worth being
   deliberate here rather than discovering the difference on the one that
   does not. *)
let origin_of_https_uri uri =
  match Uri.scheme uri, Uri.host uri, Uri.userinfo uri with
  | Some "https", Some host, None when host <> "" ->
    Some (Uri.to_string (Uri.with_path (Uri.with_query (Uri.with_fragment uri None) []) ""))
  | _ -> None

let well_known_url ~segment url =
  let uri = Uri.of_string url in
  match origin_of_https_uri uri with
  | Some origin ->
    let path = Uri.path uri in
    Ok (Printf.sprintf "%s/.well-known/%s%s" origin segment path)
  | None -> Error (Bad_mcp_url url)

(* RFC 9728 §3 root fallback: if path-scoped metadata endpoint returns 404,
   clients should retry at server origin root:
   https://host/.well-known/<segment> *)
let root_well_known_url ~segment url =
  let uri = Uri.of_string url in
  match origin_of_https_uri uri with
  | Some origin ->
    Ok (Printf.sprintf "%s/.well-known/%s" origin segment)
  | None -> Error (Bad_mcp_url url)

(* RFC 9728 5.1: a protected resource answers an unauthenticated request
   with a WWW-Authenticate header naming where its metadata is:

     Bearer resource_metadata="https://host/.well-known/...", error="..."

   The header is read by its grammar (RFC 9110 11.6.1), so the value comes
   from the resource_metadata parameter of a Bearer challenge, wherever it
   sits among the other parameters, and not from the same letters inside
   another parameter's quoted value. A header the grammar rejects names
   nothing, and the computed URL stands.

   A plaintext location is dropped rather than followed: the answer decides
   where a token comes from, and one fetched over http could be replaced on
   the way. *)
let resource_metadata_of_headers headers =
  match Masc_http_client.Www_authenticate.resource_metadata_of_headers headers with
  | None -> None
  | Some location ->
    let scheme = Uri.scheme (Uri.of_string location) in
    if Option.equal String.equal scheme (Some "https") then Some location
    else None

(* RFC 8414 3.1: a terminating "/" in the issuer is removed before the
   well-known segment goes in. Every Google Workspace MCP server names its
   authorization server as "https://accounts.google.com/", and the URL built
   with that slash left on answers 404 while the one without answers 200 --
   so this is the difference between reaching Google at all and not.

   Only the issuer. A protected resource keeps the path it was given:
   GitHub's names its metadata under "/mcp/" and serves it there. *)
let issuer_for_well_known issuer =
  let length = String.length issuer in
  if length > 1 && String.ends_with ~suffix:"/" issuer
  then String.sub issuer 0 (length - 1)
  else issuer

let entra_multi_tenant_servers =
  [ "https://login.microsoftonline.com/common/v2.0"
  ; "https://login.microsoftonline.com/organizations/v2.0"
  ; "https://login.microsoftonline.com/consumers/v2.0"
  ]

let entra_tenant_template_issuers =
  [ "https://login.microsoftonline.com/{tenantid}/v2.0"
  ; "https://login.microsoftonline.com/%7Btenantid%7D/v2.0"
  ; "https://login.microsoftonline.com/%7btenantid%7d/v2.0"
  ]

let is_entra_template_issuer value =
  let cleaned = issuer_for_well_known (String.trim value) in
  List.mem cleaned entra_tenant_template_issuers

let is_valid_entra_tenant_segment tenant =
  let len = String.length tenant in
  if len = 0 then false
  else
    let all_allowed =
      let rec loop i =
        if i >= len then true
        else
          match tenant.[i] with
          | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '-' -> loop (i + 1)
          | _ -> false
      in
      loop 0
    in
    if not all_allowed then false
    else
      match String.lowercase_ascii tenant with
      | "common" | "organizations" | "consumers" -> false
      | _ -> true

let is_concrete_entra_tenant_issuer value =
  let cleaned = issuer_for_well_known (String.trim value) in
  let uri = Uri.of_string cleaned in
  match
    Uri.scheme uri, Uri.host uri, Uri.port uri, Uri.userinfo uri, Uri.query uri, Uri.fragment uri
  with
  | Some "https", Some "login.microsoftonline.com", None, None, [], None ->
    (match String.split_on_char '/' (Uri.path uri) with
     | [ ""; tenant; "v2.0" ] -> is_valid_entra_tenant_segment tenant
     | _ -> false)
  | _ -> false

let issuers_equal ~expected ~actual =
  let expected_norm = issuer_for_well_known (String.trim expected) in
  let actual_norm = issuer_for_well_known (String.trim actual) in
  expected_norm <> "" && actual_norm <> "" && String.equal expected_norm actual_norm

let callback_issuer_matches ~expected ~actual =
  if issuers_equal ~expected ~actual then true
  else
    let expected_norm = issuer_for_well_known (String.trim expected) in
    let actual_norm = issuer_for_well_known (String.trim actual) in
    actual_norm <> ""
    && is_entra_template_issuer expected_norm
    && is_concrete_entra_tenant_issuer actual_norm

let has_safe_nonempty_path path =
  if path = "" || path = "/" then false
  else
    match String.split_on_char '/' path with
    | "" :: segments ->
      segments <> []
      && List.for_all
           (fun seg ->
             let decoded = Uri.pct_decode seg in
             decoded <> ""
             && decoded <> "."
             && decoded <> ".."
             && (not (String.contains decoded '/'))
             && not (String.contains decoded '\\'))
           segments
    | _ -> false

(* RFC 8414 §3.3: verify that the metadata document's [issuer] names the
   advertised authorization server. Three narrow shapes are admitted:
   1. Exact match after stripping a single trailing slash.
   2. Path-scoped server whose own path well-known document (direct, non-root
      fetch) names its own HTTPS origin (origin controls /.well-known/).
   3. Microsoft Entra multi-tenant endpoints (/common/v2.0, /organizations/v2.0,
      /consumers/v2.0) returning the documented {tenantid} template issuer. *)
let validate_metadata_issuer ~advertised ~primary_url ~fetched_url ~actual =
  let trimmed_actual = String.trim actual in
  let cleaned_advertised = issuer_for_well_known (String.trim advertised) in
  let cleaned_actual = issuer_for_well_known trimmed_actual in
  if String.equal cleaned_actual cleaned_advertised then Ok trimmed_actual
  else if List.mem cleaned_advertised entra_multi_tenant_servers && is_entra_template_issuer trimmed_actual
  then Ok trimmed_actual
  else
    let origin_issued =
      String.equal fetched_url primary_url
      &&
      let uri = Uri.of_string cleaned_advertised in
      has_safe_nonempty_path (Uri.path uri)
      && Option.is_none (Uri.userinfo uri)
      && Uri.query uri = []
      && Option.is_none (Uri.fragment uri)
      &&
      match origin_of_https_uri uri with
      | Some origin -> String.equal cleaned_actual origin
      | None -> false
    in
    if origin_issued then Ok trimmed_actual
    else Error (Issuer_mismatch { url = fetched_url; expected = advertised; actual = trimmed_actual })

let bool_member_true pairs key =
  match List.assoc_opt key pairs with
  | Some (`Bool true) -> true
  | Some _ | None -> false

let deduplicate_urls urls =
  let rec loop seen acc = function
    | [] -> List.rev acc
    | url :: rest ->
      if List.mem url seen then loop seen acc rest
      else loop (url :: seen) (url :: acc) rest
  in
  loop [] [] urls

(* RFC 8414 §3 + OIDC Discovery 1.0 candidate order for an authorization server:
   1. RFC 8414 path insertion: <origin>/.well-known/oauth-authorization-server<path>
   2. RFC 8414 OIDC path insertion: <origin>/.well-known/openid-configuration<path>
   3. OIDC 1.0 path append (non-empty path): <origin><path>/.well-known/openid-configuration
   4. Root RFC 8414 fallback (non-empty path): <origin>/.well-known/oauth-authorization-server
   5. Root OIDC fallback (non-empty path): <origin>/.well-known/openid-configuration *)
let authorization_server_candidate_urls cleaned_issuer =
  let uri = Uri.of_string cleaned_issuer in
  match origin_of_https_uri uri with
  | Some origin when Uri.query uri = [] && Option.is_none (Uri.fragment uri) ->
    let* primary = well_known_url ~segment:"oauth-authorization-server" cleaned_issuer in
    let* oidc_inserted = well_known_url ~segment:"openid-configuration" cleaned_issuer in
    let* root_as = root_well_known_url ~segment:"oauth-authorization-server" cleaned_issuer in
    let* root_oidc = root_well_known_url ~segment:"openid-configuration" cleaned_issuer in
    let path = Uri.path uri in
    let oidc_appended =
      if path <> "" && path <> "/" then
        [ Printf.sprintf "%s%s/.well-known/openid-configuration" origin path ]
      else []
    in
    Ok
      ( primary
      , deduplicate_urls ([ primary; oidc_inserted ] @ oidc_appended @ [ root_as; root_oidc ]) )
  | Some _ | None -> Error (Bad_mcp_url cleaned_issuer)

let fetch_json ~get ~url =
  match get ~url with
  | Error detail -> Error (Transport { url; detail })
  (* 404 is the one status RFC 9728 §3 treats as "not here, try the root". Every
     other non-2xx means the server answered and refused the request, which is
     not the document being absent -- keeping them apart stops a 400/401/5xx from
     being reported as "publishes no such metadata". *)
  | Ok (404, _) -> Error (Not_published { url; status = 404 })
  | Ok (status, _) when status < 200 || status >= 300 ->
    Error (Rejected { url; status })
  | Ok (_, body) ->
    (match Yojson.Safe.from_string body with
     | exception Yojson.Json_error detail -> Error (Malformed { url; detail })
     | `Assoc pairs -> Ok pairs
     | _ -> Error (Malformed { url; detail = "the answer is not an object" }))

let string_member pairs key =
  match List.assoc_opt key pairs with
  | Some (`String value) when String.trim value <> "" -> Some value
  | Some _ | None -> None

let string_list_member pairs key =
  match List.assoc_opt key pairs with
  | Some (`List items) ->
    List.filter_map
      (function
        | `String value ->
          let trimmed = String.trim value in
          if String.equal trimmed "" then None else Some trimmed
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> None)
      items
  | Some _ | None -> []

(* A positive capability belongs to the authorization server. Malformed
   optional metadata cannot opt a client in or block an existing grant. *)
let supports_public_cimd pairs =
  let values key = List.filter_map (fun (name, value) -> if String.equal name key then Some value else None) pairs in
  match values "client_id_metadata_document_supported", values "token_endpoint_auth_methods_supported" with
  | [ `Bool true ], [] -> true
  | [ `Bool true ], [ `List methods ] ->
    List.for_all (function `String _ -> true | _ -> false) methods
    && List.mem (`String "none") methods
  | _ -> false

let require ~url ~key value =
  match value with
  | Some value -> Ok value
  | None ->
    Error (Malformed { url; detail = Printf.sprintf "no %s" key })

(* Try [urls] in order. Only 404 (Not_published) advances from the primary URL
   to fallbacks: a non-404 on the primary endpoint means the endpoint answered
   and refused, so fallbacks should not mask it. After a primary 404, if a
   fallback hits a non-404 error (e.g. 403 WAF or malformed JSON) and no later
   candidate succeeds, return that fallback error rather than hiding it behind
   the initial 404. *)
let is_transport = function
  | Transport _ -> true
  | Bad_mcp_url _ | Not_published _ | Rejected _ | Malformed _
  | Issuer_mismatch _ | No_authorization_server _ -> false

let pick_fallback_error current next =
  match current with
  | None -> Some next
  | Some existing ->
    if is_transport existing then current
    else if is_transport next then Some next
    else current

let fetch_candidates ~get urls =
  let rec walk ~is_primary ~first_not_published ~fallback_error = function
    | [] ->
      (match fallback_error, first_not_published with
       | Some err, _ -> Error err
       | None, Some err -> Error err
       | None, None -> Error (Bad_mcp_url ""))
    | url :: rest ->
      (match fetch_json ~get ~url with
       | Ok pairs -> Ok (url, pairs)
       | Error (Not_published _ as err) ->
         let first_not_published =
           match first_not_published with
           | Some _ -> first_not_published
           | None -> Some err
         in
         walk ~is_primary:false ~first_not_published ~fallback_error rest
       | Error
           (( Rejected _ | Bad_mcp_url _ | Transport _ | Malformed _
            | Issuer_mismatch _ | No_authorization_server _ ) as err) ->
         if is_primary then Error err
         else
           let fallback_error = pick_fallback_error fallback_error err in
           walk ~is_primary:false ~first_not_published ~fallback_error rest)
  in
  walk ~is_primary:true ~first_not_published:None ~fallback_error:None urls

let fetch_with_root_fallback ~get ~url ~segment ~base_url =
  let candidates =
    match root_well_known_url ~segment base_url with
    | Ok root_url -> deduplicate_urls [ url; root_url ]
    | Error _ -> [ url ]
  in
  Result.map snd (fetch_candidates ~get candidates)

let discover ~get ~ask ~mcp_url () =
  (* Asked before computed. Of 41 live MCP servers measured on 2026-08-27,
     eleven name a location the computed URL does not reach -- they publish
     at the origin while serving MCP below it -- and nine send no such
     header, so neither route alone reaches every server. Where a server
     answers, its answer is taken as it stands: every one measured returned
     a usable document, and trying a second location after the server has
     said which one is its own would be this code overruling it. *)
  let* computed =
    well_known_url ~segment:"oauth-protected-resource" mcp_url
  in
  let* resource_url =
    match ask ~url:mcp_url with
    | Origin_unreachable detail ->
      Error (Transport { url = mcp_url; detail })
    | Unanswered -> Ok computed
    | Answered headers ->
      Ok (Option.value (resource_metadata_of_headers headers) ~default:computed)
  in
  let* resource_pairs =
    fetch_with_root_fallback ~get ~url:resource_url
      ~segment:"oauth-protected-resource" ~base_url:mcp_url
  in
  let resource =
    Option.value (string_member resource_pairs "resource") ~default:mcp_url
  in
  let* advertised_issuer =
    match string_list_member resource_pairs "authorization_servers" with
    | issuer :: _ -> Ok issuer
    | [] -> Error (No_authorization_server resource)
  in
  let cleaned_issuer = issuer_for_well_known (String.trim advertised_issuer) in
  let* primary_as_url, as_candidates =
    authorization_server_candidate_urls cleaned_issuer
  in
  let* server_url, server_pairs = fetch_candidates ~get as_candidates in
  let* issuer =
    match List.assoc_opt "issuer" server_pairs with
    | Some (`String actual) when String.trim actual <> "" ->
      validate_metadata_issuer ~advertised:advertised_issuer
        ~primary_url:primary_as_url ~fetched_url:server_url ~actual
    | Some _ ->
      Error (Malformed { url = server_url; detail = "issuer must be a non-empty string" })
    | None ->
      if String.equal server_url primary_as_url
      then Ok cleaned_issuer
      else Error (Malformed { url = server_url; detail = "no issuer" })
  in
  let* authorize_url =
    require ~url:server_url ~key:"authorization_endpoint"
      (string_member server_pairs "authorization_endpoint")
  in
  let* token_url =
    require ~url:server_url ~key:"token_endpoint"
      (string_member server_pairs "token_endpoint")
  in
  let scopes_supported =
    if List.mem_assoc "scopes_supported" resource_pairs
    then string_list_member resource_pairs "scopes_supported"
    else string_list_member server_pairs "scopes_supported"
  in
  Ok
    { resource
    ; issuer
    ; authorize_url
    ; token_url
    ; supports_public_cimd = supports_public_cimd server_pairs
    ; registration_url = string_member server_pairs "registration_endpoint"
    ; revocation_endpoint = string_member server_pairs "revocation_endpoint"
    ; scopes_supported
    ; token_endpoint_auth_methods_supported =
        string_list_member server_pairs "token_endpoint_auth_methods_supported"
    ; iss_parameter_supported =
        bool_member_true server_pairs "authorization_response_iss_parameter_supported"
    ; supports_pkce_s256 =
        List.mem "S256"
          (string_list_member server_pairs "code_challenge_methods_supported")
    }
