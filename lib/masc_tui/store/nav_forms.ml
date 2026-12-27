open Masc_tui_core
open Masc_tui_protocol

let open_inline_modal (m : Model.t) kind =
  match Rbac_policy.decide_inline_action m.auth_session kind with
  | Rbac.Denied reason -> Nav_open.rbac_denied_nav m reason
  | Rbac.Allowed ->
  let modal = Modal_form.inline_modal_for kind in
  let modal =
    match kind with
    | Nav.Skill_edit_form { reference } | Nav.Skill_delete_confirm { reference } ->
        { modal with skill_target_at_open = Runtime_skills_store.skill_write_reference ~reference m.runtime }
    | Nav.Discord_reply_form _ ->
        { modal with fields = Discord_reply_draft.discord_reply_fields (Discord_reply_draft.discord_reply_attempt m kind) modal }
    | Nav.Ma_keeper_turn_form { keeper_id; _ } -> (
        match Personal_keepers_store.turn_retry_draft ~keeper_id m.personal_keepers with
        | None -> modal
        | Some value ->
            let fields =
              List.map
                (fun (field : Model.modal_form_field) ->
                  if String.equal field.key "ma_turn_message" then { field with value }
                  else field)
                modal.fields
            in
            { modal with fields })
    | Nav.Ma_provider_key_add_form ->
        let default_integration =
          Account_store.integrations_list m.account
          |> List.find_map (fun (it : Wire_account.person_integration) ->
                 if List.exists
                      (Wire_account.equal_connect_method Wire_account.Connect_key)
                      it.connect
                 then Some it.integration_id
                 else None)
          |> Option.value ~default:""
        in
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "ma_key_integration" then
                { f with value = default_integration }
              else f)
            modal.fields
        in
        { modal with fields }
    | Nav.Ma_provider_verify_form { provider_account_id; integration_id } ->
        let models =
          Account_check_form.to_choose (Account_store.offer_of ~integration_id m.account)
          |> Result.value ~default:[]
        in
        let offered = List.map (fun (entry : Wire_account.person_model) -> entry.model) models in
        let checked =
          Account_store.runtimes_for_account ~provider_account_id m.account
          |> List.find_map (fun (r : Wire_account.provider_runtime) ->
                 if List.mem r.model offered then Some r.model else None)
        in
        let model =
          match (checked, offered) with
          | Some model, _ | None, model :: _ -> model
          | None, [] -> ""
        in
        let fields = Account_check_form.fields ~models model in
        { modal with fields }
    | Nav.Ma_keeper_assign_form { keeper_id } ->
        let default_runtime =
          let current =
            Personal_keepers_store.keepers_list m.personal_keepers
            |> List.find_map (fun (k : Wire_personal_keepers.personal_keeper) ->
                   if String.equal k.keeper_id keeper_id then k.runtime_id
                   else None)
          in
          match current with
          | Some rt -> rt
          | None -> (
              match Account_store.all_runtimes m.account with
              | first :: _ -> first.runtime_id
              | [] -> "")
        in
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              if String.equal f.key "ma_runtime_id" then
                { f with value = default_runtime }
              else f)
            modal.fields
        in
        { modal with fields }
    | Nav.Ma_provider_login_form
    | Nav.Ma_provider_key_replace_form _
    | Nav.Ma_provider_key_remove_confirm _
    | Nav.Keeper_group_create_form
    | Nav.Ma_keeper_create_form
    | Nav.Btw_query
    | Nav.Gate_reject _
    | Nav.Verification_reject _
    | Nav.Harness_overrule _
    | Nav.Task_cancel _
    | Nav.Goal_drop _
    | Nav.Goal_measure_form _
    | Nav.Schedule_form
    | Nav.Connector_form
    | Nav.Repo_add_form
    | Nav.Board_new_post
    | Nav.Board_goal_proposal
    | Nav.Goal_confirm _
    | Nav.Memory_act_form
    | Nav.Wiki_edit_form
    | Nav.Board_comment _
    | Nav.Github_token_form _
    | Nav.Code_finder_form
    | Nav.Code_search_form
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
    | Nav.Setup_login_input_form _
    | Nav.Keeper_control_confirm _
    | Nav.Keeper_clear_form _
    | Nav.Keeper_operator_note_form _
    | Nav.Tool_execute_form _
    | Nav.Skill_create_form
    | Nav.Prompt_override_form _
    | Nav.Preset_create_form
    | Nav.Addon_decl_form _
    | Nav.Addon_act_form _
    | Nav.Browser_interact_form _ ->
        modal
  in
  let modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal) in
  let return_overlay =
    if Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account) then
      Some Nav.Account
    else None
  in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action kind);
      return_overlay;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      dialog_scroll_offset = 0;
      modal_edit_cursor;
    }
  in
  let drafts =
    let drafts = Drafts.set_focus false m.drafts in
    if Nav.equal_inline_action_kind kind Nav.Btw_query then
      match drafts.btw with
      | Drafts.Btw_answered _ | Drafts.Btw_failed _ -> Drafts.clear_btw drafts
      | Drafts.Btw_idle | Drafts.Btw_sending _ | Drafts.Btw_streaming _ -> drafts
    else Nav_sidebar.clear_btw_if_leaving m drafts
  in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  let discord_replies =
    match Discord_reply_draft.discord_reply_form m kind with
    | Some (target, workspace) ->
        Discord_reply_store.open_form ~epoch:m.epoch ~workspace target
          m.discord_replies
    | None -> m.discord_replies
  in
  ( { m with
      nav
    ; drafts
    ; config
    ; discord_replies
    ; inline_modal = Some modal
    ; ask_modal
    }
  , [] )

