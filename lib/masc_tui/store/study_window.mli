(** Add-on questions and their read-only follow-up in the current workspace. *)
open Masc_tui_core
open Masc_tui_protocol

val available : Model.t -> bool
val active : Model.t -> bool
val announced : Model.t -> Wire_lane_addons.lane_addon_ask_row option
val show_question : Wire_lane_addons.lane_addon_ask_row -> Model.t -> Model.t * Cmd.t list
val show : Wire_study.query -> Model.t -> Model.t * Cmd.t list
val refresh : Model.t -> Model.t * Cmd.t list
val changed : Model.t * Cmd.t list -> Model.t * Cmd.t list
val receive :
  now:Clock.Mono.t -> generation:int ->
  (Wire_study.reply, Msg.http_error) result -> Model.t -> Model.t * Cmd.t list
