(** Runtime write replies. Forms are matched by family. *)

open Masc_tui_core
open Masc_tui_protocol

val preset :
  now:Clock.Mono.t ->
  submission_id:int option ->
  label:Say.t ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val declaration :
  now:Clock.Mono.t ->
  submission_id:int ->
  file_name:string ->
  (Wire_lane_addons.addon_declaration_receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val addon_action :
  now:Clock.Mono.t -> instance_id:string -> request_id:string -> submission_id:int ->
  operation:[ `Post | `Lookup ] ->
  (Wire_lane_addons.addon_action_receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val browser :
  now:Clock.Mono.t ->
  modal_submission_id:int option ->
  request:Wire_browser_lane.browser_operation ->
  (Wire_browser_lane.browser_op_receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
