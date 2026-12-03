
open Masc_domain
open Server_utils
open Result.Syntax

let trim_opt = Env_config_core.trim_opt

let is_loopback_host = Host_address.is_loopback_host

let is_unspecified_host = Host_address.is_unspecified_host

let bearer_token_from_header value =
  let prefix_len = 7 in (* String.length "Bearer " *)
  if String.length value > prefix_len
     && String_util.starts_with_ci ~prefix:"Bearer " value
  then Some (String.sub value prefix_len (String.length value - prefix_len))
  else None

let authorization_header_name = "authorization"
let internal_token_header_name = "x-masc-internal-token"

type request_auth_credential =
  | Absent_credential
  | Parsed_credential of string
  | Malformed_credential of string

let request_auth_credential_from_request request =
  let authorization =
    Httpun.Headers.get request.Httpun.Request.headers authorization_header_name
  in
  let internal =
    Httpun.Headers.get request.Httpun.Request.headers internal_token_header_name
  in
  let bearer =
    Option.bind
      (Option.bind authorization bearer_token_from_header)
      (fun token -> trim_opt (Some token))
  in
  match bearer with
  | Some token -> Parsed_credential token
  | None ->
      (match internal, authorization with
       | Some token, _ ->
           (match trim_opt (Some token) with
            | Some token -> Parsed_credential token
            | None -> Malformed_credential token)
       | None, Some raw -> Malformed_credential raw
       | None, None -> Absent_credential)

let token_of_request_auth_credential = function
  | Parsed_credential token -> Some token
  | Absent_credential | Malformed_credential _ -> None

let auth_token_from_request request =
  request_auth_credential_from_request request
  |> token_of_request_auth_credential

let request_carries_auth_credential request =
  match request_auth_credential_from_request request with
  | Absent_credential -> false
  | Parsed_credential _ | Malformed_credential _ -> true

let malformed_request_credential_error () =
  Masc_domain.Auth
    (Masc_domain.Auth_error.Unauthorized
       { reason = Missing_token
       ; message =
           "Request credential header did not contain a bearer or internal token."
       })

let reject_malformed_request_credential = function
  | Malformed_credential _ -> Error (malformed_request_credential_error ())
  | Absent_credential | Parsed_credential _ -> Ok ()

let mcp_stream_kind request =
  match Option.map (fun raw -> String.lowercase_ascii (String.trim raw))
          (query_param request "sse_kind") with
  | None | Some "agent_stream" -> Ok `Agent_stream
  | Some "observer" -> Ok `Observer
  | Some _ -> Error ()

let observer_sse_query_credential_from_request request =
  let path = Http_server_eio.Request.path request in
  match request.Httpun.Request.meth with
  | `GET
    when (String.equal path "/mcp" && mcp_stream_kind request = Ok `Observer)
         || String.equal path "/events/presence" ->
      (match query_param request "token" with
       | None -> Absent_credential
       | Some raw ->
           (match trim_opt (Some raw) with
            | Some token -> Parsed_credential token
            | None -> Malformed_credential raw))
  | _ -> Absent_credential

let observer_sse_auth_credential_from_request request =
  match request_auth_credential_from_request request with
  | (Parsed_credential _ | Malformed_credential _) as credential -> credential
  | Absent_credential -> observer_sse_query_credential_from_request request

let observer_sse_auth_token_from_request request =
  observer_sse_auth_credential_from_request request
  |> token_of_request_auth_credential

let ide_lsp_upgrade_path = "/api/v1/ide/lsp"

