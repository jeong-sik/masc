open Masc_tui_core

let show (modal : Model.inline_modal_state) (m : Model.t) =
  let modal_edit_cursor =
    String.length (Modal_form.modal_active_field_value modal)
  in
  {
    m with
    inline_modal = Some modal;
    nav = { m.nav with modal_edit_cursor };
  }

let start_board_upload ~now ~notice ~upload (modal : Model.inline_modal_state) (m : Model.t) =
  Notice.if_allowed ~now Rbac.Workspace_write m (fun m ->
    match modal.board_draft with
    | Model.Direct_draft | Model.Direct_review _ | Model.Attachment_conflict _ ->
        let reason = Say.make ~ko:"지정 글에는 파일을 첨부할 수 없습니다."
            ~en:"Direct posts do not take attachments." in
        Model.with_toast ~now ~level:Model.Toast_warning reason m, []
    | Model.Workspace_post attachments ->
        let upload_id, m = Model.next_modal_submission_id m in
        let board_draft = Model.Workspace_post (Drafts.begin_board_upload ~upload_id attachments) in
        ( Model.with_toast ~now ~level:Model.Toast_info notice
            { m with inline_modal = Some { modal with board_draft } }
        , [upload (Cmd.Upload_for_board { upload_id })] ))

let edit_active_field (m : Model.t) (modal : Model.inline_modal_state) edit =
  let before = Modal_form.modal_active_field_value modal in
  let text, cursor =
    Masc_tui_term.Text_cursor.apply edit ~text:before
      ~cursor:m.nav.modal_edit_cursor
  in
  let nav = { m.nav with modal_edit_cursor = cursor } in
  match List.nth_opt modal.fields modal.active_field with
  | Some _ | None when String.equal text before -> ({ m with nav }, [])
  | Some field when Account_check_form.is_field field.key
                    || String.equal field.key Modal_form.personal_activation_key ->
      (m, [])
  | Some _ | None ->
      let runtime =
        if Nav.equal_inline_action_kind modal.kind Nav.Skill_create_form then
          { m.runtime with skill_editor_preview = Observed.absent }
        else m.runtime
      in
      let inline_modal =
        Some (Modal_form.modal_update_active_field (fun _ -> text) modal)
      in
      ({ m with runtime; inline_modal; nav }, [])
