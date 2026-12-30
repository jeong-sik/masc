(** A request can be applied while its writer is still stopped. *)
open Masc_tui_core
open Masc_tui_protocol

val answered :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_world_memory.memory_act_answer, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list
