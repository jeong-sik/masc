open Masc_tui_core
open Masc_tui_protocol

let on_runtime f (m : Model.t) = { m with runtime = f m.runtime }

let on_config f (m : Model.t) = { m with config = f m.config }

(* What a restore may have changed is read again: the prompts, the list, which
   holds its [_autosave], and the detail, which compares the preset with the
   settings as they are. The answer of the list reads the detail. *)
let after_preset_restore ~name restore (m : Model.t) =
  let runtime =
    {
      m.runtime with
      prompts_catalog = Observed.invalidate m.runtime.prompts_catalog;
      presets_listing = Observed.invalidate m.runtime.presets_listing;
      preset_detail = Observed.absent;
      preset_restore = Some (name, restore);
      runtime_resolved = Observed.invalidate m.runtime.runtime_resolved;
    }
  in
  ( { m with runtime }
  , [
      Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_prompts };
      Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_presets };
    ] )

let tui_preference ~now ~submission result (m : Model.t) =
  match Preference_writes.settle submission result m.config.preference_writes with
  | None -> m, []
  | Some (preference_writes, step) ->
      let config = { m.config with preference_writes;
        preferences = Observed.invalidate m.config.preferences } in
      let next = { m with config } in
      let refresh =
        Cmd.Http_get { epoch = m.epoch;
          req = Cmd.Get_tui_preferences (Preference_writes.generation preference_writes) }
      in
      match step with
      | Send request ->
          next, [ Cmd.Http_post { epoch = m.epoch; req = Cmd.Post_tui_preference request } ]
      | Confirmed { disk_unconfirmed; lock_unconfirmed } ->
          let level, notice = match disk_unconfirmed, lock_unconfirmed with
            | false, false ->
                Model.Toast_success, Say.make ~ko:"TUI 설정 저장 확인" ~en:"Preferences confirmed"
            | true, false ->
                Model.Toast_warning, Say.make ~ko:"TUI 설정 반영됨 · 디스크 저장 미확인"
                  ~en:"Preferences applied · durability unconfirmed"
            | false, true ->
                Model.Toast_warning, Say.make ~ko:"TUI 설정 반영됨 · 파일 잠금 해제 미확인"
                  ~en:"Preferences applied · lock release unconfirmed"
            | true, true ->
                Model.Toast_warning, Say.make ~ko:"TUI 설정 반영됨 · 디스크 저장과 파일 잠금 해제 미확인"
                  ~en:"Preferences applied · durability and lock release unconfirmed"
          in
          Model.with_toast ~now ~level notice next, [ refresh ]
      | Unconfirmed { error; unsent } ->
          let context = Say.make ~ko:"TUI 설정 저장" ~en:"Save TUI preferences" in
          let next, cmds =
            Update_incident.record_http_incident ~now ~source:Health.Source_client_http
              ~context error next
          in
          let notice =
            match Msg.write_outcome error with
            | Msg.Write_refused -> Say.make ~ko:"TUI 설정 저장 거절됨" ~en:"Preference save refused"
            | Msg.Write_unknown -> Say.make ~ko:"TUI 설정 저장 미확인" ~en:"Preference save unconfirmed"
          in
          let notice =
            if not unsent then notice
            else Say.concat ~sep:" · "
              [ notice; Say.make ~ko:"대기 중인 변경은 전송하지 않았습니다"
                          ~en:"Queued changes were not sent" ]
          in
          Model.with_toast ~now ~level:Model.Toast_warning notice next, cmds @ [ refresh ]

