open Masc_tui_core
open Masc_tui_protocol

let expected_instance_header = "X-Masc-Expected-Instance"
let expected_workspace_header = "X-Masc-Expected-Workspace"
let session_cookie_name = "__Host-masc_session"
let csrf_header_name = "x-masc-csrf-token"

type workspace_guard = {
  expected_instance : string option;
  expected_workspace : string option;
}

let no_guard = { expected_instance = None; expected_workspace = None }

type credential =
  | No_credential
  | Bearer_token of string
  | Session_cookie of {
      raw_value : string;
      csrf_token : string;
    }

let equal_credential a b =
  match a, b with
  | No_credential, No_credential -> true
  | Bearer_token x, Bearer_token y -> String.equal x y
  | Session_cookie x, Session_cookie y ->
      String.equal x.raw_value y.raw_value
      && String.equal x.csrf_token y.csrf_token
  | No_credential, (Bearer_token _ | Session_cookie _)
  | Bearer_token _, (No_credential | Session_cookie _)
  | Session_cookie _, (No_credential | Bearer_token _) ->
      false

let session_secret_length = 64
let session_id_max_length = 255
let session_csrf_domain = "masc-authz-browser-session-csrf-v1\n"

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let is_session_id_char = function
  | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '.' | '_' | ':' | '-' -> true
  | _ -> false

let split_session_cookie raw =
  let value = String.trim raw in
  let len = String.length value in
  if
    len < session_secret_length + 2
    || not (Char.equal value.[len - session_secret_length - 1] '.')
  then None
  else
    let id_len = len - session_secret_length - 1 in
    let session_id = String.sub value 0 id_len in
    let secret = String.sub value (id_len + 1) session_secret_length in
    if
      id_len > session_id_max_length
      || String.equal session_id "."
      || String.equal session_id ".."
      || (not (String.for_all is_session_id_char session_id))
      || not (String.for_all is_lower_hex secret)
    then None
    else Some (value, secret)

let derive_csrf_token ~secret =
  Agent_core_sha256.to_hex
    (Agent_core_sha256.digest_string (session_csrf_domain ^ secret))

let csrf_token_of_session_cookie raw =
  match split_session_cookie raw with
  | None -> None
  | Some (_, secret) -> Some (derive_csrf_token ~secret)

let session_cookie_of_raw_value raw =
  match split_session_cookie raw with
  | None -> None
  | Some (raw_value, secret) ->
      Some (Session_cookie { raw_value; csrf_token = derive_csrf_token ~secret })

let has_expired_max_age attrs =
  List.exists
    (fun raw_attr ->
      match String.index_opt raw_attr '=' with
      | None -> false
      | Some eq ->
          let k =
            String.lowercase_ascii (String.trim (String.sub raw_attr 0 eq))
          in
          let v =
            String.trim
              (String.sub raw_attr (eq + 1) (String.length raw_attr - eq - 1))
          in
          String.equal k "max-age"
          &&
          match int_of_string_opt v with
          | Some n -> n <= 0
          | None -> false)
    attrs

let parse_set_session_cookie headers =
  List.fold_left
    (fun acc (k, v) ->
      if not (String.equal (String.lowercase_ascii (String.trim k)) "set-cookie")
      then acc
      else
        match String.split_on_char ';' v with
        | [] -> acc
        | pair :: attrs -> (
            match String.index_opt pair '=' with
            | None -> acc
            | Some eq_idx ->
                let name = String.trim (String.sub pair 0 eq_idx) in
                if not (String.equal name session_cookie_name) then acc
                else
                  let raw_val =
                    String.trim
                      (String.sub pair (eq_idx + 1)
                         (String.length pair - eq_idx - 1))
                  in
                  if String.equal raw_val "" || has_expired_max_age attrs then
                    None
                  else
                    match session_cookie_of_raw_value raw_val with
                    | Some _ -> Some raw_val
                    | None -> acc))
    None headers

type endpoint = {
  scheme : string;
  host : string;
  port : int;
  credential : credential;
  guard : workspace_guard;
}

let make_endpoint ?(scheme = "http") ~host ~port ?credential ?bearer_token
    ?(guard = no_guard) () =
  let credential =
    match credential with
    | Some cred -> cred
    | None -> (
        match bearer_token with
        | Some tok -> Bearer_token tok
        | None -> No_credential)
  in
  { scheme; host; port; credential; guard }

let with_guard ep guard = { ep with guard }
let with_credential ep credential = { ep with credential }

type http_error =
  | Transport of Health.transport_error
  | Workspace_mismatch of {
      expected_instance : string option;
      observed_instance : string option;
      observed_workspace_sha256 : string option;
      message : string;
    }
  | Http_error of {
      status : int;
      body : string;
      api_error : Wire_common.api_error option;
      retry_after_s : float option;
    }
  | Decode_error of string

let http_error_to_string = function
  | Transport Health.Connect_refused -> "connection refused"
  | Transport Health.Timeout -> "request timed out"
  | Transport (Health.Timeout_detail { phase; after_sec; path }) ->
      Say.resolve Say.Lang_en
        (Health.timeout_detail_say ~phase ~after_sec ~path)
  | Transport (Health.Http_status code) -> Printf.sprintf "HTTP %d" code
  | Transport Health.Stream_eof -> "stream ended unexpectedly"
  | Transport (Health.Protocol_error msg) -> "protocol error: " ^ msg
  | Transport (Health.Other_io msg) -> "I/O error: " ^ msg
  | Workspace_mismatch
      {
        expected_instance;
        observed_instance;
        observed_workspace_sha256 = _;
        message;
      } ->
      Printf.sprintf "workspace mismatch (%s -> %s): %s"
        (Option.value ~default:"?" expected_instance)
        (Option.value ~default:"?" observed_instance)
        message
  | Http_error { status; api_error = Some err; _ } ->
      Printf.sprintf "HTTP %d (%s): %s" status
        (Wire_common.api_error_code_to_string err.code)
        err.message
  | Http_error { status; body; api_error = None; _ } ->
      Printf.sprintf "HTTP %d: %s" status body
  | Decode_error msg -> "decode error: " ^ msg

(* RFC 7230 token characters. *)
let is_http_token_char = function
  | '!' | '#' | '$' | '%' | '&' | '\'' | '*' | '+' | '-' | '.' | '^' | '_' | '`'
  | '|' | '~' | '0' .. '9' | 'A' .. 'Z' | 'a' .. 'z' ->
      true
  | _ -> false

