open Masc_tui_core

let close_setup_login_input ~login_id (m : Model.t) =
  let form = Nav.Setup_login_input_form { login_id } in
  let target = Some (Nav.Inline_action form) in
  let nav =
    if Option.equal Nav.equal_overlay m.nav.overlay target then
      { m.nav with overlay = m.nav.return_overlay; return_overlay = None }
    else if Option.equal Nav.equal_overlay m.nav.return_overlay target then
      { m.nav with return_overlay = None }
    else m.nav
  in
  let inline_modal =
    match m.inline_modal with
    | Some modal when Nav.equal_inline_action_kind modal.kind form -> None
    | (Some _ | None) as modal -> modal
  in
  if nav == m.nav && inline_modal == m.inline_modal then m
  else { m with nav; inline_modal }

let auth_recheck_cooldown_s = 5.0

let purge_disallowed_state ~(session : Rbac.auth_session) (m : Model.t) :
    Model.t =
  let m, keep_setup_login =
    match m.runtime.setup_login with
    | Some { login_id; _ }
      when Rbac_policy.can_fetch_get session (Cmd.Get_setup_login_status { login_id }) ->
        m, true
    | Some { login_id; _ } -> close_setup_login_input ~login_id m, false
    | None -> m, false
  in
  let can_answer_ask =
    match m.ask_modal with
    | Some modal ->
        Rbac.is_allowed session (Rbac_policy.route_access_of_ask_modal modal)
    (* The study sheet uses Ask_answer without a Keeper answer draft. *)
    | None -> Rbac.can_admin session
  in
  let can_access_overlay overlay =
    if Nav.equal_overlay overlay Nav.Ask_answer then can_answer_ask
    else Rbac_policy.can_access_overlay session overlay
  in
  let overlay =
    match m.nav.overlay with
    | Some ov when not (can_access_overlay ov) -> None
    | Some _ | None -> m.nav.overlay
  in
  let return_overlay =
    match m.nav.return_overlay with
    | Some ov when not (can_access_overlay ov) -> None
    | Some _ | None -> m.nav.return_overlay
  in
  let inspector, inspector_return =
    match m.nav.inspector with
    | Some insp -> (
        match Rbac_policy.decide_inspector session insp with
        | Rbac.Allowed -> (m.nav.inspector, m.nav.inspector_return)
        | Rbac.Denied _ -> (None, None))
    | None -> (None, m.nav.inspector_return)
  in
  let nav =
    {
      m.nav with
      overlay;
      return_overlay;
      inspector;
      inspector_return;
      filter_focused =
        if Option.is_some overlay then false else m.nav.filter_focused;
    }
  in
  let inline_modal =
    match m.inline_modal with
    | Some modal
      when not (Rbac_policy.can_access_inline_action session modal.kind) ->
        None
    | Some _ | None -> m.inline_modal
  in
  let ask_modal = if can_answer_ask then m.ask_modal else None in
  let config =
    let preferences =
      if Rbac.is_allowed session Rbac.Workspace_read then
        m.config.preferences
      else Observed.unreported
    in
    if Rbac.can_admin session then { m.config with preferences }
    else
      {
        Config_store.empty with
        active_tab = m.config.active_tab;
        preferences;
        saved_board_sort = m.config.saved_board_sort;
        live_theme_fallback = m.config.live_theme_fallback;
        live_lang_fallback = m.config.live_lang_fallback;
      }
  in
  let infra =
    let allow_admin = Rbac.can_admin session in
    let allow_read = Rbac.is_allowed session Rbac.Workspace_read in
    if not allow_read then
      { Infra_store.empty with active_tab = m.infra.active_tab;
        lsp_generation = m.infra.lsp_generation;
        search_generation = m.infra.search_generation }
    else
      let infra =
        if Rbac.is_allowed session Rbac.Infra_operator_read then m.infra
        else
          Infra_store.forget_logs { m.infra with sandboxes = Observed.unreported }
      in
      if allow_admin then infra
      else Infra_store.clear_lsp { infra with repo_activity = None }
  in
  let runtime =
    (* Old observations and read reservations belong to the old identity
       and grants. A reply in the old epoch will no longer settle them. *)
    let empty = Runtime_state.empty in
    (* Keep only the addresses, phase and input digest across credential
       checks. The stored identity survives a failed or interrupted probe.
       A change of owner or workspace calls [forget_owner] before bootstrap. *)
    let addon_pending_actions =
      match m.chat_origin, session with
      | Some (prev, _), Rbac.Signed_in _
        when not (Rbac.session_identity_changed ~prev ~next:session)
             && Rbac.is_allowed session Rbac.Workspace_write -> m.runtime.addon_pending_actions
      | Some _, (Rbac.Probing_health | Rbac.Probing_identity _ | Rbac.Auth_unavailable _) ->
          m.runtime.addon_pending_actions
      | Some _, (Rbac.Signed_in _ | Rbac.Signed_out _) | None, _ -> [] in
    let r1 =
      if Rbac.can_admin session then
        {
          m.runtime with
          setup_inventory = Observed.unreported;
          async_requests_auth_denied = false;
        }
      else
        {
          m.runtime with
          exact_lane_runs = Observed.unreported;
          exact_run_detail = Observed.unreported;
          patchbay_runs = Observed.unreported;
          models = Models_store.empty;
          setup_inventory = Observed.unreported;
          runtime_metrics = Observed.unreported;
          (* The operator's account usage is an admin read. *)
          usage_windows = Observed.unreported;
          async_requests = Observed.unreported;
          async_requests_auth_denied = false;
          lane_addon_asks = Observed.unreported;
          study_session = Study_session.empty;
          addon_last_action_receipt = Observed.unreported;
          browser_last_receipt = Observed.unreported;
        }
    in
    let r2 =
      if Rbac.is_allowed session Rbac.Workspace_read then
        { r1 with presets_auth_denied = false }
      else
        {
          r1 with
          presets_listing = Observed.unreported;
          patchbay_runs = Observed.unreported;
          reliability_scorecard = Observed.unreported;
          presets_auth_denied = false;
          preset_detail = Observed.unreported;
          preset_restore = None;
          addon_declaration_doc = Observed.unreported;
          addon_slice = Observed.unreported;
          browser_scene = Observed.unreported;
          browser_screenshot = Observed.unreported;
        }
    in
    let r2 =
      { r2 with
        (* A new administrator cannot reuse the previous account's
           loaded document, permissions or archive receipt. *)
        skills = empty.skills;
        skill_editor_sources = Observed.unreported;
        skill_editor_sources_absent = false;
        skill_editor_sources_auth_denied = false;
        skill_editor_loaded = Observed.unreported;
        skill_editor_preview = Observed.unreported;
        last_skill_write = None;
        lane_addons = empty.lane_addons; lane_addon_asks = empty.lane_addon_asks;
        addon_view = empty.addon_view; addon_history = empty.addon_history;
        current_cursor = None; history_cursor = None;
        addon_detail = None; addon_package_catalog = empty.addon_package_catalog;
        addon_package_preview = empty.addon_package_preview;
        addon_last_action_receipt = empty.addon_last_action_receipt;
        addon_pending_actions; addon_action_visit = None; addon_operator_preview = None;
        addon_slice = empty.addon_slice; addon_declaration_doc = empty.addon_declaration_doc;
        pending_addon_decl_path = None; addon_selected_index = 0; addon_scroll_offset = 0;
        browser_lane = empty.browser_lane; browser_tabs = empty.browser_tabs;
        pending_tab_reads = empty.pending_tab_reads;
        browser_scene = empty.browser_scene; browser_screenshot = empty.browser_screenshot;
        browser_last_receipt = empty.browser_last_receipt;
        tools_dashboard = empty.tools_dashboard; tool_usage = empty.tool_usage
      ; tool_quality = empty.tool_quality; tool_quality_absent = empty.tool_quality_absent
      ; gate_tool_events = empty.gate_tool_events; gate_tool_events_absent = empty.gate_tool_events_absent
      ; keeper_waiting_inventory = empty.keeper_waiting_inventory
      ; keeper_waiting_inventory_absent_keepers = empty.keeper_waiting_inventory_absent_keepers
      ; mcp_tools_list = empty.mcp_tools_list; mcp_call_result = empty.mcp_call_result }
    in
    if keep_setup_login then r2
    else
      Runtime_accounts_store.forget_setup_login r2
  in
  let keeper_changes =
    if Rbac.is_allowed session Rbac.Workspace_read then m.keeper_changes
    else Keeper_changes_store.leave_old_epoch m.keeper_changes
  in
  let keeper_context =
    let kc0 =
      if Rbac.is_allowed session Rbac.Workspace_read then m.keeper_context
      else Keeper_context_store.clear_causal_waterfalls m.keeper_context
    in
    if Rbac.can_admin session then kc0
    else
      let scrub_ks (ks : Keeper_context_store.keeper_state) =
        {
          ks with
          causal_waterfall = Observed.unreported;
          causal_waterfall_generation = ks.causal_waterfall_generation + 1;
          causal_waterfall_auth_denied = false;
          causal_waterfall_scroll_offset = 0;
          pinned_causal_turn_ref = None;
          provider_input = Observed.unreported;
          part_content = Observed.unreported;
          call_evidence = Observed.unreported;
          next_request = Observed.unreported;
          next_request_absent = false;
          prompt_captures = Observed.unreported;
          prompt_captures_absent = false;
          prompt_capture_auth_denied = false;
          prompt_capture = Observed.unreported;
          absent_prompt_capture_ref = None;
          compare_turn_ref = None;
          prompt_diff = Observed.unreported;
          absent_prompt_diff_pair = None;
          checkpoints = Observed.unreported;
          last_purge_preview = None;
          tool_calls = Observed.unreported;
          tool_result = Observed.unreported;
          tool_results = Keeper_context_store.String_map.empty;
          tool_result_cache_order = [];
          tool_result_inflight = Keeper_context_store.String_set.empty;
          github_identity = Observed.unreported;
          oauth_pending_login = None;
          oauth_attempt_status = None;
        }
      in
      {
        kc0 with
        by_keeper =
          Keeper_context_store.String_map.map scrub_ks kc0.by_keeper;
      }
  in
  let knowledge =
    let k1 =
      if Rbac.can_admin session then m.knowledge
      else
        {
          (Knowledge_documents_store.clear_pending_wiki_edit m.knowledge) with
          wiki_edit_base = None;
          keeper_memory_facts = Knowledge_state.String_map.empty;
          keeper_memory_activity = Knowledge_state.String_map.empty;
          keeper_memory_journal = Observed.unreported;
          artifact_checks = Observed.unreported;
        }
    in
    let k2 =
      if Rbac.is_allowed session Rbac.Member_read then k1
      else
        {
          (Knowledge_documents_store.clear_artifact_doc_tabs k1) with
          active_artifact_detail = Observed.unreported;
          active_artifact_detail_target = None;
          pending_artifact_revision = None;
        }
    in
    let k2 =
      if Rbac.is_allowed session Rbac.Artifact_catalog_read then k2
      else { k2 with artifacts = Observed.unreported }
    in
    if Rbac.is_allowed session Rbac.Workspace_read then k2
    else
      {
        k2 with
        workspace_memory_ledger = Observed.unreported;
        workspace_memory_context = Observed.unreported;
      }
  in
  let work =
    if Rbac.can_admin session then m.work
    else
      {
        m.work with
        verification_evidence = Observed.unreported;
        verification_evidence_target = None;
        verification_evidence_auth_denied = false;
        late_approval_attempts = Observed.unreported;
        late_approval_auth_denied = false;
      }
  in
  let account =
    let a0 =
      m.account
      |> Account_store.close_token_editor
      |> Account_store.disarm_clear_token
    in
    if Rbac.is_allowed session Rbac.Manage_own_provider then a0
    else Account_store.purge_own_provider_data a0
  in
  let personal_keepers =
    if Rbac.is_allowed session Rbac.Manage_own_keeper then
      m.personal_keepers
    else Personal_keepers_store.purge m.personal_keepers
  in
  let global_search =
    if Rbac.is_allowed session Rbac.Workspace_read then m.global_search
    else Global_search_store.reset m.global_search
  in
  let next =
    {
      m with
      nav;
      inline_modal;
      direct_attempt =
        (if Rbac_policy.can_access_inline_action session Nav.Board_new_post
         then m.direct_attempt else None);
      ask_modal;
      config;
      infra;
      runtime;
      keeper_changes;
      keeper_context;
      knowledge;
      work;
      account;
      personal_keepers;
      global_search;
    }
  in
  if Rbac.can_admin session then next
  else Armed_actions.disarm_keeper_stop next

let clear_auth_gate_overlay = function
  | Some (Nav.System_gate Nav.Auth_gate) -> None
  | Some
      ( Nav.System_gate
          (Nav.Micro_viewport | Nav.Server_offline | Nav.Media_viewer)
      | Nav.Palette
      | Nav.Account
      | Nav.Settings _
      | Nav.Incidents
      | Nav.Queue_context _
      | Nav.Inline_action _
      | Nav.Ask_answer
      | Nav.Help ) as ov ->
      ov
  | None -> None

let forget_owner (m : Model.t) =
  (* Request numbers and outstanding voice cancellations belong to the
     process, even after all messages for the departing identity are gone. *)
  let previous = m.drafts in
  let drafts =
    { Drafts.empty with
      next_request_seq = previous.next_request_seq;
      voice_caps = previous.voice_caps;
      voice_cancels_unanswered = previous.voice_cancels_unanswered }
  in
  let drafts, commands =
    if Drafts.is_voice_active previous then
      Drafts.voice_cancel drafts, [ Cmd.Voice_cmd Cmd.Cancel_ptt ]
    else drafts, []
  in
  let runtime = { m.runtime with addon_pending_actions = []; addon_action_visit = None;
                     addon_last_action_receipt = Observed.unreported; addon_operator_preview = None } in
  { m with drafts; chat_origin = None; held_verification_reason = None; runtime }, commands

let purge_session_scoped_state (m : Model.t) : Model.t =
  let viewer = Some (Nav.System_gate Nav.Media_viewer) in
  let is_viewer = Option.equal Nav.equal_overlay viewer in
  let nav =
    if is_viewer m.nav.overlay then { m.nav with overlay = None; return_overlay = None }
    else if is_viewer m.nav.return_overlay then { m.nav with return_overlay = None }
    else m.nav
  in
  let m = { m with nav; image_inspector = None } in
  (* A draft belongs to the person who opened it, including when both
     people are admins. Replies from the old epoch can no longer settle
     a submitted form. A recheck of the same identity skips this purge. *)
  let m =
    match m.inline_modal with
    | None -> m
    | Some modal ->
        let matches = Option.equal Nav.equal_overlay (Some (Nav.Inline_action modal.kind)) in
        let nav =
          if matches m.nav.overlay then
            { m.nav with overlay = None; return_overlay = None; modal_edit_cursor = 0 }
          else if matches m.nav.return_overlay then
            { m.nav with return_overlay = None; modal_edit_cursor = 0 }
          else m.nav
        in
        { m with nav; inline_modal = None }
  in
  let fleet =
    {
      Fleet_state.empty with
      fleet_mode = m.fleet.fleet_mode;
      chat_origin_mode = m.fleet.chat_origin_mode;
      chat_tools_mode = m.fleet.chat_tools_mode;
      chat_thinking_mode = m.fleet.chat_thinking_mode;
      chat_turn_details_expanded = m.fleet.chat_turn_details_expanded;
      keeper_dive_tab = m.fleet.keeper_dive_tab;
    }
  in
  let work =
    {
      Work_store.empty with
      active_tab = m.work.active_tab;
      inbox_subview = m.work.inbox_subview;
      verification_dive_tab = m.work.verification_dive_tab;
    }
  in
  let knowledge =
    {
      Knowledge_state.empty with
      active_tab = m.knowledge.active_tab;
      board_signal_only = m.knowledge.board_signal_only;
      board_sort_by = m.knowledge.board_sort_by;
    }
  in
  let account =
    Account_store.purge_own_provider_data
      (Account_store.close_token_editor m.account)
  in
  let personal_keepers = Personal_keepers_store.purge m.personal_keepers in
  {
    m with
    direct_attempt = None;
    held_verification_reason = None;
    fleet;
    work;
    knowledge;
    account;
    personal_keepers;
    global_search = Global_search_store.reset m.global_search;
    keeper_context = Keeper_context_store.clear_causal_waterfalls m.keeper_context;
    infra = Infra_store.clear_lsp { m.infra with repo_activity = None };
    ask_drafts = Model.Ask_draft_map.empty;
    (* The next person may hold the same permission, and the address, the code
       and the output are of the login that the last one started. *)
    runtime =
      {
        (Runtime_accounts_store.forget_setup_login m.runtime) with
        reliability_scorecard = Observed.unreported;
      };
  }

let apply_runtime_token_swap ~now ~(token : string option) (m : Model.t) =
  let m, stop = forget_owner m in
  let next_epoch = Epoch.next m.epoch in
  let account =
    let a0 =
      match token with
      | Some _ -> Account_store.mark_token_runtime_set m.account
      | None -> Account_store.mark_token_runtime_cleared m.account
    in
    Account_store.purge_own_provider_data a0
  in
  let server_identity =
    {
      m.server_identity with
      workspace = None;
      observer_instance_id = None;
      mismatch_state = Model.Mismatch_none;
    }
  in
  let toast_msg =
    match token with
    | Some _ ->
        Say.make ~ko:"토큰 적용됨 · 세션 재확인 중"
          ~en:"Token applied · re-checking session"
    | None ->
        Say.make ~ko:"토큰 해제됨 · 세션 재확인 중"
          ~en:"Token cleared · re-checking session"
  in
  let next =
    {
      m with
      epoch = next_epoch;
      auth_session = Rbac.Probing_health;
      last_auth_recheck_mono = None;
      server_starting = None;
      server_identity;
      account;
      personal_keepers = Personal_keepers_store.purge m.personal_keepers;
      infra = Infra_store.forget_log_cursor m.infra;
    }
    |> purge_session_scoped_state
    |> purge_disallowed_state ~session:Rbac.Probing_health
    |> Model.mark_all_domains_stale
    |> Model.with_toast ~now ~level:Model.Toast_info toast_msg
  in
  let cmds =
    [
      Cmd.Set_bearer_token token;
      Cmd.Update_workspace_guard { instance_id = None; workspace_sha256 = None };
      Cmd.Sync_streams { epoch = next_epoch; streams = [] };
      Cmd.Http_get { epoch = next_epoch; req = Cmd.Get_health };
    ]
  in
  (next, stop @ cmds)

let revert_runtime_token_to_default ~now (m : Model.t) =
  let m, stop = forget_owner m in
  let next_epoch = Epoch.next m.epoch in
  let account =
    m.account
    |> Account_store.mark_token_startup_default
    |> Account_store.purge_own_provider_data
  in
  let server_identity =
    {
      m.server_identity with
      workspace = None;
      observer_instance_id = None;
      mismatch_state = Model.Mismatch_none;
    }
  in
  let toast_msg =
    Say.make ~ko:"기본 파일/환경 토큰 복원됨 · 세션 재확인 중"
      ~en:"Reverted to file/env token · re-checking session"
  in
  let next =
    {
      m with
      epoch = next_epoch;
      auth_session = Rbac.Probing_health;
      last_auth_recheck_mono = None;
      server_starting = None;
      server_identity;
      account;
      personal_keepers = Personal_keepers_store.purge m.personal_keepers;
      infra = Infra_store.forget_log_cursor m.infra;
    }
    |> purge_session_scoped_state
    |> purge_disallowed_state ~session:Rbac.Probing_health
    |> Model.mark_all_domains_stale
    |> Model.with_toast ~now ~level:Model.Toast_info toast_msg
  in
  let cmds =
    [
      Cmd.Reset_bearer_token_to_default;
      Cmd.Update_workspace_guard { instance_id = None; workspace_sha256 = None };
      Cmd.Sync_streams { epoch = next_epoch; streams = [] };
      Cmd.Http_get { epoch = next_epoch; req = Cmd.Get_health };
    ]
  in
  (next, stop @ cmds)

let finish_auth_transition ~server_starting ~now ~(next_session : Rbac.auth_session)
    (m : Model.t) =
  let m = { m with server_starting } in
  let prev = m.auth_session in
  let was_auth = Rbac.is_authenticated prev in
  let now_auth = Rbac.is_authenticated next_session in
  let demoted = Rbac.is_privilege_demotion ~prev ~next:next_session in
  let changed = Rbac.session_identity_changed ~prev ~next:next_session in
  if Rbac.requires_auth_gate next_session then
    let next_epoch = if was_auth then Epoch.next m.epoch else m.epoch in
    let base =
      {
        m with
        epoch = next_epoch;
        auth_session = next_session;
        last_auth_recheck_mono = Some now;
      }
      |> purge_session_scoped_state
      |> purge_disallowed_state ~session:next_session
    in
    let nav =
      {
        base.nav with
        overlay = Some (Nav.System_gate Nav.Auth_gate);
        return_overlay = None;
        filter_focused = false;
        sidebar_focused = false;
      }
    in
    (* A failed probe hides the form. Only the original sender can reopen
       it after the workspace and credentials have been checked again. *)
    let direct_attempt =
      match next_session with
      | Rbac.Auth_unavailable _ when Option.is_some m.chat_origin ->
          Option.map Model.interrupt_direct m.direct_attempt
      | Rbac.Auth_unavailable _ | Rbac.Signed_out _ | Rbac.Probing_health
      | Rbac.Probing_identity _ | Rbac.Signed_in _ -> None
    in
    let next = { base with nav; inline_modal = None; direct_attempt; ask_modal = None } in
    let next =
      match server_starting with
      | Some _ -> next
      | None ->
          Model.with_toast ~now ~level:Model.Toast_warning
            (Rbac.auth_gate_detail next_session) next
    in
    (next, [ Cmd.Sync_streams { epoch = next.epoch; streams = [] } ])
  else if demoted || changed then
    let next_epoch = Epoch.next m.epoch in
    let base0 =
      {
        m with
        epoch = next_epoch;
        auth_session = next_session;
        last_auth_recheck_mono = Some now;
        runtime = Runtime_addons_store.close_machine_view m.runtime;
        account =
          (if changed then Account_store.purge_own_provider_data m.account
           else m.account);
        personal_keepers =
          (if changed then Personal_keepers_store.purge m.personal_keepers
           else m.personal_keepers);
        global_search = Global_search_store.reset m.global_search;
      }
    in
    let base =
      (if changed then purge_session_scoped_state base0 else base0)
      |> purge_disallowed_state ~session:next_session
    in
    let overlay = clear_auth_gate_overlay base.nav.overlay in
    let next0 = { base with nav = { base.nav with overlay } } in
    let next =
      if demoted then
        Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:"권한이 변경되었습니다 — 제한된 화면과 편집 상태가 초기화되었습니다"
             ~en:"Permissions changed — restricted views and edits were cleared")
          next0
      else next0
    in
    let sync_cmd =
      Cmd.Sync_streams { epoch = next.epoch; streams = Subscriptions.plan next }
    in
    let refresh_cmds =
      if now_auth then View_fetches.fetches_for_current_view ~force:true next
      else []
    in
    (next, sync_cmd :: refresh_cmds)
  else if (not was_auth) && now_auth then
    let overlay = clear_auth_gate_overlay m.nav.overlay in
    let next =
      {
        m with
        auth_session = next_session;
        last_auth_recheck_mono = Some now;
        nav = { m.nav with overlay };
      }
      |> purge_disallowed_state ~session:next_session
    in
    let sync_cmd =
      Cmd.Sync_streams { epoch = next.epoch; streams = Subscriptions.plan next }
    in
    (next, sync_cmd :: View_fetches.bootstrap_fetches next)
  else ({ m with auth_session = next_session }, [])

