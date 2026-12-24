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
    let sc = Pulse_scorecard.effective_scorecard model in
    let hero =
      Pulse_scorecard.pulse_hero_metrics_with ~company_count:(List.length groups)
        ~scorecard:sc model
    in
    let live_failing_keepers = Pulse_companies_view.live_failing_keepers_of_groups groups in
    let resting_keepers = Pulse_companies_view.resting_keepers_of_groups ~fleet:model.fleet groups in
    let gap_x = Layout.card_gap_x bp in
    let gap_y = Layout.card_gap_y bp in
    (* Pulse has no sub-tab bar: add a subtle 1-row top breathing cushion on
       Wide/Standard when height permits so the Hero Band never hugs row 0. *)
    let work_r =
      match bp with
      | Layout.Wide | Layout.Standard when rect.h >= 24 ->
          Rect.make ~x:rect.x ~y:(rect.y + 1) ~w:rect.w ~h:(rect.h - 1)
      | Layout.Wide | Layout.Standard | Layout.Compact | Layout.Micro -> rect
    in
    let hero_h =
      match bp with
      | Layout.Wide | Layout.Standard -> Int.min 4 work_r.h
      | Layout.Compact | Layout.Micro -> Int.min 3 work_r.h
    in
    let hero_r, below_hero = Rect.split_v work_r ~top_h:hero_h in
    Pulse_hero_view.render_kpi_hero_band grid ~rect:hero_r ~theme ~model ~groups ~hero ~sc ~bp;
    let show_rt_strip =
      Pulse_runtime_view.has_pulse_runtime_strip model
      &&
      match bp with
      | Layout.Wide | Layout.Standard -> below_hero.h >= 24 && below_hero.w >= 80
      | Layout.Compact | Layout.Micro -> false
    in
    let after_strip =
      if show_rt_strip then begin
        let top_gap = if gap_y > 0 then 1 else 0 in
        let strip_r =
          Rect.make ~x:below_hero.x ~y:(below_hero.y + top_gap) ~w:below_hero.w
            ~h:1
        in
        Pulse_runtime_view.render_runtime_usage_strip grid ~rect:strip_r ~theme ~model;
        let used = top_gap + 1 in
        Rect.make ~x:below_hero.x ~y:(below_hero.y + used) ~w:below_hero.w
          ~h:(Int.max 0 (below_hero.h - used))
      end
      else below_hero
    in
    let main_r =
      if gap_y > 0 && after_strip.h > gap_y + 4 then
        Rect.make ~x:after_strip.x ~y:(after_strip.y + gap_y) ~w:after_strip.w
          ~h:(after_strip.h - gap_y)
      else after_strip
    in
    if not (Rect.is_empty main_r) then
      match bp with
      | Layout.Wide | Layout.Standard -> (
          let cols_r =
            Layout.split_h ~gap:gap_x main_r
              [
                Layout.Ratio
                  (Sidebar_layout.effective_split_ratio_for_width ~total_w:main_r.w
                     ~base:0.46 model);
                Layout.Flex 1;
              ]
          in
          match cols_r with
          | [ left_col; right_col ] ->
              let attn_h =
                Pulse_attention_view.attention_panel_height model
                  ~max_rows:(if Layout.equal_breakpoint bp Layout.Wide then 7 else 5)
              in
              let comp_h =
                Pulse_companies_view.companies_panel_height ~model ~live_failing_keepers
                  ~resting_keepers groups ~bp
              in
              let left_rows =
                Layout.split_v ~gap:gap_y left_col
                  [
                    Layout.Fixed attn_h;
                    Layout.Min_max
                      {
                        min = Int.min comp_h 7;
                        max = comp_h;
                        weight = 2;
                      };
                    Layout.Flex 1;
                  ]
              in
              (match left_rows with
               | [ attn_r; comp_r; goals_r ] ->
                   Pulse_attention_view.render_attention_panel grid ~cache ~rect:attn_r ~theme ~model
                     ~bp;
                   Pulse_companies_view.render_companies_panel grid ~cache ~rect:comp_r ~theme ~model
                     ~groups ~live_failing_keepers ~resting_keepers ~bp;
                   Pulse_goals_view.render_goals_and_scorecard_panel grid ~cache ~rect:goals_r
                     ~theme ~model ~bp
               | _ -> ());
              Pulse_board_view.render_world_pulse_panel grid ~cache ~rect:right_col ~theme ~model
                ~bp
          | _ -> ())
      | Layout.Compact | Layout.Micro -> (
          let attn_h = Pulse_attention_view.attention_panel_height model ~max_rows:4 in
          let comp_h =
            Pulse_companies_view.companies_panel_height ~model ~live_failing_keepers
              ~resting_keepers groups ~bp
          in
          let rows_r =
            Layout.split_v ~gap:0 main_r
              [
                Layout.Fixed attn_h;
                Layout.Min_max { min = 6; max = comp_h; weight = 2 };
                Layout.Min_max { min = 4; max = 5; weight = 1 };
                Layout.Flex 2;
              ]
          in
          match rows_r with
          | [ a_r; c_r; g_r; w_r ] ->
              Pulse_attention_view.render_attention_panel grid ~cache ~rect:a_r ~theme ~model ~bp;
              Pulse_companies_view.render_companies_panel grid ~cache ~rect:c_r ~theme ~model ~groups
                ~live_failing_keepers ~resting_keepers ~bp;
              Pulse_goals_view.render_goals_and_scorecard_panel grid ~cache ~rect:g_r ~theme
                ~model ~bp;
              Pulse_board_view.render_world_pulse_panel grid ~cache ~rect:w_r ~theme ~model
                ~bp
          | _ -> ())
