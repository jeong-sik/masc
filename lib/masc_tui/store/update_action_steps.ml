open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Update_action_reads
open Update_action_modals

(* Enter in the File inspector: the same file in Infra > Code, in the Keeper's
   workspace, at the same line. Esc from there returns to the File inspector,
   and Esc again to the tool-call row. *)
let open_file_peek_in_code (m : Model.t) (peek : Nav.file_peek) =
  let scope = Wire_infra.Ws_keeper peek.keeper in
  let infra =
    m.infra |> Infra_store.set_tab Nav.Infra_code |> Infra_store.set_code_scope scope
  in
  let code =
    {
      infra.code with
      active_file_path = Some peek.path;
      right_mode = Infra_store.Code_file;
      file_scroll_offset = max 0 (peek.line - 1);
      file_cursor_line = max 0 (peek.line - 1);
      pending_jump_line = Some (peek.path, peek.line);
    }
  in
  let next, cmds =
    Update_nav.jump_to_workspace ~pane_index:1 ~return_from:m
      { m with infra = { infra with code } }
      Nav.Infra
  in
  ( next,
    cmds
    @ [
        Cmd.Http_get
          { epoch = next.epoch; req = Cmd.Get_workspace_file { scope; path = peek.path } };
      ] )

let find_writable_runtime_field (schema : Wire_config.config_schema) =
  List.find_map
    (fun (sec : Wire_config.schema_section) ->
      List.find_map
        (fun (f : Wire_config.schema_field) ->
          let is_runtime_key =
            String.equal f.key "runtime"
            || String.equal f.key "runtime_id"
            || String.equal f.key "model"
            || String.equal f.key "default_route"
          in
          let is_string_like =
            match f.kind with
            | Wire_config.Field_string | Wire_config.Field_enum _ -> true
            | Wire_config.Field_bool
            | Wire_config.Field_int _
            | Wire_config.Field_float _
            | Wire_config.Field_text
            | Wire_config.Field_string_list
            | Wire_config.Field_structured
            | Wire_config.Field_secret ->
                false
          in
          if f.writable && is_runtime_key && is_string_like then Some f
          else None)
        sec.fields)
    schema.sections

let apply_model_selection ~now ~runtime_id (m : Model.t) =
  let m0 = { m with nav = { m.nav with overlay = None } } in
  let target_keeper =
    match Model.active_inspector m0 with
    | Some _ -> None
    | None ->
        if
          Nav.equal_workspace m0.nav.workspace Nav.Keepers
          && (m0.nav.pane_index >= 1 || Model.is_zoomed_active m0)
        then Model.selected_keeper_name m0
        else None
  in
  let direct_keeper_assignment =
    match target_keeper, Observed.to_option m0.runtime.runtime_config_raw with
    | Some keeper, Some meta ->
        let previous_runtime_id = List.assoc_opt keeper meta.assignments in
        let next =
          Model.with_toast ~now ~level:Model.Toast_info
            (Say.make
               ~ko:(Printf.sprintf "%s 런타임 변경 요청: %s" keeper runtime_id)
               ~en:(Printf.sprintf "Assigning runtime for %s -> %s" keeper runtime_id))
            m0
        in
        Some
          ( next
          , [
              Cmd.Http_post
                {
                  epoch = next.epoch;
                  req =
                    Cmd.Post_runtime_assignment
                      {
                        keeper_name = keeper;
                        runtime_id = Some runtime_id;
                        source_revision = Some meta.source_revision;
                        previous_runtime_id;
                      };
                };
            ] )
    | Some _, None | None, (Some _ | None) -> None
  in
  let staged_keeper_dry_run =
    match direct_keeper_assignment with
    | Some _ as direct -> direct
    | None -> (
        match target_keeper, Observed.to_option m0.config.schema with
    | Some keeper, Some schema
      when Config_store.equal_config_target schema.target
             (Wire_config.Target_keeper keeper) -> (
        match find_writable_runtime_field schema with
        | None -> None
        | Some fld -> (
            let config =
              m0.config
              |> Config_store.set_target (Wire_config.Target_keeper keeper)
              |> Config_store.set_tab Nav.Settings_keepers_companies
              |> Config_store.stage_patch ~full_key:fld.full_key
                   (Wire_config.Set_scalar
                      { table = fld.table; key = fld.key; value = runtime_id })
            in
            match Config_store.build_patch_request ~dry_run:true config with
            | Error _ -> None
            | Ok req ->
                let config = Config_store.mark_dry_run_loading config in
                let nav =
                  {
                    m0.nav with
                    overlay =
                      Some (Nav.Settings Nav.Settings_keepers_companies);
                    filter_focused = false;
                  }
                in
                let next =
                  { m0 with nav; config }
                  |> Model.with_toast ~now ~level:Model.Toast_info
                       (Say.make
                          ~ko:
                            (Printf.sprintf
                               "%s 런타임 변경 미리보기: %s (Ctrl+S 저장)"
                               keeper runtime_id)
                          ~en:
                            (Printf.sprintf
                               "Dry-run runtime switch for %s -> %s (Ctrl+S to \
                                save)"
                               keeper runtime_id))
                in
                Some
                  ( next
                  , [
                      Cmd.Http_post
                        { epoch = next.epoch; req = Cmd.Post_config_patch req };
                    ] )))
    | Some _, (Some _ | None) | None, (Some _ | None) -> None)
  in
  match staged_keeper_dry_run with
  | Some res -> res
  | None ->
      let config =
        m0.config
        |> Config_store.set_target Wire_config.Target_runtime
        |> Config_store.set_tab Nav.Settings_providers_models
        |> Config_store.set_search_query runtime_id
      in
      let next, view_cmds =
        Update_nav.open_overlay { m0 with config }
          (Nav.Settings Nav.Settings_providers_models)
      in
      let cmds =
        match view_cmds with
        | [] ->
            [
              Cmd.Http_get
                {
                  epoch = next.epoch;
                  req = Cmd.Get_config_schema Wire_config.Target_runtime;
                };
            ]
        | _ -> view_cmds
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:("설정에서 런타임 확인/변경: " ^ runtime_id)
             ~en:("Inspect/edit runtime in Settings: " ^ runtime_id))
          next
      , cmds )

