open Masc_tui_core
open Masc_tui_protocol
open Update_action_reads
open Update_action_steps

let info ~now say m = (Model.with_toast ~now ~level:Model.Toast_info say m, [])

(* [/btw] asks beside the work: its answer stays until Enter closes it. *)
let btw_is_over (m : Model.t) =
  match m.drafts.btw with
  | Btw_answered _ | Btw_failed _ -> true
  | Btw_idle | Btw_sending _ | Btw_streaming _ -> false

let close_btw (m : Model.t) =
  let nav = { m.nav with overlay = None; filter_focused = false; dialog_scroll_offset = 0 } in
  ({ m with nav; drafts = Drafts.clear_btw m.drafts; inline_modal = None }, [])

(* Sends the answers when every question has one, or goes to the next that has none. *)
let answer_or_go_on ~now (m : Model.t) (modal : Model.ask_modal) =
  let m = { m with ask_modal = Some modal } in
  match Ask_modal_draft.ask_modal_build_answers modal with
  | Ok _ -> Attention_answers.submit_ask_modal ~now m
  | Error unanswered ->
      let modal = Ask_modal_draft.ask_modal_select_question unanswered modal in
      ({ m with ask_modal = Some modal }, [])

let ask_answer ~now (m : Model.t) (modal : Model.ask_modal) =
  let go_on = answer_or_go_on ~now m in
  let stay modal = ({ m with ask_modal = Some modal }, []) in
  if modal.editing_free_text then
    let modal, has_text = Ask_modal_draft.ask_modal_confirm_free_text modal in
    if has_text then go_on modal
    else
      info ~now
        (Say.make ~ko:"직접 입력 내용이 비어 있습니다" ~en:"Free-text input is empty")
        { m with ask_modal = Some modal }
  else
    match
      ( Ask_modal_draft.ask_modal_current_question modal
      , Ask_modal_draft.ask_modal_current_row modal )
    with
    | Some question, Some (Ask_row_choice (index, _)) -> (
        let chosen () = Ask_modal_draft.ask_modal_toggle_or_select_choice index modal in
        match question.mode with
        | Ask_single -> go_on (chosen ())
        | Ask_multi ->
            let draft = Ask_modal_draft.ask_question_draft_for modal question in
            if
              Ask_modal_draft.equal_ask_answer_mode draft.mode Model.Ask_mode_choices
              && draft.choice_ids <> []
            then go_on modal
            else stay (chosen ()))
    | Some question, Some Ask_row_free_text ->
        if question.allow_free_text then stay (Ask_modal_draft.ask_modal_enter_free_text modal)
        else (m, [])
    | Some _, Some Ask_row_skip -> go_on (Ask_modal_draft.ask_modal_set_skipped modal)
    | None, _ | Some _, None -> (m, [])

(* A preference of this TUI takes effect as it is written; anything else waits
   to be saved. *)
let staged ~now (m : Model.t) config ~key ~otherwise =
  match Option.bind key (fun key -> apply_staged_tui_pref_if_needed ~now ~key m config) with
  | Some applied -> applied
  | None -> otherwise { m with config }

let commit_field ~now (m : Model.t) =
  let naming_a_keeper = Config_store.is_editing_new_keeper_name m.config in
  match Config_store.commit_edit_field m.config with
  | Error reason ->
      (Model.with_toast ~now ~level:Model.Toast_warning (Say.literal reason) m, [])
  | Ok config ->
      staged ~now m config ~key:m.config.editing_field_key
        ~otherwise:
          (info ~now
             (if naming_a_keeper then
                let name = config.new_keeper_name in
                Say.make
                  ~ko:("새 Keeper 이름 설정됨: " ^ name ^ " (Ctrl+S 저장)")
                  ~en:("New keeper name set: " ^ name ^ " (Ctrl+S to save)")
              else
                Say.make ~ko:"변경값이 스테이징됨 (d: 미리보기 · Ctrl+S: 저장)"
                  ~en:"Staged field change (d: dry-run diff · Ctrl+S: save)"))

let edit_field ~now (m : Model.t) config =
  let config = sync_settings_live_tui m config in
  let key =
    Option.map
      (fun (f : Wire_config.schema_field) -> f.full_key)
      (Config_store.selected_field config)
  in
  match Config_store.begin_edit_selected config with
  | Error reason -> info ~now (Say.literal reason) { m with config }
  | Ok config when Config_store.is_editing_field config -> ({ m with config }, [])
  | Ok config -> staged ~now m config ~key ~otherwise:(fun m -> (m, []))

let settings ~now (m : Model.t) =
  if Config_store.is_editing_field m.config then commit_field ~now m
  else
    let config =
      if Config_store.is_two_pane_width ~cols:m.viewport.cols then m.config
      else Config_store.set_pane Config_store.Pane_inspector m.config
    in
    match config.settings_pane with
    | Pane_inspector -> edit_field ~now m config
    | Pane_tree ->
        let config = Config_store.toggle_tree_node config in
        let nav = { m.nav with overlay = Some (Nav.Settings config.active_tab) } in
        ({ m with nav; config }, [])

let in_overlay ~now ~press (m : Model.t) : Nav.overlay -> _ = function
  | Palette -> Update_palette_confirm.confirm ~now ~press m
  | Inline_action form ->
      if Nav.equal_inline_action_kind form Nav.Btw_query && btw_is_over m then close_btw m
      else Update_nav_submit.submit_inline_modal ~now m
  | Ask_answer -> (
      match m.ask_modal with Some modal -> ask_answer ~now m modal | None -> (m, []))
  | Settings _ -> settings ~now m
  | Incidents ->
      if Option.is_some (Incidents.selected_entry m.incidents) then
        ({ m with incidents = Incidents.toggle_zoom m.incidents }, [])
      else (m, [])
  | Queue_context Drawer_context -> (
      match active_keeper_for_context m with
      | Some name ->
          Nav_jump.jump_to_keeper ~preserve_return:true ~tab:Nav.Keeper_trace
            ~trace_section:Keeper_context_store.Trace_context m name
      | None -> (m, []))
  | Queue_context (Drawer_queue | Drawer_schedules) | Account | Help | System_gate _ -> (m, [])

let confirm_selected ~now ~press (m : Model.t) =
  if Sidebar_layout.sidebar_has_focus m then Nav_open.activate_sidebar_cursor m
  else
    match m.nav.overlay with
    | Some overlay -> in_overlay ~now ~press m overlay
    | None ->
        if Drafts.is_focused m.drafts then
          Update_composer_send.submit ~now ~mode:Drafts.Mode_follow_up m
        else Nav_enter.dive_selected m
