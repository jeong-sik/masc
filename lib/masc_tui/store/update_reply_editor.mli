(** Edit responses can outlive the form that issued them. A successful
    write refreshes its catalog even when its form is gone. Only that
    submission may close the form or change its error. *)

open Masc_tui_core
open Masc_tui_protocol

val prompt :
  now:Clock.Mono.t ->
  modal_submission_id:int option ->
  key:string ->
  cleared:bool ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val parameter :
  now:Clock.Mono.t ->
  modal_submission_id:int option ->
  param_key:string ->
  cleared:bool ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val loaded :
  now:Clock.Mono.t ->
  reference:string ->
  Wire_runtime.skill_editor_loaded ->
  Model.t -> Model.t * Cmd.t list
(** Accept a read for the open inspector. Diagnostics follow the source revision. *)

val skill :
  now:Clock.Mono.t ->
  modal_submission_id:int ->
  action:[ `Create | `Save | `Delete ] ->
  reference:string ->
  (Wire_runtime.skill_editor_outcome, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