let schema_has_field_key (config : Config_store.t) key =
  match Observed.to_option config.schema with
  | None -> false
  | Some s ->
      List.exists
        (fun (sec : Wire_config.schema_section) ->
          List.exists
            (fun (f : Wire_config.schema_field) -> String.equal f.full_key key)
            sec.fields)
        s.sections

let schema_field_by_key (config : Config_store.t) key =
  match Observed.to_option config.schema with
  | None -> None
  | Some s ->
      List.find_map
        (fun (sec : Wire_config.schema_section) ->
          List.find_opt
            (fun (f : Wire_config.schema_field) -> String.equal f.full_key key)
            sec.fields)
        s.sections

let op_of_schema_field_original (f : Wire_config.schema_field) =
  match f.value with
  | Wire_config.Val_string value ->
      Some (Wire_config.Set_scalar { table = f.table; key = f.key; value })
  | Wire_config.Val_bool value ->
      Some (Wire_config.Set_bool { table = f.table; key = f.key; value })
  | Wire_config.Val_int _
  | Wire_config.Val_float _
  | Wire_config.Val_string_list _
  | Wire_config.Val_structured _
  | Wire_config.Val_secret _
  | Wire_config.Val_null ->
      None

let apply_staged_tui_pref_if_needed ~now ~key (m : Model.t)
    (config : Config_store.t) : (Model.t * Cmd.t list) option =
  if not (Config_store.is_tui_pref_key key) then None
  else
    let op_opt, was_staged =
      match Config_store.String_map.find_opt key config.dirty_fields with
      | Some op -> (Some op, true)
      | None -> (
          (* Stepping a tui.* field back to its original schema value calls
             unstage_patch, so synthesize the original value op to live-revert
             theme/language/board_sort and persist via Post_tui_preference. *)
          match schema_field_by_key config key with
          | Some f -> (op_of_schema_field_original f, false)
          | None -> (None, false))
    in
    match op_opt with
    | None -> None
    | Some op ->
        let config1 =
          Config_store.apply_tui_pref_op ~observed_at:now ~full_key:key op config
        in
        let m1 = { m with config = config1 } in
        let m2, cmds =
          match op with
          | Wire_config.Set_scalar { value; _ } when String.equal key "tui.theme"
            -> (
              match Theme.preset_of_name value with
              | Some preset ->
                  ( { m1 with theme_preset = preset; cli_theme_override = false }
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_tui_preference
                              (Wire_config.Pref_theme
                                 (Some (Theme.preset_name preset)));
                        };
                    ] )
              | None -> (m1, []))
          | Wire_config.Set_scalar { value; _ }
            when String.equal key "tui.language" ->
              let lang =
                if String.equal (String.lowercase_ascii (String.trim value)) "en"
                then Say.Lang_en
                else Say.Lang_ko
              in
              ( { m1 with lang; cli_lang_override = false }
              , [
                  Cmd.Http_post
                    {
                      epoch = m.epoch;
                      req =
                        Cmd.Post_tui_preference (Wire_config.Pref_language lang);
                    };
                ] )
          | Wire_config.Set_scalar { value; _ }
            when String.equal key "tui.board_sort" -> (
              match Wire_board.board_sort_of_string value with
              | Some sort ->
                  let norm = Wire_board.board_sort_to_string sort in
                  ( {
                      m1 with
                      knowledge =
                        Knowledge_board_store.set_board_sort sort m1.knowledge;
                    }
                  , [
                      Cmd.Http_post
                        {
                          epoch = m.epoch;
                          req =
                            Cmd.Post_tui_preference
                              (Wire_config.Pref_board_sort norm);
                        };
                    ] )
              | None -> (m1, []))
          | Wire_config.Set_scalar _
          | Wire_config.Set_bool _
          | Wire_config.Set_int _
          | Wire_config.Set_float _
          | Wire_config.Set_string_array _
          | Wire_config.Remove_key _ ->
              (m1, [])
        in
        let persisted_live = cmds <> [] in
        let config2 =
          if persisted_live then
            (* Live Post_tui_preference updates are already persisted (and their
               in-memory schema value was updated by apply_tui_pref_op), so
               unstage them to prevent a false Esc discard trap. *)
            if was_staged then Config_store.unstage_patch ~full_key:key m2.config
            else m2.config
          else if (not was_staged) || schema_has_field_key m2.config key then
            m2.config
          else Config_store.unstage_patch ~full_key:key m2.config
        in
        Some
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"TUI 환경설정이 적용되었습니다"
                 ~en:"TUI preference updated")
              { m2 with config = config2 }
          , cmds )

