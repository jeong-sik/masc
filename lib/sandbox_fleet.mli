(** A local sandbox inventory. The builder joins declarations and cached
    reports without launching any guests or probes. *)

open Sandbox_fleet_types

val ssh_binding_code : ssh_binding_state -> string
val binding_state : ssh_unbound_keeper -> ssh_binding_state
val remote_endpoint : ssh_unbound_keeper -> string option

val check_shim_parity : base_path:string -> shim_parity

type endpoints =
  ((Keeper_sandbox_ssh.configured_endpoint * ssh_reachability) list, string) result

val endpoints :
  base_path:string -> observe:(Exec_ssh_endpoint.t -> ssh_reachability) -> endpoints
(** Read the endpoint catalog once. Keep each observation attached to the
    declaration it measured, including that declaration's note. The caller
    owns [observe] and any network activity. *)

val build :
  base_path:string ->
  probe:probe_state ->
  endpoints:endpoints ->
  ?apple_inventory:(Keeper_microvm_guest_inventory.t, string) result ->
  ?tool_series:(Tool_metrics_series.t, string) result ->
  ?volume_gc_report:Yojson.Safe.t ->
  unit ->
  fleet_snapshot
(** Project the provided observations with a single Keeper profile snapshot.
    An omitted inventory has no observations of guest presence. An
    omitted or failed tool read produces an explicit absence at all levels.
    Only the fleet includes calls whose Keeper was not recorded. *)

val read_24h_tool_series :
  now:float -> base_path:string -> (Tool_metrics_series.t, string) result

val build_fallback_snapshot : now:float -> base_path:string -> fleet_snapshot
(** Only local observations. Reachability and guest presence remain pending. *)

val host_storage : base_path:string -> Yojson.Safe.t

val with_host_storage : base_path:string -> fleet_snapshot -> fleet_snapshot
(** Measure the disk for this answer. Keep the cached inventory independent
    of the lifetime of a storage measurement. *)

val find_keeper_sandbox : keeper:string -> fleet_snapshot -> keeper_sandbox_detail option
