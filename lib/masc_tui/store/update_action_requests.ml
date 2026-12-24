open Masc_tui_core
open Masc_tui_protocol
open Update_action_reads
open Update_action_modals
open Update_action_steps

let ask_select_choice ~now (m : Model.t) (choice_1based : int) =
  match find_actionable_ask m with
  | Some ask -> (
      match ask.questions with
      | [ q ] when q.mode = Wire_approvals.Ask_single ->
          Update_nav.submit_ask_choice ~now ask ~choice_1based m
      | _ ->
          Update_nav.open_ask_modal ~preselect_choice_1based:choice_1based
            m ask)
  | None -> (m, [])

let refresh ~now (m : Model.t) =
  let on_account_overlay =
    Option.equal Nav.equal_overlay m.nav.overlay (Some Nav.Account)
  in
  let needs_handshake =
    m.freshness.server_offline
    || on_account_overlay
    || Option.equal Nav.equal_overlay m.nav.overlay
         (Some (Nav.System_gate Nav.Auth_gate))
    ||
    match m.server_identity.mismatch_state with
    | Model.Mismatch_halted -> true
    | Model.Mismatch_none | Model.Mismatch_recovering -> false
  in
  if needs_handshake then
    let next_epoch = Epoch.next m.epoch in
    let server_identity =
      {
        m.server_identity with
        mismatch_state =
          (match m.server_identity.mismatch_state with
          | Model.Mismatch_halted -> Model.Mismatch_recovering
          | Model.Mismatch_none | Model.Mismatch_recovering ->
              m.server_identity.mismatch_state);
      }
    in
    let account =
      if on_account_overlay then
        { m.account with own_provider_forbidden = None }
      else m.account
    in
    let next =
      {
        m with
        epoch = next_epoch;
        auth_session = Rbac.Probing_health;
        last_auth_recheck_mono = None;
        server_identity;
        account;
      }
      |> Update_session.mark_starting_check_in_flight
      |> Model.mark_all_domains_stale
      |> Model.with_toast ~now ~level:Model.Toast_info
           (Say.make ~ko:"서버 핸드셰이크 재시도 중"
              ~en:"Retrying server handshake")
    in
    ( next
    , [
        Cmd.Update_workspace_guard
          { instance_id = None; workspace_sha256 = None };
        Cmd.Http_get { epoch = next_epoch; req = Cmd.Get_health };
      ] )
  else if Option.is_some (Model.personal_memory_focused m) then
    View_fetches.reread_personal_memory m
  else
    let next =
      let m0 =
        if
          Model.is_personal_keepers_mode m
          && Nav.equal_workspace m.nav.workspace Nav.Keepers
        then
          {
            m with
            personal_keepers =
              Personal_keepers_store.clear_forbidden m.personal_keepers;
            account = { m.account with own_provider_forbidden = None };
          }
        else m
      in
      Model.mark_all_domains_stale m0
    in
    (* Invalidating the roster temporarily removes a declared sandbox row.
       A manual refresh belongs to the Keeper the operator actually selected. *)
    let target =
      if Nav.equal_workspace m.nav.workspace Nav.Infra
         && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_sandboxes
      then m
      else next
    in
    let view_cmds = View_fetches.fetches_for_current_view ~force:true target in
    let probe_cmd =
      match next.nav.workspace, next.runtime.active_tab with
      | Nav.Runtime, (Nav.Runtime_failover_lanes | Nav.Runtime_quotas_credits) ->
          [
            Cmd.Http_get
              {
                epoch = next.epoch;
                req = Cmd.Get_runtime_probe { force = true };
              };
          ]
      | ( ( Nav.Pulse
          | Nav.Work
          | Nav.Knowledge
          | Nav.Keepers
          | Nav.Infra )
        , _ )
      | ( Nav.Runtime
        , ( Nav.Runtime_efficiency_spend
          | Nav.Runtime_tools_usage
          | Nav.Runtime_connectors
          | Nav.Runtime_addons_browser ) ) ->
          []
    in
    let next, diagram_cmds =
      if Option.is_some (Memory_diagram.active_diagram next) then
        Update_nav.refresh_open_memory_diagram ~now next
      else (next, [])
    in
    (* The OAuth refresh the selected identity row asks for, and what to say
       when its row reaches no account. *)
    let oauth_refresh_cmd, refresh_note =
      match active_keeper_for_tab Nav.Keeper_identity next with
      | None -> ([], None)
      | Some keeper -> (
          match Update_nav.selected_identity_entry next ~name:keeper with
          (* A service with account rows refreshes on each account's row. *)
          | Some
              (Update_nav.Identity_oauth
                 { provider; accounts = Update_nav.Account_rows_follow _; _ }) ->
              ( [],
                Some
                  (Say.make
                     ~ko:(provider ^ " 도구 갱신은 아래 계정 줄에서 합니다")
                     ~en:("Refresh " ^ provider ^ " tools from an account row below")) )
          | Some
              (Update_nav.Identity_oauth
                 {
                   provider;
                   attached = true;
                   accounts = Update_nav.Default_only | Update_nav.Accounts_unlisted _;
                   _;
                 }) ->
              ( [
                  Cmd.Http_post
                    {
                      epoch = next.epoch;
                      req =
                        Cmd.Post_oauth_identity_refresh
                          { keeper; provider; account = Wire_keeper_oauth.default_account };
                    };
                ],
                None )
          | Some (Update_nav.Identity_oauth_account { provider; account; _ }) ->
              ( [
                  Cmd.Http_post
                    {
                      epoch = next.epoch;
                      req =
                        Cmd.Post_oauth_identity_refresh
                          {
                            keeper;
                            provider;
                            account = Wire_keeper_oauth.oauth_account_name account;
                          };
                    };
                ],
                None )
          | Some (Update_nav.Identity_oauth { attached = false; _ } | Update_nav.Identity_github)
          | None ->
              ([], None))
    in
    let refreshing = Say.make ~ko:"현재 화면 새로고침 중" ~en:"Refreshing active view" in
    ( Model.with_toast ~now ~level:Model.Toast_info
        (match refresh_note with
        | None -> refreshing
        | Some note -> Say.concat ~sep:" · " [ refreshing; note ])
        next
    , view_cmds @ probe_cmd @ diagram_cmds @ oauth_refresh_cmd )

let draft_wardrobe_request ~now (m : Model.t) =
  match active_wardrobe_target m, Rbac_policy.can_chat_with_keeper m.auth_session with
  | Some target, Rbac.Allowed -> (
      match Work_store.wardrobe_request target m.work with
      | None -> (m, [])
      | Some message ->
          let chat, commands =
            Update_nav.jump_to_keeper ~tab:Nav.Keeper_chat
              ~zoomed:(Model.is_zoomed_active m) m target.keeper in
          let drafts = Drafts.set_focus true chat.drafts in
          let request = Say.resolve m.lang message in
          let current = (Drafts.current_draft drafts).text in
          let drafts =
            match String.split_on_char '\n' current with
            | first :: _ when String.equal first request -> drafts
            | lines ->
                (* A leading mention or slash command changes submission routing. *)
                let other = List.filter (fun line -> not (String.equal line request)) lines
                  |> String.concat "\n" in
                let text = if other = "" then request else request ^ "\n\n" ^ other in
                Drafts.set_current_text_and_cursor ~text ~cursor:(String.length request) drafts
          in
          ({ chat with drafts }, commands))
  | Some _, Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | None, _ -> (m, [])

let context_primary_action ~now (m : Model.t) =
  if Option.is_some (Model.personal_memory_focused m) then
    begin_personal_memory_confirmation ~now m
  else
  match active_artifact_target m with
  | Some art -> (
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason -> rbac_denied_toast ~now reason m
      | Rbac.Allowed ->
      let rev, sha =
        match Knowledge_documents_store.artifact_detail_for_entry art m.knowledge with
        | Some d -> (d.artifact.revision, d.artifact.body.sha256)
        | None -> (art.revision, art.body.sha256)
      in
      let cur_check =
        Knowledge_documents_store.artifact_check_for ~id:art.id ~revision:rev
          m.knowledge
      in
      let checked =
        match cur_check with Some c -> not c.checked | None -> true
      in
      let expected_change_id =
        match cur_check with Some c -> Some c.change_id | None -> None
      in
      let expected_workspace =
        Option.map
          (fun (ws : Wire_common.workspace_identity) ->
            (ws.base_path, ws.masc_root))
          m.server_identity.workspace
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"산출물 확인 체크 전송 중..."
             ~en:"Updating artifact confirmation check...")
          m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req =
                Cmd.Post_artifact_check
                  {
                    expected_workspace;
                    id = art.id;
                    revision = rev;
                    body_sha256 = sha;
                    checked;
                    expected_change_id;
                  };
            };
        ] ))
  | None -> (
      if Option.is_some m.nav.overlay then (m, [])
      else
        match Model.active_inspector m with
        | Some _ ->
            (m, [])
        | None -> (
            match m.nav.workspace with
            | Nav.Knowledge
              when Nav.equal_knowledge_tab m.knowledge.active_tab
                     Nav.Knowledge_board ->
                open_board_comment_for_selected m
            | Nav.Keepers -> (
                match Model.selected_keeper_name m with
                | Some name ->
                    let already_chat =
                      Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                        Nav.Keeper_chat
                    in
                    let detail_vis =
                      Model.detail_visible
                        { m with nav = { m.nav with zoomed = false } }
                    in
                    let zoomed =
                      (m.nav.zoomed || not detail_vis)
                      && Model.can_zoom_current_view m
                    in
                    let pre_zoom_pane_index =
                      if zoomed && not m.nav.zoomed then
                        Some m.nav.pane_index
                      else m.nav.pre_zoom_pane_index
                    in
                    let pane_index = if zoomed then 0 else 1 in
                    let nav =
                      {
                        m.nav with
                        zoomed;
                        pre_zoom_pane_index;
                        pane_index;
                        keeper_detail_scroll_offset = 0;
                        filter_focused = false;
                      }
                    in
                    let fleet =
                      if already_chat then m.fleet
                      else
                        m.fleet
                        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
                    in
                    let config =
                      if already_chat then m.config
                      else Config_store.cancel_edit_field m.config
                    in
                    let knowledge =
                      if already_chat then m.knowledge
                      else
                        m.knowledge
                        |> Knowledge_memory_store.close_memory_reading
                        |> Knowledge_memory_store.close_memory_diagram
                    in
                    let drafts =
                      m.drafts
                      |> Drafts.set_active_keeper name
                      |> Drafts.set_focus true
                    in
                    let next =
                      { m with nav; fleet; config; knowledge; drafts }
                    in
                    let cmds =
                      if
                        already_chat
                        && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                      then []
                      else View_fetches.fetches_for_current_view next
                    in
                    (next, cmds)
                | None ->
                    ( Model.with_toast ~now ~level:Model.Toast_warning
                        (Say.make ~ko:"채팅할 키퍼를 먼저 선택하세요"
                           ~en:"Select a keeper first")
                        m
                    , [] ))
            | Nav.Work
              when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
                   && Work_store.equal_inbox_subview m.work.inbox_subview
                        Work_store.Inbox_queue -> (
                match
                  Attention.current_filtered_item ~query:m.work.filter_query
                    m.attention
                with
                | Some { payload = Attention.Payload_ask ask; _ } ->
                    Update_nav.jump_to_keeper ~preserve_return:true
                      ~tab:Nav.Keeper_chat m ask.keeper
                | Some { payload = Attention.Payload_tool_approval ta; _ } ->
                    Update_nav.jump_to_keeper ~preserve_return:true
                      ~tab:Nav.Keeper_chat m ta.keeper
                | Some { payload = Attention.Payload_gate g; _ } ->
                    if not (String.equal (String.trim g.keeper) "") then
                      Update_nav.jump_to_keeper ~preserve_return:true
                        ~tab:Nav.Keeper_chat m g.keeper
                    else (m, [])
                | Some { payload = Attention.Payload_goal_confirmation _; _ }
                | None ->
                    (m, []))
            | Nav.Work
              when Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline -> (
                match Work_store.selected_goal m.work with
                | Some g -> Update_nav.request_goal_complete_guarded ~now m g
                | None -> (m, []))
            | Nav.Work
              when Nav.equal_work_tab m.work.active_tab Nav.Work_tasks -> (
                match Work_store.selected_task m.work with
                | Some tk -> open_task_transition_modal ~now m tk
                | None -> (m, []))
            | Nav.Runtime
              when Nav.equal_runtime_tab m.runtime.active_tab
                     Nav.Runtime_addons_browser ->
                if m.runtime.addon_catalog_mode then (m, [])
                else if m.nav.pane_index = 1 then
                  match
                    ( Runtime_store.selected_browser_client m.runtime
                    , Runtime_store.selected_browser_tab m.runtime )
                  with
                  | Some cl, Some tb ->
                      Update_nav.open_inline_modal m
                        (Nav.Browser_interact_form
                           {
                             client_id = cl.client_id;
                             tab_id = tb.id;
                             expected_url = Some tb.url;
                           })
                  | Some _, None ->
                      ( Model.with_toast ~now ~level:Model.Toast_warning
                          (Say.make
                             ~ko:"브라우저 탭을 먼저 조회([t]) 및 선택하세요"
                             ~en:"Fetch ([t]) and select a browser tab first")
                          m
                      , [] )
                  | None, _ ->
                      ( Model.with_toast ~now ~level:Model.Toast_warning
                          (Say.make
                             ~ko:"브라우저 클라이언트를 먼저 선택하세요"
                             ~en:"Select a browser client first")
                          m
                      , [] )
                else if Runtime_store.open_lane_addon_asks m.runtime <> [] then
                  open_addon_ask_modal ~now m
                else (
                  match Runtime_store.selected_addon_instance m.runtime with
                  | Some inst ->
                      Update_nav.open_inline_modal m
                        (Nav.Addon_act_form
                           {
                             instance_id = inst.instance_id;
                             expected_incarnation = inst.instance_id;
                           })
                  | None ->
                      ( Model.with_toast ~now ~level:Model.Toast_warning
                          (Say.make
                             ~ko:"액션을 실행할 애드온 인스턴스를 선택하세요"
                             ~en:"Select an addon instance first")
                          m
                      , [] ))
            | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Runtime | Nav.Infra
              ->
                (m, [])))

