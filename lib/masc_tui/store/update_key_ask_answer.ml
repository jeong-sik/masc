open Masc_tui_core
open Masc_tui_keymap

let ask_modal_prompt_max_scroll (m : Model.t) (modal : Model.ask_modal) =
  match Model.ask_modal_current_question modal with
  | None -> 0
  | Some q ->
      let rect_w = Int.max 0 m.viewport.cols in
      let rect_h = Int.max 0 (m.viewport.rows - 2) in
      let max_w = Int.max 0 (rect_w - 2) in
      let max_h = Int.max 0 (rect_h - 2) in
      let desired_w = Int.max 66 (rect_w * 3 / 4) in
      let w = Int.min max_w (Int.min 96 desired_w) in
      let desired_h = Int.max 16 (rect_h - 4) in
      let h = Int.min max_h (Int.min 32 desired_h) in
      let inner_w = if w >= 2 && h >= 2 then w - 2 else 0 in
      let inner_h = if w >= 2 && h >= 2 then h - 2 else 0 in
      if inner_w <= 0 || inner_h <= 0 then 0
      else
        let pad_x = if inner_w >= 48 then 2 else 1 in
        let content_w = Int.max 1 (inner_w - (2 * pad_x)) in
        let live_status = Model.ask_live_status m modal.ask.ask_id in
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
        let total_rows = List.length (Model.ask_modal_rows q) in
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
            Model.ask_modal_prompt_markdown ~compact:(md_h <= 4) modal.ask q
          in
          let total_lines =
            List.length
              (Masc_tui_ui.Markdown.render_lines ~theme ~width:content_w
                 prompt_md)
          in
          Int.max 0 (total_lines - md_h)

let dispatch_ask_answer_overlay_key ~now (m : Model.t)
    (norm : Keymap.Input.key_event) =
  match m.ask_modal with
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
      match norm.key with
      | Keymap.Input.Escape ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_set_editing_free_text false modal);
              }
            , [] )
      | Keymap.Input.Enter when norm.mods.ctrl || norm.mods.alt ->
          let modal', _confirmed = Model.ask_modal_confirm_free_text modal in
          Some
            (Attention_answers.submit_ask_modal ~now { m with ask_modal = Some modal' })
      | Keymap.Input.Enter ->
          Some (Update_actions.execute_action ~now m Keymap.Confirm_selected)
      | Keymap.Input.Backspace ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_backspace_free_text modal);
              }
            , [] )
      | Keymap.Input.Delete ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_delete_free_text modal);
              }
            , [] )
      | Keymap.Input.Left ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Left modal);
              }
            , [] )
      | Keymap.Input.Right ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Right modal);
              }
            , [] )
      | Keymap.Input.Home ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Home modal);
              }
            , [] )
      | Keymap.Input.End ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `End modal);
              }
            , [] )
      | Keymap.Input.Char "a" when norm.mods.ctrl && not norm.mods.alt ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `Home modal);
              }
            , [] )
      | Keymap.Input.Char "e" when norm.mods.ctrl && not norm.mods.alt ->
          Some
            ( {
                m with
                ask_modal =
                  Some (Model.ask_modal_move_free_text_cursor `End modal);
              }
            , [] )
      | Keymap.Input.Char "u" when norm.mods.ctrl && not norm.mods.alt ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_kill_free_text_start modal);
              }
            , [] )
      | Keymap.Input.Tab when (not norm.mods.ctrl) && not norm.mods.alt ->
          Some
            (Update_actions.execute_action ~now m
               (Keymap.Cycle_focus_pane
                  (if norm.mods.shift then Keymap.Prev else Keymap.Next)))
      | Keymap.Input.Char s when Update_key_text.is_printable_key norm ->
          Some
            ( {
                m with
                ask_modal = Some (Model.ask_modal_insert_free_text s modal);
              }
            , [] )
      | Keymap.Input.Up
      | Keymap.Input.Down
      | Keymap.Input.Page_up
      | Keymap.Input.Page_down
      | Keymap.Input.Insert
      | Keymap.Input.Function _ ->
          Some (m, [])
      | Keymap.Input.Char _ | Keymap.Input.Tab -> (
          match Keymap.dispatch ~scope_chain:[ Keymap.Global ] norm with
          | Some act when Keymap.equal_action act Keymap.Quit_app ->
              Some (Update_actions.execute_action ~now m Keymap.Quit_app)
          | Some _ | None -> Some (m, [])))
  | Some modal -> (
      match norm.key with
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
      | Keymap.Input.Page_down
      | Keymap.Input.Function _ -> (
          let norm = Keymap.replay_ime_event norm in
          match norm.key with
          | Keymap.Input.Char "J" when Update_key_text.is_printable_key norm ->
              let max_scroll = ask_modal_prompt_max_scroll m modal in
              Some
                ( {
                    m with
                    ask_modal =
                      Some
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:1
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
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:(-1)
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
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:1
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
                        (Model.ask_modal_scroll_prompt ~max_scroll ~delta:(-1)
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
              match Model.ask_modal_current_question modal with
              | Some q when q.allow_free_text ->
                  Some
                    ( {
                        m with
                        ask_modal = Some (Model.ask_modal_enter_free_text modal);
                      }
                    , [] )
              | Some _ | None -> Some (m, []))
          | Keymap.Input.Char "C" when Update_key_text.is_printable_key norm ->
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
              match Model.ask_choice_index_of_char s.[0] with
              | Some idx -> (
                  match Model.ask_modal_current_question modal with
                  | Some q when idx >= 0 && idx < List.length q.choices ->
                      Some
                        ( {
                            m with
                            ask_modal =
                              Some
                                (Model.ask_modal_toggle_or_select_choice idx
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