let single_response_token ~name headers =
  let name = String.lowercase_ascii name in
  let values =
    List.filter_map
      (fun (key, value) ->
        if String.equal (String.lowercase_ascii key) name then Some value else None)
      headers
  in
  match values with
  | [value] when String.length value > 0 && String.for_all is_http_token_char value ->
      Some value
  | _ -> None

let sanitize_header_name name =
  let trimmed = String.trim name in
  let len = String.length trimmed in
  if len = 0 then None
  else
    let rec check i =
      if i = len then Some trimmed
      else if is_http_token_char trimmed.[i] then check (i + 1)
      else None
    in
    check 0

(* Strip NUL and all ASCII control characters (< 0x20 and 0x7F); fold CR/LF/TAB
   to a single space before trimming. *)
let sanitize_header_value value =
  let buf = Buffer.create (String.length value) in
  String.iter
    (fun c ->
      let code = Char.code c in
      if c = '\r' || c = '\n' || c = '\t' then Buffer.add_char buf ' '
      else if code < 0x20 || code = 0x7F then ()
      else Buffer.add_char buf c)
    value;
  String.trim (Buffer.contents buf)

let nonblank_opt = function
  | None -> None
  | Some raw ->
      let s = sanitize_header_value raw in
      if String.equal s "" then None else Some s

let has_credential ep =
  match ep.credential with
  | No_credential -> false
  | Bearer_token raw -> Option.is_some (nonblank_opt (Some raw))
  | Session_cookie { raw_value; _ } ->
      Option.is_some (nonblank_opt (Some raw_value))

let format_authority_host host =
  if String.contains host ':' && not (String.starts_with ~prefix:"[" host) then
    "[" ^ host ^ "]"
  else host

let build_origin ep =
  let host = format_authority_host ep.host in
  let is_default_port =
    (String.equal ep.scheme "http" && ep.port = 80)
    || (String.equal ep.scheme "https" && ep.port = 443)
  in
  if is_default_port then Printf.sprintf "%s://%s" ep.scheme host
  else Printf.sprintf "%s://%s:%d" ep.scheme host ep.port

let build_url ep ~path =
  let clean_path =
    if String.length path > 0 && path.[0] = '/' then path else "/" ^ path
  in
  let host = format_authority_host ep.host in
  Printf.sprintf "%s://%s:%d%s" ep.scheme host ep.port clean_path

(* RFC the-registry-knows-who-reads-each-field §3.4: the server names the
   client of each GraphQL operation it reports to Hive. The version is this
   binary's source identity; without one only the name goes, and the server
   then names no client. Other routes ignore both headers. *)
let graphql_client_name = "masc-tui"

let graphql_client_headers =
  (Graphql_hive_usage_report.client_name_header, graphql_client_name)
  ::
  (match Source_identity.current with
   | None -> []
   | Some identity ->
       [ (Graphql_hive_usage_report.client_version_header, Source_identity.to_string identity) ])

let build_headers ?(extra = []) ?content_type ?(unsafe = false) ep =
  let has_header name lst =
    let target = String.lowercase_ascii name in
    List.exists (fun (k, _) -> String.equal (String.lowercase_ascii k) target) lst
  in
  let sanitized_extra =
    List.filter_map
      (fun (k, v) ->
        match sanitize_header_name k with
        | None -> None
        | Some clean_k -> Some (clean_k, sanitize_header_value v))
      extra
  in
  let acc = ref sanitized_extra in
  let add_if_missing name value_opt =
    match value_opt with
    | None -> ()
    | Some v ->
        if not (has_header name !acc) then acc := (name, v) :: !acc
  in
  add_if_missing "Accept" (Some "application/json");
  add_if_missing "Content-Type" (nonblank_opt content_type);
  List.iter (fun (name, value) -> add_if_missing name (Some value)) graphql_client_headers;
  add_if_missing expected_instance_header
    (nonblank_opt ep.guard.expected_instance);
  add_if_missing expected_workspace_header
    (nonblank_opt ep.guard.expected_workspace);
  (match ep.credential with
  | No_credential -> ()
  | Bearer_token raw -> (
      match nonblank_opt (Some raw) with
      | None -> ()
      | Some tok ->
          if not (has_header "Cookie" !acc) then
            add_if_missing "Authorization" (Some ("Bearer " ^ tok)))
  | Session_cookie { raw_value; csrf_token } -> (
      match nonblank_opt (Some raw_value) with
      | None -> ()
      | Some clean_cookie ->
          if not (has_header "Authorization" !acc) then begin
            add_if_missing "Cookie"
              (Some (session_cookie_name ^ "=" ^ clean_cookie));
            add_if_missing "Origin" (Some (build_origin ep));
            if unsafe then
              add_if_missing csrf_header_name (nonblank_opt (Some csrf_token))
          end));
  !acc

let default_max_body_bytes = 16 * 1024 * 1024

let parse_api_error_opt body =
  if String.length body > Wire_common.max_error_json_parse_bytes then None
  else
    match Yojson.Safe.from_string body with
    | json -> (
        match Wire_common.decode_api_error json with
        | Ok err -> Some err
        | Error _ -> None)
    | exception Yojson.Json_error _ -> None

let is_success_status status = status >= 200 && status <= 299

let retry_after_of_headers ~now headers =
  let is_digit = function '0' .. '9' -> true | _ -> false in
  let month_numbers =
    [ "Jan", 1; "Feb", 2; "Mar", 3; "Apr", 4; "May", 5; "Jun", 6
    ; "Jul", 7; "Aug", 8; "Sep", 9; "Oct", 10; "Nov", 11; "Dec", 12
    ]
  in
  let header_values =
    List.filter_map
      (fun (name, value) ->
        if String.equal (String.lowercase_ascii name) "retry-after"
        then Some (String.trim value) else None)
      headers
  in
  match header_values with
  | [ value ] when String.length value > 0 && String.for_all is_digit value ->
      Option.map float_of_int (int_of_string_opt value)
  | [ value ] -> (
      match String.split_on_char ' ' value with
      | [ weekday; day; month; year; time; "GMT" ]
        when List.mem weekday [ "Mon,"; "Tue,"; "Wed,"; "Thu,"; "Fri,"; "Sat,"; "Sun," ]
             && String.length day = 2 && String.length year = 4 && String.length time = 8 -> (
          match List.assoc_opt month month_numbers with
          | Some month ->
              let timestamp = Printf.sprintf "%s-%02d-%sT%sZ" year month day time in
              (match Ptime.of_rfc3339 ~strict:true timestamp with
               | Ok (at, _, _) -> Some (Float.max 0.0 (Ptime.to_float_s at -. now))
               | Error _ -> None)
          | None -> None)
      | _ -> None)
  | _ -> None