let find_or_show_facts (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    let in_memory =
      match Model.active_inspector m with
      | Some _ -> false
      | None ->
          (Nav.equal_workspace m.nav.workspace Nav.Knowledge
           && Nav.equal_knowledge_tab m.knowledge.active_tab
                Nav.Knowledge_memory
           && Knowledge_state.equal_memory_subview
                m.knowledge.memory_subview Knowledge_state.Mem_diff_flow)
          || (Nav.equal_workspace m.nav.workspace Nav.Keepers
              && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
              && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                   Nav.Keeper_memory)
    in
    if in_memory then
      let knowledge =
        Knowledge_memory_store.set_memory_view_mode Knowledge_state.View_facts
          m.knowledge
      in
      let nav =
        if Nav.equal_workspace m.nav.workspace Nav.Keepers then
          { m.nav with keeper_detail_scroll_offset = 0 }
        else m.nav
      in
      let next = { m with nav; knowledge } in
      (next, View_fetches.fetches_for_current_view next)
    else if Option.is_some (Model.active_inspector m) then (m, [])
    else
      match m.nav.workspace with
      | Nav.Infra when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
        ->
          Update_nav.open_inline_modal m Nav.Code_search_form
      | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
      | Nav.Infra ->
          (m, [])

let unbind_oauth ~now ~keeper ~provider ~account ~named m =
  unbind_on_second_press ~now
    ~target:(Model.Unbind_oauth_provider { keeper; provider; account })
    ~ask:
      (Say.make
         ~ko:(Printf.sprintf "한 번 더 [U]를 누르면 %s OAuth 연결을 끊습니다" named)
         ~en:(Printf.sprintf "Press [U] again to disconnect OAuth %s" named))
    ~sent:
      (Say.make
         ~ko:("OAuth 연결 해제 요청: " ^ named)
         ~en:("Disconnecting OAuth: " ^ named))
    ~req:(Cmd.Post_oauth_disconnect { keeper; provider; account })
    m

let unbind_connector ~now (m : Model.t) =
  match active_keeper_for_tab Nav.Keeper_identity m with
  | Some keeper -> (
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason -> rbac_denied_toast ~now reason m
      | Rbac.Allowed ->
      match Update_nav.selected_identity_entry m ~name:keeper with
      | Some
          (Update_nav.Identity_oauth
             {
               provider;
               accounts = Update_nav.Default_only | Update_nav.Accounts_unlisted _;
               _;
             }) ->
          unbind_oauth ~now ~keeper ~provider
            ~account:Wire_keeper_oauth.default_account ~named:provider m
      | Some (Update_nav.Identity_oauth_account { provider; account; _ }) ->
          let account = Wire_keeper_oauth.oauth_account_name account in
          unbind_oauth ~now ~keeper ~provider ~account
            ~named:(Wire_keeper_oauth.account_scoped ~provider ~account) m
      (* The service's row reaches [default] alone: with account rows, each
         account is disconnected from its own row. *)
      | Some
          (Update_nav.Identity_oauth
             { provider; accounts = Update_nav.Account_rows_follow _; _ }) ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:
                   (Printf.sprintf
                      "%s 은 계정 줄에서 끊습니다. 아래 계정 줄을 골라 [U]를 누르세요" provider)
                 ~en:
                   (Printf.sprintf
                      "%s is disconnected per account: pick an account row below and press [U]"
                      provider))
              m
          , [] )
      | Some Update_nav.Identity_github | None -> (m, []))
  | None ->
  if Option.is_some m.nav.overlay || Option.is_some (Model.active_inspector m)
  then (m, [])
  else
    match m.nav.workspace with
    | Nav.Runtime
      when Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_connectors
      -> (
        match Rbac.decide m.auth_session Rbac.Admin_only with
        | Rbac.Denied reason -> rbac_denied_toast ~now reason m
        | Rbac.Allowed ->
        match Runtime_store.selected_connector m.runtime with
        | Some conn -> (
            match
              ( conn.configured_bindings
              , Runtime_store.selected_connector_binding m.runtime )
            with
            | Some (Wire_runtime.Bindings_read _), Some b ->
                let connector = conn.connector_id in
                let target = b.target in
                let target_id = Wire_runtime.binding_target_id target in
                let keeper_name = b.keeper_name in
                (* The ask names the Keeper, so an ask repeated because the
                   row went to another Keeper reads differently. *)
                unbind_on_second_press ~now
                  ~target:
                    (Model.Unbind_connector_target
                       { connector; target; keeper_name })
                  ~ask:
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "한 번 더 [U]를 누르면 커넥터 바인딩을 해제합니다: %s (%s) -> %s"
                            connector target_id keeper_name)
                       ~en:
                         (Printf.sprintf
                            "Press [U] again to unbind connector: %s (%s) -> %s"
                            connector target_id keeper_name))
                  ~sent:
                    (Say.make
                       ~ko:
                         (Printf.sprintf "커넥터 바인딩 해제 요청: %s (%s)"
                            connector target_id)
                       ~en:
                         (Printf.sprintf "Unbinding connector: %s (%s)"
                            connector target_id))
                  ~req:
                    (Cmd.Post_connector_unbind
                       { connector; target; keeper_name })
                  m
            | Some (Wire_runtime.Bindings_read _), None ->
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:("해제할 바인딩이 없습니다: " ^ conn.connector_id)
                       ~en:("No bindings to unbind: " ^ conn.connector_id))
                    m
                , [] )
            | None, (Some _ | None) ->
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:("바인딩을 두지 않는 커넥터입니다: " ^ conn.connector_id)
                       ~en:("This connector keeps no bindings: " ^ conn.connector_id))
                    m
                , [] )
            | Some (Wire_runtime.Bindings_unreadable reason), (Some _ | None) ->
                ( Model.with_toast ~now ~level:Model.Toast_warning
                    (Say.make
                       ~ko:
                         (Printf.sprintf
                            "서버가 바인딩 저장소를 읽지 못했습니다: %s (%s)"
                            conn.connector_id reason)
                       ~en:
                         (Printf.sprintf
                            "The server cannot read the binding store: %s (%s)"
                            conn.connector_id reason))
                    m
                , [] ))
        | None -> (m, []))
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
    | Nav.Infra ->
        (m, [])

