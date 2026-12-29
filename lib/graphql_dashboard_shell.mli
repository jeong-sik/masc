(** [Query.dashboardShell]: the workspace's counts, its last 24 hours, its
    Keeper groups, its paths and the build that serves them.

    Nothing is built ahead of a query. Each member reads its own source when
    a query selects it, on the executor pool, and two members that need the
    Task backlog or the Keeper declarations read them once per answer.
    [Server_dashboard_observation_broadcast] announces [shell] when one of
    those sources changes. *)

val make_field :
  authorize:('ctx -> (Workspace.config, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Build [Query.dashboardShell: DashboardShell!] once with the schema. The
    caller authorizes every read before any workspace state is read. A number
    that could not be counted is null, and the log says why.
    [keeperDirectory] is null when the declarations cannot be listed.
    Queries requiring non-null [groups] or [counts.configuredKeepers]
    receive a field error in that case. *)