let classify_response ?retry_after_s ep ~status ~body =
  if is_success_status status then Ok body
  else
    let api_error = parse_api_error_opt body in
    match (status, api_error) with
    | 409, Some ({ code = Wire_common.Workspace_mismatch; _ } as err) ->
        let expected_instance =
          match err.expected_instance with
          | Some _ as v -> v
          | None -> ep.guard.expected_instance
        in
        Error
          (Workspace_mismatch
             {
               expected_instance;
               observed_instance = err.observed_instance;
               observed_workspace_sha256 = err.observed_workspace_sha256;
               message = err.message;
             })
    | ( _
      , Some
          {
            code =
              ( Wire_common.Invalid_param | Wire_common.Unauthorized
              | Wire_common.Not_found | Wire_common.Sandbox_telemetry_missing
              | Wire_common.Conflict_cas
              | Wire_common.Validation_failed | Wire_common.Sandbox_probe_pending | Wire_common.Store_unavailable
              | Wire_common.Workspace_precondition_failed | Wire_common.Server_booting
              | Wire_common.Authorization_zone_uncertain
              | Wire_common.Turn_refused | Wire_common.Native_tools_refused
              | Wire_common.Conversation_changed | Wire_common.Answer_unrecorded
              | Wire_common.Conversation_not_deleted | Wire_common.Deletion_refused
              | Wire_common.Runtime_account_changed
              | Wire_common.Other_code _ );
            _;
          } )
    | _, Some { code = Wire_common.Workspace_mismatch; _ }
    | _, None ->
        let retry_after_s =
          match status, api_error with
          | 429, _ -> retry_after_s
          | 503, Some err when err.code = Wire_common.Server_booting -> retry_after_s
          | _ -> None
        in
        Error (Http_error { status; body; api_error; retry_after_s })

let strip_ascii_control s =
  let len = String.length s in
  let buf = Buffer.create len in
  for i = 0 to len - 1 do
    let c = s.[i] in
    let code = Char.code c in
    if code >= 0x20 && code <> 0x7F then Buffer.add_char buf c
  done;
  Buffer.contents buf

let is_uri_scheme_start = function 'A' .. 'Z' | 'a' .. 'z' -> true | _ -> false

let is_uri_scheme_char = function
  | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '+' | '-' | '.' -> true
  | _ -> false

let uri_authority_start s =
  let len = String.length s in
  if len >= 2 && Char.equal s.[0] '/' && Char.equal s.[1] '/' then Some 2
  else if len >= 4 && is_uri_scheme_start s.[0] then
    let rec scan i =
      if
        i + 2 < len
        && Char.equal s.[i] ':'
        && Char.equal s.[i + 1] '/'
        && Char.equal s.[i + 2] '/'
      then Some (i + 3)
      else if i < len && is_uri_scheme_char s.[i] then scan (i + 1)
      else None
    in
    scan 1
  else None

let sanitize_timeout_path path =
  let cleaned = String.trim (strip_ascii_control path) in
  let len = String.length cleaned in
  let rec cutoff i =
    if i >= len then len
    else
      match cleaned.[i] with
      | '?' | '#' -> i
      | _ -> cutoff (i + 1)
  in
  let before_qf = String.sub cleaned 0 (cutoff 0) in
  let path_only =
    match uri_authority_start before_qf with
    | None -> before_qf
    | Some auth_idx ->
        let blen = String.length before_qf in
        if auth_idx >= blen then ""
        else
          match String.index_from_opt before_qf auth_idx '/' with
          | Some slash_idx -> String.sub before_qf slash_idx (blen - slash_idx)
          | None -> ""
  in
  String.trim path_only

let sanitized_path_opt = function
  | None -> None
  | Some p ->
      let clean = sanitize_timeout_path p in
      if String.equal clean "" then None else Some clean

let transport_error_of_connect_failure ~path ~cooldown_sec = function
  | Masc_http_client.Pool.Establishment_timeout -> (
      match cooldown_sec with
      | None ->
          Health.Timeout_detail
            {
              phase = Health.Timeout_connect;
              after_sec =
                Some
                  Masc_http_client.Pool.default_config.connect_timeout_seconds;
              path;
            }
      | Some retry_in_seconds ->
          let sec =
            if Float.is_finite retry_in_seconds && retry_in_seconds > 0.0 then
              retry_in_seconds
            else
              Masc_http_client.Pool.default_config
                .connect_failure_cooldown_seconds
          in
          Health.Timeout_detail
            {
              phase = Health.Timeout_connect_cooldown;
              after_sec = Some sec;
              path;
            })
  | Masc_http_client.Pool.Tcp_failure _ -> Health.Connect_refused
  | Masc_http_client.Pool.No_addresses -> Health.Other_io "no resolved addresses"
  | Masc_http_client.Pool.Dns_failure ex ->
      Health.Other_io ("DNS: " ^ Printexc.to_string ex)
  | Masc_http_client.Pool.Client_failure msg -> Health.Protocol_error msg

let transport_error_of_failure ?path ?(streaming = false) = function
  | Masc_http_client.Pool_unavailable ->
      Health.Other_io "HTTP client pool unavailable"
  | Masc_http_client.Request_failed err -> (
      let clean_path = sanitized_path_opt path in
      match err with
      | Masc_http_client.Pool.Connect_failed { failure; _ } ->
          transport_error_of_connect_failure ~path:clean_path ~cooldown_sec:None
            failure
      | Masc_http_client.Pool.Connect_held_back
          { failure; retry_in_seconds; _ } ->
          transport_error_of_connect_failure ~path:clean_path
            ~cooldown_sec:(Some retry_in_seconds) failure
      | Masc_http_client.Pool.Timed_out { after_seconds } ->
          let phase =
            if streaming then Health.Timeout_stream_header
            else Health.Timeout_response
          in
          Health.Timeout_detail
            { phase; after_sec = Some after_seconds; path = clean_path }
      | Masc_http_client.Pool.Idle_timed_out { after_seconds } ->
          Health.Timeout_detail
            {
              phase = Health.Timeout_stream_idle;
              after_sec = Some after_seconds;
              path = clean_path;
            }
      | Masc_http_client.Pool.Body_limit_exceeded { limit; _ } ->
          Health.Protocol_error
            (Printf.sprintf "response body exceeded %d byte limit" limit)
      | Masc_http_client.Pool.Exchange_failed msg -> Health.Protocol_error msg
      | Masc_http_client.Pool.Invalid_request _ ->
          Health.Protocol_error (Masc_http_client.Pool.request_error_to_string err))