let tui_preferences ~now ~generation
    (result : (Wire_config.tui_preferences, Msg.http_error) result) (m : Model.t) =
  if not (Preference_writes.accepts_read ~generation m.config.preference_writes) then m, []
  else match result with
  | Ok prefs ->
      let preference_writes, as_confirmed, preview =
        Preference_writes.observe prefs m.config.preference_writes
      in
      let config =
        Config_store.apply_preferences ~observed_at:now prefs { m.config with preference_writes }
      in
      let lang =
        if m.cli_lang_override then m.lang
        else Option.value prefs.language ~default:(Option.value preview.prior_language ~default:m.lang)
      in
      let theme_preset =
        if m.cli_theme_override then m.theme_preset
        else
          Option.bind prefs.theme Theme.preset_of_name
          |> Option.value ~default:(Option.value preview.prior_theme ~default:m.theme_preset)
      in
      let apply_sort sort =
        if Wire_board.equal_board_sort sort m.knowledge.board_sort_by then m.knowledge
        else Knowledge_board_store.set_board_sort sort m.knowledge
      in
      let knowledge =
        match preview.board, config.saved_board_sort with
        | Preference_writes.Saving previous, saved ->
            (* The old value is still authoritative after a refused write.
               If the server has no key, restore the pre-edit order. *)
            apply_sort (Option.value saved ~default:previous)
        | Local_choice, _ -> m.knowledge
        | No_preview, Some sort
          when not (Option.equal Wire_board.equal_board_sort (Some sort) m.config.saved_board_sort) ->
            apply_sort sort
        | No_preview, (Some _ | None) -> m.knowledge
      in
      let config =
        Config_store.sync_live_tui_values ~theme_preset ~lang
          ~board_sort:(Wire_board.board_sort_to_string knowledge.board_sort_by) config
      in
      let next = { m with config; lang; theme_preset; knowledge } in
      let next =
        if as_confirmed then next
        else Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make ~ko:"지금 읽은 설정이 저장 직후의 값과 다릅니다."
             ~en:"The current preferences differ from the confirmed changes.") next
      in
      (next, View_fetches.board_reads_for_new_filter ~before:m next)
  | Error err ->
      Update_reply_failure.read_err_reply ~now
        ~fail:
          (fun { settle_failed_read } ->
            (on_config (fun (x : Config_store.t) ->
               { x with preferences = settle_failed_read x.preferences })))
        ~source:Health.Source_client_http ~ko:"TUI 설정 조회"
        ~en:"TUI preferences fetch" err m

let config_schema ~now ~(target : Wire_config.config_target) ~(meta : (string * Wire_config.field_entity_meta) list)
    (result : (Wire_config.config_schema, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok schema ->
      ( {
          m with
          config =
            Config_store.apply_schema ~field_meta:meta ~observed_at:now schema
              m.config;
        }
      , [] )
  | Error err ->
      if Config_store.equal_config_target target m.config.target then
        Update_reply_failure.read_err_reply ~now
          ~fail:
            (fun { settle_failed_read } ->
              (on_config (fun (x : Config_store.t) ->
                 { x with schema = settle_failed_read x.schema })))
          ~source:Health.Source_client_http ~ko:"설정 스키마 조회"
          ~en:"Config schema fetch" err m
      else
        Update_reply_failure.stale_err_reply ~now
          ~source:Health.Source_client_http ~ko:"설정 스키마 조회"
          ~en:"Config schema fetch" err m

let invalid_field = function
  | Msg.Http_error { status = 422; api_error = Some { code; field; _ }; _ }
    when Wire_common.equal_api_error_code code Validation_failed -> field
  | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ -> None

(* A save may finish while more edits are being made. Only move the cursor
   when the operator still has the submitted creation form on screen. *)
let focus_creation_error (patch : Wire_config.patch_request) field (m : Model.t) =
  match field with
  | Some full_key
    when Config_store.equal_config_target patch.target Target_keeper_create
         && Option.equal Nav.equal_overlay m.nav.overlay (Some (Nav.Settings m.config.active_tab))
         && not m.nav.filter_focused
         && Config_store.build_patch_request ~dry_run:patch.dry_run m.config = Ok patch -> (
      match Config_store.focus_correction ~full_key m.config with
      | None -> m
      | Some config ->
          let nav = { m.nav with overlay = Some (Nav.Settings config.active_tab) } in
          { m with nav; config })
  | Some _ | None -> m

let config_patch ~now ~(submission : Cmd.config_submission)
    (result : (Wire_config.patch_response, Msg.http_error) result) (m : Model.t) =
  let { Wire_config.target; keeper_name; dry_run; ops; _ } = submission.patch in
  (* A preview describes every edit against one file revision. A save can
     still acknowledge a subset while more edits arrive. For creation the
     Keeper name travels outside those edits. *)
  let same_draft =
    if dry_run then
      Config_store.awaits_preview ~generation:submission.preview_generation submission.patch m.config
    else
      match target with
      | Target_keeper_create -> Option.equal String.equal keeper_name (Some m.config.new_keeper_name)
      | Target_keeper _ | Target_runtime -> true
  in
  let label message =
    match target, keeper_name with
    | Target_keeper_create, Some name -> Say.concat ~sep:" · " [ Say.literal name; message ]
    | Target_keeper_create, None | (Target_keeper _ | Target_runtime), _ -> message
  in
  let matches_current = same_draft && Config_store.equal_config_target target m.config.target in
  match result with
  | Ok _ when dry_run && not matches_current -> m, []
  | Error err when dry_run && not matches_current ->
      let ctx = label (Say.make ~ko:"설정 미리보기" ~en:"Config dry-run") in
      Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
        ~ko:ctx.ko ~en:ctx.en err m
  | Ok resp ->
      let config =
        if same_draft then Config_store.apply_patch_response ~target ~dry_run ~ops resp m.config
        else m.config
      in
      let next = { m with config } in
      if dry_run then
        ( Model.with_toast ~now ~level:Model.Toast_info
            (label (Say.make ~ko:"TOML 변경 미리보기 준비됨" ~en:"TOML diff preview ready"))
            next
        , [] )
      else
        let next =
          Model.with_toast ~now ~level:Model.Toast_success
            (label (Say.make ~ko:"설정이 원자적으로 저장되었습니다"
                      ~en:"Configuration saved atomically"))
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
  | Error err ->
      let field = invalid_field err in
      let config =
        if same_draft then
          Config_store.apply_patch_error ~patch:submission.patch ~invalid_field:field
            (Msg.http_error_detail err) m.config
        else m.config
      in
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(label
              (if dry_run then Say.make ~ko:"설정 미리보기" ~en:"Config dry-run"
               else Say.make ~ko:"설정 저장" ~en:"Config save"))
          err (focus_creation_error submission.patch field { m with config })
      in
      (match err with
      | Msg.Workspace_mismatch _ -> (next, cmds)
      | Msg.Http_error _ | Msg.Transport _ | Msg.Decode_error _ ->
          ( Model.with_toast ~now ~level:Model.Toast_error
              (label (Msg.http_error_summary err)) next
          , cmds ))

let skill_editor_sources ~now
    (result : (string list, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok sources ->
      let runtime =
        Runtime_skills_store.apply_skill_editor_sources ~observed_at:now sources
          m.runtime
      in
      ({ m with runtime }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  skill_editor_sources = Observed.absent;
                  skill_editor_sources_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  skill_editor_sources = Observed.unreported;
                  skill_editor_sources_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   {
                     x with
                     skill_editor_sources =
                       settle_failed_read x.skill_editor_sources;
                   })))
            ~source:Health.Source_client_http ~ko:"스킬 편집 소스 목록 조회"
            ~en:"Skill editor sources fetch" err m)

let skills_refreshed ~now
    (result : (Wire_skills.skill_refresh_receipt, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok receipt ->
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
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:(Say.make ~ko:"스킬 카탈로그 새로고침" ~en:"Skill catalog refresh")
          err m
      in
      ( Model.with_toast ~now ~level:Model.Toast_error
          (Msg.http_error_summary err) next
      , cmds )

let async_requests ~now
    (result : (Wire_async_requests.async_requests_snapshot, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok snap ->
      let runtime =
        Runtime_prompts_store.apply_async_requests ~observed_at:now snap m.runtime
      in
      ({ m with runtime }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  async_requests = Observed.absent;
                  async_requests_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  async_requests = Observed.unreported;
                  async_requests_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   { x with async_requests = settle_failed_read x.async_requests })))
            ~source:Health.Source_client_http ~ko:"비동기 요청 관측 조회"
            ~en:"Async requests fetch" err m)

let prompts ~now
    (result : (Wire_prompts.prompts_catalog, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok cat ->
      let runtime =
        Runtime_prompts_store.apply_prompts_catalog ~observed_at:now cat m.runtime
      in
      ({ m with runtime }, [])
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  prompts_catalog = Observed.absent;
                  prompts_absent = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   {
                     x with
                     prompts_catalog = settle_failed_read x.prompts_catalog;
                   })))
            ~source:Health.Source_client_http ~ko:"프롬프트 레지스트리 조회"
            ~en:"Prompts catalog fetch" err m)

