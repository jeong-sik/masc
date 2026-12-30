(** Arms of [Update_actions.execute_action], one function per
    {!Masc_tui_keymap.Keymap.action} constructor, named after the constructor
    in lower case. Each function is the right-hand side of its arm as it was:
    it takes [~now] when the arm read it, the model, and the constructor's
    argument when it has one, and returns the next model with the commands to
    run.

    Here: the keys named for getting around: the sidebar, focus, the selection,
    diving in and backing out, opening a surface or overlay, and quitting.

    A key can mean something else on some surface, so the grouping follows the
    names and is no rule about what a function does. The arms moved:

    [Toggle_sidebar], [Cycle_focus_pane], [Focus_composer], [Focus_filter],
    [Dive_selected], [Pop_back_or_close], [Open_account], [Open_help],
    [Open_queue_context], [Move], [Open_personal_memory], [Quit_app].

    The module is private to the library: nothing outside [masc_tui_store] can
    call these functions. *)

open Masc_tui_core
open Masc_tui_keymap

val toggle_sidebar : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_focus_pane :
  now:Clock.Mono.t -> Model.t -> Keymap.cycle_dir -> Model.t * Cmd.t list

val focus_composer : Model.t -> Model.t * Cmd.t list

val focus_filter : Model.t -> Model.t * Cmd.t list

val dive_selected : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val pop_back_or_close : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val open_account : Model.t -> Model.t * Cmd.t list

val open_help : Model.t -> Model.t * Cmd.t list

val open_queue_context : Model.t -> Model.t * Cmd.t list

val move :
  ?bypass_composer:bool ->
  now:Clock.Mono.t ->
  Model.t ->
  Keymap.move_dir ->
  Model.t * Cmd.t list

val open_personal_memory : Model.t -> Model.t * Cmd.t list

val quit_app : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
