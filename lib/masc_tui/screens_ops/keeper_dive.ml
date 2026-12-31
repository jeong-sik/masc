open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

(* Why the Keeper is failing, a row for each reason. The first one is bold. *)
let draw_banner grid ~(theme : Theme.t) (panes : Keeper_banner.panes) =
  let rect = panes.banner_rect in
  let bg = Color.of_rgb theme.surface_2 in
  let draw_row index (row : Keeper_banner.keeper_banner_row) =
    let line = Rect.make ~x:rect.x ~y:(rect.y + index) ~w:rect.w ~h:1 in
    let style = Typography.status ~bg ~bold:(index = 0) theme row.tone in
    Cell_grid.fill_rect ~clip:line grid ~rect:line ~style ();
    Card.draw_left_rail ~bg ~tone:row.tone grid ~x:line.x ~y:line.y ~h:1 ~theme;
    ignore
      (Ops_common.put_line ~clip:line grid ~x:(line.x + 2) ~y:line.y ~max_w:(line.w - 3)
         ~style
         (Glyph.to_utf8 row.glyph ^ " " ^ row.text))
  in
  if not (Rect.is_empty rect) then List.iteri draw_row panes.banner

let draw_hero grid ~theme ~model (panes : Keeper_banner.panes) keeper =
  match panes.hero with
  | Keeper_banner.No_hero -> ()
  | Keeper_banner.One_line ->
      Keeper_hero_view.draw_line grid ~rect:panes.hero_rect ~theme ~model keeper
  | Keeper_banner.Full ->
      Keeper_hero_view.draw_full grid ~rect:panes.hero_rect ~theme ~model keeper

let render_tabs_body ?history_rows ~embedded ~name ~tab ~(model : Model.t) ~cache
    ~(rect : Rect.t) grid =
  let draw_tab ~theme ~focused ~activity keeper rect =
    match tab with
    | Nav.Keeper_chat ->
        Keeper_chat_view.render_chat_tab ?history_rows grid ~rect ~theme ~model ~name
          ~activity keeper
    | Nav.Keeper_trace -> Keeper_trace_view.render_trace_tab grid ~rect ~theme ~model ~name
    | Nav.Keeper_memory ->
        Keeper_memory_view.render_memory_tab grid ~rect ~theme ~model ~name ~focused
    | Nav.Keeper_work_sandbox ->
        Keeper_work_sandbox_view.render_work_sandbox_tab grid ~rect ~theme ~model ~name
    | Nav.Keeper_files ->
        Keeper_files_view.render_files_tab grid ~rect ~theme ~model ~name
    | Nav.Keeper_config ->
        Keeper_config_view.render_config_tab grid ~rect ~theme ~model ~name
    | Nav.Keeper_identity ->
        Keeper_identity_view.render_identity_tab grid ~rect ~theme ~model ~name
  in
  let draw_card theme =
    let keeper = Keeper_card_frame.live_keeper model ~name in
    let activity, activity_in_short =
      if Nav.equal_keeper_tab tab Nav.Keeper_chat then
        Chat_live_phase.live_chat_phase_badges ~model ~keeper:name
      else (None, None)
    in
    let spec =
      Keeper_card_frame.spec ~embedded ~tab ~activity:activity_in_short ~model ~name keeper
    in
    let inner = Card.draw ~cache grid ~rect ~theme spec in
    if not (Rect.is_empty inner) then begin
      let panes =
        Keeper_banner.panes ~name ~embedded ~tab ~has_keeper:(Option.is_some keeper) model
          inner
      in
      Option.iter (draw_hero grid ~theme ~model panes) keeper;
      draw_banner grid ~theme panes;
      if not (Rect.is_empty panes.content) then
        draw_tab ~theme ~focused:spec.focused ~activity keeper panes.content
    end
  in
  if not (Rect.is_empty rect) then
    let theme = Ops_common.theme_of_model model in
    match Rbac_policy.decide_keeper_tab model.auth_session tab with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache ~rect ~theme ~model
          ~title:(Nav.keeper_tab_label tab) ~reason
    | Rbac.Allowed -> draw_card theme
