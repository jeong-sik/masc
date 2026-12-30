open Masc_tui_core
open Masc_tui_protocol

let client_space (client : Wire_browser_lane.browser_client_row) =
  Option.map (fun (space : Wire_browser_lane.browser_space_ref) -> space.space_id) client.space

module Clients = Runtime_state.String_map

type connection = Unique of int option | Ambiguous

(* The tab cache is keyed by client ID. Reused or ambiguous IDs must not
   transfer a previous selection to another space. *)
let connections (lane : Wire_browser_lane.browser_lane_status) =
  List.fold_left (fun ids (client : Wire_browser_lane.browser_client_row) ->
    let binding =
      if Clients.mem client.client_id ids then Ambiguous else Unique (client_space client)
    in
    Clients.add client.client_id binding ids) Clients.empty lane.clients

let matches connections ~client_id (resp : Wire_browser_lane.browser_tabs_response) =
  match Clients.find_opt client_id connections with
  | None | Some Ambiguous -> false
  | Some (Unique space) ->
      (match resp with
       | Tabs_read { client_id = source; space_id; _ } ->
           String.equal source client_id && Option.equal Int.equal space space_id
       | Tabs_refused _ | Tabs_deferred -> true)

let apply_browser_lane ~observed_at lane t =
  let browser_lane =
    Observed.settle (Observed.answer ~observed_at lane) t.Runtime_state.browser_lane
  in
  let previous = Option.fold ~none:Clients.empty ~some:connections
      (Observed.to_option t.Runtime_state.browser_lane) in
  let live = connections lane in
  let browser_tabs =
    (* A refusal, pending read or transport failure has no space of its
       own, so compare the connections that held the slot. *)
    Clients.filter (fun client_id slot ->
      match Clients.find_opt client_id previous, Clients.find_opt client_id live with
      | Some (Unique before), Some (Unique after) ->
          Option.equal Int.equal before after
          && Option.fold ~none:true ~some:(matches live ~client_id) (Observed.to_option slot)
      | (None | Some Ambiguous), _ | Some (Unique _), (None | Some Ambiguous) -> false)
      t.Runtime_state.browser_tabs
  in
  let pending_tab_reads =
    Clients.filter (fun id _ -> Clients.mem id browser_tabs) t.pending_tab_reads
  in
  { t with Runtime_state.browser_lane; browser_tabs; pending_tab_reads }

let tab_slot ~client_id t =
  match Runtime_state.String_map.find_opt client_id t.Runtime_state.browser_tabs with
  | Some obs -> obs
  | None -> Observed.absent

(* The old page identifies the cursor when the reply arrives. Until then
   neither the screen nor a command may use an old URL or tab id. *)
let browser_tabs_for ~client_id t =
  let slot = tab_slot ~client_id t in
  match slot with
  | Observed.Value { reading = Reading _; _ } -> Observed.without_value slot
  | Observed.Value { reading = Idle | Read_failed _; _ }
  | Observed.Loading _ | Observed.Failed _ | Observed.Unreported | Observed.Absent -> slot

let mark_browser_tabs_loading ~read ~client_id (t : Runtime_state.t) =
  {
    t with
    next_tab_read = t.next_tab_read + 1;
    pending_tab_reads = Clients.add client_id t.next_tab_read t.pending_tab_reads;
    browser_tabs =
      Runtime_state.String_map.add client_id (Observed.supersede read (tab_slot ~client_id t))
        t.Runtime_state.browser_tabs;
  }

let mark_browser_tabs_failed ~at ~client_id ~reason ~retryable t =
  let held = Observed.without_value (tab_slot ~client_id t) in
  {
    t with
    Runtime_state.pending_tab_reads = Clients.remove client_id t.pending_tab_reads;
    browser_tabs =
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

let tabs_from read t =
  match selected_browser_client t with
  | None -> []
  | Some cl -> (
      match Observed.to_option (read ~client_id:cl.client_id t) with
      | None | Some (Wire_browser_lane.Tabs_deferred | Tabs_refused _) -> []
      | Some (Tabs_read { tabs; _ }) ->
          let q = String.trim t.Runtime_state.filter_query in
          if String.equal q "" then tabs
          else
            List.filter
              (fun (tb : Wire_browser_lane.browser_tab_row) ->
                Text_util.contains_ci ~needle:q tb.title
                || Text_util.contains_ci ~needle:q tb.url
                ||
                match tb.label with
                | Some l -> Text_util.contains_ci ~needle:q l
                | None -> false)
              tabs)

let filtered_browser_tabs t = tabs_from browser_tabs_for t

let selected_tab t items =
  List.nth_opt items
    (Text_util.clamp_index (List.length items) t.Runtime_state.browser_tab_selected_index)

let selected_browser_tab t = selected_tab t (filtered_browser_tabs t)

let settle_browser_tabs ~observed_at ~client_id resp t =
  let selected_client_matches =
    match selected_browser_client t with
    | Some cl -> String.equal cl.client_id client_id
    | None -> false
  in
  let prev_tab_id =
    if selected_client_matches then
      Option.map
        (fun (tb : Wire_browser_lane.browser_tab_row) -> tb.id)
        (selected_tab t (tabs_from tab_slot t))
    else None
  in
  let next_map =
    let held = tab_slot ~client_id t in
    Runtime_state.String_map.add client_id
      (Observed.settle (Observed.answer ~observed_at resp) held)
      t.Runtime_state.browser_tabs
  in
  let t = { t with Runtime_state.pending_tab_reads = Clients.remove client_id t.pending_tab_reads } in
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

let apply_browser_tabs ~observed_at ~client_id resp t =
  match Observed.to_option t.Runtime_state.browser_lane with
  | Some lane when matches (connections lane) ~client_id resp ->
      settle_browser_tabs ~observed_at ~client_id resp t
  | None | Some _ ->
      mark_browser_tabs_failed ~at:observed_at ~client_id
        ~reason:"Refresh the browser client list, then read tabs again. The connection changed." ~retryable:false t

let target_is_current (target : Wire_browser_lane.browser_target) t =
  match selected_browser_client t, Observed.to_option t.Runtime_state.browser_lane with
  | Some client, Some lane when String.equal client.client_id target.target_client ->
      (match Clients.find_opt client.client_id (connections lane) with
       | Some (Unique space) when Option.equal Int.equal space target.target_space ->
           (match selected_browser_tab t with
            | None -> true
            | Some tab -> Int.equal target.target_tab tab.id)
       | None | Some (Ambiguous | Unique _) -> false)
  | (None | Some _), _ -> false

let apply_browser_scene ~observed_at sc t =
  {
    t with
    Runtime_state.browser_scene =
      Observed.settle (Observed.answer ~observed_at sc) t.Runtime_state.browser_scene;
  }

let apply_browser_screenshot ~observed_at shot t =
  {
    t with
    Runtime_state.browser_screenshot =
      Observed.settle (Observed.answer ~observed_at shot) t.Runtime_state.browser_screenshot;
  }

let apply_browser_op_receipt ~observed_at recp t =
  {
    t with
    Runtime_state.browser_last_receipt =
      Observed.settle (Observed.answer ~observed_at recp) t.Runtime_state.browser_last_receipt;
  }