(* Retain only the input fields and the identity which typed them. No
   active form is visible while the server is proving who is connected.
   The target is never inferred from the most recent workspace. *)
let suspend_verification_reason (m : Model.t) =
  (match m.inline_modal with
   | Some { kind = (Nav.Verification_reject target as kind); submitting = false;
            fields; active_field; _ }
     when Rbac.is_authenticated m.auth_session
          && Rbac_policy.can_access_inline_action m.auth_session kind
          && Option.equal Nav.equal_overlay m.nav.overlay (Some (Nav.Inline_action kind)) ->
       let held_verification_reason = Some {
         Model.reason_owner = m.auth_session;
         reason_target = target;
         reason_fields = fields;
         reason_active = active_field;
         reason_cursor = m.nav.modal_edit_cursor;
       } in
       let nav = { m.nav with overlay = None; return_overlay = None; modal_edit_cursor = 0 } in
       { m with nav; inline_modal = None; held_verification_reason }
       |> Model.with_toast ~now:m.freshness.last_mono ~level:Model.Toast_info
            (Say.make ~ko:"계정을 확인하는 동안 반려 사유 입력이 잠시 멈춥니다."
               ~en:"Editing the reason is paused while checking your identity.")
   | _ -> m) [@warning "-4"]

let resume_verification_reason (held : Model.held_verification_reason) (m : Model.t) commands =
  let kind = Nav.Verification_reject held.reason_target in
  let verified =
    Rbac.is_authenticated m.auth_session
    && not (Rbac.session_identity_changed ~prev:held.reason_owner ~next:m.auth_session)
    && Rbac_policy.can_access_inline_action m.auth_session kind
  in
  match m.server_identity.workspace with
  | Some _ when verified && (Option.is_some m.nav.overlay || Option.is_some m.inline_modal) ->
      { m with held_verification_reason = Some held }, commands
  | Some ws when verified ->
      let m = { m with held_verification_reason = None } in
      let original =
        Work_decisions.same_verification_workspace held.reason_target
          ~base_path:ws.base_path ~masc_root:ws.masc_root
      in
      let message =
        if original then
          Say.make ~ko:"다시 연결했습니다. 최신 검증 요청을 확인한 뒤 반려해 주세요."
            ~en:"Reconnected. Check the current submission before rejecting it."
        else Work_decisions.verification_workspace_changed
      in
      let modal =
        { (Modal_form.inline_modal_for kind) with fields = held.reason_fields;
          active_field = held.reason_active; error = Some (Say.resolve m.lang message) }
      in
      let nav =
        { m.nav with overlay = Some (Nav.Inline_action kind); modal_edit_cursor = held.reason_cursor }
      in
      let m = { m with nav; inline_modal = Some modal } in
      if not original then m, commands
      else
        (* Only a fresh pending row can re-enable submission on return.
           Replace a bootstrap read of the all-requests view, if present. *)
        let work =
          match m.work.verification_view with
          | `All -> Work_store.toggle_verification_view m.work
          | `Pending -> Work_store.invalidate_verifications m.work
        in
        let others =
          List.filter
            ((function Cmd.Http_get { req = Cmd.Get_verifications _; _ } -> false | _ -> true)
             [@warning "-4"]) commands
        in
        { m with work },
        others @ [ Cmd.Http_get { epoch = m.epoch; req = View_fetches.verification_requests_read work } ]
  | Some _ | None -> { m with held_verification_reason = None }, commands

