(** Lightweight provider configuration for standalone LLM calls.
    @since 0.46.0 *)

(** Re-exported from {!Provider_kind} so existing callers
    ([Provider_config.Anthropic], [Provider_config.string_of_provider_kind],
    …) keep working. The underlying type now lives in {!Provider_kind} so it
    can be shared with {!Types} without creating a module dependency cycle. *)
type provider_kind = Provider_kind.t =
  | Anthropic
  | Kimi
  | OpenAI_compat
  | Ollama
  | Gemini
  | Glm

(** Authentication is independent of the inference wire. Vertex uses the
    Gemini codec with OAuth bearer tokens; Gemini Developer API uses its key. *)
type auth_scheme = Provider_default | Bearer_token

module Admission_account = struct
  type t = string [@@deriving show, eq]

  let of_string name =
    if String.length name = 0
       || not (String.equal (String.trim name) name)
       || String.exists (fun c -> Char.code c < 32 || Char.code c = 127) name
    then Error "use a nonempty account name without surrounding whitespace or control characters"
    else Ok name
  ;;

  let to_string name = name
end

type credential_refresh_error = Credential_unavailable | Invalid_credential_response
type credential_source =
  | Static_credential
  | Refreshable_credential of (unit -> (Secret.t, credential_refresh_error) result)

type credential_refresh_fn = unit -> (Secret.t, credential_refresh_error) result

(* Weak ephemeron registry mapping refresh closures to optional invalidators.
   Each entry pairs a 1-slot [Weak.t] (to detect GC'd keys via [Weak.check] and
   unlink dead nodes so memory and scan time stay O(live)) with an
   [Ephemeron.K1.t] (so the invalidator callback is retained only while its
   closure key is reachable). [invalidators_mu] only protects list accesses and
   is never held across user invalidator callbacks or Eio yields. *)
type invalidator_entry =
  { key_weak : credential_refresh_fn Weak.t
  ; eph : (credential_refresh_fn, unit -> unit) Ephemeron.K1.t
  }

let invalidators_mu = Stdlib.Mutex.create ()
let invalidators : invalidator_entry list ref = ref []

let prune_dead_invalidators entries =
  List.filter (fun entry -> Weak.check entry.key_weak 0) entries
;;

let make_refreshable_credential ?invalidate refresh =
  match invalidate with
  | None -> Refreshable_credential refresh
  | Some on_invalidate ->
    (* Allocate a distinct closure so physical identity uniquely identifies
       this credential source instance even when callers reuse a top-level fn. *)
    let refresh_fn () = refresh () in
    let key_weak = Weak.create 1 in
    Weak.set key_weak 0 (Some refresh_fn);
    let eph = Ephemeron.K1.make refresh_fn on_invalidate in
    let entry = { key_weak; eph } in
    Stdlib.Mutex.protect invalidators_mu (fun () ->
      invalidators := entry :: prune_dead_invalidators !invalidators);
    Refreshable_credential refresh_fn
;;

let find_credential_invalidator (refresh_fn : credential_refresh_fn) =
  Stdlib.Mutex.protect invalidators_mu (fun () ->
    let rec scan acc found = function
      | [] ->
        invalidators := List.rev acc;
        found
      | entry :: rest ->
        if not (Weak.check entry.key_weak 0)
        then scan acc found rest
        else (
          let found =
            match found with
            | Some _ -> found
            | None -> Ephemeron.K1.query entry.eph refresh_fn
          in
          scan (entry :: acc) found rest)
    in
    scan [] None !invalidators)
;;

let%test "make_refreshable_credential prunes GC-reclaimed invalidators" =
  let allocate_ephemeral () =
    for _ = 1 to 200 do
      ignore
        (make_refreshable_credential
           ~invalidate:(fun () -> ())
           (fun () -> Error Credential_unavailable)
         : credential_source)
    done
  in
  allocate_ephemeral ();
  Gc.full_major ();
  Gc.full_major ();
  (* Trigger pruning via a lookup against a fresh non-registered closure. *)
  let live_count =
    ignore
      (find_credential_invalidator (fun () -> Error Credential_unavailable)
       : (unit -> unit) option);
    Stdlib.Mutex.protect invalidators_mu (fun () -> List.length !invalidators)
  in
  live_count = 0
;;

type provider_authentication = No_auth | Api_key | Setup_token

type provider_identity =
  { authentication : provider_authentication
  ; credential_scope : string option
  }

type request_policy_snapshot =
  { snapshot_kind : provider_kind
  ; snapshot_provider_id : string option
  ; snapshot_model_id : string
  ; policy : Capabilities.request_policy
  ; provider_identity : provider_identity option
  }

type prompt_cache_retention =
  | Prompt_cache_in_memory
  | Prompt_cache_24h

let prompt_cache_retention_to_string = function
  | Prompt_cache_in_memory -> "in_memory"
  | Prompt_cache_24h -> "24h"
;;

let prompt_cache_retention_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "in_memory" -> Some Prompt_cache_in_memory
  | "24h" -> Some Prompt_cache_24h
  | _ -> None
;;

type responses_truncation =
  | Truncation_auto
  | Truncation_disabled

let responses_truncation_to_string = function
  | Truncation_auto -> "auto"
  | Truncation_disabled -> "disabled"
;;

let responses_truncation_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "auto" -> Some Truncation_auto
  | "disabled" -> Some Truncation_disabled
  | _ -> None
;;

