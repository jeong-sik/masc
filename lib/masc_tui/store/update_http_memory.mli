(** The branches of [Update_http.apply_http_reply] for memory reads that are not
    part of the Knowledge screen's own store: health, the workspace ledger and
    context, a Keeper's journal, and a person's memories.

    Each function takes the payload of one [Msg.http_reply] constructor and is
    named after it without the [Reply_] prefix. *)
open Masc_tui_core
open Masc_tui_protocol

val memory_health_keeper :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_memory_health.keeper_memory_health_row option, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val workspace_memory_ledger :
  now:Clock.Mono.t ->
  (Wire_workspace_memory.workspace_memory_ledger, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val workspace_memory_context :
  now:Clock.Mono.t ->
  (Wire_workspace_memory.workspace_memory_context, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val keeper_memory_journal :
  now:Clock.Mono.t ->
  keeper:string ->
  (Wire_keeper_memory_journal.keeper_memory_journal, Msg.http_error) result ->
  Model.t ->
  Model.t * Cmd.t list

val personal_memory :
  now:Clock.Mono.t ->
  keeper:string ->
  generation:int ->
  answer:(Wire_personal_memory.inventory, Wire_personal_memory.read_failure) result Msg.personal_memory_answer ->
  Model.t ->
  Model.t * Cmd.t list

val personal_memory_retraction :
  now:Clock.Mono.t ->
  request:Wire_personal_memory.retraction_request ->
  answer:Wire_personal_memory.retraction_outcome Msg.personal_memory_answer ->
  Model.t ->
  Model.t * Cmd.t list
