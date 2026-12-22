(** Self-standing Runtime configuration types.

    Provider × Model × Binding declarative schema, as types owned by
    [lib/runtime/]. The routing layers (aliases, routes/profiles, and the
    strategy ADT) are intentionally NOT modelled: a Runtime is a single
    pre-selected (provider × model) binding, so there is no routing
    indirection to model. *)

(** {1 API format & transport} *)

type api_format =
  | Messages_api
  | Chat_completions_api
  | Ollama_api
  | Gemini_api
  | Vertex_gemini_api
  | Codex_app_server_runtime
  | Claude_code_runtime
  | Acp_runtime
[@@deriving show, eq]

(* Whether a runtime of this format can be handed a JSON Schema to hold its
   answer to. Every exact-output call hands one over: an HTTP slot sends it in
   the request, and an official client slot gets it through
   [Keeper_lane_cli_oneshot.run]. Every arm is listed so a new format has to be
   decided here. *)
type output_schema_channel =
  | Holds_output_schema
  | No_output_schema_channel

let api_format_output_schema_channel = function
  | Messages_api
  | Chat_completions_api
  | Ollama_api
  | Gemini_api
  | Vertex_gemini_api
  | Codex_app_server_runtime
  | Claude_code_runtime -> Holds_output_schema
  | Acp_runtime -> No_output_schema_channel
;;

type exact_slot_kind =
  | Exact_http
  | Exact_cli
[@@deriving show, eq]

(* Every arm is listed so a new format has to be decided here. A client
   without an output-schema channel is still a CLI slot: the one-shot puts the
   schema in the prompt and parses the reply strictly. *)
let exact_slot_kind_of_api_format = function
  | Messages_api
  | Chat_completions_api
  | Ollama_api
  | Gemini_api
  | Vertex_gemini_api -> Exact_http
  | Codex_app_server_runtime
  | Claude_code_runtime
  | Acp_runtime -> Exact_cli
;;

let exact_slot_kind_key = function
  | Exact_http -> "http"
  | Exact_cli -> "cli"
;;

(** Which vendor dialect an endpoint speaks. [protocol] names the request
    shape; this names the dialect inside it, and the two do not determine each
    other — [openai-compatible-http] is spoken both by plain OpenAI-compatible
    servers and by GLM, [messages-http] both by Anthropic and by Kimi.

    A provider the AGENT_CORE catalog knows states its dialect there, and
    restating it here is refused at load. The key exists for an endpoint the
    catalog has never seen: the install wizard's provider id carries a hash
    of the operator's answers, so no catalog row can ever match it.

    Re-exports the AGENT_CORE type so a variant added there breaks this
    compile instead of leaving a stale local mirror. *)
type provider_wire_kind =
  Llm_provider.Provider_config.provider_kind =
  | Anthropic
  | Kimi
  | OpenAI_compat
  | Ollama
  | Gemini
  | Glm
[@@deriving show, eq]

type transport =
  | Http of string
  | Cli of string
[@@deriving show, eq]

type credential =
  | Env of string
  | File of string
  | Inline of string
[@@deriving show, eq]

(** {1 Layer 1: Provider — how to connect} *)

(** Per-provider behavioral capabilities. Describes how the
    transport/tool lane must be driven for a provider, independent of model. *)
type capabilities =
  { supports_inline_tools : bool
  ; argv_prompt_preflight : bool
  ; uses_anthropic_caching : bool
  }
[@@deriving show, eq]

(** [providers.<id>] — connection + behavior. Only declared provider fields
    are accepted. [healthcheck] is provider-owned metadata for the dashboard
    and installer probes; runtime startup does not use it for admission.
    [headers] is retained for per-provider HTTP header injection. *)
let connect_timeout_s_key = Runtime_number_key.(name Connect_timeout_s)
let exact_body_timeout_s_key = Runtime_number_key.(name Exact_body_timeout_s)
let admission_account_key = "admission-account"
let admission_priority_run_limit_key = Runtime_number_key.(name Admission_priority_run_limit)
let store_key = "store"
let truncation_key = "truncation"
let explicit_context_cache_ttl_s_key = Runtime_number_key.(name Explicit_context_cache_ttl_s)

type responses_truncation =
  Llm_provider.Provider_config.responses_truncation =
  | Truncation_auto
  | Truncation_disabled
[@@deriving show, eq]

let responses_truncation_to_string =
  Llm_provider.Provider_config.responses_truncation_to_string
;;

let responses_truncation_of_string =
  Llm_provider.Provider_config.responses_truncation_of_string
;;

type acp_driver = Runtime_acp_client.driver =
  | Antigravity
  | Kimi_code
  | Mistral_vibe
  | Muse_code
  | Grok_build
[@@deriving show, eq]

type acp_options =
  { driver : acp_driver
  ; args : string list
  ; strip_env : string list
  ; skills_dirs : string list
  ; effort : Llm_provider.Reasoning_effort.t option
  ; mode : string option
  ; contributor_mode : Runtime_acp_client.contributor_mode
  }
[@@deriving show, eq]

type usage_read_shape =
  | Openrouter_key
  | Zai_quota_limit
  | Kimi_coding_usages
  | Ollama_balance
  | Deepseek_balance
  | Opencode_go_usage
[@@deriving show, eq]

let all_usage_read_shapes =
  [ Openrouter_key
  ; Zai_quota_limit
  ; Kimi_coding_usages
  ; Ollama_balance
  ; Deepseek_balance
  ; Opencode_go_usage
  ]
;;

