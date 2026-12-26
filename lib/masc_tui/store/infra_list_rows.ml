open Masc_tui_core

let shown ~pane (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let body = Surface_frame.ui_body_rect m in
  let inside = Surface_frame.ui_card_inner in
  match m.infra.active_tab with
  | Nav.Infra_sandboxes ->
      let rect = inside (Infra_panes.sandboxes ~bp body m).list in
      let view = Infra_store.sandbox_view ~fleet:m.fleet m.infra in
      Masc_tui_ui.Table.data_rows ~rect
        ~col_gap:(Infra_table_columns.sandboxes_col_gap rect)
        (Infra_table_columns.sandboxes view.entries)
  | Nav.Infra_code ->
      let panes = Infra_panes.code ~bp body m in
      if pane = 1 then
        let _, text = Infra_panes.code_text ~bp panes.detail in
        text.h
      else (inside panes.list).h
  | Nav.Infra_activity_logs ->
      Surface_frame.table_rows ~bp
        (inside (Activity_log_layout.panes ~bp body m).entries)
        Infra_table_columns.timeline
  | Nav.Infra_repos_changes -> Surface_frame.estimated_viewport_rows m
