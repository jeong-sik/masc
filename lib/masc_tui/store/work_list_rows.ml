open Masc_tui_core

let shown ~pane_index (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let body = Surface_frame.ui_body_rect m in
  let in_card card = Surface_frame.table_rows ~bp (Surface_frame.ui_card_inner card) in
  match m.work.active_tab with
  | Nav.Work_pipeline ->
      let ({ list; linked; _ } : Work_panes.goals) = Work_panes.goals ~bp body m in
      if pane_index = 0 then in_card list Work_table_columns.goals
      else Goal_links_layout.request_rows ~bp linked m
  | Nav.Work_tasks ->
      let by_time_in_state = Work_store.tasks_ordered_by_time_in_state m.work in
      in_card (Work_panes.tasks ~bp body m).list
        (Work_table_columns.tasks ~by_time_in_state)
  | Nav.Work_schedules ->
      in_card (fst (Work_panes.schedules ~bp body m)) Work_table_columns.schedules
  | Nav.Work_harness ->
      in_card (fst (Work_panes.harness ~bp body m)) Work_table_columns.harness
  | Nav.Work_candle_scorecard -> (
      match Observed.to_option m.work.candle_ledger with
      | None -> 0
      | Some ledger ->
          let { Work_panes.balances; _ } = Work_panes.candle ~bp body m in
          let { Candle_balances_layout.table; _ } =
            Candle_balances_layout.of_ledger ~bp
              (Surface_frame.ui_card_inner balances)
              ledger
          in
          Surface_frame.table_rows ~bp table Work_table_columns.candle_balances)
  | Nav.Work_inbox -> Surface_frame.estimated_viewport_rows m
