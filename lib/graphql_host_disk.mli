(** [Query.hostDisk]: how much room the disk under [.masc] has left. *)

val make_field :
  authorize:('ctx -> (Workspace.config, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Build [Query.hostDisk: DashboardShellDiskObservation] once with the
    schema. The caller authorizes every read before the probe. Each read
    measures the workspace's [.masc] directory, the path the host disk
    observer measures ({!Keeper_disk_pressure.measure}), so a reader that
    follows a [host_disk] notice reads a measurement taken after it. *)
