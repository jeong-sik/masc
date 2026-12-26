open Masc_tui_core

let rows m tab =
  let keeper = Model.target_keeper_key m in
  match tab with
  | Nav.Drawer_queue -> Queue_drawer_work.rows m ~keeper
  | Nav.Drawer_context -> Queue_drawer_context.rows m ~keeper
  | Nav.Drawer_schedules -> Queue_drawer_schedules.rows m ~keeper

let max_scroll body rows =
  Detail_text.rows_max_scroll body (Queue_drawer_page.total_height rows)

let max_scroll_on_screen m tab =
  max_scroll (Queue_drawer_page.body_on_screen m) (rows m tab)