let rbac_denied_toast ~now reason (m : Model.t) =
  ( Model.with_toast ~now ~level:Model.Toast_warning
      (Rbac.deny_reason_say reason) m
  , [] )

let save_settings_config ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed -> (
      match Config_store.build_patch_request ~dry_run:false m.config with
      | Ok req ->
          let config = Config_store.mark_save_in_flight m.config in
          ( { m with config }
          , [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_config_patch req } ] )
      | Error reason ->
          ( Model.with_toast ~now ~level:Model.Toast_warning (Say.literal reason) m
          , [] ))

let dry_run_settings_config ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed -> (
      match Config_store.build_patch_request ~dry_run:true m.config with
      | Ok req ->
          let config = Config_store.mark_dry_run_loading m.config in
          ( { m with config }
          , [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_config_patch req } ] )
      | Error reason ->
          ( Model.with_toast ~now ~level:Model.Toast_info (Say.literal reason) m
          , [] ))

let dry_run_keeper_config ~now (m : Model.t) =
  if Config_store.dirty_count m.config > 0 then dry_run_settings_config ~now m
  else
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:"변경된 필드가 없습니다 ([←→] 값 변경 · [Enter] 편집)"
           ~en:"No staged changes ([←→] cycle · [Enter] edit)")
        m
    , [] )

let step_artifact_revision ~now ~delta (m : Model.t) =
  match Knowledge_documents_store.artifact_revision_step ~delta m.knowledge with
  | Some (id, rev) ->
      let knowledge =
        Knowledge_documents_store.set_pending_artifact_revision (Some (id, Some rev))
          m.knowledge
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:(Printf.sprintf "산출물 리비전 r%d 불러오는 중..." rev)
             ~en:(Printf.sprintf "Loading artifact revision r%d..." rev))
          { m with knowledge }
      , [
          Cmd.Http_get
            {
              epoch = m.epoch;
              req = Cmd.Get_artifact_detail { id; revision = Some rev };
            };
          Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_artifact_checks };
        ] )
  | None -> (m, [])

let step_settings_pane_lr ~now (m : Model.t) (dir : Keymap.move_dir) =
  let two_pane = Config_store.is_two_pane_width ~cols:m.viewport.cols in
  let cfg0 =
    if not two_pane then
      Config_store.set_pane Config_store.Pane_inspector m.config
    else m.config
  in
  match cfg0.settings_pane with
  | Config_store.Pane_tree ->
      let config =
        match dir with
        | Keymap.Left -> Config_store.collapse_or_leave cfg0
        | Keymap.Right -> Config_store.expand_or_enter cfg0
        | Keymap.Up
        | Keymap.Down
        | Keymap.Page_up
        | Keymap.Page_down
        | Keymap.Home
        | Keymap.End ->
            cfg0
      in
      let nav = { m.nav with overlay = Some (Nav.Settings config.active_tab) } in
      ({ m with nav; config }, [])
  | Config_store.Pane_inspector -> (
      let cfg0 = sync_settings_live_tui m cfg0 in
      let delta =
        match dir with
        | Keymap.Left -> -1
        | Keymap.Right -> 1
        | Keymap.Up
        | Keymap.Down
        | Keymap.Page_up
        | Keymap.Page_down
        | Keymap.Home
        | Keymap.End ->
            0
      in
      let sel_key_opt =
        Option.map
          (fun (f : Wire_config.schema_field) -> f.full_key)
          (Config_store.selected_field cfg0)
      in
      match Config_store.step_selected_field ~delta cfg0 with
      | Ok (config, true) -> (
          match
            Option.bind sel_key_opt (fun key ->
                apply_staged_tui_pref_if_needed ~now ~key m config)
          with
          | Some res -> res
          | None -> ({ m with config }, []))
      | Ok (_, false) ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make
                 ~ko:"[Enter] 키로 텍스트 편집 · [Tab] 트리로 이동"
                 ~en:"Press [Enter] to edit text · [Tab] for tree")
              { m with config = cfg0 }
          , [] )
      | Error reason ->
          ( Model.with_toast ~now ~level:Model.Toast_info (Say.literal reason)
              { m with config = cfg0 }
          , [] ))

