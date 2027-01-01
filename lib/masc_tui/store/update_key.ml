open Masc_tui_core
open Masc_tui_keymap

(* The Micro Cockpit hides the message box, the filter and the workspace, and
   still draws overlays on top. *)
let micro_actions =
  [
    Keymap.Quit_app;
    Keymap.Refresh;
    Keymap.Teleport_blocked;
    Keymap.Open_settings;
    Keymap.Open_account;
    Keymap.Open_palette;
    Keymap.Open_help;
    Keymap.Open_incidents;
    Keymap.Open_queue_context;
    Keymap.Open_addon_question;
    Keymap.Open_study_review;
  ]

let machine_view_actions =
  Keymap.Quit_app
  :: Keymap.Sub_tab Keymap.Prev
  :: Keymap.Sub_tab Keymap.Next
  :: List.map
       (fun workspace -> Keymap.Switch_workspace workspace)
       Nav.all_workspaces

let press_on_machine_view ~now (m : Model.t) norm =
  if Update_key_text.is_plain_escape norm then
    let runtime =
      Runtime_addons_store.close_machine_view ~restore_selection:true m.runtime
    in
    ({ m with runtime }, [])
  else
    Update_key_dispatch.run_only machine_view_actions
      ~scope_chain:[ Keymap.Unfocused_nav; Keymap.Global ]
      ~now m norm

let press_in_palette ~now (m : Model.t) norm =
  match Masc_tui_term.Text_cursor.edit_at_end_of_key norm with
  | Some edit -> (Palette_search.edit_query ~now edit m, [])
  | None -> Update_key_dispatch.run ~now m norm

let press_in_incidents ~now (m : Model.t) norm =
  let clears = List.exists (Fun.flip Update_key_text.types norm) [ "c"; "D" ] in
  let m =
    if clears then m
    else { m with incidents = Incidents.disarm_clear_confirm m.incidents }
  in
  match Update_key_incidents.dispatch_incidents_overlay_key ~now m norm with
  | Some result -> result
  | None -> Update_key_dispatch.run ~now m norm

let press_on_screen ~now (m : Model.t) norm =
  let execute action = Update_actions.execute_action ~now m action in
  match Update_key_composer.press_popup ~now m norm with
  | Some result -> result
  | None -> (
      match Update_key_screen.press ~now m norm with
      | Some result -> result
      | None when Update_key_text.holds_only_ctrl "x" norm ->
          execute Keymap.Interrupt_turn
      | None -> (
          match Update_key_screen.action m norm with
          | Some action -> execute action
          | None -> (
              match Update_key_hotkeys.dispatch_keymap_on_screen m norm with
              | Some action when Sidebar_layout.sidebar_has_focus m ->
                  Update_key_sidebar.run ~now m action
              | Some action -> execute action
              | None when Drafts.is_focused m.drafts ->
                  Update_key_composer.press ~now m norm
              | None ->
                  Update_key_hotkeys.dispatch_contextual_hotkey ~now m norm)))

(* The surfaces are asked in the order they cover each other. What a surface
   hides never changes under it. *)
let rec apply_key_event ~now (m : Model.t) (ev : Keymap.Input.key_event) =
  let norm = Keymap.normalize_key_event ev in
  match Update_key_arms.settle ~now m norm with
  | Update_key_arms.Cancelled m -> (m, [])
  | Update_key_arms.Goes_on m when Option.is_some m.held_verification_reason
                                     && Option.is_none m.nav.overlay ->
      (* A slow handshake can outlast the ordinary burst-of-typing guard.
         Never deliver the next letter or Enter to the workspace below. *)
      let allowed =
        match m.server_identity.mismatch_state with
        | Model.Mismatch_halted -> [ Keymap.Refresh; Keymap.Quit_app; Keymap.Open_help ]
        | Model.Mismatch_none | Model.Mismatch_recovering ->
            [ Keymap.Quit_app; Keymap.Open_help; Keymap.Open_palette ]
      in
      Update_key_dispatch.run_only allowed
        ~scope_chain:[ Keymap.Unfocused_nav; Keymap.Global ] ~now m norm
  | Update_key_arms.Goes_on m ->
      if Model.is_too_small_viewport m.viewport then
        Update_key_dispatch.quit_only ~now m norm
      else if
        Model.equal_breakpoint m.breakpoint Model.Micro
        && Option.is_none m.nav.overlay
      then
        Update_key_dispatch.run_only micro_actions
          ~scope_chain:[ Keymap.Unfocused_nav; Keymap.Global ]
          ~now m norm
      else if Option.is_some (Model.active_machine_view m) then
        press_on_machine_view ~now m norm
      else press_in_front ~now m norm

and press_in_front ~now (m : Model.t) (norm : Keymap.Input.key_event) =
  let or_keymap = function
    | Some result -> result
    | None -> Update_key_dispatch.run ~now m norm
  in
  match m.nav.overlay with
  | Some (Nav.System_gate Nav.Micro_viewport) ->
      Update_key_dispatch.quit_only ~now m norm
  | Some (Nav.System_gate ((Nav.Auth_gate | Nav.Server_offline) as gate)) -> (
      match Update_key_system_gate.dispatch_system_gate_key ~now m gate norm with
      | Some result -> result
      | None -> Update_key_dispatch.quit_only ~now m norm)
  | (Some _ | None) when m.nav.filter_focused ->
      Update_key_filter.press ~now m norm
  | None -> press_on_screen ~now m norm
  | Some Nav.Palette -> press_in_palette ~now m norm
  | Some (Nav.Inline_action _) -> (
      match m.inline_modal with
      | Some modal -> Update_key_form.press ~now m modal norm
      | None when Keymap.Input.equal_key norm.key Keymap.Input.Escape ->
          Update_actions.execute_action ~now m Keymap.Pop_back_or_close
      | None ->
          (* Its form is gone, so the key is for what is under it. *)
          apply_key_event ~now
            { m with nav = { m.nav with overlay = None } }
            norm)
  | Some (Nav.Settings _) -> Update_key_settings.press ~now m norm
  | Some Nav.Incidents -> press_in_incidents ~now m norm
  | Some Nav.Account ->
      Update_key_account.dispatch_account_overlay_key ~now m norm |> or_keymap
  | Some (Nav.Queue_context _) ->
      Update_key_queue_context.dispatch_queue_context_overlay_key ~now m norm
      |> or_keymap
  | Some Nav.Ask_answer ->
      Update_key_ask_answer.dispatch_ask_answer_overlay_key ~now m norm
      |> or_keymap
  | Some Nav.Help ->
      Update_key_help.dispatch_help_overlay_key ~now m norm |> or_keymap
  | Some (Nav.System_gate (Nav.Media_viewer as gate)) ->
      Update_key_system_gate.dispatch_system_gate_key ~now m gate norm
      |> or_keymap