let restore_verification_if_visible (m : Model.t) commands =
  match m.held_verification_reason with
  | Some held when Rbac.is_authenticated m.auth_session
                   && Option.is_none m.nav.overlay && Option.is_none m.inline_modal ->
      resume_verification_reason held m commands
  | Some _ | None -> m, commands

(* Health may already have replaced a signed-in session with Probing_identity.
   Resolve who owns the drafts before any bootstrap read can use an operation id. *)
let transition_auth_session ~server_starting ~now ~next_session (m : Model.t) =
  let m, stop, resume =
    match next_session with
    | Rbac.Signed_out _ ->
        (* A probe can hide the previous login from [finish_auth_transition].
           Invalidate its upload replies before discarding the owner. *)
        let after_probe =
          Option.is_some m.chat_origin && not (Rbac.is_authenticated m.auth_session)
        in
        let m, stop = forget_owner (if after_probe then { m with epoch = Epoch.next m.epoch } else m) in
        m, stop, None
    | Rbac.Auth_unavailable _ | Rbac.Probing_health | Rbac.Probing_identity _ -> m, [], None
    | Rbac.Signed_in _ ->
        let here =
          Option.map
            (fun (ws : Masc_tui_protocol.Wire_common.workspace_identity) ->
              { ws with instance_id = None })
            m.server_identity.workspace
        in
        let moved =
          match m.chat_origin with
          | None -> false
          | Some (prev, workspace) ->
              workspace <> here || Rbac.session_identity_changed ~prev ~next:next_session
        in
        let m = if moved then suspend_verification_reason m else m in
        let resume = m.held_verification_reason in
        let m, stop =
          if not moved then m, []
          else
            let m, stop = forget_owner m in
            (* A direct sign-in change already rotates the epoch and clears
               the fleet in finish_auth_transition. A probe can hide that change. *)
            if Rbac.session_identity_changed ~prev:m.auth_session ~next:next_session then m, stop
            else
              purge_session_scoped_state { m with epoch = Epoch.next m.epoch }, stop
        in
        { m with chat_origin = Some (next_session, here) }, stop, resume
  in
  let next, commands = finish_auth_transition ~server_starting ~now ~next_session m in
  let next, commands =
    match resume with
    | None -> next, commands
    | Some held -> resume_verification_reason held next commands
  in
  next, stop @ commands

