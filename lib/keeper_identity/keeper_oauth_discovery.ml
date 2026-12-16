(** See keeper_oauth_discovery.mli. Two public hops, no credential involved:
    this runs before anyone has one. *)

type error =
  | Bad_mcp_url of string
  | Transport of { url : string; detail : string }
  | Not_published of { url : string; status : int }
  | Rejected of { url : string; status : int }
  | Malformed of { url : string; detail : string }
  | No_authorization_server of string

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
let well_known_url ~segment url =
  let uri = Uri.of_string url in
  match Uri.scheme uri, Uri.host uri with
  | Some "https", Some _ ->
    let path = Uri.path uri in
    let origin = Uri.with_path (Uri.with_query uri []) "" in
    Ok (Printf.sprintf "%s/.well-known/%s%s" (Uri.to_string origin) segment path)
  | _ -> Error (Bad_mcp_url url)

(* RFC 9728 §3 root fallback: if path-scoped metadata endpoint returns 404,
   clients should retry at server origin root:
   https://host/.well-known/<segment> *)
let root_well_known_url ~segment url =
  let uri = Uri.of_string url in
  match Uri.scheme uri, Uri.host uri with
  | Some "https", Some _ ->
    let origin = Uri.with_path (Uri.with_query uri []) "" in
    Ok (Printf.sprintf "%s/.well-known/%s" (Uri.to_string origin) segment)
  | _ -> Error (Bad_mcp_url url)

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
    List.filter_map (function `String value -> Some value | _ -> None) items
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

let fetch_with_root_fallback ~get ~url ~segment ~base_url =
  match fetch_json ~get ~url with
  | Ok pairs -> Ok pairs
  | Error (Not_published _ as not_pub) ->
    let orig_error = Error not_pub in
    (match root_well_known_url ~segment base_url with
     | Error _ -> orig_error
     | Ok root_url ->
       if String.equal root_url url then orig_error
       else
         (match fetch_json ~get ~url:root_url with
          | Ok pairs -> Ok pairs
          | Error (Not_published _ | Rejected _ | Transport _ | Malformed _
                 | Bad_mcp_url _ | No_authorization_server _) ->
            orig_error))
  (* A non-404 answer is not the "try the root" case: the endpoint is there and
     refused this request, so retrying the root would only repeat it. *)
  | Error (Rejected _ as err) -> Error err
  | Error (Bad_mcp_url _ as err) -> Error err
  | Error (Transport _ as err) -> Error err
  | Error (Malformed _ as err) -> Error err
  | Error (No_authorization_server _ as err) -> Error err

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
  let* issuer =
    match string_list_member resource_pairs "authorization_servers" with
    | issuer :: _ -> Ok issuer
    | [] -> Error (No_authorization_server resource)
  in
  let cleaned_issuer = issuer_for_well_known issuer in
  let* server_url =
    well_known_url ~segment:"oauth-authorization-server" cleaned_issuer
  in
  let* server_pairs =
    fetch_with_root_fallback ~get ~url:server_url
      ~segment:"oauth-authorization-server" ~base_url:cleaned_issuer
  in
  let* authorize_url =
    require ~url:server_url ~key:"authorization_endpoint"
      (string_member server_pairs "authorization_endpoint")
  in
  let* token_url =
    require ~url:server_url ~key:"token_endpoint"
      (string_member server_pairs "token_endpoint")
  in
  Ok
    { resource
    ; issuer
    ; authorize_url
    ; token_url
    ; supports_public_cimd = supports_public_cimd server_pairs
    ; registration_url = string_member server_pairs "registration_endpoint"
    ; revocation_endpoint = string_member server_pairs "revocation_endpoint"
    ; scopes_supported = string_list_member resource_pairs "scopes_supported"
    ; supports_pkce_s256 =
        List.mem "S256"
          (string_list_member server_pairs "code_challenge_methods_supported")
    }
