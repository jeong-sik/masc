open Masc_tui_core
open Masc_tui_protocol

let handle_workspace_mismatch ~now ~expected ~observed ~message (m : Model.t) =
  let m =
    {
      m with
      infra = Infra_store.clear_sandbox_observations m.infra;
      fleet = Fleet_store.clear_turns_scope ~since:now
        { m.fleet with sandbox_profiles = Fleet_store.String_map.empty };
    }
  in
  let exp_s = match expected with Some s -> s | None -> "?" in
  let obs_s = match observed with Some s -> s | None -> "?" in
  let summary =
    Say.make ~ko:"워크스페이스 불일치 · 재핸드셰이크"
      ~en:"Workspace mismatch · re-handshake"
  in
  let detail =
    Printf.sprintf "409 workspace_mismatch (expected=%s observed=%s): %s" exp_s
      obs_s message
  in
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
      ~source:Health.Source_client_http ~summary ~detail ~status:Health.Retried
      m.incidents
  in
  let next_epoch = Epoch.next m.epoch in
  let freshness =
    {
      m.freshness with
      observer =
        Health.Workspace_mismatch
          { expected_instance = exp_s; observed_instance = obs_s };
    }
  in
  let clear_modal_nav (nav : Model.nav_state) =
    match nav.overlay with
    | Some (Nav.Ask_answer | Nav.Inline_action _) -> { nav with overlay = None }
    | Some
        ( Nav.Palette
        | Nav.Account
        | Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Help
        | Nav.System_gate _ )
    | None ->
        nav
  in
  match m.server_identity.mismatch_state with
  | Model.Mismatch_recovering | Model.Mismatch_halted ->
      (* Anti-loop guard: transition to Mismatch_halted so Subscriptions stay
         blocked ([]) and stop issuing automatic re-handshakes until operator
         triggers Refresh (r). *)
      let server_identity =
        { m.server_identity with mismatch_state = Model.Mismatch_halted }
      in
      let next =
        {
          m with
          epoch = next_epoch;
          auth_session = Rbac.Probing_health;
          last_auth_recheck_mono = None;
          nav = clear_modal_nav m.nav;
          ask_modal = None;
          inline_modal = None;
          account = Account_store.close_token_editor m.account;
          incidents;
          freshness;
          server_identity;
        }
        |> Model.with_toast ~now ~level:Model.Toast_warning
             (Say.make
                ~ko:"워크스페이스 불일치가 지속됩니다. 새로고침(r)으로 재시도하세요."
                ~en:"Workspace mismatch persists. Press r to retry handshake.")
      in
      (next, [])
  | Model.Mismatch_none ->
      let server_identity =
        {
          m.server_identity with
          workspace = None;
          observer_instance_id = None;
          mismatch_state = Model.Mismatch_recovering;
          last_mismatch_epoch = Some next_epoch;
        }
      in
      let next =
        {
          m with
          epoch = next_epoch;
          auth_session = Rbac.Probing_health;
          last_auth_recheck_mono = None;
          nav = clear_modal_nav m.nav;
          ask_modal = None;
          inline_modal = None;
          account = Account_store.close_token_editor m.account;
          incidents;
          freshness;
          server_identity;
          infra = Infra_store.forget_log_cursor m.infra;
        }
        |> Model.mark_all_domains_stale
        |> Model.with_toast ~now ~level:Model.Toast_warning summary
      in
      let cmds =
        [
          Cmd.Update_workspace_guard
            { instance_id = None; workspace_sha256 = None };
          Cmd.Sync_streams { epoch = next_epoch; streams = [] };
          Cmd.Http_get { epoch = next_epoch; req = Cmd.Get_health };
        ]
      in
      (next, cmds)

let close_setup_login_input ~login_id (m : Model.t) =
  let form = Nav.Setup_login_input_form { login_id } in
  match m.inline_modal with
  | Some modal when Nav.equal_inline_action_kind modal.kind form ->
      let nav =
        if Option.equal Nav.equal_overlay m.nav.overlay (Some (Nav.Inline_action form))
        then { m.nav with overlay = m.nav.return_overlay; return_overlay = None }
        else m.nav
      in
      { m with nav; inline_modal = None }
  | Some _ | None -> m

let auth_recheck_cooldown_s = 5.0

let purge_disallowed_state ~(session : Rbac.auth_session) (m : Model.t) :
    Model.t =
  let can_answer_ask =
    match m.ask_modal with
    | Some modal ->
        Rbac.is_allowed session (Rbac_policy.route_access_of_ask_modal modal)
    | None -> Rbac_policy.can_access_overlay session Nav.Ask_answer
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
        live_theme_fallback = m.config.live_theme_fallback;
        live_lang_fallback = m.config.live_lang_fallback;
      }
  in
  let infra =
    let allow_admin = Rbac.can_admin session in
    let allow_read = Rbac.is_allowed session Rbac.Workspace_read in
    if not allow_read then
      { Infra_store.empty with active_tab = m.infra.active_tab }
    else
      let infra =
        if Rbac.is_allowed session Rbac.Infra_operator_read then m.infra
        else
          {
            m.infra with
            sandboxes = Observed.unreported;
            logs = [];
            logs_loaded = false;
            last_log_seq = None;
          }
      in
      if allow_admin then infra else { infra with repo_activity = None }
  in
  let runtime =
    let r1 =
      if Rbac.can_admin session then
        {
          m.runtime with
          setup_inventory =
            (if Rbac.is_host_session session then m.runtime.setup_inventory
             else Observed.unreported);
          async_requests_auth_denied = false;
          skill_editor_sources_auth_denied = false;
          skill_editor_tools_auth_denied = false;
          fusion_config_auth_denied = false;
          lanes_inventory_auth_denied = false;
        }
      else
        {
          m.runtime with
          exact_lane_runs = Observed.unreported;
          standalone_lanes = Observed.unreported;
          exact_run_detail = Observed.unreported;
          runtime_config_raw = Observed.unreported;
          setup_inventory = Observed.unreported;
          runtime_metrics = Observed.unreported;
          lanes_inventory = Observed.unreported;
          fusion_config = Observed.unreported;
          skill_editor_sources = Observed.unreported;
          skill_editor_tools = Observed.unreported;
          skill_editor_loaded = Observed.unreported;
          skill_editor_preview = Observed.unreported;
          async_requests = Observed.unreported;
          async_requests_auth_denied = false;
          addon_last_action_receipt = Observed.unreported;
          browser_last_receipt = Observed.unreported;
          runtime_raw_preview = Observed.unreported;
        }
    in
    let r2 =
      if Rbac.is_allowed session Rbac.Workspace_read then
        { r1 with presets_auth_denied = false }
      else
        {
          r1 with
          presets_listing = Observed.unreported;
          presets_auth_denied = false;
          preset_detail = Observed.unreported;
          runtime_params = Observed.unreported;
          addon_declaration_doc = Observed.unreported;
          addon_slice = Observed.unreported;
          browser_scene = Observed.unreported;
          browser_screenshot = Observed.unreported;
        }
    in
    if Rbac.is_allowed session Rbac.Provider_login then r2
    else
      {
        r2 with
        setup_login_receipt = None;
        setup_login_auth_url = None;
        setup_login_device_code = None;
        setup_login_input_ready = false;
        setup_login_output_lines = [];
      }
  in
  let keeper_context =
    if Rbac.can_admin session then m.keeper_context
    else
      let scrub_ks (ks : Keeper_context_store.keeper_state) =
        {
          ks with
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
        m.keeper_context with
        by_keeper =
          Keeper_context_store.String_map.map scrub_ks
            m.keeper_context.by_keeper;
      }
  in
  let knowledge =
    let k1 =
      if Rbac.can_admin session then m.knowledge
      else
        {
          (Knowledge_store.clear_pending_wiki_edit m.knowledge) with
          wiki_edit_base = None;
          keeper_memory_facts = Knowledge_store.String_map.empty;
          keeper_memory_activity = Knowledge_store.String_map.empty;
          keeper_memory_journal = Observed.unreported;
          artifact_checks = Observed.unreported;
        }
    in
    let k2 =
      if Rbac.is_allowed session Rbac.Member_read then k1
      else
        {
          (Knowledge_store.clear_artifact_doc_tabs k1) with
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
  let next =
    {
      m with
      nav;
      inline_modal;
      ask_modal;
      config;
      infra;
      runtime;
      keeper_context;
      knowledge;
      work;
      account;
      personal_keepers;
    }
  in
  if Rbac.can_admin session then next
  else Model.disarm_keeper_stop next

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

let purge_session_scoped_state (m : Model.t) : Model.t =
  let fleet =
    {
      Fleet_store.empty with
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
      Knowledge_store.empty with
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
  { m with fleet; work; knowledge; account; personal_keepers }

let reset_identity_for_protocol_change (m : Model.t) =
  let server_identity = { m.server_identity with observer_instance_id = None } in
  let freshness =
    {
      m.freshness with
      observer = Health.Connecting;
      fleet = Health.Connecting;
      view_stream = None;
    }
  in
  {
    m with
    epoch = Epoch.next m.epoch;
    server_identity;
    freshness;
    runtime = Runtime_store.close_machine_view m.runtime;
    infra = Infra_store.forget_log_cursor m.infra;
    inline_modal = None;
    ask_modal = None;
  }
  |> purge_session_scoped_state
  |> purge_disallowed_state ~session:Rbac.Probing_health
  |> Model.mark_all_domains_stale

let apply_runtime_token_swap ~now ~(token : string option) (m : Model.t) =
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
  (next, cmds)

let revert_runtime_token_to_default ~now (m : Model.t) =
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
  (next, cmds)

let apply_auth_session_transition ~now ~(next_session : Rbac.auth_session)
    (m : Model.t) =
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
    let next =
      { base with nav; inline_modal = None; ask_modal = None }
      |> Model.with_toast ~now ~level:Model.Toast_warning
           (Rbac.auth_gate_detail next_session)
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
        runtime = Runtime_store.close_machine_view m.runtime;
        account =
          (if changed then Account_store.purge_own_provider_data m.account
           else m.account);
        personal_keepers =
          (if changed then Personal_keepers_store.purge m.personal_keepers
           else m.personal_keepers);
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
    let detached =
      next.drafts.pending_txs
      |> List.filter_map (fun (tx : Drafts.pending_message) ->
             if tx.state = Drafts.Confirming_delivery then Some tx.keeper
             else None)
      |> List.sort_uniq String.compare
      |> List.concat_map (fun keeper ->
             View_fetches.chat_status_fetches ~keeper next)
    in
    let boot_cmds = View_fetches.bootstrap_fetches next @ detached in
    (next, sync_cmd :: boot_cmds)
  else ({ m with auth_session = next_session }, [])

let maybe_recheck_auth ~now (m : Model.t) =
  match m.server_identity.health with
  | Some health when Rbac.is_authenticated m.auth_session ->
      let cooldown_ok =
        match m.last_auth_recheck_mono with
        | None -> true
        | Some last ->
            let elapsed = Clock.Mono.seconds_since now ~since:last in
            elapsed < 0.0 || elapsed >= auth_recheck_cooldown_s
      in
      if not cooldown_ok then (m, [])
      else
        let req = Cmd.identity_probe health.identity_api in
        ( { m with last_auth_recheck_mono = Some now }
        , [ Cmd.Http_get { epoch = m.epoch; req } ] )
  | Some _ | None -> (m, [])

let record_http_incident ~now ~source ~context err (m : Model.t) =
  match err with
  | Msg.Workspace_mismatch
      { expected_instance; observed_instance; message; _ } ->
      handle_workspace_mismatch ~now ~expected:expected_instance
        ~observed:observed_instance ~message m
  | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ ->
      let summary =
        Say.concat ~sep:": " [ context; Msg.http_error_summary err ]
      in
      let detail = Msg.http_error_detail err in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source
          ~summary ~detail ~status:Health.Resolved m.incidents
      in
      (* Channel 3 isolation: ONLY append to incidents, NEVER touch live health. *)
      let m1 = { m with incidents } in
      (match err with
      | Msg.Http_error { status = 401; _ } ->
          (match m1.auth_session with
           | Rbac.Signed_in { binding = { kind = (Session | Pat | Service_credential); _ };
                              auth_methods; _ } ->
               apply_auth_session_transition ~now
                 ~next_session:
                   (Rbac.Signed_out
                      { auth_methods; reason = Rbac.Signed_out (Some detail) })
                 m1
           | Rbac.Signed_in { binding = { kind = Host _; _ }; _ } ->
               (* The host may require a token on this route while its shell
                  still admits the operator elsewhere. *)
               maybe_recheck_auth ~now m1
           | Rbac.Probing_health | Rbac.Probing_identity _ | Rbac.Signed_out _
           | Rbac.Auth_unavailable _ -> (m1, []))
      | Msg.Http_error { status = 403; _ } ->
          maybe_recheck_auth ~now m1
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _
      | Msg.Workspace_mismatch _ ->
          (m1, []))

(* A decision POST that failed leaves its attention item actionable again,
   records an incident, and toasts the failure. *)
let api_error_other_code = function
  | Msg.Http_error { api_error = Some err; _ } -> (
      match err.Wire_common.code with
      | Wire_common.Other_code code -> Some code
      | Wire_common.Invalid_param
      | Wire_common.Unauthorized
      | Wire_common.Not_found
      | Wire_common.Sandbox_telemetry_missing
      | Wire_common.Conflict_cas
      | Wire_common.Workspace_mismatch
      | Wire_common.Workspace_precondition_failed
      | Wire_common.Server_booting
      | Wire_common.Validation_failed
      | Wire_common.Sandbox_probe_pending | Wire_common.Store_unavailable ->
          None)
  | Msg.Http_error { api_error = None; _ }
  | Msg.Transport _
  | Msg.Workspace_mismatch _
  | Msg.Decode_error _ ->
      None

let handle_ma_own_provider_forbidden ~now ~source ~context ~toast err
    (m : Model.t) =
  let detail =
    Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
  in
  let summary =
    Say.concat ~sep:": " [ context; Msg.http_error_summary err ]
  in
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source
      ~summary ~detail ~status:Health.Resolved m.incidents
  in
  let account =
    Account_store.mark_own_provider_forbidden ~at:now ~reason:detail m.account
  in
  let m1 = { m with incidents; account } in
  let next =
    match toast with
    | Some (level, msg) -> Model.with_toast ~now ~level msg m1
    | None -> m1
  in
  (next, [])

let handle_ma_own_keeper_forbidden ~now ~source ~context ~toast err
    (m : Model.t) =
  let detail =
    Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
  in
  let summary =
    Say.concat ~sep:": " [ context; Msg.http_error_summary err ]
  in
  let incidents, _ =
    Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source
      ~summary ~detail ~status:Health.Resolved m.incidents
  in
  let personal_keepers =
    Personal_keepers_store.mark_own_keeper_forbidden ~at:now ~reason:detail
      m.personal_keepers
  in
  let m1 = { m with incidents; personal_keepers } in
  let next =
    match toast with
    | Some (level, msg) -> Model.with_toast ~now ~level msg m1
    | None -> m1
  in
  (next, [])

let fail_decision_post ~now ~attention_id ~context err (m : Model.t) =
  let attention =
    match attention_id with
    | Some id -> Attention.clear_in_flight ~id m.attention
    | None -> m.attention
  in
  let next, cmds =
    record_http_incident ~now ~source:Health.Source_client_http ~context err
      { m with attention }
  in
  ( Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err)
      next,
    cmds )

let confirm_pending_txs_from_history ~now ~keeper
    (page : Wire_fleet.chat_history_page) drafts =
  let open Fleet_store in
  let inputs, terminals =
    List.fold_left
      (fun (inputs, terminals) (row : Wire_fleet.chat_message) ->
        match Wire_fleet.accepted_input_operation row, Wire_fleet.terminal_operation row with
        | Some op, _ -> (String_map.add op row.content inputs, terminals)
        | None, Some op -> (inputs, String_set.add op terminals)
        | None, None -> (inputs, terminals))
      (String_map.empty, String_set.empty) page.messages
  in
  List.fold_left
    (fun acc (tx : Drafts.pending_message) ->
      let op = Option.value tx.operation_id ~default:tx.request_id in
      if String_set.mem op terminals then Drafts.remove_tx ~request_id:tx.request_id acc
      else if (tx.state = Drafts.Sending ||
               (tx.state = Drafts.No_operation_record && Option.is_none tx.operation_id)) &&
              Option.equal String.equal (String_map.find_opt op inputs) (Some tx.body)
      then Drafts.mark_accepted ~now ~request_id:tx.request_id ~operation_id:(Some op) acc
      else acc)
    drafts (Drafts.pending_txs_for_keeper ~keeper drafts)

let refresh_sandboxes_fallback ~now (m : Model.t) =
  if m.infra.sandboxes_fallback_404 then
    { m with infra = Model.sandboxes_from_roster ~now m }
  else m

let fusion_detail_matches_active (m : Model.t) run_id =
  match Model.active_inspector m with
  | Some _ -> false
  | None -> (
      match Runtime_store.selected_fusion_run m.runtime with
      | Some sel -> String.equal sel.run_id run_id
      | None -> true)

let verification_evidence_matches_active (m : Model.t) verification_id =
  match Model.active_inspector m with
  | Some (Nav.Verification_inspector vid) ->
      String.equal vid verification_id
  | Some
      ( Nav.Tool_inspector _
      | Nav.Skill_inspector _
      | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
  | None ->
      true

let runtime_trace_matches_active (m : Model.t) keeper =
  match Model.active_inspector m with
  | None
    when Nav.equal_workspace m.nav.workspace Nav.Keepers
         && Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_trace -> (
      match Model.selected_keeper_name m with
      | Some k ->
          let ks = Keeper_context_store.get_keeper ~keeper:k m.keeper_context in
          if
            Keeper_context_store.equal_trace_section ks.trace_section
              Keeper_context_store.Trace_runtime
          then String.equal k keeper
          else true
      | None -> true)
  | Some _ | None -> true

let addon_preview_matches_active (m : Model.t) manifest_path =
  match Runtime_store.selected_addon_catalog_entry m.runtime with
  | Some (Wire_runtime.Catalog_package { manifest_path = cur; _ }) ->
      String.equal cur manifest_path
  | Some (Wire_runtime.Catalog_folder _ | Wire_runtime.Catalog_issue _) | None
    ->
      true

let release_keeper_interrupt ~now ~keeper ~target (m : Model.t) =
  match target with
  | `Turn_token interrupt_token ->
      {
        m with
        fleet = Fleet_store.clear_turn_interrupting ~keeper ~interrupt_token m.fleet;
      }
  | `Operation_id operation_id ->
      {
        m with
        fleet =
          Fleet_store.set_operation_interrupting ~keeper ~operation_id
            ~interrupting:false m.fleet;
        drafts =
          Drafts.set_operation_interrupting ~now ~keeper ~operation_id
            ~interrupting:false m.drafts;
      }

let mcp_call_owns_modal ~rpc_id (m : Model.t) =
  match (m.runtime.mcp_call_form, m.inline_modal) with
  | Some (pending_id, original), Some { kind; submitting = true; _ } ->
      Int.equal pending_id rpc_id && Nav.equal_inline_action_kind original kind
  | Some _, (Some _ | None) | None, _ -> false

let operator_note_prefill ~keeper (m : Model.t) =
  Option.bind m.inline_modal (fun (modal : Model.inline_modal_state) ->
      if Nav.equal_inline_action_kind modal.kind (Nav.Keeper_operator_note_form keeper)
      then modal.note_prefill_id
      else None)

let reread_operator_note ~keeper (m : Model.t) =
  let m, modal_prefill_id =
    match operator_note_prefill ~keeper m, m.inline_modal with
    | Some _, Some modal ->
        let id, next = Model.next_modal_submission_id m in
        { next with inline_modal = Some { modal with note_prefill_id = Some id } }, Some id
    | None, _ | Some _, None -> m, None
  in
  m, [Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_operator_note { keeper; modal_prefill_id } }]

let apply_operator_note_read ~now ~keeper ~modal_prefill_id ~requested_at result (m : Model.t) =
  let context = Say.make ~ko:"운영자 노트 조회" ~en:"Operator note fetch" in
  let source = Health.Source_keeper keeper in
  let owns_prefill =
    Option.is_some modal_prefill_id
    && Option.equal Int.equal modal_prefill_id (operator_note_prefill ~keeper m)
  in
  let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
  let finish_prefill ~text ~error (m : Model.t) =
    match m.inline_modal with
    | Some modal when owns_prefill ->
        let modal = Model.modal_update_active_field (fun _ -> text) modal in
        { m with
          nav = { m.nav with modal_edit_cursor = String.length text };
          inline_modal = Some { modal with error } }
    | Some _ | None -> m
  in
  match result with
  | Error (Msg.Workspace_mismatch _ as err) -> record_http_incident ~now ~source ~context err m
  | _ when Option.is_some modal_prefill_id && not owns_prefill -> m, []
  | _ when (match ks.operator_note_writes with
            | Keeper_context_store.One_note_write | Keeper_context_store.Overlapping_note_writes _ -> true
            | Keeper_context_store.No_note_writes -> false) ->
      (* A read may see the previous value until the pending save settles. *)
      m, []
  | _ when Clock.Mono.compare requested_at ks.operator_note_read_after < 0 ->
      if owns_prefill then reread_operator_note ~keeper m else m, []
  | Ok note ->
      let keeper_context =
        Keeper_context_store.apply_operator_note ~observed_at:now ~requested_at ~keeper note
          m.keeper_context
      in
      let text = if note.pending then note.text else "" in
      finish_prefill ~text ~error:None { m with keeper_context }, []
  | Error (Msg.Http_error { status = 404; _ }) ->
      let keeper_context =
        Keeper_context_store.mark_operator_note_absent ~requested_at ~keeper m.keeper_context
      in
      finish_prefill ~text:"" ~error:None { m with keeper_context }, []
  | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) as err) ->
      let reason = Msg.http_error_detail err in
      let keeper_context =
        Keeper_context_store.mark_operator_note_failed ~at:now ~requested_at ~keeper
          ~reason ~retryable:(Msg.http_error_retryable err) m.keeper_context
      in
      record_http_incident ~now ~source ~context err
        (finish_prefill ~text:"" ~error:(Some reason) { m with keeper_context })

let apply_operator_note_save ~now ~keeper ~modal_submission_id result (m : Model.t) =
  let context = Say.make ~ko:"운영자 노트 저장" ~en:"Operator note save" in
  let source = Health.Source_keeper keeper in
  let owns_modal (modal : Model.inline_modal_state) =
    modal.submitting
    && Option.equal Int.equal modal_submission_id (Some modal.submission_id)
    && Nav.equal_inline_action_kind modal.kind (Nav.Keeper_operator_note_form keeper)
  in
  let owned = Option.exists owns_modal m.inline_modal in
  let keeper_context, settlement =
    (* A re-read sends Get_keeper_operator_note for this keeper; its modal
       prefill id does not change the request's timeout. *)
    let reread =
      Cmd.read_of_get ~epoch:m.epoch ~now
        (Cmd.Get_keeper_operator_note { keeper; modal_prefill_id = None })
    in
    Keeper_context_store.settle_operator_note_write ~now ~reread ~keeper m.keeper_context
  in
  let m = { m with keeper_context } in
  let followup m =
    match settlement with
    | Keeper_context_store.Reread_note -> reread_operator_note ~keeper m
    | Keeper_context_store.Isolated_note_write when Option.is_some (operator_note_prefill ~keeper m) ->
        reread_operator_note ~keeper m
    | Keeper_context_store.Isolated_note_write | Keeper_context_store.Await_note_writes -> m, []
  in
  match result with
  | Error (Msg.Workspace_mismatch _ as err) -> record_http_incident ~now ~source ~context err m
  | Ok note ->
      let m = if owned then { m with nav = { m.nav with overlay = None }; inline_modal = None } else m in
      (match settlement with
       | Keeper_context_store.Isolated_note_write ->
           let keeper_context =
             Keeper_context_store.apply_operator_note ~observed_at:now ~requested_at:now ~keeper note
               m.keeper_context
           in
           let m = { m with keeper_context } in
           let m =
             if owned || Option.is_none modal_submission_id then
               Model.with_toast ~now ~level:Model.Toast_success
                 (Say.make ~ko:("운영자 노트 저장됨: " ^ keeper)
                    ~en:("Operator note saved: " ^ keeper)) m
             else m
           in
           followup m
       | Keeper_context_store.Await_note_writes | Keeper_context_store.Reread_note ->
           followup m)
  | Error ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err) ->
      let inline_modal = Option.map (fun (modal : Model.inline_modal_state) ->
          if owned then { modal with submitting = false; error = Some (Msg.http_error_detail err) }
          else modal) m.inline_modal in
      let m, cmds = record_http_incident ~now ~source ~context err { m with inline_modal } in
      let m =
        if owned || Option.is_none modal_submission_id then
          Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) m
        else m
      in
      let m, read_cmds = followup m in
      m, read_cmds @ cmds

let sandbox_error_matches ~status ~code = function
  | Msg.Http_error response ->
      response.status = status
      && Option.exists (fun (error : Wire_common.api_error) -> error.code = code) response.api_error
  | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false

let sandbox_read_can_retain = function
  | Msg.Http_error { status = (401 | 403); _ } | Msg.Workspace_mismatch _ ->
      false
  | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ -> true

let finish_fleet_sandboxes infra (m : Model.t) =
  let next = { m with infra } in
  let cmds =
    if Option.is_none (Model.active_inspector next)
       && Nav.equal_workspace next.nav.workspace Nav.Infra
    then View_fetches.sandbox_detail_fetch next
    else []
  in
  (next, cmds)

