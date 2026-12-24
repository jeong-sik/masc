(** Opens a diagram of a Keeper's memory, and changes what it draws. *)

open Masc_tui_core
open Masc_tui_protocol

val open_memory_diagram :
  now:Clock.Mono.t ->
  kind:Knowledge_state.memory_diagram_kind ->
  Model.t ->
  Model.t * Cmd.t list

val cycle_memory_diagram_mode :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_memory_diagram_kind :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val refresh_open_memory_diagram :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val pin_memory_diff_range : Model.t -> Model.t * Cmd.t list

val keeper_facts_categories :
  Wire_keeper_memory.keeper_memory_facts ->
  (string * Wire_keeper_memory.keeper_ordinary_fact list) list

val selected_memory_reading : ?force_diff:bool -> keeper_opt:string option -> Model.t -> Knowledge_state.memory_reading_entry option
