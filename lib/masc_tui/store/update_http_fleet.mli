(** The branches of [Update_http.apply_http_reply] for the shell, the roster, the
    running turns and what stops or starts one.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val dashboard_shell :
  now:Clock.Mono.t ->
  (Wire_dashboard_shell.dashboard_shell, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keepers_roster :
  now:Clock.Mono.t ->
  started_at:Clock.Mono.t ->
  (Wire_keepers_roster.keepers_roster * Wire_keepers_roster.keeper_roster_extras option * string option, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_row :
  now:Clock.Mono.t ->
  keeper:string ->
  observer_instance_id:string ->
  started_at:Clock.Mono.t ->
  (Wire_keepers_roster.named_roster_row * Wire_keepers_roster.candle_observation option, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_turns :
  now:Clock.Mono.t ->
  started_at:Clock.Mono.t ->
  (Wire_keeper_turns.keeper_turn_row list * string option, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_turn_records :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_turn_context_fill.keeper_turn_records, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val turn_interrupt :
  now:Clock.Mono.t ->
  keeper:string ->
  target:Cmd.keeper_turn_interrupt_target ->
  (Wire_turn_interrupt.turn_interrupt_response, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_run_next :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_control.priority_receipt, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
