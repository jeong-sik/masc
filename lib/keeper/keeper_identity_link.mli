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

val handle :
  config:Workspace.config ->
  keeper_name:string ->
  dashboard_url:(Dashboard_link.screen -> string option) ->
  args:Yojson.Safe.t ->
  Keeper_tool_execution.t
(** With no argument, the declared services in three groups: attached,
    not attached, and turned off for this Keeper, plus the declarations that
    could not be read. With [provider], that service's state, what attaching
    it takes, the route in the dashboard, and the full link when [dashboard_url]
    knows the server's public base. [app_required] and
    [client_secret_required] describe prerequisites, never the contents
    of the app store. [catalog] reports the saved offering
    after the service switch and current profile, including the model names
    of declared reads. It does not verify a live login or change the tools
    frozen for this turn. An unknown provider is refused. *)
