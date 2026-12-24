(** Keymap help overlay ({!Masc_tui_core.Nav.Help}).

    Draws a card centred in [rect]: four columns narrower than [rect] and at
    most 128 wide, two rows shorter than [rect] and at most 28 tall. Draws
    nothing when the card's rectangle is empty.

    The card lists the groups {!Masc_tui_keymap.Keymap.compact_help_entries}
    returns for every scope, less the entries whose action
    {!Masc_tui_store.Rbac_policy.can_run_keymap_action_in_model} refuses for
    the model and filtered case-insensitively by
    [model.nav.help_filter_query] across keys, descriptions, and slash twins;
    a group left with no entry is dropped. With 72 columns or more to draw in,
    the groups go in two columns, current-screen actions and navigation on the
    left (current-screen actions at the very top) and the rest on the right.
    Below that they go in one column with current-screen actions and navigation
    first. Each column scrolls by [model.nav.help_scroll_offset], held to that
    column's own length.

    A filter bar displays the active query (or placeholder) and match count.
    Above the list sits one line with the TUI's and the server's build labels,
    when the model has either and the card has four rows or more to draw in;
    with six rows or more a rule follows it. When
    {!Masc_tui_store.Server_build_label.build_commit_mismatch} holds, the line draws the
    server's label as a warning and adds, as far as they fit, a warning mark
    and the words for it. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_help_overlay :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  unit
