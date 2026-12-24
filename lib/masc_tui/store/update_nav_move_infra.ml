open Masc_tui_core

let apply_move ~delta ~pane_index ~viewport_rows (m : Model.t) =
  let pane_index =
    if Model.is_zoomed_active m then
      match m.infra.active_tab with
      | Nav.Infra_repos_changes
        when Infra_store.repo_changes m.infra <> [] ->
          2
      | Nav.Infra_sandboxes
      | Nav.Infra_repos_changes
      | Nav.Infra_activity_logs
      | Nav.Infra_code ->
          1
    else pane_index
  in
  if
    Nav.equal_infra_tab m.infra.active_tab Nav.Infra_activity_logs
    && m.infra.acting_rail_open && pane_index = 2
  then
    let count = List.length (Infra_lists.acting_keepers m) in
    let infra = Infra_store.move_acting_selection ~count ~delta m.infra in
    ({ m with infra }, [])
  else
    let is_code_search_select =
      Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
      && pane_index = 1
      && Infra_store.code_right_pane_selects m.infra
    in
    let is_repos_diff_pane =
      Nav.equal_infra_tab m.infra.active_tab Nav.Infra_repos_changes
      &&
      let has_ch = Infra_store.repo_changes m.infra <> [] in
      if has_ch then pane_index = 2 else pane_index = 1
    in
    let is_repos_changes_pane =
      Nav.equal_infra_tab m.infra.active_tab Nav.Infra_repos_changes
      && pane_index = 1
      && Infra_store.repo_changes m.infra <> []
    in
    let is_infra_detail_scroll =
      is_repos_diff_pane
      || (pane_index = 1
         && (not is_code_search_select)
         && not is_repos_changes_pane)
    in
    let max_detail_scroll =
      if is_infra_detail_scroll then
        Some (Infra_scroll_limits.infra_detail_max_scroll m)
      else None
    in
    let prev_code_path = Infra_store.active_code_file_path m.infra in
    let prev_sandbox_keeper = Model.selected_sandbox_keeper m in
    let infra0 =
      Infra_store.move_selection ~fleet:m.fleet ~pane_index ~viewport_rows
        ?max_detail_scroll ~delta m.infra
    in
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
