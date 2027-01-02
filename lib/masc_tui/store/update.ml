open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let execute_action = Update_actions.execute_action
let execute_slash = Update_slash.execute
let fetches_for_current_view = View_fetches.fetches_for_current_view

let has_explicit_sync_streams cmds =
  List.exists
    (function
      | Cmd.Sync_streams _ -> true
      | Cmd.Http_get _
      | Cmd.Http_post _
      | Cmd.Http_put _
      | Cmd.Http_delete _
      | Cmd.Http_post_stream _
      | Cmd.Open_keeper_gift_windows _
      | Cmd.Set_bearer_token _
      | Cmd.Reset_bearer_token_to_default
      | Cmd.Update_workspace_guard _
      | Cmd.Voice_cmd _
      | Cmd.Copy_clipboard _
      | Cmd.Render_memory_diagram _
      | Cmd.Cancel_memory_diagram
      | Cmd.Hang_up_models
      | Cmd.Fetch_artifact_and_copy _
      | Cmd.Export_artifact _
      | Cmd.Upload_attachment_file _
      | Cmd.Paste_clipboard_image _
      | Cmd.Fetch_inspector_image _
      | Cmd.Export_attachment _
      | Cmd.Play_media _
      | Cmd.Stop_media_playback
      | Cmd.Open_memory_postcard _
      | Cmd.Open_external_url _
      | Cmd.Open_editor_escape_hatch _
      | Cmd.Open_terminal_program _
      | Cmd.Start_local_server
      | Cmd.Restart_tui
      | Cmd.Quit _ ->
          false)
    cmds

let reconcile_streams ~(before : Model.t) ~(after : Model.t) cmds =
  let old_plan = Subscriptions.plan before in
  let new_plan = Subscriptions.plan after in
  let both_empty =
    match old_plan, new_plan with
    | [], [] -> true
    | [], _ :: _ | _ :: _, [] | _ :: _, _ :: _ -> false
  in
  if
    has_explicit_sync_streams cmds
    || both_empty
    || (Epoch.equal before.epoch after.epoch
       && Subscriptions.equal_plan old_plan new_plan)
  then cmds
  else cmds @ [ Cmd.Sync_streams { epoch = after.epoch; streams = new_plan } ]

let reconcile_memory_diagram ~(before : Model.t) ~(after : Model.t) cmds =
  match before.knowledge.memory_diagram, after.knowledge.memory_diagram with
  | Some _, None -> cmds @ [ Cmd.Cancel_memory_diagram ]
  | (Some _ | None), Some _ | None, None -> cmds

let connector_picker_selection (m : Model.t) =
  if not (Option.equal Nav.equal_overlay m.nav.overlay
            (Some (Nav.Inline_action Nav.Connector_form))) then None
  else
    Option.bind m.inline_modal (fun modal ->
        let connector = Modal_form.modal_field_value ~key:"connector" modal in
        let known =
          Observed.to_option m.runtime.connectors
          |> Option.fold ~none:false ~some:(List.exists (fun (row : Wire_connectors.connector_row) ->
                 String.equal row.connector_id connector
                 && Runtime_connectors_store.keeps_binding_rows row))
        in
        if known then
          Option.map (fun scope -> connector, scope) (Modal_form.connector_form_names_scope modal)
        else None)

let reconcile_connector_picker ~(before : Model.t) ~(after : Model.t) cmds =
  if before.inline_modal == after.inline_modal
     && before.runtime.connectors == after.runtime.connectors then cmds
  else
    match connector_picker_selection after with
    | Some (connector, scope) as selection
      when selection <> connector_picker_selection before ->
        (match Runtime_connectors_store.connector_name_page ~connector_id:connector ~scope after.runtime with
        | Observed.Value { freshness = Observed.Fresh; _ }
          when scope <> Wire_connectors.Server_names -> cmds
        | Observed.Loading read
        | Observed.Value { reading = Observed.Reading read; _ }
          when Epoch.equal read.epoch after.epoch -> cmds
        | Observed.Value
            { freshness = (Observed.Fresh | Observed.Stale);
              reading = (Observed.Idle | Observed.Reading _ | Observed.Read_failed _); _ }
        | Observed.Loading _ | Observed.Absent | Observed.Failed _ | Observed.Unreported ->
            let already_requested =
              (function
                | Cmd.Http_get { req = Cmd.Get_connector_names requested; _ } ->
                    String.equal connector requested.connector
                    && scope = requested.scope
                | _ -> false) [@warning "-4"]
            in
            if List.exists already_requested cmds then cmds
            else cmds @ [ Cmd.Http_get { epoch = after.epoch;
                                         req = Cmd.Get_connector_names { connector; scope } } ])
    | Some _ | None -> cmds

let apply_resize ~now (m : Model.t) ~cols ~rows =
  let viewport = { Model.cols = max 0 cols; rows = max 0 rows } in
  let breakpoint = Model.classify_viewport viewport in
  let next0 = { m with viewport; breakpoint } in
  (* When shrinking across the docking threshold while the sidebar was not
     focused, drop an explicit docked-open pin so an unfocused floating drawer
     cannot cover the narrowed body. *)
  let was_docked = Sidebar_layout.sidebar_docked m in
  let is_docked = Sidebar_layout.sidebar_docked next0 in
  let sidebar_open =
    if was_docked && (not is_docked) && not m.nav.sidebar_focused then
      match next0.nav.sidebar_open with
      | Some true -> None
      | (Some false | None) as v -> v
    else next0.nav.sidebar_open
  in
  let next1 = { next0 with nav = { next0.nav with sidebar_open } } in
  (* Clear sidebar focus if shrinking hid the sidebar so keyboard focus can
     never remain trapped on an invisible surface. *)
  let sidebar_focused =
    if Sidebar_layout.sidebar_visible next1 then next1.nav.sidebar_focused else false
  in
  let next2 = { next1 with nav = { next1.nav with sidebar_focused } } in
  (* Clamp pane_index to the resized layout's focusable pane count so focus can
     never linger on a pane that collapsed away. *)
  let max_pane = max 0 (Pane_layout.focusable_pane_count next2 - 1) in
  let pane_index = max 0 (min max_pane next2.nav.pane_index) in
  (* Entering Micro (<80x24) or too-small (<40x12) locks text surfaces so hidden
     Composer/Filter/Settings edits cannot silently absorb keystrokes. *)
  let micro_locked =
    Model.is_too_small_viewport next2.viewport
    || Model.equal_breakpoint next2.breakpoint Model.Micro
  in
  let overlay_hidden_locked =
    Model.is_too_small_viewport next2.viewport
    || (Model.equal_breakpoint next2.breakpoint Model.Micro
        && Option.is_none next2.nav.overlay)
  in
  let drafts =
    if micro_locked && Drafts.is_focused next2.drafts then
      Drafts.set_focus false next2.drafts
    else next2.drafts
  in
  let filter_focused =
    if overlay_hidden_locked then false else next2.nav.filter_focused
  in
  let config =
    let cfg0 =
      if overlay_hidden_locked && Config_store.is_editing_field next2.config then
        Config_store.cancel_edit_field next2.config
      else next2.config
    in
    if not (Config_store.is_two_pane_width ~cols:next2.viewport.cols) then
      Config_store.set_pane Config_store.Pane_inspector cfg0
    else cfg0
  in
  let account =
    if overlay_hidden_locked && next2.account.token_editor.active then
      Account_store.close_token_editor next2.account
    else next2.account
  in
  let overlay =
    if not micro_locked then
      match next2.nav.overlay with
      | Some (Nav.System_gate Nav.Micro_viewport) -> None
      | Some
          ( Nav.System_gate (Nav.Auth_gate | Nav.Server_offline | Nav.Media_viewer)
          | Nav.Palette
          | Nav.Account
          | Nav.Settings _
          | Nav.Incidents
          | Nav.Queue_context _
          | Nav.Inline_action _
          | Nav.Ask_answer
          | Nav.Help )
      | None ->
          next2.nav.overlay
    else next2.nav.overlay
  in
  let next =
    let next =
      {
        next2 with
        drafts;
        config;
        account;
        nav = { next2.nav with overlay; pane_index; filter_focused };
      }
    in
    if micro_locked then
      let next = Armed_actions.disarm_keeper_stop next in
      {
        next with
        account = Account_store.disarm_clear_token next.account;
        personal_keepers =
          Personal_keepers_store.disarm_delete next.personal_keepers;
      }
    else next
  in
  (* Preserve active user overlays/modals across resize while defensively
     clearing any explicit [Micro_viewport] gate once enlarged >= 80x24. *)
  match
    Memory_diagram.active_diagram next,
    Memory_diagram.active_memory_scope_rect next
  with
  | Some d, Some (_, content_rect) ->
      let prev_w =
        Option.map
          (fun (_, (r : Rect.t)) -> r.w)
          (Memory_diagram.active_memory_scope_rect m)
      in
      if
        (not (Option.equal Int.equal prev_w (Some content_rect.w)))
        && not (Memory_diagram.can_render_png_in_rect ~content_rect d)
      then Memory_diagram_open.refresh_open_memory_diagram ~now next
      else (next, [])
  | (Some _ | None), (Some _ | None) -> (next, [])

(* A mismatch suspends streams until this probe finishes. There is no
   automatic follow-up for a failed health request outside server startup. *)
let after_failed_probe ~now (m : Model.t) =
  match m.server_identity.mismatch_state with
  | Model.Mismatch_none when Option.is_none m.held_verification_reason
                             || Rbac.is_authenticated m.auth_session -> m
  | Model.Mismatch_none | Model.Mismatch_recovering | Model.Mismatch_halted ->
      let server_identity =
        { m.server_identity with mismatch_state = Model.Mismatch_halted }
      in
      { m with server_identity }
      |> Model.with_toast ~now ~level:Model.Toast_warning
           (Say.make ~ko:"작업공간 재연결에 실패했습니다. r 키로 다시 연결하세요."
              ~en:"Workspace reconnect failed. Press r to retry.")

