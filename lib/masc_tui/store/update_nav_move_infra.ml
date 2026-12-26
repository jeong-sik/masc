open Masc_tui_core

let focused_pane (m : Model.t) =
  if not (Model.is_zoomed_active m) then m.nav.pane_index
  else
    match m.infra.active_tab with
    | Nav.Infra_repos_changes when Infra_store.repo_changes m.infra <> [] -> 2
    | Nav.Infra_sandboxes | Nav.Infra_repos_changes | Nav.Infra_activity_logs
    | Nav.Infra_code ->
        1

let on_acting_rail (m : Model.t) =
  Nav.equal_infra_tab m.infra.active_tab Nav.Infra_activity_logs
  && m.infra.acting_rail_open && focused_pane m = 2

let moved ~delta ~viewport_rows (m : Model.t) =
  if on_acting_rail m then
    let count = List.length (Infra_lists.acting_keepers m) in
    Infra_store.move_acting_selection ~count ~delta m.infra
  else
    Infra_store.move_selection ~fleet:m.fleet ~pane_index:(focused_pane m) ~viewport_rows
      ~max_detail_scroll:(lazy (Infra_scroll_limits.infra_detail_max_scroll m))
      ~delta m.infra

let settle ~viewport_rows (m : Model.t) =
  { m with infra = moved ~delta:0 ~viewport_rows m }

let apply_move ~delta ~viewport_rows (m : Model.t) =
  let infra0 = moved ~delta ~viewport_rows m in
  if on_acting_rail m then ({ m with infra = infra0 }, [])
  else
    let pane_index = focused_pane m in
    let prev_code_path = Infra_store.active_code_file_path m.infra in
    let prev_sandbox_keeper = Model.selected_sandbox_keeper m in
    if
      Nav.equal_infra_tab infra0.active_tab Nav.Infra_code
      && pane_index = 0
      && not
           (Option.equal String.equal prev_code_path
              (Infra_store.active_code_file_path infra0))
    then
      let next_m = { m with infra = infra0 } in
      (next_m, View_fetches.fetches_for_current_view next_m)
    else if
      Nav.equal_infra_tab infra0.active_tab Nav.Infra_sandboxes
      && pane_index = 0
      && not
           (Option.equal String.equal prev_sandbox_keeper
              (Infra_store.selected_sandbox_keeper ~fleet:m.fleet infra0))
    then
      let next_m = { m with infra = infra0 } in
      (next_m, View_fetches.fetches_for_current_view next_m)
    else
      Nav_filter.follow_selected_repository { m with infra = infra0 }
