open Masc_tui_core
open Masc_tui_protocol

type tool_family_group = {
  family : string option;
  tools : Wire_tool_catalog.tool_catalog_entry list;
}

type catalog_calls = Unreported_calls | Observed_calls of int | Partial_calls of int

type tool_domain_group = {
  domain : string;
  families : tool_family_group list;
  total_calls : catalog_calls;
}

type tool_selection = {
  entry : Wire_tool_catalog.tool_catalog_entry;
  header_row : int;
  item_row : int;
}

type tool_catalog = {
  groups : tool_domain_group list;
  count : int;
  selected : tool_selection option;
}

let cycle_tools_window t =
  {
    t with
    Runtime_state.tool_usage = Tool_usage.cycle t.Runtime_state.tool_usage;
    tool_quality = Observed.invalidate t.Runtime_state.tool_quality;
    tool_quality_absent = false;
    gate_tool_events = Observed.invalidate t.Runtime_state.gate_tool_events;
    gate_tool_events_absent = false;
    scroll_offset = 0;
    detail_scroll_offset = 0;
  }

let daily_tool_usage t = Tool_usage.observation Tool_usage.daily t.Runtime_state.tool_usage
let selected_tool_usage t = Tool_usage.selected_summary t.Runtime_state.tool_usage
let map_tool_usage f t = { t with Runtime_state.tool_usage = f t.Runtime_state.tool_usage }

let apply_tools_dashboard ~observed_at
    (snap : Wire_tool_catalog.tools_dashboard_snapshot) t =
  let tools_dashboard = Tool_dashboard.apply_snapshot ~observed_at snap t.Runtime_state.tools_dashboard in
  { t with Runtime_state.tools_dashboard }

let tool_entry ~name t =
  Option.bind (Observed.to_option (Tool_dashboard.catalog t.Runtime_state.tools_dashboard)) (fun dashboard ->
    List.find_opt (fun (entry : Wire_tool_catalog.tool_catalog_entry) -> String.equal entry.name name)
      dashboard.entries)

let tool_backend ~name t =
  match tool_entry ~name t with
  | Some entry -> entry.backend_name
  | None -> name

let tool_detail ~name t =
  Tool_usage.detail ~tool:(tool_backend ~name t) t.Runtime_state.tool_usage

let filtered_tool_catalog_entries t =
  let entries = match Observed.to_option (Tool_dashboard.catalog t.Runtime_state.tools_dashboard) with
    | Some dashboard -> dashboard.entries
    | None -> []
  in
  let q = String.trim t.Runtime_state.filter_query in
  if String.equal q "" then entries
  else
    List.filter
      (fun (e : Wire_tool_catalog.tool_catalog_entry) ->
        Text_util.contains_ci ~needle:q e.name
        || Text_util.contains_ci ~needle:q e.backend_name
        || Text_util.contains_ci ~needle:q e.domain
        || Option.fold ~none:false ~some:(Text_util.contains_ci ~needle:q) e.family
        || List.exists (Text_util.contains_ci ~needle:q) e.public_names
        || List.exists (Text_util.contains_ci ~needle:q) e.surfaces
        ||
        match e.description with
        | Some d -> Text_util.contains_ci ~needle:q d
        | None -> false)
      entries

(* The declaration orders the groups this build knows. A newer server's
   groups follow, by name. *)
let compare_domains a b =
  match Tool_domain.of_wire a, Tool_domain.of_wire b with
  | Some x, Some y -> Stdlib.compare x y
  | Some _, None -> -1
  | None, Some _ -> 1
  | None, None -> String.compare a b

let catalog_calls entries =
  let add (seen, sum, reported) (entry : Wire_tool_catalog.tool_catalog_entry) =
    if Runtime_state.String_set.mem entry.backend_name seen then seen, sum, reported
    else
      let seen = Runtime_state.String_set.add entry.backend_name seen in
      match entry.observation with
      | None -> seen, sum, reported
      | Some stats -> seen, sum + stats.calls, reported + 1
  in
  let seen, sum, reported = List.fold_left add (Runtime_state.String_set.empty, 0, 0) entries in
  if reported = 0 then Unreported_calls
  else if reported = Runtime_state.String_set.cardinal seen then Observed_calls sum
  else Partial_calls sum

let group_tools entries : tool_domain_group list =
  let dom_tbl : (string, Wire_tool_catalog.tool_catalog_entry list) Hashtbl.t =
    Hashtbl.create (List.length Tool_domain.all)
  in
  List.iter
    (fun (e : Wire_tool_catalog.tool_catalog_entry) ->
      let prev =
        match Hashtbl.find_opt dom_tbl e.domain with Some xs -> xs | None -> []
      in
      Hashtbl.replace dom_tbl e.domain (e :: prev))
    entries;
  let cmp_tool (a : Wire_tool_catalog.tool_catalog_entry)
      (b : Wire_tool_catalog.tool_catalog_entry) =
    let c =
      match a.observation, b.observation with
      | Some left, Some right -> Int.compare right.calls left.calls
      | Some _, None -> -1
      | None, Some _ -> 1
      | None, None -> 0
    in
    if c <> 0 then c else String.compare a.name b.name
  in
  Hashtbl.fold
    (fun domain items acc ->
      let fam_tbl : (string option, Wire_tool_catalog.tool_catalog_entry list) Hashtbl.t =
        Hashtbl.create (List.length items)
      in
      List.iter
        (fun (e : Wire_tool_catalog.tool_catalog_entry) ->
          let prev =
            match Hashtbl.find_opt fam_tbl e.family with
            | Some xs -> xs
            | None -> []
          in
          Hashtbl.replace fam_tbl e.family (e :: prev))
        items;
      let families =
        Hashtbl.fold
          (fun family tools facc ->
            { family; tools = List.sort cmp_tool tools } :: facc)
          fam_tbl []
        |> List.sort (fun (a : tool_family_group) (b : tool_family_group) ->
               Option.compare String.compare a.family b.family)
      in
      let total_calls = catalog_calls items in
      { domain; families; total_calls } :: acc)
    dom_tbl []
  |> List.sort (fun (a : tool_domain_group) (b : tool_domain_group) ->
         compare_domains a.domain b.domain)