type image_generation_options =
  { aspect_ratio : string option
  ; size : string option
  ; quality : string option
  ; count : int option
  }
[@@deriving show, eq]

let default_image_generation_options =
  { aspect_ratio = None
  ; size = None
  ; quality = None
  ; count = None
  }
;;

let unsupported_image_generation_options
      ~(contract : Capabilities.image_output_contract)
      (opts : image_generation_options)
  =
  let has_str = function
    | Some s -> not (Api_common.string_is_blank s)
    | None -> false
  in
  let has_multi_count =
    match opts.count with
    | Some n when n > 1 -> true
    | Some _ | None -> false
  in
  let add cond name acc = if cond then name :: acc else acc in
  let unsupported_rev =
    match contract with
    | Capabilities.In_turn_gemini_modalities ->
      [] |> add (has_str opts.quality) "quality"
    | Capabilities.In_turn_openai_responses_tool ->
      []
      |> add (has_str opts.aspect_ratio) "aspect_ratio"
      |> add has_multi_count "count"
    | Capabilities.In_turn_openai_chat_modalities ->
      []
      |> add (has_str opts.quality) "quality"
      |> add has_multi_count "count"
    | Capabilities.Endpoint_images_api Capabilities.Openai_images_v1 ->
      [] |> add (has_str opts.aspect_ratio) "aspect_ratio"
    | Capabilities.Endpoint_images_api Capabilities.Zai_images_v4 ->
      []
      |> add (has_str opts.aspect_ratio) "aspect_ratio"
      |> add has_multi_count "count"
    | Capabilities.Endpoint_images_api Capabilities.Xai_images_v1 ->
      [] |> add (has_str opts.size) "size" |> add (has_str opts.quality) "quality"
    | Capabilities.Endpoint_images_api Capabilities.Gemini_imagen_predict ->
      [] |> add (has_str opts.quality) "quality"
    | Capabilities.In_turn_codex_item
    | Capabilities.In_turn_acp_chunk
    | Capabilities.No_image_output ->
      []
      |> add (has_str opts.aspect_ratio) "aspect_ratio"
      |> add (has_str opts.size) "size"
      |> add (has_str opts.quality) "quality"
      |> add has_multi_count "count"
  in
  List.rev unsupported_rev
;;

type t =
  { kind : provider_kind
  ; provider_id : string option
  ; model_id : string
  ; base_url : string
  ; credential_source : credential_source
  ; auth_scheme : auth_scheme
  ; api_key : Secret.t
  ; headers : (string * string) list
  ; request_path : string
  ; max_tokens : int option
  ; max_context : int option
  ; temperature : float option
  ; top_p : float option
  ; top_k : int option
  ; min_p : float option
  (* Ollama's own repetition samplers. A model that falls into an R1-style
     loop -- re-evaluating its own reasoning without ever answering -- is
     caught by penalising verbatim repetition over a window, and the provider
     supports both knobs natively. Without them the loop had nothing in the
     request that could end it. *)
  ; repeat_penalty : float option
  ; repeat_last_n : int option
  ; system_prompt : string option
  ; enable_thinking : bool option
  ; preserve_thinking : bool option
  ; reasoning_effort : Reasoning_effort.t option
  ; reasoning_uncontrolled : bool
    (* Declared intent to send no thinking control at all and ride whatever
       the provider does on its own. Only a wire that enables reasoning by
       itself asks for this: there, silence and this declaration produce the
       same request, and the difference between them is whether anybody meant
       it. *)
  ; tool_stream : bool
  ; tool_choice : Types.tool_choice option
  ; disable_parallel_tool_use : bool
  ; response_format : Types.response_format
  ; output_media : image_generation_options option
  ; cache_system_prompt : bool
  ; system_prompt_cache_prefix : string option
  ; cache_extended_ttl : bool
  ; prompt_cache_retention : prompt_cache_retention option
  ; store : bool option
  ; truncation : responses_truncation option
  ; explicit_context_cache_ttl_s : int option
  ; cache_session_key : string option
  ; provider_only : string list
  ; provider_ignore : string list
  ; model_capabilities_override : Capabilities.capabilities option
  ; model_anthropic_thinking_control_override : Capabilities.anthropic_thinking_control option
  ; request_policy_snapshot : request_policy_snapshot option
  ; keep_alive : string option
  ; return_progress : bool
  ; internal_model_rotation_count : int option
  ; num_ctx : int option
  ; seed : int option
  ; previous_response_id : string option
  ; connect_timeout_s : float option
  ; max_concurrent_requests : int option
  ; admission_account : Admission_account.t option
  ; generation_authority : Generation_dispatch.authority option
  ; admission_priority_run_limit : int option
  ; admission_class : Admission_class.t
  }

