open Masc_tui_core
open Masc_tui_protocol

let invalidate_impact (t : Runtime_state.t) =
  match t.addon_detail with
  | Some (Impact (target, slot)) ->
      let slot = Observed.invalidate slot in
      (* Wait for the in-flight read before following all its notices. *)
      let addon_detail =
        if Observed.noticed slot then Some (Runtime_state.Impact (target, slot)) else None
      in
      { t with addon_detail }
  | Some (Journal _) | None -> t

(* A peer can add an input from this installation without changing the
   selected file. Observation changes affect the list of contributions
   only for a worker that can publish a page. *)
let impact_sources id (snap : Wire_lane_addons.lane_addons_snapshot) =
  let source (d : Wire_lane_addons.addon_declaration) =
    let page =
      if not (d.advertises_page && String.equal d.id id) then None else
      List.find_map (fun (i : Wire_lane_addons.addon_instance) ->
          if i.runtime_presence = Addon_live && d.instance_id = Some i.instance_id
             && i.config_declaration_id = Some d.id
          then Some (i.instance_id, d.applied_revision, i.observation_seq)
          else None) snap.instances
    in
    d.id, d.source_revision, d.desired_revision, page
  in
  let by_id (a, _, _, _) (b, _, _, _) = String.compare a b in
  snap.configuration_complete, snap.issues, List.sort by_id (List.map source snap.declarations)

let live_action_worker (snap : Wire_lane_addons.lane_addons_snapshot) (item : Runtime_state.pending_action) =
  List.exists (fun (inst : Wire_lane_addons.addon_instance) ->
    inst.runtime_presence = Addon_live && String.equal inst.instance_id item.worker) snap.instances

let unlisted_actions ~session (t : Runtime_state.t) =
  if not (Rbac.is_allowed session Rbac.Workspace_write) then [] else
  match Observed.to_option t.lane_addons with
  | None -> []
  | Some snap -> List.filter (fun item -> not (live_action_worker snap item)) t.addon_pending_actions

let apply_lane_addons ~observed_at snap (t : Runtime_state.t) =
  let lane_addons = Observed.settle (Observed.answer ~observed_at snap) t.lane_addons in
  let next = { t with lane_addons } in
  let next = match t.addon_detail, Observed.to_option t.lane_addons with
    | Some (Impact (target, _)), Some prior ->
        let sources = impact_sources target.installation_id in
        if sources prior <> sources snap then invalidate_impact next else next
    | Some (Impact _), None | (Some (Journal _) | None), _ -> next
  in
  match t.addon_view with
  | History | Logs `History | Catalog -> next
  | Installations | Browser | Logs `Current -> Runtime_addon_rows.selection_after ~before:t next

let apply_history ~observed_at (snap : Wire_lane_addons.lane_addons_snapshot) (t : Runtime_state.t) =
  let retained = List.filter
      (fun (inst : Wire_lane_addons.addon_instance) ->
        match inst.runtime_presence with Addon_retained -> true | Addon_live -> false)
      snap.instances
  in
  let addon_history = Observed.settle (Observed.answer ~observed_at retained) t.addon_history in
  let next = { t with addon_history } in
  match t.addon_view with
  | History | Logs `History ->
      if Observed.is_value t.addon_history then Runtime_addon_rows.selection_after ~before:t next
      else Runtime_addon_rows.restore t.history_cursor next
  | Installations | Catalog | Browser | Logs `Current -> next

let apply_lane_addon_asks ~observed_at asks t =
  {
    t with
    Runtime_state.lane_addon_asks =
      Observed.settle (Observed.answer ~observed_at asks) t.Runtime_state.lane_addon_asks;
  }

let lane_addon_asks_list t =
  match Observed.to_option t.Runtime_state.lane_addon_asks with
  | Some rows -> rows
  | None -> []

let open_questions rows =
  List.filter
    (fun (row : Wire_lane_addons.lane_addon_ask_row) ->
      match row.resolution with
      | Wire_approvals.Ask_open -> true
      | Wire_approvals.Ask_answered _ | Wire_approvals.Ask_withdrawn _ -> false)
    rows

let open_lane_addon_asks t = open_questions (lane_addon_asks_list t)

let pending_question_count ~session t =
  if Rbac.can_admin session then
    Some (Observed.map (fun rows -> List.length (open_questions rows)) t.Runtime_state.lane_addon_asks)
  else None

let selected_open_asks t =
  match Runtime_addon_rows.declaration t with
  | None -> []
  (* A declaration change can have narrowed the readers of these prompts.
     Use the same fresh list as the global question shortcut. *)
  | Some _ when Observed.is_stale t.lane_addon_asks -> []
  | Some declaration ->
      List.filter (fun (ask : Wire_lane_addons.lane_addon_ask_row) ->
        String.equal ask.declaration_id declaration.id) (open_lane_addon_asks t)

let inspected_instance t =
  Option.bind (Runtime_addon_rows.selected t) Runtime_addon_rows.worker