let locate_tool ~index groups =
  let rec domain header remaining = function
    | [] -> None
    | (group : tool_domain_group) :: rest ->
      let has_families = List.length group.families > 1 in
      let rec family cursor remaining first = function
        | [] -> domain cursor remaining rest
        | (group : tool_family_group) :: more ->
          let count = List.length group.tools in
          let start = if has_families then cursor + 1 else cursor in
          if remaining >= count then family (start + count) (remaining - count) false more
          else
            let item_row = start + remaining in
            let header_row =
              if remaining > 0 then item_row else if first then header else cursor
            in
            Option.map (fun entry -> { entry; header_row; item_row })
              (List.nth_opt group.tools remaining)
      in
      family (header + 1) remaining true group.families
  in
  domain 0 index groups

let tool_catalog_after_move t ~delta =
  let entries = filtered_tool_catalog_entries t in
  let count = List.length entries in
  let groups = group_tools entries in
  let current = Text_util.clamp_index count t.Runtime_state.tools_catalog_selected_index in
  let index = Text_util.clamp_index count (current + delta) in
  let selected = locate_tool ~index groups in
  index, { groups; count; selected }

let tool_catalog t = snd (tool_catalog_after_move t ~delta:0)

let selected_tool_catalog_entry t =
  Option.map (fun selected -> selected.entry) (tool_catalog t).selected

let apply_tool_quality ~observed_at tq t =
  {
    t with
    Runtime_state.tool_quality = Observed.settle (Observed.answer ~observed_at tq) t.Runtime_state.tool_quality;
    tool_quality_absent = false;
  }

let apply_gate_tool_events ~observed_at ev t =
  {
    t with
    Runtime_state.gate_tool_events =
      Observed.settle (Observed.answer ~observed_at ev) t.Runtime_state.gate_tool_events;
    gate_tool_events_absent = false;
  }

let apply_keeper_waiting_inventory ~observed_at ~keeper inv t =
  {
    t with
    Runtime_state.keeper_waiting_inventory =
      Observed.settle
        (Observed.answer ~observed_at (keeper, inv))
        t.Runtime_state.keeper_waiting_inventory;
    keeper_waiting_inventory_absent_keepers =
      Runtime_state.String_set.remove keeper t.Runtime_state.keeper_waiting_inventory_absent_keepers;
  }

let keeper_board_attention_status_for ~keeper t =
  match Runtime_state.String_map.find_opt keeper t.Runtime_state.keeper_board_attention_status with
  | Some obs -> obs
  | None -> Observed.absent

let update_keeper_board_attention_status ~keeper f t =
  let held =
    match Runtime_state.String_map.find_opt keeper t.Runtime_state.keeper_board_attention_status with
    | Some obs -> obs
    | None -> Observed.unreported
  in
  {
    t with
    Runtime_state.keeper_board_attention_status =
      Runtime_state.String_map.add keeper (f held) t.Runtime_state.keeper_board_attention_status;
  }

let apply_keeper_board_attention_status ~observed_at ~keeper status t =
  update_keeper_board_attention_status ~keeper
    (Observed.settle (Observed.answer ~observed_at status))
    t

let is_keeper_waiting_inventory_absent ~keeper t =
  Runtime_state.String_set.mem keeper t.Runtime_state.keeper_waiting_inventory_absent_keepers

let mark_keeper_waiting_inventory_absent ~keeper t =
  let keeper_waiting_inventory =
    match Observed.to_option t.Runtime_state.keeper_waiting_inventory with
    | Some (k, _) when String.equal k keeper -> Observed.absent
    | Some _ | None -> t.Runtime_state.keeper_waiting_inventory
  in
  {
    t with
    keeper_waiting_inventory;
    Runtime_state.keeper_waiting_inventory_absent_keepers =
      Runtime_state.String_set.add keeper t.Runtime_state.keeper_waiting_inventory_absent_keepers;
  }

let clear_keeper_waiting_inventory_absent ~keeper t =
  {
    t with
    Runtime_state.keeper_waiting_inventory_absent_keepers =
      Runtime_state.String_set.remove keeper t.Runtime_state.keeper_waiting_inventory_absent_keepers;
  }

let keeper_waiting_inventory_for ~keeper t =
  if is_keeper_waiting_inventory_absent ~keeper t then None
  else
    match Observed.to_option t.Runtime_state.keeper_waiting_inventory with
    | Some (k, inv) when String.equal k keeper -> Some inv
    | Some _ | None -> None