let default_raw_timeout_sec = 10.0
let document_rendition_timeout_sec = 90.0

let raw_timeout_sec_for_path path =
  if Wire_attachment.is_document_page_path path then
    document_rendition_timeout_sec
  else default_raw_timeout_sec

let is_unsafe_method : Masc_http_client.Pool.http_method -> bool = function
  | `GET | `HEAD -> false
  | `POST | `PUT | `DELETE | `PATCH -> true

let has_header_ci target headers =
  List.exists
    (fun (name, _) -> String.equal (String.lowercase_ascii (String.trim name)) target)
    headers

let with_accept_gzip ~accept_gzip extra_headers =
  let base = Option.value ~default:[] extra_headers in
  if accept_gzip && not (has_header_ci "accept-encoding" base) then
    Some (("Accept-Encoding", "gzip") :: base)
  else extra_headers

type entity_tag = string

(* A validator must name one representation. In particular, a wildcard or
   a list from a response must never become an If-None-Match request. *)
let response_entity_tag headers =
  let values = List.filter_map (fun (name, value) ->
    if String.equal (String.lowercase_ascii name) "etag" then Some (String.trim value) else None) headers in
  match values with
  | [tag] ->
    let first = if String.starts_with ~prefix:"W/" tag then 2 else 0 in
    let last = String.length tag - 1 in
    let rec opaque i =
      i = last || (tag.[i] <> '"' && Char.code tag.[i] > 0x20
        && Char.code tag.[i] <> 0x7f && opaque (i + 1)) in
    if last > first && tag.[first] = '"' && tag.[last] = '"' && opaque (first + 1)
    then Some tag else None
  | [] | _ :: _ :: _ -> None

let cacheable headers =
  not (List.exists (fun (name, value) ->
    String.equal (String.lowercase_ascii name) "cache-control" &&
    List.exists (fun directive -> String.equal (String.lowercase_ascii (String.trim directive)) "no-store")
      (String.split_on_char ',' value)) headers)

let equal_workspace_guard a b =
  Option.equal String.equal a.expected_instance b.expected_instance
  && Option.equal String.equal a.expected_workspace b.expected_workspace

type raw_cache_key = {
  rk_scheme : string;
  rk_host : string;
  rk_port : int;
  rk_credential : credential;
  rk_guard : workspace_guard;
  rk_path : string;
  rk_extra_headers : (string * string) list;
}

module Raw_cache_key = struct
  type t = raw_cache_key

  let equal a b =
    String.equal a.rk_scheme b.rk_scheme
    && String.equal a.rk_host b.rk_host
    && a.rk_port = b.rk_port
    && equal_credential a.rk_credential b.rk_credential
    && equal_workspace_guard a.rk_guard b.rk_guard
    && String.equal a.rk_path b.rk_path
    && List.equal
         (fun (k1, v1) (k2, v2) -> String.equal k1 k2 && String.equal v1 v2)
         a.rk_extra_headers b.rk_extra_headers

  let hash = Hashtbl.hash
end

module Raw_cache_tbl = Hashtbl.Make (Raw_cache_key)

type raw_cache_entry = {
  rce_etag : entity_tag;
  rce_body : string;
  rce_last_used : int;
}

type raw_cache_slot = {
  rc_version : int;
  rc_entry : raw_cache_entry option;
}

type raw_etag_cache = {
  mu : Stdlib.Mutex.t;
  mutable mutation_gen : int;
  mutable evict_gen : int;
  mutable next_version : int;
  mutable next_tick : int;
  mutable total_bytes : int;
  mutable entry_count : int;
  mutable last_credential : credential option;
  mutable last_workspace : string option;
  mutable last_instance : string option;
  slots : raw_cache_slot Raw_cache_tbl.t;
}

let raw_etag_max_entries = 128
let raw_etag_max_entry_bytes = 2 * 1024 * 1024
let raw_etag_max_total_bytes = 16 * 1024 * 1024
let raw_etag_max_tombstones = 256

let raw_etag_caches_mu = Stdlib.Mutex.create ()
let raw_etag_caches : (int, raw_etag_cache) Hashtbl.t = Hashtbl.create 4

let create_raw_etag_cache () = {
  mu = Stdlib.Mutex.create ();
  mutation_gen = 0;
  evict_gen = 0;
  next_version = 0;
  next_tick = 0;
  total_bytes = 0;
  entry_count = 0;
  last_credential = None;
  last_workspace = None;
  last_instance = None;
  slots = Raw_cache_tbl.create 32;
}

let remove_raw_etag_cache io_id =
  Stdlib.Mutex.protect raw_etag_caches_mu (fun () ->
      Hashtbl.remove raw_etag_caches io_id)

let raw_etag_cache_for io =
  let io_id = Io_domain.id io in
  let cache, created =
    Stdlib.Mutex.protect raw_etag_caches_mu (fun () ->
        match Hashtbl.find_opt raw_etag_caches io_id with
        | Some cache -> cache, false
        | None ->
            let cache = create_raw_etag_cache () in
            Hashtbl.replace raw_etag_caches io_id cache;
            cache, true)
  in
  if created then
    Io_domain.on_close io (fun () -> remove_raw_etag_cache io_id);
  cache

let clear_raw_etag_cache_locked cache =
  Raw_cache_tbl.clear cache.slots;
  cache.total_bytes <- 0;
  cache.entry_count <- 0;
  cache.mutation_gen <- cache.mutation_gen + 1;
  cache.evict_gen <- cache.evict_gen + 1

let clear_raw_etag_cache cache =
  Stdlib.Mutex.protect cache.mu (fun () -> clear_raw_etag_cache_locked cache)

let bump_raw_etag_mutation_gen io =
  let io_id = Io_domain.id io in
  let cache_opt =
    Stdlib.Mutex.protect raw_etag_caches_mu (fun () ->
        Hashtbl.find_opt raw_etag_caches io_id)
  in
  match cache_opt with
  | None -> ()
  | Some cache ->
      Stdlib.Mutex.protect cache.mu (fun () ->
          cache.mutation_gen <- cache.mutation_gen + 1)

