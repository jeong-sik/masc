(* See gemini_context_cache.mli for module rationale. *)

(* Gemini explicit context caching enforces a minimum cached token floor
   (1024-2048 tokens depending on model family); 4096 bytes of JSON/text is a
   conservative lower bound so tiny prefixes stay on implicit caching. *)
let default_min_prefix_bytes = 4096
let default_negative_ttl_s = 300.0
let max_cached_entries = 256
let max_negative_entries = 256
let max_refresh_margin_s = 60.0

type handle =
  { key : string
  ; resource_name : string
  }

type cache_entry =
  { resource_name : string
  ; expires_at_s : float
  }

type negative_entry =
  { neg_expires_at_s : float
  }

type inflight_slot =
  { promise : handle option Eio.Promise.t
  ; resolver : handle option Eio.Promise.u
  ; os_cond : Stdlib.Condition.t
  ; mutable done_ : bool
  ; mutable result : handle option
  ; mutable auth_invalidated : bool
  }

let eio_probe_key : unit Eio.Fiber.key = Eio.Fiber.create_key ()

let in_eio_fiber () =
  match Eio.Fiber.get eio_probe_key with
  | Some () | None -> true
  | exception Effect.Unhandled _ -> false
;;

let cache_mu = Mutex.create ()
let entries : (string, cache_entry) Hashtbl.t = Hashtbl.create 32
let negative_entries : (string, negative_entry) Hashtbl.t = Hashtbl.create 32
let in_flight : (string, inflight_slot) Hashtbl.t = Hashtbl.create 32

let with_cache_lock f = Mutex.protect cache_mu f

let clear_for_tests () =
  with_cache_lock (fun () ->
    Hashtbl.clear entries;
    Hashtbl.clear negative_entries;
    Hashtbl.clear in_flight)
;;

let invalidate (handle : handle) =
  with_cache_lock (fun () ->
    match Hashtbl.find_opt entries handle.key with
    | Some active when String.equal active.resource_name handle.resource_name ->
      Hashtbl.remove entries handle.key
    | Some _ | None -> ())
;;

let explicit_cache_ttl_if_enabled ~(config : Provider_config.t) =
  match config.explicit_context_cache_ttl_s with
  | None -> None
  | Some ttl_s ->
    let caps, _ = Provider_config.resolve_request_capabilities config in
    (match caps.Capabilities.prompt_cache_wire with
     | Capabilities.Gemini_explicit_cached_content -> Some ttl_s
     | Capabilities.No_prompt_cache_wire
     | Capabilities.Openrouter_top_level_cache_control
     | Capabilities.Kimi_prompt_cache_options -> None)
;;

let vertex_target_of_base_url ~base_url =
  let trimmed = Agent_core_strings.trim_trailing_slashes base_url in
  match Vertex_endpoint.parse_base_url trimmed with
  | Error _ -> None
  | Ok (project, location) ->
    let host, region =
      match location with
      | Vertex_endpoint.Global -> "aiplatform.googleapis.com", "global"
      | Vertex_endpoint.Regional r -> r ^ "-aiplatform.googleapis.com", r
    in
    Some (host, project, region)
;;

let cached_contents_url ~base_url =
  match vertex_target_of_base_url ~base_url with
  | Some (host, project, region) ->
    Printf.sprintf
      "https://%s/v1/projects/%s/locations/%s/cachedContents"
      host
      project
      region
  | None -> Agent_core_strings.trim_trailing_slashes base_url ^ "/cachedContents"
;;

let model_resource_name ?base_url model_id =
  let model = Complete_sampling.gemini_model_resource model_id in
  match Option.bind base_url (fun base_url -> vertex_target_of_base_url ~base_url) with
  | Some (_host, project, region) ->
    Printf.sprintf "projects/%s/locations/%s/publishers/google/%s" project region model
  | None -> model
;;

