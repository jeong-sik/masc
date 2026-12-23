open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let rec apply_key_event ~now (m : Model.t) (ev : Keymap.Input.key_event) =
  let norm = Keymap.normalize_key_event ev in
  let is_quit_key =
    match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
    | Some act -> Keymap.equal_action act Keymap.Quit_app
    | None -> false
  in
  let quit_arm_active =
    match m.quit_armed_at with
    | Some armed_at ->
        let elapsed = Clock.Mono.seconds_since now ~since:armed_at in
        elapsed >= 0.0 && elapsed <= Model.quit_arm_window_s
    | None -> false
  in
  let is_keeper_stop_key =
    Model.is_keeper_lifecycle_surface m
    && (not (Model.is_memory_diff_pin_surface m))
    &&
    match
      Keymap.dispatch
        ~scope_chain:(Keymap.Screen_context :: Model.focus_scope_chain m)
        norm
    with
    | Some act -> Keymap.equal_action act Keymap.Keeper_stop_armed
    | None -> false
  in
  let keeper_stop_arm_active =
    Model.is_keeper_lifecycle_surface m
    &&
    match m.keeper_stop_armed with
    | Some (_, armed_at) ->
        let elapsed = Clock.Mono.seconds_since now ~since:armed_at in
        elapsed >= 0.0 && elapsed < Model.keeper_stop_arm_window_s
    | None -> false
  in
  let replayed_norm = Keymap.replay_ime_event norm in
  let on_clear_token_surface =
    (not m.account.token_editor.active)
    && (Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account)
       || Option.equal Nav.equal_overlay m.nav.overlay
            (Some (Nav.System_gate Nav.Auth_gate)))
  in
  let is_clear_token_confirm_key =
    on_clear_token_surface && Update_key_text.is_printable_key replayed_norm
    && Keymap.Input.equal_key replayed_norm.key (Keymap.Input.Char "c")
  in
  let clear_token_arm_active =
    on_clear_token_surface && m.account.clear_token_armed
  in
  let on_pk_delete_surface =
    Option.is_none m.nav.overlay
    && Option.is_none (Model.active_inspector m)
    && (not (Model.sidebar_has_focus m))
    && (not (Drafts.is_focused m.drafts))
    && (not m.nav.filter_focused)
    && Nav.equal_workspace m.nav.workspace Nav.Keepers
    && Model.is_personal_keepers_mode m
    && Rbac.is_allowed m.auth_session Rbac.Manage_own_keeper
  in
  let is_pk_delete_confirm_key =
    on_pk_delete_surface && Update_key_text.is_printable_key replayed_norm
    && Keymap.Input.equal_key replayed_norm.key (Keymap.Input.Char "d")
  in
  let pk_delete_arm_active =
    on_pk_delete_surface
    && Option.is_some m.personal_keepers.delete_armed_conv_id
  in
  let m =
    if Option.is_some m.quit_armed_at && not is_quit_key then
      Model.disarm_quit m
    else m
  in
  let m =
    if Option.is_some m.keeper_stop_armed && not is_keeper_stop_key then
      Model.disarm_keeper_stop m
    else m
  in
  let m =
    if m.account.clear_token_armed && not is_clear_token_confirm_key then
      { m with account = Account_store.disarm_clear_token m.account }
    else m
  in
  let m =
    if
      Option.is_some m.personal_keepers.delete_armed_conv_id
      && not is_pk_delete_confirm_key
    then
      {
        m with
        personal_keepers =
          Personal_keepers_store.disarm_delete m.personal_keepers;
      }
    else m
  in
  let is_plain_escape =
    (not norm.mods.ctrl)
    && (not norm.mods.alt)
    &&
    match norm.key with
    | Keymap.Input.Escape -> true
    | Keymap.Input.Char _
    | Keymap.Input.Enter
    | Keymap.Input.Tab
    | Keymap.Input.Backspace
    | Keymap.Input.Delete
    | Keymap.Input.Insert
    | Keymap.Input.Up
    | Keymap.Input.Down
    | Keymap.Input.Left
    | Keymap.Input.Right
    | Keymap.Input.Home
    | Keymap.Input.End
    | Keymap.Input.Page_up
    | Keymap.Input.Page_down
    | Keymap.Input.Function _ ->
        false
  in
  (* Plain Esc consumes only an active arm (quit, keeper stop, token clear,
     or personal conversation delete) without popping an active dive/overlay.
     Every other non-confirm key disarms above AND continues normal dispatch
     so the user's first keypress is never lost. *)
  if
    (quit_arm_active && (not is_quit_key) && is_plain_escape)
    || (keeper_stop_arm_active && (not is_keeper_stop_key) && is_plain_escape)
  then (m, [])
  else if
    clear_token_arm_active && (not is_clear_token_confirm_key)
    && is_plain_escape
  then
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make ~ko:"토큰 해제 취소됨" ~en:"Token clear cancelled")
        m
    , [] )
  else if
    pk_delete_arm_active && (not is_pk_delete_confirm_key) && is_plain_escape
  then
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make ~ko:"대화 삭제 취소됨" ~en:"Conversation delete cancelled")
        m
    , [] )
  else
  (* Top-precedence Micro_viewport gate per tui-chat-design/SKILL.md: never
     mutate hidden drafts or underlying overlays. On <40x12 only Quit_app is
     accepted; on Micro (<80x24) only Quit_app, Force_refresh, and
     Teleport_blocked ('J') advertised by the Micro Cockpit are accepted. *)
  if Model.is_too_small_viewport m.viewport then
    match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
    | Some act when Keymap.equal_action act Keymap.Quit_app ->
        Update_actions.execute_action ~now m Keymap.Quit_app
    | Some _ | None -> (m, [])
  else if
    Model.equal_breakpoint m.breakpoint Model.Micro
    && Option.is_none m.nav.overlay
  then
    (* Micro Cockpit (<80x24) hides Composer, Filter, and workspace body,
       while still rendering Overlays on top. Block hidden-surface edits and
       only allow explicit global/overlay-open actions. *)
    let micro_allowed =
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
      ]
    in
    match
      Keymap.dispatch ~scope_chain:[ Keymap.Unfocused_nav; Keymap.Global ] norm
    with
    | Some act when List.exists (Keymap.equal_action act) micro_allowed ->
        Update_actions.execute_action ~now m act
    | Some _ | None -> (m, [])
  else if Option.is_some (Model.active_machine_view m) then
    if is_plain_escape then
      ({ m with runtime = Runtime_store.close_machine_view ~restore_selection:true m.runtime }, [])
    else
      let allowed =
        [ Keymap.Quit_app; Keymap.Sub_tab Prev; Keymap.Sub_tab Next ]
        @ List.map (fun workspace -> Keymap.Switch_workspace workspace) Nav.all_workspaces
      in
      (match Keymap.dispatch ~scope_chain:[ Keymap.Unfocused_nav; Keymap.Global ] norm with
      | Some action when List.exists (Keymap.equal_action action) allowed ->
          Update_actions.execute_action ~now m action
      | Some _ | None -> (m, []))
  else
    match m.nav.overlay with
    | Some (Nav.System_gate Nav.Micro_viewport) -> (
        match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
        | Some act when Keymap.equal_action act Keymap.Quit_app ->
            Update_actions.execute_action ~now m Keymap.Quit_app
        | Some _ | None -> (m, []))
    | Some
        (Nav.System_gate (Nav.Auth_gate | Nav.Server_offline as gate)) -> (
        (* Auth_gate & Server_offline strictly block all Global chords except
           Quit_app and gate-local retry/autostart actions. *)
        match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
        | Some act when Keymap.equal_action act Keymap.Quit_app ->
            Update_actions.execute_action ~now m Keymap.Quit_app
        | Some _ | None -> (
            match Update_key_system_gate.dispatch_system_gate_key ~now m gate norm with
            | Some res -> res
            | None -> (m, [])))
    | Some
        ( Nav.System_gate Nav.Media_viewer
        | Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Inline_action _
        | Nav.Ask_answer
        | Nav.Help )
    | None -> (
        (* 1. Active filter box text capture *)
        if m.nav.filter_focused then
          let norm_q s = String.lowercase_ascii (String.trim s) in
          let with_wiki_search ?prev_q (next_m, cmds) =
            if
              Nav.equal_workspace next_m.Model.nav.workspace Nav.Knowledge
              && Nav.equal_knowledge_tab next_m.knowledge.active_tab
                   Nav.Knowledge_wiki
            then
              let q = String.trim next_m.knowledge.filter_query in
              let nq = String.lowercase_ascii q in
              let unchanged =
                match prev_q with
                | Some pq -> String.equal (norm_q pq) nq
                | None -> false
              in
              if String.equal q "" || unchanged then (next_m, cmds)
              else
                let already_matched =
                  Option.is_some
                    (Knowledge_documents_store.wiki_search_matching_query
                       next_m.knowledge)
                in
                if already_matched then (next_m, cmds)
                else
                  ( next_m
                  , cmds
                    @ [
                        Cmd.Http_get
                          {
                            epoch = next_m.epoch;
                            req =
                              Cmd.Get_wiki_search
                                { query = q; limit = 30 };
                          };
                      ] )
            else (next_m, cmds)
          in
          match norm.key with
          | Keymap.Input.Escape ->
              let cleared, cmds = Update_nav.set_active_filter_query "" m in
              ( { cleared with nav = { cleared.nav with filter_focused = false } }
              , cmds )
          | Keymap.Input.Enter ->
              with_wiki_search
                ({ m with nav = { m.nav with filter_focused = false } }, [])
          | Keymap.Input.Tab ->
              ({ m with nav = { m.nav with filter_focused = false } }, [])
          | Keymap.Input.Up when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Up
          | Keymap.Input.Down when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Down
          | Keymap.Input.Page_up when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Page_up
          | Keymap.Input.Page_down when (not norm.mods.ctrl) && not norm.mods.alt ->
              Update_nav_move.apply_move m Keymap.Page_down
          | Keymap.Input.Backspace ->
              let prev_q = Update_nav.current_filter_query m in
              let q = Update_nav.drop_last_utf8 prev_q in
              with_wiki_search ~prev_q (Update_nav.set_active_filter_query q m)
          | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
              let prev_q = Update_nav.current_filter_query m in
              let q = prev_q ^ s in
              with_wiki_search ~prev_q (Update_nav.set_active_filter_query q m)
          | Keymap.Input.Char _
          | Keymap.Input.Delete
          | Keymap.Input.Insert
          | Keymap.Input.Up
          | Keymap.Input.Down
          | Keymap.Input.Left
          | Keymap.Input.Right
          | Keymap.Input.Home
          | Keymap.Input.End
          | Keymap.Input.Page_up
          | Keymap.Input.Page_down
          | Keymap.Input.Function _ -> (
              match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
              | Some act -> Update_key_settings.guard_settings_dirty_leave ~now m act
              | None -> (m, []))
        else
          (* 2. Active text-owning and action-owning overlays *)
          match m.nav.overlay with
          | Some Nav.Palette -> (
              match norm.key with
              | Keymap.Input.Backspace ->
                  let query = Update_nav.drop_last_utf8 m.palette.query in
                  ( {
                      m with
                      palette = { m.palette with query; selected = 0 };
                      nav = { m.nav with palette_scroll_offset = 0 };
                    }
                  , [] )
              | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
                  let query = m.palette.query ^ s in
                  ( {
                      m with
                      palette = { m.palette with query; selected = 0 };
                      nav = { m.nav with palette_scroll_offset = 0 };
                    }
                  , [] )
              | Keymap.Input.Char _
              | Keymap.Input.Enter
              | Keymap.Input.Tab
              | Keymap.Input.Escape
              | Keymap.Input.Delete
              | Keymap.Input.Insert
              | Keymap.Input.Up
              | Keymap.Input.Down
              | Keymap.Input.Left
              | Keymap.Input.Right
              | Keymap.Input.Home
              | Keymap.Input.End
              | Keymap.Input.Page_up
              | Keymap.Input.Page_down
              | Keymap.Input.Function _ -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some (Nav.Inline_action _) -> (
              match m.inline_modal with
              | None -> (
                  match norm.key with
                  | Keymap.Input.Escape ->
                      Update_actions.execute_action ~now m
                        Keymap.Pop_back_or_close
                  | Keymap.Input.Char _
                  | Keymap.Input.Enter
                  | Keymap.Input.Tab
                  | Keymap.Input.Backspace
                  | Keymap.Input.Delete
                  | Keymap.Input.Insert
                  | Keymap.Input.Up
                  | Keymap.Input.Down
                  | Keymap.Input.Left
                  | Keymap.Input.Right
                  | Keymap.Input.Home
                  | Keymap.Input.End
                  | Keymap.Input.Page_up
                  | Keymap.Input.Page_down
                  | Keymap.Input.Function _ ->
                      let cleaned =
                        { m with nav = { m.nav with overlay = None } }
                      in
                      apply_key_event ~now cleaned ev)
              | Some modal -> (
                  let editable =
                    (not modal.submitting)
                    &&
                    match modal.kind, m.drafts.btw with
                    | Nav.Btw_query, Drafts.Btw_idle -> true
                    | ( Nav.Btw_query
                      , ( Drafts.Btw_sending _
                        | Drafts.Btw_streaming _
                        | Drafts.Btw_answered _
                        | Drafts.Btw_failed _ ) ) ->
                        false
                    | ( ( Nav.Gate_reject _
                        | Nav.Verification_reject _
                        | Nav.Harness_overrule _
                        | Nav.Task_cancel _
                        | Nav.Goal_drop _
                        | Nav.Schedule_form
                        | Nav.Connector_form
                        | Nav.Repo_add_form
                        | Nav.Board_new_post
                        | Nav.Board_goal_proposal
                        | Nav.Goal_confirmation_proof
                        | Nav.Memory_act_form
                        | Nav.Wiki_edit_form
                        | Nav.Runtime_assign_form
                        | Nav.Setup_account_key_form
                        | Nav.Setup_login_start_form
                        | Nav.Ma_provider_login_form
                        | Nav.Ma_provider_key_add_form
                        | Nav.Ma_provider_key_replace_form _
                        | Nav.Ma_provider_key_remove_confirm _
                        | Nav.Ma_provider_verify_form _
                        | Nav.Ma_keeper_create_form
                        | Nav.Ma_keeper_assign_form _
                        | Nav.Ma_keeper_turn_form _
                        | Nav.Board_comment _
                        | Nav.Github_token_form _
                        | Nav.Code_finder_form
                        | Nav.Code_search_form
                        | Nav.Keeper_control_confirm _
                        | Nav.Keeper_clear_form _
                        | Nav.Keeper_operator_note_form _
                        | Nav.Discord_reply_form _
                        | Nav.Tool_execute_form _
                        | Nav.Skill_create_form
                        | Nav.Skill_edit_form _
                        | Nav.Skill_delete_confirm _
                        | Nav.Prompt_override_form _
                        | Nav.Preset_create_form
                        | Nav.Runtime_param_set_form _
                        | Nav.Default_route_edit
                        | Nav.Lane_rename_form _
                        | Nav.Addon_decl_form _
                        | Nav.Addon_act_form _
                        | Nav.Browser_interact_form _
                        | Nav.Runtime_lane_create
                        | Nav.Runtime_lane_edit _
                        | Nav.Runtime_lane_delete _
                        | Nav.Task_create_form
                        | Nav.Task_transition_form _
                        | Nav.Task_link_goal _
                        | Nav.Goal_upsert_form _
                        | Nav.Board_delete_post _
                        | Nav.Keeper_lifecycle_form _
                        | Nav.Keeper_purge_confirm _
                        | Nav.Addon_attach_form
                        | Nav.Addon_detach_confirm _
                        | Nav.Addon_invoke_action _
                        | Nav.Setup_login_input_form _ )
                      , _ ) ->
                        true
                  in
                  let cycle_modal_picker ~delta =
                    let cycle_in options cur =
                      match options with
                      | [] -> None
                      | _ ->
                          let len = List.length options in
                          let idx =
                            let rec find i = function
                              | [] -> -1
                              | x :: rest ->
                                  if String.equal x cur then i
                                  else find (i + 1) rest
                            in
                            find 0 options
                          in
                          let next_idx =
                            if idx < 0 then 0
                            else
                              let v = (idx + delta) mod len in
                              if v < 0 then v + len else v
                          in
                          List.nth_opt options next_idx
                    in
                    let set_from_choices choices value =
                      Option.map
                        (fun next ->
                          let inline_modal =
                            Some (Model.modal_update_active_field (fun _ -> next) modal)
                          in
                          ({ m with inline_modal }, []))
                        (cycle_in choices (String.trim value))
                    in
                    let target_ids connector_id =
                      Model.connector_form_names_scope modal
                      |> Option.fold ~none:[] ~some:(fun scope ->
                             Runtime_store.connector_target_names ~connector_id ~scope m.runtime
                             |> List.map (fun (name : Wire_runtime.connector_name_mapping) -> name.id))
                    in
                    let is_picker_id choices value =
                      let id = String.trim value in
                      String.equal id "" || List.mem id choices
                    in
                    let active_fld = List.nth_opt modal.fields modal.active_field in
                    match modal.kind, active_fld with
                    | Nav.Connector_form, Some { key = "connector"; value; _ } ->
                        let ids =
                          List.map
                            (fun (c : Wire_runtime.connector_row) ->
                              c.connector_id)
                            (Runtime_store.bindable_connectors m.runtime)
                        in
                        Option.map
                          (fun connector ->
                            let next = Model.modal_update_active_field (fun _ -> connector) modal in
                            let previous_ids = target_ids (String.trim value) in
                            let suggested =
                              match target_ids connector with
                              | first :: _ -> first
                              | [] -> ""
                            in
                            let fields =
                              List.map
                                (fun (field : Model.modal_form_field) ->
                                  if String.equal field.key "channel"
                                     && is_picker_id previous_ids field.value then
                                    { field with value = suggested }
                                  else field)
                                next.fields
                            in
                            ({ m with inline_modal = Some { next with fields } }, []))
                          (cycle_in ids (String.trim value))
                    | Nav.Connector_form, Some { key = "kind"; value; _ } ->
                        let current =
                          match Model.connector_form_names_scope modal with
                          | Some Wire_runtime.Channel_names -> "channel"
                          | Some Wire_runtime.Server_names -> "server"
                          | Some Wire_runtime.Person_names | None -> value
                        in
                        let choices =
                          if Model.connector_form_allows_server modal then [ "channel"; "server" ]
                          else [ "channel" ]
                        in
                        set_from_choices choices current
                    | Nav.Connector_form, Some { key = "channel"; value; _ } ->
                        let choices = target_ids (Model.modal_field_value ~key:"connector" modal) in
                        if is_picker_id choices value then set_from_choices choices value
                        else None
                    | Nav.Runtime_lane_create, Some { key = "lane_kind"; value; _ } -> (
                        match
                          cycle_in [ "failover"; "exact_output" ]
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_kind ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_kind)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Task_transition_form _, Some { key = "task_action"; value; _ } -> (
                        match
                          cycle_in
                            [ "claim"; "start"; "release"; "submit_for_verification" ]
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_act ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_act)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Goal_upsert_form id_opt, Some { key = "goal_measure_kind"; value; _ } -> (
                        let choices =
                          match id_opt with
                          | Some _ -> [ ""; "done_when"; "count"; "quantity" ]
                          | None -> [ "done_when"; "count"; "quantity" ]
                        in
                        match
                          cycle_in choices
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_mk ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_mk)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Keeper_lifecycle_form _, Some { key = "lifecycle_action"; value; _ } -> (
                        match
                          cycle_in
                            [ "boot"; "pause"; "resume"; "shutdown"; "reset" ]
                            (String.lowercase_ascii (String.trim value))
                        with
                        | Some next_op ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_op)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | ( Nav.Addon_invoke_action { action_names; _ }
                      , Some { key = "addon_action_name"; value; _ } ) -> (
                        match cycle_in action_names (String.trim value) with
                        | Some next_act ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_act)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | Nav.Discord_reply_form _, Some { key; value; _ } -> (
                        match Discord_reply_store.field_of_key key with
                        | Some Discord_reply_store.Delivery -> (
                            match
                              Discord_reply_store.cycle_delivery ~delta
                                (String.trim value)
                            with
                            | Some next_delivery ->
                                let next_modal =
                                  Model.modal_update_active_field
                                    (fun _ -> next_delivery)
                                    modal
                                in
                                Some
                                  ({ m with inline_modal = Some next_modal }, [])
                            | None ->
                                (* A value typed by hand is not turned into
                                   another one. It is reported and kept. *)
                                let error =
                                  Say.resolve m.lang
                                    Update_nav.discord_reply_unknown_delivery
                                in
                                Some
                                  ( { m with
                                      inline_modal =
                                        Some { modal with error = Some error }
                                    }
                                  , [] ))
                        | Some Discord_reply_store.Content | None -> None)
                    | Nav.Discord_reply_form _, None -> None
                    | Nav.Ma_provider_verify_form { integration_id; _ }, Some { key; value; _ } -> (
                        match
                          Account_check_form.to_choose
                            (Account_store.offer_of ~integration_id m.account)
                        with
                        | Error (_ : Say.t) -> None
                        | Ok models ->
                            cycle_in
                              (Account_check_form.choices ~models ~key modal)
                              (String.trim value)
                            |> Option.map (fun next ->
                                   let inline_modal =
                                     Some (Account_check_form.choose ~models ~key next modal)
                                   in
                                   ({ m with inline_modal }, [])))
                    | Nav.Ma_provider_verify_form _, None -> None
                    | ( Nav.Ma_keeper_assign_form _
                      , Some { key = "ma_runtime_id"; value; _ } ) -> (
                        let runtimes =
                          Account_store.all_runtimes m.account
                          |> List.map (fun (r : Wire_account.provider_runtime) ->
                                 r.runtime_id)
                        in
                        match cycle_in runtimes (String.trim value) with
                        | Some next_rt ->
                            let next_modal =
                              Model.modal_update_active_field
                                (fun _ -> next_rt)
                                modal
                            in
                            Some ({ m with inline_modal = Some next_modal }, [])
                        | None -> None)
                    | ( ( Nav.Connector_form
                        | Nav.Runtime_lane_create
                        | Nav.Task_transition_form _
                        | Nav.Goal_upsert_form _
                        | Nav.Keeper_lifecycle_form _
                        | Nav.Addon_invoke_action _
                        | Nav.Ma_keeper_assign_form _ )
                      , (Some _ | None) )
                    | ( ( Nav.Btw_query
                        | Nav.Gate_reject _
                        | Nav.Verification_reject _
                        | Nav.Harness_overrule _
                        | Nav.Task_cancel _
                        | Nav.Goal_drop _
                        | Nav.Schedule_form
                        | Nav.Repo_add_form
                        | Nav.Board_new_post
                        | Nav.Board_goal_proposal
                        | Nav.Goal_confirmation_proof
                        | Nav.Memory_act_form
                        | Nav.Wiki_edit_form
                        | Nav.Runtime_assign_form
                        | Nav.Setup_account_key_form
                        | Nav.Setup_login_start_form
                        | Nav.Ma_provider_login_form
                        | Nav.Ma_provider_key_add_form
                        | Nav.Ma_provider_key_replace_form _
                        | Nav.Ma_provider_key_remove_confirm _
                        | Nav.Ma_keeper_create_form
                        | Nav.Ma_keeper_turn_form _
                        | Nav.Board_comment _
                        | Nav.Github_token_form _
                        | Nav.Code_finder_form
                        | Nav.Code_search_form
                        | Nav.Keeper_control_confirm _
                        | Nav.Keeper_clear_form _
                        | Nav.Keeper_operator_note_form _
                        | Nav.Tool_execute_form _
                        | Nav.Skill_create_form
                        | Nav.Skill_edit_form _
                        | Nav.Skill_delete_confirm _
                        | Nav.Prompt_override_form _
                        | Nav.Preset_create_form
                        | Nav.Runtime_param_set_form _
                        | Nav.Default_route_edit
                        | Nav.Lane_rename_form _
                        | Nav.Addon_decl_form _
                        | Nav.Addon_act_form _
                        | Nav.Browser_interact_form _
                        | Nav.Runtime_lane_edit _
                        | Nav.Runtime_lane_delete _
                        | Nav.Task_create_form
                        | Nav.Task_link_goal _
                        | Nav.Board_delete_post _
                        | Nav.Keeper_purge_confirm _
                        | Nav.Addon_attach_form
                        | Nav.Addon_detach_confirm _
                        | Nav.Setup_login_input_form _ )
                      , (Some _ | None) ) ->
                        None
                  in
                  let sync_picker_cursor (m_out, cmds) =
                    let cursor =
                      match m_out.Model.inline_modal with
                      | Some mdl ->
                          String.length (Model.modal_active_field_value mdl)
                      | None -> 0
                    in
                    ( { m_out with nav = { m_out.nav with modal_edit_cursor = cursor } }
                    , cmds )
                  in
                  let cur_val = Model.modal_active_field_value modal in
                  let cur_pos =
                    Int.max 0 (Int.min (String.length cur_val) m.nav.modal_edit_cursor)
                  in
                  let apply_modal_edit = Update_form_edit.edit_modal_field m modal in
                  let insert_newline () =
                    match List.nth_opt modal.fields modal.active_field with
                    | Some field
                      when editable && Model.modal_field_multiline field ->
                        apply_modal_edit
                          (Update_nav.insert_at_cursor ~text:cur_val
                             ~cursor:cur_pos ~insert:"\n")
                    | Some _ | None -> (m, [])
                  in
                  match norm.key with
                  | Keymap.Input.Enter
                    when norm.mods.shift && Update_key_text.is_printable_key norm ->
                      insert_newline ()
                  | Keymap.Input.Char "j" when norm.mods.ctrl && not norm.mods.alt ->
                      insert_newline ()
                  | Keymap.Input.Left when editable && (not norm.mods.ctrl) && not norm.mods.alt -> (
                      match cycle_modal_picker ~delta:(-1) with
                      | Some res -> sync_picker_cursor res
                      | None ->
                          let next_cur =
                            Update_nav.move_cursor_utf8 `Left ~text:cur_val
                              ~cursor:cur_pos
                          in
                          ( { m with nav = { m.nav with modal_edit_cursor = next_cur } }
                          , [] ))
                  | Keymap.Input.Right when editable && (not norm.mods.ctrl) && not norm.mods.alt -> (
                      match cycle_modal_picker ~delta:1 with
                      | Some res -> sync_picker_cursor res
                      | None ->
                          let next_cur =
                            Update_nav.move_cursor_utf8 `Right ~text:cur_val
                              ~cursor:cur_pos
                          in
                          ( { m with nav = { m.nav with modal_edit_cursor = next_cur } }
                          , [] ))
                  | Keymap.Input.Home when editable && (not norm.mods.ctrl) && not norm.mods.alt ->
                      ({ m with nav = { m.nav with modal_edit_cursor = 0 } }, [])
                  | Keymap.Input.End when editable && (not norm.mods.ctrl) && not norm.mods.alt ->
                      ( {
                          m with
                          nav =
                            {
                              m.nav with
                              modal_edit_cursor = String.length cur_val;
                            };
                        }
                      , [] )
                  | Keymap.Input.Char "a" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      ({ m with nav = { m.nav with modal_edit_cursor = 0 } }, [])
                  | Keymap.Input.Char "e" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      ( {
                          m with
                          nav =
                            {
                              m.nav with
                              modal_edit_cursor = String.length cur_val;
                            };
                        }
                      , [] )
                  | Keymap.Input.Char "p"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && (not norm.mods.shift)
                         && Nav.equal_inline_action_kind modal.kind
                              Nav.Skill_create_form -> (
                      match Rbac.decide m.auth_session Rbac.Admin_only with
                      | Rbac.Denied reason ->
                          ( Model.with_toast ~now ~level:Model.Toast_warning
                              (Rbac.deny_reason_say reason) m
                          , [] )
                      | Rbac.Allowed -> (
                          let set_modal_error err =
                            ( {
                                m with
                                runtime =
                                  {
                                    m.runtime with
                                    skill_editor_preview = Observed.absent;
                                  };
                                inline_modal =
                                  Some { modal with skill_preview_id = None; error = Some err };
                              }
                            , [] )
                          in
                          let source_id =
                            String.trim
                              (Model.modal_field_value ~key:"source_id" modal)
                          in
                          let package_id =
                            String.trim
                              (Model.modal_field_value ~key:"package_id" modal)
                          in
                          let kind_raw =
                            String.lowercase_ascii
                              (String.trim
                                 (Model.modal_field_value ~key:"kind" modal))
                          in
                          let source_text =
                            Model.modal_field_raw_value ~key:"source_text" modal
                          in
                          let kind_res =
                            match kind_raw with
                            | "instruction" -> Ok `Instruction
                            | "composition" ->
                                Error
                                  "Only 'instruction' skills are supported (composition skills are retired)"
                            | _ -> Error "Kind must be 'instruction'"
                          in
                          if String.equal source_id "" then
                            set_modal_error "source_id is required"
                          else if String.equal package_id "" then
                            set_modal_error "package_id is required"
                          else if String.equal (String.trim source_text) "" then
                            set_modal_error "source_text is required"
                          else
                            match kind_res with
                            | Error msg -> set_modal_error msg
                            | Ok kind ->
                                let preview_id, m = Model.next_modal_submission_id m in
                                let cleared =
                                  {
                                    m with
                                    runtime =
                                      {
                                        m.runtime with
                                        skill_editor_preview = Observed.absent;
                                      };
                                    inline_modal =
                                      Some { modal with skill_preview_id = Some preview_id; error = None };
                                  }
                                in
                                ( Model.with_toast ~now ~level:Model.Toast_info
                                    (Say.make ~ko:"스킬 미리보기 검증 중…"
                                       ~en:"Validating skill preview…")
                                    cleared
                                , [
                                    Cmd.Http_post
                                      {
                                        epoch = m.epoch;
                                        req =
                                          Cmd.Post_skill_editor_preview_new
                                            {
                                              preview_id;
                                              source_id;
                                              package_id;
                                              kind;
                                              source_text;
                                            };
                                      };
                                  ] )))
                  | Keymap.Input.Char "v"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && Nav.equal_inline_action_kind modal.kind
                              Nav.Board_new_post ->
                      Update_form_edit.start_board_upload ~now
                        ~notice:(Say.make ~ko:"클립보드 이미지 첨부 중…" ~en:"Attaching clipboard image…")
                        ~upload:(fun target -> Cmd.Paste_clipboard_image { epoch = m.epoch; target })
                        modal m
                  | Keymap.Input.Char "v"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && Option.is_some
                              (Discord_reply_store.target_of_form modal.kind) ->
                      Update_nav.attach_to_discord_reply ~now m modal
                        ~name:"clipboard.png"
                        ~upload:(fun target ->
                          Cmd.Paste_clipboard_image { epoch = m.epoch; target })
                  | Keymap.Input.Char "d"
                    when editable && norm.mods.ctrl && (not norm.mods.alt)
                         && Option.is_some
                              (Discord_reply_store.target_of_form modal.kind) ->
                      Update_nav.remove_from_discord_reply ~now m modal
                  | Keymap.Input.Char "u" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      apply_modal_edit
                        (Update_nav.kill_to_start ~text:cur_val ~cursor:cur_pos)
                  | Keymap.Input.Char "w" when editable && norm.mods.ctrl && not norm.mods.alt ->
                      apply_modal_edit
                        (Update_nav.kill_word_back ~text:cur_val ~cursor:cur_pos)
                  | Keymap.Input.Delete when editable ->
                      apply_modal_edit
                        (Update_nav.delete_at_cursor ~text:cur_val ~cursor:cur_pos)
                  | Keymap.Input.Tab when editable ->
                      let delta = if norm.mods.shift then -1 else 1 in
                      let next_modal = Model.modal_cycle_field ~delta modal in
                      let modal_edit_cursor =
                        String.length (Model.modal_active_field_value next_modal)
                      in
                      ( {
                          m with
                          inline_modal = Some next_modal;
                          nav = { m.nav with modal_edit_cursor };
                        }
                      , [] )
                  | Keymap.Input.Backspace when editable ->
                      apply_modal_edit
                        (Update_nav.backspace_at_cursor ~text:cur_val
                           ~cursor:cur_pos)
                  | Keymap.Input.Char s when editable && Update_key_text.is_printable_key norm ->
                      apply_modal_edit
                        (Update_nav.insert_at_cursor ~text:cur_val ~cursor:cur_pos
                           ~insert:s)
                  | Keymap.Input.Char "y"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && Update_key_text.is_printable_key norm ->
                      Update_actions.execute_action ~now m Keymap.Copy_selected
                  | Keymap.Input.Char "j"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && Update_key_text.is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.Down
                  | Keymap.Input.Char "k"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && Update_key_text.is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.Up
                  | Keymap.Input.Char "g"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && Update_key_text.is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.Home
                  | Keymap.Input.Char "G"
                    when (not editable)
                         && Nav.equal_inline_action_kind modal.kind Nav.Btw_query
                         && Update_key_text.is_printable_key norm ->
                      Update_nav_move.apply_move m Keymap.End
                  | Keymap.Input.Escape
                    when Nav.equal_inline_action_kind modal.kind
                           Nav.Skill_create_form ->
                      let cleared =
                        {
                          m with
                          runtime =
                            {
                              m.runtime with
                              skill_editor_preview = Observed.absent;
                            };
                        }
                      in
                      Update_actions.execute_action ~now cleared
                        Keymap.Pop_back_or_close
                  | Keymap.Input.Char _
                  | Keymap.Input.Enter
                  | Keymap.Input.Tab
                  | Keymap.Input.Backspace
                  | Keymap.Input.Escape
                  | Keymap.Input.Delete
                  | Keymap.Input.Insert
                  | Keymap.Input.Up
                  | Keymap.Input.Down
                  | Keymap.Input.Left
                  | Keymap.Input.Right
                  | Keymap.Input.Home
                  | Keymap.Input.End
                  | Keymap.Input.Page_up
                  | Keymap.Input.Page_down
                  | Keymap.Input.Function _ -> (
                      match
                        Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                          norm
                      with
                      | Some act -> Update_actions.execute_action ~now m act
                      | None -> (m, []))))
          | Some (Nav.Settings _) when Config_store.is_editing_field m.config -> (
              match norm.key with
              | Keymap.Input.Backspace ->
                  ( {
                      m with
                      config = Config_store.backspace_edit_buffer m.config;
                    }
                  , [] )
              | Keymap.Input.Delete ->
                  ( {
                      m with
                      config = Config_store.delete_edit_forward m.config;
                    }
                  , [] )
              | Keymap.Input.Left when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Left m.config;
                    }
                  , [] )
              | Keymap.Input.Right when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Right m.config;
                    }
                  , [] )
              | Keymap.Input.Home when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Home m.config;
                    }
                  , [] )
              | Keymap.Input.End when (not norm.mods.ctrl) && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `End m.config;
                    }
                  , [] )
              | Keymap.Input.Char "a" when norm.mods.ctrl && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `Home m.config;
                    }
                  , [] )
              | Keymap.Input.Char "e" when norm.mods.ctrl && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.move_edit_cursor `End m.config;
                    }
                  , [] )
              | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
                  ( {
                      m with
                      config = Config_store.kill_edit_line_start m.config;
                    }
                  , [] )
              | Keymap.Input.Char "w" when norm.mods.ctrl && not norm.mods.alt ->
                  ( { m with config = Config_store.kill_edit_word m.config }
                  , [] )
              | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
                  ( { m with config = Config_store.append_edit_char s m.config }
                  , [] )
              | Keymap.Input.Tab when (not norm.mods.ctrl) && not norm.mods.alt ->
                  Update_actions.execute_action ~now m
                    (Keymap.Cycle_focus_pane
                       (if norm.mods.shift then Keymap.Prev else Keymap.Next))
              | Keymap.Input.Left
              | Keymap.Input.Right
              | Keymap.Input.Up
              | Keymap.Input.Down
              | Keymap.Input.Home
              | Keymap.Input.End
              | Keymap.Input.Page_up
              | Keymap.Input.Page_down ->
                  (m, [])
              | Keymap.Input.Char _
              | Keymap.Input.Enter
              | Keymap.Input.Tab
              | Keymap.Input.Escape
              | Keymap.Input.Insert
              | Keymap.Input.Function _ -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act when Update_key_settings.settings_edit_allows_global_action act ->
                      Update_actions.execute_action ~now m act
                  | Some _ | None -> (m, [])))
          | Some (Nav.Settings _) -> (
              let m =
                if Keymap.Input.equal_key norm.key Keymap.Input.Escape then m
                else
                  { m with config = Config_store.disarm_discard_confirm m.config }
              in
              match Update_key_settings.dispatch_settings_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_key_settings.guard_settings_dirty_leave ~now m act
                  | None -> (m, [])))
          | Some Nav.Account -> (
              match Update_key_account.dispatch_account_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some Nav.Incidents -> (
              let is_clear_key =
                Update_key_text.is_printable_key norm
                && (Keymap.Input.equal_key norm.key (Keymap.Input.Char "c")
                   || Keymap.Input.equal_key norm.key (Keymap.Input.Char "D"))
              in
              let m =
                if is_clear_key then m
                else
                  {
                    m with
                    incidents = Incidents.disarm_clear_confirm m.incidents;
                  }
              in
              match Update_key_incidents.dispatch_incidents_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some (Nav.Queue_context _) -> (
              match Update_key_queue_context.dispatch_queue_context_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some Nav.Ask_answer -> (
              match Update_key_ask_answer.dispatch_ask_answer_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some Nav.Help -> (
              match Update_key_help.dispatch_help_overlay_key ~now m norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | Some (Nav.System_gate gate) -> (
              match Update_key_system_gate.dispatch_system_gate_key ~now m gate norm with
              | Some res -> res
              | None -> (
                  match
                    Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m)
                      norm
                  with
                  | Some act -> Update_actions.execute_action ~now m act
                  | None -> (m, [])))
          | None -> (
              (* Interactive Composer `/` & `@` popup navigation/completion *)
              let popup_handled =
                if not (Drafts.is_focused m.drafts) then None
                else
                  match Composer_popup.resolve m with
                  | Composer_popup.Composer_popup_none -> None
                  | Composer_popup.Composer_popup_slash { items; context; selected; _ }
                  | Composer_popup.Composer_popup_mention { items; context; selected; _ } -> (
                      let len = List.length items in
                      let select index =
                        Option.map
                          (fun (item : Composer_popup.candidate) ->
                            ({ m with drafts = Drafts.choose_popup ~context ~trigger:item.trigger m.drafts }, []))
                          (List.nth_opt items index)
                      in
                      let move delta ~wrap =
                        if len = 0 then None
                        else
                          match selected with
                          | None -> select (if delta < 0 then len - 1 else 0)
                          | Some index when wrap -> select ((index + delta + len) mod len)
                          | Some index -> select (Store_scroll.clamp_index len (index + delta))
                      in
                      let popup_home_end =
                        match context with
                        | Drafts.Slash_command _ ->
                            (* Inside an existing command, Home and End are caret keys. *)
                            let draft = Drafts.current_draft m.drafts in
                            draft.cursor = String.length draft.text
                        | Drafts.Slash_argument _ | Drafts.Mention _ -> true
                      in
                      if norm.mods.ctrl || norm.mods.alt then None
                      else
                        match norm.key with
                        | Keymap.Input.Up -> move (-1) ~wrap:true
                        | Keymap.Input.Down -> move 1 ~wrap:true
                        | Keymap.Input.Page_up -> move (-8) ~wrap:false
                        | Keymap.Input.Page_down -> move 8 ~wrap:false
                        | Keymap.Input.Home when popup_home_end && len > 0 -> select 0
                        | Keymap.Input.End when popup_home_end && len > 0 -> select (len - 1)
                        | Keymap.Input.Tab when norm.mods.shift -> move (-1) ~wrap:true
                        | Keymap.Input.Tab -> (
                            match selected with
                            | None -> Some (Update_action_steps.missing_composer_choice ~now m, [])
                            | Some index ->
                                Option.map
                                  (fun cand -> (Composer_popup.apply cand m, []))
                                  (List.nth_opt items index))
                        | Keymap.Input.Char _
                        | Keymap.Input.Enter
                        | Keymap.Input.Backspace
                        | Keymap.Input.Escape
                        | Keymap.Input.Delete
                        | Keymap.Input.Insert
                        | Keymap.Input.Home
                        | Keymap.Input.End
                        | Keymap.Input.Left
                        | Keymap.Input.Right
                        | Keymap.Input.Function _ ->
                            None)
              in
              match popup_handled with
              | Some res -> res
              | None ->
                  let pre_dispatch =
                    if Model.sidebar_has_focus m then None
                    else if Model.personal_memory_confirming m then
                      Some (Update_key_personal_memory.dispatch_personal_memory_reason_key ~now m norm)
                    else if
                      Model.is_keeper_config_active m
                      && not (Drafts.is_focused m.drafts)
                    then Update_key_keeper_config.dispatch_keeper_config_key ~now m norm
                    else if
                      Option.is_none (Model.active_inspector m)
                      && (not (Drafts.is_focused m.drafts))
                      && (not m.nav.filter_focused)
                      && Nav.equal_workspace m.nav.workspace Nav.Keepers
                      && Model.is_personal_keepers_mode m
                      && Rbac.is_allowed m.auth_session
                           Rbac.Manage_own_keeper
                    then Update_key_personal_keepers.dispatch_ma_personal_keepers_key ~now m norm
                    else if not (Drafts.is_focused m.drafts) then
                      (* Pillar 3: typing Korean while unfocused inside
                         Keepers > Chat (split focus or Focus Mode) auto-focuses
                         the composer and inserts the character instead of
                         letting Korean jamo replay trigger centered modals. *)
                      let keeper_chat_korean =
                        match Model.active_inspector m, norm.key with
                        | None, Keymap.Input.Char s
                          when Update_key_text.is_printable_key norm && Update_key_text.is_korean_char s
                               && Model.is_in_keeper_chat m
                               && not
                                    (Model.equal_breakpoint m.breakpoint
                                       Model.Micro) -> (
                            match Model.selected_keeper_name m with
                            | Some name ->
                                let drafts =
                                  m.drafts
                                  |> Drafts.set_active_keeper name
                                  |> Drafts.set_focus true
                                  |> Drafts.insert_text s
                                in
                                Some ({ m with drafts }, [])
                            | None -> None)
                        | ( ( Some _
                            | None )
                          , ( Keymap.Input.Char _
                            | Keymap.Input.Enter
                            | Keymap.Input.Tab
                            | Keymap.Input.Backspace
                            | Keymap.Input.Escape
                            | Keymap.Input.Delete
                            | Keymap.Input.Insert
                            | Keymap.Input.Up
                            | Keymap.Input.Down
                            | Keymap.Input.Left
                            | Keymap.Input.Right
                            | Keymap.Input.Home
                            | Keymap.Input.End
                            | Keymap.Input.Page_up
                            | Keymap.Input.Page_down
                            | Keymap.Input.Function _ ) ) ->
                            None
                      in
                      match keeper_chat_korean with
                      | Some _ as handled -> handled
                      | None -> (
                          let replayed = Keymap.replay_ime_event norm in
                          match Model.active_inspector m, replayed.key with
                          | None, Keymap.Input.Char "J"
                            when Update_key_text.is_printable_key replayed
                                 && Model.is_work_goal_zoomed m
                                 && Option.is_none
                                      (Model.fast_approval_strip_item m) -> (
                              match Work_store.selected_goal m.work with
                              | Some g
                                when Update_nav.goal_dive_measure_max_scroll
                                       ~goal_id:g.id m
                                     > 0 ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:1 ~goal_id:g.id m
                                    , [] )
                              | Some _ | None -> None)
                          | None, Keymap.Input.Char "K"
                            when Update_key_text.is_printable_key replayed
                                 && Model.is_work_goal_zoomed m -> (
                              match Work_store.selected_goal m.work with
                              | Some g
                                when Update_nav.goal_dive_measure_max_scroll
                                       ~goal_id:g.id m
                                     > 0 ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:(-1) ~goal_id:g.id m
                                    , [] )
                              | Some _ | None -> None)
                          | None, Keymap.Input.Down
                            when replayed.mods.shift && (not replayed.mods.ctrl)
                                 && (not replayed.mods.alt)
                                 && Model.is_work_goal_zoomed m -> (
                              match Work_store.selected_goal m.work with
                              | Some g ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:1 ~goal_id:g.id m
                                    , [] )
                              | None -> None)
                          | None, Keymap.Input.Up
                            when replayed.mods.shift && (not replayed.mods.ctrl)
                                 && (not replayed.mods.alt)
                                 && Model.is_work_goal_zoomed m -> (
                              match Work_store.selected_goal m.work with
                              | Some g ->
                                  Some
                                    ( Update_nav.scroll_goal_dive_measure
                                        ~delta:(-1) ~goal_id:g.id m
                                    , [] )
                              | None -> None)
                          | None, Keymap.Input.Char "M"
                            when Update_key_text.is_printable_key replayed
                                 && Nav.equal_workspace m.nav.workspace
                                      Nav.Knowledge
                                 && Nav.equal_knowledge_tab
                                      m.knowledge.active_tab
                                      Nav.Knowledge_artifacts
                                 && Option.is_some (Model.focused_artifact m) ->
                              Some
                                (Update_nav.open_overlay
                                   (Model.close_image_inspector m)
                                   (Nav.System_gate Nav.Media_viewer))
                          | None, Keymap.Input.Char "M"
                            when Update_key_text.is_printable_key replayed
                                 && Nav.equal_workspace m.nav.workspace
                                      Nav.Keepers
                                 && Nav.equal_keeper_tab
                                      m.fleet.keeper_dive_tab Nav.Keeper_chat -> (
                              let imgs =
                                match Update_nav.resolve_target_keeper m with
                                | Some keeper ->
                                    Chat_media.collect_chat_images ~model:m
                                      ~keeper
                                | None -> []
                              in
                              match imgs with
                              | [] ->
                                  Some
                                    ( Model.with_toast ~now
                                        ~level:Model.Toast_info
                                        (Say.make
                                           ~ko:"이 대화에 검사할 이미지가 없습니다"
                                           ~en:"No images in this conversation to inspect")
                                        m
                                    , [] )
                              | _ ->
                                  let m1 =
                                    Model.open_image_inspector
                                      ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now)
                                      ~images:imgs m
                                  in
                                  let m2, nav_cmds =
                                    Update_nav.open_overlay m1
                                      (Nav.System_gate Nav.Media_viewer)
                                  in
                                  let fetch_cmds =
                                    match
                                      Option.bind m2.image_inspector
                                        Model.current_inspected_image
                                    with
                                    | Some img ->
                                        [
                                          Cmd.Fetch_inspector_image
                                            {
                                              epoch = m2.epoch;
                                              url = img.media_path;
                                              format_png = true;
                                            };
                                        ]
                                    | None -> []
                                  in
                                  Some (m2, nav_cmds @ fetch_cmds))
                          | None, Keymap.Input.Char "M"
                            when Update_key_text.is_printable_key replayed
                                 && Nav.equal_workspace m.nav.workspace
                                      Nav.Knowledge
                                 && Nav.equal_knowledge_tab
                                      m.knowledge.active_tab
                                      Nav.Knowledge_board -> (
                              let board_imgs =
                                match Knowledge_board_store.board_detail_post m.knowledge with
                                | None -> []
                                | Some p ->
                                    let comment_atts =
                                      match Observed.to_option m.knowledge.active_thread with
                                      | Some (tp, cs) when String.equal tp.id p.id ->
                                          List.concat_map
                                            (fun (c : Wire_board.board_comment) ->
                                              c.attachments)
                                            cs
                                      | Some _ | None -> []
                                    in
                                    (p.attachments @ comment_atts)
                                    |> List.filter (fun (a : Wire_attachment.t) ->
                                           Wire_attachment.is_raster_image_mime
                                             a.mime_type)
                                    |> List.map
                                         Wire_fleet.retained_image_of_attachment
                              in
                              match board_imgs with
                              | [] ->
                                  Some
                                    ( Model.with_toast ~now
                                        ~level:Model.Toast_info
                                        (Say.make
                                           ~ko:"이 게시글에 검사할 이미지가 없습니다"
                                           ~en:"No images on this board post to inspect")
                                        m
                                    , [] )
                              | _ ->
                                  let m1 =
                                    Model.open_image_inspector
                                      ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now)
                                      ~images:board_imgs m
                                  in
                                  let m2, nav_cmds =
                                    Update_nav.open_overlay m1
                                      (Nav.System_gate Nav.Media_viewer)
                                  in
                                  let fetch_cmds =
                                    match
                                      Option.bind m2.image_inspector
                                        Model.current_inspected_image
                                    with
                                    | Some img ->
                                        [
                                          Cmd.Fetch_inspector_image
                                            {
                                              epoch = m2.epoch;
                                              url = img.media_path;
                                              format_png = true;
                                            };
                                        ]
                                    | None -> []
                                  in
                                  Some (m2, nav_cmds @ fetch_cmds))
                          | (Some _ | None), Keymap.Input.Char "D"
                            when Update_key_text.is_printable_key replayed
                                 && Model.is_memory_diff_pin_surface m ->
                              Some (Update_nav.pin_memory_diff_range m)
                          | ( ( Some _
                              | None )
                            , ( Keymap.Input.Char _
                              | Keymap.Input.Enter
                              | Keymap.Input.Tab
                              | Keymap.Input.Backspace
                              | Keymap.Input.Escape
                              | Keymap.Input.Delete
                              | Keymap.Input.Insert
                              | Keymap.Input.Up
                              | Keymap.Input.Down
                              | Keymap.Input.Left
                              | Keymap.Input.Right
                              | Keymap.Input.Home
                              | Keymap.Input.End
                              | Keymap.Input.Page_up
                              | Keymap.Input.Page_down
                              | Keymap.Input.Function _ ) ) ->
                              None)
                    else None
                  in
                  match pre_dispatch with
                  | Some res -> res
                  | None ->
                      let is_ctrl_x =
                        norm.mods.ctrl && (not norm.mods.alt)
                        && (not norm.mods.shift)
                        && Option.equal String.equal (Update_key_text.key_char_opt norm.key)
                             (Some "x")
                      in
                      let screen_context_intercept =
                        if
                          Drafts.is_focused m.drafts
                          || m.nav.filter_focused
                          || Model.sidebar_has_focus m
                          || Option.is_some m.nav.overlay
                        then None
                        else
                          let is_knowledge_doc_surface =
                            Option.is_none (Model.active_inspector m)
                            && Nav.equal_workspace m.nav.workspace Nav.Knowledge
                            &&
                            match m.knowledge.active_tab with
                            | Nav.Knowledge_wiki | Nav.Knowledge_artifacts ->
                                true
                            | Nav.Knowledge_board | Nav.Knowledge_memory | Nav.Knowledge_studio -> false
                          in
                          let is_ctrl_w =
                            norm.mods.ctrl && (not norm.mods.alt)
                            && (not norm.mods.shift)
                            && Option.equal String.equal (Update_key_text.key_char_opt norm.key)
                                 (Some "w")
                          in
                          if is_ctrl_w && is_knowledge_doc_surface then
                            Some Keymap.Close_doc_tab
                          else
                            let replayed = Keymap.replay_ime_event norm in
                            if not (Update_key_text.is_printable_key replayed) then None
                            else
                              let picker_listed =
                                Option.is_none (Model.active_inspector m)
                                && Nav.equal_workspace m.nav.workspace Nav.Infra
                                && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
                                && Option.is_some m.infra.code.name_picker
                              in
                              match Update_key_text.key_char_opt replayed.key with
                              | Some "(" when is_knowledge_doc_surface || Option.is_some (Update_action_reads.flow_pager_keeper m) ->
                                  Some (Keymap.Cycle_doc_tab Keymap.Prev)
                              | Some ")" when is_knowledge_doc_surface || Option.is_some (Update_action_reads.flow_pager_keeper m) ->
                                  Some (Keymap.Cycle_doc_tab Keymap.Next)
                              | Some "w" when is_knowledge_doc_surface ->
                                  Some Keymap.Close_doc_tab
                              | Some "q"
                                when Option.is_none (Model.active_inspector m)
                                     && Nav.equal_workspace m.nav.workspace Nav.Infra
                                     && Nav.equal_infra_tab m.infra.active_tab
                                          Nav.Infra_code ->
                                  Some Keymap.Ask_code_name
                              (* [o] opens nothing external in the Code view, so
                                 it asks for the open file's outline there. *)
                              | Some "o"
                                when Option.is_none (Model.active_inspector m)
                                     && Nav.equal_workspace m.nav.workspace Nav.Infra
                                     && Nav.equal_infra_tab m.infra.active_tab
                                          Nav.Infra_code ->
                                  Some Keymap.Ask_code_outline
                              (* d, h and r ask about the picked name only while
                                 the names are listed; otherwise they keep their
                                 meaning (r refreshes). *)
                              | Some "d" when picker_listed ->
                                  Some (Keymap.Ask_code_question `Definition)
                              | Some "h" when picker_listed ->
                                  Some (Keymap.Ask_code_question `Hover)
                              | Some "r" when picker_listed ->
                                  Some (Keymap.Ask_code_question `References)
                              | Some "s"
                              when Option.is_none (Model.active_inspector m)
                                   && ((Nav.equal_workspace m.nav.workspace
                                          Nav.Knowledge
                                        && Nav.equal_knowledge_tab
                                             m.knowledge.active_tab
                                             Nav.Knowledge_board)
                                      || (Nav.equal_workspace m.nav.workspace
                                            Nav.Infra
                                          && (Nav.equal_infra_tab
                                                m.infra.active_tab
                                                Nav.Infra_activity_logs
                                             || Nav.equal_infra_tab
                                                  m.infra.active_tab
                                                  Nav.Infra_code))) ->
                                Some Keymap.Cycle_signal_or_source
                            | Some "m"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Knowledge
                                   && Nav.equal_knowledge_tab
                                        m.knowledge.active_tab
                                        Nav.Knowledge_memory ->
                                Some Keymap.Toggle_memory_scope
                            | Some "Y"
                              when Option.is_none
                                     (Model.fast_approval_strip_item m)
                                   && Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Knowledge
                                   && Nav.equal_knowledge_tab
                                        m.knowledge.active_tab
                                        Nav.Knowledge_artifacts ->
                                Some Keymap.Copy_public_url
                            | Some "N"
                              when Model.is_artifact_dive_search_active m ->
                                Some Keymap.Search_prev_match
                            | Some "p"
                              when Option.is_none (Model.active_inspector m)
                                   && ((Nav.equal_workspace m.nav.workspace
                                          Nav.Knowledge
                                        && Nav.equal_knowledge_tab
                                             m.knowledge.active_tab
                                             Nav.Knowledge_board)
                                       || (Nav.equal_workspace m.nav.workspace
                                             Nav.Infra
                                          && (Nav.equal_infra_tab
                                                m.infra.active_tab
                                                Nav.Infra_sandboxes
                                             || Nav.equal_infra_tab
                                                  m.infra.active_tab
                                                  Nav.Infra_code))
                                       || (Nav.equal_workspace m.nav.workspace
                                             Nav.Runtime
                                          && Nav.equal_runtime_tab
                                               m.runtime.active_tab
                                               Nav.Runtime_addons_browser)
                                       || (Nav.equal_workspace m.nav.workspace
                                             Nav.Keepers
                                          && (m.nav.pane_index >= 1
                                             || Model.is_zoomed_active m)
                                          && Nav.equal_keeper_tab
                                               m.fleet.keeper_dive_tab
                                               Nav.Keeper_work_sandbox)) ->
                                Some Keymap.Probe_sandbox
                            | Some "g"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Work
                                   && Nav.equal_work_tab m.work.active_tab
                                        Nav.Work_tasks ->
                                Some Keymap.Link_task_goal
                            | Some "R"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Knowledge
                                   && Nav.equal_knowledge_tab
                                        m.knowledge.active_tab
                                        Nav.Knowledge_board ->
                                Some Keymap.Context_primary_action
                            | Some "t"
                              when Option.is_none (Model.active_inspector m)
                                   && Nav.equal_workspace m.nav.workspace
                                        Nav.Runtime
                                   && Nav.equal_runtime_tab m.runtime.active_tab
                                        Nav.Runtime_addons_browser ->
                                Some Keymap.Refresh_browser_tabs
                            | Some "W" when Model.is_keeper_lifecycle_surface m
                              ->
                                Some Keymap.Keeper_wake_or_online
                            | Some "D" when Model.is_keeper_lifecycle_surface m
                              ->
                                Some Keymap.Keeper_stop_armed
                            | Some _ | None -> None
                      in
                      if is_ctrl_x then
                        Update_actions.execute_action ~now m Keymap.Interrupt_turn
                      else
                        match screen_context_intercept with
                        | Some act -> Update_actions.execute_action ~now m act
                        | None ->
                        (* 3. Single-SSOT Keymap dispatch *)
                    let sidebar_action_gate :
                        Keymap.action -> [ `Allow | `Move_right | `Ignore ] =
                      function
                      | Keymap.Toggle_sidebar
                      | Keymap.Move _
                      | Keymap.Dive_selected
                      | Keymap.Pop_back_or_close
                      | Keymap.Cycle_focus_pane _
                      | Keymap.Switch_workspace _
                      | Keymap.Sub_tab _
                      | Keymap.Open_palette
                      | Keymap.Open_settings
                      | Keymap.Open_account
                      | Keymap.Open_incidents
                      | Keymap.Open_queue_context
                      | Keymap.Open_help
                      | Keymap.Open_keeper_switcher
                      | Keymap.Open_model_switcher
                      | Keymap.Teleport_blocked
                      | Keymap.Focus_composer
                      | Keymap.Focus_filter
                      | Keymap.Voice_ptt_toggle
                      | Keymap.Refresh
                      | Keymap.Toggle_tool_details
                      | Keymap.Toggle_thinking
                      | Keymap.Cycle_origin_mode
                      | Keymap.Interrupt_turn
                      | Keymap.Quit_app ->
                          `Allow
                      | Keymap.Account_login -> `Move_right
                      | Keymap.Fast_approve_top
                      | Keymap.Fast_deny_top
                      | Keymap.Confirm_selected
                      | Keymap.Ask_select_choice _
                      | Keymap.Composer_kill_word
                      | Keymap.Composer_newline
                      | Keymap.Submit_steer
                      | Keymap.Submit_followup
                      | Keymap.Toggle_expand
                      | Keymap.Create_new
                      | Keymap.Copy_selected
                      | Keymap.Open_external
                      | Keymap.Toggle_zoom
                      | Keymap.Cycle_memory_view
                      | Keymap.Toggle_memory_sort
                      | Keymap.Cycle_signal_or_source
                      | Keymap.Cycle_sort_or_speak
                      | Keymap.Cycle_hearth_or_overrule
                      | Keymap.Cycle_time_window
                      | Keymap.Cycle_view_mode
                      | Keymap.Context_primary_action
                      | Keymap.Draft_wardrobe_request
                      | Keymap.Toggle_artifact_share
                      | Keymap.Step_revision _
                      | Keymap.Reset_pane_sizes
                      | Keymap.Cycle_doc_tab _
                      | Keymap.Close_doc_tab
                      | Keymap.Step_context_item _
                      | Keymap.Find_or_show_facts
                      | Keymap.Toggle_unreported
                      | Keymap.Unbind_connector
                      | Keymap.Entity_approve_or_assign
                      | Keymap.Entity_reject_or_cancel
                      | Keymap.Edit_or_export
                      | Keymap.Configure_provider_key
                      | Keymap.Poll_account_login
                      | Keymap.Copy_hash
                      | Keymap.Dismiss_errors
                      | Keymap.Board_vote _
                      | Keymap.Toggle_memory_scope
                      | Keymap.Copy_public_url
                      | Keymap.Probe_sandbox
                      | Keymap.Ask_code_name
                      | Keymap.Ask_code_question _
                      | Keymap.Ask_code_outline
                      | Keymap.Refresh_browser_tabs
                      | Keymap.Open_memory_recovery
                      | Keymap.Open_personal_memory
                      | Keymap.Search_prev_match
                      | Keymap.Toggle_memory_chart
                      | Keymap.Open_external_editor
                      | Keymap.Delete_selected
                      | Keymap.Link_task_goal
                      | Keymap.Keeper_wake_or_online
                      | Keymap.Keeper_stop_armed ->
                          `Ignore
                    in
                    match Update_key_hotkeys.dispatch_keymap_on_screen m norm with
                    | Some act ->
                        if Model.sidebar_has_focus m then
                          match sidebar_action_gate act with
                          | `Allow -> Update_actions.execute_action ~now m act
                          | `Move_right -> Update_nav_move.apply_move m Keymap.Right
                          | `Ignore -> (m, [])
                        else Update_actions.execute_action ~now m act
                    | None ->
                        (* 4. Contextual workspace hotkeys & Composer raw editing keys *)
                        if Drafts.is_focused m.drafts then
                          match norm.key with
                          | Keymap.Input.Char "a"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_line `Start m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char "e"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor_line `End m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char "u"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              ( {
                                  m with
                                  drafts = Drafts.kill_line_start m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char "v"
                            when norm.mods.ctrl && not norm.mods.alt ->
                              let keeper =
                                Option.value (Update_nav.resolve_target_keeper m)
                                  ~default:(Drafts.target_keeper_key m.drafts)
                              in
                              let drafts =
                                m.drafts |> Drafts.set_active_keeper keeper
                                |> Drafts.inc_uploading ~keeper
                              in
                              ( Model.with_toast ~now ~level:Model.Toast_info
                                  (Say.make ~ko:"클립보드 이미지 읽는 중…"
                                     ~en:"Reading clipboard image…")
                                  { m with drafts }
                              , [
                                  Cmd.Paste_clipboard_image
                                    {
                                      epoch = m.epoch;
                                      target = Cmd.Upload_for_keeper keeper;
                                    };
                                ] )
                          | Keymap.Input.Backspace when norm.mods.alt ->
                              ({ m with drafts = Drafts.kill_word m.drafts }, [])
                          | Keymap.Input.Backspace ->
                              ({ m with drafts = Drafts.backspace m.drafts }, [])
                          | Keymap.Input.Delete ->
                              ( {
                                  m with
                                  drafts = Drafts.delete_forward m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Left
                            when norm.mods.ctrl || norm.mods.alt ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_word `Left m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Right
                            when norm.mods.ctrl || norm.mods.alt ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_word `Right m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Left ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `Left m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Right ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `Right m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Home ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `Home m.drafts;
                                }
                              , [] )
                          | Keymap.Input.End ->
                              ( {
                                  m with
                                  drafts = Drafts.move_cursor `End m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
                              ( {
                                  m with
                                  drafts = Drafts.insert_text s m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Up
                            when (not norm.mods.ctrl) && (not norm.mods.alt)
                                 && Drafts.current_draft_is_multiline m.drafts ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_vertical `Up m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Down
                            when (not norm.mods.ctrl) && (not norm.mods.alt)
                                 && Drafts.current_draft_is_multiline m.drafts ->
                              ( {
                                  m with
                                  drafts =
                                    Drafts.move_cursor_vertical `Down m.drafts;
                                }
                              , [] )
                          | Keymap.Input.Page_up
                            when (not norm.mods.ctrl) && not norm.mods.alt ->
                              Update_nav_move.apply_move m Keymap.Page_up
                          | Keymap.Input.Page_down
                            when (not norm.mods.ctrl) && not norm.mods.alt ->
                              Update_nav_move.apply_move m Keymap.Page_down
                          | Keymap.Input.Char _
                          | Keymap.Input.Enter
                          | Keymap.Input.Tab
                          | Keymap.Input.Escape
                          | Keymap.Input.Insert
                          | Keymap.Input.Up
                          | Keymap.Input.Down
                          | Keymap.Input.Page_up
                          | Keymap.Input.Page_down
                          | Keymap.Input.Function _ ->
                              (m, [])
                        else Update_key_hotkeys.dispatch_contextual_hotkey ~now m norm))
