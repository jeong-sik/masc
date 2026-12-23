(** The operator's Codex and Claude Code account homes that runtime.toml does
    not declare ({!Runtime_unused_account_homes}): a login whose account was
    never connected, or an account that was disconnected. Each is named by its
    client ([codex] or [claude], the directory under [official-clients]) and
    its account id. *)

val remove_login :
  Mcp_server.server_state ->
  actor:string ->
  Runtime_account_home_layout.client ->
  account_id:string ->
  (unit, Httpun.Status.t * string) result
(** Removes the home of [account_id] and audits it as [account_home_removed],
    whether it went or not. The home's login key is held while it goes, so a
    login running on it refuses the removal with 409 and no login signs in to
    it meanwhile. Inside the config write lock the home must still be one no
    provider declares (409 otherwise, 404 when it is not an unused home).
    A provider declares a home by its [account-home], or, for Codex and
    Claude Code, by the home its client resolves without one.
    The setup registry forgets its references, then the directory is removed;
    runtime.toml is not written. A removal that stops partway answers 503 and
    leaves the home listed, so removing it again finishes it. A Claude Code
    keychain entry the home's login made stays. The message of a refusal names
    no path of the server. *)

val list : base_path:string -> Httpun.Request.t -> Http_reqd.t -> unit
(** [GET /api/v1/setup/host-accounts/unused]: [accounts], newest first, each
    with [client], [account_id], [modified_at] and [account]: the [email] its
    login file names, or [state] [not_read] when it names none. No client is
    started. *)

module For_testing : sig
  val remove_home :
    base_path:string ->
    actor:string ->
    Runtime_account_home_layout.client ->
    account_id:string ->
    (unit, Httpun.Status.t * string) result
  (** What {!remove_login} does, without the audit. *)

  val listed : base_path:string -> (Yojson.Safe.t, Httpun.Status.t * string) result
  (** The answer of {!list}. *)
end
