(** Incident and diagnostics drawer ({!Masc_tui_core.Nav.Incidents}).

    Draws one card over [rect], two rows shorter than [rect]. At 110 columns
    or more the card sits one column in from the right edge and takes two
    thirds of [rect]'s width, at most 94 columns; below that it is centred and
    two columns narrower than [rect]. Draws nothing when the card's rectangle
    is empty.

    The card lists the incidents {!Masc_tui_store.Incidents.visible_entries}
    returns, with the selected one's detail underneath when the card is tall
    enough, and one line saying so when there are none. With the selected
    incident zoomed it shows that incident in full instead. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_incidents_drawer :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  unit
