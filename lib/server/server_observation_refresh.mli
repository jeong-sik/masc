(** Workspace-bound source observations. Each scope owns its subscription,
    read debt and workers, even when a replacement uses the same path. *)

val install_scoped :
  state:Mcp_server.server_state ->
  sw:Eio.Switch.t ->
  install:(scope:Mcp_server.workspace_scope -> sw:Eio.Switch.t ->
           is_current:(unit -> bool) -> unit) ->
  unit
(** Install one generation's source subscriptions and workers, then return.
    The supplied switch and [is_current] fence belong to that captured scope.
    On replacement the helper cancels and releases the old switch before
    installing the new generation. An already-resolved replacement promise
    is observed too. The parent owns a daemon, so quiet subscribers never
    prevent normal release. This owns scope lifetime, not refresh policy. *)