(* The route refuses a Goal transition that does not name the workspace the
   operator saw. Until [/health] has named it there is nothing true to name,
   so the key posts nothing and says why. *)
let request_goal_transition ~now (m : Model.t) ~level ~toast
    (g : Wire_goals.goal) action =
  match Update_nav.expected_workspace_of m with
  | Some expected_workspace ->
      ( Model.with_toast ~now ~level toast m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req =
                Cmd.Post_goal_transition
                  { goal_id = g.id; action; note = None; expected_workspace };
            };
        ] )
  | None ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:"목표 상태를 바꾸려면 서버 워크스페이스 정보가 필요합니다"
             ~en:"Goal transitions need the server workspace identity")
          m
      , [] )

let goal_action_on_approve ~now (m : Model.t) (g : Wire_goals.goal) =
  match g.phase with
  | Wire_goals.Awaiting_confirmation -> (
      let rev_opt =
        match g.criterion_revision with
        | Some r when not (String.equal (String.trim r) "") -> Some (String.trim r)
        | Some _ | None -> None
      in
      let ws_opt = m.server_identity.workspace in
      let inst_opt =
        match m.server_identity.observer_instance_id with
        | Some id when not (String.equal (String.trim id) "") ->
            Some (String.trim id)
        | Some _ | None -> None
      in
      match rev_opt, ws_opt, inst_opt with
      | Some criterion_revision, Some _, Some _ ->
          open_goal_confirmation_proof_modal m ~goal_id:g.id ~criterion_revision
      | _ ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:
                   "완료 확정에는 서버 발급 증명(criterion_revision / 워크스페이스 \
                    / 런타임 인스턴스)이 필요합니다"
                 ~en:
                   "Goal confirmation requires loaded server identity \
                    (criterion_revision / workspace / runtime instance)")
              m
          , [] ))
  | Wire_goals.Executing ->
      request_goal_transition ~now m ~level:Model.Toast_info
        ~toast:
          (Say.make
             ~ko:("목표 완료 검증 요청: " ^ g.title)
             ~en:("Requesting goal completion verification: " ^ g.title))
        g Wire_goals.Request_complete
  | Wire_goals.Verifying ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"목표가 현재 검증 진행 중입니다"
             ~en:"Goal is already verifying")
          m
      , [] )
  | Wire_goals.Paused _ ->
      request_goal_transition ~now m ~level:Model.Toast_info
        ~toast:
          (Say.make ~ko:("목표 재개 요청: " ^ g.title) ~en:("Resuming goal: " ^ g.title))
        g Wire_goals.Resume
  | Wire_goals.Blocked _ ->
      request_goal_transition ~now m ~level:Model.Toast_info
        ~toast:
          (Say.make ~ko:("목표 차단 해제: " ^ g.title) ~en:("Unblocking goal: " ^ g.title))
        g Wire_goals.Unblock
  | Wire_goals.Completed | Wire_goals.Dropped ->
      request_goal_transition ~now m ~level:Model.Toast_info
        ~toast:
          (Say.make ~ko:("목표 재개(Reopen): " ^ g.title) ~en:("Reopening goal: " ^ g.title))
        g Wire_goals.Reopen

let goal_action_on_stop ~now (m : Model.t) (g : Wire_goals.goal) =
  match g.phase with
  | Wire_goals.Paused _ ->
      Update_nav.open_inline_modal m (Nav.Goal_drop g.id)
  | Wire_goals.Executing
  | Wire_goals.Verifying
  | Wire_goals.Awaiting_confirmation
  | Wire_goals.Blocked _ ->
      request_goal_transition ~now m ~level:Model.Toast_info
        ~toast:
          (Say.make ~ko:("목표 일시정지 요청: " ^ g.title) ~en:("Pausing goal: " ^ g.title))
        g Wire_goals.Pause
  | Wire_goals.Completed | Wire_goals.Dropped ->
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"이미 종료된 목표입니다 ([a] 재개)"
             ~en:"Goal is already terminal ([a] to reopen)")
          m
      , [] )

