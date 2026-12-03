(** Settles a generic HTTP action acknowledgement against the submitting form
    and refreshes the view requested by its [Msg.ack_effect]. *)
open Masc_tui_core

val apply :
  now:Clock.Mono.t ->
  label:Say.t ->
  ack_scope:Msg.ack_effect ->
  for_modal:Nav.inline_action_kind option ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
