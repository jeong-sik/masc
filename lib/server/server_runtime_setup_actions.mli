(** Authenticated setup route implementation. Call only after CanAdmin and bind
    [base_path] to the authenticated workspace. Requests never accept credential
    file paths; references are resolved from selected native catalog entries. *)
type config_unread = Unreadable of string | Unparsable of Runtime_toml.parse_error list
(** Why the workspace runtime.toml could not be used: [Unreadable] carries the
    loader's account of a file it could not read, [Unparsable] the parser's
    errors for a file it read. *)
type error = Invalid_request | Configuration_unavailable of config_unread | Network_unavailable | Unsupported_connection | Disabled_connection
  | Credential_unavailable | Discovery_failed of Runtime_model_discovery.error
  | Save_failed of Runtime_setup_batch.error
  | Account_refused of Runtime_account_access.refusal
  | Executable_path_unavailable of Runtime_official_cli_install.path_error
(** [Network_unavailable]: the route was reached on a server whose Eio context
    holds no network, so discovery cannot start. [Account_refused]: the
    access of this process refuses the account an HTTP connection would send
    with, the credential its operator declared (plan D4b). *)
val error_message : error -> string
val status_of_error : error -> Httpun.Status.t
(** 400 for a wrong request or selected connection, 403 when the access of
    this process refuses the account, 409 when the workspace revision or
    writer lock moved, 502 when the connected runtime answered badly, 503 when
    the server cannot read its configuration, reach the network, or resolve
    the executable path. *)
val discover : binary:string -> sw:Eio.Switch.t -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  base_path:string -> Yojson.Safe.t -> (Yojson.Safe.t,error) result
(** Explicit native account/server metadata request only, not response/tool verification. *)
val context : binary:string -> net:[ `Generic | `Unix ] Eio.Net.ty Eio.Resource.t ->
  base_path:string -> Yojson.Safe.t -> (Yojson.Safe.t,error) result
(** Selected-model serving/CLI context observation. Ollama preload requires the
    explicit [load] request flag. No architectural context is used for local servers. *)
val select_account : base_path:string -> Yojson.Safe.t -> (Yojson.Safe.t,error) result
(** Explicitly select the declared or server-native default account HOME for
    Claude Code, Codex or Muse. Returns an opaque lease, not authentication proof.
    Paths and commands are resolved by the server, never supplied by the browser. *)
type login_target = {
  client : Runtime_setup_login_client.client;
  cli_path : string;
  spawn_path : string;
}
(** [cli_path] is the catalog's original command spelling and scopes account
    references; [spawn_path] is that command resolved to the executable the
    login process spawns. *)
val login_target : base_path:string -> integration_id:string -> (login_target, error) result
(** Resolve the official client and executable from the current server catalog.
    [spawn_path] is resolved in the server working directory, before the login
    process moves to the account home. *)
val login_target_of_config : Runtime_schema.config -> integration_id:string -> (login_target, error) result
(** {!login_target} on a runtime.toml already read with {!config}. *)
val login_declaration_of_config : Runtime_schema.config -> integration_id:string ->
  (Runtime_setup_login_client.client * string, error) result
(** The configured client and command spelling, before executable lookup. *)
val resolve_login_target : Runtime_setup_login_client.client -> command:string ->
  (login_target, error) result

val config_path : base_path:string -> string
(** The runtime.toml {!config} reads, [<base_path>/.masc/config/runtime.toml].
    A writer of the file for the routes that call {!config} writes this
    path. *)

val config : base_path:string -> (Runtime_schema.config, error) result
(** The runtime.toml of the workspace, parsed. A file that cannot be read is
    [Configuration_unavailable (Unreadable _)] and one that does not parse is
    [Configuration_unavailable (Unparsable _)]; either way the reason, with the
    file's path, goes to the server log, and {!error_message} keeps it out of
    the answer. *)
val import_account : binary:string -> base_path:string -> Yojson.Safe.t -> (Yojson.Safe.t,error) result
(** Explicit selected Antigravity account import; returns only a workspace-bound
    opaque reference and projected metadata. Original source auth is untouched. *)
val save : binary:string -> base_path:string -> Yojson.Safe.t -> (Yojson.Safe.t,error) result
(** Ordered selections refer to existing IDs or connection/model indexes.
    Within this request, identical strictly parsed sources (integration,
    endpoint, API key and account reference) share one prepared connection and
    private credential. Connection/model indexes and selection order are kept;
    differing source fields remain separate. Pending credentials retain the
    native batch commit/rollback lifetime and never enter a global cache.
    Optional [default_runtime_id] preserves the current named default lane,
    using the concrete selections as its candidate order; otherwise it must
    name a selected concrete binding. Omission selects the first binding.
    New IDs come only from the native renderer. Selected runtimes must pass
    response/tool verification before publication. Muse selections must match
    a model ID and positive context freshly reported for the selected account
    before configuration or verification begins. No owner/sandbox proof. *)
