(** The requests that share a login which was made already, and that delete a
    shared one. Signing in for several Keepers is {!Server_keeper_oauth.start}. *)

val choices :
  config:Workspace.config ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  (Yojson.Safe.t, string) result
(** The Keepers that may be given a login of this name, each with what it holds
    under the name now: ["none"], ["its_own"], ["shared"], or a [problem]. A
    Keeper that the operator may not change is left out, and so is one whose
    declaration cannot be read: it does not say whose Keeper it is. *)

val share :
  ?transports:Keeper_identity_tools.transports ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  source:Keeper_login_sharing.source ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  keepers:string list ->
  now:float ->
  unit ->
  (Yojson.Safe.t, string) result
(** Let [keepers] use the login, and write the service's tool list down for
    them: the one that a Keeper of this login has, or a new one when none has.
    The answer names the Keepers that use the login, the chosen ones that could
    not be added with the reason, and the ones without a tool list. *)

val delete :
  ?transports:Keeper_identity_tools.transports ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  config:Workspace.config ->
  provider_id:string ->
  account:Keeper_oauth_account.t ->
  revoke:bool ->
  now:float ->
  unit ->
  (Yojson.Safe.t, string) result
(** Take every Keeper off the login and delete it; with [revoke], then ask the
    service to revoke it. Every Keeper that was taken off gets a receipt where
    {!Server_keeper_oauth.disconnect} leaves one, and is in the [keepers] of the
    answer. A deletion that ended early says why in [stopped] and who has the
    login as before in [still_used_by]; nothing is revoked then. *)
