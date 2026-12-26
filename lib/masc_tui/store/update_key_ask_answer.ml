open Masc_tui_core
open Masc_tui_keymap

let ask_modal_prompt_max_scroll (m : Model.t) (modal : Model.ask_modal) =
  match Ask_modal_draft.ask_modal_current_question modal with
  | None -> 0
  | Some q ->
      let rect_w = Int.max 0 m.viewport.cols in
      let rect_h = Int.max 0 (m.viewport.rows - 2) in
      let rect = Rect.make ~x:0 ~y:1 ~w:rect_w ~h:rect_h in
      let inner = Masc_tui_ui.Card.inner_rect (Study_layout.modal_rect ~rect) in
      let inner_w = inner.w and inner_h = inner.h in
      if inner_w <= 0 || inner_h <= 0 then 0
      else
        let pad_x = if inner_w >= 48 then 2 else 1 in
        let content_w = Int.max 1 (inner_w - (2 * pad_x)) in
        let live_status = Ask_modal_draft.ask_live_status m modal in
        let banner_h =
          match live_status with
          | Model.Ask_live_closed | Model.Ask_live_in_flight -> 1
          | Model.Ask_live_open ->
              if modal.submitting || Option.is_some modal.error then 1 else 0
        in
        let chips_h = if modal.ask.questions <> [] then 2 else 0 in
        let rem0 = Int.max 0 (inner_h - banner_h - chips_h) in
        let footer_h = if rem0 >= 5 then 1 else 0 in
        let body_h = Int.max 0 (rem0 - footer_h) in
        let sep_h = if body_h >= 6 then 1 else 0 in
        let avail_h = Int.max 0 (body_h - sep_h) in
        let total_rows = List.length (Ask_modal_draft.ask_modal_rows q) in
        let min_rows_h =
          Int.min (Int.max 2 total_rows) (Int.max 2 ((avail_h + 1) / 2))
        in
        let md_h =
          if avail_h <= min_rows_h then 0
          else Int.min (avail_h - min_rows_h) (Int.max 2 (avail_h / 3))
        in
        if md_h <= 0 then 0
        else
          let theme = Theme.of_preset m.theme_preset in
          let prompt_md =
            Ask_modal_draft.ask_modal_prompt_markdown ~compact:(md_h <= 4) modal.ask q
          in
          let total_lines =
            List.length
              (Masc_tui_ui.Markdown.render_lines ~theme ~width:content_w
                 prompt_md)
          in
          Int.max 0 (total_lines - md_h)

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
          Some
            ( { m with ask_modal = Some (Ask_modal_draft.ask_modal_edit_free_text edit modal) }
            , [] )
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
              let modal', _confirmed = Ask_modal_draft.ask_modal_confirm_free_text modal in
              Some
                (Attention_answers.submit_ask_modal ~now { m with ask_modal = Some modal' })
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
          match norm.key with
          | Keymap.Input.Char "J" when Update_key_text.is_printable_key norm ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Ask_modal_draft.ask_modal_scroll_prompt ~max_scroll ~delta:1
                           modal);
                  }
                , [] )
          | Keymap.Input.Char "K" when Update_key_text.is_printable_key norm ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Ask_modal_draft.ask_modal_scroll_prompt ~max_scroll ~delta:(-1)
                           modal);
                  }
                , [] )
          | Keymap.Input.Down when norm.mods.shift && not norm.mods.ctrl && not norm.mods.alt ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Ask_modal_draft.ask_modal_scroll_prompt ~max_scroll ~delta:1
                           modal);
                  }
                , [] )
          | Keymap.Input.Up when norm.mods.shift && not norm.mods.ctrl && not norm.mods.alt ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Ask_modal_draft.ask_modal_scroll_prompt ~max_scroll ~delta:(-1)
                           modal);
                  }
                , [] )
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
                        ( {
                            m with
                            ask_modal =
                              Some
                                (Ask_modal_draft.ask_modal_toggle_or_select_choice idx
                                   modal);
                          }
                        , [] )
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