let open_ask_modal ?preselect_choice_1based (m : Model.t)
    (ask : Wire_approvals.ask_row) =
  match Rbac_policy.decide_overlay m.auth_session Nav.Ask_answer with
  | Rbac.Denied reason -> Nav_open.rbac_denied_nav m reason
  | Rbac.Allowed ->
  let modal = Ask_modal_draft.ask_modal_for ?preselect_choice_1based ask in
  let nav =
    {
      m.nav with
      overlay = Some Nav.Ask_answer;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  ({ m with nav; drafts; config; inline_modal = None; ask_modal = Some modal }, [])

let open_harness_overrule_for_context ~verdict ~now (m : Model.t) =
  if
    Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline
    && m.nav.pane_index = 1
    && Pane_layout.work_pipeline_has_linked_card m
    && not (Pane_layout.work_pipeline_verifs_visible m)
  then
    ( Model.with_toast ~now ~level:Model.Toast_warning
        (Work_scroll_limits.hidden_verif_toast_msg m)
        m
    , [] )
  else
  let valid_hash_of (v : Wire_verification.harness_verdict_row) =
    if Wire_verification.is_valid_notes_hash v.notes_hash then Some v.notes_hash
    else None
  in
  let find_hash_for_task_ids task_ids =
    if task_ids = [] then None
    else
      List.find_map
        (fun (hv : Wire_verification.harness_verdict_row) ->
          if List.exists (String.equal hv.task_id) task_ids then
            valid_hash_of hv
          else None)
        (Work_store.harness_verdicts_list m.work)
  in
  let resolved_hash =
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector req_id) -> (
        match
          List.find_opt
            (fun (v : Wire_verification.verification_request) ->
              String.equal v.request_id req_id)
            (Work_store.verifications_list m.work)
        with
        | Some v -> find_hash_for_task_ids [ v.task_id ]
        | None -> None)
    | Some
        ( Nav.Tool_inspector _
        | Nav.Skill_inspector _
        | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
        None
    | None -> (
        match m.nav.workspace, m.work.active_tab with
        | Nav.Work, Nav.Work_harness -> (
            match Work_store.selected_harness_verdict m.work with
            | Some hv -> valid_hash_of hv
            | None -> None)
        | Nav.Work, Nav.Work_pipeline ->
            if Pane_layout.is_work_goal_zoomed m then (
              match Work_store.selected_goal m.work with
              | None -> None
              | Some g -> (
                  let goal_id = g.id in
                  let preferred_ids =
                    if m.nav.pane_index = 1 then
                      match
                        Work_store.selected_goal_dive_verification ~goal_id
                          m.work
                      with
                      | Some v -> [ v.task_id ]
                      | None -> []
                    else
                      match
                        Work_store.selected_goal_dive_task ~goal_id m.work
                      with
                      | Some tk -> [ tk.id ]
                      | None -> []
                  in
                  match find_hash_for_task_ids preferred_ids with
                  | Some _ as hit -> hit
                  | None ->
                      let tids =
                        Work_store.goal_linked_tasks ~goal_id m.work
                        |> List.map (fun (tk : Wire_tasks.task) -> tk.id)
                      in
                      find_hash_for_task_ids tids))
            else if m.nav.pane_index = 1 && Pane_layout.work_pipeline_verifs_visible m
            then
              match Work_store.selected_verification m.work with
              | Some v -> find_hash_for_task_ids [ v.task_id ]
              | None -> None
            else (
              match Work_store.selected_goal m.work with
              | Some g ->
                  let tids =
                    Work_store.goal_linked_tasks ~goal_id:g.id m.work
                    |> List.map (fun (tk : Wire_tasks.task) -> tk.id)
                  in
                  find_hash_for_task_ids tids
              | None -> None)
        | Nav.Work, Nav.Work_tasks -> (
            match Work_store.selected_task m.work with
            | Some tk -> find_hash_for_task_ids [ tk.id ]
            | None -> None)
        | ( Nav.Work
          , ( Nav.Work_schedules
            | Nav.Work_inbox
            | Nav.Work_candle_scorecard ) )
        | ( ( Nav.Pulse
            | Nav.Knowledge
            | Nav.Keepers
            | Nav.Runtime
            | Nav.Infra )
          , _ ) ->
            None)
  in
  match resolved_hash with
  | Some seed_hash ->
      let modal0 = Modal_form.inline_modal_for (Nav.Harness_overrule seed_hash) in
      let fields =
        List.map
          (fun (f : Model.modal_form_field) ->
            if String.equal f.key "verdict"
            then
              {
                f with
                value = Wire_verification.harness_verdict_decision_to_string verdict;
              }
            else f)
          modal0.fields
      in
      let modal = { modal0 with fields } in
      let nav =
        {
          m.nav with
          overlay = Some (Nav.Inline_action (Nav.Harness_overrule seed_hash));
          return_overlay = None;
          filter_focused = false;
          sidebar_focused = false;
          sidebar_open = Nav_sidebar.close_drawer_if_floating m;
          modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
        }
      in
      let drafts =
        m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m
      in
      let config = Config_store.cancel_edit_field m.config in
      let ask_modal =
        if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
      in
      ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])
  | None ->
      let msg =
        match m.work.harness_health with
        | Observed.Value _ ->
            Say.make
              ~ko:
                "이 항목에 연결된 유효한 64-hex 하네스 판정(notes_hash)이 없습니다"
              ~en:
                "No valid 64-hex harness verdict (notes_hash) is linked to this item"
        | Observed.Loading _
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ->
            Say.make
              ~ko:
                "하네스 판정 데이터가 없어 재정의할 수 없습니다 (Work > 하네스 탭 확인)"
              ~en:
                "No harness verdict loaded to overrule (open Work > Harness first)"
      in
      (Model.with_toast ~now ~level:Model.Toast_warning msg m, [])