let apply_server_health ~now (m : Model.t)
    (result : (Wire_common.server_health, Msg.startup_probe_error) result) =
  match result with
  | Ok health ->
      let m = Update_session.forget_local_start m |> Update_session.suspend_verification_reason in
      let workspace =
        match health.scope with
        | Wire_common.Public_health -> None
        | Wire_common.Full_health ws -> Some ws
      in
      let instance_id, workspace_sha256 =
        match workspace with
        | Some ws -> (ws.instance_id, ws.workspace_sha256)
        | None -> (None, None)
      in
      let server_identity =
        {
          m.server_identity with
          health = Some health;
          workspace;
          mismatch_state = Model.Mismatch_none;
          start_failure = None;
        }
      in
      let freshness = { m.freshness with server_offline = false } in
      let overlay =
        match m.nav.overlay with
        | Some (Nav.System_gate Nav.Server_offline) -> None
        | Some
            ( Nav.System_gate
                (Nav.Auth_gate | Nav.Micro_viewport | Nav.Media_viewer)
            | Nav.Palette
            | Nav.Account
            | Nav.Settings _
            | Nav.Incidents
            | Nav.Queue_context _
            | Nav.Inline_action _
            | Nav.Ask_answer
            | Nav.Help )
        | None ->
            m.nav.overlay
      in
      let auth_session =
        Rbac.Probing_identity { auth_methods = health.auth_methods }
      in
      let auth_probe_req = Cmd.Get_auth_whoami in
      let next =
        {
          m with
          server_identity;
          freshness;
          auth_session;
          last_auth_recheck_mono = None;
          nav = { m.nav with overlay };
        }
        |> Update_session.mark_starting_check_in_flight
        |> Option.fold ~none:Fun.id ~some:Update_models.in_workspace workspace
      in
      let guard_cmd =
        Cmd.Update_workspace_guard { instance_id; workspace_sha256 }
      in
      let sync_cmd =
        Cmd.Sync_streams { epoch = next.epoch; streams = [] }
      in
      let probe_cmd = Cmd.Http_get { epoch = next.epoch; req = auth_probe_req } in
      (next, [ guard_cmd; sync_cmd; probe_cmd ])
  | Error { error = Msg.Workspace_mismatch { expected_instance; observed_instance; message; _ }; _ } ->
      Update_incident.handle_workspace_mismatch ~now ~expected:expected_instance
        ~observed:observed_instance ~message m
  | Error { error = Msg.Transport Health.Connect_refused as err; _ } ->
      (* A server that said it was starting is gone. The one this TUI starts
         refuses until it listens. *)
      let m =
        if m.freshness.server_offline then m else { m with server_starting = None }
      in
      let freshness = { m.freshness with server_offline = true } in
      let nav =
        {
          m.nav with
          overlay = Some (Nav.System_gate Nav.Server_offline);
          filter_focused = false;
        }
      in
      let m1, _ =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"서버 헬스 확인" ~en:"Server health check")
          err { m with freshness; nav; inline_modal = None; ask_modal = None }
      in
      if not m1.server_identity.autostart_attempted then
        Update_session.start_local_server m1
      else (m1, [])
  | Error { error = Msg.Http_error { status = (401 | 403); _ } as err; _ } ->
      let detail = Msg.http_error_detail err in
      let context = Say.make ~ko:"서버 헬스 확인" ~en:"Server health check" in
      let summary =
        Say.concat ~sep:": " [ context; Msg.http_error_summary err ]
      in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
          ~source:Health.Source_client_http ~summary ~detail
          ~status:Health.Resolved m.incidents
      in
      let next_session =
        Rbac.Auth_unavailable { reason = detail }
      in
      Update_session.apply_auth_session_transition ~now ~next_session
        { m with incidents }
  | Error
      ({ error =
           ( Msg.Transport
               ( Health.Timeout
               | Health.Timeout_detail _
               | Health.Http_status _
               | Health.Stream_eof
               | Health.Protocol_error _
               | Health.Other_io _ )
           | Msg.Http_error _
           | Msg.Decode_error _ ) as err
       ; _
       } as failure) ->
      (match Update_session.recover_server_starting ~now failure m with
       | Some recovery -> recovery
       | None ->
           let recorded, cmds =
             Update_incident.record_http_incident ~now ~source:Health.Source_client_http
               ~context:(Say.make ~ko:"서버 헬스 확인" ~en:"Server health check") err m
           in
           (match m.server_starting with
            | None when not (Msg.is_authorization_zone_uncertain err) -> (after_failed_probe ~now recorded, cmds)
            | None | Some _ ->
                let next_session =
                  Rbac.Auth_unavailable { reason = Msg.http_error_detail err }
                in
                let next, transition_cmds =
                  Update_session.apply_auth_session_transition ~now ~next_session recorded
                in
                (next, cmds @ transition_cmds)))

let sends_on_stop (m : Model.t) =
  match Observed.to_option m.config.preferences with
  | Some { Wire_config.send_on_stop = Some true; _ } -> true
  | Some _ | None -> false

(* Enter on [keeper]'s draft. Another Keeper's chat on screen stays there and
   keeps its place and its open menu. *)
let submit_draft_of ~now ~keeper (m : Model.t) =
  match m.drafts.active_keeper with
  | Some shown when not (String.equal shown keeper) ->
      let sent, cmds =
        execute_action ~now
          { m with drafts = Drafts.set_active_keeper keeper m.drafts }
          Keymap.Submit_followup
      in
      ( {
          sent with
          drafts =
            {
              (Drafts.set_active_keeper shown sent.drafts) with
              popup_choice = m.drafts.popup_choice;
              popup_dismissed = m.drafts.popup_dismissed;
            };
          fleet =
            { sent.fleet with chat_scroll_offset = m.fleet.chat_scroll_offset };
        }
      , cmds )
  | Some _ | None -> execute_action ~now m Keymap.Submit_followup

let apply_voice_event ~now (m : Model.t) = function
  (* Reported before the runner took a cancel, so about a recording that is
     over. A key is applied ahead of the events that already wait, and a new
     recording can be on screen by now. *)
  | ( Msg.Voice_started | Msg.Voice_level _ | Msg.Voice_transcribing
    | Msg.Voice_transcript _ | Msg.Voice_failed _ )
    when m.drafts.voice_cancels_unanswered > 0 ->
      (m, [])
  | Msg.Voice_started ->
      ({ m with drafts = Drafts.voice_start_recording ~now m.drafts }, [])
  | Msg.Voice_level lvl ->
      ({ m with drafts = Drafts.voice_push_level lvl m.drafts }, [])
  | Msg.Voice_transcribing ->
      ({ m with drafts = Drafts.voice_set_transcribing m.drafts }, [])
  | Msg.Voice_idle ->
      ({ m with drafts = Drafts.voice_cancel_answered m.drafts }, [])
  | Msg.Voice_transcript text -> (
      match m.drafts.voice_target_keeper with
      | Some keeper
        when sends_on_stop m && not (String.equal (String.trim text) "") ->
          submit_draft_of ~now ~keeper
            { m with drafts = Drafts.voice_apply_transcript text m.drafts }
      | Some _ | None ->
          let keeper = Drafts.voice_target m.drafts in
          let into_composer =
            String.equal keeper (Drafts.target_keeper_key m.drafts)
          in
          let can_focus_composer =
            into_composer
            && Option.is_none m.nav.overlay
            && (not m.nav.filter_focused)
            && (not (Sidebar_layout.sidebar_has_focus m))
            && (not (Pane_focus.is_keeper_config_active m && Config_store.is_editing_field m.config))
            && (not (Pane_focus.personal_memory_confirming m))
            && (not (Pane_focus.models_types_text m))
            && (not (Model.is_too_small_viewport m.viewport))
            && not (Model.equal_breakpoint m.breakpoint Model.Micro)
          in
          let drafts =
            let d0 = Drafts.voice_apply_transcript text m.drafts in
            if can_focus_composer then Drafts.set_focus true d0 else d0
          in
          let next =
            if can_focus_composer || String.equal (String.trim text) "" then
              { m with drafts }
            else
              let notice =
                if into_composer then
                  Say.make ~ko:"음성 입력이 컴포저 초안에 추가됨"
                    ~en:"Voice transcript appended to composer draft"
                else
                  Say.make
                    ~ko:(Printf.sprintf "음성 입력이 %s 초안에 추가됨" keeper)
                    ~en:
                      (Printf.sprintf "Voice transcript appended to %s's draft"
                         keeper)
              in
              Model.with_toast ~now ~level:Model.Toast_info notice
                { m with drafts }
          in
          (next, []))
  | Msg.Voice_capabilities caps ->
      ({ m with drafts = Drafts.set_voice_capabilities caps m.drafts }, [])
  | Msg.Voice_failed reason ->
      let drafts = Drafts.voice_set_error reason m.drafts in
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
          ~source:Health.Source_client_http
          ~summary:(Say.make ~ko:"음성 입력 오류" ~en:"Voice input error")
          ~detail:reason ~status:Health.Resolved m.incidents
      in
      let next =
        { m with drafts; incidents }
        |> Model.with_toast ~now ~level:Model.Toast_warning
             (Say.make ~ko:("음성 오류: " ^ reason) ~en:("Voice error: " ^ reason))
      in
      (next, [])

