(** Sandbox inventory. Only the background builder supplies guest probes.
    No inventory action launches a guest. *)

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

type firecracker_observation =
  { guest_name : string
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; presence : guest_presence
  ; socket : agent_socket
  ; size : guest_size
  }

val read_firecracker_inventory :
  base_path:string -> timeout_sec:float ->
  ((string * firecracker_observation) list, string) result

val build :
  base_path:string ->
  probe:probe_state ->
  endpoints:endpoints ->
  ?apple_inventory:(unit -> (Keeper_microvm_guest_inventory.t, string) result) ->
  ?firecracker_inventory:(unit -> ((string * firecracker_observation) list, string) result) ->
  ?tool_series:(Tool_metrics_series.t, string) result ->
  ?volume_gc_report:Yojson.Safe.t ->
  unit ->
  fleet_snapshot
(** Project the provided observations with a single Keeper profile snapshot.
    Each declared backend uses at most one inventory call. An
    omitted or failed tool read produces an explicit absence at all levels.
    Only the fleet includes calls whose Keeper was not recorded. *)

type keeper_observation_error =
  | Missing_keeper
  | Unreadable_profile of string
  | Backend_unavailable of { backend : string; detail : string }

val observe_keeper :
  base_path:string ->
  keeper:string ->
  observe:(Exec_ssh_endpoint.t -> ssh_reachability) ->
  apple_inventory:(unit -> (Keeper_microvm_guest_inventory.t, string) result) ->
  firecracker_inventory:(unit -> ((string * firecracker_observation) list, string) result) ->
  now:float ->
  (keeper_sandbox_detail, keeper_observation_error) result
(** Refresh the selected Keeper using a single configuration snapshot.
    A shared endpoint keeps its declared members. No other endpoint is
    contacted. Guest inventory providers can list the selected backend. *)

val keeper_of_detail : keeper_sandbox_detail -> string

val read_24h_tool_series :
  now:float -> base_path:string -> (Tool_metrics_series.t, string) result

val build_fallback_snapshot : now:float -> base_path:string -> fleet_snapshot
(** Only local observations. Reachability and guest presence remain pending. *)

val host_storage : base_path:string -> Yojson.Safe.t

val current : base_path:string -> fleet_snapshot -> fleet_snapshot
(** The held inventory with what every answer reads anew: the disk, and the
    internet access that each Keeper's file declares, so a saved change shows
    without a probe. A Firecracker row keeps the access of its running guest. *)

val current_details :
  base_path:string ->
  (probe_state * keeper_sandbox_detail) list ->
  (probe_state * keeper_sandbox_detail) list
(** Same network-mode refresh as [current] for separately observed details.
    Never measures the host disk or another guest. *)

val find_keeper_sandbox : keeper:string -> fleet_snapshot -> keeper_sandbox_detail option
