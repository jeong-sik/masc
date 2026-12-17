(** [keeper_identity_link]: the outside services (MCP servers) a Keeper can
    attach, which ones it has, and the dashboard page where a person attaches
    one.

    It attaches nothing and starts no login. Who may attach a service to
    which Keeper is decided where the dashboard route already decides it,
    after that person signs in to the dashboard. The link a Keeper hands out
    in a conversation is therefore only a place to go: whoever sees it, in a
    Slack channel or in a stored transcript, gets nothing by opening it
    without that sign-in. A login URL handed out the same way would attach
    the account of whoever finished it. *)

val dashboard_path : keeper_name:string -> provider_id:string -> string
(** The dashboard route of this Keeper's config tab, at its OAuth section,
    with this provider in focus: the route the dashboard's [keeperToolsPath]
    builds. *)

val handle :
  config:Workspace.config ->
  keeper_name:string ->
  dashboard_url:(string -> string option) ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** With no argument, the declared services in three groups: attached,
    not attached, and turned off for this Keeper, plus the declarations that
    could not be read. With [provider], that service's state, what attaching
    it takes, the dashboard path, and the full link when [dashboard_url]
    knows the server's public base. An unknown provider is refused. *)
