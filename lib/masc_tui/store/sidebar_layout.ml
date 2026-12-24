open Masc_tui_core

let sidebar_width = 24
let sidebar_gap = 1
let sidebar_docked_min_cols = 132
let sidebar_width_delta_min = -6
let sidebar_width_delta_max = 12
let split_ratio_delta_min = -0.14
let split_ratio_delta_max = 0.20

let clamp_sidebar_width_delta d =
  max sidebar_width_delta_min (min sidebar_width_delta_max d)

let clamp_split_ratio_delta d =
  if not (Float.is_finite d) then 0.0
  else Float.max split_ratio_delta_min (Float.min split_ratio_delta_max d)

let effective_sidebar_width m =
  max 18 (min 36 (sidebar_width + clamp_sidebar_width_delta m.Model.nav.Model.sidebar_width_delta))

let effective_split_ratio ~base ?(min_ratio = 0.24) ?(max_ratio = 0.72) m =
  let d = clamp_split_ratio_delta m.Model.nav.Model.split_ratio_delta in
  if Float.equal d 0.0 then base
  else Float.max min_ratio (Float.min max_ratio (base +. d))

let effective_split_ratio_for_width ~total_w ~base ?(min_pane_w = 24)
    ?(min_ratio = 0.24) ?(max_ratio = 0.72) m =
  let raw = effective_split_ratio ~base ~min_ratio ~max_ratio m in
  if total_w <= 0 then raw
  else
    let eff_min = max 1 min_pane_w in
    let usable = max 1 (total_w - 2) in
    if usable >= eff_min * 2 then
      let lo = Float.max min_ratio (float_of_int eff_min /. float_of_int usable) in
      let hi =
        Float.min max_ratio
          (float_of_int (usable - eff_min) /. float_of_int usable)
      in
      if lo <= hi then Float.max lo (Float.min hi raw)
      else Float.max min_ratio (Float.min max_ratio raw)
    else
      let d = clamp_split_ratio_delta m.Model.nav.Model.split_ratio_delta in
      if Float.equal d 0.0 then base
      else Float.max 0.35 (Float.min 0.65 raw)

let activity_logs_three_pane_ratios ~total_w m =
  let left =
    effective_split_ratio_for_width ~total_w ~base:0.50 ~min_pane_w:24
      ~min_ratio:0.38 ~max_ratio:0.58 m
  in
  let mid = Float.max 0.24 (Float.min 0.44 (0.82 -. left)) in
  (left, mid)

let keeper_split_left_width ~total_w ~gap m =
  let split_budget = max 0 (total_w - max 0 gap) in
  let d = clamp_split_ratio_delta m.Model.nav.Model.split_ratio_delta in
  if Float.equal d 0.0 then
    max 34
      (min 46
         (int_of_float (Float.floor (float_of_int split_budget *. 0.36))))
  else
    let ratio =
      effective_split_ratio_for_width ~total_w ~base:0.36 ~min_pane_w:28
        ~min_ratio:0.24 ~max_ratio:0.56 m
    in
    max 28
      (min (max 28 (split_budget - 36))
         (int_of_float (Float.floor (float_of_int split_budget *. ratio))))

let tool_inspector_top_height ~body_h =
  if body_h >= 24 then min 14 (body_h * 45 / 100)
  else if body_h >= 20 then 9
  else 6

let adjust_sidebar_width ~delta m =
  let sidebar_width_delta =
    clamp_sidebar_width_delta (m.Model.nav.Model.sidebar_width_delta + delta)
  in
  { m with Model.nav = { m.Model.nav with Model.sidebar_width_delta } }

let adjust_split_ratio ~delta m =
  let split_ratio_delta =
    clamp_split_ratio_delta (m.Model.nav.Model.split_ratio_delta +. delta)
  in
  { m with Model.nav = { m.Model.nav with Model.split_ratio_delta } }