let selected_addon_instance (t : Runtime_state.t) =
  match t.addon_view with
  | History | Catalog | Logs _ | Browser -> None
  | Installations -> (
      match Runtime_addon_rows.selected t with
      | Some (Installation ({ enabled = true; _ }, instance)) -> instance
      | Some (Worker instance) -> Some instance
      | Some (Installation ({ enabled = false; _ }, _) | Record _ | Issue _) | None -> None)

let selected_question_to_answer ~session t =
  if Rbac.can_admin session && t.Runtime_state.addon_view = Installations then
    List.nth_opt (selected_open_asks t) 0
  else None

let selected_live_machine t =
  match selected_addon_instance t with
  | Some inst -> (
      match inst.runtime_presence, inst.phase with
      | Addon_live, (Addon_attached | Addon_observing) ->
          Option.map
            (fun source -> (source, inst.instance_id))
            (Wire_machine_stream.source_of_addon_id inst.addon_id)
      | Addon_live, (Addon_detaching | Addon_detached | Addon_failed | Addon_phase_other _)
      | Addon_retained, _ -> None)
  | None -> None

let open_machine_view ~instance_id source t =
  let subscription = { Wire_machine_stream.source; id = t.Runtime_state.next_machine_view_id } in
  {
    t with
    Runtime_state.machine_view = Some { subscription; instance_id; Runtime_state.publication = None;
                          Runtime_state.screen = Runtime_state.Screen_waiting; Runtime_state.screen_read = Runtime_state.Screen_idle };
    next_machine_view_id = t.Runtime_state.next_machine_view_id + 1;
  }

let close_machine_view ?(restore_selection = false) t =
  match t.Runtime_state.machine_view with
  | Some view when restore_selection ->
      let addon_selected_index =
        Runtime_addon_rows.rows t
        |> List.find_index (fun row ->
               Option.exists
                 (fun (inst : Wire_lane_addons.addon_instance) ->
                   String.equal inst.instance_id view.Runtime_state.instance_id)
                 (Runtime_addon_rows.worker row))
        |> Option.value ~default:t.Runtime_state.addon_selected_index
      in
      { t with Runtime_state.machine_view = None; addon_selected_index }
  | Some _ -> { t with Runtime_state.machine_view = None }
  | None -> t

let apply_machine_publication ~subscription publication t =
  match t.Runtime_state.machine_view with
  | Some view when Wire_machine_stream.equal_subscription subscription view.Runtime_state.subscription ->
      (* A new frame keeps the last picture on screen until its own arrives. *)
      let screen, screen_read, read =
        match publication, view.Runtime_state.screen_read with
        | Wire_machine_stream.Frame _, Runtime_state.Screen_idle ->
            view.Runtime_state.screen, Runtime_state.Screen_reading { again = false }, Some subscription
        | Wire_machine_stream.Frame _, Runtime_state.Screen_reading _ ->
            view.Runtime_state.screen, Runtime_state.Screen_reading { again = true }, None
        | (Wire_machine_stream.No_machine | Wire_machine_stream.Unavailable), Runtime_state.Screen_idle ->
            Runtime_state.Screen_waiting, Runtime_state.Screen_idle, None
        | (Wire_machine_stream.No_machine | Wire_machine_stream.Unavailable), Runtime_state.Screen_reading _ ->
            Runtime_state.Screen_waiting, Runtime_state.Screen_reading { again = false }, None
      in
      ( { t with Runtime_state.machine_view = Some { view with Runtime_state.publication = Some publication; screen; screen_read } },
        read )
  | Some _ | None -> t, None

let apply_machine_screen ~subscription result t =
  match t.Runtime_state.machine_view with
  | Some view when Wire_machine_stream.equal_subscription subscription view.Runtime_state.subscription ->
      (* A picture that returns after the machine stopped is not shown. *)
      let screen =
        match view.Runtime_state.publication, result with
        | Some (Wire_machine_stream.Frame _), Ok picture -> Runtime_state.Screen_shown picture
        | Some (Wire_machine_stream.Frame _), Error reason -> Runtime_state.Screen_failed reason
        | Some (Wire_machine_stream.No_machine | Wire_machine_stream.Unavailable), (Ok _ | Error _)
        | None, (Ok _ | Error _) -> view.Runtime_state.screen
      in
      let screen_read, read =
        match view.Runtime_state.screen_read with
        | Runtime_state.Screen_reading { again = true } -> Runtime_state.Screen_reading { again = false }, Some subscription
        | Runtime_state.Screen_reading { again = false } | Runtime_state.Screen_idle -> Runtime_state.Screen_idle, None
      in
      ({ t with Runtime_state.machine_view = Some { view with Runtime_state.screen; screen_read } }, read)
  | Some _ | None -> t, None