let step_raw ~now (m : Model.t) = function
  | Msg.Boot ->
      ( { m with auth_session = Rbac.Probing_health; last_auth_recheck_mono = None }
      , [
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_health };
          Cmd.Voice_cmd Cmd.Probe_capabilities;
        ] )
  | (Msg.Paste_text _ | Msg.Mouse_event _)
    when Option.is_some m.held_verification_reason && Option.is_none m.nav.overlay ->
      m, []
  | Msg.Key_event ev ->
      Update_key.apply_key_event ~now (Mouse_selection.clear_mouse_selection m) ev
  | Msg.Paste_text text ->
      Update_paste.apply_paste ~now (Mouse_selection.clear_mouse_selection m) text
  | Msg.Mouse_event ev -> Update_mouse.apply_mouse ~now m ev
  | Msg.Terminal_focus focused ->
      if Bool.equal m.terminal_focused focused then (m, [])
      else ({ m with terminal_focused = focused }, [])
  | Msg.Resize { cols; rows } ->
      apply_resize ~now (Mouse_selection.clear_mouse_selection m) ~cols ~rows
  | Msg.Tick { wall_unix } ->
      (* Zero idle HTTP polling: ticks only record wall time, expire toasts,
         update voice recording elapsed seconds, read a pending Keeper
         OAuth login whose deadline (consent window end or retry) passed, and
         look again at a server that said it is starting. *)
      let wall_advanced =
        Float.is_finite wall_unix && wall_unix > m.freshness.last_wall_unix
      in
      let freshness, fleet =
        if wall_advanced then
          ( { m.freshness with last_wall_unix = wall_unix }
          , Fleet_roster.set_wall_unix wall_unix m.fleet )
        else (m.freshness, m.fleet)
      in
      let drafts = Drafts.voice_tick_elapsed ~now m.drafts in
      let m_quit_checked =
        if Armed_actions.quit_is_armed ~now m then m
        else Armed_actions.disarm_quit m
      in
      let m_stop_checked =
        if Armed_actions.keeper_stop_is_armed ~now m_quit_checked then
          m_quit_checked
        else Armed_actions.disarm_keeper_stop m_quit_checked
      in
      let next0 =
        let m' =
          { m_stop_checked with freshness; fleet; drafts }
          |> Model.expire_toast ~now
        in
        if wall_advanced then Pulse_scorecard.sync_effective_scorecard m' else m'
      in
      let keeper_context, due_oauth =
        Keeper_context_store.take_due_oauth_reads ~now next0.keeper_context
      in
      let next1, starting_cmds =
        Update_session.retry_server_starting ~now { next0 with keeper_context }
      in
      let next1, models_cmds = Update_models.wake next1 in
      let next1, global_search_cmds =
        let palette_commands_open =
          Option.equal Nav.equal_overlay next1.nav.overlay (Some Nav.Palette)
          && Model.equal_palette_mode next1.palette.mode Model.Palette_commands
        in
        if not palette_commands_open then
          if Option.is_some next1.global_search.pending then
            ( { next1 with global_search = Global_search_store.reset next1.global_search }
            , [] )
          else (next1, [])
        else
          let allowed = Rbac.is_allowed next1.auth_session Rbac.Workspace_read in
          let global_search, due =
            Global_search_store.take_due_search ~now ~allowed next1.global_search
          in
          let next2 =
            if global_search == next1.global_search then next1
            else { next1 with global_search }
          in
          match due with
          | None -> (next2, [])
          | Some (scope, query, generation) ->
              ( next2
              , [
                  Cmd.Http_get
                    {
                      epoch = next2.epoch;
                      req =
                        Cmd.Get_global_search
                          {
                            scope;
                            query;
                            limit_per_bucket =
                              Global_search_store.default_limit_per_bucket;
                            generation;
                          };
                    };
                ] )
      in
      ( next1,
        starting_cmds @ models_cmds @ global_search_cmds
        @ Rbac_policy.filter_cmds next0.auth_session
          (List.map
             (fun (keeper, provider, attempt_id) ->
               Cmd.Http_get
                 {
                   epoch = next0.epoch;
                   req = Cmd.Get_oauth_attempt_status { keeper; provider; attempt_id };
                 })
             due_oauth) )
  | Msg.Server_health_result { epoch; result } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else apply_server_health ~now m result
  | Msg.Server_start_result (Ok ()) ->
      let next_epoch = Epoch.next m.epoch in
      let next =
        {
          m with
          epoch = next_epoch;
          auth_session = Rbac.Probing_health;
          last_auth_recheck_mono = None;
          server_starting = None;
          infra = Infra_store.forget_log_cursor m.infra;
        }
      in
      (next, [ Cmd.Http_get { epoch = next_epoch; req = Cmd.Get_health } ])
  | Msg.Server_start_result (Error reason) ->
      let incidents, _ =
        Incidents.push ~occurred_at_unix:m.freshness.last_wall_unix
          ~source:Health.Source_client_http
          ~summary:(Say.make ~ko:"로컬 서버 자동 시작 실패" ~en:"Local server start failed")
          ~detail:reason ~status:Health.Resolved m.incidents
      in
      let server_identity =
        { m.server_identity with start_failure = Some reason }
      in
      let next =
        { m with incidents; server_identity }
        |> Update_session.forget_local_start
        |> Model.with_toast ~now ~level:Model.Toast_error
             (Say.make ~ko:("서버 시작 실패: " ^ reason) ~en:("Server start failed: " ^ reason))
      in
      (next, [])
  | Msg.Http_reply { epoch; reply } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else Update_http.apply_http_reply ~now m reply
  | Msg.Sse_event { epoch; event } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else Update_sse.apply_sse_event ~now m event
  | Msg.Sse_freshness { epoch; stream; freshness } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else Update_sse.apply_sse_freshness ~now ~stream ~freshness m
  | Msg.Chat_stream_chunk { epoch; keeper; request_id; is_btw; position; chunk } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        Update_sse.apply_chat_stream_chunk ~now ~keeper ~request_id ~is_btw
          ?position ~chunk m
  | Msg.Chat_stream_decode_warning { epoch; keeper; request_id; reason } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        Update_sse.apply_chat_stream_decode_warning ~keeper ~request_id
          ~reason m
  | Msg.Chat_stream_done { epoch; keeper; request_id; is_btw; result } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        Update_sse.apply_chat_stream_done ~now ~keeper ~request_id ~is_btw
          ~result m
  | Msg.Memory_diagram_progressed { epoch; request_id; phase } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        let knowledge =
          Knowledge_memory_store.apply_memory_diagram_progress ~request_id phase
            m.knowledge
        in
        ({ m with knowledge }, [])
  | Msg.Memory_diagram_rendered
      { epoch; request_id; keeper; event_identity; kind; mode; result } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        let knowledge =
          Knowledge_memory_store.apply_memory_diagram_result
            ~request_id ~keeper ~event_identity ~kind ~mode result m.knowledge
        in
        ({ m with knowledge }, [])
  | Msg.Voice_event ev -> apply_voice_event ~now m ev
  | Msg.Stream_gap dropped -> Update_sse.apply_stream_gap ~now dropped m
  | Msg.Github_login_chunk { epoch; keeper; text } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        let prev_url =
          (Keeper_context_store.get_keeper ~keeper m.keeper_context)
            .github_login
            .device_url
        in
        let keeper_context =
          Keeper_context_store.append_github_login_output ~keeper ~line:text
            m.keeper_context
        in
        let next_login =
          (Keeper_context_store.get_keeper ~keeper keeper_context).github_login
        in
        let m1 = { m with keeper_context } in
        (match (prev_url, next_login.device_url) with
        | None, Some url ->
            let toast =
              match next_login.device_code with
              | Some code ->
                  Say.make
                    ~ko:("GitHub 브라우저 인증 열기 (코드: " ^ code ^ ")")
                    ~en:("Opening GitHub device auth (code: " ^ code ^ ")")
              | None ->
                  Say.make ~ko:"GitHub 브라우저 인증 여는 중"
                    ~en:"Opening GitHub device auth in browser"
            in
            ( Model.with_toast ~now ~level:Model.Toast_info toast m1
            , [ Cmd.Open_external_url url ] )
        | Some _, (Some _ | None) | None, None -> (m1, []))
  | Msg.Github_login_done { epoch; keeper; observation; error } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        let kc0 =
          Keeper_context_store.finish_github_login ~keeper ~error
            m.keeper_context
        in
        let keeper_context =
          match observation with
          | Some obs ->
              Keeper_context_store.apply_github_identity ~observed_at:now
                ~keeper obs kc0
          | None -> kc0
        in
        let m1 = { m with keeper_context } in
        let next =
          match error with
          | Some err ->
              Model.with_toast ~now ~level:Model.Toast_warning
                (Say.make ~ko:("GitHub 로그인 실패: " ^ err)
                   ~en:("GitHub login failed: " ^ err))
                m1
          | None ->
              Model.with_toast ~now ~level:Model.Toast_success
                (Say.make ~ko:"GitHub 로그인 완료" ~en:"GitHub login complete")
                m1
        in
        ( next
        , [
            Cmd.Http_get
              { epoch = m.epoch; req = Cmd.Get_github_identity { keeper } };
          ] )
  | Msg.Setup_login_output { epoch; attempt; text; auth_url; device_code } ->
      if
        not
          (Epoch.is_current ~current:m.epoch ~reply:epoch
          && Runtime_accounts_store.is_current_setup_login_attempt ~attempt m.runtime)
      then (m, [])
      else
        let runtime =
          Runtime_accounts_store.apply_setup_login_output ~text ~auth_url ~device_code m.runtime
        in
        ({ m with runtime }, [])
  | Msg.Setup_login_input_ready { epoch; attempt; login_id } ->
      if Epoch.is_current ~current:m.epoch ~reply:epoch
         && Runtime_accounts_store.is_current_setup_login_attempt ~attempt m.runtime
      then
        (match login_id with
         | Some login_id -> Update_http_account.input_delivered ~login_id m, []
         | None -> m, [])
      else m, []
  | Msg.Models_told { epoch; attempt; news } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else Update_models.told ~now ~attempt news m
  | Msg.Attachment_uploaded { epoch; target; filename; result } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        let accepted, m =
          match target with
          | Cmd.Upload_for_keeper keeper ->
              let drafts = Drafts.dec_uploading ~keeper m.drafts in
              let drafts = match result with
                | Ok attachment -> Drafts.add_attachment ~keeper attachment drafts
                | Error _ -> drafts
              in
              true, { m with drafts }
          | Cmd.Upload_for_board { upload_id } ->
              (match m.inline_modal with
               | Some modal when Nav.equal_inline_action_kind modal.kind Nav.Board_new_post ->
                   let finish attachments keep =
                     match Drafts.finish_board_upload ~upload_id result attachments with
                     | Some files ->
                         let board_draft = keep files in
                         true, { m with inline_modal = Some { modal with board_draft } }
                     | None -> false, m
                   in
                   (match modal.board_draft with
                    | Model.Workspace_post files -> finish files (fun f -> Model.Workspace_post f)
                    | Model.Attachment_conflict files ->
                        finish files (fun f -> Model.Attachment_conflict f)
                    | Model.Direct_draft | Model.Direct_review _ -> false, m)
               | Some _ | None -> false, m)
          | Cmd.Upload_for_discord_reply { upload_id } ->
              Discord_reply_draft.finish_discord_reply_upload ~upload_id result m
        in
        if not accepted then (m, [])
        else
          let level, notice = match result with
            | Ok attachment ->
                let chip = Wire_attachment.format_chip attachment in
                Model.Toast_success, Say.make
                  ~ko:(Printf.sprintf "첨부 완료 %s" chip)
                  ~en:(Printf.sprintf "Attached %s" chip)
            | Error reason ->
                let label = match filename with
                  | Some name when not (String.equal (String.trim name) "") -> String.trim name
                  | Some _ | None -> "attachment"
                in
                Model.Toast_warning, Say.make
                  ~ko:(Printf.sprintf "첨부 실패 (%s): %s" label reason)
                  ~en:(Printf.sprintf "Attach failed (%s): %s" label reason)
          in
          (Model.with_toast ~now ~level notice m, [])
  | Msg.Inspector_image_fetched { epoch; url; result } ->
      if not (Epoch.is_current ~current:m.epoch ~reply:epoch) then (m, [])
      else
        (match m.image_inspector with
        | None -> (m, [])
        | Some st -> (
            match Image_inspector_model.current_inspected_image st with
            | Some img when String.equal img.media_path url ->
                let fetched =
                  match result with
                  | Ok (png_bytes, dims, decoded_opt) ->
                      let resolved_dims =
                        match dims with
                        | Some d -> Some d
                        | None -> (
                            match img.width, img.height with
                            | Some w, Some h when w > 0 && h > 0 -> Some (w, h)
                            | _ -> None)
                      in
                      let decoded_rgba =
                        match decoded_opt with
                        | Some decoded -> decoded
                        | None -> Masc_tui_term.Png_decode.decode_rgba png_bytes
                      in
                      Observed.settle
                        (Observed.answer ~observed_at:now
                           {
                             Model.url;
                             png_bytes;
                             dims = resolved_dims;
                             decoded_rgba;
                           })
                        st.fetched
                  | Error reason ->
                      Observed.settle
                        (Observed.answer_failed (Observed.failure ~reason ~retryable:true ~at:now))
                        (Observed.without_value st.fetched)
                in
                ({ m with image_inspector = Some { st with fetched } }, [])
            | Some _ | None -> (m, [])))

