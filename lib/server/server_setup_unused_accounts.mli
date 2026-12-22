(** The operator's Codex and Claude Code account homes that runtime.toml does
    not declare ({!Runtime_unused_account_homes}): a login through a client
    row whose account was never added, or an account whose provider was
    removed. Each is named by its client ([codex] or [claude], the directory
    under [official-clients]) and its account id. *)

val declared_homes : Runtime_schema.config -> string list
(** The homes the accounts run on, those they inherit from the environment of
    the server among them. *)

val list : base_path:string -> Httpun.Request.t -> Http_reqd.t -> unit
(** [GET /api/v1/setup/host-accounts/unused]: [accounts], newest first, each
    with [client], [account_id], [modified_at], [integration_id] and
    [account]. [integration_id] is the setup inventory row of the client whose
    models {!Server_setup_account_addition.models} offers, or null when the
    inventory has none. [account] is {!Runtime_account_email.account_json} of
    the home's login file: the email and plan a provider on the home would
    show, or why they were not read. No client is started. *)

val check :
  Mcp_server.server_state ->
  actor:string ->
  body:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [POST /api/v1/setup/host-accounts/unused/check] with exactly [client] and
    [account_id]: [authenticated], whether the official client of the inventory
    row reports an account signed in on the home. The home's login key is held
    while the client is asked, so a login running on it refuses the check with
    409. [false] means the client answered that no account it signs in to is
    there. When the client gives no answer, the check answers 503 and why is
    written to the server log. *)

val add :
  Mcp_server.server_state ->
  actor:string ->
  body:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [POST /api/v1/setup/host-accounts/unused/add] with exactly [client],
    [account_id] and [models]: what {!check} asks first, and 409 unless the
    client confirmed an account signed in on the home. The home is then added
    as {!Server_setup_account_addition.add} adds a login's: the same runtime.toml
    rows, written inside the config write lock, where the home must still be
    on disk and undeclared. *)

val remove :
  Mcp_server.server_state ->
  actor:string ->
  body:string ->
  Httpun.Request.t ->
  Http_reqd.t ->
  unit
(** [POST /api/v1/setup/host-accounts/unused/remove] with exactly [client]
    and [account_id]. The home's login key is held while it goes, so a login
    running on it refuses the removal with 409 and no login signs in to it
    meanwhile. Inside the config write lock the home must still be one no
    provider declares (409 otherwise, 404 when it is not an unused home).
    A provider declares a home by its [account-home], or, for Codex and
    Claude Code, by the home its client resolves without one.
    The setup registry forgets its references, then the directory is removed;
    runtime.toml is not written. A removal that stops partway answers 503 and
    leaves the home listed, so removing it again finishes it. A Claude Code
    keychain entry the home's login made stays. The removal is audited as
    [account_home_removed]. *)

module For_testing : sig
  val remove_home :
    base_path:string ->
    actor:string ->
    Runtime_account_home_layout.client ->
    account_id:string ->
    (unit, Httpun.Status.t * string) result
  (** What {!remove} does after reading its body, without the audit: the
      status and message it would answer with when the home does not go. *)

  val prepare_addition :
    ask:
      (Runtime_account_home_layout.client ->
       home:string ->
       (bool, Httpun.Status.t * string) result) ->
    base_path:string ->
    actor:string ->
    string ->
    (string * Runtime_account_addition.t, Httpun.Status.t * string) result
  (** What {!add} does with its body before the rows are written, with [ask]
      in place of the official client: the home and its addition, or the
      answer {!add} would give. *)
end
