(** One typed projection for sandbox inspection and navigation. *)

open Masc_tui_protocol

type section = Resources | Metrics | Events

type row =
  | Heading of section
  | Spacer
  | Guest of Wire_infra.microvm_guest
  | Socket of Wire_infra.socket_status
  | Shim of Wire_infra.shim_parity
  | Allocation of Wire_infra.microvm_guest
  | Volume of Wire_infra.volume_status
  | Pool of Wire_infra.ssh_pool
  | Account of Wire_infra.ssh_pool
  | Reachability of Wire_infra.ssh_reachability
  | Sessions of Wire_infra.ssh_pool
  | Dispatch of Yojson.Safe.t
  | Backend of string
  | Binding of string
  | Endpoint of string
  | Network of Wire_infra.sandbox_network_mode
  | Calls of Wire_infra.tool_measurement
  | Latency of Wire_infra.tool_measurement
  | Failures of Wire_infra.tool_measurement
  | Attributed_only_note
  | Metrics_unavailable of Wire_infra.tool_absence

type layout = {
  chart : (int * Wire_infra.tool_measurement) option;
  band_height : int;
  rows : row list;
  event_capacity : int;
}

val layout : zoomed:bool -> height:int -> Wire_infra.keeper_sandbox_detail -> layout
val metrics : Wire_infra.keeper_sandbox_detail -> Wire_infra.tool_metrics_24h
val absence_label : Wire_infra.tool_absence -> Masc_tui_core.Say.t
val coverage_note : Masc_tui_core.Say.t
val calls_label : lang:Masc_tui_core.Say.lang -> Wire_infra.tool_measurement -> string
val summary : lang:Masc_tui_core.Say.lang -> Wire_infra.tool_metrics_24h ->
  string * Masc_tui_core.Theme.status_token
val network_mode : Wire_infra.sandbox_network_mode -> string
val json_lines : Wire_infra.keeper_sandbox_detail -> Masc_tui_ui.Json_tree.line list
(** Flatten the observed fields with the same secret redaction for both consumers. *)

val retained : keeper:string -> Infra_store.t -> bool
val notices :
  keeper:string ->
  fallback:Infra_store.sandbox_fallback_source option ->
  Infra_store.t ->
  (Masc_tui_core.Say.t * Masc_tui_core.Theme.status_token) list
(** Status and source lines shared by both inspectors and scroll bounds. *)