let clear_work_reads (work : Work_store.t) =
  let clear = function
    | Observed.Loading _ -> Observed.unreported
    | (Observed.Value _ | Observed.Absent | Observed.Unreported
      | Observed.Failed _) as read -> read
  in
  {
    work with
    asks = Observed.settle Observed.answer_not_ready work.asks;
    tool_approvals = Observed.settle Observed.answer_not_ready work.tool_approvals;
    gate_pending = clear work.gate_pending;
    gate_snapshot = clear work.gate_snapshot;
    planning_goals = clear work.planning_goals;
    planning = clear work.planning;
    verifications = Observed.invalidate (clear work.verifications);
  }

(* A new epoch is a new handshake, and the server behind it may be another
   process. Every path that moves the epoch returns through [step], so what
   only the previous process could answer is dropped here once.
   - A new process numbers its log lines from zero again, so the next log
     stream opens without the old cursor and the server answers with a reset
     frame.
   - Chat stream frames carry the epoch they were sent in, and the guard
     drops them from now on. Each open chat request waits for the history
     instead, the way a stream that closed without a terminal does.
   - Personal Keeper mutations also lose their replies. Release their guards
     and reconcile the conversation after the handshake.
   - The same Keeper and path can name a file in another workspace, so the
     File inspector forgets its body and reads again.
   - The fleet's stream closes with its epoch, and the word that it closed is
     dropped with it. The reading it told waits for the next stream.
   - A Goal confirmation shows a proof the previous process read, or waits
     for an answer the epoch guard drops, so its dialog closes. *)
let leave_old_epoch ~now ~(before : Model.t) (after : Model.t) =
  if Epoch.equal before.epoch after.epoch then after
  else
    let after =
      match Runtime_accounts_store.active_setup_login_id after.runtime with
      | Some login_id -> Update_session.close_setup_login_input ~login_id after
      | None -> after
    in
    let close_dialog_of_old_process =
      (function
        (* An installation ID can name a different package after a new
           handshake. Keep its source grants with the reviewed workspace. *)
        | Some (Nav.Inline_action
            (Nav.Harness_overrule _ | Nav.Goal_confirm _ | Nav.Addon_decl_form _)) -> None
        | Some Nav.Ask_answer
          when Option.fold ~none:true ~some:(fun (modal : Model.ask_modal) ->
                 Option.is_some modal.lane_addon_declaration_id) after.ask_modal -> None
        | overlay -> overlay) [@warning "-4"]
    in
    let nav =
      {
        after.nav with
        overlay = close_dialog_of_old_process after.nav.overlay;
        return_overlay = close_dialog_of_old_process after.nav.return_overlay;
      }
    in
    let inline_modal, board_uploads_interrupted =
      match after.inline_modal with
      | None -> (None, false)
      | Some (modal : Model.inline_modal_state) -> (
          let overlay = Some (Nav.Inline_action modal.kind) in
          match close_dialog_of_old_process overlay with
          | None -> (None, false)
          | Some _ ->
              let board_draft, dropped =
                match modal.board_draft with
                | Model.Workspace_post files ->
                    let cleared, n = Drafts.clear_pending_board_uploads files in
                    (Model.Workspace_post cleared, n)
                | Model.Attachment_conflict files ->
                    let cleared, n = Drafts.clear_pending_board_uploads files in
                    (Model.Attachment_conflict cleared, n)
                | Model.Direct_draft | Model.Direct_review _ ->
                    (modal.board_draft, 0)
              in
              ( Some
                  {
                    modal with
                    submitting = false;
                    note_prefill_id = None;
                    board_draft;
                  }
              , dropped > 0 ))
    in
    let ask_modal =
      Option.bind after.ask_modal (fun (modal : Model.ask_modal) ->
        if Option.is_some modal.lane_addon_declaration_id then None
        else Some { modal with submitting = false })
    in
    let runtime =
      let r0 = after.runtime in
      let mcp_call_result =
        if Observed.is_loading r0.mcp_call_result then Observed.absent
        else r0.mcp_call_result
      in
      {
        (Runtime_addons_store.close_machine_view r0) with
        mcp_call_form = None;
        mcp_call_result;
        study_session = Study_session.empty;
        lane_addon_asks = Observed.unreported;
        reliability_scorecard = Observed.unreported;
        patchbay_runs = Observed.settle Observed.answer_not_ready r0.patchbay_runs;
        pending_addon_decl_path = None;
        (* The answer comes in the old epoch and is dropped. *)
        preset_restore =
          (match r0.preset_restore with
          | Some (name, Runtime_state.Restore_sent) ->
              Some
                ( name
                , Runtime_state.Restore_unknown
                    "the session was renewed before the answer came" )
          | Some (_, Runtime_state.Restore_unknown _) as unknown -> unknown
          | Some
              ( _
              , ( Runtime_state.Restore_asked
                | Runtime_state.Restore_failed _
                | Runtime_state.Restore_done _ ) )
          | None ->
              (* The next server may hold another preset of that name. *)
              None);
      }
      |> Runtime_accounts_store.detach_setup_login
    in
    let memory_acts_interrupted =
      not (Knowledge_state.String_map.is_empty after.knowledge.pending_memory_acts)
    in
    let knowledge =
      let k0 =
        match after.knowledge.memory_diagram with
        | Some { render = Knowledge_state.Diagram_rendering _; _ } ->
            Knowledge_memory_store.close_memory_diagram after.knowledge
        | Some
            { render =
                Diagram_rendered _ | Diagram_render_failed _;
              _ }
        | None -> after.knowledge
      in
      let memory_reading =
        match k0.memory_reading with
        | Some
            (Knowledge_state.Reading_ordinary_fact
               ({ transcript = Knowledge_state.Turn_loading; _ } as row)) ->
            let reason =
              Say.resolve after.lang
                (Say.make
                   ~ko:"연결이 바뀌어 턴 원문을 받지 못했습니다."
                   ~en:"Session changed before the turn transcript arrived.")
            in
            Some
              (Knowledge_state.Reading_ordinary_fact
                 { row with transcript = Knowledge_state.Turn_failed reason })
        | Some
            ( Knowledge_state.Reading_ordinary_fact
                {
                  transcript =
                    Knowledge_state.Turn_absent | Turn_failed _ | Turn_read _;
                  _;
                }
            | Knowledge_state.Reading_activity _
            | Knowledge_state.Reading_source_fact _
            | Knowledge_state.Reading_source_invalidation _
            | Knowledge_state.Reading_diff_item _ )
        | None ->
            k0.memory_reading
      in
      {
        k0 with
        memory_reading;
        pending_memory_acts = Knowledge_state.String_map.empty;
      }
      |> Knowledge_documents_store.clear_pending_wiki_edit
      |> Knowledge_documents_store.clear_pending_artifact_revision
    in
    let image_inspector =
      Option.map
        (fun (st : Model.image_inspector_state) ->
          if Observed.is_loading st.fetched then
            { st with fetched = Observed.unreported }
          else st)
        after.image_inspector
    in
    let infra = Infra_store.forget_log_cursor after.infra in
    let code = infra.code in
    let code =
      if Observed.is_loading code.open_file then
        { code with open_file = Observed.unreported; pending_jump_line = None }
      else code
    in
    let code =
      if
        Option.is_some code.active_search_query
        || Observed.is_loading code.search_result
      then
        {
          code with
          active_search_query = None;
          search_result =
            (if Observed.is_loading code.search_result then Observed.unreported
             else code.search_result);
        }
      else code
    in
    let infra = if code == infra.code then infra else { infra with code } in
    let infra =
      let c = infra.code in
      if
        Option.is_some c.lsp_asked
        || Infra_store.equal_code_right_mode c.right_mode
             Infra_store.Code_lsp_results
        || Option.is_some c.name_picker
        || Observed.is_loading c.lsp_answer
        || Observed.is_value c.lsp_answer
        || Observed.is_failed c.lsp_answer
      then Infra_store.clear_lsp infra
      else infra
    in
    let pk = after.personal_keepers in
    let outcome_unknown =
      Option.is_some pk.turn_in_flight || Option.is_some pk.delete_in_flight
    in
    let personal_keepers =
      if outcome_unknown then Personal_keepers_store.detach_epoch_mutations pk
      else Personal_keepers_store.disarm_delete pk
    in
    let next =
      {
        after with
        infra =
          Infra_store.detach_keeper_sandbox_reads infra
          |> Infra_store.drop_file_peek_content;
        fleet =
          Fleet_chat_stream.detach_chat_streams
            { after.fleet with worked = Fleet_state.String_map.empty }
          |> Fleet_turns.clear_turn_preview_updates
          |> Fleet_turns.mark_fleet_reading_stale
          |> Fleet_roster.clear_roster_read_order;
        drafts = Drafts.detach_streams ~now after.drafts;
        attention = Attention.detach_epoch after.attention;
        work = clear_work_reads after.work |> Work_store.detach_harness;
        nav;
        inline_modal;
        direct_attempt = Option.map Model.interrupt_direct after.direct_attempt;
        ask_modal;
        image_inspector;
        config = Config_store.clear_in_flight after.config;
        knowledge;
        runtime;
        keeper_context =
          Keeper_context_store.clear_epoch_logins after.keeper_context;
        keeper_changes = Keeper_changes_store.leave_old_epoch after.keeper_changes;
        keeper_resume_op_ids = [];
        account = Account_store.disarm_clear_token after.account;
        personal_keepers;
        global_search = Global_search_store.reset after.global_search;
        (* A first [U] asked about a target of the epoch that just ended. *)
        unbind_armed = None;
      }
      |> Armed_actions.disarm_keeper_stop
      |> Update_models.lost
    in
    let interrupted =
      (if Preference_writes.busy before.config.preference_writes then
         [ Say.make
             ~ko:"연결이 바뀌어 TUI 설정 저장을 확인하지 못했습니다. 대기하던 변경은 전송하지 않았습니다."
             ~en:"Session changed. Preference save unconfirmed. Queued changes were not sent." ]
       else [])
      @ (if outcome_unknown then
         [ Say.make
             ~ko:"개인 Keeper 요청의 결과를 확인하지 못했습니다. 세션을 다시 확인한 뒤 대화를 확인하세요."
             ~en:"A Personal Keeper request has an unconfirmed outcome. Check the conversation after reconnecting." ]
       else [])
      @ (if memory_acts_interrupted then
         [ Say.make
             ~ko:"연결이 바뀌어 사서 기억 복구 요청의 결과를 확인하지 못했습니다."
             ~en:"Session changed before a librarian recovery request was answered." ]
       else [])
      @
      if board_uploads_interrupted then
        [ Say.make
            ~ko:"연결이 갱신되어 진행 중이던 게시판 첨부 업로드를 취소했습니다. 필요하면 다시 첨부하세요."
            ~en:"Session reconnected while a board attachment upload was in progress. Re-attach if needed." ]
      else []
    in
    match interrupted with
    | [] -> next
    | _ :: _ ->
        Model.with_toast ~now ~level:Model.Toast_warning
          (Say.concat ~sep:" " interrupted) next