(* The page an invite link opens.
   Public, because the page itself carries nothing: it reads the bearer from
   the link's fragment and sends it on every data request. *)
let play_page_path = Play_invite.play_path

(* The IDE language-server socket is opened by a browser WebSocket, which
   cannot set request headers, so its upgrade GET carries the bearer in the
   token query parameter, the same admission the observer streams above
   use. A credential header still wins, and only that exact path reads the
   query. *)
let ide_lsp_query_token request =
  match request.Httpun.Request.meth with
  | `GET
    when String.equal (Http_server_eio.Request.path request) ide_lsp_upgrade_path ->
      query_param request "token"
  | _ -> None

let token_bound_auth_token_from_request request =
  match request_auth_credential_from_request request with
  | Parsed_credential token -> Some token
  | Malformed_credential _ -> None
  | Absent_credential -> trim_opt (ide_lsp_query_token request)

(* The two places the server reads a credential from a query string. A token
   that is there counts even when it is empty, as an empty header does. *)
let request_carries_query_credential request =
  (match observer_sse_query_credential_from_request request with
   | Parsed_credential _ | Malformed_credential _ -> true
   | Absent_credential -> false)
  || Option.is_some (ide_lsp_query_token request)

let agent_from_request request =
  let hdr key = Httpun.Headers.get request.Httpun.Request.headers key in
  let qp key = query_param request key in
  let first_some xs = List.find_map Fun.id xs in
  first_some [ hdr "x-gate-agent"; hdr "x-masc-agent"; hdr "x-masc-agent-name"; qp "agent"; qp "agent_name" ]
  |> Option.map Uri.pct_decode

let internal_keeper_agent_from_request request =
  match Httpun.Headers.get request.Httpun.Request.headers "x-masc-keeper-name" with
  | None -> None
  | Some raw ->
      (* The header carries the keeper_name itself — no wrapper
         spelling to strip or re-mint. *)
      let normalized =
        raw |> Uri.pct_decode |> String.trim |> String.lowercase_ascii
      in
      if normalized = "" then None else Some normalized

(* The agent a bearer names, and what answered for it: the internal Keeper
   token with its header, or the credential that holds the token. *)
let identify_bearer ~base_path request ~token :
    (string * Auth.resolved_bearer, Masc_domain.masc_error) result =
  Auth.identify_bearer base_path ~token
    ~internal_keeper_agent:(internal_keeper_agent_from_request request)

let request_actor_hint request =
  match agent_from_request request with
  | Some raw ->
      let agent_name = String.trim raw in
      if String.equal agent_name "" then None else Some agent_name
  | None -> None

let sanitize_dashboard_actor_name raw =
  let value = String.trim raw in
  let buf = Buffer.create (String.length value) in
  String.iter
    (fun c ->
      match c with
      | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' ->
          Buffer.add_char buf c
      | _ -> ())
    value;
  Buffer.contents buf

(* Consolidates the two prior [silent:dashboard_actor_fallback] warn sites
   (Ok None / Error err arms in [dashboard_actor_for_request]) onto a single
   helper. The message rendering and otel_metric_store labels are owned by
   [Auth_error_kind] so the contract is round-tripped through a typed
   record rather than two parallel inline format strings.

   Log dedup: a stale dashboard token triggers this path on *every* HTTP
   request the browser makes.  Without a cooldown, 140+ identical WARN
   lines/day accumulate for the same token hash prefix.  The Otel_metric_store
   counter is always incremented (metrics remain accurate); the log line
   is emitted at most once per [warn_cooldown_sec] per token prefix. *)
let warn_cooldown_sec = 300.0

(* Ceiling on distinct token-hash prefixes retained for log dedup. The prefix
   is derived from client bearer tokens (16^8 keyspace), so without a cap the
   table grows with every rotated/invalid token over process lifetime. The
   cooldown gates log frequency per prefix, not table size. *)
let stale_token_warn_log_max_entries = 1024

let stale_token_warn_log : (string, float) Hashtbl.t = Hashtbl.create 16
let stale_token_warn_mu = Stdlib.Mutex.create ()

let record_dashboard_actor_fallback
    (fb : Auth_error_kind.dashboard_actor_fallback) =
  let now = Time_compat.now () in
  let should_log =
    Stdlib.Mutex.protect stale_token_warn_mu (fun () ->
      match Hashtbl.find_opt stale_token_warn_log fb.token_hash_prefix with
      | Some last_ts ->
        if now -. last_ts >= warn_cooldown_sec then begin
          Hashtbl.replace stale_token_warn_log fb.token_hash_prefix now;
          true
        end else false
      | None ->
        if not (Hashtbl.mem stale_token_warn_log fb.token_hash_prefix) then
          Server_utils.evict_oldest_if_full
            ~max_entries:stale_token_warn_log_max_entries ~age_of:Fun.id
            stale_token_warn_log;
        Hashtbl.replace stale_token_warn_log fb.token_hash_prefix now;
        true)
  in
  if should_log then
    Log.Auth.warn "%s"
      (Auth_error_kind.dashboard_actor_fallback_log_message fb);
  Otel_metric_store.inc_counter
    Otel_metric_store.metric_silent_dashboard_actor_fallback
    ~labels:(Auth_error_kind.dashboard_actor_fallback_metric_labels fb)
    ()

(* Exposed for testing: current size of the dedup table, used to assert the
   bound holds under churn. *)
let stale_token_warn_log_entry_count () =
  Stdlib.Mutex.protect stale_token_warn_mu (fun () ->
    Hashtbl.length stale_token_warn_log)

type dashboard_actor_resolution =
  | Authenticated_actor of string
  | Anonymous_actor_hint of string option
  | Rejected_credential of Auth_error_kind.dashboard_actor_fallback_outcome

let dashboard_token_hash_prefix_length = 8

let dashboard_token_hash_prefix raw_credential =
  String.sub
    (Auth.sha256_hash raw_credential)
    0
    dashboard_token_hash_prefix_length

type dashboard_actor_bearer_resolution =
  | Authenticated_actor_bearer of string * Auth.resolved_bearer
  | Anonymous_actor_hint_bearer of string option
  | Rejected_credential_bearer of Auth_error_kind.dashboard_actor_fallback_outcome

let dashboard_actor_bearer_resolution_for_request ~base_path request =
  match request_auth_credential_from_request request with
  | Parsed_credential token -> (
      match identify_bearer ~base_path request ~token with
      | Ok (agent_name, resolved) -> Authenticated_actor_bearer (agent_name, resolved)
      | Error err ->
          let token_hash_prefix = dashboard_token_hash_prefix token in
          let fb : Auth_error_kind.dashboard_actor_fallback =
            { outcome =
                Auth_error_kind.Outcome_error
                  { err
                  ; err_kind = Auth_error_kind.classify err
                  ; actor_hint = request_actor_hint request
                  }
            ; token_hash_prefix
            }
          in
          record_dashboard_actor_fallback fb;
          Rejected_credential_bearer fb.outcome)
  | Malformed_credential raw_credential ->
      let err = malformed_request_credential_error () in
      let outcome =
        Auth_error_kind.Outcome_error
          { err
          ; err_kind = Auth_error_kind.classify err
          ; actor_hint = request_actor_hint request
          }
      in
      record_dashboard_actor_fallback
        { outcome
        ; token_hash_prefix = dashboard_token_hash_prefix raw_credential
        };
      Rejected_credential_bearer outcome
  | Absent_credential -> Anonymous_actor_hint_bearer (request_actor_hint request)

let dashboard_actor_resolution_for_request ~base_path request =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; _ } ->
    Authenticated_actor (Server_auth_context.actor_of_principal caller.Auth_gate.principal)
  | None ->
    (match dashboard_actor_bearer_resolution_for_request ~base_path request with
     | Authenticated_actor_bearer (agent_name, _) -> Authenticated_actor agent_name
     | Anonymous_actor_hint_bearer hint -> Anonymous_actor_hint hint
     | Rejected_credential_bearer outcome -> Rejected_credential outcome)

let dashboard_actor_for_request ~base_path request =
  match dashboard_actor_resolution_for_request ~base_path request with
  | Authenticated_actor actor -> Some actor
  | Anonymous_actor_hint actor_hint -> actor_hint
  | Rejected_credential _ -> None

let is_verified_internal_keeper_request ~base_path request =
  match auth_token_from_request request with
  | Some token when Auth.verify_internal_keeper_token base_path ~token ->
      Option.is_some (internal_keeper_agent_from_request request)
  | _ -> false

(* The actor and the internal Keeper answer of a
   request a /mcp door admitted, read from its principal (RFC
   a-request-reads-its-bearer-once-at-the-door, D4). The door resolved the
   bearer and checked the [x-masc-keeper-name] header, so neither answer
   reads the auth store again. With auth off the door read nothing, and the
   request's credential answers as it did before the principal existed. *)
let dashboard_actor_of_principal ~base_path request :
    Auth.request_principal -> string option = function
  | Auth.Bearer { agent_name; _ } -> Some agent_name
  | Auth.Anonymous -> request_actor_hint request
  | Auth.Auth_off -> dashboard_actor_for_request ~base_path request

let is_internal_keeper_principal ~base_path request :
    Auth.request_principal -> bool = function
  | Auth.Bearer { resolved = Auth.Internal_keeper_bearer; _ } -> true
  | Auth.Bearer { resolved = Auth.Token_credential _; _ } | Auth.Anonymous -> false
  | Auth.Auth_off -> is_verified_internal_keeper_request ~base_path request

let sanitized_dashboard_actor_for_request ~base_path request =
  match dashboard_actor_for_request ~base_path request with
  | Some raw ->
      let sanitized = sanitize_dashboard_actor_name raw in
      if String.equal sanitized "" then None else Some sanitized
  | None -> None

type browser_origin_admission =
  | Same_origin
  | Allowed_dev_origin
  | Rejected

type request_origin_admission =
  | Missing_origin
  | Single_origin of
      { origin : string
      ; admission : browser_origin_admission
      }
  | Multiple_origins
  | Malformed_origin

type configure_error = Already_configured

type resolved_config_state =
  | Unconfigured
  | Configured of Server_auth_config.t

let resolved_config = Atomic.make Unconfigured

let rec configure config =
  let current = Atomic.get resolved_config in
  match current with
  | Configured installed ->
    if Server_auth_config.equal installed config
    then Ok ()
    else Error Already_configured
  | Unconfigured ->
    if Atomic.compare_and_set resolved_config current (Configured config)
    then Ok ()
    else configure config
;;

let configure_error_to_string = function
  | Already_configured -> "HTTP authorization policy is already configured"
;;

let current_resolved_config () =
  match Atomic.get resolved_config with
  | Configured config -> config
  | Unconfigured -> Server_auth_config.fail_closed
;;

let allowlisted_dev_origin_matches_request ~request_authority origin =
  let request_host = Server_request_authority.host request_authority in
  let origin_host = Server_request_authority.serialized_origin_host origin in
  if not (is_loopback_host request_host && is_loopback_host origin_host)
  then false
  else
    Server_auth_config.loopback_dev_mutation_origins (current_resolved_config ())
    |> List.exists (Server_request_authority.serialized_origin_equal origin)
;;

let admission_of_serialized_origin ~request_authority origin =
  if
    Server_request_authority.serialized_origin_matches_authority
      origin
      request_authority
  then Same_origin
  else if allowlisted_dev_origin_matches_request ~request_authority origin
  then Allowed_dev_origin
  else Rejected
;;

let classify_request_origin ~request_authority request =
  match Httpun.Headers.get_multi request.Httpun.Request.headers "origin" with
  | [] -> Missing_origin
  | [ raw ] ->
    (match Server_request_authority.parse_serialized_origin raw with
     | Error `Malformed -> Malformed_origin
     | Ok parsed ->
       Single_origin
         { origin = raw
         ; admission =
             admission_of_serialized_origin ~request_authority parsed
         })
  | _ -> Multiple_origins