let reset_pane_sizes m =
  {
    m with
    Model.nav = { m.Model.nav with Model.sidebar_width_delta = 0; split_ratio_delta = 0.0 };
  }

let is_sidebar_section_collapsed sec m =
  List.exists (Nav.equal_menu_section sec) m.Model.nav.Model.collapsed_sidebar_sections

let toggle_sidebar_section sec m =
  let collapsed_sidebar_sections =
    if is_sidebar_section_collapsed sec m then
      List.filter
        (fun s -> not (Nav.equal_menu_section s sec))
        m.Model.nav.Model.collapsed_sidebar_sections
    else sec :: m.Model.nav.Model.collapsed_sidebar_sections
  in
  { m with Model.nav = { m.Model.nav with Model.collapsed_sidebar_sections } }

let toggle_active_sidebar_section m =
  match Nav.menu_item_of_index m.Model.nav.Model.sidebar_cursor with
  | Some item -> toggle_sidebar_section item.section m
  | None -> m

let sidebar_docked m =
  (not (Model.is_too_small_viewport m.Model.viewport))
  && (not (Model.equal_breakpoint m.Model.breakpoint Model.Micro))
  && not (Model.keeper_dive_focused m)
  && m.Model.viewport.Model.cols >= sidebar_docked_min_cols
  &&
  match m.Model.nav.Model.sidebar_open with
  | Some false -> false
  | None | Some true -> true

let sidebar_drawer_open m =
  (not (Model.is_too_small_viewport m.Model.viewport))
  && (not (Model.equal_breakpoint m.Model.breakpoint Model.Micro))
  && not (Model.keeper_dive_focused m)
  && (not (sidebar_docked m))
  &&
  match m.Model.nav.Model.sidebar_open with
  | Some true -> true
  | None | Some false -> false

let sidebar_visible m = sidebar_docked m || sidebar_drawer_open m

let sidebar_has_focus m =
  sidebar_visible m
  && m.Model.nav.Model.sidebar_focused
  && Option.is_none m.Model.nav.Model.overlay
  && (not m.Model.nav.Model.filter_focused)
  && not (Drafts.is_focused m.Model.drafts)

type sidebar_row =
  | Sidebar_section of Nav.menu_section
  | Sidebar_item of {
      index : int;
      item : Nav.menu_item;
    }

let sidebar_visual_rows_for ~collapsed =
  let is_collapsed sec = List.exists (Nav.equal_menu_section sec) collapsed in
  let acc = ref [] in
  let prev_sec = ref None in
  List.iteri
    (fun index (item : Nav.menu_item) ->
      let changed =
        match !prev_sec with
        | Some s -> not (Nav.equal_menu_section s item.section)
        | None -> true
      in
      if changed then begin
        acc := Sidebar_section item.section :: !acc;
        prev_sec := Some item.section
      end;
      if not (is_collapsed item.section) then
        acc := Sidebar_item { index; item } :: !acc)
    Nav.all_menu_items;
  List.rev !acc

let sidebar_visual_rows = sidebar_visual_rows_for ~collapsed:[]

let sidebar_cursor_visual_row_for ~rows ~cursor =
  let cursor_sec =
    Option.map (fun (it : Nav.menu_item) -> it.section)
      (Nav.menu_item_of_index cursor)
  in
  let rec find_item row = function
    | [] -> None
    | Sidebar_item { index; _ } :: _ when Int.equal index cursor -> Some row
    | (Sidebar_section _ | Sidebar_item _) :: rest -> find_item (row + 1) rest
  in
  match find_item 0 rows with
  | Some r -> r
  | None -> (
      match cursor_sec with
      | None -> 0
      | Some target_sec ->
          let rec find_sec row = function
            | [] -> 0
            | Sidebar_section sec :: _ when Nav.equal_menu_section sec target_sec
              ->
                row
            | (Sidebar_section _ | Sidebar_item _) :: rest ->
                find_sec (row + 1) rest
          in
          find_sec 0 rows)