let make
      ~kind
      ~model_id
      ~base_url
      ?provider_id
      ?(credential_source = Static_credential)
      ?(auth_scheme = Provider_default)
      ?(api_key = "")
      ?(headers = [ "Content-Type", "application/json" ])
      ?request_path
      ?max_tokens
      ?max_context
      ?temperature
      ?top_p
      ?top_k
      ?min_p
      ?repeat_penalty
      ?repeat_last_n
      ?system_prompt
      ?enable_thinking
      ?preserve_thinking
      ?reasoning_effort
      ?(reasoning_uncontrolled = false)
      ?(tool_stream = false)
      ?tool_choice
      ?(disable_parallel_tool_use = false)
      ?(response_format = Types.Off)
      ?output_media
      ?(cache_system_prompt = false)
      ?system_prompt_cache_prefix
      ?(cache_extended_ttl = false)
      ?prompt_cache_retention
      ?store
      ?truncation
      ?explicit_context_cache_ttl_s
      ?cache_session_key
      ?(provider_only = [])
      ?(provider_ignore = [])
      ?model_capabilities_override
      ?model_anthropic_thinking_control_override
      ?keep_alive
      ?(return_progress = false)
      ?internal_model_rotation_count
      ?num_ctx
      ?seed
      ?previous_response_id
      ?connect_timeout_s
      ?max_concurrent_requests
      ?admission_account
      ?generation_authority
      ?admission_priority_run_limit
      ?(admission_class = Admission_class.Standard)
      ()
  =
  let request_path =
    match request_path with
    | Some p -> p
    | None -> Provider_kind.request_path_default kind
  in
  let provider_id =
    Option.map
      (fun raw ->
         let trimmed = String.trim raw in
         if trimmed = ""
         then invalid_arg "Provider_config.make: provider_id must not be empty"
         else if raw <> trimmed
         then
           invalid_arg
             "Provider_config.make: provider_id must not have leading or trailing \
              whitespace"
         else String.lowercase_ascii raw)
      provider_id
  in
  { kind
  ; provider_id
  ; model_id
  ; base_url
  ; credential_source
  ; auth_scheme
  ; api_key = Secret.of_string api_key
  ; headers
  ; request_path
  ; max_tokens
  ; max_context
  ; temperature
  ; top_p
  ; top_k
  ; min_p
  ; repeat_penalty
  ; repeat_last_n
  ; system_prompt
  ; enable_thinking
  ; preserve_thinking
  ; reasoning_effort
  ; reasoning_uncontrolled
  ; tool_stream
  ; tool_choice
  ; disable_parallel_tool_use
  ; response_format
  ; output_media
  ; cache_system_prompt
  ; system_prompt_cache_prefix
  ; cache_extended_ttl
  ; prompt_cache_retention
  ; store
  ; truncation
  ; explicit_context_cache_ttl_s
  ; cache_session_key
  ; provider_only
  ; provider_ignore
  ; model_capabilities_override
  ; model_anthropic_thinking_control_override
  ; request_policy_snapshot = None
  ; keep_alive
  ; return_progress
  ; internal_model_rotation_count
  ; num_ctx
  ; seed
  ; previous_response_id
  ; connect_timeout_s
  ; max_concurrent_requests
  ; admission_account
  ; generation_authority
  ; admission_priority_run_limit
  ; admission_class
  }
;;

(** Helpers for [provider_kind]. Implementations live in {!Provider_kind};
    these re-exports keep the call-site [Provider_config.*] namespace
    unchanged while the underlying type is hoisted to a shared module. *)
let string_of_provider_kind = Provider_kind.to_string

let provider_kind_of_string = Provider_kind.of_string
let all_provider_kinds = Provider_kind.all
let pp_provider_kind = Provider_kind.pp
let show_provider_kind = Provider_kind.show
let provider_kind_to_yojson = Provider_kind.to_yojson
let provider_kind_of_yojson = Provider_kind.of_yojson

let capability_provider_label (config : t) =
  Option.value config.provider_id ~default:(Provider_kind.to_string config.kind)
;;

let matching_request_policy (config : t) =
  match config.request_policy_snapshot with
  | Some snapshot
    when snapshot.snapshot_kind = config.kind
         && snapshot.snapshot_provider_id = config.provider_id
         && String.equal snapshot.snapshot_model_id config.model_id -> Some snapshot.policy
  | Some _ | None -> None
;;

let provider_reference (config : t) =
  match config.provider_id with
  | Some id -> Model_catalog.Declared_provider id
  | None -> Model_catalog.Anonymous_wire config.kind
;;

let resolve_request_policy (config : t) =
  Capabilities.resolve_request_policy ~wire:config.kind
    ~provider:(provider_reference config) ~model_id:config.model_id
;;

let selected_provider_identity (config : t) =
  match config.request_policy_snapshot with
  | Some snapshot
    when snapshot.snapshot_kind = config.kind
         && snapshot.snapshot_provider_id = config.provider_id -> snapshot.provider_identity
  | Some _ | None -> None
;;

let with_request_policy policy (config : t) =
  { config with request_policy_snapshot = Some
      { snapshot_kind=config.kind;snapshot_provider_id=config.provider_id
      ; snapshot_model_id=config.model_id;policy
      ; provider_identity=selected_provider_identity config } }
;;

let with_binding_policy ~authentication ~credential_scope policy (config : t) =
  match config.provider_id with
  | None -> invalid_arg "Provider_config.with_binding_policy requires a selected provider id"
  | Some _ ->
    { config with request_policy_snapshot = Some
        { snapshot_kind=config.kind;snapshot_provider_id=config.provider_id
        ; snapshot_model_id=config.model_id;policy
        ; provider_identity=Some {authentication;credential_scope} } }
;;

let freeze_for_request (config : t) =
  match matching_request_policy config with
  | Some _ -> config
  | None ->
    let policy = resolve_request_policy config in
    with_request_policy policy config
;;

(* [Backend_anthropic.build_request] writes every breakpoint's [ttl] from
   [cache_extended_ttl], so the writes a response reports were made at this
   lifetime. *)
let cache_write_lifetime (config : t) : Types.cache_write_lifetime =
  match config.cache_extended_ttl with
  | true -> Types.One_hour
  | false -> Types.Provider_default