;;

(* Mirrors [Masc_error.code] (the typed SSOT in lib/types/masc_error.ml).
   The match is exhaustive, so [Task/Agent (NotFound _)] answer 404 and the
   400-class validation errors answer 400 instead of falling into a
   catch-all 500; adding a new [Masc_error.t] outer variant will trip
   Warning 8 here and force an explicit HTTP-status decision. *)
(* Type annotation kept row-polymorphic (no [Httpun.Status.t] ascription)
   so callers in both [server_h2_gateway] (H2.Status.t) and the Httpun
   handlers can narrow to their respective protocol enums.  The .mli
   pins the six tags this function actually returns. *)
let http_status_of_auth_error = function
  | Masc_domain.Auth
      (Masc_domain.Auth_error.Unauthorized _
      | Masc_domain.Auth_error.InvalidToken _
      | Masc_domain.Auth_error.TokenExpired _) -> `Unauthorized
  | Masc_domain.Auth
      (Masc_domain.Auth_error.Forbidden _
      | Masc_domain.Auth_error.SameOriginBlocked) -> `Forbidden
  | Masc_domain.Task (Masc_domain.Task_error.NotFound _) -> `Not_found
  | Masc_domain.Agent (Masc_domain.Agent_error.NotFound _) -> `Not_found
  | Masc_domain.Task
      (Masc_domain.Task_error.AlreadyClaimed _
      | Masc_domain.Task_error.TransitionRejected _
      | Masc_domain.Task_error.InvalidState _
      | Masc_domain.Task_error.BacklogVersionConflict _
      | Masc_domain.Task_error.InvalidId _) -> `Bad_request
  | Masc_domain.Task (Masc_domain.Task_error.VerificationSuperseded _) -> `Conflict
  | Masc_domain.Agent (Masc_domain.Agent_error.InvalidName _) -> `Bad_request
  (* A system failure is the server's, not the request's: 503 tells the
     client to retry. A credential the server could not read, or a store
     too contended to answer ([LockContention] is retryable congestion),
     answers this way, not 401 (the token is fine) and not 400 (the
     request is fine). Mirrors [Masc_error.code]. *)
  | Masc_domain.System
      (Masc_domain.System_error.IoError _
      | Masc_domain.System_error.LockContention _
      | Masc_domain.System_error.StorageUnavailable _) -> `Service_unavailable
  | Masc_domain.System
      (Masc_domain.System_error.ValidationError _
      | Masc_domain.System_error.StructuredValidation _
      | Masc_domain.System_error.NotInitialized) -> `Bad_request

(** Server state - initialized at startup.  The published handle is replaced
    atomically so request domains never race a plain ref read with startup or
    shutdown publication. *)
let server_state : Mcp_server.server_state option Atomic.t = Atomic.make None

let current_server_state () = Atomic.get server_state
let publish_server_state state = Atomic.set server_state (Some state)
let clear_server_state () = Atomic.set server_state None

let ready_server_state () =
  if (Server_startup_state.snapshot ()).state_ready then current_server_state ()
  else None

(** CORS origin *)
exception Invalid_origin_header

let get_origin (request : Httpun.Request.t) =
  match Httpun.Headers.get_multi request.headers "origin" with
  | [] -> "*"
  | [ origin ] ->
    (match Server_request_authority.parse_serialized_origin origin with
     | Ok _ -> origin
     | Error `Malformed -> raise Invalid_origin_header)
  | _ -> raise Invalid_origin_header

