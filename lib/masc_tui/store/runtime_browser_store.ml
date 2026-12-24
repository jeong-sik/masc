open Masc_tui_core
open Masc_tui_protocol

let apply_browser_lane ~observed_at lane t =
  {
    t with
    Runtime_state.browser_lane =
      Observed.settle (Observed.answer ~observed_at lane) t.Runtime_state.browser_lane;
  }

let browser_tabs_for ~client_id t =
  match Runtime_state.String_map.find_opt client_id t.Runtime_state.browser_tabs with
  | Some obs -> obs
  | None -> Observed.absent

let mark_browser_tabs_loading ~read ~client_id t =
  {
    t with
    Runtime_state.browser_tabs =
      (* The tab list is dropped while it is re-read, as before: the screen
         shows a spinner only for [Loading]. *)
      Runtime_state.String_map.add client_id (Observed.reserve read Observed.unreported) t.Runtime_state.browser_tabs;
  }

let mark_browser_tabs_failed ~at ~client_id ~reason ~retryable t =
  let held =
    match Runtime_state.String_map.find_opt client_id t.Runtime_state.browser_tabs with
    | Some tabs -> Observed.without_value tabs
    | None -> Observed.unreported
  in
  {
    t with
    Runtime_state.browser_tabs =
      Runtime_state.String_map.add client_id
        (Observed.settle (Observed.answer_failed (Observed.failure ~reason ~retryable ~at)) held)
        t.Runtime_state.browser_tabs;
  }

let toggle_browser_right_focus t =
  let browser_right_focus =
    match t.Runtime_state.browser_right_focus with
    | `Clients -> `Tabs
    | `Tabs -> `Clients
  in
  { t with Runtime_state.browser_right_focus }

let filtered_browser_clients t =
  let items =
    match Observed.to_option t.Runtime_state.browser_lane with
    | Some bl -> bl.clients
    | None -> []
  in
  let q = String.trim t.Runtime_state.filter_query in
  if String.equal q "" then items
  else
    List.filter
      (fun (c : Wire_browser_lane.browser_client_row) ->
        Text_util.contains_ci ~needle:q c.client_id
        || Text_util.contains_ci ~needle:q c.browser
        || Text_util.contains_ci ~needle:q c.transport
        || (match c.space with
            | Some sp -> Text_util.contains_ci ~needle:q sp.space_name
            | None -> false)
        || (match c.ownership with
            | Some o -> Text_util.contains_ci ~needle:q o
            | None -> false)
        || List.exists
             (fun (act : Wire_browser_lane.browser_interaction_row) ->
               Text_util.contains_ci ~needle:q act.action
               ||
               match act.actor with
               | Some a -> Text_util.contains_ci ~needle:q a
               | None -> false)
             c.interactions)
      items

let selected_browser_client t =
  let items = filtered_browser_clients t in
  List.nth_opt items
    (Text_util.clamp_index (List.length items) t.Runtime_state.browser_client_selected_index)

let filtered_browser_tabs t =
  match selected_browser_client t with
  | None -> []
  | Some cl -> (
      match Observed.to_option (browser_tabs_for ~client_id:cl.client_id t) with
      | None -> []
      | Some resp ->
          let q = String.trim t.Runtime_state.filter_query in
          if String.equal q "" then resp.tabs
          else
            List.filter
              (fun (tb : Wire_browser_lane.browser_tab_row) ->
                Text_util.contains_ci ~needle:q tb.title
                || Text_util.contains_ci ~needle:q tb.url
                ||
                match tb.label with
                | Some l -> Text_util.contains_ci ~needle:q l
                | None -> false)
              resp.tabs)

let selected_browser_tab t =
  let items = filtered_browser_tabs t in
  List.nth_opt items
    (Text_util.clamp_index (List.length items) t.Runtime_state.browser_tab_selected_index)

let apply_browser_tabs ~observed_at ~client_id resp t =
  let selected_client_matches =
    match selected_browser_client t with
    | Some cl -> String.equal cl.client_id client_id
    | None -> false
  in
  let prev_tab_id =
    if selected_client_matches then
      Option.map
        (fun (tb : Wire_browser_lane.browser_tab_row) -> tb.id)
        (selected_browser_tab t)
    else None
  in
  let next_map =
    let held =
      Option.value ~default:Observed.unreported
        (Runtime_state.String_map.find_opt client_id t.Runtime_state.browser_tabs)
    in
    Runtime_state.String_map.add client_id
      (Observed.settle (Observed.answer ~observed_at resp) held)
      t.Runtime_state.browser_tabs
  in
  if not selected_client_matches then
    { t with Runtime_state.browser_tabs = next_map }
  else
    let next_t = { t with Runtime_state.browser_tabs = next_map } in
    let tabs = filtered_browser_tabs next_t in
    let idx =
      match prev_tab_id with
      | Some want_id ->
          let rec find i = function
            | [] -> 0
            | (tb : Wire_browser_lane.browser_tab_row) :: rest ->
                if Int.equal tb.id want_id then i else find (i + 1) rest
          in
          find 0 tabs
      | None -> 0
    in
    let scroll =
      if idx = 0 then 0
      else
        Store_scroll.adjust_scroll ~scroll:t.Runtime_state.browser_tab_scroll_offset idx
    in
    {
      next_t with
      Runtime_state.browser_tab_selected_index = idx;
      browser_tab_scroll_offset = scroll;
    }

let apply_browser_scene ~observed_at ~tab_id sc t =
  {
    t with
    Runtime_state.browser_scene =
      Observed.settle (Observed.answer ~observed_at (tab_id, sc)) t.Runtime_state.browser_scene;
  }

let apply_browser_screenshot ~observed_at ~tab_id shot t =
  {
    t with
    Runtime_state.browser_screenshot =
      Observed.settle (Observed.answer ~observed_at (tab_id, shot)) t.Runtime_state.browser_screenshot;
  }

let apply_browser_op_receipt ~observed_at recp t =
  {
    t with
    Runtime_state.browser_last_receipt =
      Observed.settle (Observed.answer ~observed_at recp) t.Runtime_state.browser_last_receipt;
  }
