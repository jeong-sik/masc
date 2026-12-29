(** Add-ons: installed ones, the catalog, a machine held open on screen, and their actions. *)

open Masc_tui_core
open Masc_tui_protocol

val invalidate_impact : Runtime_state.t -> Runtime_state.t
(** Re-read the installation's connections on the next visible step.
    A notice about wiring does not change the open log or the inventory. *)

val live_action_worker :
  Wire_lane_addons.lane_addons_snapshot -> Runtime_state.pending_action -> bool

val unlisted_actions : session:Rbac.auth_session -> Runtime_state.t -> Runtime_state.pending_action list
(** Locally tracked requests that cannot be refreshed from the live inventory.
    The operator can still ask for a specific receipt. *)

val apply_lane_addons :
  observed_at:Clock.Mono.t -> Wire_lane_addons.lane_addons_snapshot -> Runtime_state.t -> Runtime_state.t

val apply_lane_addon_asks :
  observed_at:Clock.Mono.t -> Wire_lane_addons.lane_addon_ask_row list -> Runtime_state.t -> Runtime_state.t

val lane_addon_asks_list : Runtime_state.t -> Wire_lane_addons.lane_addon_ask_row list

val open_lane_addon_asks : Runtime_state.t -> Wire_lane_addons.lane_addon_ask_row list

val apply_history :
  observed_at:Clock.Mono.t -> Wire_lane_addons.lane_addons_snapshot -> Runtime_state.t -> Runtime_state.t

val pending_question_count : session:Rbac.auth_session -> Runtime_state.t -> int Observed.t option
(** [None] excludes the operator inbox from the session's reads and counts.
    [Some] keeps the read state, including an unanswered request. *)

val selected_open_asks : Runtime_state.t -> Wire_lane_addons.lane_addon_ask_row list

val inspected_instance : Runtime_state.t -> Wire_lane_addons.addon_instance option
(** The instance being read, which can be a retained record. *)

val selected_addon_instance : Runtime_state.t -> Wire_lane_addons.addon_instance option

val selected_question_to_answer :
  session:Rbac.auth_session -> Runtime_state.t -> Wire_lane_addons.lane_addon_ask_row option
(** Members can read shared questions. Only the operator's action key
    switches from running an installation to answering for it. *)

val selected_live_machine : Runtime_state.t -> (Wire_machine_stream.source * string) option

val open_machine_view : instance_id:string -> Wire_machine_stream.source -> Runtime_state.t -> Runtime_state.t

val close_machine_view : ?restore_selection:bool -> Runtime_state.t -> Runtime_state.t

val apply_machine_publication :
  subscription:Wire_machine_stream.subscription ->
  Wire_machine_stream.publication -> Runtime_state.t -> Runtime_state.t * Wire_machine_stream.subscription option
(** Records what the stream published for the open view. [Some] names the
    view whose screen read starts now. A publication for another view leaves
    [t] physically unchanged. *)

val apply_machine_screen :
  subscription:Wire_machine_stream.subscription ->
  (Masc_tui_term.Png_decode.rgba_image, string) result -> Runtime_state.t ->
  Runtime_state.t * Wire_machine_stream.subscription option
(** Records a screen read's answer. [Some] names the view whose next read
    starts now, because a frame was announced during this one. *)

val set_view : Runtime_state.addon_view -> Runtime_state.t -> Runtime_state.t

val apply_addon_package_catalog :
  observed_at:Clock.Mono.t -> Wire_lane_addon_packages.addon_package_catalog -> Runtime_state.t -> Runtime_state.t

val apply_addon_package_preview :
  observed_at:Clock.Mono.t ->
  manifest_path:string ->
  Wire_lane_addon_packages.addon_package_preview ->
  Runtime_state.t ->
  Runtime_state.t

val filtered_addon_catalog_entries : Runtime_state.t -> Wire_lane_addon_packages.addon_catalog_entry list

val selected_addon_catalog_entry : Runtime_state.t -> Wire_lane_addon_packages.addon_catalog_entry option

val selected_catalog_preview :
  Runtime_state.t ->
  (Wire_lane_addon_packages.addon_package_preview * Wire_lane_addon_packages.carried_package option) option
(** A fresh preview and its server registration settings, matched by path, ID and revision. *)

val catalog_action_preview :
  Runtime_state.t ->
  (Wire_lane_addon_packages.addon_package_preview * Wire_lane_addon_packages.carried_package option, Say.t) result
(** A failed inspection remains visible, but offers neither registration nor attachment. *)

val apply_addon_declaration_doc :
  observed_at:Clock.Mono.t ->
  source_path:string ->
  Wire_lane_addons.addon_declaration_document ->
  Runtime_state.t ->
  Runtime_state.t

val apply_addon_action_receipt :
  observed_at:Clock.Mono.t -> Wire_lane_addons.addon_action_receipt -> Runtime_state.t -> Runtime_state.t

val apply_addon_slice :
  observed_at:Clock.Mono.t -> Wire_lane_addons.addon_slice_snapshot -> Runtime_state.t -> Runtime_state.t
