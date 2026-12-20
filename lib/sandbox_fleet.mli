(** A local sandbox inventory. This module reads declarations and cached
    reports. It never launches a guest, a network probe or a subprocess. *)

open Sandbox_fleet_types

val empty_tool_metrics : tool_metrics_24h

val read_24h_tool_series :
  now:float -> base_path:string -> (Tool_metrics_series.t, string) result

val build_fallback_snapshot : now:float -> base_path:string -> fleet_snapshot
(** Only local observations. Reachability and guest presence remain pending. *)

val with_host_storage : base_path:string -> fleet_snapshot -> fleet_snapshot
(** Measure the disk for this answer. Keep the cached inventory independent
    of the lifetime of a storage measurement. *)

val find_keeper_sandbox : keeper:string -> fleet_snapshot -> keeper_sandbox_detail option