let set_view addon_view (t : Runtime_state.t) =
  let history view = Runtime_state.without_logs view = History in
  let changed_list = history t.addon_view <> history addon_view in
  let next = { t with
    addon_view;
    addon_detail = None;
    addon_history = (if changed_list then Observed.unreported else t.addon_history);
    addon_selected_index = (if changed_list then 0 else t.addon_selected_index);
    addon_scroll_offset = (if changed_list then 0 else t.addon_scroll_offset);
    addon_catalog_selected_index = 0;
    addon_catalog_scroll_offset = 0;
    detail_scroll_offset = 0 } in
  if not changed_list then next
  else if history addon_view then
    let current_cursor = Runtime_addon_rows.cursor { t with addon_view = Installations } in
    { next with current_cursor }
  else
    let history_cursor =
      if Observed.is_value t.addon_history then Runtime_addon_rows.cursor t
      else t.history_cursor
    in
    let restored = Runtime_addon_rows.restore t.current_cursor
        { next with addon_view = Installations; history_cursor } in
    { restored with addon_view }

let apply_addon_package_catalog ~observed_at cat t =
  let len = List.length cat.Wire_lane_addon_packages.entries in
  {
    t with
    Runtime_state.addon_package_catalog =
      Observed.settle (Observed.answer ~observed_at cat) t.Runtime_state.addon_package_catalog;
    addon_catalog_selected_index = Text_util.clamp_index len t.Runtime_state.addon_catalog_selected_index;
  }

let apply_addon_package_preview ~observed_at ~manifest_path prev t =
  {
    t with
    Runtime_state.addon_package_preview =
      Observed.settle
        (Observed.answer ~observed_at (manifest_path, prev))
        t.Runtime_state.addon_package_preview;
  }

let filtered_addon_catalog_entries t =
  match Observed.to_option t.Runtime_state.addon_package_catalog with
  | None -> []
  | Some cat ->
      let q = String.trim t.Runtime_state.filter_query in
      if String.equal q "" then cat.entries
      else
        List.filter
          (function
            | Wire_lane_addon_packages.Catalog_issue { path; message } ->
                Text_util.contains_ci ~needle:q path || Text_util.contains_ci ~needle:q message
            | Wire_lane_addon_packages.Catalog_package
                { manifest_path; id; title; description; ui_category; _ } ->
                Text_util.contains_ci ~needle:q id
                || Text_util.contains_ci ~needle:q manifest_path
                || Text_util.contains_ci ~needle:q title
                || Option.fold ~none:false ~some:(Text_util.contains_ci ~needle:q)
                     description
                || Option.fold ~none:false ~some:(Text_util.contains_ci ~needle:q)
                     ui_category)
          cat.entries

let selected_addon_catalog_entry t =
  let xs = filtered_addon_catalog_entries t in
  List.nth_opt xs (Text_util.clamp_index (List.length xs) t.Runtime_state.addon_catalog_selected_index)

let selected_catalog_preview (t : Runtime_state.t) =
  let fresh = function
    | Observed.Value { freshness = Fresh; data; _ } -> Some data
    | Observed.Value { freshness = Stale; _ } | Observed.Unreported | Observed.Loading _
    | Observed.Absent | Observed.Failed _ -> None
  in
  if t.addon_view <> Catalog || Option.is_none (fresh t.addon_package_catalog) then None
  else
    match selected_addon_catalog_entry t with
    | Some (Catalog_package { manifest_path; id; revision; carried; _ }) -> (
        match fresh t.addon_package_preview with
        | Some (path, preview)
          when String.equal path manifest_path && String.equal preview.manifest_path manifest_path
               && String.equal preview.id id && String.equal preview.revision revision ->
            Some (preview, carried)
        | Some _ | None -> None)
    | Some (Catalog_issue _) | None -> None

let catalog_action_preview t =
  match selected_catalog_preview t with
  | None ->
      Error (Say.make ~ko:"[Enter]로 패키지를 먼저 확인하세요"
               ~en:"Press [Enter] to preview this package first")
  | Some ((preview, _) as selection) ->
      match preview.execution with
      | Host_process | Container {state = Available; _} -> Ok selection
      | Container {state = Unverified _; _} ->
          Error (Say.make ~ko:"이미지를 확인하지 못했습니다. 미리보기에서 원인을 확인하세요."
                   ~en:"Image unavailable. Check the preview for details.")

let apply_addon_declaration_doc ~observed_at ~source_path doc t =
  {
    t with
    Runtime_state.addon_declaration_doc =
      Observed.settle
        (Observed.answer ~observed_at (source_path, doc))
        t.Runtime_state.addon_declaration_doc;
    pending_addon_decl_path = None;
  }

let apply_addon_action_receipt ~observed_at recp t =
  {
    t with
    Runtime_state.addon_last_action_receipt =
      Observed.settle (Observed.answer ~observed_at recp) t.Runtime_state.addon_last_action_receipt;
  }

let apply_addon_slice ~observed_at sl t =
  { t with Runtime_state.addon_slice = Observed.settle (Observed.answer ~observed_at sl) t.Runtime_state.addon_slice }