let public_read_cors_origin_opt ~request_authority (request : Httpun.Request.t) =
  match classify_request_origin ~request_authority request with
  | Single_origin
      { origin; admission = (Same_origin | Allowed_dev_origin) } ->
    Some origin
  | Missing_origin
  | Single_origin { admission = Rejected; _ }
  | Multiple_origins
  | Malformed_origin ->
    None

(** CORS headers *)
let cors_allow_headers_value =
  String.concat ", "
    [ "Content-Type, Accept, Origin, Authorization, Idempotency-Key, Mcp-Session-Id, \
       Mcp-Protocol-Version, Mcp-Method, Mcp-Name, Last-Event-Id, X-Gate-Agent, X-MASC-Agent, X-MASC-Agent-Name"
    ; Request_workspace_precondition.expected_base_path_header
    ; Request_workspace_precondition.expected_masc_root_header
    ; "x-masc-expected-instance"
    ; "x-masc-expected-workspace"
    ; Sse_wire.instance_header ]

let cors_expose_headers_value =
  String.concat ", "
    [ "Mcp-Session-Id, Mcp-Protocol-Version, X-RateLimit-Limit, X-RateLimit-Remaining"
    ; fst Workspace.read_precondition_admission_header
    ; fst Server_utils.goal_tree_direct_read_header
    ; "x-masc-runtime-instance-id, x-masc-execution-publication-epoch"
    ; Server_mcp_transport_http_headers.observer_idle_timeout_header
    ; String.concat ", " Sse_wire.observer_replay_header_names ]

