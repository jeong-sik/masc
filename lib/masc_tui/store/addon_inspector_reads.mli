(** Reads which belong to the selected installation only. *)

open Masc_tui_core
open Masc_tui_protocol

val requested : force:bool -> Model.t -> Cmd.get_request list
val follow : now:Clock.Mono.t -> Model.t -> Cmd.t list -> Model.t * Cmd.t list

val visible : Model.t -> bool
val detach_kind : Wire_lane_addons.addon_instance -> Nav.inline_action_kind

val impact :
  now:Clock.Mono.t -> target:Wire_addon_impact.target -> started_at:Clock.Mono.t ->
  (Wire_addon_impact.t, Msg.http_error) result -> Model.t -> Model.t * Cmd.t list

val logs :
  now:Clock.Mono.t -> target:Wire_addon_impact.log_target -> started_at:Clock.Mono.t ->
  (Wire_addon_impact.logs, Msg.http_error) result -> Model.t -> Model.t * Cmd.t list