let entity_approve_or_assign ~now (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    match active_keeper_for_tab Nav.Keeper_identity m with
    | Some keeper -> (
        match Update_nav.selected_identity_entry m ~name:keeper with
        | Some
            ( Update_nav.Identity_oauth { provider; enabled; _ }
            | Update_nav.Identity_oauth_account { provider; enabled; _ } ) -> (
            match
              Rbac.decide m.auth_session Rbac.Admin_only
            with
            | Rbac.Denied reason -> rbac_denied_toast ~now reason m
            | Rbac.Allowed ->
                let next_enabled =
                  not (Option.value ~default:false enabled)
                in
                ( Model.with_toast ~now ~level:Model.Toast_info
                    (Say.make
                       ~ko:
                         (Printf.sprintf "OAuth 도구 전환: %s -> %s" provider
                            (if next_enabled then "활성" else "비활성"))
                       ~en:
                         (Printf.sprintf "Toggling OAuth tools %s -> %s"
                            provider
                            (if next_enabled then "enabled" else "disabled")))
                    m
                , [
                    Cmd.Http_post
                      {
                        epoch = m.epoch;
                        req =
                          Cmd.Post_oauth_identity_switch
                            { keeper; provider; enabled = next_enabled };
                      };
                  ] ))
        | Some Update_nav.Identity_github | None -> (m, []))
    | None ->
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector req_id) -> (
        match
          List.find_opt
            (fun (v : Wire_verification.verification_request) ->
              String.equal v.request_id req_id)
            (Work_store.verifications_list m.work)
        with
        | Some v -> Update_nav.approve_verification_request ~now m v
        | None -> (m, []))
    | Some
        ( Nav.Tool_inspector _
        | Nav.Skill_inspector _
        | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
        (m, [])
    | None -> (
        match m.nav.workspace with
        | Nav.Work
          when Nav.equal_work_tab m.work.active_tab Nav.Work_harness ->
            open_harness_overrule_for_selected ~verdict:Wire_verification.Harness_approve ~now m
        | Nav.Work
          when Nav.equal_work_tab m.work.active_tab Nav.Work_pipeline -> (
            if m.nav.pane_index = 1 && Model.work_pipeline_verifs_visible m
            then
              match Work_store.selected_verification m.work with
              | Some v -> Update_nav.approve_verification_request ~now m v
              | None -> (m, [])
            else if
              m.nav.pane_index = 1 && Model.work_pipeline_has_linked_card m
            then
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Update_nav.hidden_verif_toast_msg m)
                  m
              , [] )
            else
              match Work_store.selected_goal m.work with
              | Some g -> goal_action_on_approve ~now m g
              | None -> (m, []))
        | Nav.Infra
          when Nav.equal_infra_tab m.infra.active_tab
                 Nav.Infra_activity_logs ->
            if
              (not m.infra.acting_rail_open)
              && Model.inner_body_width m < 104
            then
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make
                     ~ko:"Acting 레일은 가로 104칸 이상에서 표시됩니다"
                     ~en:"Acting rail requires viewport width >= 104 cols")
                  m
              , [] )
            else
              let infra = Infra_store.toggle_acting_rail m.infra in
              let next = Update_nav.clamp_for_pane { m with infra } in
              (next, View_fetches.fetches_for_current_view next)
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_board ->
            open_board_comment_for_selected m
        | Nav.Knowledge
          when Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_memory -> (
            match resolve_memory_act_keeper m with
            | Some keeper -> (
                match
                  Rbac.decide m.auth_session
                    Rbac.Admin_only
                with
                | Rbac.Denied reason -> rbac_denied_toast ~now reason m
                | Rbac.Allowed ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make
                           ~ko:("사서 라이터 재개 요청: " ^ keeper)
                           ~en:
                             ("Requesting librarian writer resume: "
                              ^ keeper))
                        m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_memory_act
                                { keeper; act = Wire_world_memory.Act_resume };
                          };
                      ] ))
            | None -> open_memory_act_modal m ~keeper_default:"")
        | Nav.Keepers
          when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
               && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                    Nav.Keeper_memory -> (
            match Model.selected_keeper_name m with
            | Some name -> (
                match
                  Rbac.decide m.auth_session
                    Rbac.Admin_only
                with
                | Rbac.Denied reason -> rbac_denied_toast ~now reason m
                | Rbac.Allowed ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make
                           ~ko:("사서 라이터 재개 요청: " ^ name)
                           ~en:
                             ("Requesting librarian writer resume: " ^ name))
                        m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_memory_act
                                {
                                  keeper = name;
                                  act = Wire_world_memory.Act_resume;
                                };
                          };
                      ] ))
            | None -> (m, []))
        | Nav.Keepers
          when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
               && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                    Nav.Keeper_config -> (
            match Model.selected_keeper_name m with
            | Some name ->
                let runtime_default =
                  match Observed.to_option m.runtime.runtime_config_raw with
                  | Some meta ->
                      Option.value (List.assoc_opt name meta.assignments)
                        ~default:""
                  | None -> ""
                in
                open_runtime_assign_modal m ~keeper_default:name
                  ~runtime_default ()
            | None -> (m, []))
        | Nav.Runtime -> (
            if
              Nav.equal_runtime_tab m.runtime.active_tab
                Nav.Runtime_tools_usage
              && Runtime_store.equal_tools_subview m.runtime.tools_subview
                   Runtime_store.Tools_prompts_presets
              && Runtime_store.equal_prompts_presets_section
                   m.runtime.pp_section Runtime_store.Sec_presets
            then
              match Runtime_store.selected_preset_manifest m.runtime with
              | Some p -> (
                  match
                    Rbac.decide m.auth_session
                      Rbac.Admin_only
                  with
                  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
                  | Rbac.Allowed ->
                      ( Model.with_toast ~now ~level:Model.Toast_info
                          (Say.make
                             ~ko:
                               ("프리셋 복원 중 (자동 백업 _autosave): "
                                ^ p.name)
                             ~en:
                               ("Restoring preset (autosaving _autosave): "
                                ^ p.name))
                          m
                      , [
                          Cmd.Http_post
                            {
                              epoch = m.epoch;
                              req =
                                Cmd.Post_preset_restore { name = p.name };
                            };
                        ] ))
              | None -> (m, [])
            else
              let keeper_default =
                Option.value (Update_nav.resolve_target_keeper m) ~default:""
              in
              let runtime_default =
                match Runtime_store.selected_lane m.runtime with
                | Some lane -> lane.id
                | None -> (
                    match Observed.to_option m.runtime.runtime_resolved with
                    | Some snap ->
                        Option.value snap.default_route ~default:""
                    | None -> "")
              in
              open_runtime_assign_modal m ~keeper_default ~runtime_default ())
        | Nav.Keepers -> (
            match
              ( selected_keeper_for_lifecycle m
              , selected_keeper_name_for_lifecycle m )
            with
            | Some k, _ when k.paused ->
                dispatch_keeper_resume ~now ~name:k.name m
            | Some k, _ when keeper_is_offline k.health ->
                dispatch_keeper_boot ~now ~name:k.name m
            | Some k, _ ->
                open_keeper_lifecycle_modal m ~keeper:k.name
                  ~default_action:"pause"
            | None, Some name ->
                open_keeper_lifecycle_modal m ~keeper:name
                  ~default_action:"pause"
            | None, None -> (m, []))
        | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Infra ->
            (m, []))