let sidebar_cursor_visual_row ~cursor =
  sidebar_cursor_visual_row_for ~rows:sidebar_visual_rows ~cursor

let sidebar_has_below_overflow_for ~rows ~inner_h ~start =
  let total = List.length rows in
  inner_h >= 3 && start + inner_h < total

let sidebar_has_below_overflow ~inner_h ~start =
  sidebar_has_below_overflow_for ~rows:sidebar_visual_rows ~inner_h ~start

let sidebar_visible_data_rows_for ~rows ~inner_h ~start =
  if sidebar_has_below_overflow_for ~rows ~inner_h ~start then inner_h - 1
  else inner_h

let sidebar_hidden_below_sections_for ~rows ~inner_h ~start =
  let cutoff = start + sidebar_visible_data_rows_for ~rows ~inner_h ~start in
  let add_unique acc sec =
    if List.exists (Nav.equal_menu_section sec) acc then acc else sec :: acc
  in
  let rec walk idx acc = function
    | [] -> List.rev acc
    | row :: rest ->
        let acc =
          if idx < cutoff then acc
          else
            match row with
            | Sidebar_section sec -> add_unique acc sec
            | Sidebar_item { item; _ } -> add_unique acc item.section
        in
        walk (idx + 1) acc rest
  in
  walk 0 [] rows

let sidebar_hidden_below_sections ~inner_h ~start =
  sidebar_hidden_below_sections_for ~rows:sidebar_visual_rows ~inner_h ~start

let sidebar_viewport_start_for ~rows ~inner_h ~scroll ~cursor =
  let total = List.length rows in
  if inner_h <= 0 || total <= inner_h then 0
  else
    let vis_row = sidebar_cursor_visual_row_for ~rows ~cursor in
    let max_start = max 0 (total - inner_h) in
    let s0 = max 0 (min max_start scroll) in
    let target_top = if cursor = 0 then 0 else max 0 (vis_row - 1) in
    let s1 =
      if target_top < s0 then target_top
      else
        let eff_h =
          if inner_h >= 3 && s0 + inner_h < total && vis_row < total - 1 then
            inner_h - 1
          else inner_h
        in
        if vis_row >= s0 + eff_h then vis_row - eff_h + 1 else s0
    in
    max 0 (min max_start s1)

let sidebar_viewport_start ~inner_h ~scroll ~cursor =
  sidebar_viewport_start_for ~rows:sidebar_visual_rows ~inner_h ~scroll ~cursor

let active_menu_target m =
  match m.Model.nav.Model.overlay with
  | Some Nav.Account -> Nav.Menu_account
  | Some (Nav.Settings _) -> Nav.Menu_settings
  | Some Nav.Incidents -> Nav.Menu_incidents
  | Some (Nav.Queue_context _) -> Nav.Menu_queue_context
  | Some Nav.Help -> Nav.Menu_help
  | Some (Nav.Palette | Nav.Inline_action _ | Nav.Ask_answer | Nav.System_gate _) | None -> (
      match m.Model.nav.Model.workspace with
      | Nav.Pulse -> Nav.Menu_pulse
      | Nav.Work -> Nav.Menu_work m.Model.work.active_tab
      | Nav.Knowledge -> Nav.Menu_knowledge m.Model.knowledge.active_tab
      | Nav.Keepers -> (
          let tab_opt =
            match Model.active_inspector m with
            | Some _ -> None
            | None -> Some m.Model.fleet.keeper_dive_tab
          in
          match tab_opt with
          | Some tab -> Nav.Menu_keeper_tab tab
          | None -> Nav.Menu_keepers)
      | Nav.Runtime -> Nav.Menu_runtime m.Model.runtime.active_tab
      | Nav.Infra -> Nav.Menu_infra m.Model.infra.active_tab)

let sync_sidebar_cursor m =
  let idx = Nav.menu_item_index (active_menu_target m) in
  { m with Model.nav = { m.Model.nav with Model.sidebar_cursor = idx } }
