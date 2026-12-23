(** Single-binding → [Provider_config.t] materialization.

    Covers only the binding materialization path:

    - TOML provider.id -> declared provider metadata (via {!Runtime_schema})
    - provider metadata + model spec -> {!Llm_provider.Provider_config.t}

    Routing (aliases / routes / system_targets / capability profiles /
    strategy mapping) and the typed [adapter_error] aggregate are dropped: a
    Runtime is one pre-selected binding. Errors are surfaced as
    [(_, string) result] so the caller fails fast (no silent fallback).

    Provider header defaults are owned by {!Runtime_provider_binding}; this
    adapter owns only binding materialization and custom-header filtering.

    @stability Internal *)

module Declarations = Llm_provider.Catalog_snapshot
module Provider_binding = Runtime_provider_binding

type construction = Declarations.t Lazy.Mutexed.t

let create_construction () =
  (* Snapshot selection only reads the atomic publication or admits the
     embedded source; it performs no I/O or fiber suspension. Mutexed lazy
     selects once across domains and also works outside Eio. Credential I/O
     happens after forcing, without holding this initialization lock. *)
  Lazy.Mutexed.from_fun Declarations.current
;;

let declarations construction = Lazy.Mutexed.force construction

type provider_materialization =
  { provider_config : Llm_provider.Provider_config.t
  ; credential_admission : Runtime_credential_selection.admission
  ; has_catalog_model_row : bool
  }

type execution_materialization =
  { execution : Runtime_execution.t
  ; credential_admission : Runtime_credential_selection.admission option
  ; has_catalog_model_row : bool
  }

(* --- Header and request-path helpers --- *)

let normalize_header_key key = String.lowercase_ascii (String.trim key)

(* Header names that carry a credential. The provider's [headers] table is
   built into [Provider_config.headers] without these, so the credential goes
   to the provider once, as [api_key]. The match is on the name only: a
   header under any other name goes to that same provider as written. *)
let auth_header_keys =
  [ "authorization"
  ; "proxy-authorization"
  ; "cookie"
  ; "x-api-key"
  ; "api-key"
  ; "x-goog-api-key"
  ; "x-auth-token"
  ]
;;

let is_auth_header_key key =
  let normalized = normalize_header_key key in
  List.exists (String.equal normalized) auth_header_keys
;;

let trim_trailing_slash path =
  if String.length path > 1 && String.ends_with ~suffix:"/" path
  then String.sub path 0 (String.length path - 1)
  else path
;;

let is_digit c = c >= '0' && c <= '9'

let is_version_segment s =
  let len = String.length s in
  len >= 2
  && s.[0] = 'v'
  &&
  let rec all_digits i = i >= len || (is_digit s.[i] && all_digits (i + 1)) in
  all_digits 1
;;

let last_path_segment path =
  match String.rindex_opt path '/' with
  | Some idx -> String.sub path (idx + 1) (String.length path - idx - 1)
  | None -> path
;;

let strip_leading_version request_path =
  let len = String.length request_path in
  if len >= 4 && request_path.[0] = '/' && request_path.[1] = 'v' && is_digit request_path.[2]
  then (
    let rec find_slash i =
      if i >= len then len
      else if request_path.[i] = '/' then i
      else find_slash (i + 1)
    in
    let slash_pos = find_slash 2 in
    String.sub request_path slash_pos (len - slash_pos))
  else request_path
;;

