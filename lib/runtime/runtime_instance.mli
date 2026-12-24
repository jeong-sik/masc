(** Materialized runtime values and their dispatch-local properties. *)

open Runtime_schema
open Runtime_config_error

type t =
  { id : string
  ; provider : provider
  ; model : model_spec
  ; binding : binding
  ; execution : Runtime_execution.t
  ; credential_admission : Runtime_credential_selection.admission option
    (** Captured alongside an HTTP execution's secret; absent only for
        official-client ownership. No secret is retained in this value.
        Provider/credential declaration changes require rematerialization. *)
  ; candidate_backpressure : Runtime_candidate_backpressure.candidate
    (** Candidate-only backpressure tied to the frozen dispatch binding. *)
  ; quota_scope : Runtime_quota_window.scope
    (** Quota ownership key frozen at materialization, from the same
        credential-alias selection that resolved the dispatched API key. A
        later environment change must not re-select the alias at
        window-recording time, or the window is charged to an account the
        dispatch never used (PR #28219 review). *)
  ; has_catalog_model_row : bool
    (** [true] only when an exact catalog [Model_row] answered for this
        HTTP [Agent_core] binding at materialization. Preserved immutably so
        media-input capability inheritance never depends on mutable global
        catalog state and never leaks provider-wide presets onto uncatalogued
        models. *)
  ; client_window : int option
    (** What the catalog says the model takes in the official client that runs
        it, read at materialization. [None] for a model it does not list, and
        for an HTTP runtime, whose request policy carries its own. *)
  ; recommended_temperature : float option
    (** What the catalog recommends the model be sampled with, read at
        materialization. The file did not say it: what it says is
        [model.temperature]. *)
  ; media_capabilities : Llm_provider.Capabilities.media_capabilities
    (** Bidirectional media capabilities snapshot computed at materialization
        for both HTTP [Agent_core] and official-client bindings (catalog row ->
        client/transport contract -> live ACP probe if already observed ->
        explicit [\[models.<id>.capabilities\]] tri-state overrides). Prefer
        {!effective_media_capabilities} at dispatch time so ACP runtimes
        reflect any live [initialize] probe observed after materialization. *)
  }

val effective_media_capabilities : t -> Llm_provider.Capabilities.media_capabilities
(** Effective bidirectional media capabilities for [rt], recomputed from [rt]'s
    frozen catalog/model/execution state plus the latest process-wide ACP
    [initialize] [promptCapabilities.image] observation. A live ACP probe can
    only downgrade to [No_vision_input] ([Some false]) or fill uncatalogued
    models ([catalog_row = None]); it never overrides a catalogued model's
    [supports_image_input = false] or an explicit TOML
    [supports-image-input = false]. *)

type dispatch_credential_error =
  | Required_env_credential_missing of
      { provider_id : string
      ; env_key : string
      }
  | Declared_credential_unavailable of
      { provider_id : string
      ; carrier : Agent_core.Error.credential_carrier
      }
  | Undeclared_credential of { provider_id : string }
      (** The catalog row states [requires_api_key] and the runtime row declares
          no credential, so the request would leave without an auth header. *)
  | Missing_credential_selection of { provider_id : string }
      (** An Agent Core execution has no materialized credential authority. *)

val dispatch_credential_error_to_string : dispatch_credential_error -> string

val dispatch_credential_error_to_core_error :
  dispatch_credential_error -> Agent_core.Error.t
(** Preserve a missing environment credential as the existing typed
    [MissingEnvVar] configuration error. Other unavailable credential carriers,
    and an undeclared one, use the closed [CredentialUnavailable] variant, so
    consumers never infer terminal configuration state from broad
    [InvalidConfig] text. Missing selection authority is a distinct invalid
    runtime configuration, rather than a missing account credential. *)

val validate_dispatch_credential :
  provider_config:Llm_provider.Provider_config.t ->
  t ->
  (unit, dispatch_credential_error) result
(** Fail closed immediately before an Agent Core dispatch when the runtime
    declares a credential but the final provider config has no secret. A
    credential-free provider remains valid. This check intentionally happens
    after materialization so dashboard missing-auth projection stays intact.
    Empty final credentials use only captured requirements and carriers.
    Registry, environment and File credentials are not read again. A nonempty
    transformed final credential remains sufficient. *)

val unread : t -> Runtime_account_fault.unread option
(** Why nothing can call this runtime's account, as its materialization found
    it. The runtime is in the table all the same: a walk that comes to it goes
    on to the next account, as it does past an account whose environment
    variable holds no key. *)

type max_context_source =
  | Override (** runtime.toml [model.max-context] override applies as-is. *)
  | Capability (** no override configured; the AGENT_CORE capability catalog cap applies. *)
  | Override_clamped_by_capability
      (** an override is configured but exceeds the AGENT_CORE capability catalog
          cap, so the cap wins. *)
  | Provider_override
  | Binding_override
  | Provider_override_clamped_by_capability
  | Binding_override_clamped_by_capability

val max_context_of_runtime : t -> int
(** Effective input context window for a materialized runtime.  Derived from
    {!resolve_max_context_of_runtime}.
    @raise Failure if that resolves to [None] — unreachable for any [t]
    loaded by {!Runtime.load_list}, which rejects a runtime whose max
    context cannot be resolved at load time (no silent default). *)

val id_of_binding : binding -> string

val of_binding : config -> binding -> (t, drop_reason) result
(** Materialize one binding while preserving failure information. [Error reason]
    when the binding is disabled, its provider/model id is unresolved, or the
    provider transport/protocol cannot be materialized into a
    {!Llm_provider.Provider_config.t} (e.g. a [messages-http]
    provider the runtime adapter has no provider_config path for). The binding is
    still excluded from the runtime list (fail-closed); this
    surfaces *why*, so [\[runtime\].default] / [\[runtime.assignments\]] / lane
    validation can report a dropped target's materialize failure instead of a
    bare "not found among N runtimes" that points at a non-existent typo.
    HTTP execution retains its selected model policy and pricing catalog;
    replacing the active catalog does not rebind an existing runtime. This
    standalone call starts a fresh construction lifetime. *)


val is_local_runtime : t -> bool
(** [is_local_runtime rt] classifies runtime locality from the materialized
    provider schema: CLI transports are local; HTTP transports are local only
    when their endpoint is loopback and the provider declares no credential. *)

val max_context_source_to_string : max_context_source -> string
(** Wire label for the [/api/v1/runtime/resolved] document, preserving the
    declaration scope and any genuine capability clamping. *)

val resolve_max_context_of_runtime : t -> (int * max_context_source) option
(** Effective input context window and the source that produced it: the
    declared window, and never more than the catalog says the model takes.
    [None] when no binding, provider or model declaration and no AGENT_CORE
    capability catalog declares a positive context window for this binding;
    {!Runtime.load_list} rejects such a runtime at load (fail-closed), so a
    materialized [t] obtained from {!Runtime.get_runtimes}/{!Runtime.get_runtime_by_id} never
    observes [None] here in practice. *)

val client_window : Llm_provider.Catalog_snapshot.t -> provider -> model_spec -> int option
(** The most tokens the catalog says the model takes at an official client. *)

val window_within :
  int option ->
  binding:binding ->
  provider:provider ->
  model:model_spec ->
  (int * max_context_source) option
(** {!resolve_max_context_of_runtime} from its parts, for a binding no runtime is
    made of yet. The first argument is the most tokens the catalog says the model
    takes. *)

val capabilities_for_runtime : t -> Llm_provider.Capabilities.capabilities option
(** Project the HTTP execution's captured model policy, preserving a captured
    absence. Official-client executions have no AGENT_CORE model policy. *)
val is_local_provider : provider -> bool
val partition_bindings : config -> binding list -> t list * (string * drop_reason) list
(** All HTTP bindings share one immutable declaration selection, captured at
    the first HTTP materialization before its credential I/O. Catalog replacement
    during construction affects a fresh batch, not a later binding in this one.
    Native-only, empty, disabled and unresolved batches do not read unused HTTP
    declarations. Input order and typed drop reasons are preserved. *)

val of_person_binding
  :  provider_account_id:Authz_types.Provider_account_id.t
  -> integration_id:Authz_types.Integration_id.t
  -> account_home:string option
  -> config
  -> binding
  -> (t, drop_reason) result
(** Materialize one binding for a person's account via
    {!Runtime_adapter.materialize_person_execution}, using [~account_home] and
    reading no key files, home configuration, or process environment. Unrelated
    bindings in [config] are ignored. *)

val quota_scope_of_runtime : t -> Runtime_quota_window.scope
(** Non-secret quota-scope identity derived from this resolved runtime
    snapshot.  Use this form across a provider call so a concurrent catalog
    reload cannot rebind the response to a different credential account. *)

val distinct_quota_scopes : t list -> Runtime_quota_window.scope list
(** Each quota scope the runtimes draw on, once, in first-appearance order. *)

val temperature_of_runtime : t -> float option
(** What a turn on [rt] is sampled with: the temperature its step states, else
    the one the catalog recommends for its model. [None] leaves it to the
    caller. *)

val max_output_tokens_of_runtime : t -> int option
(** Max output tokens of the model bound to [rt]: what its runtime.toml row
    states, else the AGENT_CORE capability catalog's value. [None] for an
    official-client runtime (Codex app-server, Claude Code, an ACP host), which
    the catalog does not describe, and where neither states one. This is an
    observable capability ceiling only; AGENT_CORE owns request validation and
    clamp policy, and MASC never turns it into a request default. *)
