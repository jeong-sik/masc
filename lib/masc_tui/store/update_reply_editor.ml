open Masc_tui_core
open Masc_tui_protocol

(* Slash commands and direct resets carry no submission. An epoch and a
   target alone cannot distinguish a reopened editor from its predecessor. *)
let owns_form ~modal_submission_id kind (m : Model.t) =
  match modal_submission_id, m.inline_modal with
  | Some id, Some modal ->
      modal.submitting && Int.equal modal.submission_id id
      && Nav.equal_inline_action_kind modal.kind kind
  | None, _ | Some _, None -> false

let close_form ~owned (m : Model.t) =
  if not owned then m
  else
    let nav =
      match m.nav.overlay with
      | Some (Nav.Inline_action _) -> { m.nav with overlay = None }
      | Some (Nav.Palette | Nav.Account | Nav.Settings _ | Nav.Incidents
             | Nav.Queue_context _ | Nav.Ask_answer | Nav.Help | Nav.System_gate _)
      | None -> m.nav
    in
    { m with nav; inline_modal = None }

let fail ~now ~owned ~context err (m : Model.t) =
  let m =
    match m.inline_modal with
    | Some modal when owned ->
        let detail = Chat_transcript.scrub_secrets_in_text (Msg.http_error_detail err) in
        { m with inline_modal = Some { modal with submitting = false; error = Some detail } }
    | Some _ | None -> m
  in
  let next, cmds =
    Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err m
  in
  Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err) next, cmds

let prompt ~now ~modal_submission_id ~key ~cleared result (m : Model.t) =
  let owned = owns_form ~modal_submission_id (Nav.Prompt_override_form { key }) m in
  match result with
  | Error err ->
      let context = Say.make ~ko:("프롬프트 오버라이드: " ^ key) ~en:("Prompt override: " ^ key) in
      fail ~now ~owned ~context err m
  | Ok () ->
      let runtime =
        { m.runtime with prompts_catalog = Observed.invalidate m.runtime.prompts_catalog }
      in
      let toast =
        if cleared then
          Say.make ~ko:("프롬프트 오버라이드 해제 완료: " ^ key)
            ~en:("Prompt override cleared: " ^ key)
        else
          Say.make ~ko:("프롬프트 오버라이드 저장 완료: " ^ key)
            ~en:("Prompt override saved: " ^ key)
      in
      ( close_form ~owned { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_prompts } ] )

let parameter ~now ~modal_submission_id ~param_key ~cleared result (m : Model.t) =
  let kind = Nav.Runtime_param_set_form { param_key } in
  let owned = owns_form ~modal_submission_id kind m in
  match result with
  | Error err ->
      let context = Say.make ~ko:("런타임 파라미터: " ^ param_key) ~en:("Runtime param: " ^ param_key) in
      fail ~now ~owned ~context err m
  | Ok () ->
      let runtime =
        { m.runtime with runtime_params = Observed.invalidate m.runtime.runtime_params }
      in
      let toast =
        if cleared then
          Say.make ~ko:("파라미터 기본값 복원: " ^ param_key)
            ~en:("Runtime param cleared: " ^ param_key)
        else
          Say.make ~ko:("파라미터 설정 완료: " ^ param_key)
            ~en:("Runtime param updated: " ^ param_key)
      in
      ( close_form ~owned { m with runtime }
        |> Model.with_toast ~now ~level:Model.Toast_success toast
      , [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_runtime_params } ] )

let skill_feedback ~action ~reference (outcome : Wire_runtime.skill_editor_outcome) =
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
  level, toast

let refresh_skills ~close_inspector (m_base : Model.t) =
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
            | Cmd.Open_memory_postcard _
            | Cmd.Open_external_url _
            | Cmd.Open_editor_escape_hatch _
            | Cmd.Open_terminal_program _
            | Cmd.Start_local_server
            | Cmd.Open_keeper_gift_windows _
            | Cmd.Set_bearer_token _
            | Cmd.Reset_bearer_token_to_default
            | Cmd.Restart_tui
            | Cmd.Quit _ ->
                false)
          (Cmd.flatten close_cmds)
      in
      if has_get_skills then close_cmds
      else
        Cmd.Http_get { epoch = m_base.epoch; req = Cmd.Get_skills } :: close_cmds
    in
    let m_closed, close_cmds =
      Update_nav.close_inspector
        ~preserve_overlay:(Option.is_some m_base.nav.overlay) m_base
    in
    (m_closed, ensure_get_skills close_cmds)
  else (m_base, [ Cmd.Http_get { epoch = m_base.epoch; req = Cmd.Get_skills } ])

