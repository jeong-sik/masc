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
  let upload_id, m = Model.next_modal_submission_id m in
  let board_attachments = Drafts.begin_board_upload ~upload_id modal.board_attachments in
  ( Model.with_toast ~now ~level:Model.Toast_info notice
      { m with inline_modal = Some { modal with board_attachments } }
  , [upload (Cmd.Upload_for_board { upload_id })] )

let edit_active_field (m : Model.t) (modal : Model.inline_modal_state) edit =
  let before = Modal_form.modal_active_field_value modal in
  let text, cursor =
    Masc_tui_term.Text_cursor.apply edit ~text:before
      ~cursor:m.nav.modal_edit_cursor
  in
  let nav = { m.nav with modal_edit_cursor = cursor } in
  match List.nth_opt modal.fields modal.active_field with
  | Some _ | None when String.equal text before -> ({ m with nav }, [])
  | Some field when Account_check_form.is_field field.key -> (m, [])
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