let sync_scope_locked cache ep =
  let credential_changed =
    match cache.last_credential with
    | None -> false
    | Some prev -> not (equal_credential prev ep.credential)
  in
  let workspace_changed =
    match cache.last_workspace, ep.guard.expected_workspace with
    | Some prev, Some cur -> not (String.equal prev cur)
    | None, (Some _ | None) | Some _, None -> false
  in
  let instance_changed =
    match cache.last_instance, ep.guard.expected_instance with
    | Some prev, Some cur -> not (String.equal prev cur)
    | None, (Some _ | None) | Some _, None -> false
  in
  if credential_changed || workspace_changed || instance_changed then
    clear_raw_etag_cache_locked cache;
  cache.last_credential <- Some ep.credential;
  (match ep.guard.expected_workspace with
   | Some _ as ws -> cache.last_workspace <- ws
   | None ->
       if credential_changed || instance_changed then
         cache.last_workspace <- None);
  (match ep.guard.expected_instance with
   | Some _ as inst -> cache.last_instance <- inst
   | None ->
       if credential_changed || workspace_changed then
         cache.last_instance <- None)

let alloc_version_locked cache =
  cache.next_version <- cache.next_version + 1;
  cache.next_version

let alloc_tick_locked cache =
  cache.next_tick <- cache.next_tick + 1;
  cache.next_tick

let remove_entry_accounting_locked cache slot =
  match slot.rc_entry with
  | None -> ()
  | Some entry ->
      cache.entry_count <- max 0 (cache.entry_count - 1);
      cache.total_bytes <- max 0 (cache.total_bytes - String.length entry.rce_body)

let slot_matches_locked cache ~key ~observed_version ~start_evict_gen =
  match Raw_cache_tbl.find_opt cache.slots key with
  | None -> observed_version = 0 && cache.evict_gen = start_evict_gen
  | Some slot -> slot.rc_version = observed_version

let prune_tombstones_locked cache =
  if Raw_cache_tbl.length cache.slots > raw_etag_max_tombstones then begin
    let removed = ref false in
    Raw_cache_tbl.filter_map_inplace
      (fun _key slot ->
        match slot.rc_entry with
        | Some _ -> Some slot
        | None ->
            removed := true;
            None)
      cache.slots;
    if !removed then cache.evict_gen <- cache.evict_gen + 1
  end

let evict_lru_locked cache ~keep_key =
  let rec loop () =
    if
      cache.entry_count > raw_etag_max_entries
      || cache.total_bytes > raw_etag_max_total_bytes
    then begin
      let oldest = ref None in
      Raw_cache_tbl.iter
        (fun k slot ->
          if not (Raw_cache_key.equal k keep_key) then
            match slot.rc_entry with
            | None -> ()
            | Some entry -> (
                match !oldest with
                | None -> oldest := Some (k, slot, entry.rce_last_used)
                | Some (_, _, best_tick) when entry.rce_last_used < best_tick ->
                    oldest := Some (k, slot, entry.rce_last_used)
                | Some _ -> ()))
        cache.slots;
      match !oldest with
      | None -> ()
      | Some (victim_key, victim_slot, _) ->
          remove_entry_accounting_locked cache victim_slot;
          Raw_cache_tbl.remove cache.slots victim_key;
          cache.evict_gen <- cache.evict_gen + 1;
          loop ()
    end
  in
  loop ()

let sanitize_extra_headers_for_cache extra =
  List.filter_map
    (fun (k, v) ->
      match sanitize_header_name k with
      | None -> None
      | Some clean_k ->
          Some (String.lowercase_ascii clean_k, sanitize_header_value v))
    extra
  |> List.sort (fun (k1, v1) (k2, v2) ->
         match String.compare k1 k2 with
         | 0 -> String.compare v1 v2
         | c -> c)

(* Without [timeout_sec] the request has no wall-clock window. *)
let request_raw ~io ~clock ?timeout_sec ~max_body_bytes ?(accept_gzip = false)
    ?extra_headers ?content_type ~method_ ?body ep ~path =
  let url = build_url ep ~path in
  let extra = with_accept_gzip ~accept_gzip extra_headers in
  let unsafe = is_unsafe_method method_ in
  let headers =
    build_headers ?extra ?content_type ~unsafe ep
  in
  Fun.protect
    ~finally:(fun () -> if unsafe then bump_raw_etag_mutation_gen io)
    (fun () ->
      Io_domain.run io (fun () ->
          Masc_http_client.request ~clock ?timeout_sec
            ~max_body_bytes ~method_ ~url ~headers ?body ()))

let response_of_sent ~accept_not_modified ep ~path = function
  | Error failure ->
      Error
        (Transport (transport_error_of_failure ~path ~streaming:false failure))
  | Ok (resp : Masc_http_client.response)
    when accept_not_modified && resp.status = 304 -> Ok resp
  | Ok (resp : Masc_http_client.response) ->
      let retry_after_s =
        if resp.status = 503 || resp.status = 429 then
          retry_after_of_headers ~now:(Unix.gettimeofday ()) resp.headers
        else None
      in
      classify_response ?retry_after_s ep ~status:resp.status ~body:resp.body
      |> Result.map (fun _ -> resp)

let send_response ~io ~clock ?(timeout_sec = default_raw_timeout_sec)
    ?(max_body_bytes = default_max_body_bytes) ?(accept_not_modified = false)
    ?(accept_gzip = true) ?extra_headers ?content_type
    ~method_ ?body ep ~path =
  request_raw ~io ~clock ~timeout_sec ~max_body_bytes ~accept_gzip
    ?extra_headers ?content_type ~method_ ?body ep ~path
  |> response_of_sent ~accept_not_modified ep ~path

let send_raw ~io ~clock ?timeout_sec ?max_body_bytes ?accept_gzip ?extra_headers
    ?content_type ~method_ ?body ep ~path =
  send_response ~io ~clock ?timeout_sec ?max_body_bytes ?accept_gzip
    ?extra_headers ?content_type ~method_ ?body ep ~path
  |> Result.map (fun (resp : Masc_http_client.response) -> resp.body)

let decode_body ~decode body =
  match Yojson.Safe.from_string body with
  | json -> (
      match decode json with
      | Ok v -> Ok v
      | Error msg -> Error (Decode_error msg))
  | exception Yojson.Json_error msg ->
      Error (Decode_error ("invalid JSON: " ^ msg))