let presets ~now
    (result : (Wire_presets.presets_listing, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok listing ->
      let runtime =
        Runtime_prompts_store.apply_presets_listing ~observed_at:now listing m.runtime
      in
      let next = { m with runtime } in
      let detail_cmd =
        if
          (not next.runtime.presets_auth_denied)
          && Nav.equal_workspace next.nav.workspace Nav.Runtime
          && Nav.equal_runtime_tab next.runtime.active_tab Nav.Runtime_tools_usage
          && Runtime_state.equal_tools_subview next.runtime.tools_subview
               Runtime_state.Tools_prompts_presets
          && Runtime_state.equal_prompts_presets_section next.runtime.pp_section
               Runtime_state.Sec_presets
        then
          match Runtime_prompts_store.selected_preset_manifest next.runtime with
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
  | Error err -> (
      match err with
      | Msg.Http_error { status = 404; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  presets_listing = Observed.absent;
                  presets_absent = true;
                })
              m
          , [] )
      | Msg.Http_error { status = 401 | 403; _ } ->
          ( on_runtime
              (fun (x : Runtime_state.t) ->
                {
                  x with
                  presets_listing = Observed.absent;
                  presets_auth_denied = true;
                })
              m
          , [] )
      | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
      | Msg.Decode_error _ ->
          Update_reply_failure.read_err_reply ~now
            ~fail:
              (fun { settle_failed_read } ->
                (on_runtime (fun (x : Runtime_state.t) ->
                   {
                     x with
                     presets_listing = settle_failed_read x.presets_listing;
                   })))
            ~source:Health.Source_client_http ~ko:"프리셋 목록 조회"
            ~en:"Presets listing fetch" err m)

