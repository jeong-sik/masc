(** Pulse panel of the autonomous companies: their Keepers, spend, sandboxes, and the Keepers that fail or rest. *)

val company_groups_for_pulse : Masc_tui_store.Model.t -> Masc_tui_protocol.Keeper_companies.company_group list

val live_failing_keepers_of_groups : Masc_tui_protocol.Keeper_companies.company_group list -> Masc_tui_protocol.Wire_keepers_roster.keeper_summary list

val resting_keepers_of_groups : fleet:Masc_tui_store.Fleet_state.t -> Masc_tui_protocol.Keeper_companies.company_group list -> Masc_tui_protocol.Wire_keepers_roster.keeper_summary list

val companies_panel_height : model:Masc_tui_store.Model.t -> live_failing_keepers:'a list -> resting_keepers:'b list -> Masc_tui_protocol.Keeper_companies.company_group list -> bp:Masc_tui_ui.Layout.breakpoint -> int

val render_companies_panel : Masc_tui_ui.Card.Cell_grid.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> groups:Masc_tui_protocol.Keeper_companies.company_group list -> live_failing_keepers:Masc_tui_protocol.Wire_keepers_roster.keeper_summary list -> resting_keepers:Masc_tui_protocol.Wire_keepers_roster.keeper_summary list -> bp:Masc_tui_ui.Layout.breakpoint -> unit
