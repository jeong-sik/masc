(** Keeper writes and the matching confirmation forms. A checkpoint reply
    that carries the updated inventory needs no second inventory request. *)

open Masc_tui_core
open Masc_tui_protocol

val checkpoint_purge :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_checkpoints.checkpoint_purge_result, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val checkpoint_delete :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_checkpoints.checkpoint_delete_result, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val control :
  now:Clock.Mono.t ->
  keeper:string ->
  label:Say.t ->
  (unit, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list

val purge :
  now:Clock.Mono.t ->
  keeper:string ->
  submission_id:int ->
  (Wire_keeper_lifecycle.purge_receipt, Msg.http_error) result ->
  Model.t -> Model.t * Cmd.t list