let configure_provider_key (m : Model.t) =
  match active_keeper_for_tab Nav.Keeper_identity m with
  | Some keeper ->
      Update_nav.open_inline_modal m (Nav.Github_token_form keeper)
  | None ->
  if Option.is_some m.nav.overlay || Option.is_some (Model.active_inspector m)
  then (m, [])
  else
    match m.nav.workspace with
    | Nav.Runtime ->
        let integration_default =
          match Observed.to_option m.runtime.setup_inventory with
          | Some { integrations = first :: _; _ } -> first.id
          | Some { integrations = []; _ } | None -> ""
        in
        open_setup_account_key_modal m ~integration_default ()
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra ->
        (m, [])

let account_login ~now (m : Model.t) =
  match active_keeper_for_tab Nav.Keeper_identity m with
  | Some keeper -> (
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason -> rbac_denied_toast ~now reason m
      | Rbac.Allowed ->
      let default_login provider =
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:("OAuth 로그인 시작: " ^ provider)
               ~en:("Starting OAuth login: " ^ provider))
            m
        , [
            Cmd.Http_post
              { epoch = m.epoch; req = Cmd.Post_oauth_login { keeper; provider } };
          ] )
      in
      match Update_nav.selected_identity_entry m ~name:keeper with
      | Some (Update_nav.Identity_oauth { provider; _ }) -> default_login provider
      | Some (Update_nav.Identity_oauth_account { provider; account; _ }) ->
          let account = Wire_keeper_oauth.oauth_account_name account in
          if String.equal account Wire_keeper_oauth.default_account then
            default_login provider
          else
            (* The pending login and its status reads carry no account yet, so
               a login under another account starts from the dashboard. *)
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make
                   ~ko:
                     (Printf.sprintf
                        "%s 로그인은 대시보드 Keeper 설정의 OAuth 연결에서 합니다"
                        (Wire_keeper_oauth.account_scoped ~provider ~account))
                   ~en:
                     (Printf.sprintf
                        "Log in %s from the OAuth card of the Keeper's settings in the dashboard"
                        (Wire_keeper_oauth.account_scoped ~provider ~account)))
                m
            , [] )
      | Some Update_nav.Identity_github ->
          let keeper_context =
            Keeper_context_store.start_github_login ~keeper m.keeper_context
          in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("GitHub 기기 로그인 시작: " ^ keeper)
                 ~en:("Starting GitHub device login: " ^ keeper))
              { m with keeper_context }
          , [
              Cmd.Http_post_stream
                {
                  epoch = m.epoch;
                  req = Cmd.Stream_github_login { keeper };
                };
            ] )
      | None -> (m, []))
  | None ->
  if Option.is_some m.nav.overlay || Option.is_some (Model.active_inspector m)
  then (m, [])
  else
    match m.nav.workspace with
    | Nav.Runtime -> open_setup_login_modal m ()
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra ->
        (m, [])

