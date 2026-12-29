(** Pulse panel of the autonomous companies: their Keepers, spend, sandboxes, and the Keepers that fail or rest. *)

val company_groups_for_pulse : Masc_tui_store.Model.t -> Masc_tui_protocol.Keeper_companies.company_group list

(** Measure the visible rows, including the freshness marker. If an amount
    cannot fit beside the company and activity, omit its digits as a unit. *)
val render_companies_panel : Masc_tui_ui.Card.Cell_grid.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> groups:Masc_tui_protocol.Keeper_companies.company_group list -> live_failing_keepers:Masc_tui_protocol.Wire_keepers_roster.keeper_summary list -> resting_keepers:Masc_tui_protocol.Wire_keepers_roster.keeper_summary list -> bp:Masc_tui_ui.Layout.breakpoint -> unit
