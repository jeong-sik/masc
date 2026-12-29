open Masc_tui_core
open Masc_tui_protocol

type row =
  | Installation of Wire_lane_addons.addon_declaration * Wire_lane_addons.addon_instance option
  | Worker of Wire_lane_addons.addon_instance
  | Record of Wire_lane_addons.addon_instance
  | Issue of Wire_lane_addons.lane_addons_issue

let worker = function
  | Installation (_, instance) -> instance
  | Worker instance | Record instance -> Some instance
  | Issue _ -> None

let id = function
  | Installation (d, _) -> d.id
  | Worker inst | Record inst -> inst.instance_id
  | Issue issue -> issue.source_path

let current (snap : Wire_lane_addons.lane_addons_snapshot) =
  let live =
    List.filter
      (fun (inst : Wire_lane_addons.addon_instance) ->
        match inst.runtime_presence with Addon_live -> true | Addon_retained -> false)
      snap.instances
  in
  let by_instance =
    List.fold_left
      (fun rows (inst : Wire_lane_addons.addon_instance) ->
        Runtime_state.String_map.add inst.instance_id inst rows)
      Runtime_state.String_map.empty live
  in
  (* A package can be installed several times. Only the running instance
     identified by this declaration and its revision belongs on this row. *)
  let pair by_instance (d : Wire_lane_addons.addon_declaration) =
    match Option.bind d.instance_id (fun key -> Runtime_state.String_map.find_opt key by_instance) with
    | Some (inst : Wire_lane_addons.addon_instance)
      when Option.equal String.equal inst.config_declaration_id (Some d.id)
           && Option.equal String.equal d.applied_revision (Some d.desired_revision) ->
        Runtime_state.String_map.remove inst.instance_id by_instance, Installation (d, Some inst)
    | Some _ | None -> by_instance, Installation (d, None)
  in
  let others, installations = List.fold_left_map pair by_instance snap.declarations in
  let workers = List.filter_map
      (fun (inst : Wire_lane_addons.addon_instance) ->
        if Runtime_state.String_map.mem inst.instance_id others then Some (Worker inst) else None)
      live
  in
  installations @ workers @ List.map (fun issue -> Issue issue) snap.issues

let matches needle row =
  let has = Text_util.contains_ci ~needle in
  has (id row)
  || (match row with
      | Installation (d, _) -> has d.title
      | Issue issue -> has issue.message || Option.exists has issue.id
      | Worker _ | Record _ -> false)
  || Option.exists
       (fun (inst : Wire_lane_addons.addon_instance) ->
         has inst.title || has inst.addon_id || has inst.instance_id
         || Option.exists has inst.config_declaration_id
         || Option.exists has inst.execution_kind
         || Option.exists (fun (s : Nav.addon_action_selector) -> List.exists has s.choices) inst.action_selector)
       (worker row)

let rows (t : Runtime_state.t) =
  let all = match t.addon_view with
    | Catalog -> []
    | History | Logs `History ->
        Observed.to_option t.addon_history |> Option.value ~default:[]
        |> List.map (fun inst -> Record inst)
    | Installations | Logs `Current | Browser ->
        Observed.to_option t.lane_addons |> Option.fold ~none:[] ~some:current
  in
  let query = String.trim t.filter_query in
  if String.equal query "" then all else List.filter (matches query) all

let selected (t : Runtime_state.t) =
  if t.addon_selected_index < 0 then None
  else List.nth_opt (rows t) t.addon_selected_index

let declaration t =
  match selected t with
  | Some (Installation (d, _)) -> Some d
  | Some (Worker _ | Record _ | Issue _) | None -> None

let target t = Option.map Wire_addon_impact.target (declaration t)

let log_target t : Wire_addon_impact.log_target option =
  match selected t with
  | Some (Installation (d, _)) -> Some (Registered (Wire_addon_impact.target d))
  | Some (Worker inst | Record inst) ->
      (match inst.config_declaration_id with
       | Some owner -> Some (Owned { owner; instance_id = inst.instance_id })
       | None -> Some (Manual inst.instance_id))
  | Some (Issue _) | None -> None

let key = function
  | Installation (d, _) -> `Declaration d.id
  | Worker inst -> `Worker inst.instance_id
  | Record inst -> `Record inst.instance_id
  | Issue issue -> `Issue issue.source_path

let cursor (t : Runtime_state.t) =
  Option.map (fun row ->
      { Runtime_state.row_key = key row;
        screen_row = t.addon_selected_index - t.addon_scroll_offset })
    (selected t)

let restore cursor (next : Runtime_state.t) =
  match cursor with
  | None -> next
  | Some (saved : Runtime_state.addon_cursor) ->
      (* On removal wait for the next move. A neighbour must not take
         the user's next action just because the list got shorter. *)
      let index = List.find_index (fun row -> key row = saved.row_key) (rows next)
          |> Option.value ~default:(-1) in
      { next with
        addon_selected_index = index;
        addon_scroll_offset = max 0 (index - saved.screen_row);
        detail_scroll_offset = if index < 0 then 0 else next.detail_scroll_offset }

let selection_after ~before next = restore (cursor before) next