let apply_auth_session_transition = transition_auth_session ~server_starting:None

let maybe_recheck_auth ~now (m : Model.t) =
  match m.server_identity.health with
  | Some _ when Rbac.is_authenticated m.auth_session ->
      let cooldown_ok =
        match m.last_auth_recheck_mono with
        | None -> true
        | Some last ->
            let elapsed = Clock.Mono.seconds_since now ~since:last in
            elapsed < 0.0 || elapsed >= auth_recheck_cooldown_s
      in
      if not cooldown_ok then (m, [])
      else
        let req = Cmd.Get_auth_whoami in
        ( { m with last_auth_recheck_mono = Some now }
        , [ Cmd.Http_get { epoch = m.epoch; req } ] )
  | Some _ | None -> (m, [])

(* Minimum wait before automatically retrying a startup probe. *)
let server_starting_min_retry_s = 1.0

(* Whether waiting can still end a failure seen while the server starts.
   A server that is still starting times out, drops a connection or answers
   5xx or 429. A protocol failure (a body over the client limit, a malformed
   exchange) and a refusal of the request itself answer the same way on the
   next try, so they leave the wait for the ordinary error path. *)
let starting_failure_may_pass = function
  | Msg.Transport
      ( Health.Connect_refused | Health.Timeout | Health.Timeout_detail _
      | Health.Stream_eof | Health.Other_io _ ) ->
      true
  | Msg.Http_error _ as err when Msg.is_authorization_zone_uncertain err -> false
  | Msg.Transport (Health.Http_status status) | Msg.Http_error { status; _ } ->
      status >= 500 || status = 429
  | Msg.Transport (Health.Protocol_error _) | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
      false