;;

let cache_session_wire (config : t) : Capabilities.cache_session_wire =
  let policy =
    match matching_request_policy config with
    | Some policy -> policy
    | None -> resolve_request_policy config
  in
  Capabilities.request_policy_cache_session_wire policy
;;

(* OpenRouter enforces a hard maxLength of 256 characters on [session_id]
   (400 Bad Request above it); checking UTF-8 byte length <= 256 is a strict
   upper bound for both character and byte counts. *)
let max_cache_session_key_bytes = 256

let validated_cache_session_key (config : t) : string option =
  match config.cache_session_key with
  | None -> None
  | Some raw ->
    let trimmed = String.trim raw in
    if trimmed = "" || String.length trimmed > max_cache_session_key_bytes
    then None
    else Some trimmed
;;

let cache_session_header (config : t) : string option =
  let policy =
    match matching_request_policy config with
    | Some policy -> policy
    | None -> resolve_request_policy config
  in
  Capabilities.request_policy_cache_session_header policy
;;

(* Strict HTTP header-value guard: reject CR/LF, spaces, tabs, control chars,
   and non-ASCII bytes (visible ASCII [0x21..0x7e] only, <= 256 bytes). *)
let validated_cache_session_header_value (config : t) : string option =
  match validated_cache_session_key config with
  | None -> None
  | Some key ->
    let len = String.length key in
    let rec all_visible_ascii i =
      if i >= len
      then true
      else (
        let code = Char.code key.[i] in
        code >= 0x21 && code <= 0x7e && all_visible_ascii (i + 1))
    in
    if all_visible_ascii 0 then Some key else None
;;

let effective_request_headers (config : t) : (string * string) list =
  match cache_session_header config, validated_cache_session_header_value config with
  | Some header_name, Some value ->
    let target = String.lowercase_ascii header_name in
    let filtered =
      List.filter
        (fun (k, _) -> not (String.equal (String.lowercase_ascii k) target))
        config.headers
    in
    (target, value) :: filtered
  | Some _, None | None, (Some _ | None) -> config.headers
;;

let supports_provider_routing_filter (config : t) : bool =
  let policy =
    match matching_request_policy config with
    | Some policy -> policy
    | None -> resolve_request_policy config
  in
  Capabilities.request_policy_supports_provider_routing_filter policy
;;

let pricing_source (config : t) =
  let policy = match matching_request_policy config with
    | Some policy -> policy
    | None -> resolve_request_policy config in
  Pricing.with_cache_writes (cache_write_lifetime config)
    (Capabilities.request_policy_pricing_source policy)
;;

let request_path_targets_responses_api request_path =
  let lower = String.lowercase_ascii (String.trim request_path) in
  let path =
    match String.index_opt lower '?' with
    | Some i -> String.sub lower 0 i
    | None -> lower
  in
  String.equal path "/v1/responses" || String.equal path "/responses"
;;

let supports_shared_generation_dispatch ~kind ~request_path =
  match kind with
  | Ollama -> true
  | OpenAI_compat -> request_path_targets_responses_api request_path
  | Anthropic | Kimi | Gemini | Glm -> false
;;

let http_supports_initial_system ~kind ~request_path =
  match kind with
  | Glm | Ollama -> true
  | OpenAI_compat -> not (request_path_targets_responses_api request_path)
  | Anthropic | Kimi | Gemini -> false
;;

let request_policy_for_http ~kind ~request_path policy =
  Capabilities.project_request_control_replay
    ~supports_initial_system:(http_supports_initial_system ~kind ~request_path)
    policy
;;

let capabilities_for_config_model (config : t) =
  match config.model_capabilities_override with
  | Some caps -> Some caps
  | None ->
    let policy = match matching_request_policy config with
      | Some policy -> policy
      | None -> resolve_request_policy config
    in
    request_policy_for_http ~kind:config.kind ~request_path:config.request_path policy
    |> Capabilities.request_policy_capabilities
;;

let supports_deferred_tool_loading (config : t) =
  match config.kind with
  | Anthropic ->
    (match capabilities_for_config_model config with
     | Some capabilities -> capabilities.Capabilities.supports_deferred_tool_loading
     | None -> false)
  | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> false
;;

let anthropic_thinking_control (config : t) =
  match config.kind with
  | Anthropic ->
    (match config.model_anthropic_thinking_control_override with
     | Some _ as declared -> declared
     | None ->
       (match matching_request_policy config with
        | Some policy -> Capabilities.request_policy_anthropic_thinking_control policy
        | None ->
          resolve_request_policy config
          |> Capabilities.request_policy_anthropic_thinking_control))
  | Kimi | OpenAI_compat | Ollama | Gemini | Glm -> None
;;

let context_window (config : t) =
  match config.max_context with
  | Some _ as explicit -> explicit
  | None ->
    Option.bind (capabilities_for_config_model config) (fun capabilities ->
      capabilities.Capabilities.max_context_tokens)
;;

(** Compute auth headers from a provider kind and secret. This is the core
    implementation shared by {!auth_headers_for_config} and
    {!auth_headers_for_kind_and_key}; it avoids constructing a dummy
    [Provider_config.t] when only kind and key are available. *)