let get_raw ~io ~clock ?(timeout_sec = default_raw_timeout_sec)
    ?(max_body_bytes = default_max_body_bytes) ?(extra_headers = []) ep ~path =
  let sanitized_extra = sanitize_extra_headers_for_cache extra_headers in
  let etag_eligible =
    not (has_header_ci "if-none-match" sanitized_extra)
    && cacheable sanitized_extra
  in
  if not etag_eligible then
    send_raw ~io ~clock ~timeout_sec ~max_body_bytes ~extra_headers ~method_:`GET
      ep ~path
  else
    let cache = raw_etag_cache_for io in
    let key = {
      rk_scheme = ep.scheme;
      rk_host = ep.host;
      rk_port = ep.port;
      rk_credential = ep.credential;
      rk_guard = ep.guard;
      rk_path = path;
      rk_extra_headers = sanitized_extra;
    } in
    let start_gen, start_evict_gen, observed_version, candidate =
      Stdlib.Mutex.protect cache.mu (fun () ->
          sync_scope_locked cache ep;
          let slot_opt = Raw_cache_tbl.find_opt cache.slots key in
          let observed_version =
            match slot_opt with None -> 0 | Some slot -> slot.rc_version
          in
          let candidate =
            match slot_opt with
            | Some { rc_entry = Some entry; _ }
              when String.length entry.rce_body <= max_body_bytes ->
                Some (entry.rce_etag, entry.rce_body)
            | Some _ | None -> None
          in
          cache.mutation_gen, cache.evict_gen, observed_version, candidate)
    in
    let finish_response ~observed_version ~start_evict_gen
        (resp : Masc_http_client.response) =
      let body_len = String.length resp.body in
      let tag_opt =
        if
          resp.status = 200
          && cacheable resp.headers
          && body_len <= raw_etag_max_entry_bytes
        then response_entity_tag resp.headers
        else None
      in
      Stdlib.Mutex.protect cache.mu (fun () ->
          if
            cache.mutation_gen = start_gen
            && slot_matches_locked cache ~key ~observed_version ~start_evict_gen
          then
            let prev_opt = Raw_cache_tbl.find_opt cache.slots key in
            match tag_opt with
            | Some tag ->
                Option.iter (remove_entry_accounting_locked cache) prev_opt;
                let entry = {
                  rce_etag = tag;
                  rce_body = resp.body;
                  rce_last_used = alloc_tick_locked cache;
                } in
                let next_slot = {
                  rc_version = alloc_version_locked cache;
                  rc_entry = Some entry;
                } in
                Raw_cache_tbl.replace cache.slots key next_slot;
                cache.entry_count <- cache.entry_count + 1;
                cache.total_bytes <- cache.total_bytes + body_len;
                evict_lru_locked cache ~keep_key:key;
                prune_tombstones_locked cache
            | None -> (
                match prev_opt with
                | Some prev when Option.is_some prev.rc_entry ->
                    remove_entry_accounting_locked cache prev;
                    let next_slot = {
                      rc_version = alloc_version_locked cache;
                      rc_entry = None;
                    } in
                    Raw_cache_tbl.replace cache.slots key next_slot;
                    prune_tombstones_locked cache
                | Some _ | None -> ()));
      resp.body
    in
    let discard_slot () =
      Stdlib.Mutex.protect cache.mu (fun () ->
          if
            cache.mutation_gen = start_gen
            && slot_matches_locked cache ~key ~observed_version ~start_evict_gen
          then begin
            Option.iter (remove_entry_accounting_locked cache)
              (Raw_cache_tbl.find_opt cache.slots key);
            let next_version = alloc_version_locked cache in
            Raw_cache_tbl.replace cache.slots key
              { rc_version = next_version; rc_entry = None };
            next_version, cache.evict_gen
          end else
            observed_version, cache.evict_gen)
    in
    let touch_304 tag =
      Stdlib.Mutex.protect cache.mu (fun () ->
          if
            cache.mutation_gen = start_gen
            && slot_matches_locked cache ~key ~observed_version ~start_evict_gen
          then
            match Raw_cache_tbl.find_opt cache.slots key with
            | Some ({ rc_entry = Some entry; _ } as slot)
              when String.equal entry.rce_etag tag ->
                Raw_cache_tbl.replace cache.slots key
                  { slot with rc_entry = Some { entry with rce_last_used = alloc_tick_locked cache } }
            | Some _ | None -> ())
    in
    let handle_error = function
      | Workspace_mismatch _ as err ->
          clear_raw_etag_cache cache;
          Error err
      | (Transport _ | Http_error _ | Decode_error _) as err -> Error err
    in
    match candidate with
    | None -> (
        match
          send_response ~io ~clock ~timeout_sec ~max_body_bytes ~extra_headers
            ~accept_not_modified:false ~method_:`GET ep ~path
        with
        | Error err -> handle_error err
        | Ok resp -> Ok (finish_response ~observed_version ~start_evict_gen resp))
    | Some (tag, cached_body) -> (
        let started = Clock.Mono.now () in
        let cond_headers = ("If-None-Match", tag) :: extra_headers in
        match
          send_response ~io ~clock ~timeout_sec ~max_body_bytes
            ~extra_headers:cond_headers ~accept_not_modified:true ~method_:`GET
            ep ~path
        with
        | Error err -> handle_error err
        | Ok resp when resp.status = 304 ->
            if
              cacheable resp.headers
              && Option.equal String.equal (response_entity_tag resp.headers) (Some tag)
            then begin
              touch_304 tag;
              Ok cached_body
            end else begin
              let next_version, next_evict_gen = discard_slot () in
              let remaining =
                timeout_sec -. Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:started
              in
              if timeout_sec > 0. && remaining <= 0. then
                let expired =
                  Masc_http_client.Pool.Timed_out { after_seconds = timeout_sec }
                in
                Error
                  (Transport
                     (transport_error_of_failure ~path
                        (Masc_http_client.Request_failed expired)))
              else
                match
                  send_response ~io ~clock ~timeout_sec:remaining ~max_body_bytes
                    ~extra_headers ~accept_not_modified:false ~method_:`GET ep
                    ~path
                with
                | Error err -> handle_error err
                | Ok fresh ->
                    Ok
                      (finish_response ~observed_version:next_version
                         ~start_evict_gen:next_evict_gen fresh)
            end
        | Ok resp -> Ok (finish_response ~observed_version ~start_evict_gen resp))

type 'a saved_response = { version : int; representation : (entity_tag * 'a) option }
type 'a revalidation_slot = 'a saved_response Atomic.t

let revalidation_slot () = Atomic.make { version = 0; representation = None }

