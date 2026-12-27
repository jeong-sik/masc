open Masc_tui_core
open Masc_tui_protocol

let creating (m : Model.t) =
  Option.exists (fun (modal : Model.inline_modal_state) ->
      Nav.equal_inline_action_kind modal.kind Nav.Skill_create_form)
    m.inline_modal

let selected ~reference ~reference_json (m : Model.t) =
  Option.equal Nav.equal_inspector m.nav.inspector (Some (Nav.Skill_inspector reference))
  && not (Observed.is_stale m.runtime.skills)
  && match Runtime_skills_store.find_skill_surface ~reference m.runtime with
     | Some { reference_json = Some current; _ } -> Yojson.Safe.equal current reference_json
     | Some { reference_json = None; _ } | None -> false

let superseded ~now ~context result m =
  match result with
  | Error (Msg.Workspace_mismatch _ as err) ->
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err m
  | Ok _ | Error (Msg.Transport _ | Msg.Http_error _ | Msg.Decode_error _) -> m, []

let accept_source ~now ~reference (source : Wire_skills.skill_editor_loaded) (m : Model.t) =
  let runtime =
    Runtime_skills_store.apply_skill_editor_loaded ~observed_at:now ~reference source m.runtime
  in
  let runtime =
    match Observed.to_option m.runtime.skill_editor_loaded with
    | Some (_, old)
      when not (Yojson.Safe.equal old.reference_json source.reference_json)
           && not (creating m) ->
        { runtime with skill_editor_preview = Observed.absent }
    | Some _ | None -> runtime
  in
  { m with runtime }, []

let read_failure ~now ~(context : Say.t) err (m : Model.t) =
  match err with
  | Msg.Http_error { status = 401 | 403 | 404; _ } ->
      let reason = Chat_secrets.scrub_secrets_in_text (Msg.http_error_detail err) in
      let skill_editor_loaded =
        Update_reply_failure.settle_failed ~now ~reason ~retryable:false m.runtime.skill_editor_loaded
      in
      { m with runtime = { m.runtime with skill_editor_loaded; last_skill_history = None } }, []
  | Msg.Http_error _ | Msg.Transport _ | Msg.Workspace_mismatch _ | Msg.Decode_error _ ->
      Update_reply_failure.read_err_reply ~now ~source:Health.Source_client_http
        ~ko:context.ko ~en:context.en err m
        ~fail:(fun { settle_failed_read } (model : Model.t) ->
          let runtime = model.runtime in
          { model with runtime =
              { runtime with skill_editor_loaded = settle_failed_read runtime.skill_editor_loaded } })

let source ~now ~reference ~reference_json result m =
  let context = Say.make ~ko:("스킬 원문 읽기: " ^ reference) ~en:("Skill read: " ^ reference) in
  if not (selected ~reference ~reference_json m) then superseded ~now ~context result m
  else
    match result with
    | Error err -> read_failure ~now ~context err m
    | Ok (loaded : Wire_skills.skill_editor_loaded) ->
        if Yojson.Safe.equal loaded.reference_json reference_json then
          accept_source ~now ~reference loaded m
        else
          read_failure ~now ~context (Msg.Decode_error "Skill reference changed during read") m

let settle_preview ~now ~context result (m : Model.t) =
  match result with
  | Ok preview ->
      let runtime = Runtime_skills_store.apply_skill_editor_preview ~observed_at:now preview m.runtime in
      let diag_n = List.length preview.diagnostics in
      let toast =
        if diag_n = 0 then
          Say.make ~ko:"스킬 검증 통과 (진단 경고 없음)" ~en:"Skill preview valid (0 diagnostics)"
        else
          Say.make
            ~ko:(Printf.sprintf "스킬 검증 완료 (%d건 진단)" diag_n)
            ~en:(Printf.sprintf "Skill preview completed (%d diagnostic(s))" diag_n)
      in
      Model.with_toast ~now ~level:Model.Toast_info toast { m with runtime }, []
  | Error err ->
      let next, cmds =
        Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err m
      in
      let runtime = { next.runtime with skill_editor_preview = Observed.absent } in
      Model.with_toast ~now ~level:Model.Toast_error (Msg.http_error_summary err)
        { next with runtime }, cmds

let superseded_preview ~now ~context result m =
  match result with
  | Error (Msg.Http_error { status = 401 | 403; _ } as err) ->
      (* Session changes apply to every view in this epoch. *)
      Update_incident.record_http_incident ~now ~source:Health.Source_client_http ~context err m
  | Ok _ | Error (Msg.Transport _ | Msg.Http_error _ | Msg.Workspace_mismatch _
                 | Msg.Decode_error _) ->
      superseded ~now ~context result m

let preview_source ~reference (m : Model.t) =
  match Runtime_skills_store.skill_editor_loaded_for ~reference m.runtime with
  | Some loaded when not (creating m)
                     && not (Observed.is_stale m.runtime.skill_editor_loaded)
                     && selected ~reference ~reference_json:loaded.reference_json m ->
      Some loaded
  | Some _ | None -> None

let preview ~now ~reference ~reference_json result m =
  let context = Say.make ~ko:"스킬 검증 미리보기" ~en:"Skill preview" in
  match preview_source ~reference m with
  | Some loaded when Yojson.Safe.equal loaded.reference_json reference_json ->
      settle_preview ~now ~context result m
  | Some _ | None -> superseded_preview ~now ~context result m

let new_preview ~now ~preview_id result (m : Model.t) =
  let context = Say.make ~ko:"새 스킬 검증 미리보기" ~en:"New skill preview" in
  match m.inline_modal with
  | Some modal when Nav.equal_inline_action_kind modal.kind Nav.Skill_create_form
                    && Option.equal Int.equal modal.skill_preview_id (Some preview_id) ->
      let inline_modal = Some { modal with skill_preview_id = None } in
      settle_preview ~now ~context result { m with inline_modal }
  | Some _ | None -> superseded_preview ~now ~context result m
