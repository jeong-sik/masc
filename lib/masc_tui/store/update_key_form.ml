open Masc_tui_core
open Masc_tui_keymap

let is_kind kind (modal : Model.inline_modal_state) =
  Nav.equal_inline_action_kind modal.kind kind

let starts_new_line (norm : Keymap.Input.key_event) =
  Update_key_text.holds_ctrl "j" norm
  || norm.mods.shift
     && Update_key_text.is_printable_key norm
     && Keymap.Input.equal_key norm.key Keymap.Input.Enter

let new_line (m : Model.t) (modal : Model.inline_modal_state) =
  match List.nth_opt modal.fields modal.active_field with
  | Some field
    when Modal_form.is_editable m modal && Modal_form.modal_field_multiline field ->
      Update_form_edit.edit_active_field m modal (Insert "\n")
  | Some _ | None -> (m, [])

let attach_clipboard_to_post ~now (m : Model.t) modal =
  Update_form_edit.start_board_upload ~now
    ~notice:
      (Say.make ~ko:"클립보드 이미지 첨부 중…" ~en:"Attaching clipboard image…")
    ~upload:(fun target ->
      Cmd.Paste_clipboard_image { epoch = m.epoch; target })
    modal m

let attach_clipboard_to_reply ~now (m : Model.t) modal =
  Discord_reply_draft.attach_to_discord_reply ~now m modal
    ~name:"clipboard.png" ~upload:(fun target ->
      Cmd.Paste_clipboard_image { epoch = m.epoch; target })

let preview_skill ~now (m : Model.t) modal =
  match Rbac.decide m.auth_session Rbac.Admin_only with
  | Rbac.Allowed -> Update_submit_runtime.preview_skill { now; modal; m }
  | Rbac.Denied reason ->
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Rbac.deny_reason_say reason) m
      , [] )

let edit ~now (m : Model.t) (modal : Model.inline_modal_state)
    (norm : Keymap.Input.key_event) =
  let is_key = Keymap.Input.equal_key norm.key in
  let unmodified = Update_key_text.is_printable_key norm in
  let pick ~delta ~or_move =
    match Update_key_form_picker.step ~delta m modal with
    | Some picked -> (Update_form_edit.show picked m, [])
    | None -> Update_form_edit.edit_active_field m modal (Move or_move)
  in
  if unmodified && is_key Keymap.Input.Left then pick ~delta:(-1) ~or_move:Left
  else if unmodified && is_key Keymap.Input.Right then
    pick ~delta:1 ~or_move:Right
  else if Update_key_text.holds_only_ctrl "y" norm then
    Update_actions.execute_action ~now m Keymap.Copy_selected
  else if
    Update_key_text.holds_only_ctrl "p" norm
    && is_kind Nav.Skill_create_form modal
  then preview_skill ~now m modal
  else if
    Update_key_text.holds_ctrl "v" norm && is_kind Nav.Board_new_post modal
  then attach_clipboard_to_post ~now m modal
  else
    let is_discord_reply =
      Option.is_some (Discord_reply_store.target_of_form modal.kind)
    in
    if is_discord_reply && Update_key_text.holds_ctrl "v" norm then
      attach_clipboard_to_reply ~now m modal
    else if is_discord_reply && Update_key_text.holds_ctrl "d" norm then
      Discord_reply_draft.remove_from_discord_reply ~now m modal
    else
      match Masc_tui_term.Text_cursor.edit_of_key norm with
      | Some edit -> Update_form_edit.edit_active_field m modal edit
      | None -> Update_key_dispatch.run ~now m norm

let letter (norm : Keymap.Input.key_event) =
  if Update_key_text.is_printable_key norm then
    Update_key_text.key_char_opt norm.key
  else None

(* A dialog that shows a text and has no field to type in. *)
let read_text ~now m norm =
  match letter norm with
  | Some "j" -> Update_nav_move.apply_move m Keymap.Down
  | Some "k" -> Update_nav_move.apply_move m Keymap.Up
  | Some "g" -> Update_nav_move.apply_move m Keymap.Home
  | Some "G" -> Update_nav_move.apply_move m Keymap.End
  | Some _ | None -> Update_key_dispatch.run ~now m norm

let read_answer ~now m norm =
  match letter norm with
  | Some "y" -> Update_actions.execute_action ~now m Keymap.Copy_selected
  | Some _ | None -> read_text ~now m norm

let press ~now (m : Model.t) modal (norm : Keymap.Input.key_event) =
  if starts_new_line norm then new_line m modal
  else if
    is_kind Nav.Skill_create_form modal
    && Keymap.Input.equal_key norm.key Keymap.Input.Escape
  then
    let runtime = { m.runtime with skill_editor_preview = Observed.absent } in
    Update_actions.execute_action ~now { m with runtime }
      Keymap.Pop_back_or_close
  else if Modal_form.is_editable m modal then edit ~now m modal norm
  else
    (match modal.kind with
    | Nav.Btw_query -> read_answer ~now m norm
    | Nav.Goal_confirm _ -> read_text ~now m norm
    | _ -> Update_key_dispatch.run ~now m norm) [@warning "-4"]