let upvote_board_target ~now (m : Model.t) =
  match selected_board_post_for_crud m with
  | None -> (m, [])
  | Some p ->
      if
        Model.is_board_detail_active m
        && m.knowledge.thread_view = Knowledge_state.Thread_comments
      then
        match thread_vote_target ~post_id:p.id m.knowledge with
        | Some (Knowledge_state.Vote_comment { post_id; comment_id }) ->
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"추천 전송 중..." ~en:"Submitting upvote...")
                m
            , [
                Cmd.Http_post
                  {
                    epoch = m.epoch;
                    req =
                      Cmd.Post_board_comment_vote
                        { post_id; comment_id; direction = `Up };
                  };
              ] )
        | Some (Knowledge_state.Vote_post post_id) ->
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:("추천 전송: " ^ p.title) ~en:("Upvoting: " ^ p.title))
                m
            , [
                Cmd.Http_post
                  {
                    epoch = m.epoch;
                    req = Cmd.Post_board_vote { post_id; direction = `Up };
                  };
              ] )
        | None -> (m, [])
      else
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make ~ko:("추천 전송: " ^ p.title) ~en:("Upvoting: " ^ p.title))
            m
        , [
            Cmd.Http_post
              {
                epoch = m.epoch;
                req = Cmd.Post_board_vote { post_id = p.id; direction = `Up };
              };
          ] )

let toggle_board_pin ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed -> (
      match selected_board_post_for_crud m with
  | Some p ->
      let next_pinned = not p.pinned in
      let toast =
        if next_pinned then
          Say.make ~ko:("게시글 고정 요청: " ^ p.title)
            ~en:("Pinning post: " ^ p.title)
        else
          Say.make ~ko:("게시글 고정 해제 요청: " ^ p.title)
            ~en:("Unpinning post: " ^ p.title)
      in
      ( Model.with_toast ~now ~level:Model.Toast_info toast m
      , [
          Cmd.Http_post
            {
              epoch = m.epoch;
              req = Cmd.Post_board_pin { post_id = p.id; pinned = next_pinned };
            };
        ] )
  | None -> (m, []))

let dismiss_keeper_chat_errors ~now ~keeper (m : Model.t) =
  let drafts, removed = Drafts.dismiss_notices_for_keeper ~keeper m.drafts in
  let had_err_stream =
    match Fleet_state.String_map.find_opt keeper m.fleet.chat_streams with
    | Some b -> (not b.active) && Option.is_some b.last_error
    | None -> false
  in
  let fleet = Fleet_chat_stream.clear_inactive_chat_stream_error ~keeper m.fleet in
  if removed > 0 || had_err_stream then
    let count = Int.max 1 removed in
    ( Model.with_toast ~now ~level:Model.Toast_info
        (Say.make
           ~ko:(Printf.sprintf "전송 알림 %d건 닫힘" count)
           ~en:(Printf.sprintf "Dismissed %d transmission notice(s)" count))
        { m with drafts; fleet }
    , [] )
  else (m, [])

let artifact_search_match_lines (m : Model.t) (a : Wire_artifacts.artifact_entry) =
  let q = String.trim m.knowledge.artifact_search_query in
  if String.equal q "" then []
  else
    let detail_opt = Knowledge_documents_store.artifact_detail_for_entry a m.knowledge in
    let raw_opt =
      match detail_opt with
      | Some d when not (String.equal d.content "") -> Some d.content
      | Some _ | None -> None
    in
    match raw_opt with
    | None -> []
    | Some raw -> (
        let theme = Theme.of_preset m.theme_preset in
        let bp =
          match m.breakpoint with
          | Model.Wide -> Masc_tui_ui.Layout.Wide
          | Model.Standard -> Masc_tui_ui.Layout.Standard
          | Model.Compact -> Masc_tui_ui.Layout.Compact
          | Model.Micro -> Masc_tui_ui.Layout.Micro
        in
        let br =
          Rect.make ~x:0 ~y:0 ~w:(Model.inner_body_width m)
            ~h:(Model.inner_body_height m)
        in
        let body_after_bar =
          match
            Masc_tui_ui.Layout.split_v br
              [ Masc_tui_ui.Layout.Fixed 1; Masc_tui_ui.Layout.Flex 1 ]
          with
          | [ _; b ] -> b
          | _ -> br
        in
        let right_rect =
          if Model.is_zoomed_active m then body_after_bar
          else
            let left_ratio =
              Model.effective_split_ratio_for_width ~total_w:body_after_bar.w
                ~base:0.44 m
            in
            snd
              (Masc_tui_ui.Layout.adaptive_split_2 ~stack_on_compact:true
                 ~left_ratio ~top_ratio:0.48 bp body_after_bar)
        in
        let inner_w = max 0 (right_rect.w - 2) in
        let pad_x = Masc_tui_ui.Layout.card_pad_x_for_width bp inner_w in
        let width = max 1 (inner_w - (2 * pad_x)) in
        let is_json = Knowledge_documents_store.is_json_artifact a in
        match
          (m.knowledge.artifact_view_mode, Wire_artifacts.artifact_format_of_entry a)
        with
        | `Document, `Html ->
            Masc_tui_ui.Html_doc.search_match_lines ~theme ~width ~lang:m.lang
              ~query:q raw
        | `Document, `Markdown when is_json ->
            let lines = Update_nav.artifact_json_wrapped_lines ~width raw in
            let needle = String.lowercase_ascii q in
            let acc = ref [] in
            List.iteri
              (fun i ln ->
                if Store_scroll.contains_ci ~needle ln then acc := i :: !acc)
              lines;
            List.rev !acc
        | `Document, `Markdown ->
            let lines = Masc_tui_ui.Markdown.render_lines ~width ~theme raw in
            let needle = String.lowercase_ascii q in
            let acc = ref [] in
            List.iteri
              (fun i (ln : Masc_tui_ui.Markdown.rendered_line) ->
                let txt =
                  ln.spans
                  |> List.map (fun (s : Masc_tui_ui.Markdown.styled_span) ->
                         s.text)
                  |> String.concat ""
                in
                if Store_scroll.contains_ci ~needle txt then acc := i :: !acc)
              lines;
            List.rev !acc
        | `Raw_source, (`Html | `Markdown) ->
            let lines = String.split_on_char '\n' raw in
            let needle = String.lowercase_ascii q in
            let acc = ref [] in
            List.iteri
              (fun i ln ->
                if Store_scroll.contains_ci ~needle ln then acc := i :: !acc)
              lines;
            List.rev !acc)

let step_artifact_search ~now ~delta (m : Model.t) =
  match active_artifact_target m with
  | None -> (m, [])
  | Some art -> (
      let matches = artifact_search_match_lines m art in
      match matches with
      | [] ->
          ( Model.with_toast ~now ~level:Model.Toast_info
              (Say.make ~ko:"검색 결과가 없습니다" ~en:"No search matches")
              m
          , [] )
      | _ ->
          let knowledge0 =
            Knowledge_documents_store.step_artifact_search_match ~delta
              ~match_count:(List.length matches) m.knowledge
          in
          let line_idx =
            Option.value ~default:0
              (List.nth_opt matches knowledge0.artifact_search_match_idx)
          in
          let max_scroll = Update_nav.knowledge_detail_max_scroll m in
          let detail_scroll_offset =
            Store_scroll.clamp_scroll ~max_scroll line_idx
          in
          let knowledge = { knowledge0 with detail_scroll_offset } in
          ({ m with knowledge }, []))

let focus_composer_for_slash (m : Model.t) =
  let cur = (Drafts.current_draft m.drafts).text in
  let drafts =
    if String.equal (String.trim cur) "" then
      m.drafts |> Drafts.set_focus true |> Drafts.set_current_text "/"
    else Drafts.set_focus true m.drafts
  in
  ({ m with nav = { m.nav with filter_focused = false }; drafts }, [])

let open_wardrobe_gift_windows (m : Model.t) =
  match active_wardrobe_target m with
  | Some target -> (m, [ Cmd.Open_keeper_gift_windows target.keeper ])
  | None -> (m, [])

let toggle_shop_receipts (m : Model.t) =
  match active_wardrobe_target m with
  | None -> m, []
  | Some target ->
    match Work_store.receipt_book_for target m.work with
    | Some _ -> { m with work = { m.work with receipt_book = None } }, []
    | None ->
      let book : Work_store.receipt_book = { buyer = target; receipts = Observed.unreported; selected_receipt = None; next_before_seq = None } in
      let next = { m with work = { m.work with receipt_book = Some book } } in
      next, [Cmd.Http_get { epoch = m.epoch;
        req = Cmd.Get_shop_receipts { target; generation = m.work.receipt_generation + 1; before_seq = None } }]

let set_personal_memory (m : Model.t) personal_memory =
  { m with personal_memory }

(* Esc steps back once: from the confirmation to the list, then out. *)
let back_out_of_personal_memory (m : Model.t) =
  if Model.personal_memory_confirming m then
    set_personal_memory m
      (Personal_memory_store.cancel_confirmation m.personal_memory)
  else set_personal_memory m (Personal_memory_store.close m.personal_memory)

let begin_personal_memory_confirmation ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed ->
      ( set_personal_memory m
          (Personal_memory_store.begin_confirmation m.personal_memory)
      , [] )

(* The second step of a retraction: the typed reason goes with the exact id.
   A blank reason sends nothing. *)
let send_personal_memory_retraction ~now (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed -> (
      let plan_id = "tui-retract-" ^ Random_id.uuid_v7 () in
      match Personal_memory_store.send ~plan_id m.personal_memory with
      | Some (personal_memory, request) ->
          ( set_personal_memory m personal_memory
          , [ Cmd.Http_post
                { epoch = m.epoch
                ; req = Cmd.Post_keeper_personal_memory_retraction request
                }
            ] )
      | None ->
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make ~ko:"철회 사유를 입력하세요"
                 ~en:"Type a reason for the retraction")
              m
          , [] ))

let request_keeper_interrupt ?(from_escape = false) ~now ~keeper ~target
    (m : Model.t) =
  match Rbac.decide m.auth_session Rbac.Workspace_write with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed ->
  let fleet0, drafts =
    match target with
    | `Turn_token interrupt_token ->
        (Fleet_turn_interrupts.mark_turn_interrupting ~keeper ~interrupt_token m.fleet, m.drafts)
    | `Operation_id operation_id ->
        ( Fleet_turn_interrupts.set_operation_interrupting ~keeper ~operation_id
            ~interrupting:true m.fleet
        , Drafts.set_operation_interrupting ~now ~keeper ~operation_id
            ~interrupting:true m.drafts )
  in
  let fleet =
    if not from_escape then fleet0
    else
      match target with
      | `Turn_token interrupt_token ->
          Fleet_turn_interrupts.mark_esc_interrupt_attempted_turn ~keeper ~interrupt_token
            fleet0
      | `Operation_id operation_id ->
          Fleet_turn_interrupts.mark_esc_interrupt_attempted_op ~keeper ~operation_id
            fleet0
  in
  ( Model.with_toast ~now ~level:Model.Toast_warning
      (Say.make
         ~ko:("키퍼 턴 중단 요청 전송: " ^ keeper)
         ~en:("Interrupt requested for keeper turn: " ^ keeper))
      { m with fleet; drafts }
  , [
      Cmd.Http_post
        {
          epoch = m.epoch;
          req = Cmd.Post_keeper_turn_interrupt { keeper; target };
        };
    ] )

let expected_ws_pair (m : Model.t) =
  Option.map
    (fun (ws : Wire_common.expected_workspace) -> (ws.base_path, ws.masc_root))
    (Update_nav.expected_workspace_of m)

let dispatch_keeper_lifecycle ~now ~op ~toast ~include_expected_workspace
    (m : Model.t) keeper =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Denied reason -> rbac_denied_toast ~now reason m
  | Rbac.Allowed ->
  let expected_workspace =
    if include_expected_workspace then expected_ws_pair m else None
  in
  let req_seq, m1 = Model.next_keeper_lifecycle_seq m in
  ( Model.with_toast ~now ~level:Model.Toast_info toast m1
  , [
      Cmd.Http_post
        {
          epoch = m1.epoch;
          req =
            Cmd.Post_keeper_lifecycle
              {
                keeper;
                op;
                expected_workspace;
                req_seq;
                modal_submission_id = None;
              };
        };
    ] )

let dispatch_keeper_boot ~now ~name (m : Model.t) =
  dispatch_keeper_lifecycle ~now ~op:Wire_fleet.Keeper_boot
    ~toast:
      (Say.make
         ~ko:(Printf.sprintf "%s 온라인 부팅 요청 전송..." name)
         ~en:(Printf.sprintf "Booting %s online..." name))
    ~include_expected_workspace:true m name

let dispatch_keeper_wakeup ~now ~name (m : Model.t) =
  dispatch_keeper_lifecycle ~now ~op:Wire_fleet.Keeper_wakeup
    ~toast:
      (Say.make
         ~ko:(Printf.sprintf "%s 깨우기 요청 전송..." name)
         ~en:(Printf.sprintf "Waking %s..." name))
    ~include_expected_workspace:true m name

let dispatch_keeper_pause ~now ~name (m : Model.t) =
  dispatch_keeper_lifecycle ~now ~op:Wire_fleet.Keeper_pause
    ~toast:
      (Say.make
         ~ko:(Printf.sprintf "%s 일시정지 요청 전송..." name)
         ~en:(Printf.sprintf "Pausing %s..." name))
    ~include_expected_workspace:true m name

let dispatch_keeper_resume ~now ~name (m : Model.t) =
  let operator_operation_id, m1 =
    Model.get_or_create_resume_op_id ~keeper:name m
  in
  dispatch_keeper_lifecycle ~now
    ~op:(Wire_fleet.Keeper_resume { operator_operation_id })
    ~toast:
      (Say.make
         ~ko:(Printf.sprintf "%s 재개(온라인) 요청 전송..." name)
         ~en:(Printf.sprintf "Resuming %s online..." name))
    ~include_expected_workspace:true m1 name

let dispatch_keeper_shutdown ~now ~name (m : Model.t) =
  let m_cleared = { m with keeper_stop_armed = None } in
  dispatch_keeper_lifecycle ~now ~op:Wire_fleet.Keeper_shutdown
    ~toast:
      (Say.make
         ~ko:(Printf.sprintf "%s 중지(오프라인) 요청 전송..." name)
         ~en:(Printf.sprintf "Shutting down %s..." name))
    ~include_expected_workspace:true m_cleared name

(* [U] cuts a connection. One press only asks; the request goes out on a second
   press on the same target while the window is open. *)
let unbind_on_second_press ~now ~target ~ask ~sent ~req (m : Model.t) =
  if Model.unbind_is_armed ~now target m then
    ( Model.with_toast ~now ~level:Model.Toast_info sent
        { m with unbind_armed = None }
    , [ Cmd.Http_post { epoch = m.epoch; req } ] )
  else
    ( Model.with_toast ~now ~duration_s:Model.unbind_arm_window_s
        ~level:Model.Toast_warning ask
        { m with unbind_armed = Some (target, now) }
    , [] )

(* The server keeps one state from before a restore. A second restore sent while
   the first is still at work would leave nothing of the state from before both. *)
let restore_preset ~now ~name (m : Model.t) =
  match Runtime_store.restore_out m.runtime with
  | Some out ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:("앞의 복원이 아직 끝나지 않았습니다: " ^ out)
             ~en:("The last restore is not done yet: " ^ out))
          m
      , [] )
  | None ->
      let runtime =
        { m.runtime with
          preset_restore = Some (name, Runtime_store.Restore_sent) }
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make
             ~ko:("프리셋 복원 중 (자동 백업 _autosave): " ^ name)
             ~en:("Restoring preset (autosaving _autosave): " ^ name))
          { m with runtime }
      , [
          Cmd.Http_post
            { epoch = m.epoch; req = Cmd.Post_preset_restore { name } };
        ] )

