(** Settle only the submitting form. A committed pause or resume with
    pending projection refreshes the observed state without another write. *)

open Masc_tui_core
open Masc_tui_protocol

val apply :
  now:Clock.Mono.t ->
  keeper:string ->
  op:Wire_keeper_lifecycle.keeper_lifecycle_op ->
  req_seq:int ->
  modal_submission_id:int option ->
  (Wire_keeper_lifecycle.keeper_lifecycle_reply, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
