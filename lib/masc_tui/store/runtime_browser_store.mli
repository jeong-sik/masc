(** Browser: its clients, their tabs, and the page read from one. *)

open Masc_tui_core
open Masc_tui_protocol

val apply_browser_lane :
  observed_at:Clock.Mono.t -> Wire_browser_lane.browser_lane_status -> Runtime_state.t -> Runtime_state.t

val browser_tabs_for :
  client_id:string -> Runtime_state.t -> Wire_browser_lane.browser_tabs_response Observed.t

(** A result from a different client or browser space cannot replace the
    selection. Deferred and refused replies give no selectable tabs. *)
val apply_browser_tabs :
  observed_at:Clock.Mono.t ->
  client_id:string ->
  Wire_browser_lane.browser_tabs_response ->
  Runtime_state.t ->
  Runtime_state.t

(** Reserve [next_tab_read] for this client. Replacing the client or
    reserving another read makes any older reply ineligible. *)
val mark_browser_tabs_loading :
  read:Observed.read -> client_id:string -> Runtime_state.t -> Runtime_state.t

val mark_browser_tabs_failed :
  at:Clock.Mono.t ->
  client_id:string ->
  reason:string ->
  retryable:bool ->
  Runtime_state.t ->
  Runtime_state.t

val toggle_browser_right_focus : Runtime_state.t -> Runtime_state.t

val filtered_browser_clients : Runtime_state.t -> Wire_browser_lane.browser_client_row list

val filtered_browser_tabs : Runtime_state.t -> Wire_browser_lane.browser_tab_row list

val selected_browser_client : Runtime_state.t -> Wire_browser_lane.browser_client_row option

val selected_browser_tab : Runtime_state.t -> Wire_browser_lane.browser_tab_row option

val target_is_current : Wire_browser_lane.browser_target -> Runtime_state.t -> bool
(** Require the same browser connection and, when a tab is selected, the
    same tab. A slash command can explicitly select an unlisted tab. *)

val apply_browser_scene :
  observed_at:Clock.Mono.t ->
  Wire_browser_lane.browser_scene_snapshot ->
  Runtime_state.t ->
  Runtime_state.t

val apply_browser_screenshot :
  observed_at:Clock.Mono.t ->
  Wire_browser_lane.browser_screenshot_meta ->
  Runtime_state.t ->
  Runtime_state.t

val apply_browser_op_receipt :
  observed_at:Clock.Mono.t -> Wire_browser_lane.browser_op_receipt -> Runtime_state.t -> Runtime_state.t