(* [a] restores a preset. The first press opens its detail, which says what a
   restore does and asks. The request goes out on a second press there, once the
   detail is read. *)
let restore_preset_on_second_press ~now ~name (m : Model.t) =
  let on_top preset_restore =
    { m.runtime with preset_restore; detail_scroll_offset = 0 }
  in
  if
    Option.is_some (Runtime_store.restore_out m.runtime)
    || Model.asks_to_restore_preset m
       && Option.is_some (Runtime_store.preset_detail_for ~name m.runtime)
  then restore_preset ~now ~name { m with runtime = on_top m.runtime.preset_restore }
  else
    let opened =
      { m with
        nav = { m.nav with pane_index = 1; sidebar_focused = false };
        runtime = on_top (Some (name, Runtime_store.Restore_asked));
      }
    in
    if Model.asks_to_restore_preset opened then
      ( opened
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_preset_show { name } } ]
      )
    else
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:"상세를 띄울 자리가 없습니다. 창을 넓혀 주세요"
             ~en:"There is no room for the detail. Widen the window")
          m
      , [] )

let dispatch_keeper_smart_wake ~now ~name (m : Model.t) =
  match Fleet_state.find_keeper ~name m.fleet with
  | Some k when k.paused -> dispatch_keeper_resume ~now ~name m
  | Some k when not k.keepalive_running -> dispatch_keeper_boot ~now ~name m
  | Some _ -> dispatch_keeper_wakeup ~now ~name m
  | None -> dispatch_keeper_boot ~now ~name m