let cors_headers origin =
  let base = [
    ("access-control-allow-origin", origin);
    ("access-control-allow-methods", "GET, POST, DELETE, OPTIONS");
    ("access-control-allow-headers", cors_allow_headers_value);
    ("access-control-expose-headers", cors_expose_headers_value);
    ("vary", "Origin");
  ] in
  (* CORS spec: Access-Control-Allow-Credentials must not be paired with
     wildcard "*" origin.  Only include it when reflecting a real origin. *)
  if origin <> "*" then
    ("access-control-allow-credentials", "true") :: base
  else
    base

let admitted_cors_headers request =
  match Server_request_authority.current () with
  | None -> [ "vary", "Origin" ]
  | Some request_authority ->
    (match public_read_cors_origin_opt ~request_authority request with
     | Some origin -> cors_headers origin
     | None -> [ "vary", "Origin" ])

let respond_json_with_cors ?(status = `OK) request reqd body =
  Http_server_eio.Response.json ~status ~request
    ~extra_headers:(admitted_cors_headers request) body reqd

let respond_json_value_with_cors ?(status = `OK) request reqd value =
  Http_server_eio.Response.json_value ~status ~request
    ~extra_headers:(admitted_cors_headers request) value reqd

let public_read_cors_headers request =
  match Httpun.Headers.get_multi request.Httpun.Request.headers "origin" with
  | [] -> [ ("vary", "Origin") ]
  | [ _ ] ->
    let request_authority = Server_request_authority.current_exn () in
    (match public_read_cors_origin_opt ~request_authority request with
     | Some origin -> cors_headers origin
     | None -> [ ("vary", "Origin") ])
  | _ -> raise Invalid_origin_header

let respond_public_read_json_value ?(status = `OK) request reqd value =
  Http_server_eio.Response.json_value ~status
    ~request ~extra_headers:(public_read_cors_headers request) value reqd

let respond_no_store_json_value ?cors ?(status = `OK) request reqd value =
  let cors =
    match cors with
    | Some headers -> headers
    | None -> public_read_cors_headers request
  in
  Http_server_eio.Response.json_value ~status
    ~extra_headers:(("cache-control", "private, no-store") :: cors) value reqd

(* Storage diagnostics may include local file names and operating system
   errors. Only the refusal log receives those details. Credential refusals
   use the same typed code as the dashboard shell summary. *)