let preset_detail ~now ~name
    (result : (Wire_presets.preset_detail, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok detail ->
      let matches_selected =
        match Runtime_prompts_store.selected_preset_manifest m.runtime with
        | Some p -> String.equal p.name name
        | None -> Option.equal String.equal m.runtime.pending_preset_select (Some name)
      in
      if not matches_selected then (m, [])
      else
        let runtime =
          Runtime_prompts_store.apply_preset_detail ~observed_at:now ~name detail m.runtime
        in
        ({ m with runtime }, [])
  | Error err -> (
      let matches_selected =
        match Runtime_prompts_store.selected_preset_manifest m.runtime with
        | Some p -> String.equal p.name name
        | None -> Option.equal String.equal m.runtime.pending_preset_select (Some name)
      in
      if not matches_selected then
        Update_reply_failure.stale_err_reply ~now ~source:Health.Source_client_http
          ~ko:("프리셋 상세 조회: " ^ name)
          ~en:("Preset detail fetch: " ^ name) err m
      else
        let clean_err =
          Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err)
        in
        match err with
        | Msg.Http_error { status = 401 | 403; _ } ->
            ( on_runtime
                (fun (x : Runtime_state.t) ->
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
                (fun (x : Runtime_state.t) ->
                  {
                    x with
                    preset_detail =
                      Update_reply_failure.settle_failed ~now ~reason:clean_err
                        ~retryable:false x.preset_detail;
                  })
                m
            , [] )
        | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _
        | Msg.Decode_error _ ->
            Update_reply_failure.read_err_reply ~now
              ~fail:
                (fun { settle_failed_read } ->
                  (on_runtime (fun (x : Runtime_state.t) ->
                     { x with preset_detail = settle_failed_read x.preset_detail })))
              ~source:Health.Source_client_http
              ~ko:("프리셋 상세 조회: " ^ name)
              ~en:("Preset detail fetch: " ^ name) err m)

let preset_restore ~now ~name
    (result : (Wire_presets.preset_restore_report, Msg.http_error) result) (m : Model.t) =
  match result with
  | Ok rep ->
      let next, reads =
        after_preset_restore ~name (Runtime_state.Restore_done rep) m
      in
      let of_runtime =
        match rep.runtime_outcome with
        | Wire_presets.Preset_runtime_unchanged -> []
        | Wire_presets.Preset_runtime_committed { comments_lost; warnings } ->
            (match warnings with
            | [] -> []
            | _ :: _ -> [ Say.make ~ko:"결과 확인 필요" ~en:"see its result" ])
            @
            if comments_lost then
              [ Say.make ~ko:"주석 사라짐" ~en:"comments gone" ]
            else []
      in
      let notes =
        match List.length rep.skipped with
        | 0 -> of_runtime
        | skipped ->
            Say.make
              ~ko:(Printf.sprintf "건너뜀 %d" skipped)
              ~en:(Printf.sprintf "%d skipped" skipped)
            :: of_runtime
      in
      let level =
        if notes = [] then Model.Toast_success else Model.Toast_warning
      in
      (* The end of a long toast is cut. The detail of the preset says it all. *)
      let toast =
        Say.concat ~sep:" · "
          (notes
          @ [ Say.make ~ko:("프리셋 복원: " ^ name) ~en:("Preset restored: " ^ name) ])
      in
      (Model.with_toast ~now ~level toast next, reads)
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http
          ~context:
            (Say.make ~ko:("프리셋 복원: " ^ name) ~en:("Preset restore: " ^ name))
          err m
      in
      let reason = Msg.http_error_detail err in
      (match Msg.write_outcome err with
      | Msg.Write_refused ->
          let runtime =
            {
              next.runtime with
              preset_restore = Some (name, Runtime_state.Restore_failed reason);
            }
          in
          (* A name the list does not hold has no detail to say it. *)
          ( Model.with_toast ~now ~level:Model.Toast_error
              (Say.concat ~sep:" · "
                 [
                   Say.make ~ko:("복원 실패: " ^ name)
                     ~en:("Restore failed: " ^ name);
                   Msg.http_error_summary err;
                 ])
              { next with runtime }
          , cmds )
      | Msg.Write_unknown ->
          let next, reads =
            after_preset_restore ~name (Runtime_state.Restore_unknown reason) next
          in
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:("복원 결과 미확인: " ^ name ^ " · 프리셋 상세를 보세요")
                 ~en:("Restore not confirmed: " ^ name ^ " · see its detail"))
              next
          , cmds @ reads ))
