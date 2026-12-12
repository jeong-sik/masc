(** Source reads and diagnostic previews may complete after the selected
    revision or draft has changed. Workspace recovery still applies. *)

open Masc_tui_core
open Masc_tui_protocol

val source :
  now:Clock.Mono.t ->
  reference:string ->
  reference_json:Yojson.Safe.t ->
  (Wire_runtime.skill_editor_loaded, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val preview_source :
  reference:string -> Model.t -> Wire_runtime.skill_editor_loaded option
(** Request and reply use the same currently selected, fresh source. *)

val preview :
  now:Clock.Mono.t ->
  reference:string ->
  reference_json:Yojson.Safe.t ->
  (Wire_runtime.skill_editor_preview, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val new_preview :
  now:Clock.Mono.t ->
  preview_id:int ->
  (Wire_runtime.skill_editor_preview, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