(* The OpenAI chat-completions path under a base URL that already carries its
   version (https://ollama.com/v1, .../paas/v4), the shape of runtime.toml's
   OpenAI-compatible endpoints and of the catalog's OpenAI-compatible rows.
   The protocol names it; it is not an operator setting. *)
let chat_completions_path_under_versioned_base = "/chat/completions"

let normalize_openai_compat_request_path ~base_url ~request_path =
  let request_path =
    match String.trim request_path with
    | "" -> Llm_provider.Provider_kind.request_path_default Llm_provider.Provider_config.OpenAI_compat
    | path -> path
  in
  let base_path = Uri.path (Uri.of_string base_url) |> trim_trailing_slash in
  if base_path = "" || base_path = "/"
  then request_path
  else (
    let duplicated_prefix = base_path ^ "/" in
    if String.starts_with ~prefix:duplicated_prefix request_path
    then (
      let suffix_start = String.length base_path + 1 in
      "/"
      ^ String.sub request_path suffix_start (String.length request_path - suffix_start))
    else if is_version_segment (last_path_segment base_path)
            && String.length request_path >= 4
            && request_path.[0] = '/'
            && request_path.[1] = 'v'
            && is_digit request_path.[2]
    then strip_leading_version request_path
    else request_path)
;;

(* --- Provider resolution --- *)

let materialize_credentials_from_declaration ~provider_id ~declaration ~credential =
  let requires_api_key = Option.map
    (fun (entry : Declarations.entry) -> Declarations.requires_api_key entry.authentication)
    declaration in
  Runtime_credential_selection.materialize ~provider_id ~requires_api_key ~credential
;;

let materialize_credentials ~provider_id ~credential =
  let declarations = Declarations.current () in
  materialize_credentials_from_declaration ~provider_id
    ~declaration:(Declarations.find declarations provider_id) ~credential
;;

let declared_provider_kind = function
  | Some entry -> Some entry.Declarations.kind
  | None -> None
;;

type catalog_provider_refusal =
  | Names_no_row
  | Beside_own_row
  | Names_alias of string
  | Beside_kind

let catalog_provider_refusal_text ~provider_id ~catalog_provider = function
  | Names_no_row ->
    Printf.sprintf
      "provider %S declares %s %S, which names no AGENT_CORE catalog provider row"
      provider_id Runtime_schema.catalog_provider_key catalog_provider
  | Beside_own_row ->
    Printf.sprintf
      "provider %S declares %s %S, but %S is itself a catalog provider row, so it already speaks as that row"
      provider_id Runtime_schema.catalog_provider_key catalog_provider provider_id
  | Names_alias row_id ->
    Printf.sprintf
      "provider %S declares %s %S, which the catalog reads as row %S; write %S, because an exact-output target matches the row id as written"
      provider_id Runtime_schema.catalog_provider_key catalog_provider row_id row_id
  | Beside_kind ->
    Printf.sprintf
      "provider %S declares %s %S and kind too; the catalog row owns the dialect, so remove kind"
      provider_id Runtime_schema.catalog_provider_key catalog_provider
;;

(* The catalog row a provider speaks as. A provider whose own id is a row
   speaks as it; an account of a catalog provider names the row with
   [catalog-provider] and keeps its own id for its credential, quota scope,
   runtime ids and rest cells (RFC account-provider-speaks-as-a-catalog-row
   §3.2). Every catalog lookup on a provider goes through here or through
   [Runtime_schema.catalog_provider_id], so the two names cannot drift. *)
let catalog_declaration declarations (provider : Runtime_schema.provider) =
  match provider.catalog_provider with
  | None -> Ok (Declarations.find declarations provider.id)
  | Some row ->
    let refuse refusal = Error (row, refusal) in
    (match
       provider.wire_kind,
       Declarations.find declarations provider.id,
       Declarations.find declarations row
     with
     | Some (_ : Runtime_schema.provider_wire_kind), (Some _ | None), (Some _ | None) ->
       refuse Beside_kind
     | None, Some (_ : Declarations.entry), (Some _ | None) ->
       refuse Beside_own_row
     | None, None, None -> refuse Names_no_row
     (* [find] reads aliases and any spelling of the id; the exact-output
        resolver matches the row id as written, so only that spelling holds. *)
     | None, None, Some entry when not (String.equal entry.id row) ->
       refuse (Names_alias entry.id)
     | None, None, (Some _ as entry) -> Ok entry)
;;

let catalog_row_refusal_text (provider : Runtime_schema.provider) (catalog_provider, refusal) =
  catalog_provider_refusal_text ~provider_id:provider.id ~catalog_provider refusal
;;

let check_catalog_row ~construction provider =
  Result.map (fun (_ : Declarations.entry option) -> ())
    (catalog_declaration (Lazy.Mutexed.force construction) provider)
;;

(* The catalog answers for a provider it has a row for; a deployment's [kind]
   answers only for an endpoint it does not. Preferring the registry keeps the
   catalog the single authority, so a restated kind is dead weight rather than
   a rival — and the loader refuses it outright. *)
let effective_provider_kind ?declaration (provider : Runtime_schema.provider) =
  match declared_provider_kind declaration with
  | Some _ as kind -> kind
  | None -> provider.Runtime_schema.wire_kind
;;

let messages_api_compatible_provider_kind = function
  | Llm_provider.Provider_config.Anthropic | Llm_provider.Provider_config.Kimi -> true
  | Llm_provider.Provider_config.OpenAI_compat
  | Llm_provider.Provider_config.Ollama
  | Llm_provider.Provider_config.Gemini
  | Llm_provider.Provider_config.Glm -> false
;;

(* A declared [kind] that nobody reads is worse than one that is missing: the
   operator believes they set the dialect and the deployment quietly uses
   another. So every position where the value cannot be read refuses it instead
   of ignoring it — the catalog already answering, the protocol already fixing
   the dialect, or the provider not being an HTTP one at all. *)
let refuse_unread_declaration ~key ~value ~reason (provider : Runtime_schema.provider) =
  match value with
  | None -> Ok ()
  | Some value ->
    Error
      (Printf.sprintf
         "provider %S declares %s %S, but %s"
         provider.id
         key
         value
         reason)
;;

let refuse_unread_wire_kind ~reason (provider : Runtime_schema.provider) =
  refuse_unread_declaration
    provider
    ~key:"kind"
    ~value:
      (Option.map
         Llm_provider.Provider_config.string_of_provider_kind
         provider.Runtime_schema.wire_kind)
    ~reason
;;

let provider_kind_for_http_provider ?declaration (provider : Runtime_schema.provider)
    : (Llm_provider.Provider_config.provider_kind, string) result =
  let open Result.Syntax in
  let* () =
    match provider.api_format, declared_provider_kind declaration with
    | ( Codex_app_server_runtime
      | Claude_code_runtime
      | Acp_runtime ), _ ->
      refuse_unread_wire_kind
        provider
        ~reason:"an official client speaks no HTTP dialect"
    | (Gemini_api | Vertex_gemini_api | Ollama_api), _ ->
      refuse_unread_wire_kind
        provider
        ~reason:
          (Printf.sprintf "protocol %s already fixes the dialect" provider.protocol)
    | (Chat_completions_api | Messages_api), Some _ ->
      refuse_unread_wire_kind
        provider
        ~reason:"the AGENT_CORE catalog has a row for it and owns that fact"
    | (Chat_completions_api | Messages_api), None -> Ok ()
  in
  match provider.api_format with
  | Codex_app_server_runtime | Claude_code_runtime | Acp_runtime ->
    Error
      (Printf.sprintf
         "provider %S uses official CLI protocol %s and cannot be materialized as an \
          HTTP provider"
         provider.id
         provider.protocol)
  | Gemini_api | Vertex_gemini_api -> Ok Llm_provider.Provider_config.Gemini
  | Ollama_api -> Ok Llm_provider.Provider_config.Ollama
  | Chat_completions_api ->
    (* Chat-completions keeps the historical OpenAI-compatible fallback when
       registry metadata is absent. Messages API deliberately fails closed
       below because there is no safe Anthropic-style default. *)
    Ok
      (match effective_provider_kind ?declaration provider with
       | Some Llm_provider.Provider_config.Ollama ->
         Llm_provider.Provider_config.OpenAI_compat
       | Some
           (( Llm_provider.Provider_kind.Anthropic
            | Llm_provider.Provider_kind.Kimi
            | Llm_provider.Provider_kind.OpenAI_compat
            | Llm_provider.Provider_kind.Gemini
            | Llm_provider.Provider_kind.Glm ) as kind) -> kind
       | None -> Llm_provider.Provider_config.OpenAI_compat)
  | Messages_api ->
    (match effective_provider_kind ?declaration provider with
     | Some kind when messages_api_compatible_provider_kind kind -> Ok kind
     | Some kind ->
       Error
         (Printf.sprintf
            "provider %S uses protocol %s, but registry kind %s is not \
             messages-compatible"
            provider.id
            provider.protocol
            (Llm_provider.Provider_config.string_of_provider_kind kind))
     | None ->
       Error
         (Printf.sprintf
            "provider %S uses protocol %s, but neither an AGENT_CORE provider \
             registry entry nor a declared kind exists; messages-http has no \
             safe default dialect, so an endpoint the catalog does not know \
             must declare kind = \"anthropic\" or kind = \"kimi\""
            provider.id
            provider.protocol))
;;

(* [provider_kind] has no equality in agent core and every variant is
   constant, so this is a total match rather than [=]: adding a variant makes
   the compiler ask about it here instead of silently answering false. *)
let same_provider_kind left right =
  let open Llm_provider.Provider_config in
  match (left : provider_kind), (right : provider_kind) with
  | Anthropic, Anthropic
  | Kimi, Kimi
  | OpenAI_compat, OpenAI_compat
  | Ollama, Ollama
  | Gemini, Gemini
  | Glm, Glm -> true
  | (Anthropic | Kimi | OpenAI_compat | Ollama | Gemini | Glm), _ -> false
;;

let normalize_http_request_path ~kind ~base_url ~request_path =
  match kind with
  | Llm_provider.Provider_config.OpenAI_compat ->
    normalize_openai_compat_request_path ~base_url ~request_path
  | Llm_provider.Provider_kind.Anthropic
  | Llm_provider.Provider_kind.Kimi
  | Llm_provider.Provider_kind.Ollama
  | Llm_provider.Provider_kind.Gemini
  | Llm_provider.Provider_kind.Glm -> request_path

let default_http_request_path ~kind ~base_url =
  let request_path = match kind with
    | Llm_provider.Provider_config.OpenAI_compat -> chat_completions_path_under_versioned_base
    | Llm_provider.Provider_kind.Anthropic
    | Llm_provider.Provider_kind.Kimi
    | Llm_provider.Provider_kind.Ollama
    | Llm_provider.Provider_kind.Gemini
    | Llm_provider.Provider_kind.Glm ->
      Llm_provider.Provider_kind.request_path_default kind in
  normalize_http_request_path ~kind ~base_url ~request_path

let request_path_for_http_provider ~(provider : Runtime_schema.provider) ~declaration ~kind
    ~base_url =
  (* The admitted declaration carries its request_path. A provider whose row names a
     different surface (deepseek-responses -> "/responses") must not have the
     protocol default stamped over it, so a declared path wins over
     the Chat-completions default.

     It wins only for the kind that path belongs to. A catalog row can serve
     more than one surface — ollama_cloud declares
     [identity_kinds = ["ollama"; "openai_compat"]] — while carrying a single
     [request_path], and that path names its own kind's surface ("/api/chat",
     the native Ollama one). A workspace that reaches the same provider over
     the OpenAI-compatible surface selects [OpenAI_compat] here, and stamping
     the native path on it built https://ollama.com/v1/api/chat: 794 requests
     404'd across five keepers on 2026-09-06, two of them 30 cycles deep
     (#33652). Comparing kinds keeps deepseek-responses working — its catalog
     row is OpenAI_compat and so is the runtime that names it — without
     matching on the path text.

     Providers absent from the catalog keep the protocol default exactly as
     before: no catalog row means no separate surface to name. *)
  let request_path = match provider.request_path with
    | Some path -> path
    | None -> match declaration with
    | Some entry
      when same_provider_kind
             entry.Declarations.kind
             kind
           && not
                (String.equal
                   entry.Declarations.request_path
                   "") ->
      entry.Declarations.request_path
    | _ ->
      (match provider.api_format, kind with
       | Runtime_schema.Chat_completions_api, Llm_provider.Provider_config.OpenAI_compat ->
         chat_completions_path_under_versioned_base
       | Runtime_schema.Chat_completions_api,
         ( Llm_provider.Provider_kind.Anthropic
         | Llm_provider.Provider_kind.Kimi
         | Llm_provider.Provider_kind.Ollama
         | Llm_provider.Provider_kind.Gemini
         | Llm_provider.Provider_kind.Glm )
       | ( ( Runtime_schema.Messages_api
           | Runtime_schema.Ollama_api
           | Runtime_schema.Gemini_api
           | Runtime_schema.Vertex_gemini_api
           | Runtime_schema.Codex_app_server_runtime
           | Runtime_schema.Claude_code_runtime
           | Runtime_schema.Acp_runtime ),
           ( Llm_provider.Provider_kind.Anthropic
           | Llm_provider.Provider_kind.Kimi
           | Llm_provider.Provider_kind.OpenAI_compat
           | Llm_provider.Provider_kind.Ollama
           | Llm_provider.Provider_kind.Gemini
           | Llm_provider.Provider_kind.Glm ) ) ->
         (match declaration with
          | Some entry -> entry.Declarations.request_path
          | None -> Llm_provider.Provider_kind.request_path_default kind))
  in
  normalize_http_request_path ~kind ~base_url ~request_path
;;

(* --- Model capability projection --- *)

let http_protocol_metadata ?declarations provider =
  match provider.Runtime_schema.transport with
  | Cli _ -> Error "An HTTP connection is required"
  | Http base_url ->
    let declarations =
      match declarations with Some selected -> selected | None -> Declarations.current ()
    in
    (match catalog_declaration declarations provider with
     | Error refusal -> Error (catalog_row_refusal_text provider refusal)
     | Ok declaration ->
       Result.map (fun kind -> kind,
         request_path_for_http_provider ~provider ~declaration ~kind ~base_url)
         (provider_kind_for_http_provider ?declaration provider))
;;

let agent_core_thinking_control_format = function
  | Runtime_schema.No_thinking_control ->
    Llm_provider.Capabilities.No_thinking_control
  | Runtime_schema.Thinking_object -> Llm_provider.Capabilities.Thinking_object
  | Runtime_schema.Thinking_object_adaptive ->
    Llm_provider.Capabilities.Thinking_object_adaptive
  | Runtime_schema.Thinking_object_only ->
    Llm_provider.Capabilities.Thinking_object_only
  | Runtime_schema.Chat_template_kwargs ->
    Llm_provider.Capabilities.Chat_template_kwargs
  | Runtime_schema.Chat_template_token token ->
    Llm_provider.Capabilities.Chat_template_token token
  | Runtime_schema.Ollama_think -> Llm_provider.Capabilities.Ollama_think
  | Runtime_schema.Reasoning_effort -> Llm_provider.Capabilities.Reasoning_effort
  | Runtime_schema.Reasoning_effort_default_on ->
    Llm_provider.Capabilities.Reasoning_effort_default_on
  | Runtime_schema.Reasoning_enabled -> Llm_provider.Capabilities.Reasoning_enabled
;;

let resolved_image_output_override
      ~(wire : Llm_provider.Provider_kind.t)
      ~(base : Llm_provider.Capabilities.capabilities)
      (override : bool option)
  : Llm_provider.Capabilities.image_output_contract
  =
  match override with
  | None -> base.image_output
  | Some false -> Llm_provider.Capabilities.No_image_output
  | Some true ->
    if Llm_provider.Capabilities.supports_image_output base
    then base.image_output
    else (
      match wire with
      | Llm_provider.Provider_kind.Gemini ->
        Llm_provider.Capabilities.In_turn_gemini_modalities
      | Llm_provider.Provider_kind.OpenAI_compat ->
        Llm_provider.Capabilities.In_turn_openai_chat_modalities
      | Llm_provider.Provider_kind.Glm ->
        Llm_provider.Capabilities.Endpoint_images_api Llm_provider.Capabilities.Zai_images_v4
      | Llm_provider.Provider_kind.Anthropic
      | Llm_provider.Provider_kind.Kimi
      | Llm_provider.Provider_kind.Ollama ->
        Llm_provider.Capabilities.No_image_output)
;;

(* Every value a runtime capability block states, laid over [base]. [None]
   means the block stated nothing, so [base] decides — what a
   [false]-defaulted bool could not deliver (#37435). [tools-support] and
   [streaming] are plain bools, not options: the parser fills an unwritten
   one with [false] and [true], so they always carry a value and override
   [base] whether the model table writes them or not. *)
let stated_capabilities_over
      ~(wire : Llm_provider.Provider_kind.t)
      ~(base : Llm_provider.Capabilities.capabilities)
      (spec : Runtime_schema.model_spec)
      (caps : Runtime_schema.model_capabilities)
  : Llm_provider.Capabilities.capabilities
  =
  let stated field ~default = Option.value field ~default in
  (* Media input stays fail-closed for uncatalogued (rowless) models: the
     generic provider preset knows nothing about an arbitrary custom model, so
     an unwritten media flag stays [false] unless explicitly stated. *)
  (* DET-OK: the default is the contract. *)
  let media field = Option.value field ~default:false in
  { base with
    supports_tools = spec.tools_support
  ; supports_tool_choice = stated caps.supports_tool_choice ~default:base.supports_tool_choice
  ; supports_required_tool_choice = stated caps.supports_required_tool_choice ~default:base.supports_required_tool_choice
  ; supports_named_tool_choice = stated caps.supports_named_tool_choice ~default:base.supports_named_tool_choice
  ; supports_parallel_tool_calls = stated caps.supports_parallel_tool_calls ~default:base.supports_parallel_tool_calls
  (* DET-OK: absent policy retains the existing provider default capability
     for this uncataloged model; it does not synthesize enable_thinking. *)
  ; supports_reasoning = Option.value spec.thinking_support ~default:base.supports_reasoning
  ; accepted_reasoning_efforts =
      (match caps.accepted_reasoning_efforts with
       | Some _ as declared -> declared
       | None -> base.accepted_reasoning_efforts)
  ; reasoning_streaming_format =
      Option.value
        caps.reasoning_streaming_format
        ~default:base.reasoning_streaming_format
  ; supports_response_format_json = stated caps.supports_response_format_json ~default:base.supports_response_format_json
  ; supports_structured_output = stated caps.supports_structured_output ~default:base.supports_structured_output
  ; supports_multimodal_inputs = media caps.supports_multimodal_inputs
  ; supports_image_input = media caps.supports_image_input
  ; supports_document_input = media caps.supports_document_input
  ; supports_audio_input = media caps.supports_audio_input
  ; supports_video_input = media caps.supports_video_input
  ; image_output = resolved_image_output_override ~wire ~base caps.supports_image_output
  ; supports_native_streaming = spec.streaming
  ; supports_system_prompt = stated caps.supports_system_prompt ~default:base.supports_system_prompt
  ; supports_assistant_prefill = stated caps.supports_assistant_prefill ~default:base.supports_assistant_prefill
  ; supports_prompt_caching = stated caps.supports_prompt_caching ~default:base.supports_prompt_caching
  ; supports_top_k = stated caps.supports_top_k ~default:base.supports_top_k
  ; supports_min_p = stated caps.supports_min_p ~default:base.supports_min_p
  ; supports_seed = stated caps.supports_seed ~default:base.supports_seed
  ; emits_usage_tokens = stated caps.emits_usage_tokens ~default:base.emits_usage_tokens
  }
;;

(** Keys of a [capabilities] block for a model the catalog knows that the
    adapter does not read for that model (#37435), TOML spellings. Catalog
    facts live only on the catalog row, so these names are ignored in the
    catalogued-model branch; the wire preset branches inside
    [declared_capabilities_override_of_model_spec] read them. The sampling
    allowances ([supports-top-k], [supports-min-p]) are excluded: the TOML
    loader requires them when [top-k] / [min-p] is set, so they are not
    ignored lines. [anthropic-thinking-control] is refused there instead and
    is not named here. *)
let dropped_capability_key_names (caps : Runtime_schema.model_capabilities) : string list =
  let declared name = function Some _ -> Some name | None -> None in
  [
    declared "supports-tool-choice" caps.supports_tool_choice;
    declared "supports-required-tool-choice" caps.supports_required_tool_choice;
    declared "supports-named-tool-choice" caps.supports_named_tool_choice;
    declared "supports-parallel-tool-calls" caps.supports_parallel_tool_calls;
    declared "supports-response-format-json" caps.supports_response_format_json;
    declared "supports-structured-output" caps.supports_structured_output;
    declared "supports-system-prompt" caps.supports_system_prompt;
    declared "supports-assistant-prefill" caps.supports_assistant_prefill;
    declared "supports-prompt-caching" caps.supports_prompt_caching;
    declared "supports-seed" caps.supports_seed;
    declared "emits-usage-tokens" caps.emits_usage_tokens;
  ]
  |> List.filter_map Fun.id
;;

(* One boot warning per process per (model, dropped key set). The adapter is
   called from provider construction paths that can run on multiple domains,
   so the set is guarded. *)
let dropped_capability_warn_state : (string * string, unit) Hashtbl.t = Hashtbl.create 16
let dropped_capability_warn_mutex : Mutex.t = Mutex.create ()

let warn_for_dropped_model_capabilities ~(model_name : string) (caps : Runtime_schema.model_capabilities) =
  let dropped = dropped_capability_key_names caps in
  if dropped <> [] then
    let key = (model_name, String.concat "," dropped) in
    Mutex.lock dropped_capability_warn_mutex;
    let first_time = not (Hashtbl.mem dropped_capability_warn_state key) in
    if first_time then Hashtbl.replace dropped_capability_warn_state key ();
    Mutex.unlock dropped_capability_warn_mutex;
    if first_time then
      Log.Misc.warn
        "[models.%s.capabilities] declares %s, but the AGENT_CORE embedded catalog \
         row decides model facts; these lines are ignored for the catalogued \
         model. Delete them from runtime.toml, unless this model is also bound to a \
         provider the catalog has no row for: that binding reads them."
        model_name
        (String.concat ", " dropped)
;;

(** A runtime [api-name] is an opaque deployment string, not automatically an
    AGENT_CORE catalog model. When no model row answers for the provider/model
    pair, project the complete typed runtime declaration into the
    Provider_config override that AGENT_CORE exposes for concrete endpoint
    contracts. Catalogued models preserve the row except for explicit output
    ceilings, thinking transport declarations, image-output overrides, and
    document admission. Document admission also reaches the serializer, rather
    than being a second decision made only by the Keeper. Vision input
    overrides live on {!Runtime_instance.effective_media_capabilities}. With no
    declaration and no catalog answer the normal startup gate still rejects the
    binding. *)
let declared_capabilities_override_of_model_spec
      ~(wire : Llm_provider.Provider_kind.t)
      ~(catalog_answer : Llm_provider.Capabilities.catalog_answer)
      (spec : Runtime_schema.model_spec)
  =
  let declared = match catalog_answer with
  | Llm_provider.Capabilities.Model_row catalog_caps ->
    (match spec.capabilities with
     | None -> None
     | Some runtime_caps ->
       let eff_image_input =
         Option.value runtime_caps.supports_image_input ~default:catalog_caps.supports_image_input
       in
       let eff_multimodal_inputs =
         Option.value
           runtime_caps.supports_multimodal_inputs
           ~default:catalog_caps.supports_multimodal_inputs
       in
       let eff_image_output =
         resolved_image_output_override
           ~wire
           ~base:catalog_caps
           runtime_caps.supports_image_output
       in
       let has_override =
         Option.is_some runtime_caps.declared_thinking_control_format
         || Option.is_some runtime_caps.reasoning_streaming_format
         || Option.is_some runtime_caps.max_output_tokens
         || Option.is_some runtime_caps.accepted_reasoning_efforts
         || not (Bool.equal eff_image_input catalog_caps.supports_image_input)
         || not (Bool.equal eff_multimodal_inputs catalog_caps.supports_multimodal_inputs)
         || not (Llm_provider.Capabilities.equal_image_output_contract eff_image_output catalog_caps.image_output)
       in
       if not has_override then None
       else
         Some
           { catalog_caps with
             max_output_tokens =
               (match runtime_caps.max_output_tokens with
                | Some _ as declared -> declared
                | None -> catalog_caps.max_output_tokens)
           ; thinking_control_format =
               (match runtime_caps.declared_thinking_control_format with
                | Some format -> agent_core_thinking_control_format format
                | None -> catalog_caps.thinking_control_format)
           ; accepted_reasoning_efforts =
               (match runtime_caps.accepted_reasoning_efforts with
                | Some _ as declared -> declared
                | None -> catalog_caps.accepted_reasoning_efforts)
           ; reasoning_streaming_format =
               Option.value
                 runtime_caps.reasoning_streaming_format
                 ~default:catalog_caps.reasoning_streaming_format
           ; supports_image_input = eff_image_input
           ; supports_multimodal_inputs = eff_multimodal_inputs
           ; image_output = eff_image_output
           })
  | Llm_provider.Capabilities.Provider_preset preset ->
    (* The preset speaks for every model of its provider and knows nothing of
       this one, so it is only the base: the block's window, output ceiling
       and thinking control override it as well, and an unstated value keeps
       the preset's. [tools-support] and [streaming] are never unstated: the
       parser fills them with [false] and [true], so they override the preset
       even when the model table does not write them. *)
    Option.map
      (fun (caps : Runtime_schema.model_capabilities) ->
         { (stated_capabilities_over ~wire ~base:preset spec caps) with
           max_context_tokens =
             (match spec.max_context with
              | Some _ as declared -> declared
              | None -> preset.max_context_tokens)
         ; max_output_tokens =
             (match caps.max_output_tokens with
              | Some _ as declared -> declared
              | None -> preset.max_output_tokens)
         ; thinking_control_format =
             (match caps.declared_thinking_control_format with
              | Some format -> agent_core_thinking_control_format format
              | None -> preset.thinking_control_format)
         })
      spec.capabilities
  | Llm_provider.Capabilities.No_catalog_answer ->
    Option.map
      (fun (caps : Runtime_schema.model_capabilities) ->
         (* The wire's own preset, not the bare defaults: an uncatalogued model
            still runs on a known dialect, and that dialect decides the fields
            no runtime block states (tool content shape, output budget field,
            reasoning replay). Fields the block does state override it. *)
         let base = Llm_provider.Capabilities.capabilities_of_kind wire in
         { (stated_capabilities_over ~wire ~base spec caps) with
           max_context_tokens = spec.max_context
         ; max_output_tokens = caps.max_output_tokens
         ; thinking_control_format =
             agent_core_thinking_control_format caps.thinking_control_format
         })
      spec.capabilities
  in
  (* These are the native document forms described by Api_common. A model
     declaration cannot give Ollama's scalar content/images wire a file part. *)
  let supports_document_input =
    match wire with
    | Llm_provider.Provider_kind.Ollama -> false
    | Llm_provider.Provider_kind.Anthropic
    | Llm_provider.Provider_kind.Kimi
    | Llm_provider.Provider_kind.OpenAI_compat
    | Llm_provider.Provider_kind.Gemini
    | Llm_provider.Provider_kind.Glm ->
      (* DET-OK: absent document declarations withhold the modality. *)
      Option.bind spec.capabilities (fun caps -> caps.Runtime_schema.supports_document_input)
      |> Option.value ~default:false
  in
  match declared, catalog_answer with
  | Some caps, (Llm_provider.Capabilities.Model_row _
               | Llm_provider.Capabilities.Provider_preset _
               | Llm_provider.Capabilities.No_catalog_answer) ->
    Some { caps with supports_document_input }
  | None, (Llm_provider.Capabilities.Model_row caps
          | Llm_provider.Capabilities.Provider_preset caps) ->
    if Bool.equal supports_document_input caps.supports_document_input then None
    else Some { caps with supports_document_input }
  | None, Llm_provider.Capabilities.No_catalog_answer -> None
;;

(* A signed Anthropic thinking block stays valid only while the system prompt,
   the tools and every message before it are unchanged on later requests; a
   replayed block that no longer matches fails the whole request with a 400
   that a retry cannot clear. The history a Keeper sends is not append-only: it
   is windowed to a carried range, aged tool results are demoted to markers, and
   a per-turn context is injected. Only the latest user turn's tool loop, whose
   history is fixed for the attempt, may carry reasoning back. A capability row
   that states its own replay stays authoritative. *)
let with_client_history_replay
      ~(wire : Llm_provider.Provider_kind.t)
      ~(catalog_capabilities : Llm_provider.Capabilities.capabilities option)
      (declared : Llm_provider.Capabilities.capabilities option)
  =
  match wire with
  | Llm_provider.Provider_kind.Anthropic ->
    let capabilities =
      match declared with
      | Some _ as found -> found
      | None -> catalog_capabilities
    in
    (match capabilities with
     | Some
         ({ Llm_provider.Capabilities.reasoning_replay_override =
              (Llm_provider.Capabilities.Default_reasoning_replay
               | Llm_provider.Capabilities.Force_preserve_responses_text)
          ; _
          } as caps) ->
       Some
         { caps with
           Llm_provider.Capabilities.reasoning_replay_override =
             Llm_provider.Capabilities.Force_latest_user_turn_tool_calls
         }
     | Some
         { Llm_provider.Capabilities.reasoning_replay_override =
             ( Llm_provider.Capabilities.Force_no_replay
             | Llm_provider.Capabilities.Force_drop_without_tool_preserve_with_tool
             | Llm_provider.Capabilities.Force_latest_user_turn_tool_calls
             | Llm_provider.Capabilities.Force_initial_system_latest_user_turn_tool_calls
             | Llm_provider.Capabilities.Force_preserve_always
             | Llm_provider.Capabilities.Force_turn_scoped_system_context_preserve_always
             | Llm_provider.Capabilities.Force_preserve_with_request_tools )
         ; _
         }
     | None -> declared)
  | Llm_provider.Provider_kind.Kimi
  | Llm_provider.Provider_kind.OpenAI_compat
  | Llm_provider.Provider_kind.Ollama
  | Llm_provider.Provider_kind.Gemini
  | Llm_provider.Provider_kind.Glm -> declared
;;

let model_capabilities_override_of_model_spec
      ~(wire : Llm_provider.Provider_kind.t)
      ~request_policy
      (spec : Runtime_schema.model_spec)
  =
  declared_capabilities_override_of_model_spec
    ~wire
    ~catalog_answer:(Llm_provider.Capabilities.request_policy_catalog_answer request_policy)
    spec
  |> with_client_history_replay
       ~wire
       ~catalog_capabilities:(Llm_provider.Capabilities.request_policy_capabilities request_policy)
;;

(* A deployment-declared Anthropic thinking-control policy is read only where
   the catalog answers no policy: an operator-own endpoint with no readable
   row, or a row that carries no policy. Anywhere else the declaration is
   either unread (a non-Anthropic wire never consults it) or a rival
   restatement of a catalog row, and the loader refuses it instead of ignoring
   it ([refuse_unread_declaration] above works the same way for [kind]). The
   catalog check uses the same immutable policy as the resulting request;
   credential I/O cannot change which authority answered the declaration. *)
let anthropic_thinking_control_override_of_model_spec
      ~(wire : Llm_provider.Provider_kind.t)
      ~(provider_id : string)
      ~request_policy
      (spec : Runtime_schema.model_spec)
  : (Llm_provider.Capabilities.anthropic_thinking_control option, string) result
  =
  let declared =
    Option.bind spec.Runtime_schema.capabilities (fun caps ->
      caps.Runtime_schema.anthropic_thinking_control)
  in
  match declared with
  | None -> Ok None
  | Some _ as policy ->
    (match wire with
     | Llm_provider.Provider_kind.Anthropic ->
       (match
          Llm_provider.Capabilities.request_policy_anthropic_thinking_control request_policy
        with
        | Some _ ->
          Error
            (Printf.sprintf
               "binding %s.%s declares anthropic-thinking-control, but the AGENT_CORE \
                catalog already declares a policy for model %S on provider %S; remove \
                the deployment restatement"
               provider_id
               spec.Runtime_schema.id
               spec.Runtime_schema.api_name
               provider_id)
        | None -> Ok policy)
     | Llm_provider.Provider_kind.Kimi
     | Llm_provider.Provider_kind.OpenAI_compat
     | Llm_provider.Provider_kind.Ollama
     | Llm_provider.Provider_kind.Gemini
     | Llm_provider.Provider_kind.Glm ->
       Error
         (Printf.sprintf
            "binding %s.%s declares anthropic-thinking-control, but only the Anthropic \
             wire reads it (this binding resolves to %s)"
            provider_id
            spec.Runtime_schema.id
            (Llm_provider.Provider_kind.to_string wire)))
;;

(* The window handed to AGENT_CORE is MASC's effective window, not the raw
   runtime.toml override (#36540). Keeper turns are budgeted with the override
   clamped by the capability catalog cap
   ([Runtime_instance.resolve_max_context_of_runtime]), and AGENT_CORE's
   [Provider_config.context_window] — exact-fit admission and response
   telemetry — reads [config.max_context] verbatim when set. Passing the raw
   override sized those paths against a window the keeper budget never
   admitted. The capability cap is resolved exactly as
   [Provider_config.capabilities_for_config_model] will resolve it for the
   built config: the computed override when present, otherwise the catalog
   row for the same wire/provider/model triple. *)
let effective_context_override ~provider_id ~model_id
      ~(catalog_capabilities : Llm_provider.Capabilities.capabilities option)
      ~(model_capabilities_override : Llm_provider.Capabilities.capabilities option)
      selected =
  match selected with
  | None -> Ok None (* Leave catalog-only resolution to Agent Core. *)
  | Some _ ->
    let capabilities =
      match model_capabilities_override with
      | Some _ as found -> found
      | None -> catalog_capabilities
    in
    (match Runtime_context_window.effective selected capabilities with
     | Some (tokens, _) -> Ok (Some tokens)
     | None ->
       Error (Printf.sprintf "binding %s.%s has an invalid max-context" provider_id model_id))
;;

(* --- provider × model spec → Provider_config.t --- *)
let validate_parallel_tool_policy (provider : Runtime_schema.provider)
    ~(model_id : string) ~supports_parallel_tool_suppression ~disable_parallel_tool_use =
  match provider.api_format, disable_parallel_tool_use with
  | (Runtime_schema.Codex_app_server_runtime
    | Claude_code_runtime | Acp_runtime | Ollama_api
    | Gemini_api | Vertex_gemini_api), true ->
    Error
      (Printf.sprintf
         "binding %s.%s declares disable-parallel-tool-use = true, but \
          protocol %s cannot carry that request policy"
         provider.id model_id provider.protocol)
  | (Messages_api | Chat_completions_api), true ->
    (match supports_parallel_tool_suppression with
     | true -> Ok ()
     | false ->
       Error
         (Printf.sprintf
            "binding %s.%s declares disable-parallel-tool-use = true, but provider %S has no catalog-declared parallel tool suppression contract"
            provider.id model_id provider.id))
  | (Messages_api | Chat_completions_api), false
  | (Codex_app_server_runtime | Claude_code_runtime | Acp_runtime
    | Ollama_api | Gemini_api
    | Vertex_gemini_api), false -> Ok ()
;;

type resolved_cache_retention =
  { cache_extended_ttl : bool
  ; prompt_cache_retention : Llm_provider.Provider_config.prompt_cache_retention option
  }

(* The lifetime a binding declares for the cache breakpoints its requests
   write. Messages endpoints accept ["5m"] | ["1h"] when their catalog provider
   row documents [supports_extended_cache_ttl]. Chat Completions endpoints carry
   ["5m"] | ["1h"] only when BOTH the provider row documents
   [supports_extended_cache_ttl] AND the catalog model row declares
   [Openrouter_top_level_cache_control | Kimi_prompt_cache_options]. OpenAI
   Responses endpoints accept ["in_memory"] | ["24h"] when their catalog
   provider row documents [supports_prompt_cache_retention]. All mismatched
   combinations fail closed. *)
let validate_cache_retention (provider : Runtime_schema.provider)
    ~(kind : Llm_provider.Provider_config.provider_kind option)
    ~(model_id : string) ~request_path
    ~supports_extended_cache_ttl
    ~supports_prompt_cache_retention
    ~supports_explicit_cache_opt_out
    ~(prompt_cache_wire : Llm_provider.Capabilities.prompt_cache_wire)
    ~(cache_retention : Runtime_schema.cache_retention option)
  : (resolved_cache_retention, string) result =
  let validate_messages_ttl ~extended ~raw =
    match supports_extended_cache_ttl with
    | true -> Ok { cache_extended_ttl = extended; prompt_cache_retention = None }
    | false ->
      Error
        (Printf.sprintf
           "binding %s.%s declares cache-retention = %S, but provider %S has no catalog-declared extended cache TTL contract"
           provider.id model_id raw provider.id)
  in
  let validate_chat_ttl ~extended ~raw =
    match supports_extended_cache_ttl, prompt_cache_wire with
    | ( true
      , ( Llm_provider.Capabilities.Openrouter_top_level_cache_control
        | Llm_provider.Capabilities.Kimi_prompt_cache_options ) ) ->
      Ok { cache_extended_ttl = extended; prompt_cache_retention = None }
    | true, Llm_provider.Capabilities.No_prompt_cache_wire ->
      Error
        (Printf.sprintf
           "binding %s.%s declares cache-retention = %S, but model %S has no catalog-declared prompt-cache wire contract"
           provider.id model_id raw model_id)
    | true, Llm_provider.Capabilities.Gemini_explicit_cached_content ->
      Error
        (Printf.sprintf
           "binding %s.%s declares cache-retention = %S, but model %S uses Gemini explicit cachedContents rather than Chat Completions cache-retention"
           provider.id model_id raw model_id)
    | false,
      ( Llm_provider.Capabilities.No_prompt_cache_wire
      | Llm_provider.Capabilities.Openrouter_top_level_cache_control
      | Llm_provider.Capabilities.Kimi_prompt_cache_options
      | Llm_provider.Capabilities.Gemini_explicit_cached_content ) ->
      Error
        (Printf.sprintf
           "binding %s.%s declares cache-retention = %S, but protocol %s cannot carry that request policy"
           provider.id model_id raw provider.protocol)
  in
  let is_openai_responses_wire =
    match kind with
    | Some Llm_provider.Provider_config.OpenAI_compat ->
      Llm_provider.Provider_config.request_path_targets_responses_api request_path
    | Some (Anthropic | Kimi | Gemini | Glm | Ollama) | None -> false
  in
  let validate_responses_retention ~wire ~raw =
    if supports_explicit_cache_opt_out
    then
      Error
        (Printf.sprintf
           "binding %s.%s declares cache-retention = %S, but model %S uses OpenAI Responses prompt_cache_options and does not accept legacy prompt_cache_retention"
           provider.id model_id raw model_id)
    else if supports_prompt_cache_retention && is_openai_responses_wire
    then Ok { cache_extended_ttl = false; prompt_cache_retention = Some wire }
    else
      Error
        (Printf.sprintf
           "binding %s.%s declares cache-retention = %S, but provider %S has no catalog-declared OpenAI Responses prompt_cache_retention contract"
           provider.id model_id raw provider.id)
  in
  match cache_retention, provider.api_format with
  | None, _ -> Ok { cache_extended_ttl = false; prompt_cache_retention = None }
  | Some Runtime_schema.Five_minutes, Runtime_schema.Messages_api ->
    validate_messages_ttl ~extended:false ~raw:"5m"
  | Some Runtime_schema.One_hour, Runtime_schema.Messages_api ->
    validate_messages_ttl ~extended:true ~raw:"1h"
  | Some ((Runtime_schema.In_memory | Runtime_schema.Twenty_four_hours) as retention),
    Runtime_schema.Messages_api ->
    Error
      (Printf.sprintf
         "binding %s.%s declares cache-retention = %S, which is only valid on OpenAI Responses; Messages API accepts \"5m\" or \"1h\""
         provider.id model_id (Runtime_schema.cache_retention_to_string retention))
  | Some Runtime_schema.Five_minutes, Runtime_schema.Chat_completions_api ->
    validate_chat_ttl ~extended:false ~raw:"5m"
  | Some Runtime_schema.One_hour, Runtime_schema.Chat_completions_api ->
    validate_chat_ttl ~extended:true ~raw:"1h"
  | Some Runtime_schema.In_memory, Runtime_schema.Chat_completions_api ->
    validate_responses_retention
      ~wire:Llm_provider.Provider_config.Prompt_cache_in_memory
      ~raw:"in_memory"
  | Some Runtime_schema.Twenty_four_hours, Runtime_schema.Chat_completions_api ->
    validate_responses_retention
      ~wire:Llm_provider.Provider_config.Prompt_cache_24h
      ~raw:"24h"
  | Some retention,
    ( Ollama_api | Gemini_api | Vertex_gemini_api
    | Codex_app_server_runtime | Claude_code_runtime
    | Acp_runtime ) ->
    Error
      (Printf.sprintf
         "binding %s.%s declares cache-retention = %S, but protocol %s cannot carry that request policy"
         provider.id model_id (Runtime_schema.cache_retention_to_string retention) provider.protocol)
;;

(* A binding that states no lifetime asks for the one its provider row gives.
   The row speaks for the provider, not for each of its models: a model whose
   wire carries no lifetime is called without one. Nobody stated it, so there
   is nothing to refuse. *)
let requested_cache_retention ~stated ~provider_default validate =
  match stated, provider_default with
  | Some _, (Some _ | None) | None, None -> validate stated
  | None, Some _ ->
    (match validate provider_default with
     | Ok _ as asked -> asked
     | Error (_ : string) -> validate None)
;;

let validate_responses_options (provider : Runtime_schema.provider)
    ~(kind : Llm_provider.Provider_config.provider_kind option)
    ~(model_id : string) ~request_path =
  match provider.store, provider.truncation with
  | None, None -> Ok ()
  | Some _, _ | _, Some _ ->
    (match provider.api_format, kind with
     | ( Runtime_schema.Chat_completions_api
       , Some Llm_provider.Provider_config.OpenAI_compat )
       when Llm_provider.Provider_config.request_path_targets_responses_api request_path ->
       Ok ()
     | ( ( Messages_api | Chat_completions_api | Ollama_api | Gemini_api
         | Vertex_gemini_api | Codex_app_server_runtime
         | Claude_code_runtime | Acp_runtime )
       , ( Some (OpenAI_compat | Anthropic | Kimi | Gemini | Glm | Ollama) | None ) ) ->
       Error
         (Printf.sprintf
            "binding %s.%s declares OpenAI Responses store/truncation policy, but \
             provider %S (protocol %s, path %S) does not target the OpenAI Responses wire"
            provider.id model_id provider.id provider.protocol request_path))
;;

let validate_explicit_context_cache_ttl_s (provider : Runtime_schema.provider)
    ~(spec : Runtime_schema.model_spec)
    ~(prompt_cache_wire : Llm_provider.Capabilities.prompt_cache_wire)
  : (int option, string) result =
  match provider.api_format with
  | Runtime_schema.Gemini_api | Runtime_schema.Vertex_gemini_api ->
    (match spec.explicit_context_cache_ttl_s, provider.explicit_context_cache_ttl_s with
     | Some ttl_s, _ ->
       (match prompt_cache_wire with
        | Llm_provider.Capabilities.Gemini_explicit_cached_content -> Ok (Some ttl_s)
        | Llm_provider.Capabilities.No_prompt_cache_wire
        | Llm_provider.Capabilities.Openrouter_top_level_cache_control
        | Llm_provider.Capabilities.Kimi_prompt_cache_options ->
          Error
            (Printf.sprintf
               "binding %s.%s declares explicit-context-cache-ttl-s = %d, but model %S \
                does not support Gemini explicit cachedContents"
               provider.id spec.id ttl_s spec.api_name))
     | None, Some ttl_s ->
       (match prompt_cache_wire with
        | Llm_provider.Capabilities.Gemini_explicit_cached_content -> Ok (Some ttl_s)
        | Llm_provider.Capabilities.No_prompt_cache_wire
        | Llm_provider.Capabilities.Openrouter_top_level_cache_control
        | Llm_provider.Capabilities.Kimi_prompt_cache_options -> Ok None)
     | None, None -> Ok None)
  | Messages_api | Chat_completions_api | Ollama_api
  | Codex_app_server_runtime | Claude_code_runtime
  | Acp_runtime ->
    (match spec.explicit_context_cache_ttl_s, provider.explicit_context_cache_ttl_s with
     | None, None -> Ok None
     | Some _, _ | _, Some _ ->
       Error
         (Printf.sprintf
            "binding %s.%s declares explicit-context-cache-ttl-s, but protocol %s \
             does not support Gemini explicit cachedContents"
            provider.id spec.id provider.protocol))
;;

(* Only an ACP host whose driver takes it compacts its own session at a point
   MASC passes. Anywhere else the key would reach no process, so the binding
   is refused instead of leaving the operator's point unused. *)
let validate_agent_compaction_threshold (provider : Runtime_schema.provider)
    ~(spec : Runtime_schema.model_spec)
  : (unit, string) result =
  match spec.agent_compaction_threshold with
  | None -> Ok ()
  | Some _ ->
    (match provider.api_format with
     | Runtime_schema.Acp_runtime ->
       (match provider.acp with
        | Some options when Runtime_acp_client.takes_compaction_point options.driver -> Ok ()
        | Some options ->
          Error
            (Printf.sprintf
               "model %S declares agent-compaction-threshold, but the %s host takes no \
                compaction point"
               spec.id
               (Runtime_acp_client.driver_to_string options.driver))
        (* [acp_execution] refuses a provider without ACP options. *)
        | None -> Ok ())
     | Messages_api | Chat_completions_api | Ollama_api | Gemini_api | Vertex_gemini_api
     | Codex_app_server_runtime | Claude_code_runtime ->
       Error
         (Printf.sprintf
            "model %S declares agent-compaction-threshold, but protocol %s starts no \
             ACP host to take it"
            spec.id
            provider.protocol))
;;

let validate_provider_routing_filter (provider : Runtime_schema.provider)
    ~(model_id : string) ~supports_provider_routing_filter
    ~(provider_only : string list) ~(provider_ignore : string list) =
  match provider_only, provider_ignore with
  | [], [] -> Ok ()
  | _ :: _, _ | _, _ :: _ ->
    (match provider.api_format with
     | Runtime_schema.Chat_completions_api ->
       (match supports_provider_routing_filter with
        | true -> Ok ()
        | false ->
          Error
            (Printf.sprintf
               "binding %s.%s declares provider-only/provider-ignore, but provider %S has no catalog-declared provider routing filter contract"
               provider.id model_id provider.id))
     | Messages_api | Ollama_api | Gemini_api | Vertex_gemini_api
     | Codex_app_server_runtime | Claude_code_runtime
     | Acp_runtime ->
       Error
         (Printf.sprintf
            "binding %s.%s declares provider-only/provider-ignore, but protocol %s cannot carry that request policy"
            provider.id model_id provider.protocol))
;;

(* How the requests for one model go out at one endpoint, as the catalog and the
   declaration say it. No credential is read. *)
type resolved_model =
  { kind : Llm_provider.Provider_config.provider_kind
  ; request_path : string
  ; request_policy : Llm_provider.Capabilities.request_policy
  ; capabilities_override : Llm_provider.Capabilities.capabilities option
  ; anthropic_thinking_control_override :
      Llm_provider.Capabilities.anthropic_thinking_control option
  }

let resolve_model ~declarations ~declaration ~base_url (provider : Runtime_schema.provider)
    (spec : Runtime_schema.model_spec) =
  let open Result.Syntax in
  let* kind = provider_kind_for_http_provider ?declaration provider in
  (* Vertex AI serves the canonical Gemini model catalog without duplicating
     [serves_bare_models] onto a second [models.toml] provider row. When a
     [vertex-gemini] provider omits [catalog-provider] and has no matching
     provider row of its own, resolve capabilities against the canonical
     ["gemini"] provider row so Gemini 3 models inherit
     [Gemini_explicit_cached_content] while Gemini 4 rows keep
     [No_prompt_cache_wire]. *)
  let capability_provider_id =
    match provider.api_format, declaration, provider.catalog_provider with
    | Runtime_schema.Vertex_gemini_api, None, None -> "gemini"
    | Runtime_schema.Vertex_gemini_api, (Some _ | None), (Some _ | None)
    | ( ( Runtime_schema.Messages_api
        | Runtime_schema.Chat_completions_api
        | Runtime_schema.Ollama_api
        | Runtime_schema.Gemini_api
        | Runtime_schema.Codex_app_server_runtime
        | Runtime_schema.Claude_code_runtime
        | Runtime_schema.Acp_runtime )
      , _
      , _ ) -> Runtime_schema.catalog_provider_id provider
  in
  let request_policy =
    Llm_provider.Capabilities.resolve_snapshot_request_policy
      ~snapshot:declarations
      ~wire:kind
      ~provider_id:capability_provider_id
      ~model_id:spec.api_name
  in
  let request_path = request_path_for_http_provider ~provider ~declaration ~kind ~base_url in
  let+ anthropic_thinking_control_override =
    anthropic_thinking_control_override_of_model_spec
      ~wire:kind
      ~provider_id:provider.id
      ~request_policy
      spec
  in
  { kind
  ; request_path
  ; request_policy
  ; capabilities_override =
      model_capabilities_override_of_model_spec
        ~wire:kind
        ~request_policy:
          (Llm_provider.Provider_config.request_policy_for_http ~kind ~request_path request_policy)
        spec
  ; anthropic_thinking_control_override
  }
;;

let has_model_row request_policy =
  match Llm_provider.Capabilities.request_policy_catalog_answer request_policy with
  | Llm_provider.Capabilities.Model_row _ -> true
  | Llm_provider.Capabilities.Provider_preset _ | Llm_provider.Capabilities.No_catalog_answer ->
    false
;;

let reasoning_uncontrolled (spec : Runtime_schema.model_spec) =
  match spec.thinking_control with
  | Uncontrolled -> true
  | As_supported | Switched _ -> false
;;

let provider_config_from_declared_provider ?person_account ?binding_max_context ?keep_alive ?num_ctx ?repeat_penalty
    ?max_tokens
    ?repeat_last_n ?return_progress
    ?max_concurrent_requests
    ?cache_retention
    ?(provider_only = [])
    ?(provider_ignore = [])
    ~declarations
    ~disable_parallel_tool_use
    (provider : Runtime_schema.provider) (spec : Runtime_schema.model_spec)
  : (provider_materialization, string) result =
  (* Resolve deployment scope before synthesizing custom-model capabilities:
     their max_context is this declaration, not a second independent hard cap.
     Known catalog rows remain unchanged and still clamp the selected value. *)
  let selected_context =
    Runtime_context_laws.declared binding_max_context provider.max_context spec.max_context
  in
  let spec = { spec with max_context = Option.map snd selected_context } in
  (* The provider's run limit orders the queue for its permits. A binding
     without [max-concurrent] runs outside that queue, so it carries no run
     limit; runtime_toml refuses a run limit that no binding can use. *)
  let admission_priority_run_limit =
    match max_concurrent_requests with
    | Some _ -> provider.admission_priority_run_limit
    | None -> None
  in
  let open Result.Syntax in
  let* () = validate_parallel_tool_policy provider ~model_id:spec.id
      ~supports_parallel_tool_suppression:(Declarations.supports_parallel_tool_suppression
        declarations ~provider_id:(Runtime_schema.catalog_provider_id provider))
      ~disable_parallel_tool_use in
  let* () = validate_provider_routing_filter provider ~model_id:spec.id
      ~supports_provider_routing_filter:(Declarations.supports_provider_routing_filter
        declarations ~provider_id:(Runtime_schema.catalog_provider_id provider))
      ~provider_only
      ~provider_ignore in
  let* declaration =
    Result.map_error (catalog_row_refusal_text provider) (catalog_declaration declarations provider)
  in
  match provider.transport with
  | Http base_url ->
    let base_url = Host_address.normalize_loopback_base_url base_url in
    let open Result.Syntax in
    let* auth_scheme, credential_source =
      match provider.api_format with
      | Vertex_gemini_api ->
        let* _ = Llm_provider.Vertex_endpoint.parse_base_url base_url in
        (match provider.credentials with
         | Some _ -> Error "vertex-gemini uses Google Application Default Credentials, not a saved API key"
         | None -> Ok (Llm_provider.Provider_config.Bearer_token, Runtime_google_adc.credential_source ()))
      | Messages_api | Chat_completions_api | Ollama_api | Gemini_api
      | Codex_app_server_runtime | Claude_code_runtime
      | Acp_runtime ->
        Ok (Llm_provider.Provider_config.Provider_default, Llm_provider.Provider_config.Static_credential)
    in
    (match resolve_model ~declarations ~declaration ~base_url provider spec with
     | Ok
         { kind
         ; request_path
         ; request_policy
         ; capabilities_override = model_capabilities_override
         ; anthropic_thinking_control_override = model_anthropic_thinking_control_override
         } ->
       if has_model_row request_policy
       then
         Option.iter (warn_for_dropped_model_capabilities ~model_name:spec.id) spec.capabilities;
       let catalog_capabilities =
         Llm_provider.Capabilities.request_policy_capabilities request_policy in
       let prompt_cache_wire =
         match catalog_capabilities with
         | Some caps -> caps.Llm_provider.Capabilities.prompt_cache_wire
         | None -> Llm_provider.Capabilities.No_prompt_cache_wire
       in
       let supports_explicit_cache_opt_out =
         match catalog_capabilities with
         | Some caps -> caps.Llm_provider.Capabilities.supports_explicit_cache_opt_out
         | None -> false
       in
       let* { cache_extended_ttl; prompt_cache_retention } =
         requested_cache_retention ~stated:cache_retention
           ~provider_default:(Declarations.default_cache_retention
             declarations ~provider_id:(Runtime_schema.catalog_provider_id provider))
           (fun cache_retention ->
              validate_cache_retention provider ~kind:(Some kind) ~model_id:spec.id
                ~request_path
                ~supports_extended_cache_ttl:(Declarations.supports_extended_cache_ttl
                  declarations ~provider_id:(Runtime_schema.catalog_provider_id provider))
                ~supports_prompt_cache_retention:(Declarations.supports_prompt_cache_retention
                  declarations ~provider_id:(Runtime_schema.catalog_provider_id provider))
                ~supports_explicit_cache_opt_out
                ~prompt_cache_wire
                ~cache_retention)
       in
       let* () =
         validate_responses_options provider ~kind:(Some kind) ~model_id:spec.id ~request_path
       in
       let* explicit_context_cache_ttl_s =
         validate_explicit_context_cache_ttl_s provider ~spec ~prompt_cache_wire
       in
       let* () = validate_agent_compaction_threshold provider ~spec in
       let* max_context =
         effective_context_override ~provider_id:provider.id ~model_id:spec.id
           ~catalog_capabilities ~model_capabilities_override selected_context
       in
       let api_key, admission =
         match person_account with
         | Some provider_account_id ->
           ( Llm_provider.Secret.empty
           , Runtime_credential_selection.person_key_admission
               ~provider_id:provider.id
               ~provider_account_id )
         | None ->
           let (credential : Runtime_credential_selection.materialized) =
             materialize_credentials_from_declaration
               ~provider_id:provider.id
               ~declaration
               ~credential:provider.credentials
           in
           credential.api_key, credential.admission
       in
       let* generation_authority = match person_account, provider.shared_dispatch, provider.admission_account with
         | Some _, _, _ | None, None, _ -> Ok None
         | None, Some config, Some account
           when Llm_provider.Provider_config.supports_shared_generation_dispatch ~kind ~request_path ->
           Ok (Some (Runtime_generation_dispatch.bind config ~account))
         | None, Some _, (None | Some _) ->
           Error "A shared dispatch binding requires a named service account using native Ollama or OpenAI Responses"
       in
       let default_headers = Provider_binding.default_headers_for_kind kind in
       let custom_headers =
         match person_account, provider.headers with
         | Some (_ : Authz_types.Provider_account_id.t), (None | Some _) -> []
         | None, None -> []
         | None, Some headers ->
           List.filter (fun (key, _) -> not (is_auth_header_key key)) headers
       in
       (* TOML-declared custom headers override generated non-auth headers by
          key. Auth is carried only by [api_key] and is merged by AGENT_CORE at HTTP
          request time, so [Provider_config.headers] does not duplicate secrets. *)
       let custom_keys = List.map (fun (key, _) -> normalize_header_key key) custom_headers in
       let headers =
         custom_headers
         @ List.filter
             (fun (key, _) -> not (List.mem (normalize_header_key key) custom_keys))
             default_headers
       in
       let provider_config =
         Llm_provider.Provider_config.make
            ~kind
            (* [provider_id] is the catalog row this provider speaks as: the
               runtime.toml [providers.<id>] table name, or its [catalog-provider]
               for an account of a catalog provider. The account keeps its own id
               in the credential admission and quota scope above. It is
               the capability-catalog qualification key: [capability_provider_label]
               prefers it over the wire [kind], so provider-qualified catalog rows
               ([provider_name = "<id>"]) resolve per declared provider instead of
               collapsing every OpenAI-compatible endpoint into the "openai_compat"
               label (which no catalog row carries — the 2026-07-15 boot-gate
               wipeout). AGENT_CORE's own binding layer passes it the same way
               (provider_runtime_binding.ml [runtime_binding_provider_config]). *)
            ~provider_id:(Runtime_schema.catalog_provider_id provider)
            ~model_id:spec.api_name
            ~base_url
            ~api_key:(api_key :> string)
            ~auth_scheme
            ~credential_source
            ~headers
            ~request_path
            ~disable_parallel_tool_use
            ~cache_extended_ttl
            ?prompt_cache_retention
            ?store:provider.store
            ?truncation:provider.truncation
            ?explicit_context_cache_ttl_s
            ~provider_only
            ~provider_ignore
            ?max_context
            ?model_capabilities_override
            ?model_anthropic_thinking_control_override
            ?temperature:spec.temperature
            ?top_p:spec.top_p
            ?top_k:spec.top_k
            ?min_p:spec.min_p
            (* The declared effort is the only control this dialect has: under
               [Reasoning_effort] the wire field comes from here, not from
               [enable_thinking] (reasoning_dialect.ml: Chat_completions,
               Reasoning_effort -> normalized_effort_field). Without this the
               model row could name an effort that no HTTP request ever read,
               which is how a model whose endpoint does honour the control was
               left reasoning on every turn. Official-client runtimes read the
               same field through Runtime_inference.resolve_reasoning_effort. *)
            ?reasoning_effort:spec.reasoning_effort
            (* Paired with the effort above: on a wire that turns reasoning on when the
               request carries no control, one of the two has to be said. This is the
               row saying it rides the provider default on purpose. *)
            ~reasoning_uncontrolled:(reasoning_uncontrolled spec)
            ?keep_alive
            ?num_ctx
            ?repeat_penalty
            ?repeat_last_n
            ?return_progress
            ?connect_timeout_s:provider.connect_timeout_s
            ?max_concurrent_requests
            ?admission_account:provider.admission_account
            ?generation_authority
            ?admission_priority_run_limit
            ?max_tokens
            ()
       |> Llm_provider.Provider_config.with_request_policy request_policy
       in
       Ok
         { provider_config
         ; credential_admission = admission
         ; has_catalog_model_row = has_model_row request_policy
         }
     | Error reason -> Error reason)
  | Cli _ ->
    Error (Printf.sprintf
      "provider %S uses protocol %s over a CLI transport; an HTTP binding is required"
      provider.id provider.protocol)
;;

type http_request =
  { config : Llm_provider.Provider_config.t
  ; has_catalog_model_row : bool
  }

let http_request ?declarations (provider : Runtime_schema.provider) (spec : Runtime_schema.model_spec) =
  let open Result.Syntax in
  let declarations =
    match declarations with
    | Some selected -> selected
    | None -> Declarations.current ()
  in
  let* declaration =
    Result.map_error (catalog_row_refusal_text provider) (catalog_declaration declarations provider)
  in
  let* base_url =
    match provider.transport with
    | Http base_url -> Ok (Host_address.normalize_loopback_base_url base_url)
    | Cli _ -> Error (Printf.sprintf "provider %S is a command, not an HTTP endpoint" provider.id)
  in
  let+ { kind
       ; request_path
       ; request_policy
       ; capabilities_override
       ; anthropic_thinking_control_override
       }
    =
    resolve_model ~declarations ~declaration ~base_url provider spec
  in
  { config =
      Llm_provider.Provider_config.make
        ~kind
        ~provider_id:(Runtime_schema.catalog_provider_id provider)
        ~model_id:spec.api_name
        ~base_url
        ~request_path
        ?model_capabilities_override:capabilities_override
        ?model_anthropic_thinking_control_override:anthropic_thinking_control_override
        ?reasoning_effort:spec.reasoning_effort
        ~reasoning_uncontrolled:(reasoning_uncontrolled spec)
        ()
      |> Llm_provider.Provider_config.with_request_policy request_policy
  ; has_catalog_model_row = has_model_row request_policy
  }
;;

let http_model_declares_tools provider spec =
  Result.map
    (fun { config; has_catalog_model_row = _ } ->
       let capabilities, (_ : Llm_provider.Provider_config.capability_source) =
         Llm_provider.Provider_config.resolve_request_capabilities config
       in
       capabilities.supports_tools)
    (http_request provider spec)
;;

(* Materialize the exact HTTP binding and its credential authority together. *)
let materialize_provider_binding_with ~person_account ~construction (cfg : Runtime_schema.config) (binding : Runtime_schema.binding)
    : (provider_materialization, string) result =
  match Runtime_schema.model_of_binding cfg binding with
  | None -> Error (Printf.sprintf "model not found: %s" binding.model_id)
  | Some spec ->
    let spec = Runtime_binding_effort.apply binding spec in
    (match Runtime_schema.provider_of_id cfg binding.provider_id with
     | None -> Error (Printf.sprintf "provider not found: %s" binding.provider_id)
     | Some provider ->
       let declarations = Lazy.Mutexed.force construction in
       (* [provider_config_from_declared_provider] already returns the concrete
          reason (e.g. "provider ... uses protocol messages-http, which the
          runtime adapter cannot build a provider_config for ..."); propagate it
          verbatim instead of collapsing to a generic "resolution failed" that
          hid which provider/protocol was unmapped. *)
       provider_config_from_declared_provider
         ?person_account
         ~declarations
         ?binding_max_context:binding.max_context
         ?keep_alive:binding.keep_alive
         ?num_ctx:binding.num_ctx
         ?repeat_penalty:binding.repeat_penalty
         ?repeat_last_n:binding.repeat_last_n
         ?return_progress:binding.return_progress
         ?max_concurrent_requests:binding.max_concurrent
         ?cache_retention:binding.cache_retention
         ~provider_only:binding.provider_only
         ~provider_ignore:binding.provider_ignore
         ~disable_parallel_tool_use:binding.disable_parallel_tool_use
         ?max_tokens:binding.max_tokens
         provider
         spec)
;;

let materialize_provider_binding ~construction cfg binding =
  materialize_provider_binding_with ~person_account:None ~construction cfg binding
;;

(* The official-client executions spawn the path
   {!Runtime_official_cli_install.locate} finds for the configured command:
   on PATH as the shell finds it, else in the vendor installer's directory
   when the command is the client's own name. Found here, at materialization,
   for the seed's [command = "claude"] and the wizard's stored path alike; a
   client nowhere at that time is spawned as configured and the spawn names
   it. Before this the runtime spawned the configured name through PATH
   alone, so a shell without ~/.local/bin on PATH -- the one the installer was
   run from -- could pick the client in the wizard and then fail to start it
   (masc #37747). *)
let validate_codex_provider (provider : Runtime_schema.provider) =
  match provider.transport with
  | Http _ ->
    Error
      (Printf.sprintf
         "provider %S uses protocol codex-app-server but declares an HTTP endpoint; \
          an official Codex CLI command is required"
         provider.id)
  | Cli command when String.trim command = "" ->
    Error (Printf.sprintf "provider %S declares an empty Codex CLI command" provider.id)
  | Cli command ->
    (match provider.credentials with
     | Some _ ->
       Error
         (Printf.sprintf
            "provider %S uses codex-app-server and must not declare credentials; \
             the official Codex client owns subscription login"
            provider.id)
     | None -> Ok command)
;;

let official_cli_path client ~command =
  Runtime_official_cli_install.spawn_path client ~command
  |> Result.map_error Runtime_official_cli_install.path_error_message
;;

(* The account keeps its runtimes: the table names what they are of, and only
   their own calls are refused. *)
let seal_unread_account ~client ~key_file (provider : Runtime_schema.provider) why =
  let declaration = provider.account_home in
  Runtime_official_account.resolve_home ~client ~declaration
  |> Result.map (fun home ->
    Runtime_account_access.seal_unread
      ~client
      ~provider_id:provider.id
      ~home
      ~home_is_declared:(Option.is_some declaration)
      ~key_file
      why)
;;

let codex_app_server_execution (provider : Runtime_schema.provider)
    (spec : Runtime_schema.model_spec) : (Runtime_execution.t, string) result =
  let open Result.Syntax in
  let* command = validate_codex_provider provider in
  let* cli_path = official_cli_path Codex ~command in
  let* account_home =
    match
      Runtime_official_account.capture_home ~client:Codex ~declaration:provider.account_home
    with
    | Ok captured -> Ok (Runtime_account_access.seal captured)
    | Error (Runtime_official_account.Home_not_read detail) ->
      seal_unread_account
        ~client:Codex
        ~key_file:None
        provider
        (Runtime_account_fault.Home_config detail)
    | Error (Runtime_official_account.Home_not_captured detail) -> Error detail
  in
  Ok
    (Runtime_execution.Codex_app_server
       { cli_path
       ; account_home
       ; model = Some spec.api_name
       ; timeout_s = Runtime_codex_app_server.default_admission_timeout_s
       })
;;

let codex_app_server_person_execution
    ~provider_account_id
    ~integration_id
    ~account_home
    (provider : Runtime_schema.provider)
    (spec : Runtime_schema.model_spec)
  : (Runtime_execution.t, string) result
  =
  let open Result.Syntax in
  let* command = validate_codex_provider provider in
  let* cli_path = official_cli_path Codex ~command in
  let* home = Runtime_account_home.of_string account_home in
  Ok
    (Runtime_execution.Codex_app_server
       { cli_path
       ; account_home =
           Runtime_account_access.seal_person
             ~client:Codex
             ~provider_account_id
             ~integration_id
             ~account_home:home
       ; model = Some spec.api_name
       ; timeout_s = Runtime_codex_app_server.default_admission_timeout_s
       })
;;

type claude_credential =
  | No_claude_credential
  | Key_file of string

let validate_claude_provider (provider : Runtime_schema.provider) =
  match provider.transport with
  | Http _ ->
    Error
      (Printf.sprintf
         "provider %S uses protocol claude-code but declares an HTTP endpoint; \
          an official Claude Code CLI command is required"
         provider.id)
  | Cli command when String.trim command = "" ->
    Error
      (Printf.sprintf
         "provider %S declares an empty Claude Code CLI command"
         provider.id)
  | Cli command ->
    (match provider.credentials with
     | Some (Runtime_schema.Env _ | Runtime_schema.Inline _) ->
       Error
         (Printf.sprintf
            "provider %S uses claude-code and declares a credential that is not a file; \
             the official Claude Code client owns subscription login, and an API key \
             is declared as a file"
            provider.id)
     | None -> Ok (command, No_claude_credential)
     | Some (Runtime_schema.File path) -> Ok (command, Key_file path))
;;

let claude_code_execution_of ~cli_path ~account_home ~(spec : Runtime_schema.model_spec) =
  Runtime_execution.Claude_code
    { cli_path
    ; account_home
    ; model = Some spec.api_name
    ; timeout_s = Runtime_claude_code.default_admission_timeout_s
    }
;;

let claude_code_execution (provider : Runtime_schema.provider)
    (spec : Runtime_schema.model_spec) : (Runtime_execution.t, string) result =
  let open Result.Syntax in
  let* command, credential = validate_claude_provider provider in
  let* cli_path = official_cli_path Claude ~command in
  match credential with
  | No_claude_credential ->
    let* captured = Runtime_official_account.capture ~client:Claude_code ~declaration:provider.account_home in
    Ok (claude_code_execution_of ~cli_path ~account_home:(Runtime_account_access.seal captured) ~spec)
  | Key_file path ->
    (* The key goes the way of the declaration of the provider (RFC
       a-persons-api-key-is-their-own-provider-account 3.4): read by the
       check of every credential file, captured with the account, and
       handed to a child only by [Runtime_account_access.authorize]. A
       person's key account is made here too, on its file under
       .masc/accounts, so where the file is says nothing yet: only
       [authorize] knows who asks (issue #57142). *)
    (match
       Runtime_official_account.capture_on_key
         ~declaration:provider.account_home
         ~key_file:path
     with
     | Ok captured ->
       Ok (claude_code_execution_of ~cli_path ~account_home:(Runtime_account_access.seal captured) ~spec)
     | Error (Runtime_official_account.Key_not_read error) ->
       let+ account_home =
         seal_unread_account
           ~client:Claude_code
           ~key_file:(Some path)
           provider
           (Runtime_account_fault.Key_file error)
       in
       claude_code_execution_of ~cli_path ~account_home ~spec
     | Error (Runtime_official_account.Key_not_captured detail) -> Error detail)
;;

let claude_code_person_execution
    ~provider_account_id
    ~integration_id
    ~account_home
    (provider : Runtime_schema.provider)
    (spec : Runtime_schema.model_spec)
  : (Runtime_execution.t, string) result
  =
  let open Result.Syntax in
  let* command, credential = validate_claude_provider provider in
  match credential with
  | Key_file _ ->
    Error
      (Printf.sprintf
         "provider %S uses claude-code for a person account and must not declare \
          credentials in runtime configuration"
         provider.id)
  | No_claude_credential ->
    let* cli_path = official_cli_path Claude ~command in
    let* home = Runtime_account_home.of_string account_home in
    let account_home =
      Runtime_account_access.seal_person
        ~client:Claude_code
        ~provider_account_id
        ~integration_id
        ~account_home:home
    in
    Ok (claude_code_execution_of ~cli_path ~account_home ~spec)
;;

let acp_execution (provider : Runtime_schema.provider)
    (spec : Runtime_schema.model_spec) : (Runtime_execution.t, string) result =
  match provider.transport with
  | Http _ ->
    Error
      (Printf.sprintf
         "provider %S uses protocol acp but declares an HTTP endpoint; a CLI command is required"
         provider.id)
  | Cli command when String.trim command = "" ->
    Error (Printf.sprintf "provider %S declares an empty ACP CLI command" provider.id)
  | Cli command ->
    let make_acp_execution (options : Runtime_schema.acp_options) ~oauth_source =
      let open Result.Syntax in
      let install_client = Runtime_acp_client.install_client_of_driver options.driver in
      let+ cli_path = official_cli_path install_client ~command in
      Runtime_execution.Acp
        { driver = options.driver
        ; cli_path
        ; args = options.args
        ; strip_env = options.strip_env
        ; skills_dirs = options.skills_dirs
        ; model = Runtime_acp_client.model_selection_of_string spec.api_name
        ; effort =
            Runtime_acp_client.resolve_effective_effort
              ?model_effort:spec.reasoning_effort
              ?provider_effort:options.effort
              ()
        ; mode = options.mode
        ; contributor_mode = options.contributor_mode
        ; oauth_source
        }
    in
    (match provider.acp, provider.credentials with
     | None, (None | Some (Env _ | Inline _ | File _)) ->
       Error (Printf.sprintf "provider %S uses protocol acp without typed ACP options" provider.id)
     | Some _, Some (Env _ | Inline _) ->
       Error
         (Printf.sprintf
            "provider %S uses protocol acp and accepts only a file credential (or none)"
            provider.id)
     | Some _, Some (File path) when Filename.is_relative path ->
       Error
         (Printf.sprintf
            "provider %S uses protocol acp with a relative credential path %S"
            provider.id
            path)
     | Some options, Some (File path) -> make_acp_execution options ~oauth_source:(Some path)
     | Some options, None -> make_acp_execution options ~oauth_source:None)
;;

let refuse_anthropic_thinking_control_on_official_client
      (provider : Runtime_schema.provider)
      (spec : Runtime_schema.model_spec)
  =
  match provider.Runtime_schema.api_format with
  | Runtime_schema.Codex_app_server_runtime
  | Runtime_schema.Claude_code_runtime
  | Runtime_schema.Acp_runtime ->
    (match
       Option.bind spec.Runtime_schema.capabilities (fun caps ->
         caps.Runtime_schema.anthropic_thinking_control)
     with
     | None -> Ok ()
     | Some _ ->
       Error
         (Printf.sprintf
            "binding %s.%s declares anthropic-thinking-control, but only the Anthropic \
             wire reads it (this binding is an official-client runtime)"
            provider.Runtime_schema.id
            spec.Runtime_schema.id))
  | Runtime_schema.Messages_api
  | Runtime_schema.Chat_completions_api
  | Runtime_schema.Ollama_api
  | Runtime_schema.Gemini_api
  | Runtime_schema.Vertex_gemini_api -> Ok ()
;;

let validate_official_binding
    (provider : Runtime_schema.provider)
    (spec : Runtime_schema.model_spec)
    (binding : Runtime_schema.binding)
  =
  let open Result.Syntax in
  let* () =
    match provider.api_format with
    | Messages_api | Chat_completions_api | Ollama_api | Gemini_api | Vertex_gemini_api -> Ok ()
    | Codex_app_server_runtime | Claude_code_runtime | Acp_runtime ->
      let* () =
        validate_parallel_tool_policy provider ~model_id:binding.model_id
          ~supports_parallel_tool_suppression:false
          ~disable_parallel_tool_use:binding.disable_parallel_tool_use
      in
      (* An official client writes its own cache breakpoints, so a
         declared lifetime would reach no request. *)
      let* (_ : resolved_cache_retention) =
        validate_cache_retention provider ~kind:None ~model_id:binding.model_id
          ~request_path:""
          ~supports_extended_cache_ttl:false
          ~supports_prompt_cache_retention:false
          ~supports_explicit_cache_opt_out:false
          ~prompt_cache_wire:Llm_provider.Capabilities.No_prompt_cache_wire
          ~cache_retention:binding.cache_retention
      in
      let* () =
        validate_responses_options provider ~kind:None ~model_id:binding.model_id ~request_path:""
      in
      let* (_ : int option) =
        validate_explicit_context_cache_ttl_s provider ~spec
          ~prompt_cache_wire:Llm_provider.Capabilities.No_prompt_cache_wire
      in
      let* () = validate_agent_compaction_threshold provider ~spec in
      validate_provider_routing_filter provider ~model_id:binding.model_id
        ~supports_provider_routing_filter:false
        ~provider_only:binding.provider_only
        ~provider_ignore:binding.provider_ignore
  in
  refuse_anthropic_thinking_control_on_official_client provider spec
;;

let validate_official_subscription_declaration
      (provider : Runtime_schema.provider)
      (spec : Runtime_schema.model_spec)
      (binding : Runtime_schema.binding)
  =
  let open Result.Syntax in
  let* () = validate_official_binding provider spec binding in
  (* Subscription verification substitutes the person's credentials for the
     template's. Here only the declaration is known, before account lookup. *)
  let provider = { provider with credentials = None } in
  match provider.api_format with
  | Codex_app_server_runtime -> Result.map (fun (_ : string) -> ()) (validate_codex_provider provider)
  | Claude_code_runtime ->
    Result.map (fun (_ : string * claude_credential) -> ()) (validate_claude_provider provider)
  | Acp_runtime | Messages_api | Chat_completions_api
  | Ollama_api | Gemini_api | Vertex_gemini_api -> Error "not a person subscription runtime"
;;

let official_execution_materialization result =
  Result.map
    (fun execution ->
       { execution; credential_admission = None; has_catalog_model_row = false })
    result
;;

let materialize_execution ~construction (cfg : Runtime_schema.config) (binding : Runtime_schema.binding)
    : (execution_materialization, string) result =
  match Runtime_schema.model_of_binding cfg binding with
  | None -> Error (Printf.sprintf "model not found: %s" binding.model_id)
  | Some spec ->
    let spec = Runtime_binding_effort.apply binding spec in
    (match Runtime_schema.provider_of_id cfg binding.provider_id with
     | None -> Error (Printf.sprintf "provider not found: %s" binding.provider_id)
     | Some provider ->
       let open Result.Syntax in
       let* () = validate_official_binding provider spec binding in
       (match provider.api_format with
        | Runtime_schema.Codex_app_server_runtime ->
          official_execution_materialization (codex_app_server_execution provider spec)
        | Runtime_schema.Claude_code_runtime ->
          official_execution_materialization (claude_code_execution provider spec)
        | Runtime_schema.Acp_runtime ->
          official_execution_materialization (acp_execution provider spec)
        | Messages_api | Chat_completions_api | Ollama_api | Gemini_api | Vertex_gemini_api ->
          Result.map
            (fun (selected : provider_materialization) ->
              {execution=Runtime_execution.Agent_core
                  (Runtime_account_access.seal_api selected.provider_config);
               credential_admission=Some selected.credential_admission;
               has_catalog_model_row=selected.has_catalog_model_row})
            (materialize_provider_binding ~construction cfg binding)))
;;

let materialize_person_execution
    ~construction
    ~provider_account_id
    ~integration_id
    ~account_home
    (cfg : Runtime_schema.config)
    (binding : Runtime_schema.binding)
  : (execution_materialization, string) result
  =
  match Runtime_schema.model_of_binding cfg binding with
  | None -> Error (Printf.sprintf "model not found: %s" binding.model_id)
  | Some spec ->
    let spec = Runtime_binding_effort.apply binding spec in
    (match Runtime_schema.provider_of_id cfg binding.provider_id with
     | None -> Error (Printf.sprintf "provider not found: %s" binding.provider_id)
     | Some provider ->
       (match provider.credentials with
        | Some _ ->
          Error
            (Printf.sprintf
               "provider %S declares credentials and cannot build a person runtime"
               provider.id)
        | None ->
          let open Result.Syntax in
          (match provider.api_format, account_home with
           | ( ( Runtime_schema.Codex_app_server_runtime
               | Runtime_schema.Claude_code_runtime )
             , None ) ->
             Error
               (Printf.sprintf
                  "provider %S uses protocol %s and requires an account home"
                  provider.id
                  provider.protocol)
           | Runtime_schema.Codex_app_server_runtime, Some home ->
             let* () = validate_official_binding provider spec binding in
             official_execution_materialization
               (codex_app_server_person_execution
                  ~provider_account_id
                  ~integration_id
                  ~account_home:home
                  provider
                  spec)
           | Runtime_schema.Claude_code_runtime, Some home ->
             let* () = validate_official_binding provider spec binding in
             official_execution_materialization
               (claude_code_person_execution
                  ~provider_account_id
                  ~integration_id
                  ~account_home:home
                  provider
                  spec)
           | ( ( Runtime_schema.Messages_api
               | Runtime_schema.Chat_completions_api
               | Runtime_schema.Ollama_api
               | Runtime_schema.Gemini_api )
             , Some (_ : string) ) ->
             Error
               (Printf.sprintf
                  "provider %S uses HTTP protocol %s and has no CLI account home"
                  provider.id
                  provider.protocol)
           | ( ( Runtime_schema.Messages_api
               | Runtime_schema.Chat_completions_api
               | Runtime_schema.Ollama_api
               | Runtime_schema.Gemini_api )
             , None ) ->
             let clean_cfg =
               { cfg with
                 providers =
                   List.map
                     (fun (p : Runtime_schema.provider) ->
                        if String.equal p.id provider.id
                        then { p with account_home = None; headers = None }
                        else p)
                     cfg.providers
               }
             in
             Result.map
               (fun (selected : provider_materialization) ->
                  { execution =
                      Runtime_execution.Agent_core
                        (Runtime_account_access.seal_person_api
                           ~provider_account_id
                           selected.provider_config)
                  ; credential_admission = Some selected.credential_admission
                  ; has_catalog_model_row = selected.has_catalog_model_row
                  })
               (materialize_provider_binding_with
                  ~person_account:(Some provider_account_id)
                  ~construction
                  clean_cfg
                  binding)
           | ( ( Runtime_schema.Acp_runtime
               | Runtime_schema.Vertex_gemini_api )
             , (None | Some (_ : string)) ) ->
             Error
               (Printf.sprintf
                  "provider %S uses protocol %s and cannot build a person runtime"
                  provider.id
                  provider.protocol))))
;;