let poll_account_login ~now (m : Model.t) =
  match active_keeper_for_tab Nav.Keeper_identity m with
  | Some keeper -> (
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason -> rbac_denied_toast ~now reason m
      | Rbac.Allowed ->
      let ks =
        Keeper_context_store.get_keeper ~keeper m.keeper_context
      in
      match ks.oauth_pending_login with
      | Some { Keeper_context_store.login = Wire_keeper_oauth.Oauth_login_exchange ex; _ } ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("OAuth 시도 상태 조회: " ^ ex.attempt_id)
                 ~en:("Reading OAuth attempt: " ^ ex.attempt_id))
              m
          , [
              Cmd.Http_get
                {
                  epoch = m.epoch;
                  req =
                    Cmd.Get_oauth_attempt_status
                      {
                        keeper;
                        provider = ex.provider;
                        attempt_id = ex.attempt_id;
                      };
                };
            ] )
      | Some { Keeper_context_store.login = Wire_keeper_oauth.Oauth_login_direct _; _ }
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"진행 중인 OAuth 로그인이 없습니다 ([l] 시작)"
                 ~en:"No pending OAuth attempt ([l] to start)")
              m
          , [] ))
  | None ->
  if Option.is_some m.nav.overlay then (m, [])
  else
    match selected_keeper_name_for_lifecycle m with
    | Some keeper ->
        open_keeper_lifecycle_modal m ~keeper ~default_action:"boot"
    | None ->
        if Option.is_some (Model.active_inspector m) then (m, [])
        else
          match m.nav.workspace with
          | Nav.Runtime -> (
              match Rbac.decide m.auth_session Rbac.Provider_login with
              | Rbac.Denied reason -> rbac_denied_toast ~now reason m
              | Rbac.Allowed ->
              match m.runtime.setup_login with
              | Some { Runtime_store.login_owner; login_receipt = r } ->
                  ( Model.with_toast ~now ~level:Model.Toast_info
                      (Say.make
                         ~ko:("로그인 영수증 상태 조회: " ^ r.login_id)
                         ~en:("Polling login status: " ^ r.login_id))
                      m
                  , [
                      Cmd.Http_get
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Get_setup_login_status
                              { owner = login_owner; login_id = r.login_id };
                        };
                    ] )
              | None -> open_setup_login_modal m ())
          | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Infra
            ->
              (m, [])