type 'a revalidated =
  | Unchanged of 'a
  | Body of string * ('a option -> unit)

let get_revalidated ~io ~clock ~timeout_sec ~slot ep ~path =
  let request ~timeout_sec tag =
    let extra_headers = match tag with None -> [] | Some value -> ["If-None-Match", value] in
    send_response ~io ~clock ~timeout_sec ~extra_headers ~accept_not_modified:(Option.is_some tag)
      ~method_:`GET ep ~path in
  (* Even an empty replacement has its own version. A late fallback cannot
     publish after another read has filled and then emptied the slot. *)
  let replace held representation =
    let next = { version = held.version + 1; representation } in
    ignore (Atomic.compare_and_set slot held next);
    next
  in
  let body held (resp : Masc_http_client.response) =
    let tag =
      if resp.status = 200 && cacheable resp.headers then response_entity_tag resp.headers
      else None
    in
    match tag with
    | Some tag ->
      let remember value = ignore (replace held (Option.map (fun v -> tag, v) value)) in
      Body (resp.body, remember)
    | None ->
      ignore (replace held None);
      Body (resp.body, ignore)
  in
  let held = Atomic.get slot in
  match held.representation with
  | None -> Result.map (body held) (request ~timeout_sec None)
  | Some (tag, value) ->
    let started = Clock.Mono.now () in
    match request ~timeout_sec (Some tag) with
    | Error _ as err -> err
    | Ok resp when resp.status = 304 ->
      if cacheable resp.headers && response_entity_tag resp.headers = Some tag
      then Ok (Unchanged value)
      else begin
        let discarded = replace held None in
        let remaining = timeout_sec -. Clock.Mono.seconds_since (Clock.Mono.now ()) ~since:started in
        if timeout_sec > 0. && remaining <= 0. then
          let expired = Masc_http_client.Pool.Timed_out { after_seconds = timeout_sec } in
          Error (Transport (transport_error_of_failure ~path (Masc_http_client.Request_failed expired)))
        else Result.map (body discarded) (request ~timeout_sec:remaining None)
      end
    | Ok resp -> Ok (body held resp)

type limited_body_error =
  | Limit_exceeded
  | Retry_after of float
  | Unavailable
  | Unavailable_reason of string

let terminal_attachment_error_reason ~status ~body =
  let string_field fields key =
    match List.assoc_opt key fields with
    | Some (`String s) when not (String.equal (String.trim s) "") ->
        Some (String.trim s)
    | Some _ | None -> None
  in
  let unavailable_kind fields =
    match List.assoc_opt "unavailable" fields with
    | Some (`Assoc ufields) -> string_field ufields "kind"
    | Some _ | None -> None
  in
  if not (status = 404 || status = 422 || status = 503) then None
  else
    match Yojson.Safe.from_string body with
    | exception Yojson.Json_error _ -> None
    | `Assoc fields -> (
        match string_field fields "code", string_field fields "error" with
        | Some "page_out_of_range", Some msg when status = 404 -> Some msg
        | Some "document_refused", Some msg when status = 422 -> Some msg
        | Some "document_renderer_unavailable", Some msg
          when status = 503
               && Option.equal String.equal (unavailable_kind fields)
                    (Some "image_missing") ->
            Some msg
        | Some _, Some _ | Some _, None | None, Some _ | None, None -> None)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        None

let get_raw_limited ~io ~clock ~max_body_bytes ep ~path =
  let open Masc_http_client.Pool in
  let default_retry =
    Error (Retry_after default_config.connect_failure_cooldown_seconds)
  in
  let failed_status status =
    if status = 408 || status = 429 || (status >= 500 && status < 600) then
      default_retry
    else Error Unavailable
  in
  let failed_connection failure retry =
    match failure with
    | Client_failure _ -> Error Unavailable
    | No_addresses | Dns_failure _ | Tcp_failure _ | Establishment_timeout -> retry
  in
  let timeout_sec = raw_timeout_sec_for_path path in
  match request_raw ~io ~clock ~timeout_sec
          ~max_body_bytes
          ~extra_headers:[ ("Accept", "image/png, image/*;q=0.9, */*;q=0.5") ]
          ~method_:`GET ep ~path with
  | Ok response when is_success_status response.status -> Ok response.body
  | Ok response -> (
      match
        terminal_attachment_error_reason ~status:response.status
          ~body:response.body
      with
      | Some msg -> Error (Unavailable_reason msg)
      | None -> failed_status response.status)
  | Error Masc_http_client.Pool_unavailable -> Error Unavailable
  | Error (Masc_http_client.Request_failed failure) -> (
      match failure with
      | Body_limit_exceeded { status; _ } when is_success_status status ->
          Error Limit_exceeded
      | Body_limit_exceeded { status; _ } -> failed_status status
      | Invalid_request _ -> Error Unavailable
      | Connect_failed { failure; retry; _ } ->
          let next =
            match retry with
            | Retry_in delay -> Error (Retry_after delay)
            | Retry_unblocked -> default_retry
          in
          failed_connection failure next
      | Connect_held_back { failure; retry_in_seconds; _ } ->
          failed_connection failure (Error (Retry_after retry_in_seconds))
      | Timed_out _ | Idle_timed_out _ | Exchange_failed _ -> default_retry)

let post_response ~io ~clock ?timeout_sec ?extra_headers ~content_type ~body ep ~path =
  send_response ~io ~clock ?timeout_sec ?extra_headers ~content_type ~method_:`POST
    ~body ep ~path

let post_raw ~io ~clock ?timeout_sec ?extra_headers ~content_type ~body ep ~path =
  send_raw ~io ~clock ?timeout_sec ?extra_headers ~content_type ~method_:`POST
    ~body ep ~path

let post_response_until_answer ~io ~clock ?extra_headers ~content_type ~body ep
    ~path =
  request_raw ~io ~clock ~max_body_bytes:default_max_body_bytes ~accept_gzip:true
    ?extra_headers ~content_type ~method_:`POST ~body ep ~path
  |> response_of_sent ~accept_not_modified:false ep ~path

let put_raw ~io ~clock ?timeout_sec ?extra_headers ~content_type ~body ep ~path =
  send_raw ~io ~clock ?timeout_sec ?extra_headers ~content_type ~method_:`PUT
    ~body ep ~path

let get_response ~io ~clock ?timeout_sec ep ~path =
  send_response ~io ~clock ?timeout_sec ~method_:`GET ep ~path

let delete_raw ~io ~clock ?timeout_sec ?extra_headers ?content_type ?body ep
    ~path =
  send_raw ~io ~clock ?timeout_sec ?extra_headers ?content_type ~method_:`DELETE
    ?body ep ~path

let validate_event_stream ~status ~headers =
  match status, Mcp_transport_protocol.Http_negotiation.response_media headers with
  | 200, Some Event_stream -> Ok ()
  | _, (Some Json | None) | _, Some Event_stream ->
      Error (Printf.sprintf "expected HTTP 200 with text/event-stream (status %d)" status)

let post_stream ~io ~clock ?(idle_timeout_sec = 120.0) ?header_timeout_sec
    ?(extra_headers = []) ~content_type ~body ~on_response ~on_chunk ep ~path =
  let url = build_url ep ~path in
  let headers =
    build_headers
      ~extra:(("Accept", "text/event-stream") :: extra_headers)
      ~content_type ~unsafe:true ep
  in
  let exception Invalid_event_stream of string in
  let on_response ~status ~headers =
    if is_success_status status then (
      match validate_event_stream ~status ~headers with
      | Ok () -> ()
      | Error message -> raise (Invalid_event_stream message));
    on_response ~status ~headers
  in
  match
    Fun.protect
      ~finally:(fun () -> bump_raw_etag_mutation_gen io)
      (fun () ->
        Io_domain.run io (fun () ->
            Masc_http_client.request_stream
              ~retention:Masc_http_client.Pool.Discard_body ~clock ~idle_timeout_sec
              ?header_timeout_seconds:header_timeout_sec ~method_:`POST ~url
              ~headers ~body ~on_response ~on_chunk ()))
  with
  | exception Invalid_event_stream detail -> Error (Decode_error detail)
  | Error failure ->
      Error
        (Transport (transport_error_of_failure ~path ~streaming:true failure))
  | Ok (Masc_http_client.Pool.Streamed _) -> Ok ()
  | Ok (Masc_http_client.Pool.Buffered resp) -> (
      match classify_response ep ~status:resp.status ~body:resp.body with
      | Ok _ -> Ok ()
      | Error _ as err -> err)

