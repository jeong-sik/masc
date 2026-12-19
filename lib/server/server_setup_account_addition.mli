(** Adding a Codex or Claude Code account the operator signed in to through a
    client row of the setup inventory ([codex], [claude-code]): the catalog
    models offered for it, and the runtime.toml rows that declare it with the
    models chosen ({!Runtime_account_addition}). *)

val refuse : status:Httpun.Status.t -> request:Httpun.Request.t -> Http_reqd.t -> string -> unit
(** Answers a refused addition: the sentence, with the code
    [runtime_config_not_written] whatever the [status], since an addition is
    refused only before runtime.toml is replaced. *)

val setup_error : Server_runtime_setup_actions.error -> Httpun.Status.t * string
(** The answer for a setup inventory or runtime.toml that could not be used:
    503 for a file or executable that could not be read, 400 for a row this
    call cannot use. *)

val models : base_path:string -> Httpun.Request.t -> Http_reqd.t -> unit
(** [GET /api/v1/setup/host-accounts/models/<integration_id>]: the catalog
    models of the client of that row, each with [id], [max_context] and
    [supports_image_input] (true, false or null). The catalog suggests them;
    [account_availability_verified] is false because no account was asked. *)

val add :
  Mcp_server.server_state ->
  actor:string ->
  body:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [POST /api/v1/setup/host-accounts/add] with exactly [login_id] and
    [models], a list of model ids of {!models}. The login is the [actor]'s, and
    it signed in: its receipt is complete, the client reported the account
    authenticated, and the setup registry holds the account home. A reference
    alone is not taken as a sign-in. The rows are appended inside the config
    write lock, with the raw save's validation, and the answer names the
    provider and the runtimes added. A home some provider declares already,
    or a model table of it that runtime.toml declares already, is refused
    with 409. Every refusal is answered by {!refuse}. *)

val prepare :
  Runtime_client_models.client ->
  account_home:string ->
  string list ->
  (Runtime_account_addition.t, Httpun.Status.t * string) result
(** The addition of the account home with the models named, each a catalog
    model of the client: 400 for a model the catalog does not suggest, 503
    when the catalog could not be read. *)

val commit :
  Mcp_server.server_state ->
  actor:string ->
  body:string ->
  account_home:string ->
  Runtime_account_addition.t ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** Appends the addition inside the config write lock and answers as {!add}
    does. Under the lock the home must still be an owned, private directory,
    since a removal of an unused home takes the same lock: 409 when it is
    gone. The write is audited as the account's addition, [body] being the
    request it came from. *)

module For_testing : sig
  val signed_in_reference :
    Runtime_setup_login_receipt.t ->
    (Runtime_setup_accounts.reference, Httpun.Status.t * string) result
  (** The account home reference of a login {!add} accepts: complete, the
      client reported the account authenticated, and the registry holds the
      home. Any other login is refused, 409 while it has not signed in. *)

  val append_present :
    account_home:string ->
    Runtime_account_addition.t ->
    string ->
    (string, Httpun.Status.t * string) result
  (** What {!commit} does to runtime.toml [text] under the config write lock:
      409 when the account home is no longer an owned, private directory,
      otherwise {!Runtime_account_addition.append} with its answers. *)
end