let auth_headers_for_kind_and_secret ~(kind : provider_kind) ~(api_key : Secret.t)
  : (string * string) list
  =
  if Secret.is_empty api_key
  then []
  else (
    match kind with
    | Anthropic | Kimi -> [ "x-api-key", Secret.header_value api_key ]
    | Gemini -> [ "x-goog-api-key", Secret.header_value api_key ]
    | OpenAI_compat | Ollama | Glm ->
      [ "Authorization", "Bearer " ^ Secret.header_value api_key ])
;;

(** Place one secret according to the scheme: [Provider_default] uses the
    kind's own header, [Bearer_token] always uses [Authorization]. Shared by
    {!auth_headers_for_config} and {!auth_headers_for}. *)
let auth_headers_for_scheme ~(kind : provider_kind) ~(auth_scheme : auth_scheme)
  (secret : Secret.t) : (string * string) list
  =
  match auth_scheme with
  | Provider_default -> auth_headers_for_kind_and_secret ~kind ~api_key:secret
  | Bearer_token ->
    if Secret.is_empty secret then []
    else [ "Authorization", "Bearer " ^ Secret.header_value secret ]
;;

(** Return only the auth-specific headers for a config.
    Callers merge this into [config.headers] at HTTP request time so that
    [Provider_config.t.headers] never carries sensitive tokens like API keys.
    Gemini keys are sent in the [x-goog-api-key] header and are never placed
    in the URL query string. *)
let auth_headers_for_config (config : t) : (string * string) list =
  auth_headers_for_scheme ~kind:config.kind ~auth_scheme:config.auth_scheme config.api_key
;;

(** Same as {!auth_headers_for_config} but takes the provider kind and raw key
    as separate arguments, so a caller does not need to construct a full
    [Provider_config.t] just to compute auth headers. *)
let auth_headers_for_kind_and_key ~(kind : provider_kind) ~(api_key : string)
  : (string * string) list
  =
  auth_headers_for_kind_and_secret ~kind ~api_key:(Secret.of_string api_key)
;;

(** Resolve auth headers from the authentication fields of a config.
    [api_key] is the static secret and is consulted only for
    [Static_credential]; a [Refreshable_credential] supplies its own token. *)
let auth_headers_for ~(kind : provider_kind) ~(auth_scheme : auth_scheme)
  ~(api_key : Secret.t) ~(credential_source : credential_source)
  : ((string * string) list, string) result
  =
  match credential_source with
  | Static_credential -> Ok (auth_headers_for_scheme ~kind ~auth_scheme api_key)
  | Refreshable_credential refresh ->
    (match refresh () with
     | Error Credential_unavailable -> Error "Provider credential refresh is unavailable"
     | Error Invalid_credential_response -> Error "Provider credential refresh returned an invalid response"
     | Ok token when Secret.is_empty token -> Error "Provider credential refresh returned an empty token"
     | Ok token -> Ok (auth_headers_for_scheme ~kind ~auth_scheme token))
;;

type reasoning_effort = Reasoning_effort.t =
  | None_
  | Minimal
  | Low
  | Medium
  | High
  | XHigh
  | Max
  | Ultra
let reasoning_effort_to_string = Reasoning_effort.to_string
let reasoning_effort_of_string = Reasoning_effort.of_string

type tool_choice_request_rejection =
  | Unsupported_named_tool_choice of
      { provider_kind : provider_kind
      ; model_id : string
      ; tool_name : string
      }
  | Unsupported_required_tool_choice of
      { provider_kind : provider_kind
      ; model_id : string
      }
  | Unsupported_named_tool_choice_with_thinking of
      { provider_kind : provider_kind
      ; model_id : string
      ; tool_name : string
      }
  | Unsupported_required_tool_choice_with_thinking of
      { provider_kind : provider_kind
      ; model_id : string
      }

let tool_choice_request_rejection_to_message = function
  | Unsupported_named_tool_choice { provider_kind; model_id; tool_name } ->
    Printf.sprintf
      "%s model %S does not support named forced tool_choice %S; use auto/none or remove \
       tool_choice"
      (string_of_provider_kind provider_kind)
      model_id
      tool_name
  | Unsupported_required_tool_choice { provider_kind; model_id } ->
    Printf.sprintf
      "%s model %S does not support required forced tool_choice; use auto/none or remove \
       tool_choice"
      (string_of_provider_kind provider_kind)
      model_id
  | Unsupported_named_tool_choice_with_thinking { provider_kind; model_id; tool_name } ->
    Printf.sprintf
      "%s model %S does not support named forced tool_choice %S when thinking is \
       enabled; use auto/none or disable thinking"
      (string_of_provider_kind provider_kind)
      model_id
      tool_name
  | Unsupported_required_tool_choice_with_thinking { provider_kind; model_id } ->
    Printf.sprintf
      "%s model %S does not support required forced tool_choice when thinking is \
       enabled; use auto/none or disable thinking"
      (string_of_provider_kind provider_kind)
      model_id
;;

type capability_source = Model_capability | Provider_default_capability

let resolve_request_capabilities (config : t) =
  match capabilities_for_config_model config with
  | Some caps -> caps, Model_capability
  | None ->
    (* These native wires keep protocol features, but absent model policy
       does not declare support for forced tool choice. Admission and runtime
       projection use the same restricted record. *)
    let without_forced_tool_choice (caps : Capabilities.capabilities) =
      { caps with supports_tool_choice = false
                ; supports_required_tool_choice = false
                ; supports_named_tool_choice = false }
    in
    let caps = match config.kind with
      | Glm -> Capabilities.glm_capabilities
      | Anthropic -> without_forced_tool_choice Capabilities.anthropic_capabilities
      | Kimi -> without_forced_tool_choice Capabilities.kimi_capabilities
      | Ollama -> without_forced_tool_choice Capabilities.ollama_capabilities
      | Gemini -> without_forced_tool_choice Capabilities.gemini_capabilities
      | OpenAI_compat ->
        (match config.provider_id with
         | None -> Capabilities.openai_compat_chat_capabilities
         | Some _ -> Capabilities.default_capabilities) in
    caps, Provider_default_capability
