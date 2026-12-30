(** The branches of [Update_http.apply_http_reply] for connectors, add-ons,
    browsers and the screen of a machine.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val machine_screen :
  now:Clock.Mono.t ->
  (Wire_machine_stream.subscription * (Masc_tui_term.Png_decode.rgba_image, Msg.http_error) result) ->
  Model.t ->
  Model.t * Cmd.t list

val connectors :
  now:Clock.Mono.t ->
  (Wire_connectors.connector_row list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val browser_lane :
  now:Clock.Mono.t ->
  (Wire_browser_lane.browser_lane_status, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val browser_tabs :
  now:Clock.Mono.t ->
  client_id:string ->
  generation:int ->
  (Wire_browser_lane.browser_tabs_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val addon_history :
  now:Clock.Mono.t ->
  (Wire_lane_addons.lane_addons_snapshot, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val addon_impact :
  now:Clock.Mono.t ->
  target:Wire_addon_impact.target ->
  started_at:Clock.Mono.t ->
  (Wire_addon_impact.t, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val addon_logs :
  now:Clock.Mono.t ->
  target:Wire_addon_impact.log_target ->
  started_at:Clock.Mono.t ->
  (Wire_addon_impact.logs, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lane_addons :
  now:Clock.Mono.t ->
  (Wire_lane_addons.lane_addons_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lane_addon_asks :
  now:Clock.Mono.t ->
  (Wire_lane_addons.lane_addon_ask_row list, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lane_addon_ask_answer :
  now:Clock.Mono.t ->
  declaration_id:string ->
  ask_id:string ->
  (Wire_lane_addons.untold_keeper option, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val addon_package_catalog :
  now:Clock.Mono.t ->
  (Wire_lane_addon_packages.addon_package_catalog, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val addon_package_preview :
  now:Clock.Mono.t ->
  manifest_path:string ->
  (Wire_lane_addon_packages.addon_package_preview, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val connector_names :
  now:Clock.Mono.t ->
  connector:string ->
  scope:Wire_connectors.connector_name_scope ->
  (Wire_connectors.connector_names_page, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lane_addon_declaration :
  now:Clock.Mono.t ->
  read_id:int ->
  source_path:string ->
  (Wire_lane_addons.addon_declaration_document, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lane_addon_slice :
  now:Clock.Mono.t ->
  (Wire_lane_addons.addon_slice_snapshot, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lane_addon_mutation :
  now:Clock.Mono.t ->
  submission_id:int option ->
  (Wire_addon_mutation.receipt, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val lane_addon_operator :
  now:Clock.Mono.t ->
  instance_id:string ->
  mode_label:string ->
  (Yojson.Safe.t, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val browser_scene :
  now:Clock.Mono.t ->
  client_id:string ->
  tab_id:int ->
  (Wire_browser_lane.browser_scene_snapshot Wire_browser_lane.browser_view, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val browser_screenshot :
  now:Clock.Mono.t ->
  client_id:string ->
  tab_id:int ->
  (Wire_browser_lane.browser_screenshot_meta Wire_browser_lane.browser_view, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
