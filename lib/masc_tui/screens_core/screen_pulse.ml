open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

(* ---------- Adaptive Layout Orchestration (Wide / Standard / Compact) ---------- *)

let render ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if Rect.is_empty rect then ()
  else
    let theme = Theme.of_preset model.theme_preset in
    match Rbac_policy.decide_workspace model.auth_session Nav.Pulse with
    | Rbac.Denied reason ->
        Render_util.draw_locked_panel grid ~cache ~rect ~theme ~model
          ~title:(Nav.workspace_label Nav.Pulse) ~reason
    | Rbac.Allowed ->
    let bp =
      Layout.classify_viewport ~cols:(Cell_grid.cols grid)
        ~rows:(Cell_grid.rows grid)
    in
    let groups = Pulse_companies_view.company_groups_for_pulse model in
    let live_failing_keepers = Pulse_layout.live_failing_keepers_of_groups groups in
    let resting_keepers = Pulse_layout.resting_keepers_of_groups ~fleet:model.fleet groups in
    let cards = Pulse_layout.card_rects ~bp ~groups model rect in
    Pulse_hero_view.render_kpi_hero_band grid ~rect:cards.hero ~theme ~model ~groups ~bp;
    Pulse_runtime_view.render_runtime_usage_strip grid ~rect:cards.runtime_strip ~theme ~model;
    Pulse_attention_view.render_attention_panel grid ~cache ~rect:cards.attention ~theme ~model ~bp;
    Pulse_companies_view.render_companies_panel grid ~cache ~rect:cards.companies ~theme ~model
      ~groups ~live_failing_keepers ~resting_keepers ~bp;
    Pulse_goals_view.render_goals_and_scorecard_panel grid ~cache ~rect:cards.goals ~theme ~model
      ~bp;
    Pulse_board_view.render_world_pulse_panel grid ~cache ~rect:cards.world ~theme ~model ~bp;
    if not (Rect.is_empty cards.reliability) then
      Pulse_reliability_view.render_reliability_panel grid ~cache ~rect:cards.reliability ~theme
        ~model ~bp
    else if cards.hero.h >= 3 then
      (* On tight Micro/Compact heights where World cannot spare rows for a
         dedicated card, draw the 1-row tier-separated reliability strip on the
         bottom divider row of the Hero band so Attention/Companies/Goals keep
         100% of their vertical space and rows 0..1 of the Hero band remain
         untouched. *)
      match Pulse_scorecard.reliability_scorecard_view model with
      | Pulse_scorecard.Reliability_unreported -> ()
      | Pulse_scorecard.Reliability_loading
      | Pulse_scorecard.Reliability_available _
      | Pulse_scorecard.Reliability_unavailable
      | Pulse_scorecard.Reliability_failed _ ->
          let strip_rect =
            Rect.make ~x:cards.hero.x ~y:(Rect.bottom cards.hero - 1)
              ~w:cards.hero.w ~h:1
          in
          Pulse_reliability_view.render_reliability_panel grid ~cache
            ~rect:strip_rect ~theme ~model ~bp
