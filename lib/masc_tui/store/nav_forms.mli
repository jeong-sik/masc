(** Opens the form an action needs before it can be sent. *)

open Masc_tui_core
open Masc_tui_protocol

val open_inline_modal : Model.t -> Nav.inline_action_kind -> Model.t * Cmd.t list

val open_harness_overrule_for_context :
  verdict:Wire_verification.harness_verdict_decision ->
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_schedule_form_populated : Model.t -> Model.t * Cmd.t list

val open_ask_modal :
  ?preselect_choice_1based:int ->
  Model.t ->
  Wire_approvals.ask_row ->
  Model.t * Cmd.t list
