(** Skills: the Keeper whose skills are shown, the selected skill, and the skill editor. *)

open Masc_tui_core
open Masc_tui_protocol

val step_tools_surface_keeper :
  keeper_names:string list -> delta:int -> Runtime_state.t -> Runtime_state.t * string option

val selected_tools_surface_keeper :
  keeper_names:string list -> Runtime_state.t -> string option

val apply_skills :
  observed_at:Clock.Mono.t -> Wire_runtime.skills_snapshot -> Runtime_state.t -> Runtime_state.t

val apply_skill_editor_sources :
  observed_at:Clock.Mono.t -> string list -> Runtime_state.t -> Runtime_state.t

val apply_skill_editor_tools :
  observed_at:Clock.Mono.t -> Wire_runtime.skill_authoring_tool list -> Runtime_state.t -> Runtime_state.t

val apply_skill_editor_loaded :
  observed_at:Clock.Mono.t ->
  reference:string ->
  Wire_runtime.skill_editor_loaded ->
  Runtime_state.t ->
  Runtime_state.t

val skill_editor_loaded_for :
  reference:string -> Runtime_state.t -> Wire_runtime.skill_editor_loaded option

type skill_mutation_target =
  | Loaded_skill of Wire_runtime.skill_editor_loaded
  | Catalog_skill of Yojson.Safe.t

val skill_mutation_target : reference:string -> Runtime_state.t -> skill_mutation_target option
(** A saved or deleted target uses an exact, nonblank skill identity. A read
    alias or ambiguous catalogue name cannot authorize a write. *)

val skill_write_reference : reference:string -> Runtime_state.t -> Yojson.Safe.t option
(** The exact structured reference for an editable skill, if unambiguous. *)

val apply_skill_editor_preview :
  observed_at:Clock.Mono.t -> Wire_runtime.skill_editor_preview -> Runtime_state.t -> Runtime_state.t

val filtered_skill_surfaces : Runtime_state.t -> Wire_runtime.skill_surface_entry list

val selected_skill_surface : Runtime_state.t -> Wire_runtime.skill_surface_entry option

val find_skill_surface : reference:string -> Runtime_state.t -> Wire_runtime.skill_surface_entry option
