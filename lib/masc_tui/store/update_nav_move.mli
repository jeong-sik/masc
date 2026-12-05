(** What a direction key does: [apply_move m dir] moves a cursor or a scroll
    position on the surface in front and returns the commands that follow.

    While the filter has focus, only [Up], [Down], [Page_up] and [Page_down]
    act; the other directions return the model as it is. While the composer has
    focus and no overlay is open, [Left], [Right], [Home] and [End] move the
    draft cursor and the page keys can scroll the Keeper chat. Otherwise an
    open overlay takes the key. With no overlay, a focused sidebar takes it;
    elsewhere [Left] and [Right] step between panes, [Left] on the first pane
    entering the sidebar when it is visible, and the other directions go by
    workspace.

    The module opens {!Update_nav} and sits above it. The helpers that only
    this function reads are here too and are not exported.

    Warning 44 is on in the implementation: if {!Update_nav} comes to export a
    value with the name of one this code already uses from elsewhere, the build
    stops instead of the name changing its meaning. *)

open Masc_tui_keymap

val apply_move : Model.t -> Keymap.move_dir -> Model.t * Cmd.t list