let dispatch_keeper_up ~now ~name (m : Model.t) =
  match Fleet_state.find_keeper ~name m.fleet with
  | Some k when k.paused -> dispatch_keeper_resume ~now ~name m
  | Some _ | None -> dispatch_keeper_boot ~now ~name m

let missing_lifecycle_keeper_usage ~now ~cmd (m : Model.t) =
  ( Model.with_toast ~now ~level:Model.Toast_warning
      (Say.make
         ~ko:
           (Printf.sprintf
              "사용법: %s <keeper> (또는 키퍼를 선택한 뒤 실행)" cmd)
         ~en:(Printf.sprintf "Usage: %s <keeper> (or select a Keeper first)" cmd))
      m
  , [] )

let tools_mode_toast = function
  | Slash.Tools_compact ->
      Say.make ~ko:"도구: 축약" ~en:"Tools: compact"
  | Slash.Tools_results ->
      Say.make ~ko:"도구: 결과 펼침" ~en:"Tools: results"
  | Slash.Tools_full ->
      Say.make ~ko:"도구: 전체 펼침" ~en:"Tools: full"

let finalize_tools_mode_change ~now ~prev_mode (m : Model.t) =
  let allow_next_page =
    Slash.equal_tools_mode prev_mode Slash.Tools_results
    && Slash.equal_tools_mode m.fleet.chat_tools_mode Slash.Tools_full
  in
  let m =
    Model.with_toast ~now ~level:Model.Toast_info
      (tools_mode_toast m.fleet.chat_tools_mode) m
  in
  View_fetches.hydrate_chat_tool_results ~allow_next_page m

let apply_slash_tools ~now mode_opt (m : Model.t) =
  let prev_mode = m.fleet.chat_tools_mode in
  let fleet =
    match mode_opt with
    | None -> Fleet_transcript_view.cycle_tools_mode m.fleet
    | Some mode -> Fleet_transcript_view.set_tools_mode mode m.fleet
  in
  finalize_tools_mode_change ~now ~prev_mode { m with fleet }

let apply_toggle_turn_details ~now (m : Model.t) =
  let prev_mode = m.fleet.chat_tools_mode in
  let fleet = Fleet_transcript_view.toggle_turn_details m.fleet in
  finalize_tools_mode_change ~now ~prev_mode { m with fleet }

let missing_composer_choice ~now m =
  Model.with_toast ~now ~level:Model.Toast_warning
    (Say.make ~ko:"선택한 추천 항목이 없어졌어요. 다시 선택하거나 초안을 수정하세요."
       ~en:"The selected suggestion is unavailable. Choose again or edit the draft.") m
