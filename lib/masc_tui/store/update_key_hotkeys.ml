open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

(* Fallback contextual hotkeys for keys not bound in Keymap Unfocused_nav/Global
   or screen_context_intercept. Keys handled by Keymap.dispatch or
   screen_context_intercept never reach this function. *)
let dispatch_contextual_hotkey ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  let norm = Keymap.replay_ime_event norm in
  let is_ctrl_e =
    norm.mods.ctrl && (not norm.mods.alt)
    && Option.equal String.equal (Update_key_text.key_char_opt norm.key) (Some "e")
  in
  let printable_char =
    if Update_key_text.is_printable_key norm then Update_key_text.key_char_opt norm.key else None
  in
  if Model.sidebar_has_focus m then (m, [])
  else if is_ctrl_e then
    Update_actions.execute_action ~now m Keymap.Open_external_editor
  else
    match printable_char with
    | Some "." when Option.is_some (Memory_diagram.active_memory_scope_rect m) ->
        Update_nav.open_memory_diagram ~now
          ~kind:Knowledge_state.Diagram_pele_card m
    | Some _ | None -> (
        match Model.active_inspector m with
        | Some (Nav.Skill_inspector ref_s) -> (
            match printable_char with
            | Some "R" -> (
                match Rbac.decide m.auth_session Rbac.Admin_only with
                | Rbac.Denied reason ->
                    (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                | Rbac.Allowed ->
                ( Model.with_toast ~now ~level:Model.Toast_info
                    (Say.make ~ko:"스킬 카탈로그 새로고침 중…"
                       ~en:"Refreshing skill catalog…")
                    m
                , [
                    Cmd.Http_post
                      { epoch = m.epoch; req = Cmd.Post_skills_refresh };
                  ] ))
            | Some "p" -> (
                match Rbac.decide m.auth_session Rbac.Admin_only with
                | Rbac.Denied reason ->
                    (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                | Rbac.Allowed ->
                match
                  Update_reply_skill_read.preview_source ~reference:ref_s m
                with
                | Some loaded ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"스킬 미리보기 검증 중…"
                           ~en:"Validating skill preview…")
                        m
                    , [
                        Cmd.Http_post
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Post_skill_editor_preview
                                {
                                  reference = ref_s;
                                  reference_json = loaded.reference_json;
                                  source_text = loaded.source_text;
                                };
                          };
                      ] )
                | None -> (m, []))
            | Some _ | None -> (m, []))
        | Some
            ( Nav.Verification_inspector _
            | Nav.Tool_inspector _
            | Nav.Exact_run_inspector _ | Nav.File_inspector _ ) ->
            (m, [])
        | None -> (
            match m.nav.workspace with
            | Nav.Runtime -> (
                match printable_char with
                | Some "R"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_failover_lanes -> (
                    match Runtime_store.selected_lane m.runtime with
                    | Some lane when Wire_runtime.is_named_routing_lane lane.id
                      ->
                        Update_nav.open_inline_modal m
                          (Nav.Lane_rename_form { lane = lane.id })
                    | Some _ ->
                        ( Model.with_toast ~now ~level:Model.Toast_warning
                            (Say.make ~ko:"일반 레인 이름만 변경할 수 있습니다"
                               ~en:"Only named lanes can be renamed")
                            m
                        , [] )
                    | None -> (m, []))
                | Some "D"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_failover_lanes -> (
                    match Observed.to_option m.runtime.exact_lane_runs with
                    | Some (first :: _) ->
                        Update_nav.open_inspector m
                          (Nav.Exact_run_inspector first.run_id)
                    | Some [] | None -> (m, []))
                | Some "O"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_addons_browser -> (
                    if m.nav.pane_index = 1 then
                      match Rbac.decide m.auth_session Rbac.Workspace_read with
                      | Rbac.Denied reason ->
                          ( Model.with_toast ~now ~level:Model.Toast_warning
                              (Rbac.deny_reason_say reason) m
                          , [] )
                      | Rbac.Allowed -> (
                          match
                            ( Runtime_store.selected_browser_client m.runtime
                            , Runtime_store.selected_browser_tab m.runtime )
                          with
                          | Some cl, Some tb ->
                              ( Model.with_toast ~now ~level:Model.Toast_info
                                  (Say.make
                                     ~ko:
                                       (Printf.sprintf
                                          "브라우저 장면 로드 중 (#%d)…" tb.id)
                                     ~en:
                                       (Printf.sprintf
                                          "Fetching browser scene (#%d)…" tb.id))
                                  m
                              , [
                                  Cmd.Http_post
                                    {
                                      epoch = m.epoch;
                                      req =
                                        Cmd.Post_browser_scene
                                          {
                                            client_id = cl.client_id;
                                            tab_id = tb.id;
                                            view = `Content;
                                          };
                                    };
                                ] )
                          | Some _, None | None, (Some _ | None) -> (m, []))
                    else if not m.runtime.addon_catalog_mode then
                      match Rbac.decide m.auth_session Rbac.Workspace_write with
                      | Rbac.Denied reason ->
                          ( Model.with_toast ~now ~level:Model.Toast_warning
                              (Rbac.deny_reason_say reason) m
                          , [] )
                      | Rbac.Allowed -> (
                          match
                            Runtime_store.selected_addon_instance m.runtime
                          with
                          | Some inst ->
                              ( Model.with_toast ~now ~level:Model.Toast_info
                                  (Say.make
                                     ~ko:
                                       ("애드온 관측 트리거 중: "
                                        ^ inst.instance_id)
                                     ~en:
                                       ("Triggering addon observe: "
                                        ^ inst.instance_id))
                                  m
                              , [
                                  Cmd.Http_post
                                    {
                                      epoch = m.epoch;
                                      req =
                                        Cmd.Post_lane_addon_observe
                                          { instance_id = inst.instance_id };
                                    };
                                ] )
                          | None -> (m, []))
                    else (m, []))
                | Some "D"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_addons_browser
                       && (not m.runtime.addon_catalog_mode)
                       && m.nav.pane_index = 0 -> (
                    match Rbac.decide m.auth_session Rbac.Workspace_read with
                    | Rbac.Denied reason ->
                        (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                    | Rbac.Allowed ->
                    let instance_id =
                      Option.map
                        (fun (inst : Wire_runtime.addon_instance) ->
                          inst.instance_id)
                        (Runtime_store.selected_addon_instance m.runtime)
                    in
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"애드온 슬라이스 조회 중…"
                           ~en:"Fetching addon slice…")
                        m
                    , [
                        Cmd.Http_get
                          {
                            epoch = m.epoch;
                            req =
                              Cmd.Get_lane_addon_slice
                                { run_id = None; instance_id; lane_id = None };
                          };
                      ] ))
                | Some "W"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_addons_browser
                       && m.nav.pane_index = 1 -> (
                    match Rbac.decide m.auth_session Rbac.Workspace_read with
                    | Rbac.Denied reason ->
                        (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                    | Rbac.Allowed ->
                    match
                      ( Runtime_store.selected_browser_client m.runtime
                      , Runtime_store.selected_browser_tab m.runtime )
                    with
                    | Some cl, Some tb ->
                        ( Model.with_toast ~now ~level:Model.Toast_info
                            (Say.make
                               ~ko:
                                 (Printf.sprintf
                                    "브라우저 스크린샷 캡처 중 (#%d)…" tb.id)
                               ~en:
                                 (Printf.sprintf
                                    "Capturing browser screenshot (#%d)…" tb.id))
                            m
                        , [
                            Cmd.Http_post
                              {
                                epoch = m.epoch;
                                req =
                                  Cmd.Post_browser_screenshot
                                    { client_id = cl.client_id; tab_id = tb.id };
                              };
                          ] )
                    | Some _, None | None, (Some _ | None) -> (m, []))
                | Some "R"
                  when Nav.equal_runtime_tab m.runtime.active_tab
                         Nav.Runtime_tools_usage
                       && Runtime_store.equal_tools_subview
                            m.runtime.tools_subview
                            Runtime_store.Tools_keeper_skills -> (
                    match Rbac.decide m.auth_session Rbac.Admin_only with
                    | Rbac.Denied reason ->
                        (Model.with_toast ~now ~level:Model.Toast_warning (Rbac.deny_reason_say reason) m, [])
                    | Rbac.Allowed ->
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"스킬 카탈로그 새로고침 중…"
                           ~en:"Refreshing skill catalog…")
                        m
                    , [
                        Cmd.Http_post
                          { epoch = m.epoch; req = Cmd.Post_skills_refresh };
                      ] ))
                | Some _ -> (m, [])
                | None -> (
                    match Update_key_text.key_char_opt norm.key with
                    | Some "m"
                      when norm.mods.alt && (not norm.mods.ctrl)
                           && Nav.equal_runtime_tab m.runtime.active_tab
                                Nav.Runtime_tools_usage
                           && Runtime_store.equal_tools_subview
                                m.runtime.tools_subview
                                Runtime_store.Tools_prompts_presets
                           && (match m.runtime.pp_section with
                              | Runtime_store.Sec_prompts
                              | Runtime_store.Sec_params ->
                                  true
                              | Runtime_store.Sec_presets
                              | Runtime_store.Sec_async_requests ->
                                  false) ->
                        ( {
                            m with
                            runtime =
                              Runtime_store.toggle_pp_customized_only m.runtime;
                          }
                        , [] )
                    | Some _ | None -> (m, [])))
            | Nav.Keepers -> (
                match printable_char with
                | Some "*" -> Update_action_steps.open_wardrobe_gift_windows m
                | Some "A"
                  when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                       && Option.is_some (Model.selected_keeper_name m)
                       && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                            Nav.Keeper_memory ->
                    Update_actions.execute_action ~now m
                      Keymap.Open_memory_recovery
                | Some "E"
                  when (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
                       && Option.is_some (Model.selected_keeper_name m)
                       && Nav.equal_keeper_tab m.fleet.keeper_dive_tab
                            Nav.Keeper_memory ->
                    Update_actions.execute_action ~now m
                      Keymap.Open_personal_memory
                | Some "%" -> Update_action_steps.toggle_shop_receipts m
                | Some _ | None -> (m, []))
            | Nav.Knowledge -> (
                match printable_char with
                | Some "A"
                  when Nav.equal_knowledge_tab m.knowledge.active_tab
                         Nav.Knowledge_memory ->
                    Update_actions.execute_action ~now m
                      Keymap.Open_memory_recovery
                | Some _ | None -> (m, []))
            | Nav.Work -> (
                match printable_char with
                | Some "C"
                  when Nav.equal_work_tab m.work.active_tab Nav.Work_inbox
                       && Work_store.equal_inbox_subview m.work.inbox_subview
                            Work_store.Inbox_queue -> (
                    match
                      Attention.current_filtered_item ~query:m.work.filter_query
                        m.attention
                    with
                    | Some (entry : Attention.entry) -> (
                        match entry.payload with
                        | Attention.Payload_ask ask ->
                            Update_nav.jump_to_keeper ~preserve_return:true
                              ~tab:Nav.Keeper_chat m ask.keeper
                        | Attention.Payload_tool_approval ta ->
                            Update_nav.jump_to_keeper ~preserve_return:true
                              ~tab:Nav.Keeper_chat m ta.keeper
                        | Attention.Payload_gate g ->
                            if not (String.equal (String.trim g.keeper) "") then
                              Update_nav.jump_to_keeper ~preserve_return:true
                                ~tab:Nav.Keeper_chat m g.keeper
                            else (m, [])
                        | Attention.Payload_goal_confirmation _ -> (m, []))
                    | None -> (m, []))
                | Some _ | None -> (m, []))
            | Nav.Infra | Nav.Pulse -> (m, [])))

(* [Keymap.dispatch] does not see the screen. A bare [R] is bound to the
   wardrobe request, which does nothing without a wardrobe. Left alone, it
   would end the key there and the [R] of the Runtime skills and lanes, in
   [dispatch_contextual_hotkey], would never run. *)
let dispatch_keymap_on_screen (m : Model.t) norm =
  match Keymap.dispatch ~scope_chain:(Model.focus_scope_chain m) norm with
  | Some act
    when Keymap.equal_action act Keymap.Draft_wardrobe_request
         && Option.is_none (Update_action_reads.active_wardrobe_target m) ->
      None
  | (Some _ | None) as dispatched -> dispatched
