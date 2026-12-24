(** Tools: the usage window, the catalog as a tree, tool quality, gate events, and what a Keeper waits for. *)

open Masc_tui_core
open Masc_tui_protocol

type tool_family_group = {
  family : string option;
  tools : Wire_tool_catalog.tool_catalog_entry list;
}

type catalog_calls = Unreported_calls | Observed_calls of int | Partial_calls of int

type tool_domain_group = {
  domain : string;
  families : tool_family_group list;
  total_calls : catalog_calls;
}

type tool_selection = {
  entry : Wire_tool_catalog.tool_catalog_entry;
  header_row : int;
  item_row : int;
}

type tool_catalog = {
  groups : tool_domain_group list;
  count : int;
  selected : tool_selection option;
}

val cycle_tools_window : Runtime_state.t -> Runtime_state.t

val daily_tool_usage : Runtime_state.t -> Tool_usage.slot

val selected_tool_usage : Runtime_state.t -> Tool_usage.slot

val map_tool_usage : (Tool_usage.t -> Tool_usage.t) -> Runtime_state.t -> Runtime_state.t

val apply_tools_dashboard :
  observed_at:Clock.Mono.t -> Wire_tool_catalog.tools_dashboard_snapshot -> Runtime_state.t -> Runtime_state.t

val tool_entry : name:string -> Runtime_state.t -> Wire_tool_catalog.tool_catalog_entry option
(** Look up the published name independently of the current text filter. *)

val tool_backend : name:string -> Runtime_state.t -> string
(** The backend of a published label. A direct MCP invocation outside
    the inventory is already addressed by its exact tool name. *)

val tool_detail : name:string -> Runtime_state.t -> Tool_usage.slot
(** Read the selected metrics window under the backend name. *)

val filtered_tool_catalog_entries : Runtime_state.t -> Wire_tool_catalog.tool_catalog_entry list

val tool_catalog : Runtime_state.t -> tool_catalog
(** Group and order the current selection once. Each backend contributes
    at most once per domain. Partial calls are a lower bound over reported
    backends. The selected tool and its scroll anchors refer to these groups. *)

val selected_tool_catalog_entry : Runtime_state.t -> Wire_tool_catalog.tool_catalog_entry option

val apply_tool_quality :
  observed_at:Clock.Mono.t -> Wire_tool_quality.tool_quality_snapshot -> Runtime_state.t -> Runtime_state.t

val apply_gate_tool_events :
  observed_at:Clock.Mono.t -> Wire_gate.gate_tool_events_snapshot -> Runtime_state.t -> Runtime_state.t

val apply_keeper_waiting_inventory :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_waiting.keeper_waiting_inventory ->
  Runtime_state.t ->
  Runtime_state.t

val is_keeper_waiting_inventory_absent : keeper:string -> Runtime_state.t -> bool

val mark_keeper_waiting_inventory_absent : keeper:string -> Runtime_state.t -> Runtime_state.t

val clear_keeper_waiting_inventory_absent : keeper:string -> Runtime_state.t -> Runtime_state.t

val keeper_waiting_inventory_for :
  keeper:string -> Runtime_state.t -> Wire_keeper_waiting.keeper_waiting_inventory option

val keeper_board_attention_status_for :
  keeper:string -> Runtime_state.t -> Wire_board_attention.board_attention_status Observed.t
(** Returns the Board-attention status slot for [keeper], or [Observed.absent]
    when no read has landed for that Keeper yet. *)

val apply_keeper_board_attention_status :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_board_attention.board_attention_status ->
  Runtime_state.t ->
  Runtime_state.t

val update_keeper_board_attention_status :
  keeper:string ->
  (Wire_board_attention.board_attention_status Observed.t ->
   Wire_board_attention.board_attention_status Observed.t) ->
  Runtime_state.t ->
  Runtime_state.t
(** Updates the Board-attention status slot for [keeper], passing
    [Observed.unreported] when [keeper] has no entry yet. *)

val tool_catalog_after_move : Runtime_state.t -> delta:int -> int * tool_catalog
