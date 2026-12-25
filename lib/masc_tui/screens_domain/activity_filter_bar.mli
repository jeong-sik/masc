(** The line over the Activity & Logs tab: the source and level shown, what
    narrows them, and how many entries each source has. *)

val draw :
  model:Masc_tui_store.Model.t ->
  grid:Masc_tui_term.Cell_grid.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  logs:int ->
  events:int ->
  acting:int ->
  unit
(** [logs] and [events] count what the filters keep of each source; [acting]
    counts the Keepers at work. *)