let dismiss_errors ~now (m : Model.t) =
  if Option.is_some m.nav.overlay then (m, [])
  else
    match Model.active_inspector m with
    | Some (Nav.Verification_inspector _) ->
        Update_nav.open_harness_overrule_for_context ~verdict:Wire_verification.Harness_reject ~now
          m
    | Some
        ( Nav.Tool_inspector _
        | Nav.Skill_inspector _
        | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
        (m, [])
    | None -> (
        match m.nav.workspace with
        | Nav.Keepers
          when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_chat
          -> (
            match Model.selected_keeper_name m with
            | Some name -> dismiss_keeper_chat_errors ~now ~keeper:name m
            | None -> (m, []))
        | Nav.Work -> (
            match m.work.active_tab with
            | Nav.Work_pipeline | Nav.Work_tasks | Nav.Work_harness ->
                Update_nav.open_harness_overrule_for_context
                  ~verdict:Wire_verification.Harness_reject ~now m
            | Nav.Work_schedules
            | Nav.Work_inbox
            | Nav.Work_candle_scorecard ->
                (m, []))
        | Nav.Pulse | Nav.Knowledge | Nav.Keepers | Nav.Runtime | Nav.Infra
          ->
            (m, []))

let board_vote ~now (m : Model.t) (dir : [ `Up | `Down ]) =
  match Rbac.decide m.auth_session Rbac.Workspace_write with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed ->
  let target_opt =
    if Option.is_some m.nav.overlay then None
    else
      match Model.active_inspector m with
      | Some _ -> None
      | None ->
          if
            Nav.equal_workspace m.nav.workspace Nav.Knowledge
            && Nav.equal_knowledge_tab m.knowledge.active_tab
                 Nav.Knowledge_board
          then
            if Model.is_board_detail_active m then
              Option.bind
                (Knowledge_board_store.board_detail_post_id m.knowledge)
                (fun post_id -> thread_vote_target ~post_id m.knowledge)
            else
              Option.map
                (fun (p : Wire_board.board_post) ->
                  Knowledge_state.Vote_post p.id)
                (Knowledge_board_store.selected_post m.knowledge)
          else None
  in
  match target_opt with
  | None -> (m, [])
  | Some target -> (
      match Knowledge_board_store.press_vote ~target ~dir m.knowledge with
      | `Armed knowledge ->
          let sym = match dir with `Up -> "+" | `Down -> "-" in
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:
                   (Printf.sprintf
                      "[%s] 투표 대기 중 — 한 번 더 누르면 확정됩니다" sym)
                 ~en:
                   (Printf.sprintf
                      "Vote [%s] armed — press [%s] again to confirm" sym
                      sym))
              { m with knowledge }
          , [] )
      | `Confirmed knowledge ->
          let req =
            match target with
            | Knowledge_state.Vote_post post_id ->
                Cmd.Post_board_vote { post_id; direction = dir }
            | Knowledge_state.Vote_comment { post_id; comment_id } ->
                Cmd.Post_board_comment_vote
                  { post_id; comment_id; direction = dir }
          in
          ( { m with knowledge }
          , [ Cmd.Http_post { epoch = m.epoch; req } ] ))

let ask_code_name ~now (m : Model.t) =
  if
    not
      (Option.is_none m.nav.overlay
      && Option.is_none (Model.active_inspector m)
      && Nav.equal_workspace m.nav.workspace Nav.Infra
      && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code)
  then (m, [])
  else if Option.is_some m.infra.code.name_picker then
    ({ m with infra = Infra_store.close_name_picker m.infra }, [])
  else
    (* From the results or a git view, the list opens back over the file. *)
    let infra =
      if Infra_store.equal_code_right_mode m.infra.code.right_mode Infra_store.Code_file
      then m.infra
      else Infra_store.set_code_right_mode Infra_store.Code_file m.infra
    in
    (match Infra_store.open_name_picker infra with
     | Ok infra -> ({ m with infra; nav = { m.nav with pane_index = 1 } }, [])
     | Error refusal ->
         let say =
           match refusal with
           | Infra_store.Picker_not_a_keeper_tree ->
               Say.make
                 ~ko:"언어 서버는 Keeper 트리에서만 물을 수 있어요. [s] 로 Keeper 를 고르세요"
                 ~en:"A language server answers only in a Keeper's tree; press [s] to pick a Keeper"
           | Infra_store.Picker_no_open_file ->
               Say.make ~ko:"먼저 파일을 여세요" ~en:"Open a file first"
           | Infra_store.Picker_no_name_on_line ->
               Say.make ~ko:"커서 줄에 이름이 없어요" ~en:"No name on the cursor's line"
         in
         (Model.with_toast ~now ~level:Model.Toast_info say m, []))

let ask_code_question (m : Model.t) (asked : [ `Definition | `Hover | `References ]) =
  let question =
    match asked with
    | `Definition -> Wire_infra.Lsp_definition
    | `Hover -> Wire_infra.Lsp_hover
    | `References -> Wire_infra.Lsp_references
  in
  match Infra_store.picked_lsp_request ~question m.infra with
  | None -> ({ m with infra = Infra_store.close_name_picker m.infra }, [])
  | Some request ->
      let infra, attempt = Infra_store.ask_lsp (Wire_infra.Lsp_at request) m.infra in
      ( { m with infra }
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lsp_question attempt } ] )

let ask_code_outline ~now (m : Model.t) =
  if
    not
      (Option.is_none m.nav.overlay
      && Option.is_none (Model.active_inspector m)
      && Nav.equal_workspace m.nav.workspace Nav.Infra
      && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code)
  then (m, [])
  else (
    match Infra_store.outline_ask m.infra with
    | Ok ask ->
        let infra, attempt = Infra_store.ask_lsp ask m.infra in
        ( { m with infra; nav = { m.nav with pane_index = 1 } }
        , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_lsp_question attempt } ] )
    | Error refusal ->
        let say =
          match refusal with
          | Infra_store.Outline_not_a_keeper_tree ->
              Say.make
                ~ko:"언어 서버는 Keeper 트리에서만 물을 수 있어요. [s] 로 Keeper 를 고르세요"
                ~en:"A language server answers only in a Keeper's tree; press [s] to pick a Keeper"
          | Infra_store.Outline_no_open_file ->
              Say.make ~ko:"먼저 파일을 여세요" ~en:"Open a file first"
        in
        (Model.with_toast ~now ~level:Model.Toast_info say m, []))

