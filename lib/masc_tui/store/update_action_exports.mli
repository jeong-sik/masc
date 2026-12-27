(** Arms of [Update_actions.execute_action], one function per
    {!Masc_tui_keymap.Keymap.action} constructor, named after the constructor
    in lower case. Each function is the right-hand side of its arm as it was:
    it takes [~now] when the arm read it, the model, and the constructor's
    argument when it has one, and returns the next model with the commands to
    run.

    Here: the keys named for taking the selected content out of the TUI:
    copying it, its hash or its public URL, opening it outside, and sharing an
    artifact.

    A key can mean something else on some surface, so the grouping follows the
    names and is no rule about what a function does. The arms moved:

    [Copy_selected], [Open_external], [Toggle_artifact_share], [Copy_hash],
    [Copy_public_url], [Copy_board_post_number].

    The module is private to the library: nothing outside [masc_tui_store] can
    call these functions. *)

open Masc_tui_core

val copy_selected : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val copy_board_post_number : Model.t -> Model.t * Cmd.t list

val open_external : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val toggle_artifact_share : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val copy_hash : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list

val copy_public_url : now:Clock.Mono.t -> Model.t -> Model.t * Cmd.t list
