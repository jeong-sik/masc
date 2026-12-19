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

type answers
(** What [Query.dashboardShell] answers from one Shell publication, with and
    without [light], less the time the build stamped on it. A member of the
    published JSON the query does not answer, such as the runtime resolution
    and its open file counts, is no part of it. *)

val answers :
  config:Workspace.config -> shell:Yojson.Safe.t -> shell_light:Yojson.Safe.t -> answers

val equal_answers : answers -> answers -> bool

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
    schema. Each read probes the workspace's [.masc] directory, the path the
    host disk observer measures, without the probe cache
    ({!Keeper_disk_pressure.measured_json}), so a reader that follows
    [host_disk] reads a measurement taken after the announcement. [null] when
    the probe's answer does not decode. The caller authorizes every read
    before the probe. *)

module For_testing : sig
  val reset_decode_cache : unit -> unit
  val snapshot_decode_hits : unit -> int
  val snapshot_decode_misses : unit -> int
end