let open_schedule_form_populated (m : Model.t) =
  match Rbac_policy.decide_inline_action m.auth_session Nav.Schedule_form with
  | Rbac.Denied reason -> Nav_open.rbac_denied_nav m reason
  | Rbac.Allowed ->
  let modal0 = Modal_form.inline_modal_for Nav.Schedule_form in
  let keeper_default = Option.value (Model.target_keeper m) ~default:"" in
  let fields =
    List.map
      (fun (f : Model.modal_form_field) ->
        if String.equal f.key "keeper" then { f with value = keeper_default }
        else f)
      modal0.fields
  in
  let active_field =
    if String.equal (String.trim keeper_default) "" then 0 else 2
  in
  let modal = { modal0 with fields; active_field } in
  let nav =
    {
      m.nav with
      overlay = Some (Nav.Inline_action Nav.Schedule_form);
      return_overlay = None;
      filter_focused = false;
      sidebar_focused = false;
      sidebar_open = Nav_sidebar.close_drawer_if_floating m;
      modal_edit_cursor = String.length (Modal_form.modal_active_field_value modal);
    }
  in
  let drafts = m.drafts |> Drafts.set_focus false |> Nav_sidebar.clear_btw_if_leaving m in
  let config = Config_store.cancel_edit_field m.config in
  let ask_modal =
    if Pane_layout.has_preserved_ask_return nav then m.ask_modal else None
  in
  ({ m with nav; drafts; config; inline_modal = Some modal; ask_modal }, [])