;;

let request_capabilities_for_config config = fst (resolve_request_capabilities config)
;;

let validate_tool_choice_request_with_capabilities
      ~provider_kind
      ~model_id
      ~tool_choice
      caps
  =
  match tool_choice with
  | Some Types.Any
    when (not caps.Capabilities.supports_tool_choice)
         || not caps.Capabilities.supports_required_tool_choice ->
    Error (Unsupported_required_tool_choice { provider_kind; model_id })
  | Some (Types.Tool tool_name)
    when (not caps.Capabilities.supports_tool_choice)
         || not caps.Capabilities.supports_named_tool_choice ->
    Error (Unsupported_named_tool_choice { provider_kind; model_id; tool_name })
  | Some (Types.Tool _) -> Ok ()
  | Some (Types.Auto | Types.Any | Types.None_) | None -> Ok ()
;;

let validate_anthropic_thinking_tool_choice (config : t) =
  match config.kind, config.enable_thinking, config.tool_choice with
  | Anthropic, Some true, Some Types.Any ->
    Error
      (Unsupported_required_tool_choice_with_thinking
         { provider_kind = config.kind; model_id = config.model_id })
  | Anthropic, Some true, Some (Types.Tool tool_name) ->
    Error
      (Unsupported_named_tool_choice_with_thinking
         { provider_kind = config.kind; model_id = config.model_id; tool_name })
  | ( Anthropic
    , (None | Some false)
    , (None | Some (Types.Auto | Types.Any | Types.Tool _ | Types.None_)) )
  | Anthropic, Some true, (None | Some (Types.Auto | Types.None_))
  | (Kimi | OpenAI_compat | Ollama | Gemini | Glm), _, _ -> Ok ()
;;

let validate_tool_choice_request_typed (config : t) =
  match validate_anthropic_thinking_tool_choice config with
  | Error _ as error -> error
  | Ok () ->
    let caps = request_capabilities_for_config config in
    validate_tool_choice_request_with_capabilities
      ~provider_kind:config.kind
      ~model_id:config.model_id
      ~tool_choice:config.tool_choice
      caps
;;

let validate_tool_choice_request config =
  Result.map_error
    tool_choice_request_rejection_to_message
    (validate_tool_choice_request_typed config)
;;

type reasoning_effort_request_rejection =
  | Unsupported_reasoning_effort of
      { provider_kind : provider_kind
      ; model_id : string
      ; effort : reasoning_effort
      ; accepted : reasoning_effort list
      }
  | Undeclared_reasoning_effort_capability of
      { provider_kind : provider_kind
      ; model_id : string
      ; effort : reasoning_effort
      }
  | Explicit_disable_outside_ladder of
      { provider_kind : provider_kind
      ; model_id : string
      ; accepted : reasoning_effort list option
      }
  | Reasoning_undeclared_on_auto_enabling_wire of
      { provider_kind : provider_kind
      ; model_id : string
      }

let reasoning_effort_list_to_message values =
  values |> List.map reasoning_effort_to_string |> String.concat "/"
;;

let reasoning_effort_request_rejection_to_message = function
  | Unsupported_reasoning_effort { provider_kind; model_id; effort; accepted } ->
    if accepted = []
    then
      Printf.sprintf
        "%s model %S does not accept categorical reasoning effort"
        (string_of_provider_kind provider_kind)
        model_id
    else
      Printf.sprintf
        "%s model %S does not accept reasoning effort %S; accepted values: %s"
        (string_of_provider_kind provider_kind)
        model_id
        (reasoning_effort_to_string effort)
        (reasoning_effort_list_to_message accepted)
  | Undeclared_reasoning_effort_capability { provider_kind; model_id; effort } ->
    Printf.sprintf
      "%s model %S has no declared categorical reasoning-effort contract; cannot send %S"
      (string_of_provider_kind provider_kind)
      model_id
      (reasoning_effort_to_string effort)
  | Explicit_disable_outside_ladder { provider_kind; model_id; accepted } ->
    Printf.sprintf
      "%s model %S cannot carry enable_thinking=false: its wire has no thinking toggle \
       other than reasoning_effort, and the off value %S is %s. Declare \
       accepted_reasoning_efforts including %S on the model's capability row, or route \
       to a model whose wire can disable thinking"
      (string_of_provider_kind provider_kind)
      model_id
      (reasoning_effort_to_string Reasoning_effort.None_)
      (match accepted with
       | Some accepted ->
         Printf.sprintf
           "not in its accepted set %s"
           (reasoning_effort_list_to_message accepted)
       | None -> "not declared in any accepted set")
      (reasoning_effort_to_string Reasoning_effort.None_)
  | Reasoning_undeclared_on_auto_enabling_wire { provider_kind; model_id } ->
    Printf.sprintf
      "%s model %S says nothing about reasoning, and this wire turns reasoning \
       on when the request carries no control: the model would reason on every \
       turn while the configuration reads as silent on it. Declare a reasoning \
       effort for this model (%S keeps it off), or declare that this lane rides \
       the provider's own default on purpose"
      (string_of_provider_kind provider_kind)
      model_id
      (reasoning_effort_to_string Reasoning_effort.None_)