let probe_sandbox ~now (m : Model.t) =
  if Option.is_none m.nav.overlay && Option.is_some (selected_board_post_for_crud m)
  then toggle_board_pin ~now m
  else if
    Option.is_none m.nav.overlay
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Infra
    && Nav.equal_infra_tab m.infra.active_tab Nav.Infra_code
  then
    let m1, _ = Update_nav.open_inline_modal m Nav.Code_finder_form in
    let scope = m1.infra.code.scope in
    let need_files =
      match m1.infra.code.files_catalog with
      | Observed.Value { data = sc, _; freshness = Observed.Fresh; _ } ->
          not (Wire_infra.equal_workspace_scope sc scope)
      | Observed.Loading _
      | Observed.Value { freshness = Observed.Stale; _ }
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ->
          true
    in
    let cmds =
      if need_files then
        [ Cmd.Http_get { epoch = m1.epoch; req = Cmd.Get_workspace_files { scope } } ]
      else []
    in
    (m1, cmds)
  else if
    Option.is_none m.nav.overlay
    && Option.is_none (Model.active_inspector m)
    && Nav.equal_workspace m.nav.workspace Nav.Runtime
    && Nav.equal_runtime_tab m.runtime.active_tab Nav.Runtime_addons_browser
  then
    let runtime = Runtime_store.toggle_addon_catalog_mode m.runtime in
    let nav =
      {
        m.nav with
        pane_index = 0;
        zoomed = false;
        pre_zoom_pane_index = None;
      }
    in
    let next =
      { m with nav; runtime }
      |> Model.with_toast ~now ~level:Model.Toast_info
           (if runtime.addon_catalog_mode then
              Say.make ~ko:"애드온 패키지 카탈로그 보기"
                ~en:"Addons: Package Catalog browser"
            else
              Say.make ~ko:"애드온 인스턴스 & 브라우저 보기"
                ~en:"Addons: Instances & Browser view")
    in
    (next, View_fetches.fetches_for_current_view next)
  else
  let target_opt =
    if Option.is_some m.nav.overlay then None
    else
      match Model.active_inspector m with
      | Some _ -> None
      | None -> (
          match m.nav.workspace with
          | Nav.Infra
            when Nav.equal_infra_tab m.infra.active_tab Nav.Infra_sandboxes
            -> (
              match Model.selected_sandbox_keeper m,
                     m.infra.sandbox_target with
              | Some k, _ -> Some (`Keeper k, k)
              | None, Infra_store.Browse_sandboxes -> Some (`All, "all")
              | None, Infra_store.Target_keeper _ -> None)
          | Nav.Keepers
            when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                 && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                      Nav.Keeper_work_sandbox -> (
              match Model.selected_keeper_name m with
              | Some name -> Some (`Keeper name, name)
              | None -> None)
          | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
          | Nav.Infra ->
              None)
  in
  match target_opt with
  | Some (target, label) -> (
      match Rbac.decide m.auth_session Rbac.Admin_only with
      | Rbac.Denied reason -> rbac_denied_toast ~now reason m
      | Rbac.Allowed ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:("샌드박스 프로브 실행: " ^ label)
             ~en:("Probing sandbox: " ^ label))
          m
      , [
          Cmd.Http_post
            { epoch = m.epoch; req = Cmd.Post_sandbox_probe target };
        ] ))
  | None -> (m, [])

let refresh_browser_tabs ~now (m : Model.t) =
  if Option.is_some m.nav.overlay || Option.is_some (Model.active_inspector m)
  then (m, [])
  else
    match m.nav.workspace with
    | Nav.Runtime
      when Nav.equal_runtime_tab m.runtime.active_tab
             Nav.Runtime_addons_browser -> (
        match Rbac.decide m.auth_session Rbac.Workspace_read with
        | Rbac.Denied reason -> rbac_denied_toast ~now reason m
        | Rbac.Allowed ->
        match Runtime_store.selected_browser_client m.runtime with
        | Some cl ->
            let req = Cmd.Post_browser_tabs { client_id = cl.client_id } in
            let runtime =
              Runtime_store.mark_browser_tabs_loading
                ~read:(Cmd.read_of_post ~epoch:m.epoch ~now req)
                ~client_id:cl.client_id m.runtime
            in
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make
                   ~ko:("브라우저 탭 목록 새로고침: " ^ cl.client_id)
                   ~en:("Refreshing browser tabs: " ^ cl.client_id))
                { m with runtime }
            , [
                Cmd.Http_post { epoch = m.epoch; req };
              ] )
        | None ->
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"선택된 브라우저 클라이언트가 없습니다"
                   ~en:"No browser client selected")
                m
            , [] ))
    | Nav.Pulse | Nav.Work | Nav.Knowledge | Nav.Keepers | Nav.Runtime
    | Nav.Infra ->
        (m, [])

let interrupt_turn ~now (m : Model.t) =
  let keeper_opt =
    if
      Option.is_none (Model.active_inspector m)
      && Nav.equal_workspace m.nav.workspace Nav.Keepers
    then
      match Model.selected_keeper_name m with
      | Some _ as k -> k
      | None -> Update_nav.resolve_target_keeper m
    else Update_nav.resolve_target_keeper m
  in
  match keeper_opt with
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"중단할 대상 키퍼가 선택되지 않았습니다"
             ~en:"No target keeper selected to interrupt")
          m
      , [] )
  | Some keeper ->
      let active_turn = Fleet_state.active_turn_for ~keeper m.fleet in
      (match Chat_live_phase.explicit_interrupt_target ~model:m ~keeper active_turn with
      | Some target when Chat_live_phase.interrupt_target_pending ~model:m ~keeper target ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:("이미 중단 요청을 전송했습니다: " ^ keeper)
                 ~en:("Interrupt already requested for " ^ keeper))
              m
          , [] )
      | Some target -> request_keeper_interrupt ~now ~keeper ~target m
      | None ->
          let detail =
            match active_turn with
            | Some _ ->
                Say.make
                  ~ko:("점검 턴은 중단할 수 없습니다: " ^ keeper)
                  ~en:("Maintenance turn cannot be interrupted: " ^ keeper)
            | None ->
                Say.make
                  ~ko:("진행 중인 턴이 없습니다: " ^ keeper)
                  ~en:("No active turn running for " ^ keeper)
          in
          (Model.with_toast ~now ~level:Model.Toast_info detail m, []))

let delete_selected ~now (m : Model.t) =
  if Option.is_some m.nav.overlay || Model.sidebar_has_focus m then (m, [])
  else
    match selected_lane_for_crud m with
    | Some lane -> open_runtime_lane_delete_modal ~now m lane
    | None -> (
        match selected_board_post_for_crud m with
        | Some p ->
            Update_nav.open_inline_modal m
              (Nav.Board_delete_post { post_id = p.id; title = p.title })
        | None -> (
            if
              Option.is_none (Model.active_inspector m)
              && Nav.equal_workspace m.nav.workspace Nav.Runtime
              && Nav.equal_runtime_tab m.runtime.active_tab
                   Nav.Runtime_addons_browser
              && not m.runtime.addon_catalog_mode
            then
              match Runtime_store.selected_addon_instance m.runtime with
              | Some inst ->
                  Update_nav.open_inline_modal m
                    (Nav.Addon_detach_confirm
                       { instance_id = inst.instance_id; title = inst.title })
              | None -> (m, [])
            else if Model.is_memory_explorer_surface m then
              let knowledge =
                Knowledge_memory_store.set_memory_view_mode Knowledge_state.View_diff
                  m.knowledge
              in
              let nav =
                if
                  Option.is_none (Model.active_inspector m)
                  && Nav.equal_workspace m.nav.workspace Nav.Keepers
                then { m.nav with keeper_detail_scroll_offset = 0 }
                else m.nav
              in
              let next = { m with nav; knowledge } in
              (next, View_fetches.fetches_for_current_view next)
            else if Model.is_keeper_config_active m then
              dry_run_keeper_config ~now m
            else
              match selected_keeper_name_for_lifecycle m with
              | Some keeper ->
                  Update_nav.open_inline_modal m
                    (Nav.Keeper_purge_confirm { keeper })
              | None -> (m, [])))

let link_task_goal ~now (m : Model.t) =
  if Option.is_some m.nav.overlay || Model.sidebar_has_focus m then (m, [])
  else
    let task_opt =
      match Model.active_inspector m with
      | Some _ ->
          None
      | None ->
          if
            Nav.equal_workspace m.nav.workspace Nav.Work
            && Nav.equal_work_tab m.work.active_tab Nav.Work_tasks
          then Work_store.selected_task m.work
          else None
    in
    match task_opt with
    | Some tk -> open_task_link_goal_modal ~now m tk
    | None -> (m, [])

let keeper_wake_or_online ~now (m : Model.t) =
  if not (Model.is_keeper_lifecycle_surface m) then (m, [])
  else
    match Model.target_keeper_for_lifecycle m with
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make ~ko:"선택된 키퍼가 없습니다"
               ~en:"No Keeper selected")
            m
        , [] )
    | Some name -> dispatch_keeper_smart_wake ~now ~name m

let keeper_stop_armed ~now (m : Model.t) =
  if not (Model.is_keeper_lifecycle_surface m) then (m, [])
  else
    match Rbac.decide m.auth_session Rbac.Admin_only with
    | Rbac.Denied reason -> rbac_denied_toast ~now reason m
    | Rbac.Allowed ->
    match Model.target_keeper_for_lifecycle m with
    | None ->
        ( Model.with_toast ~now ~level:Model.Toast_warning
            (Say.make ~ko:"선택된 키퍼가 없습니다"
               ~en:"No Keeper selected")
            m
        , [] )
    | Some name -> (
        match Fleet_state.find_keeper ~name m.fleet with
        | Some k when (not k.keepalive_running) && k.paused ->
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make
                   ~ko:(Printf.sprintf "%s은(는) 이미 오프라인 상태입니다" name)
                   ~en:(Printf.sprintf "%s is already offline" name))
                (Model.disarm_keeper_stop m)
            , [] )
        | Some _ | None ->
            let is_armed_same =
              match m.keeper_stop_armed with
              | Some (armed_name, armed_at) when String.equal armed_name name
                ->
                  let elapsed =
                    Clock.Mono.seconds_since now ~since:armed_at
                  in
                  elapsed >= 0.0
                  && elapsed < Model.keeper_stop_arm_window_s
              | Some _ | None -> false
            in
            if is_armed_same then
              dispatch_keeper_shutdown ~now ~name
                (Model.disarm_keeper_stop m)
            else
              let next =
                { m with keeper_stop_armed = Some (name, now) }
                |> Model.with_toast ~now
                     ~duration_s:Model.keeper_stop_arm_window_s
                     ~tag:Model.Toast_keeper_stop_arm
                     ~level:Model.Toast_warning
                     (Model.keeper_stop_arm_toast_message ~name)
              in
              (next, []))
