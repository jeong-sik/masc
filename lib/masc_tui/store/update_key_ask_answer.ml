open Masc_tui_core
open Masc_tui_keymap

let study_key ~now (m : Model.t) (key : Keymap.Input.key_event) =
  let change f =
    let study_session = f m.runtime.study_session in
    { m with runtime = { m.runtime with study_session } }, []
  in
  let scroll delta =
    let layout = Study_layout.for_viewport m in
    change (Study_session.scroll_by ~max_scroll:layout.max_scroll (delta layout.content.h))
  in
  if key.mods.ctrl || key.mods.alt then
    Update_key_dispatch.quit_only ~now m key
  else match key.key with
    | Keymap.Input.Escape -> Update_actions.execute_action ~now m Keymap.Pop_back_or_close
    | Tab -> change Study_session.toggle_section
    | Char " " -> change Study_session.turn_over
    | Enter -> change Study_session.confirm
    | Left | Char "[" -> change (Study_session.move (-1))
    | Right | Char "]" -> change (Study_session.move 1)
    | Down | Char "j" -> scroll (fun _ -> 1)
    | Up | Char "k" -> scroll (fun _ -> -1)
    | Page_down -> scroll Fun.id
    | Page_up -> scroll Int.neg
    | Char "r" -> Study_window.refresh m
    | Char _ | Home | End | Backspace | Delete | Insert | Function _ -> m, []