;;

(* The effort the request will carry, once the thinking toggle is applied.
   [Reasoning_dialect.request_control_fields] performs the same substitution
   when it renders the body; validating [config.reasoning_effort] alone would
   admit a request whose wire value the ladder never saw. *)
let wire_reasoning_effort (config : t) ~(caps : Capabilities.capabilities) =
  match caps.Capabilities.thinking_control_format with
  | Capabilities.Reasoning_effort
  | Capabilities.Reasoning_effort_default_on ->
    Reasoning_effort.under_explicit_toggle
      ~enable_thinking:config.enable_thinking
      config.reasoning_effort
  | Capabilities.No_thinking_control
  | Capabilities.Thinking_object
  | Capabilities.Thinking_object_adaptive
  | Capabilities.Thinking_object_only
  | Capabilities.Chat_template_kwargs
  | Capabilities.Chat_template_token _
  | Capabilities.Ollama_think
  | Capabilities.Reasoning_enabled -> config.reasoning_effort
;;

let validate_reasoning_effort_request_typed (config : t) =
  let caps = request_capabilities_for_config config in
  match wire_reasoning_effort config ~caps with
  | None ->
    (* A request with no effort at all is admitted without a question wherever
       absence leaves the decision to the provider. On a wire that enables
       reasoning by itself it cannot be: the turn reasons, the configuration
       says nothing about it, and the operator reading that configuration has
       no way to tell reasoning-on from undeclared. Found 2026-09-15 while
       reading why one ollama /v1 lane reasoned on every turn; eight model rows
       on that wire carried no effort at the time. *)
    (match
       ( caps.Capabilities.uncontrolled_reasoning
       , caps.Capabilities.supports_reasoning
       , config.reasoning_uncontrolled )
     with
     | Capabilities.Provider_enables_reasoning, true, false ->
       Error
         (Reasoning_undeclared_on_auto_enabling_wire
            { provider_kind = config.kind; model_id = config.model_id })
     (* Said out loud, it is a choice like any other: the request carries no
        control and the provider's own default decides. Only silence is
        refused, so nothing this wire could express before becomes
        unsayable. *)
     | Capabilities.Provider_enables_reasoning, true, true
     | Capabilities.Provider_enables_reasoning, false, _
     | Capabilities.Provider_default_reasoning, (true | false), _ -> Ok ())
  | Some effort ->
    let explicit_disable_on_categorical_wire =
      match caps.Capabilities.thinking_control_format, config.enable_thinking with
      | (Capabilities.Reasoning_effort | Capabilities.Reasoning_effort_default_on), Some false -> true
      | (Capabilities.Reasoning_effort | Capabilities.Reasoning_effort_default_on), (Some true | None)
      | ( ( Capabilities.No_thinking_control
          | Capabilities.Thinking_object
          | Capabilities.Thinking_object_adaptive
          | Capabilities.Thinking_object_only
          | Capabilities.Reasoning_enabled
          | Capabilities.Chat_template_kwargs
          | Capabilities.Chat_template_token _
          | Capabilities.Ollama_think )
        , _ ) -> false
    in
    (match caps.Capabilities.accepted_reasoning_efforts with
     | Some accepted when List.mem effort accepted -> Ok ()
     | Some accepted when explicit_disable_on_categorical_wire ->
       Error
         (Explicit_disable_outside_ladder
            { provider_kind = config.kind
            ; model_id = config.model_id
            ; accepted = Some accepted
            })
     | Some accepted ->
       Error
         (Unsupported_reasoning_effort
            { provider_kind = config.kind; model_id = config.model_id; effort; accepted })
     | None when explicit_disable_on_categorical_wire ->
       Error
         (Explicit_disable_outside_ladder
            { provider_kind = config.kind; model_id = config.model_id; accepted = None })
     | None ->
       Error
         (Undeclared_reasoning_effort_capability
            { provider_kind = config.kind; model_id = config.model_id; effort }))
;;

let validate_reasoning_effort_request config =
  Result.map_error
    reasoning_effort_request_rejection_to_message
    (validate_reasoning_effort_request_typed config)
;;

let structured_output_name_of_schema (schema : Yojson.Safe.t) : string =
  let default_name = "structured_output" in
  let raw_name =
    match schema with
    | `Assoc fields ->
      (match List.assoc_opt "title" fields with
       | Some (`String s) when String.trim s <> "" -> s
       | _ -> default_name)
    | _ -> default_name
  in
  let normalized =
    let buf = Buffer.create (String.length raw_name) in
    let last_was_sep = ref false in
    let push_sep () =
      if Buffer.length buf > 0 && not !last_was_sep
      then (
        Buffer.add_char buf '_';
        last_was_sep := true)
    in
    String.iter
      (fun ch ->
         match ch with
         | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' ->
           Buffer.add_char buf (Char.lowercase_ascii ch);
           last_was_sep := false
         | '_' | '-' ->
           Buffer.add_char buf ch;
           last_was_sep := true
         | _ -> push_sep ())
      raw_name;
    Buffer.contents buf
  in
  let rec trim_bounds s =
    let len = String.length s in
    if len = 0
    then default_name
    else (
      let first = s.[0]
      and last = s.[len - 1] in
      if first = '_' || first = '-'
      then trim_bounds (String.sub s 1 (len - 1))
      else if last = '_' || last = '-'
      then trim_bounds (String.sub s 0 (len - 1))
      else s)
  in
  let trimmed = trim_bounds normalized in
  if trimmed = "" then default_name else trimmed