(* A read may start with a short name and resolve to a different
   canonical reference. Writes use the resolved reference. *)
let inspected_skill (m : Model.t) =
  match Model.active_inspector m with
  | Some (Nav.Skill_inspector reference) ->
      (match Runtime_store.skill_editor_loaded_for ~reference m.runtime with
       | Some loaded -> Some loaded.reference
       | None -> Some reference)
  | Some (Nav.Verification_inspector _ | Nav.Tool_inspector _
         | Nav.Exact_run_inspector _ | Nav.File_inspector _)
  | None -> None

let editing_new_skill (m : Model.t) =
  Option.exists
    (fun (modal : Model.inline_modal_state) ->
      Nav.equal_inline_action_kind modal.kind Nav.Skill_create_form)
    m.inline_modal

let loaded ~now ~reference (source : Wire_runtime.skill_editor_loaded) (m : Model.t) =
  match Model.active_inspector m with
  | Some (Nav.Skill_inspector current)
    when String.equal current reference || String.equal current source.reference ->
      let runtime =
        Runtime_store.apply_skill_editor_loaded ~observed_at:now ~reference source m.runtime
      in
      let runtime =
        match Observed.to_option m.runtime.skill_editor_loaded with
        | Some (_, old)
          when not (Yojson.Safe.equal old.reference_json source.reference_json)
               && not (editing_new_skill m) ->
            { runtime with skill_editor_preview = Observed.absent }
        | Some _ | None -> runtime
      in
      ({ m with runtime }, [])
  | Some (Nav.Skill_inspector _ | Nav.Verification_inspector _ | Nav.Tool_inspector _
         | Nav.Exact_run_inspector _ | Nav.File_inspector _)
  | None -> (m, [])

let after_skill_write ~owned ~action ~reference ~inspected (m : Model.t) =
  let runtime = m.runtime in
  let same = String.equal reference in
  let loaded_matches =
    match Observed.to_option runtime.skill_editor_loaded with
    | Some (_, loaded) -> same loaded.reference
    | None -> Option.exists same inspected
  in
  let skill_editor_loaded =
    match action with
    | `Save when loaded_matches -> Observed.invalidate runtime.skill_editor_loaded
    | `Delete when loaded_matches -> Observed.absent
    | `Save | `Delete | `Create -> runtime.skill_editor_loaded
  in
  (* A saved source invalidates its old diagnostics even if Esc closed the
     submitting form. New-skill previews belong to the create form. *)
  let clear_preview =
    match action with
    | `Create -> owned
    | `Save | `Delete when editing_new_skill m -> false
    | `Save | `Delete ->
        (match Observed.to_option runtime.skill_editor_preview with
         | Some { reference = Some name; _ } -> same name
         | Some { reference = None; _ } | None ->
             Option.fold ~none:loaded_matches ~some:same inspected)
  in
  { runtime with
    skills = Observed.invalidate runtime.skills;
    skill_editor_loaded;
    skill_editor_preview = if clear_preview then Observed.absent else runtime.skill_editor_preview;
  }

let skill ~now ~modal_submission_id ~action ~reference result (m : Model.t) =
  let kind =
    match action with
    | `Create -> Nav.Skill_create_form
    | `Save -> Nav.Skill_edit_form { reference }
    | `Delete -> Nav.Skill_delete_confirm { reference }
  in
  let owned =
    owns_form ~modal_submission_id:(Some modal_submission_id) kind m
    && match action, m.inline_modal with
       | `Create, Some modal ->
           String.equal reference (String.trim (Model.modal_field_value ~key:"package_id" modal))
       | `Save, _ | `Delete, _ -> true
       | `Create, None -> false
  in
  match result with
  | Error err ->
      let context = Say.make ~ko:("스킬 편집 오류: " ^ reference) ~en:("Skill editor error: " ^ reference) in
      fail ~now ~owned ~context err m
  | Ok outcome ->
      let inspected = inspected_skill m in
      let close_inspector =
        match action with
        | `Delete -> Option.exists (String.equal reference) inspected
        | `Create | `Save -> false
      in
      let runtime = after_skill_write ~owned ~action ~reference ~inspected m in
      let level, toast = skill_feedback ~action ~reference outcome in
      close_form ~owned { m with runtime }
      |> Model.with_toast ~now ~level toast
      |> refresh_skills ~close_inspector