let recover_server_starting ~now ({ error = err; retry_after_s } : Msg.startup_probe_error)
    (m : Model.t) =
  let delay =
    Option.fold ~none:server_starting_min_retry_s
      ~some:(Float.max server_starting_min_retry_s) retry_after_s
  in
  let retry_at = Some (Clock.Mono.after_s now delay) in
  match Msg.server_starting_of_error err, m.server_starting with
  | Some step, None ->
      let server_starting = Some { Model.step; retry_at } in
      let reason =
        Say.resolve m.lang (Observed.refusal_reason (Observed.Server_starting step))
      in
      Some
        (transition_auth_session ~server_starting ~now
           ~next_session:(Rbac.Auth_unavailable { reason }) m)
  | Some step, Some _ ->
      Some ({ m with server_starting = Some { step; retry_at } }, [])
  | None, Some starting when starting_failure_may_pass err ->
      Some ({ m with server_starting = Some { starting with retry_at } }, [])
  | None, (Some _ | None) -> None

let server_starting_retry_deadline (m : Model.t) =
  match m.auth_session with
  | Rbac.Probing_health | Rbac.Auth_unavailable _ | Rbac.Probing_identity _ ->
      Option.bind m.server_starting (fun starting -> starting.retry_at)
  | Rbac.Signed_out _ | Rbac.Signed_in _ -> None

let mark_starting_check_in_flight (m : Model.t) =
  match m.server_starting with
  | Some ({ retry_at = Some _; _ } as starting) ->
      { m with server_starting = Some { starting with retry_at = None } }
  | Some { retry_at = None; _ } | None -> m

let retry_server_starting ~now (m : Model.t) =
  match m.server_starting, server_starting_retry_deadline m with
  | Some _, Some deadline when Clock.Mono.compare now deadline >= 0 ->
      ( mark_starting_check_in_flight m
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_health } ] )
  | Some _, _ when Rbac.is_authenticated m.auth_session ->
      ({ m with server_starting = None }, [])
  | (Some _ | None), _ -> (m, [])

let start_local_server (m : Model.t) =
  ( { m with
      server_identity =
        { m.server_identity with autostart_attempted = true; start_failure = None };
      server_starting = Some { Model.step = None; retry_at = None };
    }
  , [ Cmd.Start_local_server ] )

let forget_local_start (m : Model.t) =
  if m.freshness.server_offline then { m with server_starting = None } else m
