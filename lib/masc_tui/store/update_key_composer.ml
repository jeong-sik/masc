open Masc_tui_core
open Masc_tui_keymap

let popup_page = 8

let press_menu ~now (m : Model.t) (menu : Composer_popup.menu)
    (norm : Keymap.Input.key_event) =
  let count = List.length menu.items in
  let select index =
    List.nth_opt menu.items index
    |> Option.map (fun (item : Composer_popup.candidate) ->
           let drafts =
             Drafts.choose_popup ~context:menu.context ~trigger:item.trigger
               m.drafts
           in
           ({ m with drafts }, []))
  in
  let move ~delta ~to_index =
    if count = 0 then None
    else
      match menu.selected with
      | None -> select (if delta < 0 then count - 1 else 0)
      | Some index -> select (to_index (index + delta))
  in
  let step delta =
    move ~delta ~to_index:(fun index -> (index + count) mod count)
  in
  let page delta = move ~delta ~to_index:(Text_util.clamp_index count) in
  let takes_home_and_end =
    count > 0
    &&
    match menu.context with
    | Drafts.Slash_command _ ->
        (* Inside an existing command, Home and End are caret keys. *)
        let draft = Drafts.current_draft m.drafts in
        draft.cursor = String.length draft.text
    | Drafts.Slash_argument _ | Drafts.Mention _ -> true
  in
  match norm.key with
  | Keymap.Input.Up -> step (-1)
  | Keymap.Input.Down -> step 1
  | Keymap.Input.Page_up -> page (-popup_page)
  | Keymap.Input.Page_down -> page popup_page
  | Keymap.Input.Home when takes_home_and_end -> select 0
  | Keymap.Input.End when takes_home_and_end -> select (count - 1)
  | Keymap.Input.Tab when norm.mods.shift -> step (-1)
  | Keymap.Input.Tab -> (
      match menu.selected with
      | None -> Some (Update_action_steps.missing_composer_choice ~now m, [])
      | Some index ->
          List.nth_opt menu.items index
          |> Option.map (fun item -> (Composer_popup.apply item m, [])))
  | Keymap.Input.Char _
  | Keymap.Input.Enter
  | Keymap.Input.Backspace
  | Keymap.Input.Escape
  | Keymap.Input.Delete
  | Keymap.Input.Insert
  | Keymap.Input.Home
  | Keymap.Input.End
  | Keymap.Input.Left
  | Keymap.Input.Right
  | Keymap.Input.Function _ ->
      None

let press_popup ~now (m : Model.t) norm =
  if
    not
      (Drafts.is_focused m.drafts && Update_key_text.is_printable_key norm)
  then None
  else
    match Composer_popup.resolve m with
    | Composer_popup.Composer_popup_none -> None
    | Composer_popup.Composer_popup_slash menu
    | Composer_popup.Composer_popup_mention menu ->
        press_menu ~now m menu norm

let paste_image ~now (m : Model.t) =
  Notice.if_allowed ~now Rbac.Workspace_write m (fun m ->
    if Model.shows_personal_keepers m then
      ( Model.with_toast ~now ~level:Model.Toast_warning
          (Say.make
             ~ko:"개인 Keeper 화면에서는 클립보드 이미지를 첨부할 수 없습니다."
             ~en:"Clipboard image attachments are unavailable on Personal Keepers.")
          m
      , [] )
    else
      let keeper = Model.target_keeper_key m in
      let drafts =
        m.drafts |> Drafts.set_active_keeper keeper |> Drafts.inc_uploading ~keeper
      in
      ( Model.with_toast ~now ~level:Model.Toast_info
          (Say.make ~ko:"클립보드 이미지 읽는 중…" ~en:"Reading clipboard image…")
          { m with drafts }
      , [
          Cmd.Paste_clipboard_image
            { epoch = m.epoch; target = Cmd.Upload_for_keeper keeper };
        ] ))

let press ~now (m : Model.t) (norm : Keymap.Input.key_event) =
  let unmodified = Update_key_text.is_printable_key norm in
  let is_key = Keymap.Input.equal_key norm.key in
  let write edit = ({ m with drafts = Drafts.edit edit m.drafts }, []) in
  if Update_key_text.holds_ctrl "v" norm then paste_image ~now m
  else if unmodified && is_key Keymap.Input.Page_up then
    Update_nav_move.apply_move m Keymap.Page_up
  else if unmodified && is_key Keymap.Input.Page_down then
    Update_nav_move.apply_move m Keymap.Page_down
  else
    let between_lines =
      unmodified && Drafts.current_draft_is_multiline m.drafts
    in
    let takes_back =
      unmodified && is_key Keymap.Input.Up
      && not (Drafts.has_non_empty_draft m.drafts)
    in
    if takes_back then
      ( Update_action_steps.take_back_message ~keeper:(Model.target_keeper_key m) m
        |> Option.value ~default:m
      , [] )
    else if between_lines && is_key Keymap.Input.Up then write (Move Line_up)
    else if between_lines && is_key Keymap.Input.Down then
      write (Move Line_down)
    else
      match Masc_tui_term.Text_cursor.edit_of_key norm with
      | Some edit -> write edit
      | None -> (m, [])
