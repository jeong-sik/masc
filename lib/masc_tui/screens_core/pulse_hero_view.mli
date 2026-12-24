(** The band of four headline numbers across the top of Pulse. *)

val latest_velocity_pair : Masc_tui_store.Model.t -> (float * float) option

val render_kpi_hero_band : Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> groups:Masc_tui_protocol.Keeper_companies.company_group list -> hero:Masc_tui_store.Pulse_scorecard.pulse_hero_metrics -> sc:Masc_tui_protocol.Wire_dashboard_shell.daily_scorecard -> bp:Masc_tui_ui.Layout.breakpoint -> unit
