(** Chat tab: the transcript, the empty conversation, and the status strip. *)

val render_chat_tab : ?history_rows:Keeper_history_rows.History_rows.t -> Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> name:Masc_tui_store.Fleet_state.String_map.key -> activity:(Masc_tui_ui.Composer.Glyph.t * Masc_tui_ui.Composer.Theme.status_token * Masc_tui_ui.Composer.Say.t) option -> Masc_tui_protocol.Wire_keepers_roster.keeper_summary option -> unit