(* A write changed what the view reads, and the ack does not say which answers
   it changed. Each Work slot the forced refresh re-reads turns stale before the
   GET goes out: the same slots [Update]'s step reserves for these GETs. *)
let invalidate_reread_work_slot (work : Work_store.t) (cmd : Cmd.t) =
  (match cmd with
   | Cmd.Http_get { req = Cmd.Get_asks { keeper = None; include_resolved = false }; _ } ->
       { work with asks = Observed.invalidate work.asks }
   | Cmd.Http_get { req = Cmd.Get_tool_approvals; _ } ->
       { work with tool_approvals = Observed.invalidate work.tool_approvals }
   | Cmd.Http_get { req = Cmd.Get_gate_pending; _ } -> Work_store.invalidate_gate work
   | Cmd.Http_get { req = Cmd.Get_planning; _ } -> Work_store.invalidate_planning work
   | Cmd.Http_get { req = Cmd.Get_candle_ledger _; _ } ->
       { work with candle_ledger = Observed.invalidate work.candle_ledger }
   | Cmd.Http_get { req = Cmd.Get_verifications _; _ } ->
       { work with verifications = Observed.invalidate work.verifications }
   | _ -> work)
  [@warning "-4"]

type read_settlement = { settle_failed_read : 'a. 'a Observed.t -> 'a Observed.t }

(* A retraction's toast names neither the account nor the fact: it can be
   read after the view, and its rows, are gone. *)
let personal_retraction_toast : Wire_personal_memory.retraction_outcome -> _ =
  function
  | Wire_personal_memory.Retracted _ ->
      ( Model.Toast_success
      , Say.make ~ko:"개인 기억 fact를 철회했어요"
          ~en:"Personal-memory fact retracted" )
  | Wire_personal_memory.Not_current ->
      ( Model.Toast_info
      , Say.make ~ko:"철회하려던 fact는 Memory에 없었어요"
          ~en:"The fact was not in Memory" )
  | Wire_personal_memory.Rejected status ->
      ( Model.Toast_error
      , Say.make
          ~ko:
            (Printf.sprintf "서버가 철회를 거절했어요 (HTTP %d). 쓰지 않았어요"
               status)
          ~en:
            (Printf.sprintf
               "The server refused the retraction (HTTP %d). Nothing written"
               status) )
  | Wire_personal_memory.Not_taken _ ->
      ( Model.Toast_error
      , Say.make ~ko:"Memory writer가 철회를 받지 않았어요"
          ~en:"The Memory writer did not take the retraction" )
  | Wire_personal_memory.Unconfirmed _ ->
      ( Model.Toast_warning
      , Say.make ~ko:"개인 기억 철회 결과 미확인. 목록에서 확인하세요"
          ~en:"Personal-memory retraction outcome unknown. Check the list" )

let apply_personal_retraction ~now (m : Model.t)
    (request : Wire_personal_memory.retraction_request) outcome =
  let level, text = personal_retraction_toast outcome in
  let next =
    { m with
      personal_memory =
        Personal_memory_store.answer request outcome m.personal_memory
    }
    |> Model.with_toast ~now ~level text
  in
  let next, reads =
    match Personal_memory_store.view next.personal_memory with
    | Some view
      when String.equal view.keeper request.keeper
           && Personal_memory_store.rereads_after outcome ->
        View_fetches.reread_personal_memory next
    | Some _ | None -> (next, [])
  in
  let next, probes =
    match outcome with
    | Wire_personal_memory.Rejected (401 | 403) -> maybe_recheck_auth ~now next
    | Wire_personal_memory.Rejected _ | Wire_personal_memory.Retracted _
    | Wire_personal_memory.Not_current | Wire_personal_memory.Not_taken _
    | Wire_personal_memory.Unconfirmed _ ->
        (next, [])
  in
  (next, reads @ probes)
let apply_http_reply ~now (m : Model.t) reply =
  (* The branches that wrote their failure straight into the slot. The
     failure still replaces a value (see [Observed.without_value]). *)
  let settle_failed ~reason ~retryable slot =
    Observed.settle
      (Observed.answer_failed (Observed.failure ~reason ~retryable ~at:now))
      (Observed.without_value slot)
  in
  (* Every read failure lands on the slot its panel renders, so a failed fetch
     shows "조회 실패: <reason>" instead of the "서버 미보고" placeholder.
     [~fail] is required, so a new reply cannot skip that decision. *)
  let on_fleet f (m : Model.t) = { m with fleet = f m.fleet } in
  let on_work f (m : Model.t) = { m with work = f m.work } in
  let on_knowledge f (m : Model.t) = { m with knowledge = f m.knowledge } in
  let on_runtime f (m : Model.t) = { m with runtime = f m.runtime } in
  let on_infra f (m : Model.t) = { m with infra = f m.infra } in
  let on_config f (m : Model.t) = { m with config = f m.config } in
  let err_reply ~source ~ko ~en ~fail err =
    let m =
      match err with
      | Msg.Workspace_mismatch _ -> m
      | Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _ -> fail m
    in
    record_http_incident ~now ~source ~context:(Say.make ~ko ~en) err m
  in
  let read_err_reply ~source ~ko ~en ~fail err =
    let failure = Msg.read_failure ~request:(Say.make ~ko ~en) ~at:now err in
    let settle_failed_read slot = Observed.settle (Observed.answer_failed failure) slot in
    err_reply ~source ~ko ~en ~fail:(fail { settle_failed_read }) err
  in
  let continue_turn_refresh (next, cmds) =
    if m.fleet.turns_refresh_queued && Epoch.equal next.Model.epoch m.epoch then
      (next, Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns } :: cmds)
    else (next, cmds)
  in
  let expected_keeper_observer = match m.server_identity.observer_instance_id with
    | Some _ as owner -> owner
    | None -> Fleet_store.roster_observer_instance_id m.fleet
  in
  let roster_updated (fleet : Fleet_store.t) =
    let runtime =
      Runtime_store.sync_keeper_companies (Fleet_store.keepers_list fleet) m.runtime
    in
    let drafts =
      match m.drafts.active_keeper, fleet.selected_keeper with
      | None, Some name -> Drafts.set_active_keeper name m.drafts
      | Some _, _ | None, None -> m.drafts
    in
    let next =
      { m with fleet; runtime; drafts }
      |> Update_nav.sync_config_for_keeper_view
      |> refresh_sandboxes_fallback ~now
      |> Model.sync_effective_scorecard ~now
    in
    (* A roster change can mean a finished turn, which leaves the Context
       tab's turn records stale; the drawer opens over any view. *)
    let cmds =
      if Fleet_store.roster_refresh_required fleet then
        [Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_keepers_roster }]
      else if
        Nav.equal_workspace next.nav.workspace Nav.Keepers
        && Option.is_none next.nav.inspector
        && Option.is_some fleet.selected_keeper
      then View_fetches.fetches_for_current_view next
      else View_fetches.overlay_fetches next
    in
    (next, cmds)
  in
  match reply with
  | Msg.Reply_discord_reply { request; workspace; result } ->
      if Update_nav.expected_workspace_of m <> Some workspace then (m, [])
      else
        let result =
          match result, request with
          | Error (Msg.Http_error { status = 404; _ }), Wire_discord_reply.Status _ ->
              Error `Absent
          | Error (Msg.Http_error { status = (400 | 401 | 403 | 404 | 409 | 413); _ } as error),
            Wire_discord_reply.Send _ ->
              Error (`Rejected (Msg.http_error_summary error))
          | Error (Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _
                   | Msg.Http_error _ as error),
            (Wire_discord_reply.Send _ | Wire_discord_reply.Status _) ->
              Error (`Unobserved (Msg.http_error_summary error))
          | Ok state, (Wire_discord_reply.Send _ | Wire_discord_reply.Status _) ->
              Ok state
        in
        (match Discord_reply_store.observe ~epoch:m.epoch ~workspace request result m.discord_replies with
         | None -> (m, [])
         | Some discord_replies ->
             let target, _ = Wire_discord_reply.identity request in
             let attempt =
               Discord_reply_store.find ~epoch:m.epoch ~workspace target discord_replies
             in
             let inline_modal, nav, discord_replies =
               match m.inline_modal with
               | Some modal when
                   Option.exists
                     (fun (shown, owner) ->
                       owner = workspace && Wire_discord_reply.equal_target target shown)
                     (Discord_reply_store.target_of_form modal.kind) ->
                   let fields =
                     Update_nav.discord_reply_fields attempt (Model.inline_modal_for modal.kind)
                   in
                   (* The fields are rebuilt, so the focus goes back to the text. *)
                   let modal =
                     { modal with fields; active_field = 0; submitting = false }
                   in
                   let modal_edit_cursor = String.length (Model.modal_active_field_value modal) in
                   (* A reply refused at its first send gets its files back
                      with its text. *)
                   let discord_replies =
                     Discord_reply_store.open_form ~epoch:m.epoch ~workspace target
                       discord_replies
                   in
                   Some modal, { m.nav with modal_edit_cursor }, discord_replies
               | other -> other, m.nav, discord_replies
             in
             ({ m with discord_replies; inline_modal; nav }, []))
  | Msg.Reply_auth_whoami (Ok whoami) ->
      let auth_methods = Rbac.auth_methods_of_session m.auth_session in
      let next_session =
        Rbac.Signed_in
          {
            principal = whoami.principal;
            role = whoami.role;
            binding = whoami.binding;
            auth_methods;
          }
      in
      apply_auth_session_transition ~now ~next_session m
  | Msg.Reply_auth_whoami (Error (Msg.Workspace_mismatch _ as err)) ->
      record_http_incident ~now ~source:Health.Source_client_http
        ~context:(Say.make ~ko:"서버 신원 확인" ~en:"Server identity check")
        err m
  | Msg.Reply_auth_whoami
      (Error
         ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err)) ->
      let auth_methods = Rbac.auth_methods_of_session m.auth_session in
      let detail = Msg.http_error_detail err in
      let next_session =
        match err with
        | Msg.Http_error { status = 401; _ } ->
            Rbac.Signed_out
              { auth_methods; reason = Rbac.Signed_out (Some detail) }
        | Msg.Http_error { status = 403; _ } ->
            Rbac.Signed_out
              { auth_methods; reason = Rbac.Forbidden_credential detail }
        | Msg.Http_error _ | Msg.Decode_error _ | Msg.Transport _
        | Msg.Workspace_mismatch _ ->
            Rbac.Auth_unavailable { reason = detail }
      in
      let m1, inc_cmds =
        match err with
        | Msg.Http_error { status = (401 | 403); _ } -> (m, [])
        | Msg.Http_error _ | Msg.Decode_error _ | Msg.Transport _
        | Msg.Workspace_mismatch _ ->
            let summary =
              Say.concat ~sep:": "
                [
                  Say.make ~ko:"서버 신원 확인" ~en:"Server identity check";
                  Msg.http_error_summary err;
                ]
            in
            let incidents, _ =
              Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
                ~source:Health.Source_client_http ~summary ~detail
                ~status:Health.Resolved m.incidents
            in
            ({ m with incidents }, [])
      in
      let next, trans_cmds =
        apply_auth_session_transition ~now ~next_session m1
      in
      (next, inc_cmds @ trans_cmds)
  | Msg.Reply_auth_provider_accounts (Ok snap) ->
      ( {
          m with
          account = Account_store.apply_provider_accounts ~observed_at:now snap m.account;
        }
      , [] )
  | Msg.Reply_auth_provider_accounts
      (Error (Msg.Http_error { status = 403; _ } as err)) ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_accounts")
        ~context:(Say.make ~ko:"프로바이더 계정 조회" ~en:"Provider accounts fetch")
        ~toast:
          (Some
             ( Model.Toast_warning
             , Say.make
                 ~ko:"프로바이더 관리 권한 부족 (HTTP 403) — manage_own_provider 스코프가 필요합니다"
                 ~en:"Own-provider access denied (HTTP 403) — PAT lacks manage_own_provider scope"
             ))
        err m
  | Msg.Reply_auth_provider_accounts (Error err) ->
      read_err_reply
        ~fail:(fun { settle_failed_read } m' ->
          {
            m' with
            account =
              {
                m'.account with
                provider_accounts =
                  settle_failed_read m'.account.provider_accounts;
              };
          })
        ~source:(Health.Source_runtime "provider_accounts")
        ~ko:"프로바이더 계정 조회" ~en:"Provider accounts fetch" err
  | Msg.Reply_auth_integrations (Ok snap) ->
      ( {
          m with
          account = Account_store.apply_integrations ~observed_at:now snap m.account;
        }
      , [] )
  | Msg.Reply_auth_integrations
      (Error (Msg.Http_error { status = 403; _ } as err)) ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "integrations")
        ~context:(Say.make ~ko:"연동 목록 조회" ~en:"Integrations fetch")
        ~toast:None err m
  | Msg.Reply_auth_integrations (Error err) ->
      read_err_reply
        ~fail:(fun { settle_failed_read } m' ->
          {
            m' with
            account =
              {
                m'.account with
                integrations = settle_failed_read m'.account.integrations;
              };
          })
        ~source:(Health.Source_runtime "integrations")
        ~ko:"연동 목록 조회" ~en:"Integrations fetch" err
  | Msg.Reply_setup_account_verify { provider_account_id; result = Ok resp } ->
      let account =
        Account_store.apply_verification ~provider_account_id resp m.account
      in
      let v = resp.verification in
      let level, toast =
        match v.status with
        | Wire_account.Verify_verified ->
            ( Model.Toast_success
            , Say.make
                ~ko:(Printf.sprintf "검증 완료: %s (%s)" provider_account_id v.runtime_id)
                ~en:(Printf.sprintf "Verified: %s (%s)" provider_account_id v.runtime_id) )
        | Wire_account.Verify_failed | Wire_account.Verify_unavailable ->
            let reason =
              match v.failure with
              | Some f -> Printf.sprintf "%s: %s" f.code f.message
              | None -> Wire_account.verification_status_to_string v.status
            in
            ( Model.Toast_warning
            , Say.make
                ~ko:(Printf.sprintf "검증 실패 (%s): %s" provider_account_id reason)
                ~en:(Printf.sprintf "Verification failed (%s): %s" provider_account_id reason) )
      in
      ( Model.with_toast ~now ~level toast { m with account }
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
        ] )
  | Msg.Reply_setup_account_verify
      { provider_account_id; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_verify")
        ~context:
          (Say.make
             ~ko:("프로바이더 검증: " ^ provider_account_id)
             ~en:("Verify provider account: " ^ provider_account_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Msg.Reply_setup_account_verify { provider_account_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "provider_verify")
          ~context:
            (Say.make
               ~ko:("프로바이더 검증: " ^ provider_account_id)
               ~en:("Verify provider account: " ^ provider_account_id))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_ma_setup_account_key_register { integration_id; result = Ok resp } ->
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:
               (Printf.sprintf "API 키 계정 등록 완료: %s (%s)" integration_id
                  resp.provider_account_id)
             ~en:
               (Printf.sprintf "Key account registered: %s (%s)" integration_id
                  resp.provider_account_id))
          m
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
        ] )
  | Msg.Reply_ma_setup_account_key_register
      { integration_id; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_key")
        ~context:
          (Say.make
             ~ko:("API 키 등록: " ^ integration_id)
             ~en:("Register API key: " ^ integration_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Msg.Reply_ma_setup_account_key_register { integration_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "provider_key")
          ~context:
            (Say.make
               ~ko:("API 키 등록: " ^ integration_id)
               ~en:("Register API key: " ^ integration_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
  | Msg.Reply_ma_setup_account_key_replace { provider_account_id; result = Ok resp } ->
      let toast =
        if resp.old_keys_removed then
          Say.make
            ~ko:("API 키 교체 완료: " ^ resp.provider_account_id)
            ~en:("API key rotated: " ^ resp.provider_account_id)
        else
          Say.make
            ~ko:("API 키 교체 완료 (기존 키 정리 미완료): " ^ resp.provider_account_id)
            ~en:("API key rotated (old key cleanup incomplete): " ^ resp.provider_account_id)
      in
      let level =
        if resp.old_keys_removed then Model.Toast_success else Model.Toast_warning
      in
      let _ = provider_account_id in
      ( Model.with_toast ~now ~level toast m
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
        ] )
  | Msg.Reply_ma_setup_account_key_replace
      { provider_account_id; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_key")
        ~context:
          (Say.make
             ~ko:("API 키 교체: " ^ provider_account_id)
             ~en:("Rotate API key: " ^ provider_account_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Msg.Reply_ma_setup_account_key_replace { provider_account_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "provider_key")
          ~context:
            (Say.make
               ~ko:("API 키 교체: " ^ provider_account_id)
               ~en:("Rotate API key: " ^ provider_account_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
  | Msg.Reply_ma_setup_account_key_remove { provider_account_id; result = Ok resp } ->
      let _ = provider_account_id in
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:("API 키 계정 삭제됨: " ^ resp.provider_account_id)
             ~en:("Key account removed: " ^ resp.provider_account_id))
          m
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
        ] )
  | Msg.Reply_ma_setup_account_key_remove
      { provider_account_id; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      handle_ma_own_provider_forbidden ~now
        ~source:(Health.Source_runtime "provider_key")
        ~context:
          (Say.make
             ~ko:("API 키 삭제: " ^ provider_account_id)
             ~en:("Remove API key: " ^ provider_account_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Msg.Reply_ma_setup_account_key_remove { provider_account_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "provider_key")
          ~context:
            (Say.make
               ~ko:("API 키 삭제: " ^ provider_account_id)
               ~en:("Remove API key: " ^ provider_account_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
  | Msg.Reply_auth_keepers (Ok rows) ->
      let personal_keepers =
        Personal_keepers_store.apply_keepers ~observed_at:now rows
          m.personal_keepers
      in
      let next = { m with personal_keepers } in
      let follow_cmds =
        if
          Model.is_personal_keepers_mode next
          && Nav.equal_workspace next.nav.workspace Nav.Keepers
          && Option.is_none next.nav.overlay
        then View_fetches.fetches_for_current_view next
        else []
      in
      (next, follow_cmds)
  | Msg.Reply_auth_keepers
      (Error (Msg.Http_error { status = 403; _ } as err)) ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:(Say.make ~ko:"개인 키퍼 목록 조회" ~en:"Personal keepers fetch")
        ~toast:
          (Some
             ( Model.Toast_warning
             , Say.make
                 ~ko:"개인 키퍼 관리 권한 부족 (HTTP 403) — manage_own_keeper 스코프가 필요합니다"
                 ~en:"Personal keeper access denied (HTTP 403) — PAT lacks manage_own_keeper scope"
             ))
        err m
  | Msg.Reply_auth_keepers (Error err) ->
      read_err_reply
        ~fail:(fun { settle_failed_read } m' ->
          {
            m' with
            personal_keepers =
              {
                m'.personal_keepers with
                keepers = settle_failed_read m'.personal_keepers.keepers;
              };
          })
        ~source:(Health.Source_runtime "personal_keepers")
        ~ko:"개인 키퍼 목록 조회" ~en:"Personal keepers fetch" err
  | Msg.Reply_auth_keeper_create { keeper_id = _; result = Ok made } ->
      let toast =
        match made.record with
        | Wire_personal_keepers.Record_made ->
            Say.make
              ~ko:("개인 키퍼 생성됨: " ^ made.keeper_id)
              ~en:("Personal keeper created: " ^ made.keeper_id)
        | Wire_personal_keepers.Record_existing ->
            Say.make
              ~ko:("이미 존재하는 개인 키퍼: " ^ made.keeper_id)
              ~en:("Personal keeper already exists: " ^ made.keeper_id)
      in
      let personal_keepers =
        Personal_keepers_store.select_keeper_by_id made.keeper_id
          m.personal_keepers
      in
      ( Model.with_toast ~now ~level:Model.Toast_success toast
          { m with personal_keepers }
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers } ] )
  | Msg.Reply_auth_keeper_create
      { keeper_id; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:
          (Say.make
             ~ko:("개인 키퍼 생성: " ^ keeper_id)
             ~en:("Create personal keeper: " ^ keeper_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Msg.Reply_auth_keeper_create { keeper_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("개인 키퍼 생성: " ^ keeper_id)
               ~en:("Create personal keeper: " ^ keeper_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
  | Msg.Reply_auth_keeper_assign
      { keeper_id = _; runtime_id = _; result = Ok assigned } ->
      let toast =
        match assigned.record with
        | Wire_personal_keepers.Record_assigned ->
            Say.make
              ~ko:
                (Printf.sprintf "런타임 배정됨: %s -> %s" assigned.keeper_id
                   assigned.runtime_id)
              ~en:
                (Printf.sprintf "Runtime assigned: %s -> %s" assigned.keeper_id
                   assigned.runtime_id)
        | Wire_personal_keepers.Record_assign_existing ->
            Say.make
              ~ko:
                (Printf.sprintf "이미 배정된 런타임: %s -> %s" assigned.keeper_id
                   assigned.runtime_id)
              ~en:
                (Printf.sprintf "Runtime already assigned: %s -> %s"
                   assigned.keeper_id assigned.runtime_id)
      in
      let personal_keepers =
        Personal_keepers_store.set_requested_conversation None m.personal_keepers
      in
      ( Model.with_toast ~now ~level:Model.Toast_success toast
          { m with personal_keepers }
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers };
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_auth_keeper_conversation
                  { keeper_id = assigned.keeper_id; conversation_id = None };
            };
        ] )
  | Msg.Reply_auth_keeper_assign
      { keeper_id; runtime_id = _; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:
          (Say.make
             ~ko:("런타임 배정: " ^ keeper_id)
             ~en:("Assign runtime: " ^ keeper_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Msg.Reply_auth_keeper_assign
      { keeper_id; runtime_id = _; result = Error err } ->
      let next, cmds =
        record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("런타임 배정: " ^ keeper_id)
               ~en:("Assign runtime: " ^ keeper_id))
          err m
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_keepers } ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
  | Msg.Reply_auth_keeper_conversation
      { keeper_id; conversation_id; result = Ok snap } ->
      let matches_selection =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && Option.equal String.equal
             m.personal_keepers.requested_conversation_id conversation_id
      in
      if not matches_selection then (m, [])
      else
        let pk0 =
          Personal_keepers_store.apply_conversation ~observed_at:now ~keeper_id
            snap m.personal_keepers
        in
        let personal_keepers, followup_cmds =
          match conversation_id with
          | None -> (
              match
                Personal_keepers_store.fallback_history_conversation_id pk0
              with
              | Some hist_cid ->
                  ( Personal_keepers_store.set_requested_conversation
                      (Some hist_cid) pk0
                  , [
                      Cmd.Http_get
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Get_auth_keeper_conversation
                              { keeper_id; conversation_id = Some hist_cid };
                        };
                    ] )
              | None -> (pk0, []))
          | Some _ -> (pk0, [])
        in
        ({ m with personal_keepers }, followup_cmds)
  | Msg.Reply_auth_keeper_conversation
      {
        keeper_id;
        conversation_id;
        result = Error (Msg.Http_error { status = 403; _ } as err);
      } ->
      let matches_selection =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && Option.equal String.equal
             m.personal_keepers.requested_conversation_id conversation_id
      in
      if not matches_selection then (m, [])
      else if Observed.is_value m.personal_keepers.keepers then
        let detail =
          Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
        in
        let summary =
          Say.concat ~sep:": "
            [
              Say.make
                ~ko:("개인 키퍼 대화 조회: " ^ keeper_id)
                ~en:("Personal conversation fetch: " ^ keeper_id);
              Msg.http_error_summary err;
            ]
        in
        let incidents, _ =
          Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
            ~source:(Health.Source_runtime "personal_keepers") ~summary ~detail
            ~status:Health.Resolved m.incidents
        in
        let personal_keepers =
          Personal_keepers_store.mark_conversation_forbidden ~at:now
            ~reason:detail m.personal_keepers
        in
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make
               ~ko:"대화 조회 권한 부족 (HTTP 403) — read_state 및 manage_own_keeper 스코프 필요"
               ~en:"Conversation read denied (HTTP 403) — requires read_state and manage_own_keeper")
            { m with incidents; personal_keepers }
        , [] )
      else
        handle_ma_own_keeper_forbidden ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("개인 키퍼 대화 조회: " ^ keeper_id)
               ~en:("Personal conversation fetch: " ^ keeper_id))
          ~toast:None err m
  | Msg.Reply_auth_keeper_conversation
      { keeper_id; conversation_id; result = Error err } ->
      let matches_selection =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && Option.equal String.equal
             m.personal_keepers.requested_conversation_id conversation_id
      in
      if not matches_selection then (m, [])
      else
        read_err_reply
          ~fail:(fun { settle_failed_read } m' ->
            (* Another keeper's cached conversation is not this read's
               value, so the failure settles as if the slot held nothing. *)
            let held =
              match Observed.to_option m'.personal_keepers.conversation with
              | Some (ckid, _) when not (String.equal ckid keeper_id) ->
                  Observed.unreported
              | Some _ | None -> m'.personal_keepers.conversation
            in
            let conversation = settle_failed_read held in
            {
              m' with
              personal_keepers = { m'.personal_keepers with conversation };
            })
          ~source:(Health.Source_runtime "personal_keepers")
          ~ko:("개인 키퍼 대화 조회: " ^ keeper_id)
          ~en:("Personal conversation fetch: " ^ keeper_id)
          err
  | Msg.Reply_auth_keeper_conversation_start
      { keeper_id = _; result = Ok started } ->
      let personal_keepers =
        Personal_keepers_store.set_requested_conversation None m.personal_keepers
      in
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:("새 대화 시작됨: " ^ started.conversation_id)
             ~en:("Started new conversation: " ^ started.conversation_id))
          { m with personal_keepers }
      in
      ( next
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_auth_keeper_conversation
                  { keeper_id = started.keeper_id; conversation_id = None };
            };
        ] )
  | Msg.Reply_auth_keeper_conversation_start
      { keeper_id; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      handle_ma_own_keeper_forbidden ~now
        ~source:(Health.Source_runtime "personal_keepers")
        ~context:
          (Say.make
             ~ko:("새 대화 시작: " ^ keeper_id)
             ~en:("Start new conversation: " ^ keeper_id))
        ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
        err m
  | Msg.Reply_auth_keeper_conversation_start { keeper_id; result = Error err } ->
      let next0 =
        match err with
        | Msg.Decode_error _ ->
            {
              m with
              personal_keepers =
                Personal_keepers_store.set_requested_conversation None
                  m.personal_keepers;
            }
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> m
      in
      let next, cmds =
        record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("새 대화 시작: " ^ keeper_id)
               ~en:("Start new conversation: " ^ keeper_id))
          err next0
      in
      let refresh_cmds =
        match err with
        | Msg.Decode_error _ ->
            [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Get_auth_keeper_conversation
                      { keeper_id; conversation_id = None };
                };
            ]
        | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Http_error _ -> []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
  | Msg.Reply_auth_keeper_turn { keeper_id; message; result = Ok ans } ->
      let personal_keepers =
        Personal_keepers_store.finish_turn_ok ~keeper_id ~message ans
          m.personal_keepers
      in
      let level, toast, refresh_cmds =
        match ans.recording with
        | Wire_personal_keepers.Turn_recorded { conversation_id; continued } ->
            let mode = if continued then "continued" else "new" in
            ( Model.Toast_success
            , Say.make
                ~ko:
                  (Printf.sprintf "응답 완료 (%s · %s)" ans.model conversation_id)
                ~en:
                  (Printf.sprintf "Turn answered (%s · %s · %s)" ans.model
                     conversation_id mode)
            , [
                Cmd.Http_get
                  {
                    epoch = m.epoch;
                    req =
                      Cmd.Get_auth_keeper_conversation
                        { keeper_id; conversation_id = None };
                  };
              ] )
        | Wire_personal_keepers.Turn_ephemeral ->
            ( Model.Toast_warning
            , Say.make
                ~ko:
                  (Printf.sprintf
                     "응답 수신됨 (%s · 기록되지 않음 / 일시 응답)" ans.model)
                ~en:
                  (Printf.sprintf
                     "Answer received (%s · unrecorded / ephemeral)" ans.model)
            , [] )
      in
      ( Model.with_toast ~now ~level toast { m with personal_keepers }
      , refresh_cmds )
  | Msg.Reply_auth_keeper_turn
      { keeper_id; message = _; result = Error (Msg.Http_error { status = 403; _ } as err) } ->
      let detail =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let personal_keepers =
        Personal_keepers_store.finish_turn_error ~keeper_id ~reason:detail
          m.personal_keepers
      in
      let m1 = { m with personal_keepers } in
      (match api_error_other_code err with
      | Some ("turn_refused" | "native_tools_refused") ->
          let next, cmds =
            record_http_incident ~now
              ~source:(Health.Source_runtime "personal_keepers")
              ~context:
                (Say.make
                   ~ko:("개인 키퍼 턴 전송: " ^ keeper_id)
                   ~en:("Personal keeper turn: " ^ keeper_id))
              err m1
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds )
      | Some _ | None ->
          handle_ma_own_keeper_forbidden ~now
            ~source:(Health.Source_runtime "personal_keepers")
            ~context:
              (Say.make
                 ~ko:("개인 키퍼 턴 전송: " ^ keeper_id)
                 ~en:("Personal keeper turn: " ^ keeper_id))
            ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
            err m1)
  | Msg.Reply_auth_keeper_turn { keeper_id; message; result = Error err } ->
      let conversation_changed =
        match err with
        | Msg.Http_error { status = 409; _ } ->
            Option.equal String.equal (api_error_other_code err)
              (Some "conversation_changed")
        | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _
        | Msg.Workspace_mismatch _ -> false
      in
      let conflict_notice =
        Say.make
          ~ko:"현재 대화가 바뀌어 초안을 저장했어요. 대화를 확인한 뒤 [s]로 초안을 여세요."
          ~en:"The current conversation changed. Review it, then press [s] to reopen your saved draft."
      in
      let detail =
        if conversation_changed then Say.resolve m.lang conflict_notice
        else Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let should_reload_conv =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && (match err with
           | Msg.Decode_error _ | Msg.Transport _ -> true
           | Msg.Http_error { status; _ }
             when status >= 500 || status = 409 || status = 429
                  || Option.equal String.equal (api_error_other_code err)
                       (Some "answer_unrecorded") ->
               true
           | Msg.Http_error _ | Msg.Workspace_mismatch _ -> false)
      in
      let personal_keepers =
        let pk0 =
          if conversation_changed then
            Personal_keepers_store.finish_turn_conflict ~keeper_id ~message
              ~reason:detail m.personal_keepers
          else
            Personal_keepers_store.finish_turn_error ~keeper_id ~reason:detail
              m.personal_keepers
        in
        if should_reload_conv then
          Personal_keepers_store.set_requested_conversation None pk0
        else pk0
      in
      let next, cmds =
        record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("개인 키퍼 턴 전송: " ^ keeper_id)
               ~en:("Personal keeper turn: " ^ keeper_id))
          err { m with personal_keepers }
      in
      let refresh_cmds =
        if should_reload_conv then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( (if conversation_changed then
           Model.with_toast ~now ~level:Model.Toast_warning conflict_notice next
         else Model.with_toast ~now ~level:Model.Toast_error
             (Msg.http_error_summary err) next)
      , cmds @ refresh_cmds )
  | Msg.Reply_auth_keeper_conversation_delete
      { keeper_id; conversation_id = _; result = Ok del } ->
      let vendor_say =
        Wire_personal_keepers.vendor_copy_outcome_say del.vendor_copy
      in
      let notice =
        Printf.sprintf "%s · %s" del.conversation_id
          (Say.resolve m.lang vendor_say)
      in
      let personal_keepers =
        m.personal_keepers
        |> Personal_keepers_store.disarm_delete
        |> Personal_keepers_store.finish_delete_in_flight
        |> Personal_keepers_store.set_delete_notice (Some notice)
        |> Personal_keepers_store.set_requested_conversation None
      in
      let level =
        match del.vendor_copy with
        | Wire_personal_keepers.Vendor_copy_may_remain -> Model.Toast_warning
        | Wire_personal_keepers.Vendor_copy_removed
        | Wire_personal_keepers.Vendor_copy_none ->
            Model.Toast_success
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "대화 삭제됨 (%s) · %s" del.conversation_id
               (Say.resolve Say.Lang_ko vendor_say))
          ~en:
            (Printf.sprintf "Conversation deleted (%s) · %s" del.conversation_id
               (Say.resolve Say.Lang_en vendor_say))
      in
      ( Model.with_toast ~now ~level toast { m with personal_keepers }
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_auth_keeper_conversation
                  { keeper_id; conversation_id = None };
            };
        ] )
  | Msg.Reply_auth_keeper_conversation_delete
      {
        keeper_id;
        conversation_id;
        result = Error (Msg.Http_error { status = 503; _ } as err);
      }
    when Option.equal String.equal (api_error_other_code err)
           (Some "conversation_not_deleted") ->
      let notice =
        Say.resolve m.lang
          (Say.make
             ~ko:
               (Printf.sprintf
                  "삭제 실패 (%s · 503 conversation_not_deleted) · [d]로 재시도 가능"
                  conversation_id)
             ~en:
               (Printf.sprintf
                  "Deletion failed (%s · 503 conversation_not_deleted) · press [d] to retry"
                  conversation_id))
      in
      let personal_keepers =
        m.personal_keepers
        |> Personal_keepers_store.disarm_delete
        |> Personal_keepers_store.finish_delete_in_flight
        |> Personal_keepers_store.set_delete_notice (Some notice)
        |> Personal_keepers_store.set_requested_conversation None
      in
      let next, cmds =
        record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("대화 삭제 실패: " ^ conversation_id)
               ~en:("Conversation delete failed: " ^ conversation_id))
          err { m with personal_keepers }
      in
      (* CRITICAL: reload WITHOUT conversation_id because a deletion-failed
         conversation returns 404 when queried directly by conversation_id. *)
      let reload_cmd =
        Cmd.Http_get
          {
            epoch = m.epoch;
            req =
              Cmd.Get_auth_keeper_conversation
                { keeper_id; conversation_id = None };
          }
      in
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:
               (Printf.sprintf
                  "대화 삭제 실패 (%s): 서버에서 삭제를 완료하지 못했습니다 — 목록 재조회 중"
                  conversation_id)
             ~en:
               (Printf.sprintf
                  "Conversation deletion failed (%s): reloading keeper conversations"
                  conversation_id))
          next
      , cmds @ [ reload_cmd ] )
  | Msg.Reply_auth_keeper_conversation_delete
      {
        keeper_id = _;
        conversation_id;
        result = Error (Msg.Http_error { status = 403; _ } as err);
      } ->
      let personal_keepers =
        m.personal_keepers
        |> Personal_keepers_store.disarm_delete
        |> Personal_keepers_store.finish_delete_in_flight
      in
      let m1 = { m with personal_keepers } in
      (match api_error_other_code err with
      | Some "deletion_refused" ->
          let next, cmds =
            record_http_incident ~now
              ~source:(Health.Source_runtime "personal_keepers")
              ~context:
                (Say.make
                   ~ko:("대화 삭제 거부: " ^ conversation_id)
                   ~en:("Conversation delete refused: " ^ conversation_id))
              err m1
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds )
      | Some _ | None ->
          handle_ma_own_keeper_forbidden ~now
            ~source:(Health.Source_runtime "personal_keepers")
            ~context:
              (Say.make
                 ~ko:("대화 삭제: " ^ conversation_id)
                 ~en:("Delete conversation: " ^ conversation_id))
            ~toast:(Some (Model.Toast_error, Msg.http_error_summary err))
            err m1)
  | Msg.Reply_auth_keeper_conversation_delete
      { keeper_id; conversation_id; result = Error err } ->
      let should_reload_conv =
        Option.equal String.equal
          (Personal_keepers_store.selected_keeper_id m.personal_keepers)
          (Some keeper_id)
        && (match err with
           | Msg.Decode_error _ | Msg.Transport _ -> true
           | Msg.Workspace_mismatch _ | Msg.Http_error _ -> false)
      in
      let personal_keepers =
        let pk0 =
          m.personal_keepers
          |> Personal_keepers_store.disarm_delete
          |> Personal_keepers_store.finish_delete_in_flight
        in
        if should_reload_conv then
          Personal_keepers_store.set_requested_conversation None pk0
        else pk0
      in
      let next, cmds =
        record_http_incident ~now
          ~source:(Health.Source_runtime "personal_keepers")
          ~context:
            (Say.make
               ~ko:("대화 삭제: " ^ conversation_id)
               ~en:("Delete conversation: " ^ conversation_id))
          err { m with personal_keepers }
      in
      let refresh_cmds =
        if should_reload_conv then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_auth_keeper_conversation
                    { keeper_id; conversation_id = None };
              };
          ]
        else []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds @ refresh_cmds )
  | Msg.Reply_setup_login_cancel { login_id; result = Ok () } ->
      let m1 = close_setup_login_input ~login_id m in
      let runtime = Runtime_store.mark_setup_login_input_ready false m1.runtime in
      let next =
        Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:("로그인 취소 요청됨: " ^ login_id)
             ~en:("Login cancellation requested: " ^ login_id))
          { m1 with runtime }
      in
      ( next
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_setup_login_status { login_id } } ] )
  | Msg.Reply_setup_login_cancel
      { login_id; result = Error (Msg.Http_error { status = 403; _ } as err) }
    when Rbac.is_allowed m.auth_session Rbac.Manage_own_provider ->
      let detail = Msg.http_error_detail err in
      let context =
        Say.make
          ~ko:("로그인 취소: " ^ login_id)
          ~en:("Cancel login: " ^ login_id)
      in
      let summary = Say.concat ~sep:": " [ context; Msg.http_error_summary err ] in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
          ~source:(Health.Source_runtime "setup_login") ~summary ~detail
          ~status:Health.Resolved m.incidents
      in
      let account =
        Account_store.mark_own_provider_forbidden ~at:now ~reason:detail m.account
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) { m with incidents; account }
      , [] )
  | Msg.Reply_setup_login_cancel { login_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "setup_login")
          ~context:
            (Say.make
               ~ko:("로그인 취소: " ^ login_id)
               ~en:("Cancel login: " ^ login_id))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_dashboard_shell (Ok shell) ->
      let freshness, fleet0 =
        match shell.generated_at_unix with
        | Some ts when ts > m.freshness.last_wall_unix ->
            ( { m.freshness with last_wall_unix = ts }
            , Fleet_store.set_wall_unix ts m.fleet )
        | Some _ | None -> (m.freshness, m.fleet)
      in
      let m1 =
        {
          m with
          freshness;
          fleet = Fleet_store.apply_shell ~observed_at:now shell fleet0;
        }
        |> Model.sync_effective_scorecard ~now
      in
      (m1, [])
  | Msg.Reply_dashboard_shell (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_store.t) ->
               { x with shell = settle_failed_read x.shell })))
        ~source:Health.Source_client_http ~ko:"대시보드 셸 조회"
        ~en:"Dashboard shell fetch" err
  | Msg.Reply_keepers_roster { started_at; _ }
      when not (Fleet_store.current_roster_read ~started_at m.fleet) -> (m, [])
  | Msg.Reply_keepers_roster { started_at; result = Ok (roster, extras, observer_instance_id) } ->
      (match expected_keeper_observer, observer_instance_id with
       | Some previous, Some observed when not (String.equal previous observed) ->
           handle_workspace_mismatch ~now ~expected:expected_keeper_observer ~observed:observer_instance_id
             ~message:"Keeper roster workspace changed" m
       | None, (Some _ | None) | Some _, (Some _ | None) ->
           let replace_turns = Fleet_store.turns_owner_changed ~observer_instance_id m.fleet in
           let fleet =
             if replace_turns then Fleet_store.clear_turns_scope ~since:now m.fleet
             else m.fleet
           in
           let next, cmds = roster_updated
             (Fleet_store.observe_roster ~observer_instance_id ~started_at
                ~observed_at:now roster extras fleet) in
           if replace_turns then
             next, Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_keeper_turns } :: cmds
           else next, cmds)
  | Msg.Reply_keepers_roster { result = Error err; _ } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_store.t) ->
               { x with keepers = settle_failed_read x.keepers })))
        ~source:Health.Source_client_http ~ko:"키퍼 목록 조회"
        ~en:"Keepers roster fetch" err
  | Msg.Reply_keeper_row { observer_instance_id; _ }
      when not (Option.equal String.equal (Some observer_instance_id)
                  (Fleet_store.roster_observer_instance_id m.fleet))
           || Option.exists (fun current -> not (String.equal observer_instance_id current))
                m.server_identity.observer_instance_id -> (m, [])
  | Msg.Reply_keeper_row { keeper; started_at; _ }
      when not (Fleet_store.current_keeper_row_read ~keeper ~started_at m.fleet) -> (m, [])
  | Msg.Reply_keeper_row { keeper; started_at; result = Ok row; _ } ->
      roster_updated (Fleet_store.observe_keeper_row ~keeper ~started_at row m.fleet)
  | Msg.Reply_keeper_row { started_at; result = Error err; _ } ->
      let next, cmds = err_reply
        ~fail:(on_fleet (Fleet_store.require_roster_read ~since:started_at))
        ~source:Health.Source_client_http ~ko:"키퍼 행 조회" ~en:"Keeper row fetch" err in
      (match err with
       | Msg.Workspace_mismatch _ -> (next, cmds)
       | Msg.Http_error _ | Msg.Decode_error _ | Msg.Transport _ ->
           (next, Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_keepers_roster } :: cmds))
  | Msg.Reply_execution_enrichments enrichments ->
      let next =
        {
          m with
          fleet =
            Fleet_store.apply_execution_enrichments ~observed_at:now enrichments
              m.fleet;
        }
        |> refresh_sandboxes_fallback ~now
        |> Model.sync_effective_scorecard ~now
      in
      (next, [])
  | Msg.Reply_keeper_turns { started_at; _ }
      when not (Fleet_store.current_turns_scope ~started_at m.fleet) -> (m, [])
  | Msg.Reply_keeper_turns { result = Ok (rows, observer_instance_id); _ } ->
      let expected =
        match expected_keeper_observer with
        | Some _ as owner -> owner
        | None -> m.fleet.turns_observer_instance_id
      in
      (match expected, observer_instance_id with
       | Some previous, Some observed when not (String.equal previous observed) ->
           handle_workspace_mismatch ~now ~expected ~observed:observer_instance_id
             ~message:"Keeper turns workspace changed" m
       | None, (Some _ | None) | Some _, (Some _ | None) ->
           (* The Owner slot may be idle while this client's operation still has
              unread chunks. Its stream and journal settle the exact request. *)
           continue_turn_refresh
             ({ m with fleet = Fleet_store.apply_turns ?observer_instance_id ~observed_at:now rows m.fleet }, []))
  | Msg.Reply_keeper_turns { result = Error err; _ } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_store.t) ->
               { x with
                 turns = settle_failed_read x.turns;
                 turns_background_refresh = false;
                 turns_refresh_queued = false;
               })))
        ~source:Health.Source_client_http ~ko:"키퍼 턴 상태 조회"
        ~en:"Keeper turns fetch" err
      |> continue_turn_refresh
  | Msg.Reply_keeper_turn_records { keeper; result = Ok records } ->
      ( {
          m with
          fleet =
            Fleet_store.set_turn_records ~keeper
              (Observed.settle
                 (Observed.answer ~observed_at:now records)
                 (Fleet_store.turn_records_for ~keeper m.fleet))
              m.fleet;
        }
      , [] )
  | Msg.Reply_keeper_turn_records { keeper; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_fleet (fun (x : Fleet_store.t) ->
               Fleet_store.set_turn_records ~keeper
                 (settle_failed_read (Fleet_store.turn_records_for ~keeper x))
                 x)))
        ~source:(Health.Source_keeper keeper) ~ko:"턴 기록 조회"
        ~en:"Turn records fetch" err
  | Msg.Reply_chat_queue { keeper; requested_at; operations; running_batch; result } ->
      let prior = Fleet_store.chat_queue_for ~keeper m.fleet in
      let previous = match prior.read with
        | Observed.Loading { since_ns; _ } -> Some since_ns
        | Observed.Value { observed_at; _ } -> Some observed_at
        | Observed.Failed { at; _ } -> Some at
        | Observed.Unreported | Observed.Absent -> None in
      if Option.fold ~none:false ~some:(fun stamp -> Clock.Mono.compare stamp requested_at > 0) previous
      then (m, [])
      else
        let set read =
          (* A later inventory can positively identify a submission whose exact
             lookup previously found no operation. Replayed rows from an older
             read cannot displace that newer absence observation. *)
          let recorded = List.fold_left (fun ids (operation : Wire_fleet.chat_operation) ->
              Fleet_store.String_set.add (Keeper_chat_operation.Operation_id.to_string operation.id) ids)
              Fleet_store.String_set.empty operations in
          let drafts = List.fold_left (fun drafts (tx : Drafts.pending_message) ->
              let id = Option.value tx.operation_id ~default:tx.request_id in
              if tx.state = Drafts.No_operation_record && Clock.Mono.compare requested_at tx.updated_at >= 0
                 && Fleet_store.String_set.mem id recorded
              then Drafts.mark_queued ~now ~request_id:tx.request_id ~operation_id:(Some id) drafts
              else drafts) m.drafts (Drafts.pending_txs_for_keeper ~keeper m.drafts) in
          { m with drafts; fleet = Fleet_store.set_chat_queue ~keeper { operations; running_batch; read } m.fleet } in
        (match result with
         | None ->
             (* A partial page: the read that began at [requested_at] is still
                out, and the executor gives the next page a timeout of its own. *)
             let next_page = Cmd.read_of_get ~epoch:m.epoch ~now (Cmd.Get_chat_queue { keeper }) in
             let read =
               Observed.read ~epoch:m.epoch ~since_ns:requested_at
                 ~deadline_ns:next_page.deadline_ns
             in
             (set (Observed.extend read (Fleet_store.queue_read_slot prior)), [])
         | Some (Ok ()) ->
             let held = (Fleet_store.chat_queue_for ~keeper m.fleet).read in
             ( set (Observed.settle (Observed.answer ~observed_at:requested_at ()) held),
               [] )
         | Some (Error err) ->
             let read =
               Observed.settle
                 (Observed.answer_failed
                    (Msg.read_failure ~request:(Say.make ~ko:"채팅 대기열 조회" ~en:"Chat queue fetch")
                       ~at:requested_at err))
                 (Fleet_store.queue_read_slot prior)
             in
             let operations, running_batch =
               match err with
               | Msg.Workspace_mismatch _ | Msg.Http_error { status = (401 | 403); _ } -> ([], None)
               | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
                   (* The empty terminator proves an empty queue on success. On a
                      failed read, no rows means the first page never arrived. *)
                   (match operations with
                    | [] -> (prior.operations, prior.running_batch)
                    | _ :: _ -> (operations, running_batch))
             in
             let fleet = Fleet_store.set_chat_queue ~keeper { operations; running_batch; read } m.fleet in
             record_http_incident ~now ~source:(Health.Source_keeper keeper)
               ~context:(Say.make ~ko:"대기열 조회" ~en:"Chat queue read") err { m with fleet })
  | Msg.Reply_chat_absence { keeper; operation_id; requested_at } ->
      let drafts = Drafts.mark_operation_absent ~keeper ~operation_id ~now ~requested_at m.drafts in
      ({ m with drafts }, [])
  | Msg.Reply_chat_status { keeper; operation_id; requested_at; result = Ok operation } ->
      let tx = Drafts.pending_txs_for_keeper ~keeper m.drafts
        |> List.find_opt (fun (tx : Drafts.pending_message) ->
             String.equal operation_id (Option.value tx.operation_id ~default:tx.request_id)) in
      (match tx with
       | None -> (m, [])
       | Some tx ->
           let request_id = tx.request_id in
           let drafts = match operation.state with
             | Keeper_chat_operation.State_name.Succeeded ->
                 Drafts.mark_delivered ~now ~request_id ~keeper ~body:tx.body m.drafts
             | Failed ->
                 let reason = Option.value operation.failure_detail ~default:"Operation failed" in
                 Drafts.mark_failed_retryable ~now ~request_id ~reason m.drafts
             | Cancelled ->
                 Drafts.mark_failed_retryable ~now ~request_id ~reason:"Operation cancelled" m.drafts
             | Queued | Running when tx.state = Drafts.No_operation_record &&
                                     Clock.Mono.compare requested_at tx.updated_at < 0 -> m.drafts
             | Queued -> Drafts.mark_queued ~now ~request_id ~operation_id:(Some operation_id) m.drafts
             | Running -> Drafts.mark_accepted ~now ~request_id ~operation_id:(Some operation_id) m.drafts in
           let drafts =
             match operation.batch_execution_id with
             | Some id when String.equal operation_id (Keeper_chat_operation.Operation_id.to_string operation.id) ->
                 Drafts.note_batch_execution ~request_id id drafts
             | Some _ | None -> drafts
           in
           ({ m with drafts }, []))
  | Msg.Reply_chat_status { keeper; result = Error err; _ } ->
      record_http_incident ~now ~source:(Health.Source_keeper keeper)
        ~context:(Say.make ~ko:"대화 요청 상태 조회" ~en:"Chat operation read") err m
  | Msg.Reply_chat_history { keeper; result = Ok page } ->
      let fleet =
        Fleet_store.apply_chat_history ~observed_at:now ~keeper page m.fleet
      in
      let drafts =
        confirm_pending_txs_from_history ~now ~keeper page m.drafts
      in
      let next = { m with fleet; drafts } in
      (* The failure rows of a cut reply are known only once the history has
         landed, so the reply asks for their journals. If tools are already
         expanded, also hydrate recent visible tool results on demand. *)
      let next, tool_cmds =
        View_fetches.hydrate_chat_tool_results ~keeper next
      in
      (next, View_fetches.cut_reply_fetches ~keeper next @ tool_cmds)
  | Msg.Reply_chat_history { keeper; result = Error err } ->
      let request = Say.make ~ko:"대화 이력 조회" ~en:"Chat history fetch" in
      let failure = Msg.read_failure ~request ~at:now err in
      let fleet = Fleet_store.mark_chat_history_failed ~keeper ~failure m.fleet in
      record_http_incident ~now ~source:(Health.Source_keeper keeper)
        ~context:request err { m with fleet }
  | Msg.Reply_chat_operation_events { keeper; operation_id; from; result } -> (
      let slot = Fleet_store.cut_reply_for ~keeper ~operation_id m.fleet in
      (* A page counts only as the answer to the page the slot waits for. A
         second request for the same page, sent before the first answered,
         must not append its text again. *)
      let answers_slot =
        match Cut_reply.pending_page slot with
        | Some pending -> Wire_chat_journal.equal_from pending from
        | None -> false
      in
      let set_slot obs (m : Model.t) =
        if answers_slot then
          on_fleet (Fleet_store.set_cut_reply ~keeper ~operation_id obs) m
        else m
      in
      match result with
      | Ok page ->
          if answers_slot then
            let prev =
              Option.value (Observed.to_option slot) ~default:Cut_reply.start
            in
            match Cut_reply.apply_page_checked page prev with
            | Ok cut ->
                let next =
                  set_slot
                    (Observed.settle (Observed.answer ~observed_at:now cut) slot)
                    m
                in
                let cmds =
                  match Cut_reply.next_page cut with
                  | Some from ->
                      [
                        Cmd.Http_get
                          {
                            epoch = next.epoch;
                            req =
                              Cmd.Get_chat_operation_events
                                { keeper; operation_id; from };
                          };
                      ]
                  | None -> []
                in
                (next, cmds)
            | Error err ->
                let detail = Cut_reply.page_error_to_string err in
                let http_err = Msg.Transport (Health.Protocol_error detail) in
                err_reply
                  ~fail:
                    (set_slot
                       (Observed.failed ~reason:detail ~retryable:false ~at:now))
                  ~source:(Health.Source_keeper keeper) ~ko:"끊긴 답장 조회"
                  ~en:"Cut reply fetch" http_err
          else (m, [])
      (* 410 is the route's [journal_pruned]: the operation ended and the
         server keeps no journal for it, so there is nothing to show now or
         later (Server_keeper_chat_public_error.status maps only
         Journal_pruned to Gone). *)
      | Error (Msg.Http_error { status = 410; _ }) ->
          ( set_slot
              (Observed.settle
                 (Observed.answer ~observed_at:now Cut_reply.no_journal)
                 slot)
              m,
            [] )
      | Error
          (( Msg.Http_error _
           | Msg.Transport _
           | Msg.Workspace_mismatch _
           | Msg.Decode_error _ ) as err) ->
          (* A reply for a page the slot no longer waits for changes nothing
             and records no incident. A workspace mismatch is the exception:
             it is about the workspace, not about this slot. *)
          let about_workspace =
            match err with
            | Msg.Workspace_mismatch _ -> true
            | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ -> false
          in
          if answers_slot || about_workspace then
            let continuation_refused =
              match from, err with
              | Wire_chat_journal.After _, Msg.Http_error { status = 400; body; _ } ->
                String.length body <= Wire_common.max_error_json_parse_bytes
                && Option.is_some (Keeper_chat_operation_read.cursor_refusal_of_body body)
              | Wire_chat_journal.From_start, _
              | Wire_chat_journal.After _, (Msg.Http_error _ | Msg.Transport _
                  | Msg.Workspace_mismatch _ | Msg.Decode_error _) -> false
            in
            (* The failure replaces the slot, partial read included. A
               failed fetch that kept the partial read stale would ask the
               same page again after every trigger, so a page that fails for
               good would never stop. A retryable failure asks again from the
               start, and the partial read draws nothing meanwhile. *)
            err_reply
              ~fail:
                (set_slot
                   (Observed.failed ~reason:(Msg.http_error_detail err)
                      ~retryable:(continuation_refused || Msg.http_error_retryable err) ~at:now))
              ~source:(Health.Source_keeper keeper) ~ko:"끊긴 답장 조회"
              ~en:"Cut reply fetch" err
          else (m, []))
  | Msg.Reply_turn_interrupt { keeper; target; result = Ok resp } ->
      (* The follow-up turns read refreshes the control token. This older
         POST's receipt can arrive after a new operation has started. *)
      let m, toast_level, toast_msg =
        if resp.signalled then
          ( m
          , Model.Toast_info
          , Say.make
              ~ko:("턴 중단 신호 전송됨: " ^ keeper)
              ~en:("Turn interrupt signalled: " ^ keeper) )
        else
          let m = release_keeper_interrupt ~now ~keeper ~target m in
          if resp.paused then
            ( m
            , Model.Toast_info
            , Say.make
                ~ko:("대기 요청 일시 정지됨: " ^ keeper)
                ~en:("Pending admission paused: " ^ keeper) )
          else
            let detail = Option.value resp.reason ~default:"not_signalled" in
            ( m
            , Model.Toast_warning
            , Say.make
                ~ko:(Printf.sprintf "턴 중단 미적용 (%s): %s" keeper detail)
                ~en:(Printf.sprintf "Turn interrupt not signalled (%s): %s" keeper detail) )
      in
      let next = Model.with_toast ~now ~level:toast_level toast_msg m in
      ( next
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_chat_history { keeper; limit = Some 80; cursor = None };
            };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns };
        ] )
  | Msg.Reply_turn_interrupt { keeper; target; result = Error err } ->
      let m = release_keeper_interrupt ~now ~keeper ~target m in
      let next, inc_cmds =
        record_http_incident ~now ~source:(Health.Source_keeper keeper)
          ~context:(Say.make ~ko:"턴 중단 요청" ~en:"Turn interrupt")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , inc_cmds
        @ [
            Cmd.Http_get
              {
                epoch = next.epoch;
                req =
                  Cmd.Get_chat_history { keeper; limit = Some 80; cursor = None };
              };
            Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_keeper_turns };
          ] )
  | Msg.Reply_keeper_lifecycle
      { keeper; op; req_seq; modal_submission_id; result = Ok reply } -> (
      let matches_modal (modal : Model.inline_modal_state) =
        match modal_submission_id with
        | Some sub_id ->
            modal.submitting
            && Int.equal modal.submission_id sub_id
            && Nav.equal_inline_action_kind modal.kind
                 (Nav.Keeper_lifecycle_form { keeper })
        | None -> false
      in
      let close_matching_modal (m : Model.t) =
        let should_close =
          match m.inline_modal with
          | Some modal -> matches_modal modal
          | None -> false
        in
        if not should_close then m
        else
          let nav =
            match m.nav.overlay with
            | Some (Nav.Inline_action _) ->
                {
                  m.nav with
                  overlay = m.nav.return_overlay;
                  return_overlay = None;
                }
            | Some
                ( Nav.Palette
                | Nav.Account
                | Nav.Settings _
                | Nav.Incidents
                | Nav.Queue_context _
                | Nav.Ask_answer
                | Nav.Help
                | Nav.System_gate _ )
            | None ->
                m.nav
          in
          { m with nav; inline_modal = None }
      in
      let fail_matching_modal ~detail (m : Model.t) =
        let inline_modal =
          Option.map
            (fun (modal : Model.inline_modal_state) ->
              if matches_modal modal then
                { modal with submitting = false; error = Some detail }
              else modal)
            m.inline_modal
        in
        { m with inline_modal }
      in
      let pending_resume = Model.resume_op_id_for ~keeper m in
      let m =
        match op with
        | Wire_fleet.Keeper_resume { operator_operation_id }
          when reply.ok || reply.committed ->
            Model.clear_resume_op_id ~keeper ~operator_operation_id m
        | Wire_fleet.Keeper_boot
        | Wire_fleet.Keeper_shutdown
        | Wire_fleet.Keeper_wakeup
        | Wire_fleet.Keeper_pause
        | Wire_fleet.Keeper_reset
          when reply.ok ->
            Model.clear_resume_op_ids_for_keeper ~keeper ~before_seq:req_seq m
        | Wire_fleet.Keeper_resume _
        | Wire_fleet.Keeper_boot
        | Wire_fleet.Keeper_shutdown
        | Wire_fleet.Keeper_wakeup
        | Wire_fleet.Keeper_pause
        | Wire_fleet.Keeper_reset ->
            m
      in
      let partial_resume =
        match op with
        | Wire_fleet.Keeper_resume { operator_operation_id } when reply.committed && not reply.ok ->
            Some operator_operation_id
        | Wire_fleet.Keeper_resume _ | Wire_fleet.Keeper_boot | Wire_fleet.Keeper_shutdown
        | Wire_fleet.Keeper_wakeup | Wire_fleet.Keeper_pause | Wire_fleet.Keeper_reset -> None
      in
      match partial_resume with
      | Some operator_operation_id ->
        (* A newer successful lifecycle action retires the pinned resume.
           Its late 202 still settles the form that sent it, but only a
           currently pinned operation may start a new boot. *)
        let should_boot =
          Option.equal String.equal pending_resume (Some operator_operation_id)
        in
        let m_inc =
          match reply.error with
          | Some raw ->
              let detail = String.trim raw in
              if String.equal detail "" then m
              else
                Model.with_incident ~source:(Health.Source_keeper keeper)
                  ~summary:
                    (Say.make
                       ~ko:"키퍼 재개 부분 완료(202)"
                       ~en:"Keeper resume committed (202)")
                  ~detail ~status:(if should_boot then Health.Retried else Health.Resolved) m
          | None -> m
        in
        if not should_boot then
          let next = close_matching_modal m_inc in
          (next, View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next)
        else
          let boot_req_seq, m_seq = Model.next_keeper_lifecycle_seq m_inc in
          let next =
            Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:
                   (Printf.sprintf "%s 일시정지 해제 완료 — 부팅 진행 중..." keeper)
                 ~en:(Printf.sprintf "%s resumed — booting online..." keeper))
              m_seq
          in
          ( next
          , Cmd.Http_post
              {
                epoch = next.epoch;
                req =
                  Cmd.Post_keeper_lifecycle
                    {
                      keeper;
                      op = Wire_fleet.Keeper_boot;
                      expected_workspace = None;
                      req_seq = boot_req_seq;
                      modal_submission_id;
                    };
              }
            :: View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next )
      | None when reply.ok ->
        let toast_level, toast_msg =
          match op with
          | Wire_fleet.Keeper_boot when reply.already_live ->
              ( Model.Toast_info
              , Say.make
                  ~ko:
                    (Printf.sprintf
                       "%s은(는) 이미 온라인 상태입니다 (깨우기 전송됨)" keeper)
                  ~en:
                    (Printf.sprintf "%s is already online (wakeup sent)" keeper)
              )
          | Wire_fleet.Keeper_boot ->
              ( Model.Toast_success
              , Say.make
                  ~ko:(Printf.sprintf "%s 온라인 부팅 완료" keeper)
                  ~en:(Printf.sprintf "%s booted online" keeper) )
          | Wire_fleet.Keeper_shutdown when reply.already_absent ->
              ( Model.Toast_info
              , Say.make
                  ~ko:(Printf.sprintf "%s은(는) 이미 오프라인 상태입니다" keeper)
                  ~en:(Printf.sprintf "%s is already offline" keeper) )
          | Wire_fleet.Keeper_shutdown ->
              ( Model.Toast_success
              , Say.make
                  ~ko:(Printf.sprintf "%s 중지(오프라인) 완료" keeper)
                  ~en:(Printf.sprintf "%s shut down (offline)" keeper) )
          | Wire_fleet.Keeper_wakeup ->
              ( Model.Toast_success
              , Say.make
                  ~ko:(Printf.sprintf "%s 깨우기 완료" keeper)
                  ~en:(Printf.sprintf "%s woken up" keeper) )
          | Wire_fleet.Keeper_pause ->
              ( Model.Toast_success
              , Say.make
                  ~ko:(Printf.sprintf "%s 일시정지 완료" keeper)
                  ~en:(Printf.sprintf "%s paused" keeper) )
          | Wire_fleet.Keeper_resume _ ->
              ( Model.Toast_success
              , Say.make
                  ~ko:(Printf.sprintf "%s 재개(온라인) 완료" keeper)
                  ~en:(Printf.sprintf "%s resumed online" keeper) )
          | Wire_fleet.Keeper_reset ->
              ( Model.Toast_success
              , Say.make
                  ~ko:(Printf.sprintf "%s 초기화(리셋) 완료" keeper)
                  ~en:(Printf.sprintf "%s reset complete" keeper) )
        in
        let next =
          m |> close_matching_modal
          |> Model.with_toast ~now ~level:toast_level toast_msg
        in
        (next, View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next)
      | None ->
        let reason =
          Option.value reply.error ~default:"request rejected by server"
        in
        let context =
          match op with
          | Wire_fleet.Keeper_boot ->
              Say.make ~ko:"키퍼 부팅 실패" ~en:"Keeper boot failed"
          | Wire_fleet.Keeper_shutdown ->
              Say.make ~ko:"키퍼 중지 실패" ~en:"Keeper shutdown failed"
          | Wire_fleet.Keeper_wakeup ->
              Say.make ~ko:"키퍼 깨우기 실패" ~en:"Keeper wake failed"
          | Wire_fleet.Keeper_pause ->
              Say.make ~ko:"키퍼 일시정지 실패" ~en:"Keeper pause failed"
          | Wire_fleet.Keeper_resume _ ->
              Say.make ~ko:"키퍼 재개 실패" ~en:"Keeper resume failed"
          | Wire_fleet.Keeper_reset ->
              Say.make ~ko:"키퍼 초기화 실패" ~en:"Keeper reset failed"
        in
        let next =
          m
          |> Model.with_incident ~source:(Health.Source_keeper keeper)
               ~summary:context ~detail:reason ~status:Health.Resolved
          |> fail_matching_modal ~detail:reason
          |> Model.with_toast ~now ~level:Model.Toast_error
               (Say.make
                  ~ko:(Printf.sprintf "%s (%s): %s" context.ko keeper reason)
                  ~en:(Printf.sprintf "%s (%s): %s" context.en keeper reason))
        in
        (next, View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next))
  | Msg.Reply_keeper_lifecycle
      { keeper; op; req_seq = _; modal_submission_id; result = Error err } -> (
      let context =
        match op with
        | Wire_fleet.Keeper_boot ->
            Say.make ~ko:"키퍼 부팅" ~en:"Keeper boot"
        | Wire_fleet.Keeper_shutdown ->
            Say.make ~ko:"키퍼 중지" ~en:"Keeper shutdown"
        | Wire_fleet.Keeper_wakeup ->
            Say.make ~ko:"키퍼 깨우기" ~en:"Keeper wake"
        | Wire_fleet.Keeper_pause ->
            Say.make ~ko:"키퍼 일시정지" ~en:"Keeper pause"
        | Wire_fleet.Keeper_resume _ ->
            Say.make ~ko:"키퍼 재개" ~en:"Keeper resume"
        | Wire_fleet.Keeper_reset ->
            Say.make ~ko:"키퍼 초기화" ~en:"Keeper reset"
      in
      let m_modal =
        match modal_submission_id with
        | None -> m
        | Some sub_id ->
            let inline_modal =
              Option.map
                (fun (modal : Model.inline_modal_state) ->
                  if
                    modal.submitting
                    && Int.equal modal.submission_id sub_id
                    && Nav.equal_inline_action_kind modal.kind
                         (Nav.Keeper_lifecycle_form { keeper })
                  then
                    {
                      modal with
                      submitting = false;
                      error = Some (Msg.http_error_detail err);
                    }
                  else modal)
                m.inline_modal
            in
            { m with inline_modal }
      in
      let next, inc_cmds =
        record_http_incident ~now ~source:(Health.Source_keeper keeper) ~context
          err m_modal
      in
      match err with
      | Msg.Workspace_mismatch _ -> (next, inc_cmds)
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          let summary = Msg.http_error_summary err in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.make
                 ~ko:(Printf.sprintf "%s 실패 (%s): %s" context.ko keeper summary.ko)
                 ~en:(Printf.sprintf "%s failed (%s): %s" context.en keeper summary.en))
              next
          , inc_cmds
            @ View_fetches.keeper_lifecycle_refresh_fetches ~name:keeper next ))
  | Msg.Reply_planning_goals goals ->
      let work =
        Work_store.apply_planning_goals ~observed_at:now goals m.work
        |> Work_store.await_planning_tasks
             ~read:(Cmd.read_of_get ~epoch:m.epoch ~now Cmd.Get_planning)
      in
      (Model.rebuild_attention { m with work }, [])
  | Msg.Reply_planning (Ok planning) ->
      let work = Work_store.apply_planning_tasks ~observed_at:now planning m.work in
      ({ m with work } |> Model.sync_effective_scorecard ~now, [])
  | Msg.Reply_planning (Error (Msg.Planning_goals_failed error)) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun work ->
               let planning =
                 match work.planning with
                 | Observed.Loading _ -> Observed.unreported
                 (* The tasks call never goes out: the planning read ends here. *)
                 | Observed.Value _ as read -> settle_failed_read read
                 | (Observed.Unreported | Observed.Absent | Observed.Failed _) as read ->
                     read
               in
               { work with
                 planning;
                 planning_goals = settle_failed_read (Work_store.goals_read work) })))
        ~source:Health.Source_client_http ~ko:"목표 조회" ~en:"Goals fetch" error
  | Msg.Reply_planning (Error (Msg.Planning_tasks_failed error)) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun work ->
               { work with planning = settle_failed_read work.planning })))
        ~source:Health.Source_client_http ~ko:"연결 작업 조회"
        ~en:"Linked tasks fetch" error
  | Msg.Reply_planning_backlog counts ->
      let work = Work_store.apply_backlog_counts counts m.work in
      ({ m with work } |> Model.sync_effective_scorecard ~now, [])
  | Msg.Reply_verifications { view; generation; result } ->
      let current =
        view = m.work.verification_view && generation = m.work.verification_generation
      in
      let request = Say.make ~ko:"검증 목록 조회" ~en:"Verifications fetch" in
      (match result with
      | Error (Msg.Workspace_mismatch _ as err) ->
          record_http_incident ~now ~source:Health.Source_client_http ~context:request err m
      | Error ((Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) as err) ->
          if not current then (m, [])
          else
            let failure = Msg.read_failure ~request ~at:now err in
            err_reply ~fail:(on_work (Work_store.fail_verifications failure))
              ~source:Health.Source_client_http ~ko:request.ko ~en:request.en err
      | Ok { requests; coverage } ->
          if not current then (m, [])
          else
            match coverage.backlog_issue with
            | Some (Backlog_unreadable raw) ->
                let reason = Chat_transcript.scrub_secrets_in_text raw in
                let failure = Observed.failure ~reason ~retryable:true ~at:now in
                let work = Work_store.fail_verifications ~coverage failure m.work in
                let incidents, _ =
                  Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
                    ~source:Health.Source_client_http
                    ~summary:(Say.make ~ko:"검증 대기열 읽기 실패" ~en:"Verification backlog read failed")
                    ~detail:reason ~status:Health.Resolved m.incidents
                in
                ({ m with work; incidents }, [])
            | Some (Backlog_recovered _) | None ->
                ( { m with work = Work_store.apply_verifications ~coverage ~observed_at:now requests m.work }
                  |> Model.sync_effective_scorecard ~now
                , [] ))
  | Msg.Reply_schedules (Ok scheds) ->
      ( { m with work = Work_store.apply_schedules ~observed_at:now scheds m.work }
      , [] )
  | Msg.Reply_schedules (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with schedules = settle_failed_read x.schedules })))
        ~source:Health.Source_client_http ~ko:"일정 조회"
        ~en:"Schedules fetch" err
  | Msg.Reply_schedule_page (query, result) ->
      if not (Int.equal query.generation m.work.schedule_query.generation) then (m, [])
      else
        (match result with
        | Ok page ->
            let current = Work_store.selected_schedule m.work in
            let work =
              { m.work with schedule_page =
                  Observed.settle (Observed.answer ~observed_at:now page) m.work.schedule_page }
            in
            if not (Nav.equal_work_tab work.active_tab Nav.Work_schedules
                    && Nav.equal_workspace m.nav.workspace Nav.Work)
            then ({ m with work }, [])
            else
              let rows = Work_store.filtered_schedules work in
              let index =
                Option.bind current (fun (row : Wire_work.schedule_row) ->
                    List.find_index
                      (fun (candidate : Wire_work.schedule_row) ->
                        String.equal row.schedule_instance_id candidate.schedule_instance_id)
                      rows)
                |> Option.value ~default:(min work.selected_index (max 0 (List.length rows - 1)))
              in
              let next = { m with work = { work with selected_index = index } } in
              let cmds =
                if Observed.is_stale work.schedule_page then View_fetches.fetches_for_current_view next
                else []
              in
              (next, cmds)
        | Error err ->
            read_err_reply
              ~fail:(fun { settle_failed_read } ->
                on_work (fun (x : Work_store.t) ->
                    { x with schedule_page = settle_failed_read x.schedule_page }))
              ~source:Health.Source_client_http ~ko:"예약 원장 조회"
              ~en:"Schedule ledger fetch" err)
  | Msg.Reply_schedule_history (query, result) ->
      (match m.work.schedule_history with
      | Some (current, row, view) when Int.equal current.generation query.generation ->
          (match result with
          | Ok history ->
              let view = Observed.settle (Observed.answer ~observed_at:now history) view in
              let work = { m.work with schedule_history = Some (current, row, view) } in
              let next = { m with work } in
              let cmds =
                if Observed.is_stale view && Nav.equal_workspace m.nav.workspace Nav.Work
                   && Nav.equal_work_tab work.active_tab Nav.Work_schedules
                then View_fetches.fetches_for_current_view next
                else []
              in
              (next, cmds)
          | Error err ->
              read_err_reply
                ~fail:(fun { settle_failed_read } ->
                  on_work (fun (x : Work_store.t) ->
                      { x with schedule_history = Some (current, row, settle_failed_read view) }))
                ~source:Health.Source_client_http ~ko:"회차 원장 조회"
                ~en:"Schedule run history fetch" err)
      | Some _ | None -> (m, []))
  | Msg.Reply_asks (Ok asks) ->
      let work = Work_store.apply_asks ~observed_at:now asks m.work in
      (Model.rebuild_attention { m with work }, [])
  | Msg.Reply_asks (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with asks = settle_failed_read x.asks })))
        ~source:Health.Source_client_http ~ko:"질문 목록 조회"
        ~en:"Asks fetch" err
  | Msg.Reply_tool_approvals (Ok approvals) ->
      let work =
        Work_store.apply_tool_approvals ~observed_at:now approvals m.work
      in
      (Model.rebuild_attention { m with work }, [])
  | Msg.Reply_tool_approvals (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with tool_approvals = settle_failed_read x.tool_approvals })))
        ~source:Health.Source_client_http ~ko:"도구 승인 대기 조회"
        ~en:"Tool approvals fetch" err
  | Msg.Reply_keeper_items { target; generation; result } ->
      (match m.work.wardrobe with
       | Some (held, obs) when target = held && generation = m.work.wardrobe_generation
                              && Model.wardrobe_target ~keeper:target.keeper m = Some target ->
           let answer = match result with
             | Ok value -> Observed.answer ~observed_at:now value
             | Error err -> Observed.answer_failed (Msg.read_failure
                 ~request:(Say.make ~ko:"장신구 조회" ~en:"Wardrobe") ~at:now err)
           in
           let obs = Observed.settle answer (Observed.without_value obs) in
           let next = { m with work = { m.work with wardrobe = Some (held, obs) } } in
           (next, if Observed.is_stale obs && Result.is_ok result then View_fetches.fetches_for_current_view next else [])
       | Some _ | None -> (m, []))
  | Msg.Reply_candle_ledger (Ok ledger) ->
      ( {
          m with
          work = Work_store.apply_candle_ledger ~observed_at:now ledger m.work;
        }
      , [] )
  | Msg.Reply_candle_ledger (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               { x with candle_ledger = settle_failed_read x.candle_ledger })))
        ~source:Health.Source_client_http ~ko:"캔들 원장 조회"
        ~en:"Candle ledger fetch" err
  | Msg.Reply_work_mutation
      { label; attention_id; decision_kind; target_id; keeper; result = Ok () } ->
      let attention_query =
        if
          Option.is_none m.nav.inspector
          && Nav.equal_workspace m.nav.workspace Nav.Work
          && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
        then m.work.filter_query
        else ""
      in
      let attention =
        match attention_id with
        | Some id ->
            Attention.advance_after_resolution ~query:attention_query
              ~resolved_id:id m.attention
        | None -> m.attention
      in
      let work =
        match decision_kind, target_id with
        | Some kind, Some tid ->
            Work_store.record_decision ~at_unix:m.freshness.last_wall_unix ~kind
              ~target_id:tid ~keeper ~summary:(Say.resolve m.lang label) m.work
        | None, _ | Some _, None -> m.work
      in
      let nav, ask_modal =
        match m.ask_modal, attention_id with
        | Some modal, Some id
          when String.equal id ("ask:" ^ modal.ask.ask_id) ->
            let nav =
              match m.nav.overlay with
              | Some Nav.Ask_answer -> { m.nav with overlay = None }
              | Some
                  ( Nav.Palette
                  | Nav.Account
                  | Nav.Settings _
                  | Nav.Incidents
                  | Nav.Queue_context _
                  | Nav.Inline_action _
                  | Nav.Help
                  | Nav.System_gate _ )
              | None ->
                  m.nav
            in
            (nav, None)
        | Some _, _ | None, _ -> (m.nav, m.ask_modal)
      in
      let work, follow_cmds =
        match decision_kind with
        | Some
            ( Work_store.Decision_gate_approved
            | Work_store.Decision_gate_rejected ) ->
            ( Work_store.invalidate_gate work,
              [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_gate_pending } ] )
        | Some (Work_store.Decision_verification_approved | Work_store.Decision_verification_rejected) ->
            let work =
              Work_store.invalidate_verifications work |> Work_store.invalidate_planning
            in
            work,
            [ Cmd.Http_get { epoch = m.epoch; req = View_fetches.verification_requests_read work };
              Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_planning } ]
        | Some
            ( Work_store.Decision_ask_answered
            | Work_store.Decision_tool_approved
            | Work_store.Decision_tool_denied
            | Work_store.Decision_goal_confirmed )
        | None ->
            work, []
      in
      let next =
        { m with nav; ask_modal; attention; work }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      in
      (next, follow_cmds)
  | Msg.Reply_work_mutation { label; attention_id; result = Error err; _ } ->
      let failed, cmds =
        fail_decision_post ~now ~attention_id ~context:label err m
      in
      let ask_modal =
        match err, failed.ask_modal, attention_id with
        | Msg.Workspace_mismatch _, _, _ -> None
        | ( (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _)
          , Some modal
          , Some id )
          when String.equal id ("ask:" ^ modal.ask.ask_id) ->
            Some
              {
                modal with
                submitting = false;
                error = Some (Msg.http_error_summary err);
              }
        | (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _), _, _ ->
            failed.ask_modal
      in
      ({ failed with ask_modal }, cmds)
  | Msg.Reply_tool_approval
      { keeper; approval_id; attention_id; decision; result = Ok outcome } -> (
      let decision_kind, settled_label, noun_ko, noun_en =
        match decision with
        | Wire_work.Tool_approve ->
            ( Work_store.Decision_tool_approved,
              Say.make ~ko:"도구 호출 승인됨" ~en:"Tool call approved",
              "승인",
              "approval" )
        | Wire_work.Tool_deny ->
            ( Work_store.Decision_tool_denied,
              Say.make ~ko:"도구 호출 거절됨" ~en:"Tool call denied",
              "거절",
              "denial" )
      in
      let resolve ~level label =
        let work =
          Work_store.record_decision ~at_unix:m.freshness.last_wall_unix
            ~kind:decision_kind ~target_id:approval_id ~keeper:(Some keeper)
            ~summary:(Say.resolve m.lang label) m.work
        in
        let attention_query =
          if
            Option.is_none m.nav.inspector
            && Nav.equal_workspace m.nav.workspace Nav.Work
            && Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
          then m.work.filter_query
          else ""
        in
        let attention =
          Attention.advance_after_resolution ~query:attention_query
            ~resolved_id:attention_id m.attention
        in
        ({ m with attention; work } |> Model.with_toast ~now ~level label, [])
      in
      match outcome with
      | Wire_work.Tool_approval_settled ->
          resolve ~level:Model.Toast_success settled_label
      | Wire_work.Tool_approval_remembered ->
          resolve ~level:Model.Toast_info
            (Say.make
               ~ko:
                 ("기다림이 끝난 호출이라 같은 호출을 다시 할 때 " ^ noun_ko
                ^ "이 적용됩니다")
               ~en:
                 ("The call had stopped waiting; the " ^ noun_en
                ^ " applies when the same call is retried"))
      | Wire_work.Tool_approval_no_waiting_call ->
          (* Nothing received the decision, so no decision is recorded and
             the held approvals are read again instead of dropping the item
             here. *)
          let next =
            {
              m with
              attention = Attention.clear_in_flight ~id:attention_id m.attention;
            }
            |> on_work (fun (x : Work_store.t) ->
                   { x with tool_approvals = Observed.invalidate x.tool_approvals })
            |> Model.with_toast ~now ~level:Model.Toast_warning
                 (Say.make
                    ~ko:("기다리는 호출이 없어 " ^ noun_ko ^ "이 적용되지 않았습니다")
                    ~en:
                      ("No call was waiting, so the " ^ noun_en
                     ^ " was not applied"))
          in
          (next, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_tool_approvals } ]))
  | Msg.Reply_tool_approval { attention_id; decision; result = Error err; _ } ->
      let context =
        match decision with
        | Wire_work.Tool_approve ->
            Say.make ~ko:"도구 호출 승인" ~en:"Tool call approval"
        | Wire_work.Tool_deny -> Say.make ~ko:"도구 호출 거절" ~en:"Tool call denial"
      in
      fail_decision_post ~now ~attention_id:(Some attention_id) ~context err m
  | Msg.Reply_board_feed (Ok feed) ->
      let next0 =
        {
          m with
          knowledge = Knowledge_store.apply_board ~observed_at:now feed m.knowledge;
        }
        |> Model.sync_effective_scorecard ~now
      in
      let next, thread_cmds =
        if
          Option.is_none (Model.active_inspector next0)
          && Nav.equal_workspace next0.nav.workspace Nav.Knowledge
          && Nav.equal_knowledge_tab next0.knowledge.active_tab
               Nav.Knowledge_board
        then
          (* Settle the post the detail shows, so a feed that still lacks an
             uncached jump target keeps that target instead of the list
             selection. *)
          match Knowledge_store.board_detail_post_id next0.knowledge with
          | None -> (next0, [])
          | Some post_id ->
              let already_settled =
                match next0.knowledge.active_thread with
                | Observed.Value { data = tp, _; freshness = Observed.Fresh; _ } ->
                    String.equal tp.id post_id
                | Observed.Failed { retryable = false; _ }
                | Observed.Loading _ ->
                    Option.equal String.equal
                      next0.knowledge.active_thread_target (Some post_id)
                | Observed.Value { freshness = Observed.Stale; _ }
                | Observed.Absent
                | Observed.Unreported
                | Observed.Failed { retryable = true; _ } ->
                    false
              in
              if already_settled then (next0, [])
              else
                let req = Cmd.Get_board_thread { post_id; comment_limit = Some 100 } in
                let knowledge =
                  Knowledge_store.mark_thread_loading ~post_id
                    ~read:(Cmd.read_of_get ~epoch:m.epoch ~now req) next0.knowledge
                in
                ({ next0 with knowledge }, [ Cmd.Http_get { epoch = m.epoch; req } ])
        else (next0, [])
      in
      (next, thread_cmds)
  | Msg.Reply_board_feed_meta meta ->
      ( {
          m with
          knowledge = Knowledge_store.apply_board_feed_meta meta m.knowledge;
        }
      , [] )
  | Msg.Reply_board_feed (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               { x with board = settle_failed_read x.board })))
        ~source:Health.Source_client_http ~ko:"보드 피드 조회"
        ~en:"Board feed fetch" err
  | Msg.Reply_board_thread { post_id; result = Ok ((tp, _) as thread) } ->
      let matches_active =
        match Model.active_inspector m with
        | Some _ -> false
        | None -> (
            match Knowledge_store.board_detail_post_id m.knowledge with
            | Some id -> String.equal id post_id || String.equal id tp.id
            | None -> true)
      in
      if not matches_active then (m, [])
      else
        ( {
            m with
            knowledge =
              Knowledge_store.apply_thread ~observed_at:now thread m.knowledge
              |> Knowledge_store.restore_thread_comment ~post_id:tp.id
                   ~previous:m.knowledge;
          }
        , [] )
  | Msg.Reply_board_thread_meta meta ->
      let matches_active =
        match Model.active_inspector m with
        | Some _ -> false
        | None -> (
            match Knowledge_store.board_detail_post_id m.knowledge with
            | Some id -> String.equal id meta.post_id
            | None -> true)
      in
      if not matches_active then (m, [])
      else
        ( {
            m with
            knowledge = Knowledge_store.apply_board_thread_meta meta m.knowledge;
          }
        , [] )
  | Msg.Reply_board_thread { post_id; result = Error err } ->
      let matches_active =
        match Model.active_inspector m with
        | Some _ -> false
        | None -> (
            match Knowledge_store.board_detail_post_id m.knowledge with
            | Some id -> String.equal id post_id
            | None -> true)
      in
      if not matches_active then (m, [])
      else
        let retryable =
          match err with
          | Msg.Transport _ -> true
          | Msg.Http_error { status; _ } -> status >= 500 || status = 429
          | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false
        in
        err_reply
          ~fail:
            (on_knowledge (fun (x : Knowledge_store.t) ->
                 Knowledge_store.mark_thread_failed ~target:post_id ~at:now
                   ~reason:(Msg.http_error_detail err) ~retryable x))
          ~source:Health.Source_client_http ~ko:"보드 스레드 조회"
          ~en:"Board thread fetch" err
  | Msg.Reply_board_hearths (Ok hs) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_board_hearths ~observed_at:now hs m.knowledge;
        }
      , [] )
  | Msg.Reply_board_hearths (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          let board_hearths =
            Observed.settle Observed.answer_absent m.knowledge.board_hearths
          in
          ({ m with knowledge = { m.knowledge with board_hearths } }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_store.t) ->
                   { x with board_hearths = settle_failed_read x.board_hearths })))
            ~source:Health.Source_client_http ~ko:"서브보드 목록 조회"
            ~en:"Board hearths fetch" err)
  | Msg.Reply_board_comment { post_id; result = Ok () } ->
      let is_board_comment_for_post = function
        | Nav.Board_comment { post_id = modal_post_id; _ } ->
            String.equal modal_post_id post_id
        | Nav.Btw_query
        | Nav.Gate_reject _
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
        | Nav.Fusion_launch_form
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
        | Nav.Code_finder_form
        | Nav.Code_search_form
        | Nav.Github_token_form _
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
        | Nav.Setup_login_input_form _ ->
            false
      in
      let matches_modal =
        match m.inline_modal with
        | Some modal -> modal.submitting && is_board_comment_for_post modal.kind
        | None -> false
      in
      let nav =
        if not matches_modal then m.nav
        else
          match m.nav.overlay with
          | Some (Nav.Inline_action k) when is_board_comment_for_post k ->
              { m.nav with overlay = None }
          | Some
              ( Nav.Inline_action _
              | Nav.Ask_answer
              | Nav.Palette
              | Nav.Account
              | Nav.Settings _
              | Nav.Incidents
              | Nav.Queue_context _
              | Nav.Help
              | Nav.System_gate _ )
          | None ->
              m.nav
      in
      let inline_modal = if matches_modal then None else m.inline_modal in
      let next =
        { m with nav; inline_modal }
        |> Model.with_toast ~now ~level:Model.Toast_success
             (Say.make ~ko:"댓글이 등록되었습니다" ~en:"Comment posted")
      in
      ( next
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req = Cmd.Get_board_thread { post_id; comment_limit = Some 100 };
            };
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_board_feed
                  {
                    sort_by =
                      Wire_knowledge.board_sort_to_string
                        next.knowledge.board_sort_by;
                    hearth = next.knowledge.board_hearth;
                    signal_only = next.knowledge.board_signal_only;
                    limit = Some 50;
                    offset = None;
                  };
            };
        ] )
  | Msg.Reply_board_comment { post_id; result = Error err } ->
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Board_comment { post_id = modal_post_id; _ }
              when modal.submitting && String.equal modal_post_id post_id ->
                {
                  modal with
                  submitting = false;
                  error = Some (Msg.http_error_detail err);
                }
            | Nav.Board_comment _
            | Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Code_finder_form
            | Nav.Code_search_form
            | Nav.Github_token_form _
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
            | Nav.Setup_login_input_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"댓글 등록" ~en:"Board comment")
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_board_vote { post_id; result = Ok () } ->
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make ~ko:"투표가 반영되었습니다" ~en:"Vote recorded")
          m
      in
      let thread_cmds =
        let viewing_voted_post =
          Option.is_none (Model.active_inspector next)
          && Nav.equal_workspace next.nav.workspace Nav.Knowledge
          && Nav.equal_knowledge_tab next.knowledge.active_tab Nav.Knowledge_board
          && Option.equal String.equal
               (Knowledge_store.board_detail_post_id next.knowledge)
               (Some post_id)
        in
        if viewing_voted_post then
          [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_board_thread { post_id; comment_limit = Some 100 };
              };
          ]
        else []
      in
      let feed_cmd =
        Cmd.Http_get
          {
            epoch = m.epoch;
            req =
              Cmd.Get_board_feed
                {
                  sort_by =
                    Wire_knowledge.board_sort_to_string
                      next.knowledge.board_sort_by;
                  hearth = next.knowledge.board_hearth;
                  signal_only = next.knowledge.board_signal_only;
                  limit = Some 50;
                  offset = None;
                };
          }
      in
      (next, feed_cmd :: thread_cmds)
  | Msg.Reply_board_vote { post_id = _; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"보드 투표" ~en:"Board vote")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_board_delete { post_id; result = Ok () } ->
      let matches_delete_modal = function
        | Nav.Board_delete_post { post_id = mid; _ } -> String.equal mid post_id
        | Nav.Btw_query
        | Nav.Default_route_edit
        | Nav.Lane_rename_form _
        | Nav.Addon_decl_form _
        | Nav.Addon_act_form _
        | Nav.Browser_interact_form _
        | Nav.Gate_reject _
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
        | Nav.Fusion_launch_form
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
        | Nav.Skill_create_form
        | Nav.Preset_create_form
        | Nav.Skill_edit_form _
        | Nav.Skill_delete_confirm _
        | Nav.Prompt_override_form _
        | Nav.Runtime_param_set_form _
        | Nav.Tool_execute_form _
        | Nav.Keeper_control_confirm _
        | Nav.Keeper_clear_form _
        | Nav.Keeper_operator_note_form _
        | Nav.Discord_reply_form _
        | Nav.Code_search_form
        | Nav.Runtime_lane_create
        | Nav.Runtime_lane_edit _
        | Nav.Runtime_lane_delete _
        | Nav.Task_create_form
        | Nav.Task_transition_form _
        | Nav.Task_link_goal _
        | Nav.Goal_upsert_form _
        | Nav.Keeper_lifecycle_form _
        | Nav.Keeper_purge_confirm _
        | Nav.Addon_attach_form
        | Nav.Addon_detach_confirm _
        | Nav.Addon_invoke_action _
        | Nav.Setup_login_input_form _ ->
            false
      in
      let close_modal =
        match m.inline_modal with
        | Some modal -> modal.submitting && matches_delete_modal modal.kind
        | None -> false
      in
      let viewing_deleted_post =
        Option.is_none (Model.active_inspector m)
        && Nav.equal_workspace m.nav.workspace Nav.Knowledge
        && Nav.equal_knowledge_tab m.knowledge.active_tab Nav.Knowledge_board
        && Option.equal String.equal
             (Knowledge_store.board_detail_post_id m.knowledge)
             (Some post_id)
      in
      let nav =
        let nav0 =
          if viewing_deleted_post then
            {
              m.nav with
              zoomed = false;
              pre_zoom_pane_index = None;
              pane_index = 0;
            }
          else m.nav
        in
        if not close_modal then nav0
        else
          match nav0.overlay with
          | Some (Nav.Inline_action k) when matches_delete_modal k ->
              { nav0 with overlay = nav0.return_overlay; return_overlay = None }
          | Some
              ( Nav.Inline_action _
              | Nav.Palette
              | Nav.Account
              | Nav.Settings _
              | Nav.Incidents
              | Nav.Queue_context _
              | Nav.Ask_answer
              | Nav.Help
              | Nav.System_gate _ )
          | None ->
              nav0
      in
      let knowledge =
        let k0 =
          if viewing_deleted_post then
            m.knowledge |> Knowledge_store.reset_thread_view
            |> Knowledge_store.clear_armed_vote
          else m.knowledge
        in
        if
          Option.equal String.equal k0.active_thread_target (Some post_id)
        then
          {
            k0 with
            active_thread = Observed.absent;
            active_thread_target = None;
            board_thread_meta = None;
          }
        else k0
      in
      let inline_modal = if close_modal then None else m.inline_modal in
      let next =
        { m with nav; knowledge; inline_modal }
        |> Model.with_toast ~now ~level:Model.Toast_success
             (Say.make ~ko:"게시글이 삭제되었습니다" ~en:"Board post deleted")
      in
      ( next
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req =
                Cmd.Get_board_feed
                  {
                    sort_by =
                      Wire_knowledge.board_sort_to_string
                        next.knowledge.board_sort_by;
                    hearth = next.knowledge.board_hearth;
                    signal_only = next.knowledge.board_signal_only;
                    limit = Some 50;
                    offset = None;
                  };
            };
        ] )
  | Msg.Reply_board_delete { post_id; result = Error err } ->
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Board_delete_post { post_id = mid; _ }
              when modal.submitting && String.equal mid post_id ->
                {
                  modal with
                  submitting = false;
                  error = Some (Msg.http_error_detail err);
                }
            | Nav.Board_delete_post _
            | Nav.Btw_query
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Skill_create_form
            | Nav.Preset_create_form
            | Nav.Skill_edit_form _
            | Nav.Skill_delete_confirm _
            | Nav.Prompt_override_form _
            | Nav.Runtime_param_set_form _
            | Nav.Tool_execute_form _
            | Nav.Keeper_control_confirm _
            | Nav.Keeper_clear_form _
            | Nav.Keeper_operator_note_form _
            | Nav.Discord_reply_form _
            | Nav.Code_search_form
            | Nav.Runtime_lane_create
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_create_form
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_attach_form
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"게시글 삭제" ~en:"Delete board post")
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_wiki_index (Ok idx) ->
      let next =
        {
          m with
          knowledge =
            Knowledge_store.apply_wiki_index ~observed_at:now idx m.knowledge;
        }
      in
      let selection_changed =
        not (Option.equal String.equal
          (Knowledge_store.selected_wiki_slug m.knowledge)
          (Knowledge_store.selected_wiki_slug next.knowledge))
      in
      (* A jump asks for its detail before the index arrives. The index only
         starts a detail read when it selects a different page. *)
      (next, if selection_changed then View_fetches.selected_wiki_page_fetch next else [])
  | Msg.Reply_wiki_index (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               { x with wiki_index = settle_failed_read x.wiki_index })))
        ~source:Health.Source_client_http ~ko:"위키 색인 조회"
        ~en:"Wiki index fetch" err
  | Msg.Reply_wiki_page { page; result = Ok detail } ->
      let matches_pending =
        Option.equal String.equal m.knowledge.pending_wiki_edit_slug (Some page)
      in
      let knowledge =
        Knowledge_store.set_wiki_page ~slug:page
          (Observed.settle
             (Observed.answer ~observed_at:now detail)
             (Knowledge_store.wiki_page_for ~slug:page m.knowledge))
          m.knowledge
      in
      let knowledge =
        if matches_pending then Knowledge_store.clear_pending_wiki_edit knowledge
        else knowledge
      in
      let next = { m with knowledge } in
      let next =
        if matches_pending && Model.is_viewing_wiki_slug ~slug:page next then
          Model.open_wiki_edit_modal_for_detail detail next
        else next
      in
      (* The selected page that landed may embed an artifact, whose title
         needs the artifact list. Its slot is now fresh, so only that list can
         be asked for. Another page landing leaves the selected page's own
         read alone: it may still be in flight. *)
      let landed_selected =
        Option.equal String.equal
          (Knowledge_store.selected_wiki_slug next.knowledge) (Some page)
      in
      (next, if landed_selected then View_fetches.selected_wiki_page_fetch next else [])
  | Msg.Reply_wiki_page { page; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               let x =
                 Knowledge_store.set_wiki_page ~slug:page
                   (settle_failed_read (Knowledge_store.wiki_page_for ~slug:page x))
                   x
               in
               if Option.equal String.equal x.pending_wiki_edit_slug (Some page)
               then Knowledge_store.clear_pending_wiki_edit x
               else x)))
        ~source:Health.Source_client_http ~ko:"위키 문서 조회"
        ~en:"Wiki page fetch" err
  | Msg.Reply_wiki_log (Ok log) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_wiki_log ~observed_at:now log m.knowledge;
        }
      , [] )
  | Msg.Reply_wiki_log (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               { x with wiki_log = settle_failed_read x.wiki_log })))
        ~source:Health.Source_client_http ~ko:"위키 변경 이력 조회"
        ~en:"Wiki log fetch" err
  | Msg.Reply_wiki_search (Ok search) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_wiki_search ~observed_at:now search m.knowledge;
        }
      , [] )
  | Msg.Reply_wiki_search (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               { x with wiki_search = settle_failed_read x.wiki_search })))
        ~source:Health.Source_client_http ~ko:"위키 검색"
        ~en:"Wiki search" err
  | Msg.Reply_wiki_lint (Ok lint) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_wiki_lint ~observed_at:now lint m.knowledge;
        }
      , [] )
  | Msg.Reply_wiki_lint (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               { x with wiki_lint = settle_failed_read x.wiki_lint })))
        ~source:Health.Source_client_http ~ko:"위키 린트 조회"
        ~en:"Wiki lint fetch" err
  | Msg.Reply_wiki_put { page; result = Ok saved } ->
      (* The answer names the revision written but no rendered page, so the
         stored page and index are marked stale and the current view reads
         them again instead of patching them. *)
      let knowledge =
        let k = m.knowledge in
        Knowledge_store.set_wiki_page ~slug:page
          (Observed.invalidate (Knowledge_store.wiki_page_for ~slug:page k))
          { k with wiki_index = Observed.invalidate k.wiki_index }
      in
      let done_ko, done_en =
        match saved.action with
        | Wire_knowledge.Wiki_page_created -> ("위키 생성 완료", "Created wiki")
        | Wire_knowledge.Wiki_page_updated -> ("위키 저장 완료", "Saved wiki")
      in
      let level, warning_note =
        match saved.warnings with
        | [] -> (Model.Toast_success, "")
        | warnings -> (Model.Toast_warning, " · " ^ String.concat "; " warnings)
      in
      let saved_page = Printf.sprintf "%s (rev %d)" page saved.revision in
      let next =
        { m with knowledge }
        |> Model.with_toast ~now ~level
             (Say.make
                ~ko:(done_ko ^ ": " ^ saved_page ^ warning_note)
                ~en:(done_en ^ ": " ^ saved_page ^ warning_note))
      in
      (next, View_fetches.fetches_for_current_view next)
  | Msg.Reply_wiki_put { page; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("위키 저장: " ^ page) ~en:("Save wiki: " ^ page))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_artifacts { generation; result = Ok items }
    when generation <> m.knowledge.artifact_list_generation -> (
      match m.knowledge.artifacts with
      | Observed.Value _ | Observed.Failed _ -> (m, [])
      | Observed.Unreported | Observed.Absent | Observed.Loading _ ->
          let knowledge =
            Knowledge_store.apply_artifacts ~freshness:Observed.Stale ~observed_at:now items m.knowledge
          in
          ({ m with knowledge }, []))
  | Msg.Reply_artifacts { result = Ok items; _ } ->
      let knowledge =
        Knowledge_store.apply_artifacts ~observed_at:now items m.knowledge
      in
      let next = { m with knowledge } in
      let detail_cmds =
        let target_artifact_opt =
          match Model.active_inspector next with
          | Some _ -> None
          | None ->
              if
                Nav.equal_workspace next.nav.workspace Nav.Knowledge
                && Nav.equal_knowledge_tab next.knowledge.active_tab
                     Nav.Knowledge_artifacts
              then Knowledge_store.selected_artifact next.knowledge
              else None
        in
        match target_artifact_opt with
        | Some a ->
            let already_settled =
              Option.is_some
                (Knowledge_store.artifact_detail_for_entry a next.knowledge)
              ||
              match next.knowledge.active_artifact_detail with
              | Observed.Failed { retryable = false; _ } ->
                  Option.is_some
                    (Knowledge_store.artifact_detail_failure_for_entry a
                       next.knowledge)
              | Observed.Loading _
              | Observed.Value _
              | Observed.Absent
              | Observed.Unreported
              | Observed.Failed { retryable = true; _ } ->
                  false
            in
            if already_settled then []
            else
              [
                Cmd.Http_get
                  {
                    epoch = next.epoch;
                    req =
                      Cmd.Get_artifact_detail
                        { id = a.id; revision = Some a.revision };
                  };
              ]
        | None -> []
      in
      (next, detail_cmds)
  | Msg.Reply_artifacts { generation; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               if generation = x.artifact_list_generation then
                 { x with artifacts = settle_failed_read x.artifacts }
               else x)))
        ~source:Health.Source_client_http ~ko:"산출물 목록 조회"
        ~en:"Artifacts fetch" err
  | Msg.Reply_artifact_detail { id; result = Ok detail } ->
      (* Guard against stale out-of-order responses after selection changed. *)
      let matches_active =
        match Knowledge_store.selected_artifact m.knowledge with
        | Some sel -> String.equal sel.id id
        | None -> true
      in
      let matches_rev =
        Knowledge_store.matches_pending_artifact_revision
          ~id:detail.artifact.id ~revision:detail.artifact.revision m.knowledge
      in
      if not (String.equal id detail.artifact.id && matches_active && matches_rev)
      then (m, [])
      else
        ( {
            m with
            knowledge =
              Knowledge_store.apply_artifact_detail ~observed_at:now detail
                m.knowledge;
          }
        , [] )
  | Msg.Reply_artifact_detail { id; result = Error err } ->
      let matches_active =
        match Knowledge_store.selected_artifact m.knowledge with
        | Some sel -> String.equal sel.id id
        | None -> false
      in
      if not matches_active then (m, [])
      else
        let retryable =
          match err with
          | Msg.Transport _ -> true
          | Msg.Http_error { status; _ } -> status >= 500 || status = 429
          | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false
        in
        let knowledge =
          Knowledge_store.mark_artifact_detail_failed ~target:id ~at:now
            ~reason:(Msg.http_error_detail err) ~retryable m.knowledge
        in
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"산출물 본문 조회" ~en:"Artifact detail fetch")
          err { m with knowledge }
  | Msg.Reply_artifact_checks (Ok checks) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_artifact_checks ~observed_at:now checks
              m.knowledge;
        }
      , [] )
  | Msg.Reply_artifact_checks (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          let artifact_checks =
            Observed.settle Observed.answer_absent m.knowledge.artifact_checks
          in
          ({ m with knowledge = { m.knowledge with artifact_checks } }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_store.t) ->
                   { x with artifact_checks = settle_failed_read x.artifact_checks })))
            ~source:Health.Source_client_http ~ko:"산출물 확인 체크 조회"
            ~en:"Artifact checks fetch" err)
  | Msg.Reply_artifact_check { id = _; result = Ok chk } ->
      let knowledge =
        Knowledge_store.apply_artifact_check_update ~observed_at:now chk
          m.knowledge
      in
      let msg =
        if chk.checked then
          Say.make ~ko:"산출물 확인 체크됨 (✓)" ~en:"Artifact marked checked (✓)"
        else
          Say.make ~ko:"산출물 확인 체크 해제됨" ~en:"Artifact check cleared"
      in
      (Model.with_toast ~now ~level:Model.Toast_success msg { m with knowledge }, [])
  | Msg.Reply_artifact_check { id = _; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"산출물 확인 체크" ~en:"Artifact check update")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_artifact_share { id; result = Ok res } ->
      let knowledge =
        Knowledge_store.apply_artifact_share_result ~observed_at:now res
          m.knowledge
      in
      let level, msg, refresh_cmds =
        match res.outcome with
        | `Conflict ->
            ( Model.Toast_warning
            , Say.make ~ko:"공유 버전 충돌 — 최신 상태를 다시 불러옵니다"
                ~en:"Share version conflict — refreshing detail"
            , [
                Cmd.Http_get
                  {
                    epoch = m.epoch;
                    req = Cmd.Get_artifact_detail { id; revision = None };
                  };
              ] )
        | `Applied ->
            let s =
              if res.shared then
                Say.make ~ko:"외부 공유 활성화됨 ([Y] 공개 URL 복사)"
                  ~en:"External sharing enabled ([Y] copy public URL)"
              else
                Say.make ~ko:"외부 공유 비활성화됨" ~en:"External sharing disabled"
            in
            (Model.Toast_success, s, [])
      in
      ( Model.with_toast ~now ~level msg { m with knowledge }
      , refresh_cmds )
  | Msg.Reply_artifact_share { id = _; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"산출물 외부 공유" ~en:"Artifact share toggle")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_world_memory (Ok wm) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_world_memory ~observed_at:now wm m.knowledge;
        }
      , [] )
  | Msg.Reply_world_memory (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               { x with world_memory = settle_failed_read x.world_memory })))
        ~source:Health.Source_client_http ~ko:"세계 기억 조회"
        ~en:"World memory fetch" err
  | Msg.Reply_memory_diff { keeper; window; result = Ok diff } ->
      (* A diff is stored for the scope it was asked about. One whose scope
         differs from the request is not stored. *)
      let scope_ok =
        match keeper, diff.scope with
        | None, Wire_knowledge.Scope_world -> true
        | Some kp, Wire_knowledge.Scope_keeper dk -> String.equal kp dk
        | None, Wire_knowledge.Scope_keeper _
        | Some _, Wire_knowledge.Scope_world ->
            false
      in
      if scope_ok then
        ( {
            m with
            knowledge =
              Knowledge_store.set_memory_diff ~keeper ~window
                (Observed.settle
                   (Observed.answer ~observed_at:now diff)
                   (Knowledge_store.memory_diff_for ~keeper ~window m.knowledge))
                m.knowledge;
          }
        , [] )
      else (m, [])
  | Msg.Reply_memory_diff { keeper; window; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_knowledge (fun (x : Knowledge_store.t) ->
               Knowledge_store.set_memory_diff ~keeper ~window
                 (settle_failed_read
                    (Knowledge_store.memory_diff_for ~keeper ~window x))
                 x)))
        ~source:Health.Source_client_http ~ko:"기억 변화 조회"
        ~en:"Memory diff fetch" err
  | Msg.Reply_keeper_memory_os_internals { keeper; result = Ok internals } ->
      (* Internals are stored for the keeper they were asked about. An answer
         that names another keeper is not stored. *)
      if String.equal internals.keeper keeper then
        ( {
            m with
            knowledge =
              Knowledge_store.set_memory_os_internals ~keeper
                (Observed.settle
                   (Observed.answer ~observed_at:now internals)
                   (Knowledge_store.memory_os_internals_for ~keeper m.knowledge))
                m.knowledge;
          }
        , [] )
      else (m, [])
  | Msg.Reply_keeper_memory_os_internals { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_store.set_memory_os_internals ~keeper
                  (Observed.settle Observed.answer_absent
                     (Knowledge_store.memory_os_internals_for ~keeper m.knowledge))
                  m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_store.t) ->
                   Knowledge_store.set_memory_os_internals ~keeper
                     (settle_failed_read
                        (Knowledge_store.memory_os_internals_for ~keeper x))
                     x)))
            ~source:Health.Source_client_http ~ko:"메모리 OS 내부 상태 조회"
            ~en:"Memory OS internals fetch" err)
  | Msg.Reply_keeper_memory_facts { keeper; result = Ok facts } ->
      (* Facts land on the keeper they were asked about. An answer that names
         another keeper is not stored. *)
      if String.equal facts.keeper keeper then
        ( {
            m with
            knowledge =
              Knowledge_store.set_keeper_memory_facts ~keeper
                (Observed.settle
                   (Observed.answer ~observed_at:now facts)
                   (Knowledge_store.keeper_memory_facts_for ~keeper m.knowledge))
                m.knowledge;
          }
        , [] )
      else (m, [])
  | Msg.Reply_keeper_memory_facts { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_store.mark_keeper_memory_facts_failed ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) ~retryable:false
                  ~auth_denied:true m.knowledge;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_store.set_keeper_memory_facts ~keeper
                  (Observed.settle Observed.answer_absent
                     (Knowledge_store.keeper_memory_facts_for ~keeper m.knowledge))
                  m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_store.t) ->
                   Knowledge_store.set_keeper_memory_facts ~keeper
                     (settle_failed_read
                        (Knowledge_store.keeper_memory_facts_for ~keeper x))
                     x)))
            ~source:(Health.Source_keeper keeper)
            ~ko:("키퍼 기억 사실 조회: " ^ keeper)
            ~en:("Keeper memory facts fetch: " ^ keeper)
            err)
  | Msg.Reply_keeper_memory_activity { keeper; result = Ok activity } ->
      if String.equal activity.keeper keeper then
        ( {
            m with
            knowledge =
              Knowledge_store.set_keeper_memory_activity ~keeper
                (Observed.settle
                   (Observed.answer ~observed_at:now activity)
                   (Knowledge_store.keeper_memory_activity_for ~keeper m.knowledge))
                m.knowledge;
          }
        , [] )
      else (m, [])
  | Msg.Reply_keeper_memory_activity { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_store.set_keeper_memory_activity ~keeper
                  (Observed.settle Observed.answer_absent
                     (Knowledge_store.keeper_memory_activity_for ~keeper m.knowledge))
                  m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_knowledge (fun (x : Knowledge_store.t) ->
                   Knowledge_store.set_keeper_memory_activity ~keeper
                     (settle_failed_read
                        (Knowledge_store.keeper_memory_activity_for ~keeper x))
                     x)))
            ~source:(Health.Source_keeper keeper)
            ~ko:("키퍼 기억 변천 조회: " ^ keeper)
            ~en:("Keeper memory activity fetch: " ^ keeper)
            err)
  | Msg.Reply_keeper_memory_health (Ok fleet) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_keeper_memory_health ~observed_at:now fleet
              m.knowledge;
        }
      , [] )
  | Msg.Reply_keeper_memory_health (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          let knowledge =
            {
              m.knowledge with
              keeper_memory_health =
                Observed.settle Observed.answer_absent
                  m.knowledge.keeper_memory_health;
            }
          in
          ({ m with knowledge }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let retryable =
            match err with
            | Msg.Transport _ -> true
            | Msg.Http_error { status; _ } when status >= 500 && status <= 599
              ->
                true
            | Msg.Http_error _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
                false
          in
          let knowledge =
            Knowledge_store.fail_keeper_memory_health
              ~reason:(Msg.http_error_detail err) ~retryable ~at:now m.knowledge
          in
          record_http_incident ~now ~source:Health.Source_client_http
            ~context:
              (Say.make ~ko:"키퍼 기억 상태 지표 조회"
                 ~en:"Keeper memory health fetch")
            err { m with knowledge })
  | Msg.Reply_memory_act { keeper; result = Ok ans } ->
      let knowledge =
        Knowledge_store.record_memory_act_answer ~keeper ans m.knowledge
      in
      let level, msg =
        match ans with
        | Wire_knowledge.Memory_act_done _ ->
            ( Model.Toast_success
            , Say.make
                ~ko:("사서 복구 실행 완료: " ^ keeper)
                ~en:("Memory recovery applied: " ^ keeper) )
        | Wire_knowledge.Memory_act_refused { code; _ } ->
            ( Model.Toast_warning
            , Say.make
                ~ko:("사서 복구 거절: " ^ code)
                ~en:("Memory recovery refused: " ^ code) )
        | Wire_knowledge.Memory_act_invalid detail ->
            ( Model.Toast_error
            , Say.make
                ~ko:("잘못된 사서 복구 요청: " ^ detail)
                ~en:("Invalid memory act: " ^ detail) )
        | Wire_knowledge.Memory_act_no_writer ->
            ( Model.Toast_info
            , Say.make ~ko:"실행 중인 기억 기록기 없음"
                ~en:"No active memory writer" )
      in
      (Model.with_toast ~now ~level msg { m with knowledge }, [])
  | Msg.Reply_memory_act { keeper; result = Error err } ->
      let next, cmds =
        err_reply
          (* A recovery act is a write: the incident carries the failure. *)
          ~fail:Fun.id
          ~source:(Health.Source_keeper keeper) ~ko:"사서 기억 복구"
          ~en:"Memory recovery act" err
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_keeper_context_turn_records { keeper; result = Ok page } ->
      let keeper_context =
        Keeper_context_store.apply_turn_records ~observed_at:now ~keeper page
          m.keeper_context
      in
      let next = { m with keeper_context } in
      (next, View_fetches.fetches_for_current_view next)
  | Msg.Reply_keeper_context_turn_records { keeper; result = Error err } -> (
      let reason = Msg.http_error_detail err in
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_turn_records_failed ~at:now ~keeper
                  ~reason ~retryable:false m.keeper_context;
            }
          , [] )
      | Msg.Decode_error _ ->
          err_reply
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_turn_records_failed ~at:now ~keeper
                    ~reason ~retryable:false m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"키퍼 턴 기록 조회"
            ~en:"Keeper turn records fetch" err
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ ->
          err_reply
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_turn_records_failed ~at:now ~keeper
                    ~reason ~retryable:true m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"키퍼 턴 기록 조회"
            ~en:"Keeper turn records fetch" err)
  | Msg.Reply_keeper_provider_input { keeper; turn_ref; result = Ok manifest } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_provider_input ~observed_at:now ~keeper
              ~turn_ref manifest m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_provider_input { keeper; turn_ref; result = Error err }
    -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_provider_input_denied ~at:now ~keeper
                  ~turn_ref ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_provider_input_absent ~keeper
                  ~turn_ref m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let on_kc f (m : Model.t) =
            let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
            let by_keeper =
              Keeper_context_store.String_map.add keeper (f st)
                m.keeper_context.by_keeper
            in
            { m with keeper_context = { m.keeper_context with by_keeper } }
          in
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_kc (fun s ->
                   { s with provider_input = settle_failed_read s.provider_input })))
            ~source:(Health.Source_keeper keeper) ~ko:"프로바이더 입력 조회"
            ~en:"Provider input fetch" err)
  | Msg.Reply_keeper_provider_input_part
      { keeper; turn_ref; index; result = Ok content } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_provider_input_part ~observed_at:now
              ~keeper ~turn_ref ~index content m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_provider_input_part
      { keeper; turn_ref; index; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_provider_input_part_denied ~at:now
                  ~keeper ~turn_ref ~index ~reason:(Msg.http_error_detail err)
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } -> (m, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with part_content = settle_failed_read st.part_content }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"입력 파트 본문 조회"
            ~en:"Provider input part fetch" err)
  | Msg.Reply_keeper_cache_outcome { keeper; turn_ref; result = Ok reading } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_cache_outcome ~observed_at:now ~keeper
              ~turn_ref reading m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_cache_outcome { keeper; turn_ref; result = Error err }
    -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_cache_outcome_absent ~keeper ~turn_ref
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with cache_outcome = settle_failed_read st.cache_outcome }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"캐시 진단 조회"
            ~en:"Cache outcome fetch" err)
  | Msg.Reply_keeper_next_request { keeper; result = Ok forecast } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_next_request ~observed_at:now ~keeper
              forecast m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_next_request { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_next_request_absent ~keeper
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with next_request = settle_failed_read st.next_request }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"다음 요청 예측 조회"
            ~en:"Next request forecast fetch" err)
  | Msg.Reply_keeper_prompt_captures { keeper; result = Ok idx } ->
      let keeper_context =
        Keeper_context_store.apply_prompt_captures ~observed_at:now ~keeper idx
          m.keeper_context
      in
      let next = { m with keeper_context } in
      (next, View_fetches.fetches_for_current_view next)
  | Msg.Reply_keeper_prompt_captures { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_capture_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_captures_absent ~keeper
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with prompt_captures = settle_failed_read st.prompt_captures }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"프롬프트 기록 목록 조회"
            ~en:"Prompt captures index fetch" err)
  | Msg.Reply_keeper_prompt_capture { keeper; turn_ref; result = Ok capture } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_prompt_capture ~observed_at:now ~keeper
              ~turn_ref capture m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_prompt_capture { keeper; turn_ref; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_capture_denied ~at:now ~keeper
                  ~turn_ref ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_capture_absent ~keeper
                  ~turn_ref m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          err_reply
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_prompt_capture_failed ~at:now
                    ~keeper ~turn_ref ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"프롬프트 턴 캡처 조회"
            ~en:"Prompt turn capture fetch" err)
  | Msg.Reply_keeper_prompt_diff
      { keeper; from_ref; to_ref; result = Ok diff } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_prompt_diff ~observed_at:now ~keeper
              ~from_ref ~to_ref diff m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_prompt_diff
      { keeper; from_ref; to_ref; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_capture_denied ~at:now ~keeper
                  ~diff_pair:(from_ref, to_ref)
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_prompt_diff_absent ~keeper ~from_ref
                  ~to_ref m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          err_reply
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_prompt_diff_failed ~at:now ~keeper
                    ~from_ref ~to_ref ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"프롬프트 턴 비교 조회"
            ~en:"Prompt turn diff fetch" err)
  | Msg.Reply_keeper_turn_transcript { keeper; turn_ref; result = Ok tr } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_turn_transcript ~observed_at:now ~keeper
              ~turn_ref tr m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_turn_transcript { keeper; turn_ref; result = Error err }
    -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_turn_transcript_absent ~keeper
                  ~turn_ref m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with turn_transcript = settle_failed_read st.turn_transcript }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"턴 전사 조회"
            ~en:"Turn transcript fetch" err)
  | Msg.Reply_keeper_tool_stats { keeper; result = Ok stats } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_tool_stats ~observed_at:now ~keeper stats
              m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_tool_stats { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_stats_absent ~keeper
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with tool_stats = settle_failed_read st.tool_stats }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"키퍼 도구 통계 조회"
            ~en:"Keeper tool stats fetch" err)
  | Msg.Reply_keeper_tool_calls { keeper; turn_ref; result = Ok page } ->
      let keeper_context =
        match turn_ref with
        | Some tr ->
            Keeper_context_store.apply_call_evidence ~observed_at:now ~keeper
              ~turn_ref:tr page.entries m.keeper_context
        | None ->
            Keeper_context_store.apply_tool_calls ~observed_at:now ~keeper page
              m.keeper_context
      in
      ({ m with keeper_context }, [])
  | Msg.Reply_keeper_turn_flow { keeper; turn_ref; result = Ok flow } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_turn_flow ~observed_at:now ~keeper
              ~turn_ref flow m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_turn_flow { keeper; turn_ref; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_turn_flow_absent ~keeper ~turn_ref
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          err_reply
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_turn_flow_failed ~at:now ~keeper
                    ~turn_ref ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"턴 흐름 트레이스 조회"
            ~en:"Turn flow trace fetch" err)
  | Msg.Reply_keeper_checkpoints { keeper; result = Ok inv } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_checkpoints ~observed_at:now ~keeper inv
              m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_checkpoints { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_checkpoints_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_checkpoints_absent ~keeper
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          err_reply
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_checkpoints_failed ~at:now ~keeper
                    ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"키퍼 체크포인트 조회"
            ~en:"Keeper checkpoints fetch" err)
  | Msg.Reply_keeper_checkpoint_purge { keeper; result = Ok res } ->
      let keeper_context =
        Keeper_context_store.apply_purge_result ~observed_at:now ~keeper res
          m.keeper_context
      in
      let rpt = res.report in
      let msg =
        if res.applied then
          Say.make
            ~ko:
              (Printf.sprintf "체크포인트 정리 적용됨 (%s): %d→%d msgs, -%dB"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed)
            ~en:
              (Printf.sprintf "Checkpoint purge applied (%s): %d→%d msgs, -%dB"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed)
        else
          Say.make
            ~ko:
              (Printf.sprintf
                 "체크포인트 정리 미리보기 (%s): %d→%d msgs, -%dB (apply=%b)"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed
                 res.apply_allowed)
            ~en:
              (Printf.sprintf
                 "Checkpoint purge preview (%s): %d→%d msgs, -%dB (apply=%b)"
                 keeper rpt.messages_before rpt.messages_after rpt.bytes_removed
                 res.apply_allowed)
      in
      let matches_purge_modal (kind : Nav.inline_action_kind) =
        match kind with
        | Nav.Keeper_control_confirm
            { keeper = k; action = Nav.Keeper_act_apply_purge } ->
            String.equal k keeper
        | Nav.Keeper_control_confirm
            {
              action =
                ( Nav.Keeper_act_shutdown
                | Nav.Keeper_act_reset
                | Nav.Keeper_act_delete_history );
              _;
            }
        | Nav.Btw_query
        | Nav.Gate_reject _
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
        | Nav.Fusion_launch_form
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
        | Nav.Runtime_lane_create
        | Nav.Task_create_form
        | Nav.Addon_attach_form
        | Nav.Runtime_lane_edit _
        | Nav.Runtime_lane_delete _
        | Nav.Task_transition_form _
        | Nav.Task_link_goal _
        | Nav.Goal_upsert_form _
        | Nav.Board_delete_post _
        | Nav.Keeper_lifecycle_form _
        | Nav.Keeper_purge_confirm _
        | Nav.Addon_detach_confirm _
        | Nav.Addon_invoke_action _
        | Nav.Setup_login_input_form _
        | Nav.Code_search_form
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
        | Nav.Browser_interact_form _ ->
            false
      in
      let close_modal =
        match m.inline_modal with
        | Some modal -> matches_purge_modal modal.kind
        | None -> false
      in
      let nav =
        if close_modal then { m.nav with overlay = None } else m.nav
      in
      let inline_modal = if close_modal then None else m.inline_modal in
      let refetch_cmds =
        match res.inventory with
        | Some _ -> []
        | None ->
            [
              Cmd.Http_get
                { epoch = m.epoch; req = Cmd.Get_keeper_checkpoints { keeper } };
            ]
      in
      ( { m with nav; inline_modal; keeper_context }
        |> Model.with_toast ~now ~level:Model.Toast_success msg
      , refetch_cmds )
  | Msg.Reply_keeper_checkpoint_purge { keeper; result = Error err } ->
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Keeper_control_confirm
                { keeper = k; action = Nav.Keeper_act_apply_purge } ->
                if String.equal k keeper then
                  {
                    modal with
                    submitting = false;
                    error = Some (Msg.http_error_detail err);
                  }
                else modal
            | Nav.Keeper_control_confirm
                {
                  action =
                    ( Nav.Keeper_act_shutdown
                    | Nav.Keeper_act_reset
                    | Nav.Keeper_act_delete_history );
                  _;
                }
            | Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Code_search_form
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
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_keeper keeper)
          ~context:
            (Say.make ~ko:"체크포인트 정리" ~en:"Checkpoint purge")
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_keeper_checkpoint_delete { keeper; result = Ok res } ->
      let keeper_context =
        match res.inventory with
        | Some inv ->
            Keeper_context_store.apply_checkpoints ~observed_at:now ~keeper inv
              m.keeper_context
        | None -> m.keeper_context
      in
      let close_modal =
        match m.inline_modal with
        | Some
            {
              kind =
                Nav.Keeper_control_confirm
                  { keeper = k; action = Nav.Keeper_act_delete_history };
              _;
            } ->
            String.equal k keeper
        | Some
            {
              kind =
                ( Nav.Keeper_control_confirm
                    {
                      action =
                        ( Nav.Keeper_act_shutdown
                        | Nav.Keeper_act_reset
                        | Nav.Keeper_act_apply_purge );
                      _;
                    }
                | Nav.Btw_query
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
                | Nav.Code_search_form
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
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav =
        if close_modal then { m.nav with overlay = None } else m.nav
      in
      let inline_modal = if close_modal then None else m.inline_modal in
      let msg =
        Say.make
          ~ko:
            (Printf.sprintf "체크포인트 이력 삭제 (%s): 삭제 %d · 누락 %d · 거부 %d"
               keeper (List.length res.deleted) (List.length res.missing)
               (List.length res.refused))
          ~en:
            (Printf.sprintf "Checkpoint history delete (%s): deleted %d · missing %d · refused %d"
               keeper (List.length res.deleted) (List.length res.missing)
               (List.length res.refused))
      in
      let refetch_cmds =
        match res.inventory with
        | Some _ -> []
        | None ->
            [
              Cmd.Http_get
                { epoch = m.epoch; req = Cmd.Get_keeper_checkpoints { keeper } };
            ]
      in
      ( { m with nav; inline_modal; keeper_context }
        |> Model.with_toast ~now ~level:Model.Toast_success msg
      , refetch_cmds )
  | Msg.Reply_keeper_checkpoint_delete { keeper; result = Error err } ->
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Keeper_control_confirm
                { keeper = k; action = Nav.Keeper_act_delete_history } ->
                if String.equal k keeper then
                  {
                    modal with
                    submitting = false;
                    error = Some (Msg.http_error_detail err);
                  }
                else modal
            | Nav.Keeper_control_confirm
                {
                  action =
                    ( Nav.Keeper_act_shutdown
                    | Nav.Keeper_act_reset
                    | Nav.Keeper_act_apply_purge );
                  _;
                }
            | Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Code_search_form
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
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_keeper keeper)
          ~context:
            (Say.make ~ko:"체크포인트 이력 삭제" ~en:"Checkpoint history delete")
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_keeper_operator_note_loaded { keeper; modal_prefill_id; requested_at; result } ->
      apply_operator_note_read ~now ~keeper ~modal_prefill_id ~requested_at result m
  | Msg.Reply_keeper_operator_note_saved { keeper; modal_submission_id; result } ->
      apply_operator_note_save ~now ~keeper ~modal_submission_id result m
  | Msg.Reply_keeper_run_next { keeper; result; _ } ->
      let queue = Fleet_store.chat_queue_for ~keeper m.fleet in
      let refresh_req = Cmd.Get_chat_queue { keeper } in
      let read =
        Observed.supersede (Cmd.read_of_get ~epoch:m.epoch ~now refresh_req)
          (Fleet_store.queue_read_slot queue)
      in
      let queue = { queue with read } in
      let fleet = Fleet_store.set_chat_queue ~keeper queue m.fleet in
      let refresh = Cmd.Http_get { epoch = m.epoch; req = refresh_req } in
      let next = { m with fleet } in
      (match result with
       | Ok () ->
           ( Model.with_toast ~now ~level:Model.Toast_info
               (Say.make ~ko:"대기 메시지를 맨 앞으로 올렸습니다"
                  ~en:"Queued message moved to the front")
               next
           , [ refresh; Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns } ] )
       | Error err ->
           let next, cmds = record_http_incident ~now ~source:(Health.Source_keeper keeper)
               ~context:(Say.make ~ko:"대기 메시지 우선 실행" ~en:"Run queued message next") err next in
           (Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next,
            refresh :: cmds))
  | Msg.Reply_keeper_control { keeper; label; refresh_roster; result = Ok () } ->
      let close_ctl =
        match m.inline_modal with
        | Some
            {
              kind =
                Nav.Keeper_control_confirm
                  {
                    keeper = k;
                    action = Nav.Keeper_act_shutdown | Nav.Keeper_act_reset;
                  };
              _;
            } ->
            String.equal k keeper
        | Some { kind = Nav.Keeper_clear_form k; _ } -> String.equal k keeper
        | Some
            {
              kind =
                ( Nav.Keeper_control_confirm
                    {
                      action =
                        Nav.Keeper_act_apply_purge | Nav.Keeper_act_delete_history;
                      _;
                    }
                | Nav.Btw_query
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
                | Nav.Code_search_form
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
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_ctl then { m.nav with overlay = None } else m.nav in
      let inline_modal = if close_ctl then None else m.inline_modal in
      let keeper_context =
        Keeper_context_store.mark_keeper_context_stale ~keeper m.keeper_context
      in
      let next =
        { m with nav; inline_modal; keeper_context }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      in
      let ks_cur = Keeper_context_store.get_keeper ~keeper keeper_context in
      let cmds =
        (if refresh_roster then
           [
             Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keepers_roster };
             Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_dashboard_shell };
           ]
         else [])
        @ [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keeper_turns } ]
        @ (if ks_cur.checkpoints_auth_denied then []
           else
             [
               Cmd.Http_get
                 { epoch = m.epoch; req = Cmd.Get_keeper_checkpoints { keeper } };
             ])
        @ [
            Cmd.Http_get
              {
                epoch = m.epoch;
                req =
                  Cmd.Get_keeper_context_turn_records
                    { keeper; limit = Some 50; turn_ref = None };
              };
          ]
      in
      (next, cmds)
  | Msg.Reply_keeper_control { keeper; label; refresh_roster = _; result = Error err }
    ->
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Keeper_control_confirm
                {
                  keeper = k;
                  action = Nav.Keeper_act_shutdown | Nav.Keeper_act_reset;
                } ->
                if String.equal k keeper then
                  {
                    modal with
                    submitting = false;
                    error = Some (Msg.http_error_detail err);
                  }
                else modal
            | Nav.Keeper_clear_form k ->
                if String.equal k keeper then
                  {
                    modal with
                    submitting = false;
                    error = Some (Msg.http_error_detail err);
                  }
                else modal
            | Nav.Keeper_control_confirm
                {
                  action =
                    Nav.Keeper_act_apply_purge | Nav.Keeper_act_delete_history;
                  _;
                }
            | Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Code_search_form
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
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_keeper keeper)
          ~context:label err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_keeper_tool_calls { keeper; turn_ref; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            match turn_ref with
            | Some tr ->
                Keeper_context_store.mark_call_evidence_denied ~at:now ~keeper
                  ~turn_ref:tr ~reason:(Msg.http_error_detail err)
                  m.keeper_context
            | None ->
                Keeper_context_store.mark_tool_calls_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ({ m with keeper_context }, [])
      | Msg.Http_error { status = 404; _ } ->
          let keeper_context =
            match turn_ref with
            | Some tr ->
                Keeper_context_store.mark_call_evidence_absent ~keeper
                  ~turn_ref:tr m.keeper_context
            | None ->
                Keeper_context_store.mark_tool_calls_absent ~keeper
                  m.keeper_context
          in
          ({ m with keeper_context }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } m ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let st' =
                match turn_ref with
                | Some _ ->
                    { st with call_evidence = settle_failed_read st.call_evidence }
                | None -> { st with tool_calls = settle_failed_read st.tool_calls }
              in
              let by_keeper =
                Keeper_context_store.String_map.add keeper st'
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:(Health.Source_keeper keeper) ~ko:"키퍼 도구 호출 조회"
            ~en:"Keeper tool calls fetch" err)
  | Msg.Reply_keeper_tool_result { keeper; execution_id; result = Ok res } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_tool_result ~observed_at:now ~keeper
              ~execution_id res m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_tool_result
      { keeper; execution_id; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_result_denied ~at:now ~keeper
                  ~execution_id ~reason:(Msg.http_error_detail err)
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 404; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_result_absent ~keeper
                  ~execution_id m.keeper_context;
            }
          , [] )
      | Msg.Http_error { status = 409; _ } ->
          (* Source rotated mid-pagination: preserve any loaded page while
             recording Page_source_changed so the next retry restarts cleanly
             from offset=0, source_id=None. *)
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_tool_result_conflict ~at:now ~keeper
                  ~execution_id ~reason:(Msg.http_error_detail err)
                  m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          err_reply
            ~fail:(fun m ->
              {
                m with
                keeper_context =
                  Keeper_context_store.mark_tool_result_failed ~at:now ~keeper
                    ~execution_id ~reason:(Msg.http_error_detail err)
                    ~retryable:(Msg.http_error_retryable err) m.keeper_context;
              })
            ~source:(Health.Source_keeper keeper) ~ko:"도구 실행 결과 조회"
            ~en:"Tool result fetch" err)
  | Msg.Reply_runtime_accounts (Ok uw) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_usage_windows ~observed_at:now uw m.runtime;
        }
      , [] )
  | Msg.Reply_runtime_accounts (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with usage_windows = settle_failed_read x.usage_windows })))
        ~source:(Health.Source_runtime "usage") ~ko:"프로바이더 할당 조회"
        ~en:"Provider usage fetch" err
  | Msg.Reply_provider_usage_history (Ok hist) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_usage_history ~observed_at:now hist m.runtime;
        }
      , [] )
  | Msg.Reply_provider_usage_history (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with usage_history = settle_failed_read x.usage_history })))
        ~source:(Health.Source_runtime "usage_history")
        ~ko:"프로바이더 사용 이력 조회" ~en:"Provider usage history fetch" err
  | Msg.Reply_keeper_costs (Ok costs) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_keeper_costs ~observed_at:now costs m.runtime;
        }
        |> Model.sync_effective_scorecard ~now
      , [] )
  | Msg.Reply_keeper_costs (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with keeper_costs = settle_failed_read x.keeper_costs })))
        ~source:(Health.Source_runtime "costs") ~ko:"키퍼 비용 조회"
        ~en:"Keeper costs fetch" err
  | Msg.Reply_efficiency (Ok eff) ->
      ( {
          m with
          runtime = Runtime_store.apply_efficiency ~observed_at:now eff m.runtime;
        }
      , [] )
  | Msg.Reply_efficiency (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with efficiency = settle_failed_read x.efficiency })))
        ~source:(Health.Source_runtime "efficiency") ~ko:"효율 지표 조회"
        ~en:"Efficiency fetch" err
  | Msg.Reply_models_metrics (Ok mm) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_models_metrics ~observed_at:now mm m.runtime;
        }
        |> Model.sync_effective_scorecard ~now
      , [] )
  | Msg.Reply_models_metrics (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with models_metrics = settle_failed_read x.models_metrics })))
        ~source:(Health.Source_runtime "models_metrics")
        ~ko:"모델 메트릭 조회" ~en:"Model metrics fetch" err
  | Msg.Reply_runtime_metrics (Ok rm) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_runtime_metrics ~observed_at:now rm m.runtime;
        }
        |> Model.sync_effective_scorecard ~now
      , [] )
  | Msg.Reply_runtime_metrics (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              runtime_metrics =
                settle_failed ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.runtime_metrics;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with runtime_metrics = settle_failed_read x.runtime_metrics })))
            ~source:(Health.Source_runtime "runtime_metrics")
            ~ko:"런타임 메트릭 조회" ~en:"Runtime metrics fetch" err)
  | Msg.Reply_runtime_resolved (Ok resolved) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_runtime_resolved ~observed_at:now resolved
              m.runtime;
        }
      , [] )
  | Msg.Reply_runtime_standings (Ok standings) ->
      ( {
          m with
          runtime = Runtime_store.apply_runtime_standings standings m.runtime;
        }
      , [] )
  | Msg.Reply_runtime_standings (Error reason) ->
      ( {
          m with
          runtime =
            Runtime_store.mark_runtime_standings_failed reason m.runtime;
        }
      , [] )
  | Msg.Reply_runtime_resolved (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with runtime_resolved = settle_failed_read x.runtime_resolved })))
        ~source:(Health.Source_runtime "resolved") ~ko:"페일오버 레인 조회"
        ~en:"Runtime lanes fetch" err
  | Msg.Reply_runtime_config_raw (Ok meta) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_runtime_config_raw ~observed_at:now meta
              m.runtime;
        }
      , [] )
  | Msg.Reply_runtime_config_raw (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              runtime_config_raw =
                settle_failed ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.runtime_config_raw;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with runtime_config_raw = settle_failed_read x.runtime_config_raw })))
            ~source:(Health.Source_runtime "config_raw")
            ~ko:"런타임 설정 원본 조회" ~en:"Runtime raw config fetch" err)
  | Msg.Reply_setup_inventory (Ok inv) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_setup_inventory ~observed_at:now inv m.runtime;
        }
      , [] )
  | Msg.Reply_setup_inventory (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              setup_inventory =
                settle_failed ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.setup_inventory;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with setup_inventory = settle_failed_read x.setup_inventory })))
            ~source:(Health.Source_runtime "setup_inventory")
            ~ko:"셋업 인벤토리 조회" ~en:"Setup inventory fetch" err)
  | Msg.Reply_setup_login_receipt (Ok receipt) ->
      let runtime =
        Runtime_store.apply_setup_login_receipt receipt m.runtime
      in
      let login_status =
        Wire_runtime.classify_setup_login_status receipt.status
      in
      let is_done, is_failed_or_cancelled =
        match login_status with
        | Wire_runtime.Setup_login_complete -> (true, false)
        | Wire_runtime.Setup_login_failed | Wire_runtime.Setup_login_cancelled ->
            (false, true)
        | Wire_runtime.Setup_login_pending | Wire_runtime.Setup_login_other _ ->
            (false, false)
      in
      let is_terminal =
        Wire_runtime.is_terminal_setup_login_status login_status
      in
      let level =
        if is_done then Model.Toast_success
        else if is_failed_or_cancelled then Model.Toast_error
        else Model.Toast_info
      in
      let m =
        if is_terminal then close_setup_login_input ~login_id:receipt.login_id m else m
      in
      let detail =
        match receipt.account with
        | Some acc ->
            Printf.sprintf "%s [%s/%s] (%s)" receipt.integration_id
              receipt.status acc receipt.login_id
        | None ->
            Printf.sprintf "%s [%s] (%s)" receipt.integration_id receipt.status
              receipt.login_id
      in
      let next =
        { m with runtime }
        |> Model.with_toast ~now ~level
             (Say.make ~ko:("로그인 상태: " ^ detail) ~en:("Login: " ^ detail))
      in
      let refresh_cmds =
        if is_done then
          [
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_provider_accounts };
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_auth_integrations };
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_setup_inventory };
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          ]
        else []
      in
      (next, refresh_cmds)
  | Msg.Reply_setup_login_interrupted { login_id; error } ->
      let next = close_setup_login_input ~login_id m in
      let owns_receipt =
        Option.fold ~none:false
          ~some:(fun (receipt : Wire_runtime.setup_login_receipt) ->
            String.equal receipt.login_id login_id)
          m.runtime.setup_login_receipt
      in
      if not owns_receipt && next == m then (m, [])
      else
        let runtime = Runtime_store.mark_setup_login_input_ready false next.runtime in
        let context = Say.make ~ko:"계정 로그인 스트림 중단" ~en:"Account login stream interrupted" in
        let next, cmds =
          record_http_incident ~now ~source:(Health.Source_runtime "setup_login")
            ~context error { next with runtime }
        in
        ( Model.with_toast ~now ~level:Model.Toast_error
            (Say.concat ~sep:": " [context; Msg.http_error_summary error]) next, cmds )
  | Msg.Reply_setup_login_receipt
      (Error (Msg.Http_error { status = 403; _ } as err))
    when Rbac.is_allowed m.auth_session Rbac.Manage_own_provider ->
      let detail = Msg.http_error_detail err in
      let context = Say.make ~ko:"계정 로그인" ~en:"Account login" in
      let summary = Say.concat ~sep:": " [ context; Msg.http_error_summary err ] in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
          ~source:(Health.Source_runtime "setup_login") ~summary ~detail
          ~status:Health.Resolved m.incidents
      in
      let account =
        Account_store.mark_own_provider_forbidden ~at:now ~reason:detail m.account
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) { m with incidents; account }
      , [] )
  | Msg.Reply_setup_login_receipt (Error err) ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "setup_login")
          ~context:(Say.make ~ko:"계정 로그인" ~en:"Account login")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_runtime_assignment { keeper_name; runtime_id; result = Ok () } ->
      let target_str = Option.value runtime_id ~default:"(default)" in
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:(Printf.sprintf "키퍼 런타임 배정 완료: %s -> %s" keeper_name target_str)
             ~en:(Printf.sprintf "Assigned runtime: %s -> %s" keeper_name target_str))
          m
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keepers_roster };
        ] )
  | Msg.Reply_runtime_assignment { keeper_name; result = Error err; _ } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "assignment")
          ~context:
            (Say.make
               ~ko:("키퍼 런타임 배정: " ^ keeper_name)
               ~en:("Keeper runtime assignment: " ^ keeper_name))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_runtime_routing { runtime_id; result = Ok () } ->
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:("기본 런타임 경로 변경 완료: " ^ runtime_id)
             ~en:("Default route updated: " ^ runtime_id))
          m
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
        ] )
  | Msg.Reply_runtime_routing { runtime_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "routing")
          ~context:
            (Say.make
               ~ko:("기본 런타임 변경: " ^ runtime_id)
               ~en:("Default route update: " ^ runtime_id))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_runtime_lane_mutation { lane_id; operation; result = Ok () } ->
      let is_op expected =
        match (operation, expected) with
        | `Create, `Create | `Update, `Update | `Delete, `Delete -> true
        | (`Create | `Update | `Delete), (`Create | `Update | `Delete) -> false
      in
      let matches_lane_modal = function
        | Nav.Runtime_lane_create -> is_op `Create
        | Nav.Runtime_lane_edit { lane_id = mid; _ } ->
            is_op `Update && String.equal mid lane_id
        | Nav.Runtime_lane_delete { lane_id = mid; _ } ->
            is_op `Delete && String.equal mid lane_id
        | Nav.Btw_query
        | Nav.Default_route_edit
        | Nav.Lane_rename_form _
        | Nav.Addon_decl_form _
        | Nav.Addon_act_form _
        | Nav.Browser_interact_form _
        | Nav.Gate_reject _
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
        | Nav.Fusion_launch_form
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
        | Nav.Skill_create_form
        | Nav.Preset_create_form
        | Nav.Skill_edit_form _
        | Nav.Skill_delete_confirm _
        | Nav.Prompt_override_form _
        | Nav.Runtime_param_set_form _
        | Nav.Tool_execute_form _
        | Nav.Keeper_control_confirm _
        | Nav.Keeper_clear_form _
        | Nav.Keeper_operator_note_form _
        | Nav.Discord_reply_form _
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
        | Nav.Setup_login_input_form _ ->
            false
      in
      let close_modal =
        match m.inline_modal with
        | Some modal -> modal.submitting && matches_lane_modal modal.kind
        | None -> false
      in
      let nav =
        let nav0 =
          if
            is_op `Delete
            && m.nav.zoomed
            && Nav.equal_workspace m.nav.workspace Nav.Runtime
            && Nav.equal_runtime_tab m.runtime.active_tab
                 Nav.Runtime_failover_lanes
          then { m.nav with zoomed = false; pre_zoom_pane_index = None }
          else m.nav
        in
        if not close_modal then nav0
        else
          match nav0.overlay with
          | Some (Nav.Inline_action k) when matches_lane_modal k ->
              { nav0 with overlay = nav0.return_overlay; return_overlay = None }
          | Some
              ( Nav.Inline_action _
              | Nav.Palette
              | Nav.Account
              | Nav.Settings _
              | Nav.Incidents
              | Nav.Queue_context _
              | Nav.Ask_answer
              | Nav.Help
              | Nav.System_gate _ )
          | None ->
              nav0
      in
      let infra =
        if
          is_op `Delete
          && m.nav.zoomed
          && Nav.equal_workspace m.nav.workspace Nav.Runtime
          && Nav.equal_runtime_tab m.runtime.active_tab
               Nav.Runtime_failover_lanes
        then { m.infra with show_raw_json = false }
        else m.infra
      in
      let inline_modal = if close_modal then None else m.inline_modal in
      let toast_msg =
        match operation with
        | `Create ->
            Say.make
              ~ko:("레인 생성 완료: " ^ lane_id)
              ~en:("Lane created: " ^ lane_id)
        | `Update ->
            Say.make
              ~ko:("레인 후보 업데이트 완료: " ^ lane_id)
              ~en:("Lane updated: " ^ lane_id)
        | `Delete ->
            Say.make
              ~ko:("레인 삭제 완료: " ^ lane_id)
              ~en:("Lane deleted: " ^ lane_id)
      in
      let next =
        { m with nav; infra; inline_modal }
        |> Model.with_toast ~now ~level:Model.Toast_success toast_msg
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_runtime_probe { force = false } };
        ] )
  | Msg.Reply_runtime_lane_mutation { lane_id; operation; result = Error err } ->
      let is_op expected =
        match (operation, expected) with
        | `Create, `Create | `Update, `Update | `Delete, `Delete -> true
        | (`Create | `Update | `Delete), (`Create | `Update | `Delete) -> false
      in
      let matches_lane_modal = function
        | Nav.Runtime_lane_create -> is_op `Create
        | Nav.Runtime_lane_edit { lane_id = mid; _ } ->
            is_op `Update && String.equal mid lane_id
        | Nav.Runtime_lane_delete { lane_id = mid; _ } ->
            is_op `Delete && String.equal mid lane_id
        | Nav.Btw_query
        | Nav.Default_route_edit
        | Nav.Lane_rename_form _
        | Nav.Addon_decl_form _
        | Nav.Addon_act_form _
        | Nav.Browser_interact_form _
        | Nav.Gate_reject _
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
        | Nav.Fusion_launch_form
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
        | Nav.Skill_create_form
        | Nav.Preset_create_form
        | Nav.Skill_edit_form _
        | Nav.Skill_delete_confirm _
        | Nav.Prompt_override_form _
        | Nav.Runtime_param_set_form _
        | Nav.Tool_execute_form _
        | Nav.Keeper_control_confirm _
        | Nav.Keeper_clear_form _
        | Nav.Keeper_operator_note_form _
        | Nav.Discord_reply_form _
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
        | Nav.Setup_login_input_form _ ->
            false
      in
      let is_conflict =
        match err with
        | Msg.Http_error { status = 409; _ } -> true
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            false
      in
      let detail =
        if is_conflict then
          "Revision conflict (409): runtime.toml changed; refresh and retry ("
          ^ Msg.http_error_detail err ^ ")"
        else Msg.http_error_detail err
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            if modal.submitting && matches_lane_modal modal.kind then
              { modal with submitting = false; error = Some detail }
            else modal)
          m.inline_modal
      in
      let ctx_say =
        match operation with
        | `Create ->
            Say.make
              ~ko:("레인 생성: " ^ lane_id)
              ~en:("Create lane: " ^ lane_id)
        | `Update ->
            Say.make
              ~ko:("레인 편집: " ^ lane_id)
              ~en:("Edit lane: " ^ lane_id)
        | `Delete ->
            Say.make
              ~ko:("레인 삭제: " ^ lane_id)
              ~en:("Delete lane: " ^ lane_id)
      in
      let next, inc_cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "lanes")
          ~context:ctx_say err { m with inline_modal }
      in
      let refresh_cmds =
        if is_conflict then
          [
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          ]
        else []
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , inc_cmds @ refresh_cmds )
  | Msg.Reply_setup_account_key { integration_id; result = Ok () } ->
      let next =
        Model.with_toast ~now ~level:Model.Toast_success
          (Say.make
             ~ko:("API 키 등록 완료: " ^ integration_id)
             ~en:("API key registered: " ^ integration_id))
          m
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_setup_inventory };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
        ] )
  | Msg.Reply_setup_account_key { integration_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "setup_key")
          ~context:
            (Say.make
               ~ko:("API 키 등록: " ^ integration_id)
               ~en:("Register API key: " ^ integration_id))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_runtime_probe (Ok probe) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_runtime_probe ~observed_at:now probe m.runtime;
        }
      , [] )
  | Msg.Reply_runtime_probe (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with runtime_probe = settle_failed_read x.runtime_probe })))
        ~source:(Health.Source_runtime "probe") ~ko:"런타임 프로브 조회"
        ~en:"Runtime probe fetch" err
  | Msg.Reply_exact_lane_runs (Ok runs) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_exact_lane_runs ~observed_at:now runs m.runtime;
        }
      , [] )
  | Msg.Reply_exact_lane_runs (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with exact_lane_runs = settle_failed_read x.exact_lane_runs })))
        ~source:(Health.Source_runtime "exact") ~ko:"교차 검증 레인 조회"
        ~en:"Exact lanes fetch" err
  | Msg.Reply_fusion_runs (Ok runs) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_fusion_runs ~observed_at:now runs m.runtime;
        }
      , [] )
  | Msg.Reply_fusion_runs (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with fusion_runs = settle_failed_read x.fusion_runs })))
        ~source:(Health.Source_runtime "fusion") ~ko:"퓨전 실행 조회"
        ~en:"Fusion runs fetch" err
  | Msg.Reply_fusion_launch (Ok ()) ->
      let runtime = Runtime_store.clear_fusion_draft m.runtime in
      let next =
        { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success
             (Say.make ~ko:"퓨전 패널 실행 요청됨" ~en:"Fusion run launched")
      in
      (next, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_fusion_runs } ])
  | Msg.Reply_fusion_launch (Error err) ->
      let runtime = Runtime_store.set_fusion_submitting false m.runtime in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "fusion")
          ~context:(Say.make ~ko:"퓨전 실행" ~en:"Fusion launch")
          err { m with runtime }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_tool_series (Ok series) ->
      let next =
        {
          m with
          runtime =
            Runtime_store.apply_tool_series ~observed_at:now series m.runtime;
        }
        |> refresh_sandboxes_fallback ~now
      in
      (next, [])
  | Msg.Reply_tool_series (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with tool_series = settle_failed_read x.tool_series })))
        ~source:(Health.Source_runtime "tools") ~ko:"도구 시계열 조회"
        ~en:"Tool series fetch" err
  | Msg.Reply_tool_series_summary { tool; since_hours; result = Ok summary } ->
      let _, expected_hours =
        Runtime_store.tools_window_params m.runtime.tools_window
      in
      let runtime =
        match tool with
        | Some t_name ->
            if Int.equal since_hours expected_hours then
              Runtime_store.apply_tool_detail_series ~observed_at:now
                ~tool:t_name summary m.runtime
            else m.runtime
        | None ->
            if Int.equal since_hours expected_hours then
              Runtime_store.apply_tool_series_summary
                ~update_24h:(Int.equal since_hours 24)
                ~observed_at:now summary m.runtime
            else m.runtime
      in
      let next = { m with runtime } |> refresh_sandboxes_fallback ~now in
      (next, [])
  | Msg.Reply_tool_series_summary { tool; since_hours = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               match tool with
               | Some _ ->
                   { x with tool_detail_series = settle_failed_read x.tool_detail_series }
               | None ->
                   { x with tool_series_summary = settle_failed_read x.tool_series_summary })))
        ~source:(Health.Source_runtime "tools") ~ko:"도구 시계열 요약 조회"
        ~en:"Tool series summary fetch" err
  | Msg.Reply_tools_dashboard { keeper = req_keeper; result = Ok snap } ->
      if snap.is_warming then
        ( {
            m with
            runtime =
              {
                m.runtime with
                tools_dashboard =
                  Observed.settle Observed.answer_not_ready
                    m.runtime.tools_dashboard;
              };
          }
        , [] )
      else
      let keeper_names =
        match Observed.to_option m.fleet.keepers with
        | Some ks ->
            List.map (fun (k : Wire_fleet.keeper_summary) -> k.name) ks
        | None -> []
      in
      let expected_keeper =
        Runtime_store.selected_tools_surface_keeper ~keeper_names m.runtime
      in
      let prev_surf =
        Option.bind
          (Observed.to_option m.runtime.tools_dashboard)
          (fun (d : Wire_runtime.tools_dashboard_snapshot) ->
            d.effective_keeper_surface)
      in
      let guarded_snap =
        match expected_keeper with
        | Some exp -> (
            match req_keeper with
            | Some rk when String.equal rk exp -> (
                match snap.effective_keeper_surface with
                | Some
                    ( Wire_runtime.Keeper_surface_available { keeper_name; _ }
                    | Wire_runtime.Keeper_surface_unavailable { keeper_name; _ }
                    ) ->
                    if String.equal keeper_name exp then snap
                    else { snap with effective_keeper_surface = prev_surf }
                | None -> snap)
            | Some _ | None ->
                { snap with effective_keeper_surface = prev_surf })
        | None -> snap
      in
      ( {
          m with
          runtime =
            Runtime_store.apply_tools_dashboard ~observed_at:now guarded_snap
              m.runtime;
        }
      , [] )
  | Msg.Reply_tools_dashboard { keeper = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with tools_dashboard = settle_failed_read x.tools_dashboard })))
        ~source:(Health.Source_runtime "tools") ~ko:"도구 대시보드 조회"
        ~en:"Tools dashboard fetch" err
  | Msg.Reply_skills (Ok snap) ->
      let next =
        {
          m with
          runtime = Runtime_store.apply_skills ~observed_at:now snap m.runtime;
        }
      in
      let followup =
        match Model.active_inspector next with
        | Some (Nav.Skill_inspector _) ->
            View_fetches.fetches_for_current_view next
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
        | None ->
            []
      in
      (next, followup)
  | Msg.Reply_skills (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let skills = Observed.settle Observed.answer_absent m.runtime.skills in
          ({ m with runtime = { m.runtime with skills } }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with skills = settle_failed_read x.skills })))
            ~source:(Health.Source_runtime "skills") ~ko:"스킬 스냅샷 조회"
            ~en:"Skills snapshot fetch" err)
  | Msg.Reply_connectors (Ok conns) ->
      let runtime =
        Runtime_store.apply_connectors ~observed_at:now conns m.runtime
      in
      let next = { m with runtime } in
      let name_cmds =
        if
          Option.is_none (Model.active_inspector next)
          && Nav.equal_workspace next.nav.workspace Nav.Runtime
          && Nav.equal_runtime_tab next.runtime.active_tab
               Nav.Runtime_connectors
        then
          match Runtime_store.selected_connector next.runtime with
          | None -> []
          | Some c ->
              let scope = Wire_runtime.Channel_names in
              (match Runtime_store.connector_name_page ~connector_id:c.connector_id ~scope next.runtime with
              | Observed.Unreported ->
                  [ Cmd.Http_get
                      { epoch = next.epoch;
                        req = Cmd.Get_connector_names { connector = c.connector_id; scope } } ]
              | Observed.Loading _ | Observed.Value _ | Observed.Absent | Observed.Failed _ -> [])
        else []
      in
      (next, name_cmds)
  | Msg.Reply_connectors (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with connectors = settle_failed_read x.connectors })))
        ~source:(Health.Source_runtime "connectors") ~ko:"커넥터 조회"
        ~en:"Connectors fetch" err
  | Msg.Reply_browser_lane (Ok bl) ->
      let runtime =
        Runtime_store.apply_browser_lane ~observed_at:now bl m.runtime
      in
      let next = { m with runtime } in
      let tab_cmds =
        if
          Option.is_none (Model.active_inspector next)
          && Nav.equal_workspace next.nav.workspace Nav.Runtime
          && Nav.equal_runtime_tab next.runtime.active_tab
               Nav.Runtime_addons_browser
        then
          match Runtime_store.selected_browser_client next.runtime with
          | Some cl ->
              let already_settled =
                match
                  Runtime_store.browser_tabs_for ~client_id:cl.client_id
                    next.runtime
                with
                | Observed.Value { freshness = Observed.Fresh; _ }
                | Observed.Failed { retryable = false; _ } ->
                    true
                | Observed.Loading _
                | Observed.Value { freshness = Observed.Stale; _ }
                | Observed.Absent
                | Observed.Unreported
                | Observed.Failed { retryable = true; _ } ->
                    false
              in
              if already_settled then []
              else
                [
                  Cmd.Http_post
                    {
                      epoch = next.epoch;
                      req = Cmd.Post_browser_tabs { client_id = cl.client_id };
                    };
                ]
          | None -> []
        else []
      in
      (next, tab_cmds)
  | Msg.Reply_browser_lane (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with browser_lane = settle_failed_read x.browser_lane })))
        ~source:(Health.Source_runtime "browser") ~ko:"브라우저 레인 조회"
        ~en:"Browser lane fetch" err
  | Msg.Reply_browser_tabs { client_id; result = Ok resp } ->
      (* Guard against stale tab responses after the operator selected another client. *)
      let matches_selected =
        match Runtime_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> false
      in
      if not matches_selected then (m, [])
      else
        ( {
            m with
            runtime =
              Runtime_store.apply_browser_tabs ~observed_at:now ~client_id resp
                m.runtime;
          }
        , [] )
  | Msg.Reply_browser_tabs { client_id; result = Error err } ->
      let matches_selected =
        match Runtime_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> false
      in
      if not matches_selected then (m, [])
      else
        let retryable =
          match err with
          | Msg.Transport _ -> true
          | Msg.Http_error { status; _ } -> status >= 500 || status = 429
          | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> false
        in
        let runtime =
          Runtime_store.mark_browser_tabs_failed ~at:now ~client_id
            ~reason:(Msg.http_error_detail err) ~retryable m.runtime
        in
        record_http_incident ~now ~source:(Health.Source_runtime "browser_tabs")
          ~context:(Say.make ~ko:"브라우저 탭 목록 조회" ~en:"Browser tabs fetch")
          err { m with runtime }
  | Msg.Reply_lane_addons (Ok snap) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_lane_addons ~observed_at:now snap m.runtime;
        }
      , [] )
  | Msg.Reply_lane_addons (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              lane_addons =
                settle_failed ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.lane_addons;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with lane_addons = settle_failed_read x.lane_addons })))
            ~source:(Health.Source_runtime "lane_addons")
            ~ko:"애드온 레인 조회" ~en:"Lane addons fetch" err)
  | Msg.Reply_lane_addon_asks (Ok asks) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_lane_addon_asks ~observed_at:now asks m.runtime;
        }
      , [] )
  | Msg.Reply_lane_addon_asks (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          let runtime =
            {
              m.runtime with
              lane_addon_asks =
                settle_failed ~reason:(Msg.http_error_detail err)
                  ~retryable:false m.runtime.lane_addon_asks;
            }
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     lane_addon_asks = settle_failed_read x.lane_addon_asks;
                   })))
            ~source:(Health.Source_runtime "lane_addon_asks")
            ~ko:"애드온 질문 목록 조회" ~en:"Lane addon asks fetch" err)
  | Msg.Reply_lane_addon_ask_answer { declaration_id; ask_id; result = Ok () }
    ->
      let nav, ask_modal =
        match m.ask_modal with
        | Some modal when String.equal modal.ask.ask_id ask_id
            && Option.equal String.equal modal.lane_addon_declaration_id (Some declaration_id) ->
            let nav =
              match m.nav.overlay with
              | Some Nav.Ask_answer -> { m.nav with overlay = None }
              | Some
                  ( Nav.Palette
                  | Nav.Account
                  | Nav.Settings _
                  | Nav.Incidents
                  | Nav.Queue_context _
                  | Nav.Inline_action _
                  | Nav.Help
                  | Nav.System_gate _ )
              | None ->
                  m.nav
            in
            (nav, None)
        | Some _ | None -> (m.nav, m.ask_modal)
      in
      let next =
        { m with nav; ask_modal }
        |> Model.with_toast ~now ~level:Model.Toast_success
             (Say.make ~ko:"애드온 질문 응답이 기록되었습니다"
                ~en:"Lane addon ask answered")
      in
      ( next
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addon_asks { include_resolved = false } };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons };
        ] )
  | Msg.Reply_lane_addon_ask_answer { declaration_id; ask_id; result = Error err }
    ->
      let ask_modal =
        match (err, m.ask_modal) with
        | Msg.Workspace_mismatch _, _ -> None
        | ( (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _)
          , Some modal )
          when String.equal modal.ask.ask_id ask_id
            && Option.equal String.equal modal.lane_addon_declaration_id (Some declaration_id) ->
            Some
              {
                modal with
                submitting = false;
                error = Some (Msg.http_error_summary err);
              }
        | (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _), (Some _ | None)
          ->
            m.ask_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "lane_addon_asks")
          ~context:(Say.make ~ko:"애드온 질문 응답" ~en:"Lane addon ask answer")
          err { m with ask_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_keeper_purge { keeper; result = Ok () } ->
      let matches_purge = function
        | Nav.Keeper_purge_confirm { keeper = mk } -> String.equal mk keeper
        | Nav.Btw_query
        | Nav.Default_route_edit
        | Nav.Lane_rename_form _
        | Nav.Addon_decl_form _
        | Nav.Addon_act_form _
        | Nav.Browser_interact_form _
        | Nav.Gate_reject _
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
        | Nav.Fusion_launch_form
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
        | Nav.Skill_create_form
        | Nav.Preset_create_form
        | Nav.Skill_edit_form _
        | Nav.Skill_delete_confirm _
        | Nav.Prompt_override_form _
        | Nav.Runtime_param_set_form _
        | Nav.Tool_execute_form _
        | Nav.Keeper_control_confirm _
        | Nav.Keeper_clear_form _
        | Nav.Keeper_operator_note_form _
        | Nav.Discord_reply_form _
        | Nav.Code_search_form
        | Nav.Runtime_lane_create
        | Nav.Runtime_lane_edit _
        | Nav.Runtime_lane_delete _
        | Nav.Task_create_form
        | Nav.Task_transition_form _
        | Nav.Task_link_goal _
        | Nav.Goal_upsert_form _
        | Nav.Board_delete_post _
        | Nav.Keeper_lifecycle_form _
        | Nav.Addon_attach_form
        | Nav.Addon_detach_confirm _
        | Nav.Addon_invoke_action _
        | Nav.Setup_login_input_form _ ->
            false
      in
      let close_modal =
        match m.inline_modal with
        | Some modal -> modal.submitting && matches_purge modal.kind
        | None -> false
      in
      let viewing_purged_keeper =
        Nav.equal_workspace m.nav.workspace Nav.Keepers
        && Option.is_none (Model.active_inspector m)
        &&
        match Model.selected_keeper_name m with
        | Some name -> String.equal name keeper
        | None -> false
      in
      let nav0 =
        if viewing_purged_keeper then
          {
            m.nav with
            zoomed = false;
            pre_zoom_pane_index = None;
            pane_index = 0;
            keeper_detail_scroll_offset = 0;
            filter_focused = false;
          }
        else m.nav
      in
      let drafts =
        if viewing_purged_keeper then Drafts.set_focus false m.drafts
        else m.drafts
      in
      let nav =
        if not close_modal then nav0
        else
          match nav0.overlay with
          | Some (Nav.Inline_action k) when matches_purge k ->
              { nav0 with overlay = nav0.return_overlay; return_overlay = None }
          | Some
              ( Nav.Inline_action _
              | Nav.Palette
              | Nav.Account
              | Nav.Settings _
              | Nav.Incidents
              | Nav.Queue_context _
              | Nav.Ask_answer
              | Nav.Help
              | Nav.System_gate _ )
          | None ->
              nav0
      in
      let inline_modal = if close_modal then None else m.inline_modal in
      let next =
        { m with nav; drafts; inline_modal }
        |> Model.with_toast ~now ~level:Model.Toast_success
             (Say.make ~ko:("키퍼 영구 삭제 요청 완료: @" ^ keeper)
                ~en:("Keeper purge accepted: @" ^ keeper))
      in
      (next, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_keepers_roster } ])
  | Msg.Reply_keeper_purge { keeper; result = Error err } ->
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Keeper_purge_confirm { keeper = mk }
              when modal.submitting && String.equal mk keeper ->
                {
                  modal with
                  submitting = false;
                  error = Some (Msg.http_error_detail err);
                }
            | Nav.Keeper_purge_confirm _
            | Nav.Btw_query
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Skill_create_form
            | Nav.Preset_create_form
            | Nav.Skill_edit_form _
            | Nav.Skill_delete_confirm _
            | Nav.Prompt_override_form _
            | Nav.Runtime_param_set_form _
            | Nav.Tool_execute_form _
            | Nav.Keeper_control_confirm _
            | Nav.Keeper_clear_form _
            | Nav.Keeper_operator_note_form _
            | Nav.Discord_reply_form _
            | Nav.Code_search_form
            | Nav.Runtime_lane_create
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_create_form
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Addon_attach_form
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_keeper keeper)
          ~context:
            (Say.make ~ko:("키퍼 삭제: @" ^ keeper) ~en:("Purge keeper: @" ^ keeper))
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_mcp_clients (Ok clients) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_mcp_clients ~observed_at:now clients m.runtime;
        }
      , [] )
  | Msg.Reply_mcp_clients (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with mcp_clients = settle_failed_read x.mcp_clients })))
        ~source:(Health.Source_runtime "clients") ~ko:"클라이언트 조회"
        ~en:"MCP clients fetch" err
  | Msg.Reply_sandboxes (Ok None) ->
      let sandboxes = Observed.settle Observed.answer_not_ready m.infra.sandboxes in
      { m with infra = { m.infra with sandboxes } }, []
  | Msg.Reply_sandboxes (Ok (Some sb)) ->
      finish_fleet_sandboxes (Infra_store.apply_sandboxes ~observed_at:now sb m.infra) m
  | Msg.Reply_sandboxes (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          finish_fleet_sandboxes (Model.sandboxes_from_roster ~now m) m
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_infra (fun (x : Infra_store.t) ->
                   let retain = sandbox_read_can_retain err in
                   let last = if retain then x.sandboxes else Observed.unreported in
                   { x with
                     sandboxes = settle_failed_read last;
                     sandboxes_fallback_404 = retain && x.sandboxes_fallback_404 })))
            ~source:(Health.Source_sandbox "fleet") ~ko:"샌드박스 조회"
            ~en:"Sandboxes fetch" err)
  | Msg.Reply_keeper_sandbox { keeper; result } ->
      let read = Infra_store.keeper_sandbox_read_for ~keeper m.infra in
      let settled, cmds =
        match result with
        | Ok ks ->
            let infra =
              Infra_store.set_keeper_sandbox ~keeper
                (Observed.settle
                   (Observed.answer ~observed_at:now ks)
                   (Infra_store.keeper_sandbox_for ~keeper m.infra))
                m.infra
            in
            ({ m with infra }, [])
        | Error err when sandbox_error_matches ~status:503 ~code:Wire_common.Sandbox_probe_pending err ->
            let pending = Observed.settle Observed.answer_not_ready read.observation in
            { m with infra = Infra_store.set_keeper_sandbox ~keeper ~retain_detail:true pending m.infra }, []
        | Error err ->
            if sandbox_error_matches ~status:404 ~code:Wire_common.Sandbox_telemetry_missing err then
              let infra = Infra_store.set_keeper_sandbox ~keeper Observed.absent m.infra in
              ({ m with infra }, [])
            else
              read_err_reply
                ~fail:
                  (fun { settle_failed_read } ->
                    (on_infra (fun x ->
                       Infra_store.set_keeper_sandbox ~keeper
                         ~retain_detail:(sandbox_read_can_retain err)
                         (settle_failed_read Observed.unreported) x)))
                ~source:(Health.Source_sandbox keeper) ~ko:"키퍼 샌드박스 조회"
                ~en:"Keeper sandbox fetch" err
      in
      let followup =
        if read.invalidated_during_read && Epoch.equal m.epoch settled.epoch then
          View_fetches.sandbox_detail_fetch ~keeper settled
        else []
      in
      (settled, cmds @ followup)
  | Msg.Reply_repositories (Ok repos) ->
      let infra =
        Infra_store.apply_repositories ~observed_at:now repos m.infra
      in
      let next = { m with infra } in
      let extra_cmds =
        if
          Nav.equal_workspace next.nav.workspace Nav.Infra
          && Nav.equal_infra_tab next.infra.active_tab Nav.Infra_repos_changes
        then View_fetches.fetches_for_current_view next
        else []
      in
      (next, extra_cmds)
  | Msg.Reply_repositories (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               { x with repositories = settle_failed_read x.repositories })))
        ~source:Health.Source_client_http ~ko:"저장소 목록 조회"
        ~en:"Repositories fetch" err
  | Msg.Reply_repository_pulls (Ok snap) ->
      ( {
          m with
          infra = Infra_store.apply_repository_pulls ~observed_at:now snap m.infra;
        }
      , [] )
  | Msg.Reply_repository_pulls (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               { x with repository_pulls = settle_failed_read x.repository_pulls })))
        ~source:Health.Source_client_http ~ko:"저장소 PR 조회"
        ~en:"Repository PRs fetch" err
  | Msg.Reply_repository_detail { repo_id; result = Ok obs } ->
      ( {
          m with
          infra =
            Infra_store.apply_repository_detail ~repo_id ~observed_at:now obs
              m.infra;
        }
      , [] )
  | Msg.Reply_repository_detail { repo_id; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (Infra_store.fail_repository_detail ~repo_id (settle_failed_read))))
        ~source:Health.Source_client_http ~ko:"저장소 Git 상태 조회"
        ~en:"Repository git status fetch" err
  | Msg.Reply_repository_activity { repo_id; result = Ok activity } ->
      ( {
          m with
          infra =
            Infra_store.apply_repo_activity ~repo_id ~observed_at:now activity
              m.infra;
        }
      , [] )
  | Msg.Reply_repository_activity { repo_id; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (Infra_store.fail_repo_activity ~repo_id (settle_failed_read))))
        ~source:Health.Source_client_http ~ko:"파일 변경 조회"
        ~en:"File changes fetch" err
  | Msg.Reply_system_logs (Ok entries) ->
      ({ m with infra = Infra_store.apply_log_snapshot entries m.infra }, [])
  | Msg.Reply_system_logs (Error err) ->
      err_reply
        (* The log list has no observation state; the incident carries the failure. *)
        ~fail:Fun.id
        ~source:Health.Source_client_http ~ko:"시스템 로그 조회"
        ~en:"System logs fetch" err
  | Msg.Reply_tui_preferences (Ok prefs) ->
      let config = Config_store.apply_preferences ~observed_at:now prefs m.config in
      let lang =
        if m.cli_lang_override then m.lang
        else match prefs.language with Some l -> l | None -> m.lang
      in
      let theme_preset =
        if m.cli_theme_override then m.theme_preset
        else
          match prefs.theme with
          | Some name -> (
              match Theme.preset_of_name name with
              | Some p -> p
              | None -> m.theme_preset)
          | None -> m.theme_preset
      in
      let knowledge =
        match
          Option.bind prefs.board_sort Wire_knowledge.board_sort_of_string
        with
        | Some sort_by -> Knowledge_store.set_board_sort sort_by m.knowledge
        | None -> m.knowledge
      in
      ({ m with config; lang; theme_preset; knowledge }, [])
  | Msg.Reply_tui_preferences (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_config (fun (x : Config_store.t) ->
               { x with preferences = settle_failed_read x.preferences })))
        ~source:Health.Source_client_http ~ko:"TUI 설정 조회"
        ~en:"TUI preferences fetch" err
  | Msg.Reply_config_schema { target = _; meta; result = Ok schema } ->
      ( {
          m with
          config =
            Config_store.apply_schema ~field_meta:meta ~observed_at:now schema
              m.config;
        }
      , [] )
  | Msg.Reply_config_schema { target; meta = _; result = Error err } ->
      if Config_store.equal_config_target target m.config.target then
        read_err_reply
          ~fail:
            (fun { settle_failed_read } ->
              (on_config (fun (x : Config_store.t) ->
                 { x with schema = settle_failed_read x.schema })))
          ~source:Health.Source_client_http ~ko:"설정 스키마 조회"
          ~en:"Config schema fetch" err
      else (m, [])
  | Msg.Reply_config_patch { target; dry_run; result = Ok resp } ->
      let matches_current =
        Config_store.equal_config_target target m.config.target
      in
      let config =
        Config_store.apply_patch_response ~target ~dry_run resp m.config
      in
      let next = { m with config } in
      if dry_run then
        if matches_current then
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"TOML 변경 미리보기 준비됨"
                 ~en:"TOML diff preview ready")
              next
          , [] )
        else (next, [])
      else
        let next =
          Model.with_toast ~now ~level:Model.Toast_success
            (Say.make ~ko:"설정이 원자적으로 저장되었습니다"
               ~en:"Configuration saved atomically")
            next
        in
        let refresh_cmds =
          if matches_current then
            [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req = Cmd.Get_config_schema next.config.target;
                };
            ]
          else []
        in
        (next, refresh_cmds)
  | Msg.Reply_config_patch { target; dry_run; result = Error err } ->
      let config =
        Config_store.apply_patch_error ~target ~dry_run
          (Msg.http_error_detail err) m.config
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (if dry_run then Say.make ~ko:"설정 미리보기" ~en:"Config dry-run"
            else Say.make ~ko:"설정 저장" ~en:"Config save")
          err { m with config }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_action_ack { label; ack_scope; for_modal; result = Ok () } ->
      let closes_modal =
        match ack_scope with
        | Msg.Ack_close_modal | Msg.Ack_close_modal_and_refresh -> true
        | Msg.Ack_toast_only | Msg.Ack_refresh_view | Msg.Ack_editor_saved ->
            false
      in
      let should_refresh =
        match ack_scope with
        | Msg.Ack_refresh_view
        | Msg.Ack_close_modal_and_refresh
        | Msg.Ack_editor_saved ->
            true
        | Msg.Ack_toast_only | Msg.Ack_close_modal -> false
      in
      let ack_matches_modal (modal : Model.inline_modal_state) =
        closes_modal
        && modal.submitting
        &&
        match for_modal with
        | None -> false
        | Some (Nav.Harness_overrule ack_hash) -> (
            match modal.kind with
            | Nav.Harness_overrule modal_hash ->
                let raw =
                  String.trim (Model.modal_field_value ~key:"notes_hash" modal)
                in
                let effective =
                  if String.equal raw "" then String.trim modal_hash else raw
                in
                String.equal effective ack_hash
            | Nav.Btw_query
            | Nav.Gate_reject _
            | Nav.Verification_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Setup_login_input_form _ ->
                false)
        | Some (Nav.Addon_detach_confirm { instance_id = ack_id; _ }) -> (
            match modal.kind with
            | Nav.Addon_detach_confirm { instance_id = mid; _ } ->
                String.equal mid ack_id
            | Nav.Btw_query
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Skill_create_form
            | Nav.Preset_create_form
            | Nav.Skill_edit_form _
            | Nav.Skill_delete_confirm _
            | Nav.Prompt_override_form _
            | Nav.Runtime_param_set_form _
            | Nav.Tool_execute_form _
            | Nav.Keeper_control_confirm _
            | Nav.Keeper_clear_form _
            | Nav.Keeper_operator_note_form _
            | Nav.Discord_reply_form _
            | Nav.Code_search_form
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
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _ ->
                false)
        | Some (Nav.Addon_invoke_action { instance_id = ack_id; _ }) -> (
            match modal.kind with
            | Nav.Addon_invoke_action { instance_id = mid; _ } ->
                String.equal mid ack_id
            | Nav.Btw_query
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Skill_create_form
            | Nav.Preset_create_form
            | Nav.Skill_edit_form _
            | Nav.Skill_delete_confirm _
            | Nav.Prompt_override_form _
            | Nav.Runtime_param_set_form _
            | Nav.Tool_execute_form _
            | Nav.Keeper_control_confirm _
            | Nav.Keeper_clear_form _
            | Nav.Keeper_operator_note_form _
            | Nav.Discord_reply_form _
            | Nav.Code_search_form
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
            | Nav.Setup_login_input_form _ ->
                false)
        | Some
            (( Nav.Btw_query
             | Nav.Gate_reject _
             | Nav.Verification_reject _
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
             | Nav.Fusion_launch_form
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
             | Nav.Setup_login_input_form _ ) as kind) ->
            Nav.equal_inline_action_kind modal.kind kind
            || (Nav.equal_inline_action_kind kind Nav.Board_new_post
                && Nav.equal_inline_action_kind modal.kind
                     Nav.Board_goal_proposal)
      in
      let close_inline_modal =
        match m.inline_modal with
        | Some modal -> ack_matches_modal modal
        | None -> false
      in
      let nav, inline_modal =
        if not close_inline_modal then (m.nav, m.inline_modal)
        else
          let nav' =
            match m.nav.overlay with
            | Some (Nav.Inline_action _) ->
                { m.nav with overlay = m.nav.return_overlay; return_overlay = None }
            | Some
                ( Nav.Palette
                | Nav.Account
                | Nav.Settings _
                | Nav.Incidents
                | Nav.Queue_context _
                | Nav.Ask_answer
                | Nav.Help
                | Nav.System_gate _ )
            | None ->
                m.nav
          in
          (nav', None)
      in
      let config =
        match ack_scope with
        | Msg.Ack_editor_saved -> Config_store.clear_dirty m.config
        | Msg.Ack_toast_only
        | Msg.Ack_close_modal
        | Msg.Ack_refresh_view
        | Msg.Ack_close_modal_and_refresh ->
            m.config
      in
      let clear_board_atts =
        Option.equal Nav.equal_inline_action_kind for_modal
          (Some Nav.Board_new_post)
        &&
        match m.inline_modal with
        | Some modal
          when Nav.equal_inline_action_kind modal.kind Nav.Board_goal_proposal
          ->
            false
        | Some _ | None -> true
      in
      let drafts =
        if clear_board_atts then Drafts.clear_board_attachments m.drafts
        else m.drafts
      in
      let next =
        Model.with_toast ~now ~level:Model.Toast_success label
          { m with nav; inline_modal; config; drafts }
      in
      let cmds =
        if should_refresh then
          View_fetches.fetches_for_current_view ~force:true next
        else []
      in
      let work =
        List.fold_left invalidate_reread_work_slot next.work (Cmd.flatten cmds)
      in
      ({ next with work }, cmds)
  | Msg.Reply_mcp_action_refused { modal; reason } ->
      let detail = Chat_transcript.scrub_secrets_in_text reason |> Text_util.sanitize_single_line in
      let short = Masc_tui_term.Grapheme.truncate_to_width ~max_width:200 ~ellipsis:"..." detail in
      let summary = Say.make ~ko:("요청 거절: " ^ short) ~en:("Request refused: " ^ short) in
      let inline_modal = Option.map (fun (current : Model.inline_modal_state) ->
          if current.submitting && Nav.equal_inline_action_kind current.kind modal
          then { current with submitting = false; error = Some detail }
          else current) m.inline_modal in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix ~source:Health.Source_client_http
          ~summary ~detail ~status:Health.Resolved m.incidents
      in
      Model.with_toast ~now ~level:Model.Toast_error summary { m with inline_modal; incidents }, []
  | Msg.Reply_action_ack { label; ack_scope; for_modal; result = Error err } ->
      let touches_modal =
        match ack_scope with
        | Msg.Ack_close_modal | Msg.Ack_close_modal_and_refresh -> true
        | Msg.Ack_toast_only | Msg.Ack_refresh_view | Msg.Ack_editor_saved ->
            false
      in
      let ack_matches_modal (modal : Model.inline_modal_state) =
        touches_modal
        && modal.submitting
        &&
        match for_modal with
        | None -> false
        | Some (Nav.Harness_overrule ack_hash) -> (
            match modal.kind with
            | Nav.Harness_overrule modal_hash ->
                let raw =
                  String.trim (Model.modal_field_value ~key:"notes_hash" modal)
                in
                let effective =
                  if String.equal raw "" then String.trim modal_hash else raw
                in
                String.equal effective ack_hash
            | Nav.Btw_query
            | Nav.Gate_reject _
            | Nav.Verification_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Setup_login_input_form _ ->
                false)
        | Some (Nav.Addon_detach_confirm { instance_id = ack_id; _ }) -> (
            match modal.kind with
            | Nav.Addon_detach_confirm { instance_id = mid; _ } ->
                String.equal mid ack_id
            | Nav.Btw_query
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Skill_create_form
            | Nav.Preset_create_form
            | Nav.Skill_edit_form _
            | Nav.Skill_delete_confirm _
            | Nav.Prompt_override_form _
            | Nav.Runtime_param_set_form _
            | Nav.Tool_execute_form _
            | Nav.Keeper_control_confirm _
            | Nav.Keeper_clear_form _
            | Nav.Keeper_operator_note_form _
            | Nav.Discord_reply_form _
            | Nav.Code_search_form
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
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _ ->
                false)
        | Some (Nav.Addon_invoke_action { instance_id = ack_id; _ }) -> (
            match modal.kind with
            | Nav.Addon_invoke_action { instance_id = mid; _ } ->
                String.equal mid ack_id
            | Nav.Btw_query
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Skill_create_form
            | Nav.Preset_create_form
            | Nav.Skill_edit_form _
            | Nav.Skill_delete_confirm _
            | Nav.Prompt_override_form _
            | Nav.Runtime_param_set_form _
            | Nav.Tool_execute_form _
            | Nav.Keeper_control_confirm _
            | Nav.Keeper_clear_form _
            | Nav.Keeper_operator_note_form _
            | Nav.Discord_reply_form _
            | Nav.Code_search_form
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
            | Nav.Setup_login_input_form _ ->
                false)
        | Some
            (( Nav.Btw_query
             | Nav.Gate_reject _
             | Nav.Verification_reject _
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
             | Nav.Fusion_launch_form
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
             | Nav.Setup_login_input_form _ ) as kind) ->
            Nav.equal_inline_action_kind modal.kind kind
            || (Nav.equal_inline_action_kind kind Nav.Board_new_post
                && Nav.equal_inline_action_kind modal.kind
                     Nav.Board_goal_proposal)
      in
      let inline_modal =
        if not touches_modal then m.inline_modal
        else
          Option.map
            (fun (modal : Model.inline_modal_state) ->
              if ack_matches_modal modal then
                {
                  modal with
                  submitting = false;
                  error = Some (Msg.http_error_detail err);
                }
              else modal)
            m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:label err { m with inline_modal }
      in
      let toast_msg =
        match err with
        | Msg.Transport (Health.Other_io _) -> label
        | Msg.Transport
            ( Health.Connect_refused
            | Health.Timeout
            | Health.Timeout_detail _
            | Health.Http_status _
            | Health.Stream_eof
            | Health.Protocol_error _ )
        | Msg.Workspace_mismatch _
        | Msg.Http_error _
        | Msg.Decode_error _ ->
            Msg.http_error_summary err
      in
      (Model.with_toast ~now ~level:Model.Toast_error toast_msg next, cmds)
  (* --- Wave 3 Replies --- *)
  | Msg.Reply_fusion_runs_snapshot (Ok snap) ->
      let runtime =
        Runtime_store.apply_fusion_runs_snapshot ~observed_at:now snap m.runtime
      in
      let next = { m with runtime } in
      let selected_run =
        if Nav.equal_workspace next.nav.workspace Nav.Runtime
           && Nav.equal_runtime_tab next.runtime.active_tab Nav.Runtime_fusion
        then
          match Model.active_inspector next with
          | None -> Runtime_store.selected_fusion_run next.runtime
          | Some _ ->
            List.find_opt
              (fun (run : Wire_runtime.fusion_run) ->
                fusion_detail_matches_active next run.run_id)
              snap.runs
        else None
      in
      let detail_cmds =
          match selected_run with
          | Some run -> (
              if
                Runtime_store.is_retained_fusion_run ~run_id:run.run_id
                  next.runtime
              then
                let need_detail =
                  match
                    Runtime_store.fusion_detail_for ~run_id:run.run_id
                      next.runtime
                  with
                  | None -> true
                  | Some detail ->
                      (match (detail.run.status, run.status) with
                      | Wire_runtime.Fusion_running,
                        (Wire_runtime.Fusion_completed | Wire_runtime.Fusion_failed _) ->
                          true
                      | Wire_runtime.Fusion_running, Wire_runtime.Fusion_running
                      | (Wire_runtime.Fusion_completed | Wire_runtime.Fusion_failed _),
                        (Wire_runtime.Fusion_running | Wire_runtime.Fusion_completed
                        | Wire_runtime.Fusion_failed _) ->
                          false)
                in
                if need_detail then
                  [
                    Cmd.Http_get
                      {
                        epoch = next.epoch;
                        req = Cmd.Get_fusion_run_detail { run_id = run.run_id };
                      };
                  ]
                else []
              else
                match
                  Runtime_store.historical_evidence_for_run ~run_id:run.run_id
                    next.runtime
                with
                | Some hist
                  when Option.is_none
                         (Runtime_store.fusion_board_evidence_for
                            ~post_id:hist.post_id next.runtime) ->
                    [
                      Cmd.Http_get
                        {
                          epoch = next.epoch;
                          req =
                            Cmd.Get_fusion_board_evidence
                              { post_id = hist.post_id };
                        };
                    ]
                | Some _ | None -> [])
          | None -> []
      in
      (next, detail_cmds)
  | Msg.Reply_fusion_runs_snapshot (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with fusion_runs = settle_failed_read x.fusion_runs })))
        ~source:Health.Source_client_http ~ko:"퓨전 실행 목록 조회"
        ~en:"Fusion runs fetch" err
  | Msg.Reply_fusion_run_detail { run_id; result = Ok detail } ->
      if not (fusion_detail_matches_active m run_id) then (m, [])
      else
        ( {
            m with
            runtime =
              Runtime_store.apply_fusion_detail ~observed_at:now ~run_id detail
                m.runtime;
          }
        , [] )
  | Msg.Reply_fusion_run_detail { run_id; result = Error err } -> (
      match err with
      | Msg.Workspace_mismatch _ ->
          err_reply ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"퓨전 상세 조회" ~en:"Fusion detail fetch" err
      | Msg.Http_error { status = 404; _ } -> (m, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          if not (fusion_detail_matches_active m run_id) then (m, [])
          else
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_store.t) ->
                     { x with fusion_detail = settle_failed_read x.fusion_detail })))
              ~source:Health.Source_client_http ~ko:"퓨전 상세 조회"
              ~en:"Fusion detail fetch" err)
  | Msg.Reply_fusion_config (Ok cfg) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_fusion_config ~observed_at:now cfg m.runtime;
        }
      , [] )
  | Msg.Reply_fusion_config (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let runtime =
            Runtime_store.mark_fusion_config_denied ~at:now
              ~reason:(Msg.http_error_detail err) m.runtime
          in
          ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with fusion_config = settle_failed_read x.fusion_config })))
            ~source:Health.Source_client_http ~ko:"퓨전 설정 조회"
            ~en:"Fusion config fetch" err)
  | Msg.Reply_fusion_board_evidence { post_id; result = Ok post } ->
      let runtime =
        Runtime_store.apply_fusion_board_evidence ~observed_at:now ~post_id post
          m.runtime
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:("보드 증거 로드됨: " ^ post_id)
             ~en:("Loaded board evidence: " ^ post_id))
          { m with runtime }
      , [] )
  | Msg.Reply_fusion_board_evidence { post_id = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               {
                 x with
                 fusion_board_evidence =
                   settle_failed_read x.fusion_board_evidence;
               })))
        ~source:Health.Source_client_http ~ko:"퓨전 보드 증거 조회"
        ~en:"Fusion board evidence fetch" err
  | Msg.Reply_harness_health_started since_ns ->
      ( { m with
          work =
            Work_store.start_harness_read
              ~read:(Cmd.read_of_get ~epoch:m.epoch ~now:since_ns Cmd.Get_harness_health)
              m.work }
      , [] )
  | Msg.Reply_harness_health (Ok hh) ->
      ( {
          m with
          work = Work_store.apply_harness_health ~observed_at:now hh m.work;
        }
      , [] )
  | Msg.Reply_harness_health (Error err) ->
      let request = Say.make ~ko:"하네스 상태 조회" ~en:"Harness health fetch" in
      let failure = Msg.read_failure ~request ~at:now err in
      err_reply ~fail:(on_work (Work_store.fail_harness_read failure))
        ~source:Health.Source_client_http ~ko:request.ko ~en:request.en err
  | Msg.Reply_verification_evidence { verification_id; result = Ok bundle } ->
      if not (verification_evidence_matches_active m verification_id) then
        (m, [])
      else
        ( {
            m with
            work =
              Work_store.apply_verification_evidence ~observed_at:now
                ~verification_id bundle m.work;
          }
        , [] )
  | Msg.Reply_verification_evidence { verification_id; result = Error err } -> (
      match err with
      | Msg.Workspace_mismatch _ ->
          err_reply ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"검증 증거 조회" ~en:"Verification evidence fetch" err
      | Msg.Http_error { status = 401 | 403; _ } ->
          if not (verification_evidence_matches_active m verification_id) then
            (m, [])
          else
            let work =
              Work_store.mark_verification_evidence_denied ~at:now
                ~reason:(Msg.http_error_detail err) m.work
            in
            ({ m with work }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          if not (verification_evidence_matches_active m verification_id) then
            (m, [])
          else
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_work (fun (x : Work_store.t) ->
                     {
                       x with
                       verification_evidence =
                         settle_failed_read x.verification_evidence;
                     })))
              ~source:Health.Source_client_http ~ko:"검증 증거 조회"
              ~en:"Verification evidence fetch" err)
  | Msg.Reply_verification_summary (Ok summary) ->
      ( {
          m with
          work =
            Work_store.apply_verification_summary ~observed_at:now summary m.work;
        }
      , [] )
  | Msg.Reply_verification_summary (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 verification_summary = settle_failed_read x.verification_summary;
               })))
        ~source:Health.Source_client_http ~ko:"검증 요약 조회"
        ~en:"Verification summary fetch" err
  | Msg.Reply_verification_specs (Ok specs) ->
      ( {
          m with
          work =
            Work_store.apply_verification_specs ~observed_at:now specs m.work;
        }
      , [] )
  | Msg.Reply_verification_specs (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 verification_specs = settle_failed_read x.verification_specs;
               })))
        ~source:Health.Source_client_http ~ko:"TLA+ 명세 조회"
        ~en:"Verification specs fetch" err
  | Msg.Reply_verification_tlc_results (Ok tlc) ->
      ( {
          m with
          work =
            Work_store.apply_verification_tlc_results ~observed_at:now tlc m.work;
        }
      , [] )
  | Msg.Reply_verification_tlc_results (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 verification_tlc_results =
                   settle_failed_read x.verification_tlc_results;
               })))
        ~source:Health.Source_client_http ~ko:"TLC 결과 조회"
        ~en:"TLC results fetch" err
  | Msg.Reply_activity_events (Ok (items, _next_seq)) ->
      ( {
          m with
          infra = Infra_store.apply_activity_events_backfill items m.infra;
        }
      , [] )
  | Msg.Reply_activity_events (Error err) ->
      err_reply ~fail:Fun.id ~source:Health.Source_client_http
        ~ko:"활동 이벤트 백필 조회" ~en:"Activity events backfill" err
  | Msg.Reply_keeper_runtime_trace { keeper; result = Ok snap } ->
      if not (runtime_trace_matches_active m keeper) then (m, [])
      else
        ( {
            m with
            infra =
              Infra_store.apply_runtime_trace ~observed_at:now ~keeper snap
                m.infra;
          }
        , [] )
  | Msg.Reply_keeper_runtime_trace { keeper; result = Error err } -> (
      match err with
      | Msg.Workspace_mismatch _ ->
          err_reply ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"런타임 트레이스 조회" ~en:"Runtime trace fetch" err
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          if not (runtime_trace_matches_active m keeper) then (m, [])
          else
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_infra (fun (x : Infra_store.t) ->
                     { x with runtime_trace = settle_failed_read x.runtime_trace })))
              ~source:Health.Source_client_http ~ko:"런타임 트레이스 조회"
              ~en:"Runtime trace fetch" err)
  | Msg.Reply_keeper_metrics { keeper; result = Ok snap } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_metrics ~observed_at:now ~keeper snap
              m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_metrics { keeper; result = Error err } ->
      let retryable =
        match err with
        | Msg.Http_error { status = 401 | 403 | 404; _ } -> false
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            true
      in
      let m_failed =
        {
          m with
          keeper_context =
            Keeper_context_store.mark_metrics_failed ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) ~retryable m.keeper_context;
        }
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"키퍼 지표 조회" ~en:"Keeper metrics fetch")
          err m_failed
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_keeper_sandbox_logs { keeper; result = Ok logs } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_sandbox_logs ~observed_at:now ~keeper logs
              m.keeper_context;
        }
      , [] )
  | Msg.Reply_keeper_sandbox_logs { keeper; result = Error err } ->
      let retryable =
        match err with
        | Msg.Http_error { status = 401 | 403 | 404; _ } -> false
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            true
      in
      let m_failed =
        {
          m with
          keeper_context =
            Keeper_context_store.mark_sandbox_logs_failed ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) ~retryable m.keeper_context;
        }
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:"키퍼 샌드박스 로그 조회"
               ~en:"Keeper sandbox logs fetch")
          err m_failed
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_workspace_children { scope; dir; result = Ok nodes } ->
      let infra =
        Infra_store.apply_workspace_children ~scope ~dir nodes m.infra
      in
      ({ m with infra }, [])
  | Msg.Reply_workspace_children { scope = _; dir = _; result = Error err } ->
      err_reply ~fail:Fun.id ~source:Health.Source_client_http
        ~ko:"워크스페이스 트리 조회" ~en:"Workspace tree fetch" err
  | Msg.Reply_workspace_files { scope; result = Ok catalog } ->
      ( {
          m with
          infra =
            Infra_store.apply_workspace_files ~observed_at:now ~scope catalog
              m.infra;
        }
      , [] )
  | Msg.Reply_workspace_files { scope = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code =
                   {
                     x.code with
                     files_catalog = settle_failed_read x.code.files_catalog;
                   };
               })))
        ~source:Health.Source_client_http ~ko:"워크스페이스 파일 목록 조회"
        ~en:"Workspace files fetch" err
  | Msg.Reply_workspace_search { scope; result = Ok res } ->
      let infra =
        Infra_store.apply_workspace_search ~observed_at:now ~scope res m.infra
      in
      let focus_results =
        Option.is_none (Model.active_inspector m)
        && Nav.equal_workspace m.nav.workspace Nav.Infra
        && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
        && Wire_infra.equal_workspace_scope scope m.infra.code.scope
      in
      let nav =
        if focus_results then { m.nav with pane_index = 1 } else m.nav
      in
      ({ m with infra; nav }, [])
  | Msg.Reply_workspace_search { scope = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code =
                   {
                     x.code with
                     search_result = settle_failed_read x.code.search_result;
                   };
               })))
        ~source:Health.Source_client_http ~ko:"코드 검색" ~en:"Code search" err
  | Msg.Reply_workspace_file { scope; path; result = Ok content } ->
      let infra =
        if Option.equal String.equal (Some path) m.infra.code.active_file_path then
          Infra_store.apply_workspace_file ~observed_at:now ~scope ~path content
            m.infra
        else m.infra
      in
      (* The File inspector reads Keeper workspaces only; the slot drops a
         reply for any file other than the one it holds. *)
      let infra =
        match scope with
        | Wire_infra.Ws_keeper keeper ->
            Infra_store.apply_file_peek ~observed_at:now ~keeper ~path content infra
        | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> infra
      in
      ({ m with infra }, [])
  | Msg.Reply_workspace_file { scope; path; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               let x =
                 match scope with
                 | Wire_infra.Ws_keeper keeper ->
                     Infra_store.fail_file_peek ~keeper ~path ~failure:(settle_failed_read) x
                 | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> x
               in
               if Wire_infra.equal_workspace_scope scope x.code.scope
                  && Option.equal String.equal (Some path) x.code.active_file_path
               then
                 { x with
                   code =
                     { x.code with open_file = settle_failed_read x.code.open_file }
                 }
               else x)))
        ~source:Health.Source_client_http ~ko:"파일 내용 조회" ~en:"File read"
        err
  | Msg.Reply_git_branches { scope; result = Ok branches } ->
      ( {
          m with
          infra =
            Infra_store.apply_git_branches ~observed_at:now ~scope branches
              m.infra;
        }
      , [] )
  | Msg.Reply_git_branches { scope = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code =
                   {
                     x.code with
                     git_branches = settle_failed_read x.code.git_branches;
                   };
               })))
        ~source:Health.Source_client_http ~ko:"Git 브랜치 조회"
        ~en:"Git branches fetch" err
  | Msg.Reply_git_worktrees { scope; result = Ok wts } ->
      ( {
          m with
          infra =
            Infra_store.apply_git_worktrees ~observed_at:now ~scope wts m.infra;
        }
      , [] )
  | Msg.Reply_git_worktrees { scope = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code =
                   {
                     x.code with
                     git_worktrees = settle_failed_read x.code.git_worktrees;
                   };
               })))
        ~source:Health.Source_client_http ~ko:"Git 워크트리 조회"
        ~en:"Git worktrees fetch" err
  | Msg.Reply_git_status { scope; result = Ok snap } ->
      let infra = Infra_store.apply_git_status ~observed_at:now ~scope snap m.infra in
      let next = { m with infra } in
      (* The first status in Review picks a change; its diff is the next read. *)
      if
        Option.equal String.equal m.infra.code.active_file_path
          infra.code.active_file_path
      then (next, [])
      else (next, View_fetches.fetches_for_current_view next)
  | Msg.Reply_git_status { scope = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code =
                   {
                     x.code with
                     git_status = settle_failed_read x.code.git_status;
                   };
               })))
        ~source:Health.Source_client_http ~ko:"Git 상태 조회"
        ~en:"Git status fetch" err
  | Msg.Reply_git_blame { scope; path; result = Ok entries } ->
      ( {
          m with
          infra =
            Infra_store.apply_git_blame ~observed_at:now ~scope ~path entries
              m.infra;
        }
      , [] )
  | Msg.Reply_git_blame { scope = _; path = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code =
                   { x.code with git_blame = settle_failed_read x.code.git_blame };
               })))
        ~source:Health.Source_client_http ~ko:"Git blame 조회"
        ~en:"Git blame fetch" err
  | Msg.Reply_git_log { scope; path; result = Ok commits } ->
      ( {
          m with
          infra =
            Infra_store.apply_git_log ~observed_at:now ~scope ~path commits
              m.infra;
        }
      , [] )
  | Msg.Reply_git_log { scope = _; path = _; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               {
                 x with
                 code = { x.code with git_log = settle_failed_read x.code.git_log };
               })))
        ~source:Health.Source_client_http ~ko:"Git 로그 조회"
        ~en:"Git log fetch" err
  | Msg.Reply_git_diff { scope; path; result = Ok diff } ->
      ( {
          m with
          infra =
            Infra_store.apply_git_diff ~observed_at:now ~scope ~path diff m.infra;
        }
      , [] )
  | Msg.Reply_git_diff { scope; path; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_infra (fun (x : Infra_store.t) ->
               if not (Infra_store.git_diff_target_matches ~scope ~path x) then x
               else
                 {
                   x with
                   code =
                     { x.code with git_diff = settle_failed_read x.code.git_diff };
                 })))
        ~source:Health.Source_client_http ~ko:"Git diff 조회"
        ~en:"Git diff fetch" err
  | Msg.Reply_memory_health_keeper { keeper; result = Ok row } ->
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      if not matches_keeper then (m, [])
      else
        ( {
            m with
            knowledge =
              Knowledge_store.apply_memory_health_keeper ~observed_at:now ~keeper
                row m.knowledge;
          }
        , [] )
  | Msg.Reply_memory_health_keeper { keeper; result = Error err } ->
      let active_keeper =
        match Model.active_inspector m with
        | Some _ ->
            None
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> Some name
            | None -> m.knowledge.memory_diff_keeper)
      in
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      let retryable =
        match err with
        | Msg.Http_error { status = 400 | 401 | 403 | 404; _ } -> false
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            true
      in
      let m_failed =
        if matches_keeper then
          {
            m with
            knowledge =
              Knowledge_store.mark_memory_health_keeper_failed ~at:now
                ?active_keeper ~keeper ~reason:(Msg.http_error_detail err)
                ~retryable m.knowledge;
          }
        else m
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:"키퍼 기억 상태 조회"
               ~en:"Keeper memory health fetch")
          err m_failed
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_workspace_memory_ledger (Ok ledger) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_workspace_memory_ledger ~observed_at:now ledger
              m.knowledge;
        }
      , [] )
  | Msg.Reply_workspace_memory_ledger (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_store.mark_workspace_memory_ledger_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:false
                  ~auth_denied:true m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let m_failed =
            {
              m with
              knowledge =
                Knowledge_store.mark_workspace_memory_ledger_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:true
                  ~auth_denied:false m.knowledge;
            }
          in
          let next, cmds =
            record_http_incident ~now ~source:Health.Source_client_http
              ~context:
                (Say.make ~ko:"워크스페이스 기억 원장 조회"
                   ~en:"Workspace memory ledger fetch")
              err m_failed
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))
  | Msg.Reply_workspace_memory_context (Ok ctx) ->
      ( {
          m with
          knowledge =
            Knowledge_store.apply_workspace_memory_context ~observed_at:now ctx
              m.knowledge;
        }
      , [] )
  | Msg.Reply_workspace_memory_context (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              knowledge =
                Knowledge_store.mark_workspace_memory_context_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:false
                  ~auth_denied:true m.knowledge;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let m_failed =
            {
              m with
              knowledge =
                Knowledge_store.mark_workspace_memory_context_failed ~at:now
                  ~reason:(Msg.http_error_detail err) ~retryable:true
                  ~auth_denied:false m.knowledge;
            }
          in
          let next, cmds =
            record_http_incident ~now ~source:Health.Source_client_http
              ~context:
                (Say.make ~ko:"워크스페이스 기억 컨텍스트 조회"
                   ~en:"Workspace memory context fetch")
              err m_failed
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))
  | Msg.Reply_keeper_memory_journal { keeper; result = Ok journal } ->
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      if not matches_keeper then (m, [])
      else
        ( {
            m with
            knowledge =
              Knowledge_store.apply_keeper_memory_journal ~observed_at:now
                ~keeper journal m.knowledge;
          }
        , [] )
  | Msg.Reply_keeper_memory_journal { keeper; result = Error err } -> (
      let active_keeper =
        match Model.active_inspector m with
        | Some _ ->
            None
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> Some name
            | None -> m.knowledge.memory_diff_keeper)
      in
      let matches_keeper =
        match Model.active_inspector m with
        | Some _ ->
            false
        | None -> (
            match Model.selected_keeper_name m with
            | Some name -> String.equal name keeper
            | None -> true)
      in
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let knowledge =
            if matches_keeper then
              Knowledge_store.mark_keeper_memory_journal_failed ~at:now
                ?active_keeper ~keeper ~reason:(Msg.http_error_detail err)
                ~retryable:false ~auth_denied:true m.knowledge
            else
              {
                m.knowledge with
                keeper_memory_journal_auth_denied =
                  Knowledge_store.String_set.add keeper
                    m.knowledge.keeper_memory_journal_auth_denied;
              }
          in
          ({ m with knowledge }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let m_failed =
            if matches_keeper then
              {
                m with
                knowledge =
                  Knowledge_store.mark_keeper_memory_journal_failed ~at:now
                    ?active_keeper ~keeper ~reason:(Msg.http_error_detail err)
                    ~retryable:true ~auth_denied:false m.knowledge;
              }
            else m
          in
          let next, cmds =
            record_http_incident ~now ~source:Health.Source_client_http
              ~context:
                (Say.make ~ko:"키퍼 기억 저널 조회"
                   ~en:"Keeper memory journal fetch")
              err m_failed
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))
  | Msg.Reply_oauth_providers (Ok providers) ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_oauth_providers ~observed_at:now providers
              m.keeper_context;
        }
      , [] )
  | Msg.Reply_oauth_providers (Error err) ->
      read_err_reply
        ~fail:(fun { settle_failed_read } (m : Model.t) ->
          {
            m with
            keeper_context =
              {
                m.keeper_context with
                oauth_providers =
                  settle_failed_read m.keeper_context.oauth_providers;
              };
          })
        ~source:Health.Source_client_http ~ko:"OAuth 공급자 조회"
        ~en:"OAuth providers fetch" err
  | Msg.Reply_oauth_attached_tools { keeper; result = Ok snap } ->
      ( {
          m with
          keeper_context =
            Keeper_context_store.apply_oauth_attached_tools ~observed_at:now
              ~keeper snap m.keeper_context;
        }
      , [] )
  | Msg.Reply_oauth_attached_tools { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( {
              m with
              keeper_context =
                Keeper_context_store.mark_oauth_denied ~at:now ~keeper
                  ~reason:(Msg.http_error_detail err) m.keeper_context;
            }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } (m : Model.t) ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with oauth_attached = settle_failed_read st.oauth_attached }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:Health.Source_client_http ~ko:"OAuth 도구 조회"
            ~en:"OAuth attached tools fetch" err)
  | Msg.Reply_oauth_attempt_status { keeper; provider; attempt_id; result } ->
      let ks = Keeper_context_store.get_keeper ~keeper m.keeper_context in
      (match ks.oauth_pending_login with
      | Some { Keeper_context_store.login = Wire_keeper_context.Oauth_login_exchange ex; reads }
        when String.equal ex.provider provider && String.equal ex.attempt_id attempt_id ->
          let stop = Keeper_context_store.set_oauth_pending_login ~keeper None in
          (match result with
          | Ok status ->
              let settled = Keeper_context_store.is_oauth_attempt_settled status.kind in
              let changed =
                not (Option.fold ~none:false
                       ~some:(fun (prev : Wire_keeper_context.oauth_attempt_status) ->
                         String.equal prev.kind status.kind)
                       ks.oauth_attempt_status)
              in
              let keeper_context =
                Keeper_context_store.set_oauth_attempt_status ~keeper (Some status)
                  m.keeper_context
              in
              (* Only an attempt awaiting consent gives seconds left; any
                 other answer keeps the window's end already set. *)
              let keeper_context =
                if settled then stop keeper_context
                else
                  match status.expires_in with
                  | Some after_s ->
                      Keeper_context_store.arm_oauth_window_end ~now ~keeper ~after_s
                        keeper_context
                  | None -> keeper_context
              in
              let next = { m with keeper_context } in
              let next =
                if not changed then next
                else Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make ~ko:("OAuth 상태: " ^ status.kind) ~en:("OAuth status: " ^ status.kind)) next
              in
              let cmds =
                match
                  Wire_keeper_context.classify_oauth_attempt_kind status.kind
                with
                | Wire_keeper_context.Oauth_completed ->
                    [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_oauth_attached_tools { keeper } } ]
                | Wire_keeper_context.Oauth_active
                | Wire_keeper_context.Oauth_settled_other
                | Wire_keeper_context.Oauth_other _ ->
                    []
              in
              (next, cmds)
          | Error (Msg.Http_error { status = 401 | 403; _ } as err) ->
              let keeper_context =
                stop m.keeper_context
                |> Keeper_context_store.mark_oauth_denied ~at:now ~keeper
                     ~reason:(Msg.http_error_detail err)
              in
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make ~ko:"OAuth 상태 확인 권한(CanAdmin) 필요"
                     ~en:"OAuth status requires CanAdmin auth")
                  { m with keeper_context }
              , [] )
          | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
                  | Msg.Decode_error _) as err) ->
              (* A refused or unknown attempt ends the login. A retryable
                 failure keeps it pending and owes another read. *)
              let retry = Msg.http_error_retryable err in
              let keeper_context =
                if retry then Keeper_context_store.record_oauth_read_error ~now ~keeper m.keeper_context
                else stop m.keeper_context
              in
              (* The first failure in a row says so; its retries stay quiet. *)
              if retry && reads.failed_reads > 0 then ({ m with keeper_context }, [])
              else
                let next, cmds = err_reply ~fail:(fun m0 -> { m0 with keeper_context })
                  ~source:Health.Source_client_http ~ko:"OAuth 로그인 상태 확인"
                  ~en:"OAuth attempt status" err in
                (Model.with_toast ~now ~level:Model.Toast_warning (Msg.http_error_summary err) next, cmds))
      | Some { Keeper_context_store.login = Wire_keeper_context.Oauth_login_exchange _ | Oauth_login_direct _; _ }
      | None ->
          (m, []))
  | Msg.Reply_oauth_mutation { keeper; label; result = Ok () } ->
      ( Model.with_toast ~now ~level:Model.Toast_success label m
      , [
          Cmd.Http_get
            { epoch = m.epoch; req = Cmd.Get_oauth_attached_tools { keeper } };
        ] )
  | Msg.Reply_oauth_mutation { keeper; label; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_oauth_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"OAuth 변경 권한(CanAdmin) 필요"
                 ~en:"OAuth update requires CanAdmin auth")
              { m with keeper_context }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          let next, cmds =
            record_http_incident ~now ~source:Health.Source_client_http
              ~context:label err m
          in
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Msg.http_error_summary err) next
          , cmds ))
  | Msg.Reply_oauth_login { keeper; result = Ok res } ->
      let keeper_context =
        Keeper_context_store.set_oauth_pending_login ~keeper (Some res)
          m.keeper_context
      in
      let keeper_context =
        match res with
        | Wire_keeper_context.Oauth_login_exchange { expires_in = Some after_s; _ } ->
            Keeper_context_store.arm_oauth_window_end ~now ~keeper ~after_s keeper_context
        | Wire_keeper_context.Oauth_login_exchange { expires_in = None; _ }
        | Wire_keeper_context.Oauth_login_direct _ -> keeper_context
      in
      let m1 = { m with keeper_context } in
      let toast, extra =
        match res with
        | Wire_keeper_context.Oauth_login_exchange
            { authorize_url; provider_label; provider; attempt_id; _ } ->
            let open_cmds =
              if String.equal (String.trim authorize_url) "" then []
              else [ Cmd.Open_external_url authorize_url ]
            in
            (* A change announced before this answer, such as another client
               taking over the login, named no attempt this TUI knew. *)
            let read_cmd =
              Cmd.Http_get
                { epoch = m.epoch; req = Cmd.Get_oauth_attempt_status { keeper; provider; attempt_id } }
            in
            ( Say.make
                ~ko:
                  (provider_label
                   ^ " 브라우저 인증 여는 중 · 결과는 바뀌면 자동 확인 ([y] 복사 · [L] 즉시 확인)")
                ~en:
                  (provider_label
                   ^ " opening browser auth · the result is read when it changes ([y] copy · [L] check now)")
            , open_cmds @ Rbac_policy.filter_cmds m.auth_session [ read_cmd ] )
        | Wire_keeper_context.Oauth_login_direct { provider_label; message; _ } ->
            ( Say.make
                ~ko:(provider_label ^ ": " ^ message)
                ~en:(provider_label ^ ": " ^ message)
            , [
                Cmd.Http_get
                  {
                    epoch = m.epoch;
                    req = Cmd.Get_oauth_attached_tools { keeper };
                  };
              ] )
      in
      (Model.with_toast ~now ~level:Model.Toast_success toast m1, extra)
  | Msg.Reply_oauth_login { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_oauth_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"OAuth 로그인 권한(CanAdmin) 필요"
                 ~en:"OAuth login requires CanAdmin auth")
              { m with keeper_context }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          err_reply ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"OAuth 로그인 시작" ~en:"OAuth login start" err)
  | Msg.Reply_board_quarantines { keeper; generation; result } ->
      let inventory = match result with
        | Ok rows ->
            Observed.settle (Observed.answer ~observed_at:now rows)
              (Board_recovery.entry ~keeper m.knowledge.board_recovery).inventory
        | Error err ->
            settle_failed ~reason:(Msg.http_error_detail err)
              ~retryable:(Msg.http_error_retryable err)
              (Board_recovery.entry ~keeper m.knowledge.board_recovery).inventory
      in
      let board_recovery = Board_recovery.observe ~keeper ~generation inventory m.knowledge.board_recovery in
      let next = { m with knowledge = { m.knowledge with board_recovery } } in
      (match result with
       | Ok _ -> (next, [])
       | Error err -> record_http_incident ~now ~source:(Health.Source_keeper keeper)
           ~context:(Say.make ~ko:"Board 격리 목록 조회" ~en:"Read Board quarantines") err next)
  (* No incident is recorded for either private route: the view shows what
     happened, and nothing of a response is kept beyond it. *)
  | Msg.Reply_personal_memory { keeper; generation; answer } -> (
      match answer with
      | Msg.Refused_other_workspace
          { expected_instance; observed_instance; message } ->
          handle_workspace_mismatch ~now ~expected:expected_instance
            ~observed:observed_instance ~message m
      | Msg.Route_answered result -> (
          let next =
            { m with
              personal_memory =
                Personal_memory_store.observe ~keeper ~generation result
                  m.personal_memory
            }
          in
          match result with
          | Error
              (Wire_personal_memory.Refused
                 ( Wire_personal_memory.Not_authenticated
                 | Wire_personal_memory.Not_permitted )) ->
              maybe_recheck_auth ~now next
          | Error
              ( Wire_personal_memory.Refused Wire_personal_memory.Rate_limited
              | Wire_personal_memory.Http_status _
              | Wire_personal_memory.Unreachable _
              | Wire_personal_memory.Unreadable_answer _ )
          | Ok _ ->
              (next, [])))
  | Msg.Reply_personal_memory_retraction { request; answer } -> (
      match answer with
      | Msg.Route_answered outcome ->
          apply_personal_retraction ~now m request outcome
      | Msg.Refused_other_workspace
          { expected_instance; observed_instance; message } ->
          (* Refused before the route, so nothing was written. The request is
             answered first: the epoch that ends here must not report it as
             unanswered. *)
          let refused = Wire_personal_memory.Rejected 409 in
          let answered =
            { m with
              personal_memory =
                Personal_memory_store.answer request refused m.personal_memory
            }
          in
          let next, cmds =
            handle_workspace_mismatch ~now ~expected:expected_instance
              ~observed:observed_instance ~message answered
          in
          let level, text = personal_retraction_toast refused in
          (Model.with_toast ~now ~level text next, cmds))
  | Msg.Reply_board_recovery { item; result } ->
      let keeper = item.keeper_name in
      let outcome = match result with
        | Ok receipt -> Board_recovery.Accepted receipt
        | Error (Msg.Http_error { status = (400 | 401 | 403); _ } as err) ->
            Board_recovery.Rejected (Msg.http_error_detail err)
        | Error ((Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ | Msg.Workspace_mismatch _) as err) ->
            Board_recovery.Unconfirmed (Msg.http_error_detail err) in
      let board_recovery = Board_recovery.finish item outcome m.knowledge.board_recovery in
      let next = { m with knowledge = { m.knowledge with board_recovery } } in
      (match result with
       | Error (Msg.Workspace_mismatch _ as err) ->
           record_http_incident ~now ~source:(Health.Source_keeper keeper)
             ~context:(Say.make ~ko:"Board 복구" ~en:"Board recovery") err next
       | Ok _ | Error (Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _) ->
           View_fetches.read_board_quarantines ~keeper ~now next)
  | Msg.Reply_github_identity { keeper; result = Ok obs } ->
      let keeper_context =
        Keeper_context_store.apply_github_identity ~observed_at:now ~keeper obs
          m.keeper_context
      in
      ({ m with keeper_context }, [])
  | Msg.Reply_github_identity { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_github_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ({ m with keeper_context }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:(fun { settle_failed_read } (m : Model.t) ->
              let st = Keeper_context_store.get_keeper ~keeper m.keeper_context in
              let by_keeper =
                Keeper_context_store.String_map.add keeper
                  { st with github_identity = settle_failed_read st.github_identity }
                  m.keeper_context.by_keeper
              in
              { m with keeper_context = { m.keeper_context with by_keeper } })
            ~source:Health.Source_client_http ~ko:"GitHub 아이덴티티 조회"
            ~en:"GitHub identity fetch" err)
  | Msg.Reply_github_token_save { keeper; result = Ok obs } ->
      let keeper_context =
        Keeper_context_store.apply_github_identity ~observed_at:now ~keeper obs
          m.keeper_context
      in
      ( Model.with_toast ~now ~level:Model.Toast_success
          (Say.make ~ko:"GitHub 토큰이 저장되었습니다" ~en:"GitHub token saved")
          { m with keeper_context }
      , [] )
  | Msg.Reply_github_token_save { keeper; result = Error err } -> (
      match err with
      | Msg.Http_error { status = 401 | 403; _ } ->
          let keeper_context =
            Keeper_context_store.mark_github_denied ~at:now ~keeper
              ~reason:(Msg.http_error_detail err) m.keeper_context
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"GitHub 토큰 저장 권한(CanAdmin) 필요"
                 ~en:"GitHub token save requires CanAdmin auth")
              { m with keeper_context }
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          err_reply ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"GitHub 토큰 저장" ~en:"GitHub token save" err)
  | Msg.Reply_addon_package_catalog (Ok cat) ->
      let runtime =
        Runtime_store.apply_addon_package_catalog ~observed_at:now cat m.runtime
      in
      let next = { m with runtime } in
      let preview_cmds =
        match Runtime_store.selected_addon_catalog_entry next.runtime with
        | Some (Wire_runtime.Catalog_package { manifest_path; _ }) ->
            [
              Cmd.Http_get
                {
                  epoch = next.epoch;
                  req = Cmd.Get_addon_package_preview { manifest_path };
                };
            ]
        | Some (Wire_runtime.Catalog_folder _ | Wire_runtime.Catalog_issue _)
        | None ->
            []
      in
      (next, preview_cmds)
  | Msg.Reply_addon_package_catalog (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               {
                 x with
                 addon_package_catalog =
                   settle_failed_read x.addon_package_catalog;
               })))
        ~source:Health.Source_client_http ~ko:"애드온 패키지 카탈로그 조회"
        ~en:"Addon package catalog fetch" err
  | Msg.Reply_addon_package_preview { manifest_path; result = Ok prev } ->
      if not (addon_preview_matches_active m manifest_path) then (m, [])
      else
        ( {
            m with
            runtime =
              Runtime_store.apply_addon_package_preview ~observed_at:now
                ~manifest_path prev m.runtime;
          }
        , [] )
  | Msg.Reply_addon_package_preview { manifest_path; result = Error err } -> (
      match err with
      | Msg.Workspace_mismatch _ ->
          err_reply ~fail:Fun.id ~source:Health.Source_client_http
            ~ko:"애드온 패키지 미리보기 조회" ~en:"Addon package preview fetch"
            err
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          if not (addon_preview_matches_active m manifest_path) then (m, [])
          else
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_store.t) ->
                     {
                       x with
                       addon_package_preview =
                         settle_failed_read x.addon_package_preview;
                     })))
              ~source:Health.Source_client_http ~ko:"애드온 패키지 미리보기 조회"
              ~en:"Addon package preview fetch" err)
  | Msg.Reply_connector_names { connector; scope; result = Ok page } ->
      let runtime =
        Runtime_store.update_connector_name_page ~connector_id:connector ~scope
          (Observed.settle (Observed.answer ~observed_at:now page)) m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_connector_names { connector; scope; result = Error err } ->
      let context = Say.make ~ko:"커넥터 이름 목록 조회" ~en:"Connector names fetch" in
      let failure = Msg.read_failure ~request:context ~at:now err in
      let runtime =
        Runtime_store.update_connector_name_page ~connector_id:connector ~scope
          (Observed.settle (Observed.answer_failed failure)) m.runtime
      in
      (match err with
      | Msg.Http_error { status = 401 | 403 | 404 | 400; _ } -> ({ m with runtime }, [])
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
          record_http_incident ~now ~source:Health.Source_client_http ~context err
            { m with runtime })
  | Msg.Reply_gate_snapshot (Ok snap) ->
      let work = Work_store.apply_gate_snapshot ~observed_at:now snap m.work in
      (Model.rebuild_attention { m with work }, [])
  | Msg.Reply_gate_snapshot (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_work (fun (x : Work_store.t) ->
               {
                 x with
                 gate_snapshot = settle_failed_read x.gate_snapshot;
                 gate_pending = settle_failed_read x.gate_pending;
               })))
        ~source:Health.Source_client_http ~ko:"게이트 스냅샷 조회"
        ~en:"Gate snapshot fetch" err
  | Msg.Reply_tool_approval_modes (Ok modes) ->
      let work =
        Work_store.apply_tool_approval_modes ~observed_at:now modes m.work
      in
      ({ m with work }, [])
  | Msg.Reply_tool_approval_modes (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_work
              (fun (x : Work_store.t) ->
                {
                  x with
                  tool_approval_modes = Observed.absent;
                  tool_approval_modes_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_work (fun (x : Work_store.t) ->
                   {
                     x with
                     tool_approval_modes = settle_failed_read x.tool_approval_modes;
                   })))
            ~source:Health.Source_client_http ~ko:"키퍼 도구 승인 모드 조회"
            ~en:"Tool approval modes fetch" err)
  | Msg.Reply_late_approval_attempts (Ok attempts) ->
      let work =
        Work_store.apply_late_approval_attempts ~observed_at:now attempts m.work
      in
      ({ m with work }, [])
  | Msg.Reply_late_approval_attempts (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_work
              (fun (x : Work_store.t) ->
                {
                  x with
                  late_approval_attempts = Observed.absent;
                  late_approval_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_work
              (fun (x : Work_store.t) ->
                {
                  x with
                  late_approval_attempts = Observed.unreported;
                  late_approval_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 503; _ } ->
          ( on_work
              (fun (x : Work_store.t) ->
                {
                  x with
                  late_approval_attempts =
                    settle_failed
                      ~reason:
                        (Chat_transcript.scrub_secrets_in_text
                           (Msg.http_error_detail err))
                      ~retryable:false x.late_approval_attempts;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_work (fun (x : Work_store.t) ->
                   {
                     x with
                     late_approval_attempts =
                       settle_failed_read x.late_approval_attempts;
                   })))
            ~source:Health.Source_client_http ~ko:"늦은 승인 시도 조회"
            ~en:"Late-approval attempts fetch" err)
  | Msg.Reply_gate_tool_events (Ok ev) ->
      let runtime =
        Runtime_store.apply_gate_tool_events ~observed_at:now ev m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_gate_tool_events (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  gate_tool_events = Observed.absent;
                  gate_tool_events_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     gate_tool_events = settle_failed_read x.gate_tool_events;
                   })))
            ~source:Health.Source_client_http ~ko:"게이트 도구 거부 지표 조회"
            ~en:"Gate tool events fetch" err)
  | Msg.Reply_tool_quality (Ok tq) ->
      let runtime =
        Runtime_store.apply_tool_quality ~observed_at:now tq m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_tool_quality (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  tool_quality = Observed.absent;
                  tool_quality_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with tool_quality = settle_failed_read x.tool_quality })))
            ~source:Health.Source_client_http ~ko:"도구 품질 통계 조회"
            ~en:"Tool quality fetch" err)
  | Msg.Reply_keeper_waiting_inventory { keeper; result = Ok inv } ->
      let expected_keeper =
        match m.nav.workspace with
        | Nav.Keepers -> (
            match Model.target_keeper m with
            | Some _ as k -> k
            | None -> Model.selected_keeper_name m)
        | Nav.Runtime
          when Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_tools_usage
               && Runtime_store.equal_tools_subview m.runtime.tools_subview
                    Runtime_store.Tools_quality_gate ->
            let keeper_names =
              match Observed.to_option m.fleet.keepers with
              | Some ks ->
                  List.map (fun (k : Wire_fleet.keeper_summary) -> k.name) ks
              | None -> []
            in
            Runtime_store.selected_tools_surface_keeper ~keeper_names m.runtime
        | Nav.Runtime | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Infra -> None
      in
      let runtime =
        if Option.equal String.equal expected_keeper (Some keeper) then
          Runtime_store.apply_keeper_waiting_inventory ~observed_at:now ~keeper
            inv m.runtime
        else Runtime_store.clear_keeper_waiting_inventory_absent ~keeper m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_keeper_waiting_inventory { keeper; result = Error err } -> (
      let expected_keeper =
        match m.nav.workspace with
        | Nav.Keepers -> (
            match Model.target_keeper m with
            | Some _ as k -> k
            | None -> Model.selected_keeper_name m)
        | Nav.Runtime
          when Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_tools_usage
               && Runtime_store.equal_tools_subview m.runtime.tools_subview
                    Runtime_store.Tools_quality_gate ->
            let keeper_names =
              match Observed.to_option m.fleet.keepers with
              | Some ks ->
                  List.map (fun (k : Wire_fleet.keeper_summary) -> k.name) ks
              | None -> []
            in
            Runtime_store.selected_tools_surface_keeper ~keeper_names m.runtime
        | Nav.Runtime | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Infra -> None
      in
      let is_expected = Option.equal String.equal expected_keeper (Some keeper) in
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                let x =
                  Runtime_store.mark_keeper_waiting_inventory_absent ~keeper x
                in
                if is_expected then
                  { x with keeper_waiting_inventory = Observed.absent }
                else x)
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          if not is_expected then (m, [])
          else
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_store.t) ->
                     {
                       x with
                       keeper_waiting_inventory =
                         settle_failed_read x.keeper_waiting_inventory;
                     })))
              ~source:(Health.Source_keeper keeper) ~ko:"키퍼 대기 인벤토리 조회"
              ~en:"Keeper waiting inventory fetch" err)
  | Msg.Reply_mcp_tools_list (Ok tools) ->
      let runtime =
        Runtime_store.apply_mcp_tools_list ~observed_at:now tools m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_mcp_tools_list (Error err) -> (
      match err with
      | Msg.Http_error { status = 401 | 403 | 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  mcp_tools_list =
                    settle_failed
                      ~reason:
                        (Chat_transcript.scrub_secrets_in_text
                           (Msg.http_error_detail err))
                      ~retryable:false x.mcp_tools_list;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     mcp_tools_list = settle_failed_read x.mcp_tools_list;
                   })))
            ~source:Health.Source_client_http ~ko:"MCP 도구 스키마 조회"
            ~en:"MCP tools/list fetch" err)
  | Msg.Reply_mcp_tools_call { rpc_id; tool_name; result = Ok res } ->
      let owns_modal = mcp_call_owns_modal ~rpc_id m in
      let runtime =
        Runtime_store.apply_mcp_call_result ~observed_at:now res m.runtime
      in
      let runtime =
        if owns_modal then { runtime with mcp_call_form = None }
        else runtime
      in
      let level, toast_msg =
        if res.is_error then
          let detail =
            (match res.raw_error with
            | Some e -> e
            | None -> (
                match res.content_texts with
                | first :: _ -> first
                | [] -> "tool returned isError=true"))
            |> Chat_transcript.scrub_secrets_in_text
          in
          ( Model.Toast_error
          , Say.make
              ~ko:(Printf.sprintf "MCP 도구 오류 (%s): %s" tool_name detail)
              ~en:(Printf.sprintf "MCP tool error (%s): %s" tool_name detail) )
        else
          ( Model.Toast_success
          , Say.make ~ko:("MCP 도구 실행 완료: " ^ tool_name)
              ~en:("MCP tool executed: " ^ tool_name) )
      in
      let next =
        { m with runtime } |> Model.with_toast ~now ~level toast_msg
      in
      let insp = Nav.Tool_inspector tool_name in
      if not owns_modal then (next, [])
      else if Option.equal Nav.equal_inspector (Model.active_inspector m) (Some insp) then
        ({ next with nav = { next.nav with overlay = None }; inline_modal = None }, [])
      else Update_nav.open_inspector next insp
  | Msg.Reply_mcp_tools_call { rpc_id; tool_name; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let owns_modal = mcp_call_owns_modal ~rpc_id m in
      let inline_modal =
        if owns_modal then
          Option.map
            (fun (modal : Model.inline_modal_state) ->
              { modal with submitting = false; error = Some clean_err })
            m.inline_modal
        else m.inline_modal
      in
      let runtime =
        {
          m.runtime with
          mcp_call_form =
            (if owns_modal then None else m.runtime.mcp_call_form);
          mcp_call_result =
            settle_failed ~reason:clean_err
              ~retryable:(Msg.http_error_retryable err) m.runtime.mcp_call_result;
        }
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("MCP 도구 실행: " ^ tool_name)
               ~en:("MCP tool call: " ^ tool_name))
          err { m with inline_modal; runtime }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_gate_mutation
      { label; refresh_gate; refresh_modes; refresh_late; result = Ok () } ->
      let m = if refresh_gate then { m with work = Work_store.invalidate_gate m.work } else m in
      let cmds =
        (if refresh_gate then
           [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_gate_pending } ]
         else [])
        @ (if refresh_modes then
             [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_tool_approval_modes } ]
           else [])
        @
        if refresh_late then
          [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_late_approval_attempts } ]
        else []
      in
      (Model.with_toast ~now ~level:Model.Toast_success label m, cmds)
  | Msg.Reply_gate_mutation { label; result = Error err; _ } ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:label err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_skill_editor_sources (Ok sources) ->
      let runtime =
        Runtime_store.apply_skill_editor_sources ~observed_at:now sources
          m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_skill_editor_sources (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  skill_editor_sources = Observed.absent;
                  skill_editor_sources_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  skill_editor_sources = Observed.unreported;
                  skill_editor_sources_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     skill_editor_sources =
                       settle_failed_read x.skill_editor_sources;
                   })))
            ~source:Health.Source_client_http ~ko:"스킬 편집 소스 목록 조회"
            ~en:"Skill editor sources fetch" err)
  | Msg.Reply_skill_editor_tools (Ok tools) ->
      let runtime =
        Runtime_store.apply_skill_editor_tools ~observed_at:now tools m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_skill_editor_tools (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  skill_editor_tools = Observed.absent;
                  skill_editor_tools_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  skill_editor_tools = Observed.unreported;
                  skill_editor_tools_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     skill_editor_tools = settle_failed_read x.skill_editor_tools;
                   })))
            ~source:Health.Source_client_http ~ko:"스킬 작성 도구 목록 조회"
            ~en:"Skill authoring tools fetch" err)
  | Msg.Reply_skill_editor_loaded { reference; result = Ok loaded } ->
      let matches_dive =
        match Model.active_inspector m with
        | Some (Nav.Skill_inspector cur) ->
            String.equal cur reference || String.equal cur loaded.reference
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
        | None ->
            false
      in
      if not matches_dive then (m, [])
      else
        let runtime =
          Runtime_store.apply_skill_editor_loaded ~observed_at:now ~reference
            loaded m.runtime
        in
        ({ m with runtime }, [])
  | Msg.Reply_skill_editor_loaded { reference; result = Error err } -> (
      let matches_dive =
        match Model.active_inspector m with
        | Some (Nav.Skill_inspector cur) ->
            String.equal cur reference
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
        | None ->
            false
      in
      if not matches_dive then (m, [])
      else
        let clean_err =
          Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
        in
        match err with
        | Msg.Http_error { status = 401 | 403 | 404; _ } ->
            ( on_runtime
                (fun (x : Runtime_store.t) ->
                  {
                    x with
                    skill_editor_loaded =
                      settle_failed ~reason:clean_err
                        ~retryable:false x.skill_editor_loaded;
                  })
                m
            , [] )
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_store.t) ->
                     {
                       x with
                       skill_editor_loaded =
                         settle_failed_read x.skill_editor_loaded;
                     })))
              ~source:Health.Source_client_http
              ~ko:("스킬 원문 읽기: " ^ reference)
              ~en:("Skill read: " ^ reference) err)
  | Msg.Reply_skill_editor_preview (Ok preview) ->
      let in_skill_dive =
        match Model.active_inspector m with
        | Some (Nav.Skill_inspector _) -> true
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Exact_run_inspector _ | Nav.File_inspector _ )
        | None ->
            false
      in
      if not in_skill_dive then (m, [])
      else
        let runtime =
          Runtime_store.apply_skill_editor_preview ~observed_at:now preview
            m.runtime
        in
        let diag_n = List.length preview.diagnostics in
        let toast =
          if diag_n = 0 then
            Say.make ~ko:"스킬 검증 통과 (진단 경고 없음)"
              ~en:"Skill preview valid (0 diagnostics)"
          else
            Say.make
              ~ko:(Printf.sprintf "스킬 검증 완료 (%d건 진단)" diag_n)
              ~en:(Printf.sprintf "Skill preview completed (%d diagnostic(s))" diag_n)
        in
        ({ m with runtime } |> Model.with_toast ~now ~level:Model.Toast_info toast, [])
  | Msg.Reply_skill_editor_preview (Error err) ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"스킬 검증 미리보기" ~en:"Skill preview") err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_skill_editor_outcome { action; reference; result = Ok outcome } ->
      let is_matching_skill_modal kind =
        match (action, kind) with
        | `Create, Nav.Skill_create_form
        | `Save, Nav.Skill_edit_form _
        | `Delete, Nav.Skill_delete_confirm _ ->
            true
        | ( (`Create | `Save | `Delete)
          , ( Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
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
            | Nav.Browser_interact_form _ ) ) ->
            false
      in
      let close_modal =
        match m.inline_modal with
        | Some { kind; _ } -> is_matching_skill_modal kind
        | None -> false
      in
      let close_inspector =
        match action with
        | `Delete ->
            Option.equal Nav.equal_inspector m.nav.inspector
              (Some (Nav.Skill_inspector reference))
        | `Create | `Save -> false
      in
      let nav =
        if close_modal then { m.nav with overlay = None } else m.nav
      in
      let inline_modal = if close_modal then None else m.inline_modal in
      let runtime =
        {
          m.runtime with
          skills = Observed.invalidate m.runtime.skills;
          skill_editor_preview = Observed.absent;
          skill_editor_loaded =
            (match action with
            | `Delete -> Observed.absent
            | `Create | `Save -> Observed.invalidate m.runtime.skill_editor_loaded);
        }
      in
      let is_warning =
        match Wire_runtime.classify_skill_write_status outcome.status with
        | Wire_runtime.Skill_saved_unpublished
        | Wire_runtime.Skill_created_shadowed
        | Wire_runtime.Skill_created_unpublished
        | Wire_runtime.Skill_deleted_unpublished ->
            true
        | Wire_runtime.Skill_saved_published
        | Wire_runtime.Skill_created_published
        | Wire_runtime.Skill_deleted_published
        | Wire_runtime.Skill_write_other _ ->
            false
      in
      let reason_suffix =
        match outcome.reason with
        | Some r when not (String.equal (String.trim r) "") ->
            " — " ^ Chat_transcript.scrub_secrets_in_text (String.trim r)
        | Some _ | None -> ""
      in
      let toast =
        let act_ko, act_en =
          match action with
          | `Create -> ("생성", "created")
          | `Save -> ("저장", "saved")
          | `Delete -> ("삭제", "deleted")
        in
        Say.make
          ~ko:
            (Printf.sprintf "스킬 %s (%s · %s)%s" act_ko reference
               outcome.status reason_suffix)
          ~en:
            (Printf.sprintf "Skill %s (%s · %s)%s" act_en reference
               outcome.status reason_suffix)
      in
      let level =
        if is_warning then Model.Toast_warning else Model.Toast_success
      in
      let m_base =
        { m with nav; inline_modal; runtime }
        |> Model.with_toast ~now ~level toast
      in
      if close_inspector then
        let ensure_get_skills close_cmds =
          let skills_path = Cmd.get_request_path Cmd.Get_skills in
          let has_get_skills =
            List.exists
              (function
                | Cmd.Http_get { req; _ } ->
                    String.equal (Cmd.get_request_path req) skills_path
                | Cmd.Batch _
                | Cmd.Http_post _
                | Cmd.Http_put _
                | Cmd.Http_delete _
                | Cmd.Http_post_stream _
                | Cmd.Sync_streams _
                | Cmd.Update_workspace_guard _
                | Cmd.Voice_cmd _
                | Cmd.Copy_clipboard _
                | Cmd.Render_memory_diagram _
                | Cmd.Cancel_memory_diagram
                | Cmd.Fetch_artifact_and_copy _
                | Cmd.Export_artifact _
                | Cmd.Upload_attachment_file _
                | Cmd.Paste_clipboard_image _
                | Cmd.Fetch_inspector_image _
                | Cmd.Export_attachment _
                | Cmd.Play_media _
                | Cmd.Stop_media_playback
                | Cmd.Open_external_url _
                | Cmd.Open_editor_escape_hatch _
                | Cmd.Open_terminal_program _
                | Cmd.Start_local_server
                | Cmd.Set_bearer_token _
                | Cmd.Reset_bearer_token_to_default
                | Cmd.Restart_tui
                | Cmd.Quit _ ->
                    false)
              (Cmd.flatten close_cmds)
          in
          if has_get_skills then close_cmds
          else
            Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_skills } :: close_cmds
        in
        let m_closed, close_cmds =
          Update_nav.close_inspector
            ~preserve_overlay:(Option.is_some m_base.nav.overlay) m_base
        in
        (m_closed, ensure_get_skills close_cmds)
      else (m_base, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_skills } ])
  | Msg.Reply_skill_editor_outcome { action; reference; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let is_matching_skill_modal kind =
        match (action, kind) with
        | `Create, Nav.Skill_create_form
        | `Save, Nav.Skill_edit_form _
        | `Delete, Nav.Skill_delete_confirm _ ->
            true
        | ( (`Create | `Save | `Delete)
          , ( Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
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
            | Nav.Browser_interact_form _ ) ) ->
            false
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            if is_matching_skill_modal modal.kind then
              { modal with submitting = false; error = Some clean_err }
            else modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("스킬 편집 오류: " ^ reference)
               ~en:("Skill editor error: " ^ reference))
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_skills_refreshed (Ok receipt) ->
      let runtime =
        { m.runtime with skills = Observed.invalidate m.runtime.skills }
      in
      let toast =
        Say.make
          ~ko:(Printf.sprintf "스킬 카탈로그 갱신 (%s)" receipt.publication)
          ~en:(Printf.sprintf "Skill catalog refreshed (%s)" receipt.publication)
      in
      ( { m with runtime } |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_skills } ] )
  | Msg.Reply_skills_refreshed (Error err) ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"스킬 카탈로그 새로고침" ~en:"Skill catalog refresh")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_async_requests (Ok snap) ->
      let runtime =
        Runtime_store.apply_async_requests ~observed_at:now snap m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_async_requests (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  async_requests = Observed.absent;
                  async_requests_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  async_requests = Observed.unreported;
                  async_requests_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with async_requests = settle_failed_read x.async_requests })))
            ~source:Health.Source_client_http ~ko:"비동기 요청 관측 조회"
            ~en:"Async requests fetch" err)
  | Msg.Reply_prompts (Ok cat) ->
      let runtime =
        Runtime_store.apply_prompts_catalog ~observed_at:now cat m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_prompts (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  prompts_catalog = Observed.absent;
                  prompts_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     prompts_catalog = settle_failed_read x.prompts_catalog;
                   })))
            ~source:Health.Source_client_http ~ko:"프롬프트 레지스트리 조회"
            ~en:"Prompts catalog fetch" err)
  | Msg.Reply_prompt_override { key; cleared; result = Ok () } ->
      let close_modal =
        match m.inline_modal with
        | Some { kind = Nav.Prompt_override_form _; _ } -> true
        | Some
            {
              kind =
                ( Nav.Btw_query
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
                | Nav.Code_search_form
                | Nav.Keeper_control_confirm _
                | Nav.Keeper_clear_form _
                | Nav.Keeper_operator_note_form _
                | Nav.Discord_reply_form _
                | Nav.Tool_execute_form _
                | Nav.Skill_create_form
                | Nav.Skill_edit_form _
                | Nav.Skill_delete_confirm _
                | Nav.Preset_create_form
                | Nav.Runtime_param_set_form _
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_modal then { m.nav with overlay = None } else m.nav in
      let inline_modal = if close_modal then None else m.inline_modal in
      let runtime =
        {
          m.runtime with
          prompts_catalog = Observed.invalidate m.runtime.prompts_catalog;
        }
      in
      let toast =
        if cleared then
          Say.make ~ko:("프롬프트 오버라이드 해제 완료: " ^ key)
            ~en:("Prompt override cleared: " ^ key)
        else
          Say.make ~ko:("프롬프트 오버라이드 저장 완료: " ^ key)
            ~en:("Prompt override saved: " ^ key)
      in
      ( { m with nav; inline_modal; runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_prompts } ] )
  | Msg.Reply_prompt_override { key; cleared = _; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Prompt_override_form _ ->
                { modal with submitting = false; error = Some clean_err }
            | Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Code_search_form
            | Nav.Keeper_control_confirm _
            | Nav.Keeper_clear_form _
            | Nav.Keeper_operator_note_form _
            | Nav.Discord_reply_form _
            | Nav.Tool_execute_form _
            | Nav.Skill_create_form
            | Nav.Skill_edit_form _
            | Nav.Skill_delete_confirm _
            | Nav.Preset_create_form
            | Nav.Runtime_param_set_form _
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("프롬프트 오버라이드: " ^ key)
               ~en:("Prompt override: " ^ key))
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_presets (Ok listing) ->
      let runtime =
        Runtime_store.apply_presets_listing ~observed_at:now listing m.runtime
      in
      let next = { m with runtime } in
      let detail_cmd =
        if
          (not next.runtime.presets_auth_denied)
          && Nav.equal_workspace next.nav.workspace Nav.Runtime
          && Nav.equal_runtime_tab next.runtime.active_tab Nav.Runtime_tools_usage
          && Runtime_store.equal_tools_subview next.runtime.tools_subview
               Runtime_store.Tools_prompts_presets
          && Runtime_store.equal_prompts_presets_section next.runtime.pp_section
               Runtime_store.Sec_presets
        then
          match Runtime_store.selected_preset_manifest next.runtime with
          | Some p -> (
              match next.runtime.preset_detail with
              | Observed.Value { data = n, _; freshness = Observed.Fresh; _ }
                when String.equal n p.name ->
                  []
              | Observed.Loading _ -> []
              | Observed.Value { freshness = Observed.Fresh | Observed.Stale; _ }
              | Observed.Absent
              | Observed.Unreported
              | Observed.Failed _ ->
                  [
                    Cmd.Http_get
                      { epoch = m.epoch; req = Cmd.Get_preset_show { name = p.name } };
                  ])
          | None -> []
        else []
      in
      (next, detail_cmd)
  | Msg.Reply_presets (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  presets_listing = Observed.absent;
                  presets_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  presets_listing = Observed.absent;
                  presets_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     presets_listing = settle_failed_read x.presets_listing;
                   })))
            ~source:Health.Source_client_http ~ko:"프리셋 목록 조회"
            ~en:"Presets listing fetch" err)
  | Msg.Reply_preset_detail { name; result = Ok detail } ->
      let matches_selected =
        match Runtime_store.selected_preset_manifest m.runtime with
        | Some p -> String.equal p.name name
        | None -> Option.equal String.equal m.runtime.pending_preset_select (Some name)
      in
      if not matches_selected then (m, [])
      else
        let runtime =
          Runtime_store.apply_preset_detail ~observed_at:now ~name detail m.runtime
        in
        ({ m with runtime }, [])
  | Msg.Reply_preset_detail { name; result = Error err } -> (
      let matches_selected =
        match Runtime_store.selected_preset_manifest m.runtime with
        | Some p -> String.equal p.name name
        | None -> Option.equal String.equal m.runtime.pending_preset_select (Some name)
      in
      if not matches_selected then (m, [])
      else
        let clean_err =
          Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
        in
        match err with
        | Msg.Http_error { status = 401 | 403; _ } ->
            ( on_runtime
                (fun (x : Runtime_store.t) ->
                  {
                    x with
                    presets_auth_denied = true;
                    preset_detail =
                      Observed.failed ~reason:clean_err ~retryable:false ~at:now;
                  })
                m
            , [] )
        | Msg.Http_error { status = 404; _ } ->
            ( on_runtime
                (fun (x : Runtime_store.t) ->
                  {
                    x with
                    preset_detail =
                      settle_failed ~reason:clean_err
                        ~retryable:false x.preset_detail;
                  })
                m
            , [] )
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_store.t) ->
                     { x with preset_detail = settle_failed_read x.preset_detail })))
              ~source:Health.Source_client_http
              ~ko:("프리셋 상세 조회: " ^ name)
              ~en:("Preset detail fetch: " ^ name) err)
  | Msg.Reply_preset_restore { name; result = Ok rep } ->
      let runtime =
        {
          m.runtime with
          prompts_catalog = Observed.invalidate m.runtime.prompts_catalog;
          presets_listing = Observed.invalidate m.runtime.presets_listing;
          preset_detail = Observed.absent;
          runtime_resolved = Observed.invalidate m.runtime.runtime_resolved;
        }
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "프리셋 복원 완료: %s (백업=%s, 오버라이드=%d, 지침=%d, 런타임=%s)"
               name rep.autosave rep.overrides_applied_count
               rep.instructions_applied_count rep.runtime_status)
          ~en:
            (Printf.sprintf "Preset restored: %s (autosave=%s, overrides=%d, instructions=%d, runtime=%s)"
               name rep.autosave rep.overrides_applied_count
               rep.instructions_applied_count rep.runtime_status)
      in
      ( { m with runtime } |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_prompts };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_presets };
        ] )
  | Msg.Reply_preset_restore { name; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("프리셋 복원: " ^ name) ~en:("Preset restore: " ^ name))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_preset_mutation { label; result = Ok () } ->
      let close_modal =
        match m.inline_modal with
        | Some { kind = Nav.Preset_create_form; _ } -> true
        | Some
            {
              kind =
                ( Nav.Btw_query
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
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
                | Nav.Runtime_param_set_form _
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_modal then { m.nav with overlay = None } else m.nav in
      let inline_modal = if close_modal then None else m.inline_modal in
      let runtime =
        {
          m.runtime with
          presets_listing = Observed.invalidate m.runtime.presets_listing;
          preset_detail = Observed.absent;
        }
      in
      ( { m with nav; inline_modal; runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_presets } ] )
  | Msg.Reply_preset_mutation { label; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Preset_create_form ->
                { modal with submitting = false; error = Some clean_err }
            | Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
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
            | Nav.Runtime_param_set_form _
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:label err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_runtime_params (Ok rp) ->
      let runtime =
        Runtime_store.apply_runtime_params ~observed_at:now rp m.runtime
      in
      ({ m with runtime }, [])
  | Msg.Reply_runtime_params (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  runtime_params = Observed.absent;
                  runtime_params_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   { x with runtime_params = settle_failed_read x.runtime_params })))
            ~source:Health.Source_client_http ~ko:"런타임 파라미터 조회"
            ~en:"Runtime params fetch" err)
  | Msg.Reply_runtime_param_mutation { param_key; cleared; result = Ok () } ->
      let close_modal =
        match m.inline_modal with
        | Some { kind = Nav.Runtime_param_set_form _; _ } -> true
        | Some
            {
              kind =
                ( Nav.Btw_query
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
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
                | Nav.Default_route_edit
                | Nav.Lane_rename_form _
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_modal then { m.nav with overlay = None } else m.nav in
      let inline_modal = if close_modal then None else m.inline_modal in
      let runtime =
        {
          m.runtime with
          runtime_params = Observed.invalidate m.runtime.runtime_params;
        }
      in
      let toast =
        if cleared then
          Say.make ~ko:("파라미터 기본값 복원: " ^ param_key)
            ~en:("Runtime param cleared: " ^ param_key)
        else
          Say.make ~ko:("파라미터 설정 완료: " ^ param_key)
            ~en:("Runtime param updated: " ^ param_key)
      in
      ( { m with nav; inline_modal; runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_params } ] )
  | Msg.Reply_runtime_param_mutation { param_key; cleared = _; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Runtime_param_set_form _ ->
                { modal with submitting = false; error = Some clean_err }
            | Nav.Btw_query
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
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
            | Nav.Default_route_edit
            | Nav.Lane_rename_form _
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("런타임 파라미터: " ^ param_key)
               ~en:("Runtime param: " ^ param_key))
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  (* ── Wave 4 Layer 4 Replies ── *)
  | Msg.Reply_lanes_inventory (Ok inv) ->
      ( {
          m with
          runtime = Runtime_store.apply_lanes_inventory ~observed_at:now inv m.runtime;
        }
      , [] )
  | Msg.Reply_lanes_inventory (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  lanes_inventory = Observed.absent;
                  lanes_inventory_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  lanes_inventory = Observed.absent;
                  lanes_inventory_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     lanes_inventory = settle_failed_read x.lanes_inventory;
                   })))
            ~source:(Health.Source_runtime "lanes") ~ko:"전체 레인 인벤토리 조회"
            ~en:"All lanes inventory fetch" err)
  | Msg.Reply_standalone_lanes (Ok snap) ->
      ( {
          m with
          runtime = Runtime_store.apply_standalone_lanes ~observed_at:now snap m.runtime;
        }
      , [] )
  | Msg.Reply_standalone_lanes (Error err) -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  standalone_lanes = Observed.absent;
                  standalone_lanes_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_store.t) ->
                {
                  x with
                  standalone_lanes = Observed.absent;
                  standalone_lanes_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          read_err_reply
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_store.t) ->
                   {
                     x with
                     standalone_lanes = settle_failed_read x.standalone_lanes;
                   })))
            ~source:(Health.Source_runtime "lanes") ~ko:"스탠드얼론 레인 조회"
            ~en:"Standalone lanes fetch" err)
  | Msg.Reply_exact_lane_run_detail { run_id; result = Ok detail } ->
      let matches_dive =
        match Model.active_inspector m with
        | Some (Nav.Exact_run_inspector cur) ->
            String.equal cur run_id
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Skill_inspector _
            | Nav.File_inspector _ )
        | None ->
            false
      in
      if not matches_dive then (m, [])
      else
        ( {
            m with
            runtime =
              Runtime_store.apply_exact_run_detail ~observed_at:now ~run_id
                detail m.runtime;
          }
        , [] )
  | Msg.Reply_exact_lane_run_detail { run_id; result = Error err } -> (
      let matches_dive =
        match Model.active_inspector m with
        | Some (Nav.Exact_run_inspector cur) ->
            String.equal cur run_id
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Skill_inspector _
            | Nav.File_inspector _ )
        | None ->
            false
      in
      if not matches_dive then (m, [])
      else
        let clean_err =
          Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
        in
        match err with
        | Msg.Http_error { status = 401 | 403 | 404; _ } ->
            ( on_runtime
                (fun (x : Runtime_store.t) ->
                  {
                    x with
                    exact_run_detail =
                      settle_failed ~reason:clean_err
                        ~retryable:false x.exact_run_detail;
                  })
                m
            , [] )
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            read_err_reply
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_store.t) ->
                     {
                       x with
                       exact_run_detail = settle_failed_read x.exact_run_detail;
                     })))
              ~source:(Health.Source_runtime "lanes")
              ~ko:("Exact 레인 실행 상세: " ^ run_id)
              ~en:("Exact lane run detail: " ^ run_id) err)
  | Msg.Reply_verification_runs (Ok snap) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_verification_runs ~observed_at:now snap m.runtime;
        }
      , [] )
  | Msg.Reply_verification_runs (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with verification_runs = settle_failed_read x.verification_runs })))
        ~source:(Health.Source_runtime "verifier") ~ko:"검증 실행 이력 조회"
        ~en:"Verification runs fetch" err
  | Msg.Reply_goal_verification_runs (Ok snap) ->
      ( {
          m with
          runtime =
            Runtime_store.apply_goal_verification_runs ~observed_at:now snap
              m.runtime;
        }
      , [] )
  | Msg.Reply_goal_verification_runs (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               {
                 x with
                 goal_verification_runs =
                   settle_failed_read x.goal_verification_runs;
               })))
        ~source:(Health.Source_runtime "verifier") ~ko:"목표 검증 이력 조회"
        ~en:"Goal verification runs fetch" err
  | Msg.Reply_goal_confirmation { goal_id; result } -> (
      (* The confirmation modal fires this GET on open; when the reply lands
         on the still-open modal for the same goal, fill the server-issued
         proof fields so the operator confirms with Enter instead of typing
         them. Never clobber something the operator already typed, and never
         patch a modal that moved on to another goal. *)
      let modal_matches (modal : Model.inline_modal_state) =
        Nav.equal_inline_action_kind modal.kind Nav.Goal_confirmation_proof
        && String.equal
             (String.trim (Model.modal_field_raw_value ~key:"confirm_goal_id" modal))
             (String.trim goal_id)
      in
      match result with
      | Ok proof -> (
          (* Fail closed if the proof payload names another goal than the
             one the modal was opened and the request was issued for. *)
          if not (String.equal (String.trim proof.goal_id) (String.trim goal_id))
          then (m, [])
          else
            match m.inline_modal with
            | Some modal when modal_matches modal -> (
              let fill field_key value_opt (f : Model.modal_form_field) =
                match value_opt with
                | Some v when not (String.equal (String.trim v) "") ->
                    if
                      String.equal
                        (String.trim
                           (Model.modal_field_raw_value ~key:field_key modal))
                        ""
                    then { f with value = String.trim v }
                    else f
                | _ -> f
              in
              let fields =
                List.map
                  (fun (f : Model.modal_form_field) ->
                    match f.key with
                    | "confirm_criterion_revision" ->
                        fill f.key (Some proof.criterion_revision) f
                    | "confirm_request_id" -> fill f.key proof.request_id f
                    | "confirm_verification_run_id" ->
                        fill f.key proof.verification_run_id f
                    | "confirm_operator_id" ->
                        fill f.key (Some proof.inspection_operator_id) f
                    | _ -> f)
                  modal.fields
              in
              let error =
                match proof.state with
                | Wire_work.Proof_proven | Wire_work.Human_confirmed -> None
                | ( Wire_work.Proof_pending
                  | Wire_work.Proof_no_record
                  | Wire_work.Proof_state_other _ ) as state ->
                    Some
                      (Printf.sprintf
                         "서버 검증 상태가 %s 입니다. 수동 입력으로 확인하세요."
                         (Wire_work.goal_confirmation_proof_state_to_string state))
              in
              let modal = { modal with fields; error } in
              ({ m with inline_modal = Some modal }, []))
          | _ -> (m, []))
      | Error err -> (
          match m.inline_modal with
          | Some modal when modal_matches modal ->
              let error =
                Some
                  (Printf.sprintf
                     "완료 증명 자동 조회 실패: %s (직접 입력할 수 있습니다)"
                     (Msg.http_error_detail err))
              in
              let modal = { modal with error } in
              ({ m with inline_modal = Some modal }, [])
          | _ -> (m, [])))
  | Msg.Reply_keeper_board_attention_quarantines { keeper; result = Ok snap } ->
      let toast =
        Say.make
          ~ko:(Printf.sprintf "@%s 보드 주목 격리: %d건" keeper snap.count)
          ~en:(Printf.sprintf "@%s board-attention quarantines: %d" keeper snap.count)
      in
      ( {
          m with
          runtime =
            Runtime_store.apply_board_attention_quarantines ~observed_at:now
              ~keeper snap m.runtime;
        }
        |> Model.with_toast ~now ~level:Model.Toast_info toast
      , [] )
  | Msg.Reply_keeper_board_attention_quarantines { keeper; result = Error err } ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               {
                 x with
                 board_attention_quarantines =
                   settle_failed_read x.board_attention_quarantines;
               })))
        ~source:(Health.Source_keeper keeper) ~ko:"보드 주목 격리 조회"
        ~en:"Board-attention quarantines fetch" err
  | Msg.Reply_board_attention_quarantine_recovery
      { keeper; partition_id; result = Ok () } ->
      let toast =
        Say.make
          ~ko:(Printf.sprintf "@%s 파티션 %s 격리 복구 완료" keeper partition_id)
          ~en:(Printf.sprintf "@%s partition %s quarantine recovered" keeper partition_id)
      in
      ( Model.with_toast ~now ~level:Model.Toast_success toast m
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req = Cmd.Get_keeper_board_attention_quarantines { keeper };
            };
        ] )
  | Msg.Reply_board_attention_quarantine_recovery
      { keeper; partition_id; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_keeper keeper)
          ~context:
            (Say.make ~ko:("보드 격리 복구: " ^ partition_id)
               ~en:("Board quarantine recovery: " ^ partition_id))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_runtime_api_concurrency { label; result } ->
      let next, cmds, refresh =
        match result with
        | Ok () ->
            (Model.with_toast ~now ~level:Model.Toast_success label m, [], true)
        | Error err ->
            let refresh =
              match err with
              | Msg.Http_error { status; _ } -> status = 409 || status >= 500
              | Msg.Transport _ | Msg.Decode_error _ -> true
              | Msg.Workspace_mismatch _ -> false
            in
            let next, cmds =
              record_http_incident ~now ~source:(Health.Source_runtime "config_raw")
                ~context:(Say.make ~ko:"API 동시 실행 한도 저장"
                  ~en:"Save API concurrency limit") err m
            in
            ( Model.with_toast ~now ~level:Model.Toast_error
                (Msg.http_error_summary err) next
            , cmds
            , refresh )
      in
      if not refresh then (next, cmds)
      else
        let runtime =
          { next.runtime with
            runtime_config_raw = Observed.invalidate next.runtime.runtime_config_raw;
            runtime_resolved = Observed.invalidate next.runtime.runtime_resolved }
        in
        ( { next with runtime }
        , cmds
          @ [ Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_runtime_config_raw };
              Cmd.Http_get { epoch = next.epoch; req = Cmd.Get_runtime_resolved } ] )
  | Msg.Reply_runtime_routing_action { label; result = Ok () } ->
      let close_modal =
        match m.inline_modal with
        | Some
            {
              kind =
                Nav.Default_route_edit | Nav.Lane_rename_form _;
              _;
            } ->
            true
        | Some
            {
              kind =
                ( Nav.Btw_query
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Addon_decl_form _
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_modal then { m.nav with overlay = None } else m.nav in
      let inline_modal = if close_modal then None else m.inline_modal in
      let runtime =
        {
          m.runtime with
          runtime_resolved = Observed.invalidate m.runtime.runtime_resolved;
          runtime_config_raw = Observed.invalidate m.runtime.runtime_config_raw;
          lanes_inventory = Observed.invalidate m.runtime.lanes_inventory;
          standalone_lanes = Observed.invalidate m.runtime.standalone_lanes;
        }
      in
      let refetch =
        [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_resolved };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_config_raw };
        ]
        @ (if
             not
               (m.runtime.standalone_lanes_absent
               || m.runtime.standalone_lanes_auth_denied)
           then
             [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_standalone_lanes } ]
           else [])
        @
        if
          not
            (m.runtime.lanes_inventory_absent
            || m.runtime.lanes_inventory_auth_denied)
        then [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lanes_inventory } ]
        else []
      in
      ( { m with nav; inline_modal; runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success label
      , refetch )
  | Msg.Reply_runtime_routing_action { label; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Default_route_edit | Nav.Lane_rename_form _
              ->
                { modal with submitting = false; error = Some clean_err }
            | Nav.Btw_query
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Addon_decl_form _
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "routing")
          ~context:label err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_runtime_config_raw_preview (Ok res) ->
      let runtime =
        Runtime_store.apply_runtime_raw_preview ~observed_at:now res m.runtime
      in
      let level, toast =
        if res.can_save then (
          match res.exact_output_warnings with
          | [] ->
              ( Model.Toast_success
              , Say.make ~ko:"runtime.toml 검증 통과 (저장 가능)"
                  ~en:"runtime.toml preview valid (can_save=true)" )
          | _ :: _ ->
              ( Model.Toast_warning
              , Say.make ~ko:"저장 가능 · 레인 상세에 경고가 있습니다"
                  ~en:"Can save · see warnings in Runtime > Lanes" ))
        else
          let detail =
            match res.runtime_validation with
            | Some r -> " — " ^ Chat_transcript.scrub_secrets_in_text r
            | None -> ""
          in
          ( Model.Toast_warning
          , Say.make ~ko:("runtime.toml 검증 실패" ^ detail)
              ~en:("runtime.toml preview invalid" ^ detail) )
      in
      ({ m with runtime } |> Model.with_toast ~now ~level toast, [])
  | Msg.Reply_runtime_config_raw_preview (Error err) ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "routing")
          ~context:(Say.make ~ko:"런타임 설정 미리보기" ~en:"Runtime raw preview")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_lane_addon_declaration { source_path; result = Ok doc } ->
      let matches_pending =
        match m.runtime.pending_addon_decl_path with
        | Some p -> String.equal p source_path
        | None -> false
      in
      if not matches_pending then (m, [])
      else
        let runtime =
          Runtime_store.apply_addon_declaration_doc ~observed_at:now ~source_path
            doc m.runtime
        in
        (* A reply does not take the keyboard from an open overlay or from a
           personal-memory reason being typed. *)
        if
          Option.is_some m.nav.overlay || Model.personal_memory_confirming m
        then ({ m with runtime }, [])
        else
          let modal_kind =
            Nav.Addon_decl_form
              {
                file_name = doc.file_name;
                mode = `Save;
                expected_source_revision = Some doc.source_revision;
              }
          in
          let base_modal = Model.inline_modal_for modal_kind in
          let fields =
            List.map
              (fun (f : Model.modal_form_field) ->
                if String.equal f.key "source_text" then
                  { f with value = doc.source_text }
                else f)
              base_modal.fields
          in
          let nav =
            {
              m.nav with
              overlay = Some (Nav.Inline_action modal_kind);
              filter_focused = false;
            }
          in
          let drafts = Drafts.set_focus false m.drafts in
          ( {
              m with
              nav;
              drafts;
              runtime;
              inline_modal = Some { base_modal with fields };
            }
          , [] )
  | Msg.Reply_lane_addon_declaration { source_path; result = Error err } ->
      let runtime =
        match m.runtime.pending_addon_decl_path with
        | Some p when String.equal p source_path ->
            { m.runtime with pending_addon_decl_path = None }
        | Some _ | None -> m.runtime
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "addons")
          ~context:
            (Say.make ~ko:("애드온 선언 읽기: " ^ source_path)
               ~en:("Read addon declaration: " ^ source_path))
          err { m with runtime }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_lane_addon_declaration_saved { file_name; result = Ok doc } ->
      let close_modal =
        match m.inline_modal with
        | Some { kind = Nav.Addon_decl_form _; _ } -> true
        | Some
            {
              kind =
                ( Nav.Btw_query
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Addon_act_form _
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_modal then { m.nav with overlay = None } else m.nav in
      let inline_modal = if close_modal then None else m.inline_modal in
      let runtime =
        Runtime_store.apply_addon_declaration_doc ~observed_at:now
          ~source_path:doc.source_path doc m.runtime
      in
      let runtime =
        {
          runtime with
          lane_addons = Observed.invalidate runtime.lane_addons;
          lanes_inventory = Observed.invalidate runtime.lanes_inventory;
        }
      in
      let toast =
        Say.make ~ko:("애드온 선언 저장 완료: " ^ file_name)
          ~en:("Addon declaration saved: " ^ file_name)
      in
      ( { m with nav; inline_modal; runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )
  | Msg.Reply_lane_addon_declaration_saved { file_name; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Addon_decl_form _ ->
                { modal with submitting = false; error = Some clean_err }
            | Nav.Btw_query
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Addon_act_form _
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "addons")
          ~context:
            (Say.make ~ko:("애드온 선언 저장: " ^ file_name)
               ~en:("Save addon declaration: " ^ file_name))
          err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_lane_addon_action_receipt (Ok recp) ->
      let close_modal =
        match m.inline_modal with
        | Some { kind = Nav.Addon_act_form _; _ } -> true
        | Some
            {
              kind =
                ( Nav.Btw_query
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Browser_interact_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_modal then { m.nav with overlay = None } else m.nav in
      let inline_modal = if close_modal then None else m.inline_modal in
      let runtime =
        Runtime_store.apply_addon_action_receipt ~observed_at:now recp m.runtime
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "애드온 액션 접수: %s [%s]" recp.request_id recp.state)
          ~en:
            (Printf.sprintf "Addon action receipt: %s [%s]" recp.request_id
               recp.state)
      in
      ( { m with nav; inline_modal; runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )
  | Msg.Reply_lane_addon_action_receipt (Error err) ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Addon_act_form _ ->
                { modal with submitting = false; error = Some clean_err }
            | Nav.Btw_query
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Browser_interact_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "addons")
          ~context:(Say.make ~ko:"애드온 액션 실행" ~en:"Addon action") err
          { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_lane_addon_slice (Ok sl) ->
      let runtime = Runtime_store.apply_addon_slice ~observed_at:now sl m.runtime in
      let toast =
        Say.make
          ~ko:(Printf.sprintf "애드온 슬라이스 로드 (%d행)" sl.row_count)
          ~en:(Printf.sprintf "Addon slice loaded (%d rows)" sl.row_count)
      in
      ({ m with runtime } |> Model.with_toast ~now ~level:Model.Toast_info toast, [])
  | Msg.Reply_lane_addon_slice (Error err) ->
      read_err_reply
        ~fail:
          (fun { settle_failed_read } ->
            (on_runtime (fun (x : Runtime_store.t) ->
               { x with addon_slice = settle_failed_read x.addon_slice })))
        ~source:(Health.Source_runtime "addons") ~ko:"애드온 슬라이스 조회"
        ~en:"Addon slice fetch" err
  | Msg.Reply_lane_addon_mutation { label; refresh_addons; result = Ok () } ->
      let runtime, cmds =
        if refresh_addons then
          ( { m.runtime with lane_addons = Observed.invalidate m.runtime.lane_addons },
            [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )
        else (m.runtime, [])
      in
      (Model.with_toast ~now ~level:Model.Toast_success label { m with runtime }, cmds)
  | Msg.Reply_lane_addon_mutation { label; result = Error err; _ } ->
      err_reply ~fail:Fun.id ~source:(Health.Source_runtime "addons")
        ~ko:(Say.resolve Say.Lang_ko label) ~en:(Say.resolve Say.Lang_en label) err
  | Msg.Reply_lane_addon_operator { instance_id; mode_label; result = Ok json } ->
      let raw_s =
        Chat_transcript.scrub_secrets_in_text (Yojson.Safe.to_string json)
      in
      let preview =
        Masc_tui_term.Grapheme.truncate_to_width ~max_width:120 raw_s
      in
      let receipt : Wire_runtime.addon_action_receipt =
        {
          instance_id;
          request_id = "operator:" ^ mode_label;
          state = "ok";
          detail = Some preview;
          result_json = Some json;
        }
      in
      let runtime =
        Runtime_store.apply_addon_action_receipt ~observed_at:now receipt
          m.runtime
      in
      let toast =
        Say.make
          ~ko:
            (Printf.sprintf "애드온 운영자 %s (%s): %s" mode_label instance_id
               preview)
          ~en:
            (Printf.sprintf "Addon operator %s (%s): %s" mode_label instance_id
               preview)
      in
      ( { m with runtime } |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lane_addons } ] )
  | Msg.Reply_lane_addon_operator { instance_id; mode_label; result = Error err } ->
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "addons")
          ~context:
            (Say.make
               ~ko:(Printf.sprintf "애드온 운영자 %s: %s" mode_label instance_id)
               ~en:(Printf.sprintf "Addon operator %s: %s" mode_label instance_id))
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
  | Msg.Reply_browser_scene { client_id; tab_id; result = Ok sc } ->
      let matches_selection =
        match
          ( Runtime_store.selected_browser_client m.runtime
          , Runtime_store.selected_browser_tab m.runtime )
        with
        | Some cl, Some tb ->
            String.equal cl.client_id client_id && Int.equal tb.id tab_id
        | Some cl, None -> String.equal cl.client_id client_id
        | None, _ -> true
      in
      if not matches_selection then (m, [])
      else
        let runtime =
          Runtime_store.apply_browser_scene ~observed_at:now ~tab_id sc
            m.runtime
        in
        let toast =
          Say.make
            ~ko:
              (Printf.sprintf "브라우저 장면 로드 (#%d · 노드 %d개)" tab_id
                 (List.length sc.nodes))
            ~en:
              (Printf.sprintf "Browser scene loaded (#%d · %d nodes)" tab_id
                 (List.length sc.nodes))
        in
        ({ m with runtime } |> Model.with_toast ~now ~level:Model.Toast_info toast, [])
  | Msg.Reply_browser_scene { client_id; tab_id; result = Error err } ->
      let matches_selection =
        match Runtime_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> true
      in
      if not matches_selection then (m, [])
      else
        read_err_reply
          ~fail:
            (fun { settle_failed_read } ->
              (on_runtime (fun (x : Runtime_store.t) ->
                 { x with browser_scene = settle_failed_read x.browser_scene })))
          ~source:(Health.Source_runtime "browser")
          ~ko:(Printf.sprintf "브라우저 장면 조회 (#%d)" tab_id)
          ~en:(Printf.sprintf "Browser scene fetch (#%d)" tab_id) err
  | Msg.Reply_browser_screenshot { client_id; tab_id; result = Ok shot } ->
      let matches_selection =
        match
          ( Runtime_store.selected_browser_client m.runtime
          , Runtime_store.selected_browser_tab m.runtime )
        with
        | Some cl, Some tb ->
            String.equal cl.client_id client_id && Int.equal tb.id tab_id
        | Some cl, None -> String.equal cl.client_id client_id
        | None, _ -> true
      in
      if not matches_selection then (m, [])
      else
        let runtime =
          Runtime_store.apply_browser_screenshot ~observed_at:now ~tab_id shot
            m.runtime
        in
        let toast =
          Say.make
            ~ko:
              (Printf.sprintf "스크린샷 캡처 완료 (#%d · %s · %dB)" tab_id
                 shot.mime_type shot.base64_bytes)
            ~en:
              (Printf.sprintf "Screenshot captured (#%d · %s · %dB)" tab_id
                 shot.mime_type shot.base64_bytes)
        in
        ( { m with runtime } |> Model.with_toast ~now ~level:Model.Toast_success toast
        , [] )
  | Msg.Reply_browser_screenshot { client_id; tab_id; result = Error err } ->
      let matches_selection =
        match Runtime_store.selected_browser_client m.runtime with
        | Some cl -> String.equal cl.client_id client_id
        | None -> true
      in
      if not matches_selection then (m, [])
      else
        read_err_reply
          ~fail:
            (fun { settle_failed_read } ->
              (on_runtime (fun (x : Runtime_store.t) ->
                 {
                   x with
                   browser_screenshot = settle_failed_read x.browser_screenshot;
                 })))
          ~source:(Health.Source_runtime "browser")
          ~ko:(Printf.sprintf "브라우저 스크린샷 (#%d)" tab_id)
          ~en:(Printf.sprintf "Browser screenshot (#%d)" tab_id) err
  | Msg.Reply_browser_op_receipt { label; result = Ok recp } ->
      let close_modal =
        match m.inline_modal with
        | Some { kind = Nav.Browser_interact_form _; _ } -> recp.ok
        | Some
            {
              kind =
                ( Nav.Btw_query
                | Nav.Runtime_lane_create
                | Nav.Task_create_form
                | Nav.Addon_attach_form
                | Nav.Runtime_lane_edit _
                | Nav.Runtime_lane_delete _
                | Nav.Task_transition_form _
                | Nav.Task_link_goal _
                | Nav.Goal_upsert_form _
                | Nav.Board_delete_post _
                | Nav.Keeper_lifecycle_form _
                | Nav.Keeper_purge_confirm _
                | Nav.Addon_detach_confirm _
                | Nav.Addon_invoke_action _
                | Nav.Setup_login_input_form _
                | Nav.Gate_reject _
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
                | Nav.Fusion_launch_form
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
                | Nav.Addon_act_form _ );
              _;
            }
        | None ->
            false
      in
      let nav = if close_modal then { m.nav with overlay = None } else m.nav in
      let inline_modal =
        if close_modal then None
        else if not recp.ok then
          Option.map
            (fun (modal : Model.inline_modal_state) ->
              match modal.kind with
              | Nav.Browser_interact_form _ ->
                  let msg =
                    Chat_transcript.scrub_secrets_in_text
                      (Option.value ~default:recp.summary recp.error)
                  in
                  { modal with submitting = false; error = Some msg }
              | Nav.Btw_query
              | Nav.Runtime_lane_create
              | Nav.Task_create_form
              | Nav.Addon_attach_form
              | Nav.Runtime_lane_edit _
              | Nav.Runtime_lane_delete _
              | Nav.Task_transition_form _
              | Nav.Task_link_goal _
              | Nav.Goal_upsert_form _
              | Nav.Board_delete_post _
              | Nav.Keeper_lifecycle_form _
              | Nav.Keeper_purge_confirm _
              | Nav.Addon_detach_confirm _
              | Nav.Addon_invoke_action _
              | Nav.Setup_login_input_form _
              | Nav.Gate_reject _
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
              | Nav.Fusion_launch_form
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
              | Nav.Addon_act_form _ ->
                  modal)
            m.inline_modal
        else m.inline_modal
      in
      let runtime =
        Runtime_store.apply_browser_op_receipt ~observed_at:now recp m.runtime
      in
      let level, toast =
        if recp.ok then (Model.Toast_success, label)
        else
          let clean =
            Chat_transcript.scrub_secrets_in_text
              (Option.value ~default:recp.summary recp.error)
          in
          ( Model.Toast_warning
          , Say.make ~ko:("브라우저 오류: " ^ clean)
              ~en:("Browser error: " ^ clean) )
      in
      ({ m with nav; inline_modal; runtime } |> Model.with_toast ~now ~level toast, [])
  | Msg.Reply_browser_op_receipt { label; result = Error err } ->
      let clean_err =
        Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err)
      in
      let inline_modal =
        Option.map
          (fun (modal : Model.inline_modal_state) ->
            match modal.kind with
            | Nav.Browser_interact_form _ ->
                { modal with submitting = false; error = Some clean_err }
            | Nav.Btw_query
            | Nav.Runtime_lane_create
            | Nav.Task_create_form
            | Nav.Addon_attach_form
            | Nav.Runtime_lane_edit _
            | Nav.Runtime_lane_delete _
            | Nav.Task_transition_form _
            | Nav.Task_link_goal _
            | Nav.Goal_upsert_form _
            | Nav.Board_delete_post _
            | Nav.Keeper_lifecycle_form _
            | Nav.Keeper_purge_confirm _
            | Nav.Addon_detach_confirm _
            | Nav.Addon_invoke_action _
            | Nav.Setup_login_input_form _
            | Nav.Gate_reject _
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
            | Nav.Fusion_launch_form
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
            | Nav.Addon_act_form _ ->
                modal)
          m.inline_modal
      in
      let next, cmds =
        record_http_incident ~now ~source:(Health.Source_runtime "browser")
          ~context:label err { m with inline_modal }
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )
