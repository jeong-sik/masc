(** One typed projection for sandbox inspection and navigation. *)

open Masc_tui_protocol

type section = Resources | Metrics | Events

(** What the last storage cleanup pass has to say about one Keeper. *)
type cleanup =
  | Not_run_yet  (** No pass has finished since the server started. *)
  | Declaration_unread of string  (** The pass chose no step. The text says why. *)
  | Still_running  (** Its attempt from an earlier pass has not returned yet. *)
  | Finished of Sandboxes_graphql_t.keeper_cleanup_result

(** The volumes that Keepers left, as the last report counted them. *)
type observed_volumes =
  { count : int
  ; size_bytes : int  (** Leaves out [size_unknown] of the [count]. *)
  ; size_unknown : int
  }

type left_volumes =
  | Report_pending
  | Report_skipped
  | Count_unavailable
  | Counted of observed_volumes
  | Partially_read of { records_not_read : int; observed : observed_volumes option }
      (** The total is unknown, even if no volume was found in the readable records. *)
  | Not_read of string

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
  | Cleanup of cleanup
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

val layout :
  zoomed:bool ->
  height:int ->
  infra:Infra_store.t ->
  Wire_infra.keeper_sandbox_detail ->
  layout
(** The rows of one sandbox. [infra] holds the cleanup results read with the
    fleet. *)

val cleanup_to_check : Sandboxes_graphql_t.keeper_cleanup -> string list
(** The Keepers whose cleanup asks for a look: a step that failed or left
    something behind, a declaration it could not read, an attempt that has not
    returned. Each once, by name. *)

type summary_layout = {
  show_microvm_card : bool;
  show_ssh_card : bool;
  show_storage_card : bool;
  storage_first : bool;
  quiet_empty_groups : Masc_tui_core.Say.t list;
  gc_details : Yojson.Safe.t option;
      (** Remaining report fields after taking out the old-volume reading. *)
  volume_lines : (Masc_tui_core.Say.t * bool) list;
      (** Full-width notices and whether each needs attention. *)
  top_height : int;
}

val ssh_catalog_unavailable : Wire_infra.sandboxes_snapshot -> bool

val left_volumes : Wire_infra.sandboxes_snapshot -> left_volumes
(** A zero count requires a complete reading. A missing report, a skipped
    pass and a report without a usable count remain distinct. *)

val compact_notices :
  Wire_infra.sandboxes_snapshot ->
  [ `Tools of Wire_infra.tool_metrics_24h
  | `Cleanup of string list
  | `Scopes of int ]
  list
(** What the summary has to say beside its counts. *)

val summary_layout :
  wide:bool -> Wire_infra.sandboxes_snapshot -> summary_layout
(** The summary above the list. Empty groups collapse into one quiet line, and
    a storage alert leads on the left. *)

val summary_height : wide:bool -> Infra_store.t -> int
(** The lines the summary takes. The screen, the pane rectangles and the
    scroll bound all split the body by it. *)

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