let get_json ~io ~clock ?timeout_sec ep ~path ~decode =
  match get_raw ~io ~clock ?timeout_sec ep ~path with
  | Error _ as err -> err
  | Ok body -> decode_body ~decode body

let max_video_attachment_upload_bytes = Wire_attachment.max_video_upload_bytes

let upload_attachment ~io ~clock ?(timeout_sec = 30.0) ?filename ?content_type
    ~bytes ep =
  let len = String.length bytes in
  if len = 0 then
    Error (Decode_error "cannot upload an empty attachment")
  else
    let resolved =
      match content_type with
      | Some ct ->
          let norm = Wire_attachment.normalize_mime ct in
          if
            String.equal norm ""
            || String.equal norm "application/octet-stream"
          then Wire_attachment.sniff_attachment bytes
          else Wire_attachment.Sniff_ok norm
      | None -> Wire_attachment.sniff_attachment bytes
    in
    match resolved with
    | Wire_attachment.Sniff_encrypted fmt_opt ->
        let msg =
          match fmt_opt with
          | Some fmt ->
              Printf.sprintf
                "password-protected %s documents cannot be uploaded"
                (String.uppercase_ascii
                   (Wire_attachment.format_token_of_document_format fmt))
          | None -> "password-protected documents cannot be uploaded"
        in
        Error (Decode_error msg)
    | Wire_attachment.Sniff_forbidden_markup ->
        Error (Decode_error "HTML/SVG markup attachments are not allowed")
    | Wire_attachment.Sniff_unsupported ->
        Error
          (Decode_error
             "unsupported or unrecognized attachment type (expected PNG/JPEG/WebP/GIF/PDF/HWP/HWPX/DOC/DOCX/XLS/XLSX/PPT/PPTX/audio/MIDI/video)")
    | Wire_attachment.Sniff_ok mime ->
        let limit = Wire_attachment.max_upload_bytes_for_mime mime in
        if len > limit then
          Error
            (Decode_error
               (Printf.sprintf "attachment exceeds %d MiB limit (%d bytes)"
                  (limit / (1024 * 1024))
                  len))
        else
          let extra_headers =
            match filename with
            | Some f ->
                let encoded = Wire_attachment.encode_filename_header f in
                if String.equal encoded "" then []
                else [ ("X-Filename", encoded) ]
            | None -> []
          in
          (match
             send_raw ~io ~clock ~timeout_sec ~extra_headers ~content_type:mime
               ~method_:`POST ~body:bytes ep
               ~path:Wire_attachment.attachments_upload_path
           with
           | Error _ as err -> err
           | Ok resp_body ->
               decode_body ~decode:Wire_attachment.decode_upload_response resp_body)

let read_local_file_bounded ~max_bytes path =
  match Unix.stat path with
  | exception Unix.Unix_error (code, _, _) ->
      Error (Printf.sprintf "%s: %s" path (Unix.error_message code))
  | st when st.Unix.st_kind <> Unix.S_REG ->
      Error (Printf.sprintf "%s is not a regular file" path)
  | st when st.Unix.st_size <= 0 ->
      Error (Printf.sprintf "%s is empty" path)
  | st when st.Unix.st_size > max_bytes ->
      Error
        (Printf.sprintf "%s exceeds %d MiB limit (%d bytes)" path
           (max_bytes / (1024 * 1024))
           st.Unix.st_size)
  | st -> (
      match open_in_bin path with
      | exception Sys_error detail -> Error detail
      | ch ->
          Fun.protect
            ~finally:(fun () -> close_in_noerr ch)
            (fun () ->
              match really_input_string ch st.Unix.st_size with
              | bytes -> Ok bytes
              | exception End_of_file -> Error (path ^ ": truncated read")
              | exception Sys_error detail -> Error detail))

let upload_attachment_file ~io ~clock ?(timeout_sec = 30.0) ~path ep =
  match
    read_local_file_bounded ~max_bytes:max_video_attachment_upload_bytes path
  with
  | Error msg -> Error (Decode_error msg)
  | Ok bytes ->
      upload_attachment ~io ~clock ~timeout_sec
        ~filename:(Filename.basename path) ~bytes ep

let get_attachment_bytes ~io ~clock ?(timeout_sec = 20.0)
    ?(max_body_bytes = max_video_attachment_upload_bytes) ep ~path =
  send_raw ~io ~clock ~timeout_sec ~max_body_bytes ~accept_gzip:false
    ~extra_headers:[ ("Accept", "image/png, image/*;q=0.9, */*;q=0.5") ]
    ~method_:`GET ep ~path
