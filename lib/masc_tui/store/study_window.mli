(** Add-on questions and their read-only follow-up in the current workspace. *)
open Masc_tui_core
open Masc_tui_protocol

val available : Model.t -> bool
val active : Model.t -> bool
val announced : Model.t -> Wire_lane_addons.lane_addon_ask_row option
val next_question : Model.t -> Wire_lane_addons.lane_addon_ask_row option
(** The next open question in arrival order, only while switching would
    leave no refusal or in-flight submission behind. What was picked or
    typed stays with its question. *)

val show_question : Wire_lane_addons.lane_addon_ask_row -> Model.t -> Model.t * Cmd.t list
val show : Wire_study.query -> Model.t -> Model.t * Cmd.t list
val recorded : declaration_id:string -> ask_id:string -> Model.t -> Model.t * Cmd.t
(** Remove one recorded answer from the pending queue and from the unfinished
    ones, and request the next read. *)

type recovery = Unavailable | Check_record | Checking
val recovery : Model.t -> recovery
val check_record : Model.t -> Model.t * Cmd.t list
(** Check the open quiz only. A missing record or failed read leaves the draft in place. *)

val refresh : Model.t -> Model.t * Cmd.t list
val changed : Model.t * Cmd.t list -> Model.t * Cmd.t list
val receive :
  now:Clock.Mono.t -> generation:int ->
  (Wire_study.reply, Msg.http_error) result -> Model.t -> Model.t * Cmd.t list