let usage_read_shape_to_string = function
  | Openrouter_key -> "openrouter-key"
  | Zai_quota_limit -> "zai-quota-limit"
  | Kimi_coding_usages -> "kimi-coding-usages"
  | Ollama_balance -> "ollama-balance"
  | Deepseek_balance -> "deepseek-balance"
  | Opencode_go_usage -> "opencode-go-usage"
;;

type usage_read =
  { shape : usage_read_shape
  ; url : string
  ; refresh_s : float option
  ; credit_url : string option
  }
[@@deriving show, eq]

let credential_url_scheme = "https"

type healthcheck =
  | Healthcheck_path of string
  | Healthcheck_url of string
[@@deriving show, eq]

let healthcheck_path path =
  if String.starts_with ~prefix:"/" path
  then Ok (Healthcheck_path path)
  else Error (Printf.sprintf "healthcheck.path must be absolute, got %S" path)
;;

(* Space, the control characters below it, and DEL. *)
let whitespace_or_control = function
  | '\000' .. '\032' | '\127' -> true
  | _ -> false
;;

(* The probe sends the provider's key to this URL, so only https is taken.
   The scheme and host are read through Uri, which does not refuse
   whitespace (it reads the host of "https://a b/x" as "a"), while the
   installer hands the string to curl as written. Such a URL is refused here
   rather than failing at the first probe. *)
let healthcheck_url url =
  let uri = Uri.of_string url in
  let has_host =
    match Uri.host uri with
    | Some host -> not (String.equal host "")
    | None -> false
  in
  let plain = not (String.exists whitespace_or_control url) in
  match Uri.scheme uri with
  | Some scheme when String.equal scheme credential_url_scheme && has_host && plain ->
    Ok (Healthcheck_url url)
  | Some _ | None ->
    Error
      "healthcheck.url must be an absolute https:// URL with no whitespace"
;;

let rec without_trailing_slashes path =
  if String.ends_with ~suffix:"/" path
  then without_trailing_slashes (String.sub path 0 (String.length path - 1))
  else path
;;

let healthcheck_probe_url healthcheck ~endpoint =
  match healthcheck with
  | Healthcheck_url url -> url
  | Healthcheck_path path ->
    let uri = Uri.of_string (String.trim endpoint) in
    let prefix = without_trailing_slashes (String.trim (Uri.path uri)) in
    Uri.with_path uri (prefix ^ path) |> Uri.to_string
;;

