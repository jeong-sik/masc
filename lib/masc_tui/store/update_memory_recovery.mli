(** A request can be applied while its writer is still stopped. *)
open Masc_tui_core
open Masc_tui_protocol

val begin_request :
  keeper:string -> act:Wire_world_memory.memory_recovery_act -> Model.t -> Model.t * Cmd.post_request

val resume : now:Clock.Mono.t -> keeper:string -> Model.t -> Model.t * Cmd.t list

val answered :
  now:Clock.Mono.t ->
  keeper:string ->
  submission_id:int ->
  (Wire_world_memory.memory_act_answer, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
