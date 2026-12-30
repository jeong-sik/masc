(** What a direction key does: [apply_move m dir] moves a cursor or a scroll
    position on the surface in front and returns the commands that follow.

    While the filter has focus, only [Up], [Down], [Page_up] and [Page_down]
    act; the other directions return the model as it is. While the composer has
    focus and no overlay is open, [Left], [Right], [Home] and [End] move the
    draft cursor and the page keys can scroll the Keeper chat. Otherwise an
    open overlay takes the key ({!Update_nav_move_overlay}). With no overlay, a
    focused sidebar takes it; elsewhere [Left] and [Right] step between panes,
    [Left] on the first pane entering the sidebar when it is visible. The other
    directions go to the inspector in front, or else to the workspace, each in
    its own module ({!Update_nav_move_keepers}, {!Update_nav_move_work},
    {!Update_nav_move_knowledge}, {!Update_nav_move_runtime},
    {!Update_nav_move_infra}). *)

open Masc_tui_keymap

val apply_move :
  ?bypass_composer:bool -> Model.t -> Keymap.move_dir -> Model.t * Cmd.t list
(** When [bypass_composer] is [true] (default [false]), movement scrolls the
    surface behind a focused composer without toggling composer focus,
    altering composer height, or changing the active Keeper target via the
    Keepers roster or Pulse companies panel. *)

val apply_wheel : Model.t -> Keymap.move_dir -> Model.t option
(** The wheel where it does not do what the arrow keys do: over the Facts Tree
    it moves the view and keeps the selected category. [None] on every other
    surface, where the wheel is {!apply_move}. *)