;;

let structured_schema_requested (config : t) : bool =
  match config.response_format with
  | Types.JsonSchema _ -> true
  | Types.JsonMode | Types.Off -> false
;;

let validate_request_path (config : t) =
  if request_path_targets_responses_api config.request_path
  then (
    match config.kind with
    | OpenAI_compat -> Ok ()
    | Anthropic | Kimi | Ollama | Gemini | Glm ->
      Error
        "OpenAI Responses API request_path requires provider kind OpenAI_compat; other \
         provider kinds use their own wire formats.")
  else Ok ()
;;

let media_capabilities (config : t) : Capabilities.media_capabilities =
  let caps, _source = resolve_request_capabilities config in
  Capabilities.media_capabilities_of_capabilities
    ~wire:config.kind
    ~responses_api:(request_path_targets_responses_api config.request_path)
    caps
;;

(* Structured-output tier admission (agent-core boundary / masc#25550 audit finding P4).
   The tier is read from the resolved model/provider capability, never from
   provider identity. [config.kind] used to gate this (GLM hard-denied, three
   kinds hard-allowed), so a capability-driven fact was decided by a vendor
   name. Now the two catalog-sourced booleans project to a typed tier
   ([Capabilities.structured_output_support]) matched exhaustively here: a
   provider that declares native json_schema is admitted and one that declares
   json_object-only is denied regardless of which vendor it is.

   Capabilities are resolved through [request_capabilities_for_config], the same
   function the request serializers use, so this decision and the wire it gates
   read one capability record. That matters when a config names no catalog row:
   the previous inline fallback dropped to [default_capabilities] (structured =
   false) and would have denied an Anthropic/Gemini config that names
   an off-catalog model, whereas the wire path resolves it to the provider's
   base record via the [config.kind] arm below. The old kind gate admitted those
   unconditionally; routing through the shared resolver keeps that behaviour
   (their base records declare native schema) without reading identity here —
   identity selects the base capability record, it does not decide the tier. GLM
   and Kimi base records are json_object-only and stay denied. *)
let validate_output_schema_request (config : t) =
  match structured_schema_requested config with
  | false -> Ok ()
  | true ->
    let caps = request_capabilities_for_config config in
    (match Capabilities.structured_output_support caps with
     | Capabilities.Native_json_schema -> Ok ()
     | Capabilities.Json_object_only ->
       Error
         (Printf.sprintf
            "model %s advertises JSON mode (json_object) only; native json_schema output \
             is not supported by its declared capability"
            config.model_id)
     | Capabilities.No_structured_output ->
       Error
         (Printf.sprintf
            "model %s does not advertise native structured output"
            config.model_id))
;;

let has_host_prefix ~url ~prefix =
  let prefix_len = String.length prefix in
  String.length url >= prefix_len
  && String.sub url 0 prefix_len = prefix
  &&
  let next_index = prefix_len in
  String.length url = prefix_len
  || Char.equal url.[next_index] ':'
  || Char.equal url.[next_index] '/'
  || Char.equal url.[next_index] '?'
  || Char.equal url.[next_index] '#'
;;

let is_loopback_ip_literal host =
  try
    let normalized = Unix.inet_addr_of_string host |> Unix.string_of_inet_addr in
    String.equal normalized "::1"
    ||
    let is_ipv4_loopback literal =
      match String.split_on_char '.' literal with
      | first_octet :: _ -> String.equal first_octet "127"
      | _ -> false
    in
    let is_ipv4_mapped_loopback literal =
      let prefix = "::ffff:" in
      let prefix_len = String.length prefix in
      String.length literal > prefix_len
      && String.equal (String.sub literal 0 prefix_len) prefix
      && is_ipv4_loopback
           (String.sub literal prefix_len (String.length literal - prefix_len))
    in
    is_ipv4_loopback normalized || is_ipv4_mapped_loopback normalized
  with
  | Failure _ | Unix.Unix_error _ -> false
;;

let is_loopback_host host =
  let host = String.lowercase_ascii (String.trim host) in
  String.equal host "localhost" || is_loopback_ip_literal host
;;

let is_local (config : t) =
  let url = String.trim config.base_url in
  match Uri.of_string url |> Uri.host with
  | Some host -> is_loopback_host host
  | None ->
    let url = String.lowercase_ascii url in
    has_host_prefix ~url ~prefix:Constants.Endpoints.local_prefix
    || has_host_prefix ~url ~prefix:Constants.Endpoints.localhost_prefix
;;

let resolve_auth_headers config =
  auth_headers_for
    ~kind:config.kind
    ~auth_scheme:config.auth_scheme
    ~api_key:config.api_key
    ~credential_source:config.credential_source
;;

let can_invalidate_credential (config : t) : bool =
  match config.credential_source with
  | Static_credential -> false
  | Refreshable_credential refresh_fn ->
    Option.is_some (find_credential_invalidator refresh_fn)
;;

let invalidate_credential (config : t) : bool =
  match config.credential_source with
  | Static_credential -> false
  | Refreshable_credential refresh_fn ->
    (match find_credential_invalidator refresh_fn with
     | Some on_invalidate ->
       on_invalidate ();
       true
     | None -> false)
;;
