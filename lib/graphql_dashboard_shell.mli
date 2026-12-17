(** The [Query.dashboardShell] projection, the [Query.hostDisk] reading, and
    their GraphQL types.

    Standalone polymorphic module (zero dependency on [Graphql_api] or
    [masc.server]). On a warm server, reads the immutable
    {!Dashboard_snapshot.shell_for_config} publication wait-free and reuses
    the decoded typed snapshot by physical JSON identity (zero I/O and zero
    re-decode per request). When no published snapshot exists yet (cold
    startup or offline unit tests), computes the live workspace shell via
    {!Domain_pool_ref.submit_io_or_inline}. *)

type snapshot

val install_published_shell_reader :
  (Workspace.config -> (Yojson.Safe.t * Yojson.Safe.t) option) -> unit
(** Register the wait-free [Dashboard_snapshot.shell_for_config] reader from
    [masc.dashboard] without introducing a library dependency cycle. *)

val read : light:bool -> Workspace.config -> snapshot
(** Read the workspace's dashboard shell snapshot. *)

val make_field :
  authorize:('ctx -> (Workspace.config, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Build [Query.dashboardShell(light: Boolean): DashboardShell!] once with
    the schema. The caller authorizes every read before accessing any
    snapshot or workspace state. *)

val make_host_disk_field :
  authorize:('ctx -> (Workspace.config, Gql_field_error.t) result) ->
  ('ctx, unit) Gql_field_error.Schema.field
(** Build [Query.hostDisk: DashboardShellDiskObservation] once with the
    schema. It reads {!Keeper_disk_pressure.snapshot_json} for the
    workspace's [.masc] directory, the path the host disk observer measures.
    The probe cache can answer with the observer's last measurement, and a
    new probe answers otherwise, so a reader that follows [host_disk] reads
    the announced disk or a newer one. [null] when
    the probe's answer does not decode. The caller authorizes every read
    before the probe. *)

module For_testing : sig
  val reset_decode_cache : unit -> unit
  val snapshot_decode_hits : unit -> int
  val snapshot_decode_misses : unit -> int
end
