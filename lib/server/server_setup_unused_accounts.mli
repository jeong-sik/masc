(** The operator's Codex and Claude Code account homes that runtime.toml does
    not declare ({!Runtime_unused_account_homes}): a login through a client
    row whose account was never added, or an account whose provider was
    removed. Each is named by its client ([codex] or [claude], the directory
    under [official-clients]) and its account id. *)

val list : base_path:string -> Httpun.Request.t -> Http_reqd.t -> unit
(** [GET /api/v1/setup/host-accounts/unused]: [accounts], newest first, each
    with [client], [account_id] and [modified_at]. *)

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
end