let project_auth_error err =
  let message, code, diagnostic =
    match err with
    | Masc_domain.System
        (Masc_domain.System_error.IoError _
        | Masc_domain.System_error.LockContention _
        | Masc_domain.System_error.StorageUnavailable _) ->
        ( "Credential store is temporarily unavailable."
        , Some "credential_store_unavailable"
        , Some (Masc_domain.masc_error_to_string err) )
    | Masc_domain.Auth _ | Masc_domain.Task _ | Masc_domain.Agent _
    | Masc_domain.System
        (Masc_domain.System_error.NotInitialized
        | Masc_domain.System_error.ValidationError _
        | Masc_domain.System_error.StructuredValidation _) ->
        (Masc_domain.masc_error_to_string err, Masc_domain.dashboard_auth_error_code err, None)
  in
  let base = [ "error", `String message ] in
  let fields =
    match code with
    | Some code -> base @ [ ("auth_error_code", `String code) ]
    | None -> base
  in
  Yojson.Safe.to_string (`Assoc fields), diagnostic

let auth_error_json err = fst (project_auth_error err)

let auth_error_headers ~(status : Httpun.Status.t) ~cors =
  match status with
  | `Unauthorized -> ("www-authenticate", "Bearer") :: cors
  | _ -> cors

(* One CORS answer for an auth error, whichever protocol asked.

   H1 used to reflect [get_origin], which answers "*" when the request carries
   no Origin and raises on a malformed one; H2 has always run the origin
   through admission and emitted only [vary: Origin] when nothing was admitted.
   Same 401, same typed code, same bearer challenge, different CORS headers
   (#28166). Admission is the answer that holds: a 401 is not the place to hand
   an unadmitted origin permission to read the response, and a malformed Origin
   header should not raise out of the error responder. *)
let auth_error_cors_headers request = admitted_cors_headers request
;;

(* A 401/403 is about the credential the client presented, and the client is
   not where it is decided: the TUI's refresh path reaches this responder on
   either transport, so a refusal must name the endpoint and the transport
   that produced it. /mcp already names its endpoint through
   [record_mcp_auth_reject]. [auth_refusal_response] logs the path and status
   and hands back the response parts, so every responder that answers a
   refusal goes through one logging call and none can answer without a line.
   The raw bearer is never logged — only the endpoint and the status. *)
let auth_refusal_fields ~protocol ~path ~status =
  [ "protocol", `String protocol; "path", `String path; "status", `Int status ]
;;

let auth_refusal_details ~protocol ~path ~status =
  `Assoc (auth_refusal_fields ~protocol ~path ~status)
;;

let auth_refusal_message ~protocol ~path ~status =
  Printf.sprintf "HTTP auth rejected: %s %s -> %d" protocol path status
;;

let emit_auth_refusal ~protocol ~path ~status diagnostic =
  let fields = auth_refusal_fields ~protocol ~path ~status in
  let fields =
    match diagnostic with
    | Some detail -> ("diagnostic", `String detail) :: fields
    | None -> fields
  in
  Log.Auth.emit
    Log.Warn
    ~details:(`Assoc fields)
    ~category:Log.Routine
    (auth_refusal_message ~protocol ~path ~status)
;;

let log_auth_refusal ~protocol ~path ~status = emit_auth_refusal ~protocol ~path ~status None

(* Log the refusal and hand back the status and body. Every responder that
   answers a refusal builds its response from here, so a refusal cannot be
   answered without a line. [protocol] is the transport's label, read from the
   response handle. *)
let auth_refusal_response ~protocol ~path err =
  let status = http_status_of_auth_error err in
  let body, diagnostic = project_auth_error err in
  emit_auth_refusal ~protocol ~path
    ~status:(Httpun.Status.to_code (status :> Httpun.Status.t)) diagnostic;
  status, body
;;

let respond_auth_error request reqd err =
  let status, body =
    auth_refusal_response
      ~protocol:(Transport_metrics.http_protocol_to_string (Http_reqd.protocol reqd))
      ~path:(Http_server_eio.Request.path request) err
  in
  let headers =
    Httpun.Headers.of_list
      (("content-length", string_of_int (String.length body))
       :: auth_error_headers ~status ~cors:(auth_error_cors_headers request))
  in
  let response = Httpun.Response.create ~headers (status :> Httpun.Status.t) in
  Http_reqd.respond_with_string reqd response body

(** Respond with 429 Too Many Requests when the per-agent rate limit is
    exceeded.  Includes standard rate-limit headers and CORS so browser
    clients can inspect the response. *)
let respond_agent_rate_limited ~rl_key request reqd =
  let body = Rate_limit.too_many_agent_requests_body () in
  let rl_headers = Rate_limit.headers_agent_global ~key:rl_key in
  let headers = Httpun.Headers.of_list (
    ("content-type", "application/json") ::
    ("content-length", string_of_int (String.length body)) ::
    rl_headers @
    admitted_cors_headers request
  ) in
  let acceptance =
    Http_reqd.try_respond_with_string reqd
      (Httpun.Response.create ~headers `Too_many_requests) body
  in
  Transport_metrics.record_http_rate_limit_response
    ~acceptance
    ~protocol:(Http_reqd.protocol reqd)
    ~scope:Transport_metrics.Agent

(** Extract a per-agent rate-limit key from the request.  Prefers the bearer
    token (keyed by a short SHA-256 prefix) over the declared agent-name
    header so that token-bearing clients cannot evade per-agent limits by
    rotating their agent-name header. *)
let agent_rl_key_of_request request =
  match auth_token_from_request request with
  | Some token ->
    let agent_name = agent_from_request request in
    Rate_limit.agent_key_of_token_or_name ~token ?agent_name ()
  | None ->
    (match Server_auth_context.current () with
     | Some { Server_auth_context.caller; _ } ->
       Rate_limit.agent_key_of_token_or_name
         ~agent_name:(Server_auth_context.actor_of_principal caller.Auth_gate.principal)
         ()
     | None ->
       let agent_name = agent_from_request request in
       Rate_limit.agent_key_of_token_or_name ?agent_name ())

type agent_quota = Exempt_observation | Metered_operation

let read_request_quota = function
  | `GET | `HEAD -> Exempt_observation
  | _ -> Metered_operation

(** Check the per-agent rate limit for a request.  Returns [Ok ()] when the
    request is allowed.  Returns [Error ()] and sends a 429 response when the
    per-agent limit is exceeded.  Anonymous requests (no token, no agent
    header) are always allowed through — the per-IP limit in
    [bin/main_eio.ml:try_rate_limit_block] covers that case. *)
(* [~quota] has no default. With one, every wrapper that did not name a
   classification took [Metered_operation] silently: after the read exemption
   landed, three of the eight call sites passed the classifier and five used
   the default, so the same observation GET was metered or not depending on
   which wrapper its route happened to use. Each caller now says which it is. *)
let check_agent_rate_limit ~quota request reqd =
  match quota, agent_rl_key_of_request request with
  | Exempt_observation, _ -> Ok ()
  | Metered_operation, None -> Ok ()  (* anonymous — covered by per-IP limit *)
  | Metered_operation, Some rl_key ->
      if Rate_limit.check_agent_global ~key:rl_key then
        Ok ()
      else begin
        respond_agent_rate_limited ~rl_key request reqd;
        Error ()
      end

type request_error =
  | Bad_request_detail of string
  | Credential_store_unreadable

type request_credential_standing =
  | Operator_credential
  | Agent_credential
  | Player_credential
  | No_credential
  | Unreadable_credential

let request_credential_standing ~base_path request =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; _ } ->
    (match Server_auth_context.effective_tool_role caller with
     | Masc_domain.Admin -> Operator_credential
     | Masc_domain.Worker -> Agent_credential
     | Masc_domain.Player -> Player_credential)
  | None ->
    (match token_of_request_auth_credential (request_auth_credential_from_request request) with
     | None -> No_credential
     | Some token when Auth.verify_internal_keeper_token base_path ~token -> (
         match internal_keeper_agent_from_request request with
         | Some _ -> Agent_credential
         | None -> No_credential)
     | Some token -> (
         match Auth.find_credential_by_token base_path ~token with
         | Ok { Masc_domain.role = Masc_domain.Admin; _ } -> Operator_credential
         | Ok { Masc_domain.role = Masc_domain.Worker; _ } -> Agent_credential
         | Ok { Masc_domain.role = Masc_domain.Player; _ } -> Player_credential
         (* A read failure is not an absent credential: the bearer may be
            the operator's, and answering [No_credential] demoted it to an
            unnamed caller. Only a store that failed to answer (I/O failure
            or lock contention) is [Unreadable_credential]; a token the
            store positively refused, and any other error, is
            [No_credential]. Every constructor is named: no catch-all may
            silently adopt a future error. *)
         | Error
             (Masc_domain.System
                (Masc_domain.System_error.IoError _
                | Masc_domain.System_error.LockContention _
                | Masc_domain.System_error.StorageUnavailable _)) ->
             Unreadable_credential
         | Error
             (Masc_domain.System
                (Masc_domain.System_error.NotInitialized
                | Masc_domain.System_error.ValidationError _
                | Masc_domain.System_error.StructuredValidation _)
             | Masc_domain.Task _
             | Masc_domain.Agent _
             | Masc_domain.Auth _) -> No_credential))

let authorize_token_bound_permission_request ~base_path ~permission request :
    (string, Masc_domain.masc_error) result =
  let auth_cfg = Auth.load_auth_config base_path in
  if not auth_cfg.enabled then
    Error
      (Masc_domain.Auth
         (Masc_domain.Auth_error.Unauthorized
            { reason = Missing_token
            ; message = "HTTP mutation requires workspace auth enabled with require_token=true."
            }))
  else if not auth_cfg.require_token then
    Error
      (Masc_domain.Auth
         (Masc_domain.Auth_error.Unauthorized
            { reason = Missing_token
            ; message = "HTTP mutation requires bearer token auth (require_token=true)."
            }))
  else
    match token_bound_auth_token_from_request request with
    | None ->
        Error
          (Masc_domain.Auth
             (Masc_domain.Auth_error.Unauthorized
                { reason = Missing_token
                ; message =
                    "Authentication required. Use 'Authorization: Bearer <token>' header."
                }))
    | Some token ->
        let* cred = Auth.find_credential_by_token base_path ~token in
        if Masc_domain.has_permission cred.role permission then
          Ok cred.agent_name
        else
          Error
            (Masc_domain.Auth
               (Masc_domain.Auth_error.Forbidden
                  { agent = cred.agent_name
                  ; action = Masc_domain.show_permission permission
                  }))

let board_access_for_request ~base_path request =
  match Server_auth_context.current () with
  | Some { Server_auth_context.caller; state } ->
    Ok
      ( Server_auth_context.board_reader_of ~state caller
      , Some (Server_auth_context.actor_of_principal caller.Auth_gate.principal) )
  | None ->
  let credential = request_auth_credential_from_request request in
  let* () = reject_malformed_request_credential credential in
  let named = Masc_board_handlers.Board_access.named in
  match token_of_request_auth_credential credential with
  | None ->
      Ok (Masc_board_handlers.Board_access.Anonymous, None)
  | Some token when Auth.verify_internal_keeper_token base_path ~token ->
      (match internal_keeper_agent_from_request request with
       | Some name -> Ok (named name, Some name)
       | None ->
           Error
             (Masc_domain.Auth
                (Masc_domain.Auth_error.Unauthorized
                   { reason = Missing_token
                   ; message = "Internal Keeper requests require a verified Keeper identity."
                   })))
  | Some token ->
      let* credential = Auth.find_credential_by_token base_path ~token in
      if Masc_domain.has_permission credential.role Masc_domain.CanReadState then
        let reader =
          match credential.role with
          | Masc_domain.Admin ->
            (* An Admin credential used to read every Keeper's Direct posts as
               [Operator]. It is one person's credential, so it reads what is
               addressed to that person and nothing else (design D1). *)
            Masc_board_handlers.Board_access.Workspace_member
              { actor_id = credential.agent_name; owned_keeper_ids = [] }
          | Masc_domain.Worker | Masc_domain.Player ->
            named credential.agent_name
        in
        Ok (reader, Some credential.agent_name)
      else
        Error
          (Masc_domain.Auth
             (Masc_domain.Auth_error.Forbidden
                { agent = credential.agent_name
                ; action = Masc_domain.show_permission Masc_domain.CanReadState
                }))

let with_board_access ~base_path request reqd handler =
  match board_access_for_request ~base_path request with
  | Ok (reader, actor) -> handler reader actor
  | Error error -> respond_auth_error request reqd error

let is_dashboard_bootstrap_path path =
  String.starts_with ~prefix:"/api/v1/dashboard/" path

let not_initialized_status = `Service_unavailable
let not_initialized_headers = [ "retry-after", "1" ]

let not_initialized_response path =
  if is_dashboard_bootstrap_path path then
    {|{"status":"initializing","message":"Server is warming up"}|}
  else
    {|{"error":"not initialized"}|}

type read_workspace_precondition = Workspace_read_unbound | Workspace_read_matched

let validate_read_workspace_precondition ~config request =
  match request.Httpun.Request.meth with
  | `GET | `HEAD ->
    let expected = Uri.query (Uri.of_string request.target)
      |> List.filter (fun (key, _) ->
        key = "expected_base_path" || key = "expected_masc_root") in
    (match expected with
     | [] -> Ok Workspace_read_unbound
     | fields when List.length fields = 2 ->
       (match List.assoc_opt "expected_base_path" fields,
              List.assoc_opt "expected_masc_root" fields with
        | Some [base], Some [root] ->
          Workspace.validate_expected_workspace ~config
            (`Assoc ["expected_workspace", `Assoc
              ["base_path", `String base; "masc_root", `String root]])
          |> Result.map (fun _ -> Workspace_read_matched)
        | Some _, Some _ | Some _, None | None, Some _ | None, None ->
          Error Workspace.Invalid_workspace_precondition)
     | _ -> Error Workspace.Invalid_workspace_precondition)
  | _ -> Ok Workspace_read_unbound

let read_workspace_precondition_error_response error =
  let status, code, message = match error with
    | Workspace.Invalid_workspace_precondition ->
      `Bad_request, "invalid_workspace_precondition",
      "expected_base_path and expected_masc_root must each occur once"
    | Workspace.Workspace_precondition_failed ->
      `Conflict, "workspace_precondition_failed", "workspace precondition failed" in
  (* Keep both keys for existing consumers. *)
  (`Assoc ["error_code", `String code; "error", `String message; "code", `String code], status)

let with_read_workspace_precondition state handler request reqd =
  match validate_read_workspace_precondition
      ~config:(Mcp_server.workspace_config state) request with
  | Ok Workspace_read_unbound -> handler state request reqd
  | Ok Workspace_read_matched ->
    Http_server_eio.Response.with_scoped_headers [Workspace.read_precondition_admission_header]
      (fun () -> handler state request reqd)
  | Error error ->
    let json, status = read_workspace_precondition_error_response error in
    (* The refusal is a small fixed envelope. Answer it without waiting for a
       saturated projection pool, while honoring all encoding field lines. *)
    let accept_encoding = Http_response_payload.accept_encoding_fields
      (Httpun.Headers.get_multi request.headers "accept-encoding") in
    let body, encoding_headers = Http_response_payload.compress_body ~accept_encoding
      (Yojson.Safe.to_string json) in
    Http_server_eio.Response.bytes ~status
      ~headers:(public_read_cors_headers request @ encoding_headers)
      ~content_type:"application/json; charset=utf-8" body reqd

module For_testing = struct
  let snapshot_server_state = current_server_state
  let restore_server_state state = Atomic.set server_state state

  let restore_auth_config = function
    | None -> Atomic.set resolved_config Unconfigured
    | Some config -> Atomic.set resolved_config (Configured config)
  ;;
end
