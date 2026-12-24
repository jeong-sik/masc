(** The branches of [Update_http.apply_http_reply] for the confirmation of a Goal.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_protocol

val goal_confirmation :
  goal_id:string ->
  (Wire_goals.goal_confirmation_proof, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