let dispatch_ask_answer_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  match m.ask_modal with
  | None when Study_window.active m -> Some (study_key ~now m norm)
  | None -> (
      match norm.key with
      | Keymap.Input.Escape ->
          Some (Update_actions.execute_action ~now m Keymap.Pop_back_or_close)
      | Keymap.Input.Char _
      | Keymap.Input.Enter
      | Keymap.Input.Tab
      | Keymap.Input.Backspace
      | Keymap.Input.Delete
      | Keymap.Input.Insert
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Left
      | Keymap.Input.Right
      | Keymap.Input.Home
      | Keymap.Input.End
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down
      | Keymap.Input.Function _ ->
          None)
  | Some modal when modal.submitting -> (
      match norm.key with
      | Keymap.Input.Escape ->
          Some (Update_actions.execute_action ~now m Keymap.Pop_back_or_close)
      | Keymap.Input.Char _
      | Keymap.Input.Enter
      | Keymap.Input.Tab
      | Keymap.Input.Backspace
      | Keymap.Input.Delete
      | Keymap.Input.Insert
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Left
      | Keymap.Input.Right
      | Keymap.Input.Home
      | Keymap.Input.End
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down
      | Keymap.Input.Function _ -> (
          match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
          | Some act when Keymap.equal_action act Keymap.Quit_app ->
              Some (Update_actions.execute_action ~now m Keymap.Quit_app)
          | Some _ | None -> Some (m, [])))
  | Some modal when modal.editing_free_text -> (
      match Masc_tui_term.Text_cursor.edit_of_key norm with
      | Some edit ->
          Some (Ask_modal_draft.ask_modal_edit_free_text edit m modal, [])
      | None -> (
          match norm.key with
          | Keymap.Input.Escape ->
              Some
                ( {
                    m with
                    ask_modal =
                      Some (Ask_modal_draft.ask_modal_set_editing_free_text false modal);
                  }
                , [] )
          | Keymap.Input.Enter when norm.mods.ctrl || norm.mods.alt ->
              let m, _confirmed = Ask_modal_draft.ask_modal_confirm_free_text m modal in
              Some (Attention_answers.submit_ask_modal ~now m)
          | Keymap.Input.Enter ->
              Some (Update_actions.execute_action ~now m Keymap.Confirm_selected)
          | Keymap.Input.Tab when (not norm.mods.ctrl) && not norm.mods.alt ->
              Some
                (Update_actions.execute_action ~now m
                   (Keymap.Cycle_focus_pane
                      (if norm.mods.shift then Keymap.Prev else Keymap.Next)))
          | Keymap.Input.Up
          | Keymap.Input.Down
          | Keymap.Input.Page_up
          | Keymap.Input.Page_down
          | Keymap.Input.Insert
          | Keymap.Input.Function _ ->
              Some (m, [])
          | Keymap.Input.Backspace
          | Keymap.Input.Delete
          | Keymap.Input.Left
          | Keymap.Input.Right
          | Keymap.Input.Home
          | Keymap.Input.End
          | Keymap.Input.Char _ | Keymap.Input.Tab -> (
              match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
              | Some act when Keymap.equal_action act Keymap.Quit_app ->
                  Some (Update_actions.execute_action ~now m Keymap.Quit_app)
              | Some _ | None -> Some (m, []))))
  | Some modal -> (
      match norm.key with
      | Keymap.Input.Function _ ->
          (match Keymap.dispatch ~scope_chain:[Keymap.Unfocused_nav] norm with
           | Some action when Keymap.equal_action action Keymap.Open_study_review ->
               Some (Study_window.check_record m)
           | Some action when Keymap.equal_action action Keymap.Open_addon_question ->
               (match Study_window.next_question m with
                | Some row -> Some (Study_window.show_question row m)
                | None -> Some (m, []))
           | Some _ | None -> None)
      | Keymap.Input.Enter when norm.mods.ctrl || norm.mods.alt ->
          Some (Attention_answers.submit_ask_modal ~now m)
      | Keymap.Input.Char _
      | Keymap.Input.Enter
      | Keymap.Input.Tab
      | Keymap.Input.Backspace
      | Keymap.Input.Escape
      | Keymap.Input.Delete
      | Keymap.Input.Insert
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Left
      | Keymap.Input.Right
      | Keymap.Input.Home
      | Keymap.Input.End
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down -> (
          let norm = Keymap.replay_ime_event norm in
          let scroll amount =
            let view = Ask_prompt.for_viewport m modal in
            let modal = Ask_modal_draft.ask_modal_scroll_prompt ~max_scroll:view.max_scroll
                ~delta:(amount view.height) { modal with prompt_scroll = view.offset } in
            Some ({ m with ask_modal = Some modal }, []) in
          let plain = Update_key_text.is_printable_key norm in
          match norm.key with
          | Keymap.Input.Char ("/" | "B") when modal.study_notes <> [] && plain ->
              let modal = { modal with notes_open = not modal.notes_open; prompt_scroll = 0 } in
              Some ({ m with ask_modal = Some modal }, [])
          | Keymap.Input.Page_down when modal.notes_open && plain -> scroll Fun.id
          | Keymap.Input.Page_up when modal.notes_open && plain -> scroll Int.neg
          | Keymap.Input.Char "J" when plain -> scroll (fun _ -> 1)
          | Keymap.Input.Char "K" when plain -> scroll (fun _ -> -1)
          | Keymap.Input.Down when norm.mods.shift && plain -> scroll (fun _ -> 1)
          | Keymap.Input.Up when norm.mods.shift && plain -> scroll (fun _ -> -1)
          | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.Down))
          | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.Up))
          | Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.Home))
          | Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m (Keymap.Move Keymap.End))
          | Keymap.Input.Char " " when Update_key_text.is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Toggle_expand)
          | Keymap.Input.Char "i" when Update_key_text.is_printable_key norm -> (
              match Ask_modal_draft.ask_modal_current_question modal with
              | Some q when q.allow_free_text ->
                  Some
                    ( {
                        m with
                        ask_modal = Some (Ask_modal_draft.ask_modal_enter_free_text modal);
                      }
                    , [] )
              | Some _ | None -> Some (m, []))
          | Keymap.Input.Char "C" when Option.is_none modal.lane_addon_declaration_id
                                       && Update_key_text.is_printable_key norm ->
              Some
                (Nav_jump.jump_to_keeper ~preserve_return:true
                   ~tab:Nav.Keeper_chat m modal.ask.keeper)
          | Keymap.Input.Char "[" when Update_key_text.is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m
                   (Keymap.Sub_tab Keymap.Prev))
          | Keymap.Input.Char "]" when Update_key_text.is_printable_key norm ->
              Some
                (Update_actions.execute_action ~now m
                   (Keymap.Sub_tab Keymap.Next))
          | Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Open_help)
          | Keymap.Input.Char s
            when Update_key_text.is_printable_key norm && Int.equal (String.length s) 1 -> (
              match Ask_modal_draft.ask_choice_index_of_char s.[0] with
              | Some idx -> (
                  match Ask_modal_draft.ask_modal_current_question modal with
                  | Some q when idx >= 0 && idx < List.length q.choices ->
                      Some
                        (Ask_modal_draft.ask_modal_toggle_or_select_choice idx m modal, [])
                  | Some _ | None -> Some (m, []))
              | None -> Some (m, []))
          | Keymap.Input.Char _
          | Keymap.Input.Enter
          | Keymap.Input.Tab
          | Keymap.Input.Backspace
          | Keymap.Input.Escape
          | Keymap.Input.Delete
          | Keymap.Input.Insert
          | Keymap.Input.Up
          | Keymap.Input.Down
          | Keymap.Input.Left
          | Keymap.Input.Right
          | Keymap.Input.Home
          | Keymap.Input.End
          | Keymap.Input.Page_up
          | Keymap.Input.Page_down
          | Keymap.Input.Function _ ->
              None))
