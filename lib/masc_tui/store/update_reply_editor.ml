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

let fail ~now ~owned ~context ?next_step err (m : Model.t) =
  let m =
    match m.inline_modal with
    | Some modal when owned ->
        let detail = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
        { m with inline_modal = Some { modal with submitting = false; error = Some detail } }
    | Some _ | None -> m
  in
  let next, cmds =
    Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err m
  in
  let notice =
    Msg.http_error_summary err :: Option.to_list next_step |> Say.concat ~sep:" · "
  in
  Model.with_toast ~now ~level:Model.Toast_error notice next, cmds

(* The submission's form stays open with the text and [notice]. *)
let not_written ~now ~owned ?(edit = Fun.id) notice (m : Model.t) =
  let m =
    match m.inline_modal with
    | Some modal when owned ->
        {
          m with
          inline_modal =
            Some
              {
                (edit modal) with
                submitting = false;
                error = Some (Say.resolve m.lang notice);
              };
        }
    | Some _ | None -> m
  in
  Model.with_toast ~now ~level:Model.Toast_warning notice m

let prompt_written write =
  let key = Wire_prompts.write_key write in
  match write with
  | Wire_prompts.Save _ ->
      Say.make ~ko:("프롬프트 오버라이드 저장 완료: " ^ key)
        ~en:("Prompt override saved: " ^ key)
  | Wire_prompts.Clear _ ->
      Say.make ~ko:("프롬프트 오버라이드 해제 완료: " ^ key)
        ~en:("Prompt override cleared: " ^ key)

let prompt_moved write (now_there : Wire_prompts.prompt_item option) =
  let key = Wire_prompts.write_key write in
  match write, now_there with
  | Wire_prompts.Save _, Some _ ->
      Say.make
        ~ko:
          ("그사이 바뀌어 저장하지 않았습니다. 다시 저장하면 지금 글을 바꿉니다: " ^ key)
        ~en:
          ("Not saved: the prompt changed meanwhile. Save again to replace it: "
         ^ key)
  | Wire_prompts.Save _, None ->
      Say.make
        ~ko:("이제 없는 프롬프트라 저장하지 않았습니다: " ^ key)
        ~en:("Not saved: the prompt is no longer there: " ^ key)
  | Wire_prompts.Clear _, (Some _ | None) ->
      Say.make
        ~ko:("그사이 바뀌어 해제하지 않았습니다. 지금 글을 확인하십시오: " ^ key)
        ~en:("Not cleared: the prompt changed meanwhile. Check it first: " ^ key)

let prompt_refused write reason =
  let key = Wire_prompts.write_key write in
  let reason = Chat_secrets.scrub_secrets_in_text reason in
  match write with
  | Wire_prompts.Save _ ->
      Say.make
        ~ko:(Printf.sprintf "저장하지 않았습니다 (%s): %s" key reason)
        ~en:(Printf.sprintf "Not saved (%s): %s" key reason)
  | Wire_prompts.Clear _ ->
      Say.make
        ~ko:(Printf.sprintf "해제하지 않았습니다 (%s): %s" key reason)
        ~en:(Printf.sprintf "Not cleared (%s): %s" key reason)

let prompt ~now ~modal_submission_id ~write result (m : Model.t) =
  let key = Wire_prompts.write_key write in
  let owned = owns_form ~modal_submission_id (Nav.Prompt_override_form { key }) m in
  match result with
  | Error err ->
      let context = Say.make ~ko:("프롬프트 오버라이드: " ^ key) ~en:("Prompt override: " ^ key) in
      fail ~now ~owned ~context err m
  | Ok outcome ->
      let runtime =
        { m.runtime with prompts_catalog = Observed.invalidate m.runtime.prompts_catalog }
      in
      let m = { m with runtime } in
      let m =
        match outcome with
        | Wire_prompts.Written ->
            close_form ~owned m
            |> Model.with_toast ~now ~level:Model.Toast_success (prompt_written write)
        | Wire_prompts.Moved now_there ->
            not_written ~now ~owned
              ~edit:(fun modal -> { modal with prompt_as_read = now_there })
              (prompt_moved write now_there) m
        | Wire_prompts.Refused reason ->
            not_written ~now ~owned (prompt_refused write reason) m
      in
      (m, [ Cmd.Http_get { epoch = m.epoch; req = Cmd.Get_prompts } ])

let wiki_saved ~slug (saved : Wire_wiki.wiki_saved) =
  let done_ko, done_en =
    match saved.action with
    | Wire_wiki.Wiki_page_created -> ("Wiki 생성 완료", "Created Wiki")
    | Wire_wiki.Wiki_page_updated -> ("Wiki 저장 완료", "Saved Wiki")
  in
  let level, warning_note =
    match saved.warnings with
    | [] -> (Model.Toast_success, "")
    | warnings -> (Model.Toast_warning, " · " ^ String.concat "; " warnings)
  in
  let page = Printf.sprintf "%s (rev %d)" slug saved.revision in
  ( level
  , Say.make
      ~ko:(done_ko ^ ": " ^ page ^ warning_note)
      ~en:(done_en ^ ": " ^ page ^ warning_note) )

let wiki_moved (save : Wire_wiki.wiki_save) now_there =
  match save.replaces, now_there with
  | None, Some _ ->
      Say.make
        ~ko:("이미 있는 문서라 저장하지 않았습니다: " ^ save.slug)
        ~en:("Not saved, the page already exists: " ^ save.slug)
  | Some _, Some _ ->
      Say.make
        ~ko:("그사이 바뀌어 저장하지 않았습니다: " ^ save.slug)
        ~en:("Not saved, the page changed meanwhile: " ^ save.slug)
  | (Some _ | None), None ->
      Say.make
        ~ko:("이제 없는 문서라 저장하지 않았습니다: " ^ save.slug)
        ~en:("Not saved, the page is no longer there: " ^ save.slug)

let wiki ~now ~modal_submission_id ~(save : Wire_wiki.wiki_save) result (m : Model.t) =
  let slug = save.slug in
  let owned = owns_form ~modal_submission_id Nav.Wiki_edit_form m in
  (* Text written in $EDITOR has no form to stay in: the executor keeps it. *)
  let kept_as_draft =
    match modal_submission_id with
    | Some _ -> None
    | None ->
        Some
          (Say.make ~ko:"Ctrl+E로 초안을 복구하세요"
             ~en:"Press Ctrl+E to recover your draft")
  in
  let put_page settled =
    let page = Knowledge_documents_store.wiki_page_for ~slug m.knowledge in
    Knowledge_documents_store.set_wiki_page ~slug
      (settled (Observed.invalidate page))
      { m.knowledge with wiki_index = Observed.invalidate m.knowledge.wiki_index }
  in
  match result with
  | Error err ->
      let context = Say.make ~ko:("Wiki 저장: " ^ slug) ~en:("Save Wiki: " ^ slug) in
      fail ~now ~owned ~context ?next_step:kept_as_draft err m
  | Ok (Wire_wiki.Wiki_saved saved) ->
      let knowledge =
        put_page (fun page ->
            match saved.page with
            | Some written -> Observed.settle (Observed.answer ~observed_at:now written) page
            | None -> page)
      in
      let knowledge =
        if owned then Knowledge_documents_store.end_wiki_edit knowledge else knowledge
      in
      let level, notice = wiki_saved ~slug saved in
      let next =
        close_form ~owned { m with knowledge } |> Model.with_toast ~now ~level notice
      in
      (next, View_fetches.fetches_for_current_view next)
  | Ok (Wire_wiki.Wiki_moved now_there) ->
      let answer =
        match now_there with
        | Some page -> Observed.answer ~observed_at:now page
        | None -> Observed.answer_absent
      in
      let knowledge = put_page (Observed.settle answer) in
      let knowledge =
        if owned then
          Knowledge_documents_store.continue_wiki_edit save now_there knowledge
        else knowledge
      in
      let next_step =
        match kept_as_draft, now_there with
        | Some recover, Some _ -> recover
        | Some _, None ->
            Say.make ~ko:"이 이름으로 문서를 다시 만들고 Ctrl+E로 초안을 복구하세요"
              ~en:"Make a page with this name, then press Ctrl+E to recover your draft"
        | None, Some _ ->
            Say.make ~ko:"다시 저장하면 지금 글을 바꿉니다" ~en:"Save again to replace it"
        | None, None ->
            Say.make ~ko:"다시 저장하면 새로 만듭니다" ~en:"Save again to make it"
      in
      let notice = Say.concat ~sep:" · " [ wiki_moved save now_there; next_step ] in
      let next = not_written ~now ~owned notice { m with knowledge } in
      (next, View_fetches.fetches_for_current_view next)
  | Ok (Wire_wiki.Wiki_refused reason) ->
      let reason = Chat_secrets.scrub_secrets_in_text reason in
      let refused =
        Say.make
          ~ko:(Printf.sprintf "저장하지 않았습니다 (%s): %s" slug reason)
          ~en:(Printf.sprintf "Not saved (%s): %s" slug reason)
      in
      let notice = refused :: Option.to_list kept_as_draft |> Say.concat ~sep:" · " in
      (not_written ~now ~owned notice m, [])

let skill_feedback ~reference (outcome : Wire_skills.skill_editor_outcome) =
  let level, ko, en =
    match outcome.status with
    | Skill_unchanged ->
        Model.Toast_info, "이미 같은 원문입니다", "The Skill already has this text"
    | Skill_saved_published _ ->
        Model.Toast_success, "저장하고 발행했습니다", "Skill saved and published"
    | Skill_saved_unpublished _ ->
        Model.Toast_warning, "파일은 저장했지만 발행하지 못했습니다", "Skill saved but not published"
    | Skill_save_unconfirmed _ ->
        Model.Toast_error, "파일을 바꿨는지 확인할 수 없습니다. 다시 저장하기 전에 원문과 보관본을 확인하세요.",
        "Replacement unconfirmed. Compare the file and the archived text before saving again."
    | Skill_created_published ->
        Model.Toast_success, "새 스킬을 발행했습니다", "Skill created and published"
    | Skill_created_shadowed ->
        Model.Toast_warning, "스킬을 만들었지만 같은 이름의 다른 소스가 우선합니다",
        "Skill created but a different source takes precedence"
    | Skill_created_unpublished ->
        Model.Toast_warning, "스킬을 만들었지만 발행하지 못했습니다", "Skill created but not published"
    | Skill_deleted_published ->
        Model.Toast_success, "스킬을 삭제했습니다", "Skill deleted"
    | Skill_deleted_unpublished ->
        Model.Toast_warning, "파일을 옮겼지만 목록에 반영하지 못했습니다",
        "Skill moved to recovery but the catalog has not been updated"
  in
  let detail =
    match outcome.reason with
    | Some reason -> " · " ^ Chat_secrets.scrub_secrets_in_text reason
    | None -> ""
  in
  let message action = Printf.sprintf "%s · %s%s" reference action detail in
  level, Say.make ~ko:(message ko) ~en:(message en)

let refresh_skills ~close_inspector (m_base : Model.t) =
  if close_inspector then
    let m_closed, close_cmds =
      Nav_open.close_inspector
        ~preserve_overlay:(Option.is_some m_base.nav.overlay) m_base
    in
    let cmds =
      if Cmd.reads Get_skills close_cmds then close_cmds
      else Cmd.Http_get { epoch = m_base.epoch; req = Get_skills } :: close_cmds
    in
    (m_closed, cmds)
  else (m_base, [ Cmd.Http_get { epoch = m_base.epoch; req = Cmd.Get_skills } ])

(* A read may start with a short name and resolve to a different
   canonical reference. Writes use the resolved reference. *)
let inspected_skill (m : Model.t) =
  match Model.active_inspector m with
  | Some (Nav.Skill_inspector reference) ->
      (match Runtime_skills_store.skill_editor_loaded_for ~reference m.runtime with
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
  (* A saved source invalidates its old preview even if Esc closed the
     submitting form. New-skill previews belong to the create form. *)
  let clear_preview =
    match action with
    | `Create -> owned
    | `Save | `Delete when editing_new_skill m -> false
    | `Save | `Delete ->
        (match Observed.to_option runtime.skill_editor_preview with
         | Some { checked } -> same checked
         | None -> Option.fold ~none:loaded_matches ~some:same inspected)
  in
  { runtime with
    skills = Observed.invalidate runtime.skills;
    skill_editor_loaded;
    skill_editor_preview = if clear_preview then Observed.absent else runtime.skill_editor_preview;
  }

let newer_submission (m : Model.t) id =
  (* Submission ids wrap back to one. Compare their distances from the
     next id instead of ordering responses by arrival time. *)
  let age n =
    if n < m.modal_submission_seq then m.modal_submission_seq - n
    else (Int.max_int - n) + m.modal_submission_seq
  in
  match m.runtime.last_skill_write with
  | Some last -> age id < age last.submission_id
  | None -> true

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
           String.equal reference (String.trim (Modal_form.modal_field_value ~key:"package_id" modal))
       | `Save, _ | `Delete, _ -> true
       | `Create, None -> false
  in
  match result with
  | Error err ->
      let context = Say.make ~ko:("스킬 편집 오류: " ^ reference) ~en:("Skill editor error: " ^ reference) in
      fail ~now ~owned ~context err m
  | Ok outcome ->
      let level, toast = skill_feedback ~reference outcome in
      let refresh (m : Model.t) =
        let inspected = inspected_skill m in
        let current = newer_submission m modal_submission_id in
        let close_inspector =
          match action with
          | `Delete -> current && Option.exists (String.equal reference) inspected
          | `Create | `Save -> false
        in
        let runtime =
          if current then
            let updated = after_skill_write ~owned ~action ~reference ~inspected m in
            { updated with last_skill_write =
                Some { submission_id = modal_submission_id; status = outcome.status } }
          else { m.runtime with skills = Observed.invalidate m.runtime.skills }
        in
        refresh_skills ~close_inspector (Model.with_toast ~now ~level toast { m with runtime })
      in
      match outcome.status with
      | Skill_unchanged ->
          Model.with_toast ~now ~level toast (close_form ~owned m), []
      | Skill_save_unconfirmed history ->
          let inline_modal =
            match m.inline_modal with
            | Some modal when owned ->
                let error = Say.resolve m.lang toast ^ " " ^ history.path in
                Some { modal with submitting = false; error = Some error }
            | None | Some _ -> m.inline_modal
          in
          refresh { m with inline_modal }
      | Skill_saved_published _ | Skill_saved_unpublished _ | Skill_created_published
      | Skill_created_shadowed | Skill_created_unpublished | Skill_deleted_published
      | Skill_deleted_unpublished -> refresh (close_form ~owned m)
