(** Shared typed first-run connection specification. Pure parsing/rendering;
    authentication, discovery and verification remain separate operations.
    Native rendering is the identity authority for new connections. Callers must
    consume its ID before choosing/defaulting a new connection, rather than
    reimplement JSON canonicalization. Existing declared IDs remain unchanged. *)
type t
type choice =
  | Ollama
  | Llama_cpp
  | Vllm
  | Openai_compatible
  | Messages
  | Gemini
  | Vertex_gemini
  | Claude_code
  | Codex
  | Mistral_vibe
  | Kimi_acp
  | Antigravity_acp
val choice_name : choice -> string
(** The "choice" spelling [of_json] reads back. *)
val protocol : choice -> string
(** Runtime protocol rendered for this selection. *)
val official_client : choice -> Runtime_official_cli_install.client option
(** The client whose installation and default command implement this choice.
    HTTP selections have no client. *)
val supports_official_login : credentials:Runtime_schema.credential option -> choice -> bool
(** Can signing into the official client update the selected credential
    location? Independent of installation, readiness and ownership checks. *)

val http : choice -> bool
(** HTTP endpoint connections; the others are product client commands. *)
val choice_of_provider : Runtime_schema.provider -> choice option
(** Single-source setup choice for a declared provider, checking both
    [api_format]/[acp.driver] and transport alignment (HTTP vs CLI). Returns
    [None] for providers that have no web/CLI setup spec (e.g. [messages-cli]). *)
type error = Invalid_spec of string
val error_message : error -> string
val of_json :
  ?home_dir:string -> ?declarations:Llm_provider.Catalog_snapshot.t ->
  Yojson.Safe.t -> (t, error) result
(** [home_dir] resolves an explicit current-user [~/] Antigravity reference;
    ordinary HTTP File references must already be absolute. Claude Code,
    Codex and Muse accept an absolute [account_home]. Muse requires this
    selection. [Claude_code] and [Codex] also accept optional
    [reasoning_effort]. Account paths retain their exact spelling in the connection
    identity and rendered provider. Omission keeps ambient selection for Claude
    Code and Codex. Optional [supports_image_input] is an explicit boolean
    model declaration; omission leaves image support undeclared. HTTP [request_path]
    names a validated endpoint-relative surface; omission uses the protocol default.
    Private installer [existing_provider_id] is only a selection hint until
    [resolve_provider] checks that exact configured provider against the spec.
    Named HTTP selections retain the supplied declarations (the current
    publication when omitted) for alias, provider and model resolution.
    Named HTTP catalog selections carry [provider_id], [provider_display_name],
    [model_key] and [provider_declared], with optional [reasoning_effort] and
    [wizard_default]. Their provider/model identity is retained by native
    rendering; [resolve_provider] admits an absent provider only when the
    selected catalog connection matches its endpoint, dialect and request path.
    Named selections require exact provider/model catalog membership, including
    when extending an existing named account. Ordinary custom connection and
    [existing_provider_id] specifications retain their separate admission rules.
    No files are read. *)
type rendered = { runtime_id:string; model_key:string; runtime_toml:string }
(** [model_key] is the key of the [models] table the text writes; the
    runtime is [<provider>.<model_key>]. *)
val setup_exact_body_timeout_s : float
(** The [exact-body-timeout-s] setup writes on an HTTP provider it points the
    exact-output lanes at: on a connection it renders, and on an existing
    provider [--setup-lanes] selects that declares none (#38779). *)
val model_id : t -> string
val provider_id : t -> string
(** Connection identity, shared by every model and context variant using the
    same transport and account. Model declarations do not change it. *)
val account_home_matches : choice -> string option -> string option -> bool
(** Compare the effective native account homes used by the official client.
    An omitted Claude/Codex home uses that client's environment/default rule. *)
val same_connection : t -> t -> bool
(** Compare protocol, endpoint/request surface and credential/account selection,
    independently of model, context and image capability. Native account homes
    use the same effective-home comparison as configured-provider reuse. *)
val same_selection : t -> t -> bool
(** Exact parsed selection identity, including model, context, image declaration,
    effort and named-provider metadata. Used before deduplicating a rendered
    runtime ID so a fixed named model key cannot discard a differing selection. *)
val same_model_declaration : t -> t -> bool
(** [true] when two setup specifications render the exact same [[models.<key>]]
    table (model fields and capabilities), independent of provider/account. *)
val for_provider : t -> Runtime_schema.provider -> t option
(** Reuse a parsed, configured provider only when its protocol, transport,
    credential, request surface and account selection match this specification,
    and it is enabled. A new account
    reference or changed connection returns [None]. This is not a JSON field. *)
val resolve_provider : t -> Runtime_schema.provider list -> (t, error) result
(** Bind to the matching enabled configured account before rendering. Refuse
    disabled or ambiguous accounts; never enable or overwrite
    a provider. A new named provider must match its exact catalog connection;
    a declaration that claims an existing provider cannot create one. *)
val render :
  ?include_provider:bool -> ?include_model:bool -> ?wizard_default:bool -> t -> rendered
(** [include_provider=false] appends a model to an already declared connection.
    [include_model=false] reuses an existing matching [[models.<model_key>]]
    table across accounts instead of re-emitting a duplicate model section.
    [wizard_default=false] avoids adding a second installation default on that
    provider. Standalone rendering includes both declarations by default;
    a named selection of an existing provider defaults to model/binding only. *)
val model_matches_spec : t -> Runtime_schema.model_spec -> bool
(** [true] when an existing [[models.<id>]] row carries the exact model fields
    and capabilities {!render} would emit for [t], so another account or batch
    item can bind to it safely with [~include_model:false]. *)
val matches_existing_selection : t -> Runtime_schema.config -> bool
(** A saved native client ID must still name the requested model, tool support
    and any explicit effort. Named HTTP selections additionally compare the
    effective context, streaming, image input and HTTP thinking toggle.
    A missing ID can be added. Unspecified settings retain the saved value. *)
val render_json : rendered -> Yojson.Safe.t
(** Private native CLI/Python ABI only: TOML may contain credential paths.
    Web receipts must project only safe runtime/model identities. *)
