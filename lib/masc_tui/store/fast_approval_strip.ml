open Masc_tui_core

let fast_approval_entry_access (e : Attention.entry) =
  match e.payload with
  | Attention.Payload_tool_approval { viewer_can_answer; _ }
  | Attention.Payload_ask { viewer_can_answer; _ } ->
      Rbac.Keeper_answer { viewer_can_answer }
  | Attention.Payload_gate { decision_route = Some Dashboard_gate; _ }
  | Attention.Payload_goal_confirmation _ -> Rbac.Admin_only
  | Attention.Payload_gate { decision_route = Some Keeper_review; _ } ->
      Rbac.Keeper_answer { viewer_can_answer = true }
  | Attention.Payload_gate { decision_route = None; _ } ->
      Rbac.Keeper_answer { viewer_can_answer = false }

let fast_approval_strip_item m =
  let on_work_inbox =
    Nav.equal_workspace m.Model.nav.Model.workspace Nav.Work
    && Nav.equal_work_tab m.Model.work.active_tab Nav.Work_inbox
  in
  if
    Model.is_too_small_viewport m.Model.viewport
    || Model.equal_breakpoint m.Model.breakpoint Model.Micro
    || (on_work_inbox
        && not
             (Work_store.equal_inbox_subview m.Model.work.inbox_subview
                Work_store.Inbox_queue))
  then
    None
  else
    let allowed e =
      Rbac.is_allowed m.Model.auth_session (fast_approval_entry_access e)
    in
    let candidate =
      match m.Model.nav.Model.overlay with
      | Some (Nav.System_gate _) -> None
      | Some
          ( Nav.Palette
          | Nav.Account
          | Nav.Settings _
          | Nav.Incidents
          | Nav.Queue_context _
          | Nav.Inline_action _
          | Nav.Ask_answer
          | Nav.Help )
      | None ->
          if Option.is_none m.Model.nav.Model.inspector && on_work_inbox then
            match
              Attention.current_filtered_item ~query:m.Model.work.filter_query
                m.Model.attention
            with
            | Some e when not (Attention.is_in_flight ~id:e.id m.Model.attention) -> (
                match e.payload with
                | Attention.Payload_tool_approval _
                | Attention.Payload_gate _
                | Attention.Payload_goal_confirmation _ ->
                    Some e
                | Attention.Payload_ask _ -> None)
            | Some _ | None -> None
          else if
            Option.is_none m.Model.nav.Model.inspector
            && Nav.equal_workspace m.Model.nav.Model.workspace Nav.Pulse
            && Model.equal_pulse_pane (Model.active_pulse_pane m) Model.Pulse_attention
          then
            match Attention.current_filtered_item ~query:"" m.Model.attention with
            | Some e when not (Attention.is_in_flight ~id:e.id m.Model.attention) ->
                Some e
            | Some _ | None -> None
          else if
            Option.is_some m.Model.attention.selected_id
            && Option.is_none (Attention.current_triage_item m.Model.attention)
          then None
          else Attention.top_fast_path ~eligible:allowed m.Model.attention
    in
    match candidate with
    | Some e when allowed e -> Some e
    | Some _ | None -> None