(* Personal rows stay only while the operator looks at them. The view is
   dropped when the epoch or the workspace identity changes, when the session
   may no longer read the rows it holds, when the Keepers workspace leaves
   the view's Keeper Memory tab, and when a Memory diagram opens: its picture
   is drawn over the tab's body, so the two never coexist. A confirmation
   stays only while keys go to it, so none is on screen while they go
   elsewhere. A reply of an older epoch never arrives, so a retraction still
   unanswered then is said out loud. *)
let settle_personal_memory ~now ~(before : Model.t) (after : Model.t) =
  let epoch_left = not (Epoch.equal before.epoch after.epoch) in
  let after =
    if
      epoch_left
      && Personal_memory_store.has_unanswered after.personal_memory
    then
      Model.with_toast ~now ~level:Model.Toast_warning
        (Say.make
           ~ko:"개인 기억 철회의 응답을 받기 전에 연결이 바뀌었습니다. 결과 미확인"
           ~en:
             "The connection changed before a personal-memory retraction was \
              answered. Outcome unknown")
        { after with
          personal_memory =
            Personal_memory_store.forget_unanswered after.personal_memory
        }
    else after
  in
  let identity_left =
    epoch_left
    || not (Option.equal ( = ) before.server_identity.workspace after.server_identity.workspace)
  in
  let after =
    if identity_left || not (Rbac.is_allowed after.auth_session Rbac.Admin_only)
    then { after with personal_memory = Personal_memory_store.forget_recovery after.personal_memory }
    else after
  in
  match Personal_memory_store.view after.personal_memory with
  | None -> after
  | Some _ ->
      let rows_refused =
        Personal_memory_store.holds_rows after.personal_memory
        && not (Rbac.is_allowed after.auth_session Rbac.Admin_only)
      in
      if
        identity_left || rows_refused
        || Option.is_some after.knowledge.memory_diagram
        || Option.is_none (Pane_focus.personal_memory_in_front after)
      then
        { after with
          personal_memory = Personal_memory_store.close after.personal_memory
        }
      else if Pane_focus.personal_memory_confirming after then after
      else
        { after with
          personal_memory =
            Personal_memory_store.withdraw_confirmation after.personal_memory
        }

let reserve_work_reads ~now (m : Model.t) cmds =
  match cmds with
  | [] -> m
  | _ :: _ ->
      let reserve (work : Work_store.t) cmd =
        (match cmd with
        | Cmd.Http_get { epoch; req } when Epoch.equal epoch m.epoch ->
            let read = Cmd.read_of_get ~epoch ~now req in
            (* Eta-expanded so each slot keeps its own element type. *)
            let start obs = Observed.reserve read obs in
            (match req with
             | Cmd.Get_schedule_page query
               when Int.equal query.generation work.schedule_query.generation ->
                 { work with schedule_page = start work.schedule_page }
             | Cmd.Get_schedule_history query ->
                 (match work.schedule_history with
                 | Some (current, row, view) when Int.equal current.generation query.generation ->
                     { work with schedule_history = Some (current, row, start view) }
                 | Some _ | None -> work)
             | Cmd.Get_asks generation when Int.equal generation m.attention.ask_reads.generation ->
                 { work with asks = start work.asks }
             | Cmd.Get_tool_approvals generation when Int.equal generation m.attention.tool_reads.generation ->
                 { work with tool_approvals = start work.tool_approvals }
             | Cmd.Get_gate_pending ->
                 { work with
                   gate_pending = start work.gate_pending;
                   gate_snapshot = start work.gate_snapshot }
             | Cmd.Get_shop_receipts { target; generation; _ } ->
                 (match Work_store.receipt_book_for target work with
                  | None -> work
                  | Some book ->
                      { work with receipt_generation = generation; receipt_book =
                          Some { book with receipts = start book.receipts } })
             | Cmd.Get_keeper_items { target; generation } ->
                 let slot = Work_store.wardrobe_for target work in
                 let work = match work.wardrobe with
                   | Some (held, _) when target = held -> work
                   | Some _ | None -> { work with preview_item = None; portrait_style = None; wardrobe_scene = None }
                 in
                 { work with wardrobe = Some (target, start (Observed.without_value slot));
                             wardrobe_generation = generation }
             | Cmd.Get_candle_ledger _ ->
                 { work with candle_ledger = start work.candle_ledger }
             | Cmd.Get_planning ->
                 { work with planning_goals = start (Work_store.goals_read work) }
                 |> Work_store.start_planning_tasks ~read
             (* The reply guard drops every older generation's answer, so the
                next generation takes the slot from the read that is out. The
                executor still sends it after that read. *)
             | Cmd.Get_verification_rocq { generation }
               when generation = work.verification_rocq_generation + 1 ->
                 { work with
                   verification_rocq =
                     Observed.supersede read (Observed.invalidate work.verification_rocq);
                   verification_rocq_generation = generation;
                 }
             | Cmd.Get_verifications { view; generation; _ }
               when view = work.verification_view
                    && generation = work.verification_generation + 1 ->
                 { work with
                   verifications = Observed.supersede read work.verifications;
                   verification_generation = generation;
                 }
             | _ -> work)
        | _ -> work) [@warning "-4"]
      in
      let work = List.fold_left reserve m.work cmds in
      if work == m.work then m else { m with work }

