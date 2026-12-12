(** Runtime write replies. Lane replies identify an operation and a lane.
    Other replies identify only a family of forms. *)

open Masc_tui_core
open Masc_tui_protocol

val lane :
  now:Clock.Mono.t ->
  lane_id:string ->
  operation:[ `Create | `Update | `Delete ] ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val preset :
  now:Clock.Mono.t ->
  label:Say.t ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val routing :
  now:Clock.Mono.t ->
  label:Say.t ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val declaration :
  now:Clock.Mono.t ->
  file_name:string ->
  (Wire_runtime.addon_declaration_document, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val addon_action :
  now:Clock.Mono.t ->
  (Wire_runtime.addon_action_receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val browser :
  now:Clock.Mono.t ->
  label:Say.t ->
  (Wire_runtime.browser_op_receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
