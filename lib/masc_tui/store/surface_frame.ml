open Masc_tui_core

let estimated_viewport_rows (m : Model.t) =
  let rows = m.viewport.rows in
  match m.nav.overlay with
  | Some (Nav.Settings _) -> max 4 (rows - 10)
  | Some Nav.Incidents -> max 4 ((rows - 8) * 45 / 100)
  | Some
      ( Nav.Palette
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Account
      | Nav.Help
      | Nav.System_gate _ ) ->
      max 4 (rows - 10)
  | None -> (
      match m.nav.workspace with
      | Nav.Pulse -> max 4 (rows / 3)
      | Nav.Keepers -> max 4 (rows - 11)
      | Nav.Work -> (
          match m.work.active_tab with
          | Nav.Work_pipeline -> min 10 (max 4 (rows - 14))
          | Nav.Work_tasks | Nav.Work_schedules -> max 4 (rows - 14)
          | Nav.Work_inbox | Nav.Work_candle_scorecard | Nav.Work_harness ->
              max 4 (rows - 12))
      | Nav.Knowledge -> max 4 (rows - 14)
      | Nav.Runtime -> (
          match m.runtime.active_tab with
          | Nav.Runtime_efficiency_spend -> max 4 ((rows - 10) * 40 / 100)
          | Nav.Runtime_tools_usage -> max 4 (rows - 16)
          | Nav.Runtime_connectors
          | Nav.Runtime_addons_browser ->
              max 4 (rows - 14)
          | Nav.Runtime_models | Nav.Runtime_job_runs ->
              max 4 (rows - 11))
      | Nav.Infra -> max 4 (rows - 12))

let ui_bp (m : Model.t) =
  Masc_tui_ui.Layout.classify_viewport ~cols:(max 0 m.viewport.cols)
    ~rows:(max 0 m.viewport.rows)

let ui_body_rect (m : Model.t) =
  Rect.make ~x:0 ~y:0 ~w:(Pane_layout.inner_body_width m)
    ~h:(Pane_layout.inner_body_height m)

let ui_card_inner (r : Rect.t) =
  if r.w >= 2 && r.h >= 2 then
    Rect.make ~x:(r.x + 1) ~y:(r.y + 1) ~w:(r.w - 2) ~h:(r.h - 2)
  else Rect.empty

let table_rows ~bp rect columns =
  Masc_tui_ui.Table.data_rows
    ~col_gap:(Masc_tui_ui.Layout.table_col_gap bp)
    ~rect columns

let ui_pad_content ~bp ?(pad_y = 0) (r : Rect.t) =
  Masc_tui_ui.Card.pad_inner
    ~pad_x:(Masc_tui_ui.Layout.card_pad_x_for_width bp r.w)
    ~pad_y r
