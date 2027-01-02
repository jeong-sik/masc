(** Goes to another workspace, Keeper, thread, page, Goal or Task, and back to where the operator was. *)

open Masc_tui_core

val switch_workspace : Model.t -> Nav.workspace -> Model.t * Cmd.t list

val jump_to_workspace :
  ?pane_index:int ->
  ?zoomed:bool ->
  ?return_from:Model.t ->
  Model.t ->
  Nav.workspace ->
  Model.t * Cmd.t list
(** [jump_to_workspace m ws] pushes a return frame and opens [ws]. The frame
    is captured from [return_from] (default [m]); pass the model as it was
    before retargeting a destination tab so [Esc] restores the departure tab. *)

val jump_to_keeper :
  ?tab:Nav.keeper_tab ->
  ?trace_section:Keeper_context_store.trace_section ->
  ?causal_turn_ref:string ->
  ?zoomed:bool ->
  ?pane_index:int ->
  ?preserve_return:bool ->
  Model.t ->
  string ->
  Model.t * Cmd.t list

val jump_to_knowledge_thread :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list

val jump_to_knowledge_wiki :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list

val jump_to_goal :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list

val jump_to_task :
  ?zoomed:bool -> ?return_from:Model.t -> Model.t -> string -> Model.t * Cmd.t list

val pop_workspace_return : Model.t -> (Model.t * Cmd.t list) option

val sync_config_for_keeper_view : Model.t -> Model.t

val refresh_queue_on_entry : Model.t -> Model.t
