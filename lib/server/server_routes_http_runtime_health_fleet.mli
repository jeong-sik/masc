(** Server_routes_http_runtime_health_fleet — fleet-level health field helpers.

    Extracted from [server_routes_http_runtime.ml] during godfile decomposition.
    Contains keeper reaction ledger, FD accountant, fleet resolution,
    runtime truth, and contract-verification health JSON renderers. *)

val keeper_reaction_ledger_health_json :
  execution_snapshot:Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot ->
  unit -> Yojson.Safe.t
(** An unread Keeper census produces [status=unavailable], an unknown
    [keeper_count], and [keepers_listing=unreadable] with the read error.
    Uses the same canonical execution snapshot as the queue-health projection
    to distinguish ordinary retained pending work from operator faults. *)

val keeper_owner_health_json : unit -> Yojson.Safe.t
(** Preserves an unread census as unavailable rather than a healthy empty fleet. *)

val keeper_board_event_collection_health_json : unit -> Yojson.Safe.t
(** Preserves an unread census as unavailable rather than a healthy empty fleet. *)

val keeper_hitl_gate_health_json : unit -> Yojson.Safe.t
(** The keeper_hitl_gate section (task-1665, design D1). Live waits from the
    tool-approval registry over the durable ask counts from the asking
    workspace's queue; see {!Keeper_hitl_gate_health} for the closed
    aggregation. Every computation failure is a distinct projection rather
    than a zero: no server state keeps the live side under
    [snapshot_not_ready], an unread queue goes [unavailable] with an
    operator demand, never an empty count. *)

val paused_keeper_count : Yojson.Safe.t -> int

val runtime_base_path_opt : unit -> string option

val keeper_event_queue_health_dimensions
  :  source_unavailable:bool
  -> Yojson.Safe.t
  -> Yojson.Safe.t
(** Split durable storage integrity from work liveness. A readable queue with
    runnable or retained non-runnable backlog, read errors, or pending
    transition projection is never returned as backlog-clean [status=ok].
    Source age is diagnostic and cannot establish queue residence or a stall.

    [source_unavailable] says whether the summary was read at all: the caller
    knows, because it is the caller that failed to reach the runtime. The
    summary itself only counts what it could read and states no verdict, so
    the returned [status] and [operator_action_required] are decided here and
    nowhere else. *)

val keeper_event_queue_health_json :
  execution_snapshot:Server_routes_http_runtime_fleet_scan.keeper_execution_snapshot ->
  unit ->
  Yojson.Safe.t

val fd_accountant_snapshot_json : unit -> Yojson.Safe.t

val provider_connection_cache_json : unit -> Yojson.Safe.t
(** The installed provider connection cache's counts (RFC-0492 §6): idle
    connections in all and on the origin holding the most, reuses, new
    connections, and connections closed by reason, in all and for reused
    connections alone. [`Null] when no cache is installed. Origins are not named: health is an aggregate surface, which
    does not carry provider identity. *)

val runtime_truth_json :
  build:Build_identity.t ->
  path_diagnostics:Server_base_path_diagnostics.t ->
  keeper_fibers:int ->
  fd_accountant:Yojson.Safe.t ->
  Yojson.Safe.t

val keeper_fleet_runtime_resolution_fields :
  unit -> (string * Yojson.Safe.t) list

val keeper_fleet_runtime_resolution_tools_fields :
  unit -> (string * Yojson.Safe.t) list
(** The full fleet observation's boot-path semantics and paused details,
    without the reaction-ledger scan unused by the Tools projection. *)

val keeper_fleet_runtime_resolution_light_fields :
  ?profile_snapshot:Keeper_types_profile.keeper_profile_snapshot ->
  unit -> (string * Yojson.Safe.t) list

(** The phase sample and raw metadata of a full shell. The light view
    may consume them only during the same publication, for the same
    workspace epoch and matching declarations. *)
type shell_fleet

val shell_fleet_fields : unit -> (string * Yojson.Safe.t) list * shell_fleet option

type shell_profiles
(** A profile snapshot bound to the workspace epoch before collection.
    Its lifetime is a single shell publication. *)

val read_shell_profiles : Workspace.config -> shell_profiles
val shell_profile_snapshot : shell_profiles -> Keeper_types_profile.keeper_profile_snapshot

val paired_running_count : config:Workspace.config -> shell_fleet -> int option
(** [None] on workspace replacement or a different requested workspace.
    The shell must then count from its own configuration. *)

val paired_light_fields :
  config:Workspace.config ->
  profiles:shell_profiles ->
  fleet:shell_fleet option -> (string * Yojson.Safe.t) list