type provider =
  { id : string
  ; enabled : bool
    (** Whether bindings owned by this provider may be materialized. Omitted
        [enabled] in TOML defaults to [true]. *)
  ; display_name : string
  ; protocol : string
  ; api_format : api_format
  ; wire_kind : provider_wire_kind option
    (** The dialect this endpoint speaks, for an endpoint the AGENT_CORE
        catalog does not know. [None] means the catalog answers, and a
        provider that has a catalog row is refused if it states this. *)
  ; catalog_provider : string option
    (** The AGENT_CORE catalog provider row this provider speaks as when its own
        id names no row, as an account of a catalog provider with its own
        credential does. Catalog lookups read {!catalog_provider_id}; the
        account keeps [id]. [None] means [id] is the only name it has. *)
  ; request_path : string option
    (** Explicit HTTP request surface; None uses the catalog/protocol. *)
  ; transport : transport
  ; credentials : credential option
  ; max_context : int option
    (** Provider context default; a binding override takes precedence, then the model default. *)
  ; max_concurrent : int option
    (** How many calls this account may have running at once, over all its
        runtimes. A binding that states another number is refused. *)
  ; account_home : string option
  ; capabilities : capabilities option
  ; healthcheck : healthcheck option
  ; headers : (string * string) list option
  ; connect_timeout_s : float option
    (** Per-provider bound on the phase before the response headers -- the
      connection (DNS, TCP, TLS), the request and the wait for the status
      line -- in seconds. [None] leaves that phase to the keeper's
      first-event budget, which AGENT_CORE applies in front of the headers as
      well as on the stream; a declared value narrows it. Declared on the
      provider, not the model, because it is a transport property.
      agent-core boundary, Agent Core contract I2: MASC declares the budget;
      AGENT_CORE owns enforcement and phase=Http_operation attribution.
      On an exact-output lane this key alone does not admit a target: it
      ends at the response headers, so an exact slot on this provider also
      needs [exact_body_timeout_s] (Missing_deadline, #36979). Without it
      boot leaves such a slot out and reports it, and a save that adds one
      is refused (#38779). *)
  ; exact_body_timeout_s : float option
    (** Explicit total HTTP request deadline for Exact-output calls through
        this provider, including connection, response headers and the full
        response body. [None] declares no body deadline; boot then leaves an
        exact-output lane slot on this provider out of its lane and reports
        it ([Runtime.exact_slot_degradation]), a save that adds such a slot
        is refused ([Runtime_config_error.Exact_slot_body_deadlines_absent], #38779), and
        a target that reaches plan admission without one is refused there
        (Missing_deadline). This does not replace [connect_timeout_s] or
        ordinary Keeper per-call body deadlines. *)
  ; admission_account : Llm_provider.Provider_config.Admission_account.t option
  ; shared_dispatch : Runtime_generation_dispatch.config option
  ; admission_priority_run_limit : int option
    (** [admission-priority-run-limit]: how many admission permits in a row
        this provider account may hand to [Priority] requests (the judgment
        lanes) while a [Standard] request waits for one. The same limit bounds
        combined [Priority]/[Standard] grants while [Background] memory work
        waits, so neither Keeper calls nor maintenance can starve. [None]
        keeps one arrival-order queue. Declared on the provider because the
        permits are counted per account. It reaches only the bindings that declare
        [max-concurrent]; a provider where no binding can use it, or an
        official-client provider, is refused at load. *)
  ; acp : acp_options option
    (** Typed [acp] persistent client options. Present exactly for providers
        using [protocol = "acp"]; absent for every other transport. *)
  ; usage_read : usage_read option
  ; store : bool option
  ; truncation : responses_truncation option
  ; explicit_context_cache_ttl_s : int option
  }
[@@deriving show, eq]

let catalog_provider_key = "catalog-provider"

let catalog_provider_id (provider : provider) =
  Option.value provider.catalog_provider ~default:provider.id
;;

let service_of_provider (provider : provider) : Runtime_service.t =
  match provider.api_format, provider.acp with
  | Claude_code_runtime, _ -> Claude_code
  | Codex_app_server_runtime, _ -> Codex
  | Acp_runtime, Some options -> Acp options.driver
  | Acp_runtime, None
  | ( ( Messages_api
      | Chat_completions_api
      | Ollama_api
      | Gemini_api
      | Vertex_gemini_api )
    , _ ) -> Http (catalog_provider_id provider)
;;

(** {1 Layer 2: Model — what it can do} *)

(** How an OpenAI-compat backend's request body encodes "enable thinking".
    Pinned on the model because the same physical model can be served by
    backends with different thinking-control wire shapes.

    This re-exports the AGENT_CORE capability enum so AGENT_CORE variant changes break MASC
    compile instead of leaving a stale local mirror. *)
type thinking_control_format =
  Llm_provider.Capabilities.thinking_control_format =
  | No_thinking_control
  | Thinking_object
  | Thinking_object_adaptive
  | Thinking_object_only
  | Chat_template_kwargs
  | Chat_template_token of string
  | Ollama_think
  | Reasoning_effort
  | Reasoning_effort_default_on
  | Reasoning_enabled
[@@deriving show, eq]

type reasoning_streaming_format =
  Llm_provider.Capabilities.reasoning_streaming_format =
  | Default_reasoning_streaming
  | No_reasoning_streaming
  | Delta_reasoning_field of string
  | Delta_reasoning_field_either of
      { replayed : string
      ; also_read : string
      }
  | Delta_reasoning_field_and_details of string
  | Template_reasoning_streaming
[@@deriving show, eq]

type anthropic_thinking_control =
  Llm_provider.Capabilities.anthropic_thinking_control =
  | Anthropic_adaptive_default
  | Anthropic_adaptive_disabled_through_high
  | Anthropic_adaptive_between_tools
  | Anthropic_always_adaptive
[@@deriving show, eq]

(** Per-model capabilities, mirroring AGENT_CORE [Llm_provider.Capabilities] for the
    fields callers branch on. Fields already present on {!model_spec}
    ([tools_support]/[thinking_support]/[max_context]/[streaming]) are not
    duplicated here, to avoid two-SSOT drift. *)
type model_capabilities =
  { max_output_tokens : int option
  ; supports_tool_choice : bool option
  ; supports_required_tool_choice : bool option
  ; supports_named_tool_choice : bool option
  ; supports_parallel_tool_calls : bool option
  ; thinking_control_format : thinking_control_format
  ; declared_thinking_control_format : thinking_control_format option
  ; accepted_reasoning_efforts : Llm_provider.Reasoning_effort.t list option
  ; anthropic_thinking_control : anthropic_thinking_control option
  ; reasoning_streaming_format : reasoning_streaming_format option
  ; supports_image_input : bool option
  ; supports_image_output : bool option
  ; supports_document_input : bool option
  ; supports_audio_input : bool option
  ; supports_video_input : bool option
  ; supports_multimodal_inputs : bool option
  ; supports_response_format_json : bool option
  ; supports_structured_output : bool option
  ; supports_system_prompt : bool option
  ; supports_assistant_prefill : bool option
  ; supports_prompt_caching : bool option
  ; supports_top_k : bool option
  ; supports_min_p : bool option
  ; supports_seed : bool option
  ; emits_usage_tokens : bool option
  }
[@@deriving show, eq]

let model_capabilities_default =
  { max_output_tokens = None
  ; supports_tool_choice = None
  ; supports_required_tool_choice = None
  ; supports_named_tool_choice = None
  ; supports_parallel_tool_calls = None
  ; thinking_control_format = No_thinking_control
  ; declared_thinking_control_format = None
  ; accepted_reasoning_efforts = None
  ; anthropic_thinking_control = None
  ; reasoning_streaming_format = None
  ; supports_image_input = None
  ; supports_image_output = None
  ; supports_document_input = None
  ; supports_audio_input = None
  ; supports_video_input = None
  ; supports_multimodal_inputs = None
  ; supports_response_format_json = None
  ; supports_structured_output = None
  ; supports_system_prompt = None
  ; supports_assistant_prefill = None
  ; supports_prompt_caching = None
  ; supports_top_k = None
  ; supports_min_p = None
  ; supports_seed = None
  ; emits_usage_tokens = None
  }
;;

module Antigravity_pool = struct
  type t = Gemini | Third_party [@@deriving show, eq, enumerate]

  let key = "antigravity-quota-pool"
  let name = function Gemini -> "gemini" | Third_party -> "3p"
end

(** What a runtime asks of its service about reasoning, apart from a level.
    What the model can do is [thinking_support]. *)
type thinking_control =
  | As_supported
  | Uncontrolled
  | Switched of bool
[@@deriving show, eq]

(** [models.<id>] — capability declaration. A requested model id resolves by
    exact [api_name] equality; there is no longest-prefix matcher. *)
type model_spec =
  { id : string
  ; table_id : string
  ; api_name : string
  ; tools_support : bool
  ; max_context : int option
      (** Shared model default, below binding and provider declarations.
          [None] leaves undeclared bindings to the capability catalog. Resolve via
          {!Runtime_instance.resolve_max_context_of_runtime}, never read directly. *)
  ; thinking_support : bool option
  ; preserve_thinking : bool option
  ; streaming : bool
  ; temperature : float option
    (** [temperature] — per-model sampling temperature for keeper turns. [None]
        keeps the caller fallback ([turn] temperature, then the AGENT_CORE
        [agent_default] profile). [Some t] overrides it for every turn on this
        model. A model whose endpoint fixes the value declares that on its
        AGENT_CORE catalog row ([ignored_sampling_parameters]) instead. Resolved via
        {!Runtime.temperature_of_runtime_id} → {!Runtime_inference.resolve_temperature},
        symmetric to the [max-output-tokens]/[max_tokens] path. *)
  ; top_p : float option
    (** [top_p] — per-model nucleus sampling probability forwarded through the
        materialized AGENT_CORE [Provider_config]. [None] leaves the caller/AGENT_CORE profile
        unchanged. *)
  ; top_k : int option
    (** [top_k] — per-model top-k sampling cap forwarded through the materialized
        AGENT_CORE [Provider_config]. [None] leaves the caller/AGENT_CORE profile unchanged. *)
  ; min_p : float option
    (** [min_p] — per-model minimum probability sampling value forwarded through
        the materialized AGENT_CORE [Provider_config]. [None] leaves the caller/AGENT_CORE
        profile unchanged. *)
  ; thinking_control : thinking_control
    (** [Uncontrolled] is [reasoning-uncontrolled = true], or a step of an
        order that says nothing about reasoning: no control is sent and the
        provider does what it does on its own. Only a wire that enables
        reasoning without a control needs it said: there, a row that declares
        neither an effort nor this is refused, because silence and a deliberate
        provider default make the same request and nothing else tells them
        apart. *)
  ; reasoning_effort : Llm_provider.Reasoning_effort.t option
       [@equal fun a b -> a = b]
    (* Reasoning_effort.t is a plain variant with no derived [equal];
       structural equality is exactly right for it, and declaring it here
       keeps the comparison inside masc rather than widening the AGENT_CORE
       module's interface for one consumer. *)
    (** [reasoning-effort] — per-model reasoning depth. Official-client
        runtimes take no [enable_thinking]
        ({!Keeper_official_client_host.resolve_reasoning_effort} rejects it
        outright), so this is the only declared control over how much a
        Claude Code / Codex / Antigravity turn reasons. [None] leaves the
        turn at the caller default. Resolved via
        {!Runtime.reasoning_effort_of_runtime_id} →
        {!Runtime_inference.resolve_reasoning_effort}, symmetric to the
        [temperature] path. *)
  ; context_rollover_threshold : float option
    (** [context-rollover-threshold] — per-model proactive context rollover
        occupancy in [0.0, 1.0] (fraction of the declared context window). When
        the agent-reported occupancy reaches this fraction, a fresh session
        with an anchored compaction is armed. [None] uses the fallback default
        at the consumer. Validated at load; out-of-range fails closed. *)
  ; tail_window_messages : int option
    (** [tail-window-messages] — per-model tail-window quantization quantum in
        message numbers (positive int). The tail cut lands on the first atom
        opened at or after a multiple of this count so the transmitted prefix
        stays stable. [None] uses the fallback default at the consumer. *)
  ; compaction_keep_ratio : float option
    (** [compaction-keep-ratio] — per-model fraction of atoms kept after a
        rollover eviction, in [0.0, 1.0]. [None] uses the fallback default at
        the consumer (historically 0.25, i.e. keep the newest quarter). An ACP
        compaction applies it to the canonical turn handoff list, and to the
        message history while the canonical turn store cannot be read. While
        the store can be read and no summary applies yet, it first summarizes
        every atom of the history before the first turn with a row, all of
        them when no row's turn is in the history. *)
  ; agent_compaction_threshold : float option
    (** [agent-compaction-threshold] — the fraction of the lane's declared
        limit at which an ACP host compacts its own session during a turn,
        in (0, 1). MASC passes it when it starts the host (Muse Code). A
        driver whose host takes no compaction point (Antigravity, Kimi Code,
        Mistral Vibe) refuses it at load, and so does a binding on any
        protocol other than ACP. [None] leaves the host's own default. *)
  ; explicit_context_cache_ttl_s : int option
  ; capabilities : model_capabilities option
  }
[@@deriving show, eq]

(* [thinking_support] stays a statement about the model. A request that
   replaced it with what a step asks for would tell the wire that a model
   switched off never reasoned, and the switch would go unsent. Every request
   built from a model row reads this. *)
let thinking_request (model : model_spec) =
  match model.thinking_control with
  | Uncontrolled -> None
  | Switched on -> Some on
  | As_supported -> model.thinking_support
;;

let stated_thinking (model : model_spec) =
  match model.thinking_control with
  | Switched on -> Some on
  | Uncontrolled | As_supported -> None
;;

(** {1 Layer 3: Binding — provider × model} *)

type cache_retention =
  | Five_minutes
  | One_hour
  | In_memory
  | Twenty_four_hours
[@@deriving show, eq, enumerate]

let cache_retention_to_string = function
  | Five_minutes -> "5m"
  | One_hour -> "1h"
  | In_memory -> "in_memory"
  | Twenty_four_hours -> "24h"
;;

let cache_retention_of_string = function
  | "5m" -> Some Five_minutes
  | "1h" -> Some One_hour
  | "in_memory" -> Some In_memory
  | "24h" -> Some Twenty_four_hours
  | _ -> None
;;

type binding =
  { provider_id : string
  ; model_id : string
  ; table_key : string option
       [@equal fun _ _ -> true]
    (** The [[<provider>.<table_key>]] table this binding was read from.
        [efforts] there expand [model_id] ([wide] into [wide-low]); the key
        stays. [None] for a binding a model set made, which has no table.
        It says where the binding is written, not what it does, so equality
        leaves it out: a reload that moves a binding into its own table
        keeps the runtime's backpressure. *)
  ; enabled : bool
    (** Whether this provider x model binding may be materialized. Omitted
        [enabled] in TOML defaults to [true]. *)
  ; is_default : bool
  ; wizard_default : bool
  ; antigravity_quota_pool : Antigravity_pool.t option
  ; max_context : int option
    (** Context override for this provider/model binding, before provider and model defaults. *)
  ; max_concurrent : int option
  ; disable_parallel_tool_use : bool
  ; cache_retention : cache_retention option
  ; provider_only : string list
  ; provider_ignore : string list
  ; max_tokens : int option
    (** Request-side output budget for this binding ([max_tokens] on Chat
        Completions, [max_output_tokens] on Responses, [num_predict] on Ollama).
        Absent keeps the field off the wire so the provider's own default
        decides. masc#24067 removed a resolver that {i invented} this value from
        a capability ceiling or a flat fallback; a value declared here is
        explicit deployment intent, which is what that boundary asks callers to
        carry.

        Measured 2026-08-25 over 1516 turns on
        [ollama_cloud.deepseek-v4-flash:0731]: [output_tokens] was <= 2048 on
        1392 turns and 2048..8192 on 38, then exactly 65536 on 86 -- the
        provider's own cap, reached only by turns that had collapsed into
        single-token repetition. The 8192..65535 band held nothing at all, so a
        budget inside it bounds the collapse without touching healthy work. *)
  ; price_input : float option
  ; price_output : float option
  ; keep_alive : string option
  ; num_ctx : int option
  ; repeat_penalty : float option
    (** Ollama [options.repeat_penalty]. Raises the cost of tokens already in
        the window, which is the documented remedy for R1-style reasoning
        models that restate the same thought until the turn dies. Declared per
        binding because it is an Ollama-only option, like [num_ctx]. *)
  ; repeat_last_n : int option
    (** Ollama [options.repeat_last_n]: how many recent tokens
        [repeat_penalty] looks back over. *)
  ; return_progress : bool option
  ; effort : Llm_provider.Reasoning_effort.t option
  ; spec : model_spec option
    (** The model a step of an order made this binding for. [None] for a
        binding table, whose model is the row [model_id] names. *)
  }
[@@deriving show, eq]

(** {1 Lanes}

    Lanes are ordered failover candidate lists declared in [runtime.lanes.<id>].
    The declaration carries opaque runtime ids; resolution to materialized
    runtimes happens in [Runtime] so this module stays dependency-free. *)

type lane_decl =
  { id : string
  ; steps : Runtime_lane.step list
  }
[@@deriving show, eq]

let lane_runtime_ids (lane : lane_decl) =
  List.concat_map (fun (step : Runtime_lane.step) -> step.runtime_ids) lane.steps
;;

(** {1 Orders}

    [\[runtime.orders.<id>\]] — which model answers first, and which one next
    when it cannot. A step names a service and a model; the accounts of the
    service answer it one after another. *)

(** A value a step sends with its request, as runtime.toml spells it. *)
type request_value =
  | Text of string
  | Whole of int
  | Fraction of float
  | Flag of bool
  | Texts of string list
[@@deriving show, eq]

(** A step as runtime.toml writes it. *)
type order_step =
  { service : Runtime_service.t
  ; model : string  (** The name the service calls the model. *)
  ; effort : Llm_provider.Reasoning_effort.t option
    (** [None] leaves the depth to the service. *)
  ; thinking : bool option
    (** The on/off switch of an HTTP model that has one. [None] sends none. *)
  ; accounts : string list option
    (** The accounts this step alone uses, called as written whatever [start]
        the service has. [None] uses the service's own order ({!service}). *)
  ; request : (string * request_value) list
    (** The other values the step sends, by key. *)
  }
[@@deriving show, eq]

(** One account answering a step: the runtime it calls. *)
type step_call =
  { account : string
  ; runtime_id : string
  }
[@@deriving show, eq]

(** A step with the accounts that answer it. *)
type answered_step =
  { step : order_step
  ; start : Runtime_lane.order  (** Which call a walk starts the step from. *)
  ; calls : step_call list
    (** In the order a walk makes them. Empty when no account answers for the
        service yet, or when an earlier step already makes each of them. *)
  }
[@@deriving show, eq]

(** A turn carries one conversation down its steps, so the narrowest window
    among them sizes the turn: a window is the order's to state, not a
    step's. *)
type order =
  { id : string
  ; steps : answered_step list
  ; max_context : int option
    (** The most this order takes up, in place of the cap of all orders. *)
  }
[@@deriving show, eq]

(** A model the catalog does not describe: one on the operator's own server,
    one an ACP client serves, or one newer than the catalog. It is described
    once for the service, since each of its accounts answers with the same
    model. *)
type service_model =
  { spec : model_spec
  ; price_input : float option
  ; price_output : float option
  }
[@@deriving show, eq]

(** Which accounts answer the steps of a service that name none themselves. *)
type service_accounts =
  | In_order of string list
    (** [accounts = \[...\]]. An account left out answers only the steps that
        name it. *)
  | Only of string  (** The one account that is on. The file need not name it. *)
  | Nobody  (** No account of the service is on. *)
  | Undecided of string list
    (** Several accounts are on, and the file does not say which of them
        answer. A step cannot call the service until it does. *)
[@@deriving show, eq]

(** [\[runtime.services.<service>\]] — what holds for every step of the
    service. *)
type service =
  { name : Runtime_service.t
  ; accounts : service_accounts
  ; start : Runtime_lane.order
  ; models : service_model list
    (** [\[runtime.services.<service>.models."<name>"\]]. *)
  }
[@@deriving show, eq]

type orders =
  { declared : order list
  ; services : service list
    (** Every service an account answers for or a table names. *)
  ; context_cap : int option
    (** [\[runtime\].max-context] — the window an order stays within unless it
        states its own. *)
  }
[@@deriving show, eq]

let described_model (service : service) name =
  List.find_opt (fun (model : service_model) -> String.equal model.spec.api_name name) service.models
;;

let no_orders =
  { declared = []; services = []; context_cap = None }
;;

let reasoning_of_step (step : order_step) =
  match step.service, step.effort with
  | Http _, Some None_ -> None, Some false
  | Http _, (None | Some (Minimal | Low | Medium | High | XHigh | Max | Ultra))
  | (Claude_code | Codex | Acp _), (None | Some _) -> step.effort, step.thinking
;;

(* A step that names its accounts is answered by those, and any other by the
   accounts of its service. *)
let accounts_of_step ~services (step : order_step) : service_accounts =
  match step.accounts with
  | Some accounts -> In_order accounts
  | None ->
    List.find_opt
      (fun (service : service) -> Runtime_service.equal service.name step.service)
      services
    |> Option.fold ~none:Nobody ~some:(fun (service : service) -> service.accounts)
;;

(* An order walks as a lane does: one lane step for each of its steps. *)
let lane_of_order (order : order) : lane_decl =
  { id = order.id
  ; steps =
      List.map
        (fun (step : answered_step) ->
           { Runtime_lane.runtime_ids = List.map (fun call -> call.runtime_id) step.calls
           ; order = step.start
           })
        order.steps
  }
;;

(* A declaration id may be any non-blank string, so it can hold a slash; an
   output name cannot (it is a-z, 0-9 and _ only), so the key splits at its last slash.
   No built-in id has a slash, so the two kinds never share a key. *)
let addon_key_separator = '/'

let exact_output_name_valid name =
  name <> ""
  && (match name.[0] with 'a' .. 'z' -> true | _ -> false)
  && String.for_all (function 'a' .. 'z' | '0' .. '9' | '_' -> true | _ -> false) name

type addon_lane = { declaration_id : string; output : string } [@@deriving show, eq]

let addon_lane ~declaration_id ~output =
  if String.trim declaration_id = "" then Error "a declaration id must not be blank"
  else if not (exact_output_name_valid output)
  then Error "an exact output name is a-z, 0-9 and _, starting with a letter"
  else Ok { declaration_id; output }

type exact_lane_owner =
  | Builtin of
      (Standalone_lane.t
      [@printer fun fmt lane -> Format.pp_print_string fmt (Standalone_lane.to_id lane)]
      [@equal Standalone_lane.equal])
  | Addon of addon_lane
[@@deriving show, eq]

let exact_lane_key = function
  | Builtin lane -> Standalone_lane.to_id lane
  | Addon { declaration_id; output } ->
    declaration_id ^ String.make 1 addon_key_separator ^ output

let exact_lane_owner_of_key key =
  match String.rindex_opt key addon_key_separator with
  | None -> Option.map (fun lane -> Builtin lane) (Standalone_lane.of_id key)
  | Some position ->
    let declaration_id = String.sub key 0 position in
    let output = String.sub key (position + 1) (String.length key - position - 1) in
    Result.to_option (addon_lane ~declaration_id ~output) |> Option.map (fun lane -> Addon lane)

let exact_lane_table_path = function
  | Builtin lane ->
    [ Runtime_toml_namespace.(key Runtime); "exact_output_lanes"; Standalone_lane.to_id lane ]
  | Addon { declaration_id; output } ->
    [ Runtime_toml_namespace.(key Runtime); "addon_exact_lanes"; declaration_id; output ]

let exact_lane_table_name owner =
  String.concat "." (List.map Toml_line_editor.render_key (exact_lane_table_path owner))

let exact_lane_slots_key = "slots"

(** What [\[runtime.media\]] names a model for. *)
type media_seat =
  | Reads_images
  | Makes_images
[@@deriving show, eq, enumerate]

let media_table_path = [ Runtime_toml_namespace.(key Runtime); "media" ]

let media_seat_key = function
  | Reads_images -> "vision_reader"
  | Makes_images -> "image_generator"
;;

(** Where the file writes steps. A media seat holds one step. *)
type step_place =
  | Order of string
  | Job of exact_lane_owner
  | Seat of media_seat
[@@deriving show, eq]

type job_steps =
  | Own of answered_step list
  | Follows_default of order
[@@deriving show, eq]

type exact_output_lane_decl =
  { owner : exact_lane_owner
  ; enabled : bool
  ; steps : job_steps
  ; slot_ids : string list
  ; max_output_tokens : int option
  ; thinking : bool option
    (* [Some flag] sends [enable_thinking = flag] on every HTTP slot of this
       lane; [None] keeps each slot's own catalog default. *)
  }
[@@deriving show, eq]

let unstated_job lane =
  { owner = Builtin lane
  ; enabled = true
  ; steps = Own []
  ; slot_ids = []
  ; max_output_tokens = None
  ; thinking = None
  }
;;

type named_models =
  | Steps of answered_step list
  | Runtime_ids of string list
  | No_model

let models_of_job (job : exact_output_lane_decl) =
  match job.steps, job.slot_ids with
  | (Own (_ :: _ as steps) | Follows_default { steps; _ }), _ -> Steps steps
  | Own [], (_ :: _ as ids) -> Runtime_ids ids
  | Own [], [] -> No_model
;;

let follows_default (job : exact_output_lane_decl) =
  match job.steps with
  | Follows_default (_ : order) -> true
  | Own (_ : answered_step list) -> false
;;

(** {1 Top-level config}

    Routes/aliases/profiles/system_targets/strategy from the deleted
    [runtime_config] are dropped: the single-binding Runtime model
    has no routing layer. *)
(** One System One server [\[typesafeai\] destinations] names. *)
type typesafeai_destination =
  { endpoint : string  (** the URL the request is posted to *)
  ; model : string  (** the model id as that server names it *)
  ; api_key_env : string  (** the environment variable holding that server's bearer key *)
  }
[@@deriving show, eq]

(** [\[typesafeai\]] -- the TypeSafe AI (System One Jev) lane. Keys stay in
    the environment; each destination names the variable holding its own
    ([api_key_env]). Everything else about the lane is here. [lane_enabled]
    turns the lane off; it cannot turn it on without a key in one of the named
    variables. [destinations] are the System One servers asked in order until
    one answers ({!Typesafeai_client.evaluate}); TypeSafe's own server and
    OpenRouter's [/api/v1/systemone] both speak the protocol. The
    [board_attention] gate asks the vendor (the Board attention judgment,
    {!Keeper_board_attention_exact_flow}, which sends the post and the
    keeper's context). Context
    preservation, Skill applicability and host shared-memory selection each
    require independent opt-in. All reach the
    same destinations, so one [excluded_keepers] applies to every review: a
    keeper named there is never asked about, whichever gate asks. *)
type typesafeai =
  { lane_enabled : bool
  ; destinations : typesafeai_destination * typesafeai_destination list
  ; board_attention : bool
  ; board_attention_confidence_floor : float
      (** [board_attention_confidence_floor]: Jev's relevant or not-relevant
          answer settles a Board attention candidate when its confidence is at
          least this value (0 to 1); below it the [board_attention_exact] lane
          judges the candidate. *)
  ; context_review : bool
  ; skill_applicability : bool
  ; workspace_memory_selection_enabled : bool
      (** Independent opt-in to send current input/task context and shared-memory
          interpretations/source details for host retrieval. Defaults to false. *)
  ; excluded_keepers : string list
  }
[@@deriving show, eq]

type media_reader_adapter = Markitdown_mcp
[@@deriving show, eq]

type media_reader_decl =
  { id : string
  ; revision : string
  ; kind : Media_reading_kind.t
  ; media_types : string list
  ; adapter : media_reader_adapter
  ; command : string
  ; args : string list
  }
[@@deriving show, eq]

type media_overrides =
  { vision_reader : string option
  ; image_generator : string option
  ; steps : (media_seat * answered_step) list
  }
[@@deriving show, eq]

let empty_media_overrides =
  { vision_reader = None
  ; image_generator = None
  ; steps = []
  }
;;

let runtime_of_seat (media : media_overrides) = function
  | Reads_images -> media.vision_reader
  | Makes_images -> media.image_generator
;;

let models_of_seat (media : media_overrides) seat =
  let step =
    List.find_map
      (fun (known, step) -> if equal_media_seat known seat then Some step else None)
      media.steps
  in
  match step, runtime_of_seat media seat with
  | Some step, (Some _ | None) -> Steps [ step ]
  | None, Some id -> Runtime_ids [ id ]
  | None, None -> No_model
;;

type config =
  { providers : provider list
  ; models : model_spec list
  ; bindings : binding list
  ; default_runtime_id : string option
  ; spare_lane_id : string option
  ; keeper_assignments : (string * string) list
    (** [\[runtime.assignments\]] — keeper name → a declared [\[runtime.lanes\]]
        name or a runtime id ["provider.model"]. A lane name is resolved first,
        so a lane whose name is also a runtime id still wins.
        runtime.toml is the sole SSOT for keeper-to-runtime assignment; keeper
        TOML does not carry a runtime selector. A keeper absent from this table routes to the default
        runtime; an assignment naming neither a lane nor a runtime is rejected at
        load ({!Runtime.load_list}), mirroring [\[runtime\].default] validation. The
        id is an opaque binding key here — only the AGENT_CORE adapter parses it into
        provider/model/spec. *)
  ; media : media_overrides
    (** Optional [\[runtime.media\]] overrides ([vision_reader], [image_generator]).
        Each present id must resolve to a configured runtime at load. *)
  ; media_readers : media_reader_decl list
  ; orders : orders
  ; lane_decls : lane_decl list
    (** [\[runtime.lanes.<id>\]] — ordered failover candidate lists — and the
        lane each order of [orders] walks as.
        Declarations are resolved against materialized runtimes at load time;
        an unknown candidate id is rejected like [\[runtime\].default]. *)
  ; exact_output_lane_decls : exact_output_lane_decl list
    (** Raw ordered AGENT_CORE target references from
        [\[runtime.exact_output_lanes.<id>\]]. MASC does not interpret them as
        provider/model runtime bindings. *)
  ; exec_ssh_endpoints : Exec_ssh_endpoint.t list
    (** [\[exec.ssh.endpoints.<name>\]] — SSH remote execution endpoint
        registry (Phase 1 SSH lane, spec §4.2). Keeper TOML [remote_endpoint]
        names resolve against this list at keeper load/dispatch; an unknown
        name is a config-load error. *)
  ; exec_ssh_endpoint_notes : (string * string) list
    (** [note] of [\[exec.ssh.endpoints.<name>\]] by endpoint name, for the
        endpoints that carry one. The operator's words for whoever picks an
        endpoint: shown as written, never interpreted. *)
  ; lsp_servers : (string * (string * string list)) list
    (** [\[lsp.servers\]] — the command that starts a language's server, by
        the language's wire id: [python = \["pyright-langserver", "--stdio"\]].
        Replaces {!Lsp_process_manager.command_of_language} for that language
        and no other. A key naming no language, or a value that is not a
        non-empty array of strings, is refused at load. *)
  ; browser : Browser_configuration.t
    (** Browser backend paths and per-lane activity from the same TOML snapshot. *)
  ; machines : Machine_configuration.t
    (** MSX and DOS activity from the same TOML snapshot. *)
  ; typesafeai : typesafeai
    (** [\[typesafeai\]] -- see {!typesafeai}. A key the table leaves out, or
        the whole table, is the value of the runtime.toml the binary carries
        (see {!Runtime_toml.parse_typesafeai}). *)
  ; operator_keeper_readers : Runtime_keeper_readers.operator_keepers
    (** [\[keeper_readers\] operator_keepers] -- who reads an Operator Keeper
        besides an Admin session. Absent is the value of the runtime.toml the
        binary carries (see {!Runtime_keeper_readers}). *)
  ; egress_allowlists : Egress_allowlist.t list
    (** [\[egress.keepers.<name>\]] — what a keeper in the policy lane may
        reach. Beside the endpoint registry rather than in the
        keeper TOML for the same reason: a keeper names a mode, and what
        that mode permits is the operator's to say. A keeper with no entry
        has an empty allowlist, which admits nothing. *)
  }
[@@deriving show, eq]

(** {1 Lookups} *)

let same_question (left : order_step) (right : order_step) =
  equal_order_step { left with accounts = None } { right with accounts = None }
;;

let steps_by_place (cfg : config) =
  List.map (fun (order : order) -> Order order.id, order.steps) cfg.orders.declared
  @ List.filter_map
      (fun (job : exact_output_lane_decl) ->
         match job.steps with
         | Own steps -> Some (Job job.owner, steps)
         | Follows_default (_ : order) -> None)
      cfg.exact_output_lane_decls
  @ List.map (fun (seat, step) -> Seat seat, [ step ]) cfg.media.steps
;;

let is_job_turned_off jobs = function
  | Job owner ->
    List.exists
      (fun (job : exact_output_lane_decl) ->
         (not job.enabled) && equal_exact_lane_owner job.owner owner)
      jobs
  | Order _ | Seat _ -> false
;;

let provider_of_id (cfg : config) (id : string) : provider option =
  List.find_opt (fun (p : provider) -> String.equal p.id id) cfg.providers
;;

let model_of_id (cfg : config) (id : string) : model_spec option =
  List.find_opt (fun (m : model_spec) -> String.equal m.id id) cfg.models
;;

let model_of_binding (cfg : config) (binding : binding) : model_spec option =
  match binding.spec with
  | Some _ as spec -> spec
  | None -> model_of_id cfg binding.model_id
;;

let exec_ssh_endpoint (cfg : config) (name : string) : Exec_ssh_endpoint.t option =
  List.find_opt
    (fun (endpoint : Exec_ssh_endpoint.t) -> String.equal endpoint.name name)
    cfg.exec_ssh_endpoints
;;

let exec_ssh_endpoint_note (cfg : config) (name : string) : string option =
  List.assoc_opt name cfg.exec_ssh_endpoint_notes
;;

(** Project a declaration through the same ID constructor as the setup
    writer and account verification clients. *)
let binding_key (b : binding) : string =
  Runtime_binding_key.make ~provider_id:b.provider_id ~model_id:b.model_id
;;

let alone (config : config) provider binding (order : order) : config =
  let asked (service : service) =
    List.exists
      (fun ({ step; _ } : answered_step) -> Runtime_service.equal service.name step.service)
      order.steps
  in
  { config with
    providers = [ provider ]
  ; bindings = [ binding ]
  ; default_runtime_id = Some (binding_key binding)
  ; spare_lane_id = None
  ; keeper_assignments = []
  ; media = empty_media_overrides
  ; orders =
      { config.orders with
        declared = [ order ]
      ; services = List.filter asked config.orders.services
      }
  ; lane_decls = []
  ; exact_output_lane_decls = []
  }
;;