let reserve_workspace_file_read ~now (m : Model.t) cmds =
  match cmds with
  | [] -> m
  | _ :: _ ->
      let code = m.infra.code in
      let sent =
        (function
          | Cmd.Http_get
              { epoch; req = Cmd.Get_workspace_file { scope; path } as req }
            when Epoch.equal epoch m.epoch
                 && Wire_infra.equal_workspace_scope scope code.scope
                 && Option.equal String.equal (Some path) code.active_file_path ->
              Some req
          | _ -> None)
        [@warning "-4"]
      in
      match List.find_map sent cmds with
      | Some req ->
          let open_file =
            match Infra_store.open_file_for_current m.infra with
            | Some _ -> Observed.reserve (Cmd.read_of_get ~epoch:m.epoch ~now req) code.open_file
            (* The slot holds another file's answer: this file starts with none. *)
            | None ->
                Observed.reserve (Cmd.read_of_get ~epoch:m.epoch ~now req) Observed.unreported
          in
          { m with infra = { m.infra with code = { code with open_file } } }
      | None -> m

(* A language server's question can take most of a minute in a cold
   sandbox; reserving its slot shows that it is out. *)
let reserve_lsp_question_read ~now (m : Model.t) cmds =
  let sent =
    (function
      | Cmd.Http_get { epoch; req = Cmd.Get_lsp_question attempt as req }
        when Epoch.equal epoch m.epoch && Infra_store.lsp_attempt_is_current attempt m.infra ->
          Some req
      | _ -> None)
    [@warning "-4"]
  in
  match List.find_map sent cmds with
  | Some req ->
      let code = m.infra.code in
      let lsp_answer =
        Observed.reserve (Cmd.read_of_get ~epoch:m.epoch ~now req) code.lsp_answer
      in
      { m with infra = { m.infra with code = { code with lsp_answer } } }
  | None -> m

(* The File inspector reads the same route into its own slot. Reserving it
   shows loading and keeps the planner from sending the read twice. *)
let reserve_file_peek_read ~now (m : Model.t) cmds =
  match cmds with
  | [] -> m
  | _ :: _ ->
      let reserve infra =
        (function
          | Cmd.Http_get
              { epoch;
                req =
                  Cmd.Get_workspace_file { scope = Wire_infra.Ws_keeper keeper; path }
                  as req }
            when Epoch.equal epoch m.epoch ->
              Infra_store.reserve_file_peek
                ~read:(Cmd.read_of_get ~epoch ~now req) ~keeper ~path infra
          | _ -> infra)
        [@warning "-4"]
      in
      let infra = List.fold_left reserve m.infra cmds in
      if infra == m.infra then m else { m with infra }

(* The Wiki tab and a Wiki dive draw the page they ask for from its slot.
   While the read is out, a slot with no page shows it loading, not as a
   page the server has not reported. *)
let reserve_wiki_page_reads ~now (m : Model.t) cmds =
  match cmds with
  | [] -> m
  | _ :: _ ->
      let reserve (k : Knowledge_state.t) cmd =
        (match cmd with
        | Cmd.Http_get { epoch; req = Cmd.Get_wiki_page { page } as req }
          when Epoch.equal epoch m.epoch ->
            Knowledge_documents_store.set_wiki_page ~slug:page
              (Observed.reserve (Cmd.read_of_get ~epoch ~now req)
                 (Knowledge_documents_store.wiki_page_for ~slug:page k))
              k
        | _ -> k)
        [@warning "-4"]
      in
      let knowledge = List.fold_left reserve m.knowledge cmds in
      if knowledge == m.knowledge then m else { m with knowledge }

(* The shell, the Keeper roster and turns, the config schema, a chat history,
   the open Board thread and the selected repository's changes start with no
   answer. Planner, SSE and reply paths all send their GETs, so each is reserved
   here once it is sent ([Observed.reserve]). A slot with an answer keeps it
   while it is re-read. A slot with none, an absence or a failure waits on that
   read, and so does one still waiting on a read from an earlier epoch, whose
   reply is dropped. A read of this epoch still out stays. *)
let reserve_first_reads ~now (m : Model.t) cmds =
  let module Memory = Knowledge_memory_store in
  let reserve (m : Model.t) cmd =
    (match cmd with
     | Cmd.Http_get { epoch; req } when Epoch.equal epoch m.epoch -> (
         let read = Cmd.read_of_get ~epoch ~now req in
         let wait slot set = set (Observed.reserve read slot) in
         let prompt ~keeper ~generation kind =
           { m with keeper_context =
               Keeper_context_store.reserve_prompt_read ~keeper ~generation ~read
                 kind m.keeper_context }
         in
         (* A notice for a Keeper can arrive after the user switched to a
            different Keeper or window. Reserve the slot the reply will fill
            so the notice survives even when no value has arrived yet. *)
         let memory get put =
           wait (get m.knowledge) (fun slot -> { m with knowledge = put slot m.knowledge })
         in
         match req with
         | Cmd.Get_dashboard_shell ->
             wait m.fleet.shell (fun shell -> { m with fleet = { m.fleet with shell } })
         | Cmd.Get_lane_addon_asks _ ->
             wait m.runtime.lane_addon_asks (fun lane_addon_asks ->
                 { m with runtime = { m.runtime with lane_addon_asks } })
         | Cmd.Get_patchbay_runs ->
             wait m.runtime.patchbay_runs (fun patchbay_runs ->
                 { m with runtime = { m.runtime with patchbay_runs } })
         | Cmd.Get_reliability_scorecard ->
             wait m.runtime.reliability_scorecard (fun reliability_scorecard ->
                 { m with runtime = { m.runtime with reliability_scorecard } })
         | Cmd.Get_causal_waterfall { keeper; turn_ref; generation; _ } ->
             {
               m with
               keeper_context =
                 Keeper_context_store.reserve_causal_waterfall ~keeper ~turn_ref
                   ~generation ~read m.keeper_context;
             }
         | Cmd.Get_keeper_prompt_captures { keeper; generation; _ } ->
             prompt ~keeper ~generation Prompt_index
         | Cmd.Get_keeper_prompt_capture { keeper; turn_ref; generation } ->
             prompt ~keeper ~generation (Prompt_detail turn_ref)
         | Cmd.Get_keeper_prompt_diff { keeper; from_ref; to_ref; generation } ->
             prompt ~keeper ~generation (Prompt_comparison (from_ref, to_ref))
         | Cmd.Get_keeper_git_checkouts { keeper; generation } ->
             {
               m with
               keeper_changes =
                 Keeper_changes_store.reserve_checkouts ~keeper ~generation ~read
                   m.keeper_changes;
             }
         | Cmd.Get_keeper_git_changes { keeper; folder; generation } ->
             {
               m with
               keeper_changes =
                 Keeper_changes_store.reserve_changes ~keeper ~folder ~generation
                   ~read m.keeper_changes;
             }
         | Cmd.Get_keepers_roster ->
             wait m.fleet.keepers (fun keepers ->
                 { m with fleet = { m.fleet with keepers } })
         | Cmd.Get_memory_diff { keeper; window } ->
             memory (Memory.memory_diff_for ~keeper ~window)
               (Memory.set_memory_diff ~keeper ~window)
         | Cmd.Get_keeper_memory_activity { keeper; _ } ->
             memory (Memory.keeper_memory_activity_for ~keeper)
               (Memory.set_keeper_memory_activity ~keeper)
         | Cmd.Get_keeper_memory_facts { keeper } ->
             memory (Memory.keeper_memory_facts_for ~keeper)
               (Memory.set_keeper_memory_facts ~keeper)
         | Cmd.Get_keeper_memory_os_internals { keeper } ->
             memory (Memory.memory_os_internals_for ~keeper)
               (Memory.set_memory_os_internals ~keeper)
         | Cmd.Get_keeper_memory_journal { keeper; _ } ->
             let active_keeper =
               match Model.selected_keeper_name m with
               | Some _ as name -> name
               | None -> m.knowledge.memory_diff_keeper
             in
             if Option.fold ~none:true ~some:(String.equal keeper) active_keeper then
               let base =
                 match Observed.to_option m.knowledge.keeper_memory_journal with
                 | Some (k, _) when not (String.equal k keeper) -> Observed.unreported
                 | Some _ | None -> m.knowledge.keeper_memory_journal
               in
               {
                 m with
                 knowledge =
                   { m.knowledge with keeper_memory_journal = Observed.reserve read base };
               }
             else m
         | Cmd.Get_keeper_memory_health { keeper = None } ->
             wait m.knowledge.keeper_memory_health (fun keeper_memory_health ->
                 { m with knowledge = { m.knowledge with keeper_memory_health } })
         | Cmd.Get_keeper_memory_health { keeper = Some keeper } ->
             let active_keeper =
               match Model.selected_keeper_name m with
               | Some _ as name -> name
               | None -> m.knowledge.memory_diff_keeper
             in
             if Option.fold ~none:true ~some:(String.equal keeper) active_keeper then
               let base =
                 match Observed.to_option m.knowledge.memory_health_keeper with
                 | Some (k, _) when not (String.equal k keeper) -> Observed.unreported
                 | Some _ | None -> m.knowledge.memory_health_keeper
               in
               {
                 m with
                 knowledge =
                   { m.knowledge with memory_health_keeper = Observed.reserve read base };
               }
             else m
         | Cmd.Get_keeper_runtime_trace { keeper; _ } ->
             if
               Option.fold ~none:true ~some:(String.equal keeper)
                 (Model.selected_keeper_name m)
             then
               { m with infra = Infra_store.reserve_runtime_trace ~keeper ~read m.infra }
             else m
         | Cmd.Get_verification_evidence { verification_id; _ } ->
             let matches_inspector =
               match Model.active_inspector m with
               | Some (Nav.Verification_inspector vid) ->
                   String.equal vid verification_id
               | Some
                   ( Nav.Tool_inspector _
                   | Nav.Skill_inspector _
                   | Nav.Exact_run_inspector _
                   | Nav.File_inspector _ )
               | None ->
                   false
             in
             if matches_inspector then
               {
                 m with
                 work =
                   Work_store.reserve_verification_evidence ~verification_id ~read
                     m.work;
               }
             else m
         | Cmd.Get_auth_keeper_conversation { keeper_id; conversation_id } ->
             {
               m with
               personal_keepers =
                 Personal_keepers_store.reserve_conversation ~keeper_id
                   ~conversation_id ~read m.personal_keepers;
             }
         | Cmd.Get_config_schema target
           when Config_store.equal_config_target target m.config.target ->
             wait m.config.schema (fun schema ->
                 { m with config = { m.config with schema } })
         | Cmd.Get_connector_names { connector; scope } ->
             let runtime =
               Runtime_connectors_store.update_connector_name_page ~connector_id:connector ~scope
                 (Observed.reserve read) m.runtime
             in
             { m with runtime }
         | Cmd.Get_chat_history { keeper; cursor = None; _ } ->
             let history =
               match Fleet_state.String_map.find_opt keeper m.fleet.chat_histories with
               | Some history -> history
               | None -> Observed.unreported
             in
             wait history (fun history ->
                 { m with
                   fleet =
                     { m.fleet with
                       chat_histories =
                         Fleet_state.String_map.add keeper history
                           m.fleet.chat_histories } })
         | Cmd.Get_tools_catalog { keeper } ->
             let tools_dashboard = Tool_dashboard.reserve ~keeper ~read m.runtime.tools_dashboard in
             { m with runtime = { m.runtime with tools_dashboard } }
         | Cmd.Get_tool_series query ->
             let runtime =
               Runtime_tools_store.map_tool_usage (Tool_usage.reserve ~read query) m.runtime
             in
             { m with runtime }
         | Cmd.Get_model_key_settings _ -> m
         | Cmd.Get_model_settings generation ->
             { m with
               runtime = Runtime_spend_store.map_models (Models_store.reserve ~generation read) m.runtime }
         | Cmd.Get_keeper_sandbox { keeper } ->
             (* Refresh can invalidate the selection before this pass.
                The authorized command still owns the response. *)
             let infra = Infra_store.request_keeper_sandbox ~keeper ~now m.infra in
             if infra == m.infra then m else { m with infra }
         | Cmd.Get_board_thread { post_id } ->
             { m with
               knowledge = Knowledge_board_store.reserve_thread ~post_id ~read m.knowledge }
         | Cmd.Get_repository_activity { repo_id } ->
             let infra = Infra_store.reserve_repo_activity ~read ~repo_id m.infra in
             if infra == m.infra then m else { m with infra }
         | Cmd.Get_workspace_search { scope; query; generation }
           when Infra_store.workspace_search_is_current ~scope ~query ~generation
                  m.infra ->
             let code =
               {
                 m.infra.code with
                 search_result =
                   Observed.supersede read
                     (Observed.without_value m.infra.code.search_result);
               }
             in
             { m with infra = { m.infra with code } }
         | Cmd.Get_global_search { scope; query; generation; _ } ->
             let global_search =
               Global_search_store.mark_in_flight ~generation ~scope ~query
                 m.global_search
             in
             if global_search == m.global_search then m
             else { m with global_search }
         | _ -> m)
     | Cmd.Fetch_inspector_image { epoch; url; _ } when Epoch.equal epoch m.epoch -> (
         match m.image_inspector with
         | Some st -> (
             match Image_inspector_model.current_inspected_image st with
             | Some img when String.equal img.media_path url ->
                 let read = Cmd.read_of_inspector_image ~epoch ~now in
                 let fetched = Observed.reserve read st.fetched in
                 { m with image_inspector = Some { st with fetched } }
             | Some _ | None -> m)
         | None -> m)
     | _ -> m) [@warning "-4"]
  in
  List.fold_left reserve m cmds

(* Coalesce refresh intents at the point that owns the turn observation.
   The follow-up starts only after this reducer consumes the current reply. *)
let admit_keeper_turn_reads ~now (m : Model.t) cmds =
  let admit (fleet, admitted, deferred) cmd =
    (match cmd with
     | Cmd.Http_get { epoch; req = Cmd.Get_keeper_turns } when Epoch.equal epoch m.epoch ->
         (match fleet.Fleet_state.turns with
          | Observed.Value { reading = Observed.Reading current; _ }
          | Observed.Loading current when Epoch.equal current.epoch epoch ->
              ({ fleet with turns_refresh_queued = true }, admitted, true)
          | Observed.Value
              { reading = (Observed.Reading _ | Observed.Idle | Observed.Read_failed _); _ }
          | Observed.Loading _ | Observed.Absent | Observed.Failed _ | Observed.Unreported ->
              let read = Cmd.read_of_get ~epoch ~now Cmd.Get_keeper_turns in
              let turns = Observed.reserve read fleet.turns in
              ({ fleet with turns; turns_refresh_queued = false }, cmd :: admitted, deferred))
     | _ -> (fleet, cmd :: admitted, deferred))
    [@warning "-4"]
  in
  let fleet, admitted, deferred = List.fold_left admit (m.fleet, [], false) cmds in
  let m = if fleet == m.fleet then m else { m with fleet } in
  (m, if deferred then List.rev admitted else cmds)

let reserve_account_reads ~now (m : Model.t) cmds =
  match cmds with
  | [] -> m
  | _ :: _ ->
      let reserve (acct : Account_store.t) cmd =
        (match cmd with
        | Cmd.Http_get { epoch; req = Cmd.Get_auth_provider_accounts generation as req }
          when Epoch.equal epoch m.epoch ->
            { acct with
              provider_accounts_generation = generation;
              provider_accounts =
                Observed.supersede (Cmd.read_of_get ~epoch ~now req) acct.provider_accounts }
        | Cmd.Http_get { epoch; req = Cmd.Get_auth_integrations generation as req }
          when Epoch.equal epoch m.epoch ->
            { acct with
              integrations_generation = generation;
              integrations =
                Observed.supersede (Cmd.read_of_get ~epoch ~now req) acct.integrations }
        | _ -> acct)
        [@warning "-4"]
      in
      let account = List.fold_left reserve m.account cmds in
      if account == m.account then m else { m with account }

let reconcile_global_search ~(before : Model.t) (after : Model.t) =
  let palette_commands_open =
    Option.equal Nav.equal_overlay after.nav.overlay (Some Nav.Palette)
    && Model.equal_palette_mode after.palette.mode Model.Palette_commands
  in
  let auth_or_epoch_recovered =
    (not (Epoch.equal before.epoch after.epoch))
    || ((not (Rbac.is_allowed before.auth_session Rbac.Workspace_read))
        && Rbac.is_allowed after.auth_session Rbac.Workspace_read)
  in
  if
    palette_commands_open
    && auth_or_epoch_recovered
    && Rbac.is_allowed after.auth_session Rbac.Workspace_read
  then
    match Global_search_store.parse_input after.palette.query with
    | Global_search_store.Input_search { scope; query } ->
        if
          Global_search_store.is_waiting after.global_search
          || Option.is_some (Global_search_store.active_settled after.global_search)
        then (after, [])
        else
          let global_search, (scope, query, generation) =
            Global_search_store.start_immediate ~scope ~query after.global_search
          in
          ( { after with global_search }
          , [
              Cmd.Http_get
                {
                  epoch = after.epoch;
                  req =
                    Cmd.Get_global_search
                      {
                        scope;
                        query;
                        limit_per_bucket =
                          Global_search_store.default_limit_per_bucket;
                        generation;
                      };
                };
            ] )
    | Global_search_store.Input_empty
    | Global_search_store.Input_local_only
    | Global_search_store.Input_awaiting_term _ ->
        (after, [])
  else (after, [])

let step_unguarded ~now (m : Model.t) msg =
  (* A key after an idle interval must plan reads against its own time. *)
  let last_mono = Clock.Mono.max m.freshness.last_mono now in
  let m =
    if Clock.Mono.equal last_mono m.freshness.last_mono then m
    else { m with freshness = { m.freshness with last_mono } }
  in
  let next0, cmds = step_raw ~now m msg in
  let next0, cmds = Update_session.restore_verification_if_visible next0 cmds in
  let next0, scene_cmds = Memory_scene_view.reconcile ~now ~before:m next0 in
  let next0, poll_cmds = (match msg with
    | Msg.Tick _ -> Memory_scene_view.tick ~now next0
    | _ -> next0, []) [@warning "-4"] in
  let cmds = if scene_cmds = [] && poll_cmds = [] then cmds else cmds @ scene_cmds @ poll_cmds in
  let unchanged = next0 == m in
  let next0 = if unchanged then next0 else leave_old_epoch ~now ~before:m next0 in
  let next0, global_search_reconcile_cmds =
    if unchanged then (next0, []) else reconcile_global_search ~before:m next0
  in
  let cmds =
    if global_search_reconcile_cmds = [] then cmds
    else cmds @ global_search_reconcile_cmds
  in
  let next0 =
    if Option.is_some next0.runtime.machine_view
       && Option.is_none (Model.active_machine_view next0)
    then { next0 with runtime = Runtime_addons_store.close_machine_view next0.runtime }
    else next0
  in
  let next0 =
    if Option.is_none next0.nav.overlay then
      let max_pane = Int.max 0 (Pane_layout.focusable_pane_count next0 - 1) in
      let clamped = Int.max 0 (Int.min max_pane next0.nav.pane_index) in
      if Int.equal clamped next0.nav.pane_index then next0
      else { next0 with nav = { next0.nav with pane_index = clamped } }
    else next0
  in
  let next0 =
    match next0.work.receipt_book with
    | Some book when
        not (Epoch.equal m.epoch next0.epoch)
        || m.auth_session <> next0.auth_session
        || m.server_identity.workspace <> next0.server_identity.workspace
        || not (Rbac.is_allowed next0.auth_session Rbac.Workspace_read)
        || not (Nav.equal_workspace next0.nav.workspace Nav.Keepers)
        || not (Nav.equal_keeper_tab next0.fleet.keeper_dive_tab Nav.Keeper_work_sandbox)
        || Model.selected_keeper_name next0 <> Some book.buyer.keeper ->
        { next0 with work = { next0.work with receipt_book = None } }
    | None | Some _ -> next0
  in
  (* After the clamp: it can move the focus this reads. *)
  let next0 =
    if unchanged then next0 else settle_personal_memory ~now ~before:m next0
  in
  let next0 =
    match next0.keeper_stop_armed with
    | Some (armed_name, _)
      when (not (Pane_focus.is_keeper_lifecycle_surface next0))
           || not
                (Option.equal String.equal
                   (Model.target_keeper_for_lifecycle next0)
                   (Some armed_name)) ->
        Armed_actions.disarm_keeper_stop next0
    | Some _ | None -> next0
  in
  let next0 =
    match next0.runtime.preset_restore with
    | Some (_, Runtime_state.Restore_asked)
      when not (Pane_focus.asks_to_restore_preset next0) ->
        { next0 with runtime = { next0.runtime with preset_restore = None } }
    | Some
        ( _
        , ( Runtime_state.Restore_asked
          | Runtime_state.Restore_sent
          | Runtime_state.Restore_failed _
          | Runtime_state.Restore_unknown _
          | Runtime_state.Restore_done _ ) )
    | None ->
        next0
  in
  let next0 =
    if next0.account.clear_token_armed then
      let on_clear_surface =
        (not next0.account.token_editor.active)
        && (Option.equal Nav.equal_overlay next0.nav.overlay (Some Nav.Account)
           || Option.equal Nav.equal_overlay next0.nav.overlay
                (Some (Nav.System_gate Nav.Auth_gate)))
      in
      if on_clear_surface then next0
      else
        { next0 with account = Account_store.disarm_clear_token next0.account }
    else next0
  in
  let next0 =
    match next0.personal_keepers.delete_armed_conv_id with
    | Some armed_cid ->
        let on_pk_surface =
          Option.is_none next0.nav.overlay
          && Option.is_none (Model.active_inspector next0)
          && (not (Sidebar_layout.sidebar_has_focus next0))
          && (not (Drafts.is_focused next0.drafts))
          && (not next0.nav.filter_focused)
          && Nav.equal_workspace next0.nav.workspace Nav.Keepers
          && Model.is_personal_keepers_mode next0
          && Rbac.is_allowed next0.auth_session Rbac.Manage_own_keeper
          && Option.equal String.equal
               (Personal_keepers_store.delete_target_conversation_id
                  next0.personal_keepers)
               (Some armed_cid)
        in
        if on_pk_surface then next0
        else
          {
            next0 with
            personal_keepers =
              Personal_keepers_store.disarm_delete next0.personal_keepers;
          }
    | None -> next0
  in
  let next =
    if next0 == m || Option.is_none next0.freshness.view_stream then next0
    else
      let view_stream_changed =
        not
          (Option.equal Subscriptions.equal_stream_kind
             (Subscriptions.view_scoped_stream m)
             (Subscriptions.view_scoped_stream next0))
      in
      if view_stream_changed then
        { next0 with freshness = { next0.freshness with view_stream = None } }
      else next0
  in
  let next =
    if (m.nav.inspector == next.nav.inspector
        && m.runtime.tools_dashboard == next.runtime.tools_dashboard)
       || Option.equal String.equal
            (Model.inspected_tool_backend m) (Model.inspected_tool_backend next)
    then next
    else { next with runtime = Runtime_tools_store.map_tool_usage Tool_usage.leave_detail next.runtime }
  in
  let raw_final_cmds =
    if next == m then cmds
    else
      cmds
      |> reconcile_streams ~before:m ~after:next
      |> reconcile_memory_diagram ~before:m ~after:next
      |> reconcile_connector_picker ~before:m ~after:next
  in
  let next, raw_final_cmds =
    if next == m && raw_final_cmds = [] then next, raw_final_cmds
    else Addon_inspector_reads.follow ~now next raw_final_cmds
  in
  let final_cmds =
    match raw_final_cmds with
    | [] -> []
    | _ -> Rbac_policy.filter_cmds next.auth_session raw_final_cmds
  in
  let next, final_cmds = admit_keeper_turn_reads ~now next final_cmds in
  let next =
    match final_cmds with
    | [] -> next
    | _ ->
        next
        |> (fun s -> reserve_work_reads ~now s final_cmds)
        |> (fun s -> reserve_workspace_file_read ~now s final_cmds)
        |> (fun s -> reserve_lsp_question_read ~now s final_cmds)
        |> (fun s -> reserve_account_reads ~now s final_cmds)
        |> (fun s -> reserve_file_peek_read ~now s final_cmds)
        |> (fun s -> reserve_wiki_page_reads ~now s final_cmds)
        |> (fun s -> reserve_first_reads ~now s final_cmds)
  in
  (next, final_cmds)

(* Where a message comes from, for the two guards. Every message is named, so a new
   one cannot reach them without being placed. *)
type source =
  | Key of Keymap.Input.key_event
  | Paste
  | Pointer of Keymap.Input.mouse_event
  | Machine

let source_of_msg : Msg.t -> source = function
  | Msg.Key_event ev -> Key ev
  | Msg.Paste_text _ -> Paste
  | Msg.Mouse_event ev -> Pointer ev
  | Msg.Boot
  | Msg.Terminal_focus _
  | Msg.Resize _
  | Msg.Tick _
  | Msg.Server_health_result _
  | Msg.Server_start_result _
  | Msg.Http_reply _
  | Msg.Sse_event _
  | Msg.Sse_freshness _
  | Msg.Chat_stream_chunk _
  | Msg.Chat_stream_decode_warning _
  | Msg.Chat_stream_done _
  | Msg.Memory_diagram_progressed _
  | Msg.Memory_diagram_rendered _
  | Msg.Voice_event _
  | Msg.Stream_gap _
  | Msg.Github_login_chunk _
  | Msg.Github_login_done _
  | Msg.Setup_login_output _
  | Msg.Setup_login_input_ready _
  | Msg.Models_told _
  | Msg.Attachment_uploaded _
  | Msg.Inspector_image_fetched _ ->
      Machine

let arrival_of_msg msg : Typing_guard.arrival =
  match source_of_msg msg with
  | Key ev -> Typing_guard.arrival_of_key ev
  | Paste -> Typing_guard.Typed
  | Pointer (Keymap.Input.Left_press _) -> Typing_guard.Pointer_press
  | Pointer
      ( Keymap.Input.Wheel _ | Keymap.Input.Left_drag _
      | Keymap.Input.Left_release _ ) ->
      Typing_guard.Pointer_move
  | Machine -> Typing_guard.Machine

let hand_of_msg msg : Answer_guard.hand =
  match source_of_msg msg with
  | Key ev -> Answer_guard.Key ev
  | Pointer (Keymap.Input.Left_press _) -> Answer_guard.Click
  | Pointer
      ( Keymap.Input.Wheel _ | Keymap.Input.Left_drag _
      | Keymap.Input.Left_release _ )
  | Paste | Machine ->
      Answer_guard.Other

let typing_guard_notice =
  Say.make
    ~ko:"입력창이 닫혔습니다. Esc를 누르거나 잠시 기다릴 때까지 입력이 단축키로 동작하지 않습니다"
    ~en:
      "The field you were typing in closed. Typed keys are held back until you \
       press Esc or pause"

let holds_input ~now (m : Model.t) msg =
  match
    Typing_guard.admit ~now ~typing:(Pane_focus.is_typing_text m) m.typing_guard
      (arrival_of_msg msg)
  with
  | Typing_guard.Hold, _ -> true
  | Typing_guard.Pass, _ -> false

(* The one place that sees a text field close under the operator's hands: a
   message that was not theirs took away a state where typed keys were text.
   The field's own code is not asked. *)
let step_past_typing_guard ~now (m : Model.t) msg =
  let arrival = arrival_of_msg msg in
  let was_typing = Pane_focus.is_typing_text m in
  match Typing_guard.admit ~now ~typing:was_typing m.typing_guard arrival with
  | Typing_guard.Hold, guard -> ({ m with typing_guard = guard }, [])
  | Typing_guard.Pass, guard ->
      let m =
        if Typing_guard.equal guard m.typing_guard then m
        else { m with typing_guard = guard }
      in
      let next, cmds = step_unguarded ~now m msg in
      if next == m then (next, cmds)
      else
        let settled =
          Typing_guard.settle ~now ~was_typing
            ~is_typing:(Pane_focus.is_typing_text next) guard arrival
        in
        let started =
          (not (Typing_guard.is_holding ~now guard))
          && Typing_guard.is_holding ~now settled
        in
        let next =
          if Typing_guard.equal settled next.typing_guard then next
          else { next with typing_guard = settled }
        in
        let next =
          if started && Option.is_none next.toast then
            Model.with_toast ~now ~level:Model.Toast_info typing_guard_notice
              next
          else next
        in
        (next, cmds)

let refused_press_notice =
  Say.make
    ~ko:"방금 올라온 요청이라 누른 것을 받지 않았습니다. 키를 놓고 잠시 뒤에 다시 누르세요"
    ~en:
      "This request has only just come up, so that press was not taken. Let go of \
       the key and press again after a moment"

(* The notice does not take the place of the reason why an answer failed. *)
let shows_a_problem ~now (m : Model.t) =
  match (Model.expire_toast ~now m).toast with
  | Some { level = Model.Toast_warning | Model.Toast_error; _ } -> true
  | Some { level = Model.Toast_info | Model.Toast_success; _ } | None -> false

let refuse_press ~now (m : Model.t) hand answers =
  let m =
    match hand with
    | Answer_guard.Key key -> (
        (* It still takes back what any other key takes back. *)
        match
          Update_key_arms.settle ~now m (Keymap.normalize_key_event key)
        with
        | Update_key_arms.Goes_on m | Update_key_arms.Cancelled m -> m)
    | Answer_guard.Click | Answer_guard.Other -> m
  in
  let answer_guard = Answer_guard.refused ~now hand answers m.answer_guard in
  let m = { m with answer_guard } in
  if shows_a_problem ~now m then m
  else Model.with_toast ~now ~level:Model.Toast_info refused_press_notice m

(* The one place where every answer leaves, whatever key or screen gave it. *)
let step ~now (m : Model.t) msg =
  let next, cmds = step_past_typing_guard ~now m msg in
  let hand = hand_of_msg msg in
  let answers = Attention_answers.answers ~before:m ~after:next cmds in
  if Answer_guard.refuses ~now hand answers m.answer_guard then
    (refuse_press ~now m hand answers, [])
  else
    let answer_guard =
      Answer_guard.taken ~now hand
        ~did_something:(not (next == m && List.is_empty cmds))
        answers
        ~before:(Attention_answers.in_front m)
        ~after:(Attention_answers.in_front next)
        m.answer_guard
    in
    if Answer_guard.equal answer_guard next.answer_guard then (next, cmds)
    else ({ next with answer_guard }, cmds)
