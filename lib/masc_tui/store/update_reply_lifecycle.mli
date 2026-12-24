(** Settle the submitting form. A late committed resume may initiate a boot
    only while the same operation is still pending for this Keeper. *)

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