let prefix_components (prefix : Backend_gemini.cacheable_prefix) =
  (match prefix.system_instruction with
   | Some si -> [ "systemInstruction", si ]
   | None -> [])
  @ (match prefix.tools_json with
     | Some tools -> [ "tools", tools ]
     | None -> [])
  @
  match prefix.tool_config_json with
  | Some tc -> [ "toolConfig", tc ]
  | None -> []
;;

let prefix_byte_size (prefix : Backend_gemini.cacheable_prefix) =
  match prefix_components prefix with
  | [] -> 0
  | fields -> String.length (Yojson.Safe.to_string (`Assoc fields))
;;

let canonical_headers hdrs =
  hdrs
  |> List.map (fun (k, v) -> String.lowercase_ascii (String.trim k), v)
  |> List.sort (fun (k1, v1) (k2, v2) ->
    match String.compare k1 k2 with
    | 0 -> String.compare v1 v2
    | c -> c)
  |> List.map (fun (k, v) -> `List [ `String k; `String v ])
;;

let is_ephemeral_request_header ~cache_session_header name =
  let lower = String.lowercase_ascii (String.trim name) in
  match lower with
  | "traceparent" | "tracestate" | "baggage" | "x-request-id" | "x-correlation-id" ->
    true
  | _ ->
    (match cache_session_header with
     | Some session_header ->
       String.equal lower (String.lowercase_ascii (String.trim session_header))
     | None -> false)
;;

let is_bearer_authorization_header (name, value) =
  if String.equal (String.lowercase_ascii (String.trim name)) "authorization"
  then (
    let trimmed = String.lowercase_ascii (String.trim value) in
    String.equal trimmed "bearer"
    || String.starts_with ~prefix:"bearer " trimmed
    || String.starts_with ~prefix:"bearer\t" trimmed)
  else false
;;

let auth_scheme_tag = function
  | Provider_config.Provider_default -> "provider_default"
  | Provider_config.Bearer_token -> "bearer_token"
;;

let credential_source_tag = function
  | Provider_config.Static_credential -> "static"
  | Provider_config.Refreshable_credential _ -> "refreshable"
;;

let provider_identity_tag (config : Provider_config.t) =
  let provider_id = Option.value ~default:"" config.provider_id in
  provider_id
  ^ "\x01"
  ^ auth_scheme_tag config.auth_scheme
  ^ "\x01"
  ^ credential_source_tag config.credential_source
;;

let credential_fingerprint ~(config : Provider_config.t) ~auth_headers =
  (* Rotating OAuth Bearer tokens (Vertex ADC / [Refreshable_credential]) must
     not participate in the cache key — otherwise every ~1h OAuth refresh
     misses the local cache and orphans still-billed Vertex [cachedContents]
     resources. Static API keys (e.g. AI Studio [x-goog-api-key] / static
     [config.api_key]) remain hashed verbatim so distinct accounts stay
     strictly isolated. *)
  let is_ephemeral_bearer =
    match config.credential_source with
    | Provider_config.Refreshable_credential _ -> true
    | Provider_config.Static_credential ->
      Option.is_some (vertex_target_of_base_url ~base_url:config.base_url)
  in
  let auth_material =
    match auth_headers with
    | _ :: _ ->
      if is_ephemeral_bearer
      then (
        let bearer_hdrs, non_bearer_hdrs =
          List.partition is_bearer_authorization_header auth_headers
        in
        let non_bearer_json =
          Yojson.Safe.to_string (`List (canonical_headers non_bearer_hdrs))
        in
        let bearer_marker =
          match bearer_hdrs with
          | [] -> "no-bearer"
          | _ :: _ -> "ephemeral-bearer"
        in
        bearer_marker ^ "\x01" ^ non_bearer_json)
      else Yojson.Safe.to_string (`List (canonical_headers auth_headers))
    | [] ->
      (match config.credential_source with
       | Provider_config.Refreshable_credential _ -> "refreshable-no-headers"
       | Provider_config.Static_credential ->
         if Secret.is_empty config.api_key
         then "no-auth"
         else "api-key:" ^ Secret.header_value config.api_key)
  in
  (* Exclude per-call tracing/correlation/session headers (e.g. W3C
     [traceparent]/[tracestate] injected by [config_with_trace_context]) from
     the cache key so traced turns reuse the cached resource while still
     forwarding those headers on outbound [POST .../cachedContents] calls. *)
  let cache_session_header = Provider_config.cache_session_header config in
  let stable_headers =
    Provider_config.effective_request_headers config
    |> List.filter (fun (k, _) ->
      not (is_ephemeral_request_header ~cache_session_header k))
    |> canonical_headers
    |> fun xs -> Yojson.Safe.to_string (`List xs)
  in
  let endpoint_scope = Agent_core_strings.trim_trailing_slashes config.base_url in
  let identity = provider_identity_tag config in
  Agent_core_sha256.(
    digest_string
      (endpoint_scope
       ^ "\x00"
       ^ identity
       ^ "\x00"
       ^ auth_material
       ^ "\x00"
       ^ stable_headers)
    |> to_hex)
;;

let prefix_key
      ?(auth_headers = [])
      ~(config : Provider_config.t)
      ~(prefix : Backend_gemini.cacheable_prefix)
      ()
  =
  let key_fp = credential_fingerprint ~config ~auth_headers in
  let canonical =
    `Assoc
      ([ "base_url", `String (Agent_core_strings.trim_trailing_slashes config.base_url)
       ; "key_fp", `String key_fp
       ; "model_id", `String (model_resource_name ~base_url:config.base_url config.model_id)
       ]
       @ prefix_components prefix)
    |> Yojson.Safe.to_string
  in
  Agent_core_sha256.hex canonical
;;

let build_create_body ?base_url ~model_id ~ttl_s ~(prefix : Backend_gemini.cacheable_prefix) () =
  let fields =
    [ "model", `String (model_resource_name ?base_url model_id)
    ; "ttl", `String (Printf.sprintf "%ds" ttl_s)
    ]
    @ prefix_components prefix
  in
  Yojson.Safe.to_string (`Assoc fields)
;;

let current_time_s ?clock () =
  match clock with
  | Some c -> Eio.Time.now c
  | None -> Unix.gettimeofday ()
;;

let refresh_margin_s ~ttl_s =
  Float.min max_refresh_margin_s (float_of_int ttl_s *. 0.1)
;;

type lookup_decision =
  | Live_hit of handle
  | Negative_hit
  | Join_inflight of inflight_slot
  | Leader of inflight_slot

let lookup_or_begin_inflight ~key ~now_s ~margin_s =
  with_cache_lock (fun () ->
    let live_hit =
      match Hashtbl.find_opt entries key with
      | Some entry when entry.expires_at_s -. now_s > margin_s ->
        Some { key; resource_name = entry.resource_name }
      | Some _ ->
        Hashtbl.remove entries key;
        None
      | None -> None
    in
    match live_hit with
    | Some handle -> Live_hit handle
    | None ->
      let negative_hit =
        match Hashtbl.find_opt negative_entries key with
        | Some neg when Float.compare now_s neg.neg_expires_at_s < 0 -> true
        | Some _ ->
          Hashtbl.remove negative_entries key;
          false
        | None -> false
      in
      if negative_hit
      then Negative_hit
      else (
        match Hashtbl.find_opt in_flight key with
        | Some slot -> Join_inflight slot
        | None ->
          let promise, resolver = Eio.Promise.create () in
          let slot =
            { promise
            ; resolver
            ; os_cond = Stdlib.Condition.create ()
            ; done_ = false
            ; result = None
            ; auth_invalidated = false
            }
          in
          Hashtbl.replace in_flight key slot;
          Leader slot))
;;

let store_entry ~key ~resource_name ~expires_at_s =
  with_cache_lock (fun () ->
    Hashtbl.remove negative_entries key;
    if (not (Hashtbl.mem entries key)) && Hashtbl.length entries >= max_cached_entries
    then (
      let oldest =
        Hashtbl.fold
          (fun k v acc ->
             match acc with
             | None -> Some (k, v.expires_at_s)
             | Some (_, best_exp) when Float.compare v.expires_at_s best_exp < 0 ->
               Some (k, v.expires_at_s)
             | Some _ -> acc)
          entries
          None
      in
      Option.iter (fun (oldest_key, _) -> Hashtbl.remove entries oldest_key) oldest);
    Hashtbl.replace entries key { resource_name; expires_at_s })
;;

let store_negative_entry ~key ~expires_at_s =
  with_cache_lock (fun () ->
    Hashtbl.remove entries key;
    if (not (Hashtbl.mem negative_entries key))
       && Hashtbl.length negative_entries >= max_negative_entries
    then (
      let oldest =
        Hashtbl.fold
          (fun k v acc ->
             match acc with
             | None -> Some (k, v.neg_expires_at_s)
             | Some (_, best_exp) when Float.compare v.neg_expires_at_s best_exp < 0 ->
               Some (k, v.neg_expires_at_s)
             | Some _ -> acc)
          negative_entries
          None
      in
      Option.iter
        (fun (oldest_key, _) -> Hashtbl.remove negative_entries oldest_key)
        oldest);
    Hashtbl.replace negative_entries key { neg_expires_at_s = expires_at_s })
;;

let evict_live_entry ~key =
  with_cache_lock (fun () -> Hashtbl.remove entries key)
;;

let is_permanent_negative_cache_status status =
  status >= 400
  && status < 500
  && status <> 401
  && status <> 403
  && status <> 408
  && status <> 429
  && status <> 499
;;

let await_inflight
      ?clock
      ?on_auth_invalidated
      ~effective_timeout_s
      (slot : inflight_slot)
  : handle option
  =
  let res, auth_invalidated =
    if in_eio_fiber ()
    then (
      let r =
        match clock, effective_timeout_s with
        | Some c, Some t when Float.is_finite t && Float.compare t 0.0 > 0 ->
          (match Under_deadline.run c t (fun () -> Eio.Promise.await slot.promise) with
           | Ok result -> result
           | Error `Timeout -> None)
        | Some _, Some _ | Some _, None | None, (Some _ | None) ->
          Eio.Promise.await slot.promise
      in
      let invalidated = with_cache_lock (fun () -> slot.auth_invalidated) in
      r, invalidated)
    else
      with_cache_lock (fun () ->
        while not slot.done_ do
          Stdlib.Condition.wait slot.os_cond cache_mu
        done;
        slot.result, slot.auth_invalidated)
  in
  if auth_invalidated then Option.iter (fun cb -> cb ()) on_auth_invalidated;
  res
;;

let parse_created_resource_name body =
  try
    let open Yojson.Safe.Util in
    match
      Json_util.from_string_bounded_exn body |> member "name" |> to_string_option
    with
    | Some name when not (Api_common.string_is_blank name) -> Some (String.trim name)
    | Some _ | None -> None
  with
  | Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None
;;

let describe_http_error = function
  | Http_error.HttpError { code; _ } -> Printf.sprintf "HTTP %d" code
  | Http_error.NetworkError { message; _ } -> "network_error: " ^ message
  | Http_error.Connect_failed { message; _ } -> "connect_failed: " ^ message
  | Http_error.TimeoutError { message; _ } -> "timeout: " ^ message
  | Http_error.AcceptRejected { reason } -> "accept_rejected: " ^ reason
  | Http_error.ProviderTerminal { message; _ } -> "provider_terminal: " ^ message
  | Http_error.ProviderFailure { message; _ } -> "provider_failure: " ^ message
;;

let resolve_or_create
      ~net
      ?clock
      ?timeout_s
      ?connection_cache
      ?(min_prefix_bytes = default_min_prefix_bytes)
      ?(negative_ttl_s = default_negative_ttl_s)
      ?on_auth_invalidated
      ~(config : Provider_config.t)
      ~auth_headers
      ~ttl_s
      ~(prefix : Backend_gemini.cacheable_prefix)
      ()
  =
  if ttl_s <= 0 || prefix_byte_size prefix < min_prefix_bytes
  then None
  else (
    let effective_timeout_s =
      match clock, timeout_s, config.connect_timeout_s with
      | Some _, Some t, _ -> Some t
      | Some _, None, Some t -> Some t
      | Some _, None, None
      | None, (Some _ | None), (Some _ | None) -> None
    in
    let timeout_budget_exhausted =
      match effective_timeout_s with
      | Some t when (not (Float.is_finite t)) || Float.compare t 0.0 <= 0 -> true
      | Some _ | None -> false
    in
    let key = prefix_key ~auth_headers ~config ~prefix () in
    let now_s = current_time_s ?clock () in
    let margin_s = refresh_margin_s ~ttl_s in
    if timeout_budget_exhausted
    then (
      (* Even with zero remaining HTTP budget, a warm local hit still avoids
         network I/O; otherwise skip creation immediately. *)
      with_cache_lock (fun () ->
        match Hashtbl.find_opt entries key with
        | Some entry when entry.expires_at_s -. now_s > margin_s ->
          Some { key; resource_name = entry.resource_name }
        | Some _ | None -> None))
    else (
      match lookup_or_begin_inflight ~key ~now_s ~margin_s with
      | Live_hit hit -> Some hit
      | Negative_hit -> None
      | Join_inflight slot ->
        await_inflight ?clock ?on_auth_invalidated ~effective_timeout_s slot
      | Leader slot ->
        let outcome = ref None in
        let auth_invalidated = ref false in
        let finish () =
          (* Pure synchronous cleanup: safe inside [Fun.protect] even on
             [Eio.Cancel.Cancelled]. Never performs yielding Eio effects. *)
          let should_resolve =
            with_cache_lock (fun () ->
              if slot.done_
              then false
              else (
                (match Hashtbl.find_opt in_flight key with
                 | Some cur when cur == slot -> Hashtbl.remove in_flight key
                 | Some _ | None -> ());
                slot.result <- !outcome;
                slot.auth_invalidated <- !auth_invalidated;
                slot.done_ <- true;
                Stdlib.Condition.broadcast slot.os_cond;
                true))
          in
          if should_resolve
          then ignore (Eio.Promise.try_resolve slot.resolver !outcome : bool)
        in
        let res =
          Fun.protect ~finally:finish (fun () ->
            if not (in_eio_fiber ())
            then (
              Diag.warn
                "gemini_context_cache"
                "skipping explicit cachedContents creation outside Eio context for \
                 model=%s; falling back to implicit caching"
                config.model_id;
              None)
            else (
              let url = cached_contents_url ~base_url:config.base_url in
              let body =
                build_create_body
                  ~base_url:config.base_url
                  ~model_id:config.model_id
                  ~ttl_s
                  ~prefix
                  ()
              in
              let merged_headers =
                Provider_config.effective_request_headers config @ auth_headers
              in
              let has_content_type =
                List.exists
                  (fun (k, _) ->
                     String.equal (String.lowercase_ascii (String.trim k)) "content-type")
                  merged_headers
              in
              let headers =
                if has_content_type
                then merged_headers
                else ("Content-Type", "application/json") :: merged_headers
              in
              let post_result =
                Eio.Switch.run (fun create_sw ->
                  Http_client.post_sync
                    ?cache:connection_cache
                    ?clock
                    ?timeout_s:effective_timeout_s
                    ~sw:create_sw
                    ~net
                    ~url
                    ~headers
                    ~body
                    ())
              in
              let res =
                match post_result with
                | Error err ->
                  Diag.warn
                    "gemini_context_cache"
                    "explicit cachedContents creation failed for model=%s (%s); falling \
                     back to implicit caching"
                    config.model_id
                    (describe_http_error err);
                  None
                | Ok resp ->
                  if Http_client.is_success_status resp.status
                  then (
                    match parse_created_resource_name resp.body with
                    | Some resource_name ->
                      let expires_at_s = current_time_s ?clock () +. float_of_int ttl_s in
                      store_entry ~key ~resource_name ~expires_at_s;
                      Some { key; resource_name }
                    | None ->
                      Diag.warn
                        "gemini_context_cache"
                        "explicit cachedContents HTTP %d response omitted valid resource \
                         name for model=%s; falling back to implicit caching"
                        resp.status
                        config.model_id;
                      None)
                  else (
                    if resp.status = 401
                    then (
                      evict_live_entry ~key;
                      if Provider_config.invalidate_credential config
                      then auth_invalidated := true)
                    else if resp.status = 403
                    then evict_live_entry ~key
                    else if is_permanent_negative_cache_status resp.status
                            && Float.is_finite negative_ttl_s
                            && Float.compare negative_ttl_s 0.0 > 0
                    then
                      store_negative_entry
                        ~key
                        ~expires_at_s:(current_time_s ?clock () +. negative_ttl_s);
                    Diag.warn
                      "gemini_context_cache"
                      "explicit cachedContents HTTP %d for model=%s; falling back to \
                       implicit caching"
                      resp.status
                      config.model_id;
                    None)
              in
              outcome := res;
              res))
        in
        if !auth_invalidated then Option.iter (fun cb -> cb ()) on_auth_invalidated;
        res))
;;

type refusal = Resource_rejected | Field_rejected | Check_resource | Unattributed

(* A repeated discriminator cannot identify the refused resource. Only inspect
   keys used for this decision, without traversing arbitrary metadata. *)
let field name fields =
  match List.filter (fun (k, _) -> String.equal k name) fields with
  | [] -> None
  | [ _, value ] -> Some value
  | _ :: _ :: _ -> Some `Null
;;

let cache_violation = function
  | `Assoc fields ->
    (match field "field" fields with
     | Some (`String path) -> Vendor_error_catalog.is_gemini_cached_content_field path
     | _ -> false)
  | _ -> false
;;

(* google.rpc.ResourceInfo identifies an actual resource. A BadRequest
   identifies request fields instead. Neither a reason substring nor a
   description says which resource this particular request was using. *)
let inspect_details ~code ~(handle : handle) details =
  let rec loop evidence = function
    | [] -> evidence
    | `Assoc fields :: rest ->
      (match field "@type" fields with
       | Some (`String "type.googleapis.com/google.rpc.ResourceInfo") ->
         if (code = 403 || code = 404)
            && field "resourceName" fields = Some (`String handle.resource_name)
            && handle.resource_name <> ""
         then loop Resource_rejected rest
         else Unattributed
       | Some (`String "type.googleapis.com/google.rpc.BadRequest") ->
         (match field "fieldViolations" fields with
          | Some (`List (_ :: _ as violations))
            when code = 400 && List.for_all cache_violation violations ->
            loop Field_rejected rest
          | _ -> Unattributed)
       | Some (`String ("type.googleapis.com/google.rpc.ErrorInfo"
                       | "type.googleapis.com/google.rpc.DebugInfo"
                       | "type.googleapis.com/google.rpc.LocalizedMessage"
                       | "type.googleapis.com/google.rpc.Help"
                       | "type.googleapis.com/google.rpc.RequestInfo")) ->
         loop evidence rest
       | _ -> Unattributed)
    | _ :: _ -> Unattributed
  in
  loop Unattributed details
;;

let inspect_envelope ~code ~handle = function
  | `Assoc fields ->
    let status =
      match field "error" fields with
      | None -> Some fields
      | Some (`Assoc error) -> Some error
      | Some _ -> None
    in
    (match status with
     | None -> Unattributed
     | Some error ->
       let consistent_code =
         match field "code" error with
         | None -> true
         | Some (`Int n) -> n = code || List.mem (code, n) [400, 3; 403, 7; 404, 5]
         | Some _ -> false
       in
       let consistent_status =
         match field "status" error with
         | None -> true
         | Some (`String "INVALID_ARGUMENT") -> code = 400
         | Some (`String "PERMISSION_DENIED") -> code = 403
         | Some (`String "NOT_FOUND") -> code = 404
         | Some _ -> false
       in
       match field "details" error with
       | (None | Some (`List []))
         when consistent_code && consistent_status
              && Option.is_some (field "code" error)
              && Option.is_some (field "status" error) ->
         Check_resource
       | Some (`List details) when consistent_code && consistent_status ->
         inspect_details ~code ~handle details
       | _ -> Unattributed)
  | _ -> Unattributed
;;

let classify_refusal ~handle (err : Http_error.http_error) =
  match err with
  | Http_error.HttpError
      { code = (400 | 403 | 404) as code; body = Http_error.Received body; _ } ->
    let inspect = inspect_envelope ~code ~handle in
    (match Json_util.from_string_bounded body with
     | Error _ | Ok (`List []) -> Unattributed
     | Ok (`List (first :: rest)) ->
       let evidence = inspect first in
       if List.for_all (fun entry -> inspect entry = evidence) rest
       then evidence
       else Unattributed
     | Ok item -> inspect item)
  | Http_error.HttpError
      { code = _
      ; body =
          ( Http_error.Received _ | Http_error.Received_not_json _
          | Http_error.Not_received_in_window )
      ; retry_after_header = _
      }
  | Http_error.NetworkError _
  | Http_error.Connect_failed _
  | Http_error.TimeoutError _
  | Http_error.AcceptRejected _
  | Http_error.ProviderTerminal _
  | Http_error.ProviderFailure _ -> Unattributed
;;

let lookup_url ~base_url (handle : handle) =
  let valid_id = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' -> true
    | _ -> false
  in
  let numeric s =
    s <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) s
  in
  let url id =
    if id <> "" && String.for_all valid_id id
    then Some (cached_contents_url ~base_url ^ "/" ^ id)
    else None
  in
  (* A Vertex creation request can name a project by ID while the response
     names it by number. Always use the caller's configured collection. *)
  match vertex_target_of_base_url ~base_url, String.split_on_char '/' handle.resource_name with
  | None, [ "cachedContents"; id ] -> url id
  | Some (_, project, region),
    [ "projects"; returned; "locations"; location; "cachedContents"; id ]
    when String.equal location region
         && (String.equal returned project || (not (numeric project) && numeric returned)) ->
    url id
  | _ -> None
;;

let expired_metadata ?clock ~(handle : handle) body =
  match Json_util.from_string_bounded body with
  | Ok (`Assoc data) when field "name" data = Some (`String handle.resource_name) ->
    (match field "expireTime" data with
     | Some (`String value) ->
       (match Ptime.of_rfc3339 value with
        | Ok (expiry, Some _, _) ->
          Float.compare (Ptime.to_float_s expiry) (current_time_s ?clock ()) <= 0
        | Error _ | Ok (_, None, _) -> false)
     | _ -> false)
  | Ok _ | Error _ -> false
;;

let confirm_refusal
      ~net ?clock ?timeout_s ?connection_cache
      ~(config : Provider_config.t) ~auth_headers handle
  =
  match lookup_url ~base_url:config.base_url handle with
  | None -> false
  | Some url ->
    let headers = Provider_config.effective_request_headers config @ auth_headers in
    let result =
      Eio.Switch.run (fun sw ->
        Http_client.get_sync ?cache:connection_cache ?clock ?timeout_s
          ~sw ~net ~url ~headers ())
    in
    match result with
    | Ok { status = 200; body; _ } -> expired_metadata ?clock ~handle body
    | Ok { status = (403 | 404) as code; body; retry_after_header; _ } ->
      let error =
        Http_error.HttpError { code; body = Http_error.Received body; retry_after_header }
      in
      (match classify_refusal ~handle error with
       | Resource_rejected | Check_resource -> true
       | Field_rejected | Unattributed -> false)
    | Error _ | Ok _ -> false
;;
