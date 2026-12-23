(** Arms of [Update_actions.execute_action], one function per
    {!Masc_tui_keymap.Keymap.action} constructor, named after the constructor
    in lower case. Each function is the right-hand side of its arm as it was:
    it takes [~now] when the arm read it, the model, and the constructor's
    argument when it has one, and returns the next model with the commands to
    run.

    Here: the keys named for changing how a surface shows its content:
    expanding, cycling, sorting, stepping, resetting pane sizes, and toggling
    what is listed or charted.

    A key can mean something else on some surface, so the grouping follows the
    names and is no rule about what a function does. The arms moved:

    [Toggle_expand], [Cycle_memory_view], [Toggle_memory_sort],
    [Cycle_signal_or_source], [Cycle_sort_or_speak],
    [Cycle_hearth_or_overrule], [Cycle_time_window], [Cycle_view_mode],
    [Step_revision], [Reset_pane_sizes], [Cycle_doc_tab], [Step_context_item],
    [Toggle_unreported], [Toggle_memory_scope], [Toggle_memory_chart].

    [execute_action] has guarded arms for [Cycle_memory_view],
    [Toggle_memory_sort], [Cycle_time_window] and [Cycle_view_mode] before the
    arms that call the functions here, so each of those functions runs only
    when no guard for its constructor holds.

    The module is private to the library: nothing outside [masc_tui_store] can
    call these functions. *)

open Masc_tui_core
open Masc_tui_keymap

val toggle_expand : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_memory_view : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val toggle_memory_sort : Model.t -> Model.t * Cmd.t list

val cycle_signal_or_source : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_sort_or_speak : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_hearth_or_overrule :
  now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_time_window : Model.t -> Model.t * Cmd.t list

val cycle_view_mode : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val step_revision :
  now:Clock.Mono.t -> Model.t -> Keymap.cycle_dir -> Model.t * Cmd.t list

val reset_pane_sizes : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val cycle_doc_tab : Model.t -> Keymap.cycle_dir -> Model.t * Cmd.t list

val step_context_item :
  now:Clock.Mono.t -> Model.t -> Keymap.cycle_dir -> Model.t * Cmd.t list

val toggle_unreported : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val toggle_memory_scope : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val toggle_memory_chart : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
