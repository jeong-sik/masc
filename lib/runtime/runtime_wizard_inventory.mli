(** JSON projection of every enabled declared binding, including runtimes whose
    credential or executable is unavailable. Credential values and file paths
    are omitted by default; credential values are never projected. Undeclared context limits stay null.

    ACP runtime rows retain [model] verbatim and expose the normalized
    [wire_model], null when the client chooses its own default.

    [default_runtime_selection] contains concrete candidates of the configured
    default lane in declared order, or the concrete default itself. The separate
    [default_runtime_id] preserves the route name; unrelated enabled bindings
    are not selected.

    [integrations] independently projects configured providers, AGENT_CORE
    provider prototypes, and named CLI/local-server transports. Setup and
    verification support describe adapter capability, never account access or
    measured readiness. Unsupported protocols remain visible with null protocol
    or unsupported status. Catalog endpoint credentials are also redacted.

    [account_groups] groups configured official-client providers by the same
    typed credential-location quota scope their runtime uses. Its opaque [id]
    is [Runtime_quota_window.scope_id], shared with Runtime and Usage history.
    [integration_ids] and [runtime_ids] preserve every declared provider/binding.
    Groups are presentation identities, never mutation targets, provider account
    IDs or email-based guesses; credentials changing in place retain the scope. *)
val to_json : ?include_credential_references:bool -> Runtime_schema.config -> Yojson.Safe.t
(** [include_credential_references] is for the local setup CLI only. It adds
    file references, never secret values, so new model bindings can preserve
    protected credentials. HTTP callers leave it false. *)

type setup_support = Existing_binding | New_connection | Unsupported
(** [New_connection] and [Existing_binding] are the supported integrations:
    one with a binding already declared is [Existing_binding]. *)

type integration_origin = Runtime_config | Agent_core_catalog | Masc_integration

type credential_kind = Credential_env | Credential_file | Credential_inline | Credential_none

type host_login = Add_account | Sign_in | Unavailable [@@deriving enumerate]

(** One row of [integrations] in {!to_json}. [enabled] and [credential_kind] are
    declared only for a provider in [Runtime_config]; the catalog prototypes and
    named integrations carry neither. [api_key_writable] is
    {!Runtime_setup_credentials.accepts_api_key} for a declared provider and
    false for the rest, which are not in [runtime.toml] to write a key into.
    [detail] is the transport, credential location and prototype fields that
    only the JSON projection sends. *)
type integration =
  { id : string
  ; display_name : string
  ; protocol : string option
  ; choice : Runtime_setup_spec.choice option
  ; command : string option
  ; official_login : bool
  ; host_login : host_login
  ; origin : integration_origin
  ; configured_runtime_ids : string list
  ; setup_support : setup_support
  ; verification_supported : bool
  ; enabled : bool option
  ; credential_kind : credential_kind option
  ; api_key_writable : bool
  ; http_catalog_models_available : bool
  ; detail : (string * Yojson.Safe.t) list
  }

val catalog_api_key_http_binding :
  string -> Agent_core.Provider_runtime_binding.t option
(** The canonical [Agent_core] catalog binding for [provider_id] when it is an
    HTTP API-key chat/tool provider (not an alias, not [auth = "none"], and no
    non-chat task specialization). *)

val declared_provider_matches_catalog_http :
  Runtime_schema.provider -> Agent_core.Provider_runtime_binding.t -> bool
(** Whether an enabled declared HTTP [provider] matches [binding]'s wire kind
    and normalized request path. *)

val account_scope : Runtime_schema.provider -> Runtime_quota_window.scope option
(** A declared CLI account's quota owner, using its credential reference,
    home or host store. Compare its opaque id to detect a changed selection.
    This identity does not grant permission to sign in. *)

val integrations
  :  include_credential_references:bool
  -> Runtime_schema.config
  -> integration list
(** The rows [to_json] projects as [integrations], in the same order. *)

val binding_for_provider
  :  Runtime_schema.config
  -> Runtime_schema.provider
  -> (Runtime_schema.binding, string) result
(** The binding the install wizard offers for this provider: its declared
    [wizard-default], the only enabled binding when there is exactly one, or
    the one [runtime].default already names. Anything else is a real choice
    the wizard will not guess. The installer and the seed-config guard read
    the same rule from here. *)

val provider_model_rows :
  ?defaults:Runtime_schema.config -> ?declarations:Llm_provider.Catalog_snapshot.t ->
  string -> (Yojson.Safe.t, string) result
(** Catalog rows served by one named provider, for the setup wizard's named
    catalog sources: id, [model_key] for rendering, label, declared context,
    accepted reasoning efforts and capabilities resolved against the provider's own
    wire kind. A default effort requires an unambiguous, supported declaration
    for that exact provider and wire model in [defaults] (the binary's
    runtime.toml by default). Image input carries only an explicit row or inherited base
    declaration; absent metadata stays null. Scoped rows shadow permitted bare rows with the same whole id.
    Bare rows require the provider's [serves_bare_models] declaration.
    Rows without a positive declared context are omitted — the
    wizard cannot pin a runtime entry for them. An unknown provider id is an
    [Error] naming the available providers. [declarations] selects an admitted
    catalog, with the installed catalog used only when omitted. *)

val account_groups_json : Runtime_schema.config -> Yojson.Safe.t
(** Groups resolved in the server environment from this exact parsed configuration,
    using the runtime credential-location scope. No credential paths are exposed. *)

val acp_model_rows :
  client:Runtime_official_cli_install.client -> Runtime_schema.config -> Yojson.Safe.t
(** Enabled bindings for one supported ACP driver with a declared context
    and an explicit model. The client's dynamic default is omitted.
    [id] identifies the binding, [api_name] is sent to the client. Two windows
    for one API model remain independently selectable. No credentials are read. *)

val installed_acp_model_rows :
  client:Runtime_official_cli_install.client -> (Yojson.Safe.t, string) result
(** {!acp_model_rows} from the runtime.toml embedded in this binary. *)
