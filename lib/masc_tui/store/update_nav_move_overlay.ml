open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let move_palette ~delta (m : Model.t) =
  let len = Palette_search.palette_len m in
  let selected = Text_util.clamp_index len (m.palette.selected + delta) in
  let list_h =
    let modal_h = min (max 0 (m.viewport.rows - 4)) 22 in
    let inner_h = max 0 (modal_h - 2) in
    max 1 (inner_h - 3)
  in
  let palette_scroll_offset, _ =
    Masc_tui_ui.Table.compute_viewport ~total_rows:(max 1 len)
      ~viewport_rows:list_h ~scroll:m.nav.palette_scroll_offset
      ~selected:(Some selected)
  in
  ( {
      m with
      palette = { m.palette with selected };
      nav = { m.nav with palette_scroll_offset };
    }
  , [] )

let move_settings ~delta ~viewport_rows (m : Model.t) (dir : Keymap.move_dir) =
  let two_pane = Config_store.is_two_pane_width ~cols:m.viewport.cols in
  let cfg0 =
    if not two_pane then
      Config_store.set_pane Config_store.Pane_inspector m.config
    else m.config
  in
  let config =
    match dir with
    | Keymap.Left ->
        if
          two_pane
          && Config_store.equal_settings_pane cfg0.settings_pane Config_store.Pane_tree
        then Config_store.collapse_or_leave cfg0
        else cfg0
    | Keymap.Right ->
        if
          two_pane
          && Config_store.equal_settings_pane cfg0.settings_pane Config_store.Pane_tree
        then Config_store.expand_or_enter cfg0
        else cfg0
    | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
    | Keymap.Home | Keymap.End ->
        Config_store.move_selection ~viewport_rows ~delta cfg0
  in
  let nav = { m.nav with overlay = Some (Nav.Settings config.active_tab) } in
  ({ m with nav; config }, [])

let move_incidents ~delta ~viewport_rows (m : Model.t) =
  if m.incidents.zoomed then
    let max_scroll = Infra_scroll_limits.incidents_detail_max_scroll m in
    ( {
        m with
        incidents = Incidents.move_detail_scroll ~max_scroll ~delta m.incidents;
      }
    , [] )
  else
    ( {
        m with
        incidents = Incidents.move_selection ~viewport_rows ~delta m.incidents;
      }
    , [] )

let takes_keys (modal : Model.inline_modal_state) (m : Model.t) =
  (not modal.submitting)
  &&
  match modal.kind, m.drafts.btw with
  | Nav.Btw_query, Drafts.Btw_idle -> true
  | ( Nav.Btw_query
    , ( Drafts.Btw_sending _
      | Drafts.Btw_streaming _
      | Drafts.Btw_answered _
      | Drafts.Btw_failed _ ) ) ->
      false
  | ( ( Nav.Gate_reject _
      | Nav.Verification_reject _
      | Nav.Harness_overrule _
      | Nav.Task_cancel _
      | Nav.Goal_drop _
      | Nav.Schedule_form
      | Nav.Connector_form
      | Nav.Repo_add_form
      | Nav.Board_new_post
      | Nav.Board_goal_proposal
      | Nav.Goal_confirmation_proof
      | Nav.Memory_act_form
      | Nav.Wiki_edit_form
      | Nav.Ma_provider_login_form
      | Nav.Ma_provider_key_add_form
      | Nav.Ma_provider_key_replace_form _
      | Nav.Ma_provider_key_remove_confirm _
      | Nav.Ma_provider_verify_form _
      | Nav.Ma_keeper_create_form
      | Nav.Ma_keeper_assign_form _
      | Nav.Ma_keeper_turn_form _
      | Nav.Board_comment _
      | Nav.Github_token_form _
      | Nav.Code_finder_form
      | Nav.Code_search_form
      | Nav.Keeper_control_confirm _
      | Nav.Keeper_clear_form _
      | Nav.Keeper_operator_note_form _
      | Nav.Discord_reply_form _
      | Nav.Tool_execute_form _
      | Nav.Skill_create_form
      | Nav.Skill_edit_form _
      | Nav.Skill_delete_confirm _
      | Nav.Prompt_override_form _
      | Nav.Preset_create_form
      | Nav.Runtime_param_set_form _
      | Nav.Addon_decl_form _
      | Nav.Addon_act_form _
      | Nav.Browser_interact_form _
      | Nav.Task_create_form
      | Nav.Task_transition_form _
      | Nav.Task_link_goal _
      | Nav.Goal_upsert_form _
      | Nav.Board_delete_post _
      | Nav.Keeper_lifecycle_form _
      | Nav.Keeper_purge_confirm _
      | Nav.Addon_attach_form
      | Nav.Addon_detach_confirm _
      | Nav.Addon_invoke_action _
      | Nav.Setup_login_input_form _ )
    , _ ) ->
      true

let move_inline_action ~delta (m : Model.t) (dir : Keymap.move_dir) =
  match m.inline_modal with
  | None -> (m, [])
  | Some modal ->
      if not (takes_keys modal m) then
        match modal.kind with
        | Nav.Btw_query ->
            let max_scroll = Chat_submit.btw_max_scroll m in
            let btw_scroll_offset =
              Store_scroll.clamp_scroll ~max_scroll (m.nav.btw_scroll_offset + delta)
            in
            ({ m with nav = { m.nav with btw_scroll_offset } }, [])
        | Nav.Gate_reject _
        | Nav.Verification_reject _
        | Nav.Harness_overrule _
        | Nav.Task_cancel _
        | Nav.Goal_drop _
        | Nav.Schedule_form
        | Nav.Connector_form
        | Nav.Repo_add_form
        | Nav.Board_new_post
        | Nav.Board_goal_proposal
        | Nav.Goal_confirmation_proof
        | Nav.Memory_act_form
        | Nav.Wiki_edit_form
        | Nav.Ma_provider_login_form
        | Nav.Ma_provider_key_add_form
        | Nav.Ma_provider_key_replace_form _
        | Nav.Ma_provider_key_remove_confirm _
        | Nav.Ma_provider_verify_form _
        | Nav.Ma_keeper_create_form
        | Nav.Ma_keeper_assign_form _
        | Nav.Ma_keeper_turn_form _
        | Nav.Board_comment _
        | Nav.Github_token_form _
        | Nav.Code_finder_form
        | Nav.Code_search_form
        | Nav.Keeper_control_confirm _
        | Nav.Keeper_clear_form _
        | Nav.Keeper_operator_note_form _
        | Nav.Discord_reply_form _
        | Nav.Tool_execute_form _
        | Nav.Skill_create_form
        | Nav.Skill_edit_form _
        | Nav.Skill_delete_confirm _
        | Nav.Prompt_override_form _
        | Nav.Preset_create_form
        | Nav.Runtime_param_set_form _
        | Nav.Addon_decl_form _
        | Nav.Addon_act_form _
        | Nav.Browser_interact_form _
        | Nav.Task_create_form
        | Nav.Task_transition_form _
        | Nav.Task_link_goal _
        | Nav.Goal_upsert_form _
        | Nav.Board_delete_post _
        | Nav.Keeper_lifecycle_form _
        | Nav.Keeper_purge_confirm _
        | Nav.Addon_attach_form
        | Nav.Addon_detach_confirm _
        | Nav.Addon_invoke_action _
        | Nav.Setup_login_input_form _ ->
            (m, [])
      else
        let next_modal =
          match dir with
          | Keymap.Up -> Modal_form.modal_cycle_field ~delta:(-1) modal
          | Keymap.Down -> Modal_form.modal_cycle_field ~delta:1 modal
          | Keymap.Left
          | Keymap.Right
          | Keymap.Home
          | Keymap.End
          | Keymap.Page_up
          | Keymap.Page_down ->
              modal
        in
        let modal_edit_cursor =
          match dir with
          | Keymap.Up | Keymap.Down ->
              String.length (Modal_form.modal_active_field_value next_modal)
          | Keymap.Left
          | Keymap.Right
          | Keymap.Home
          | Keymap.End
          | Keymap.Page_up
          | Keymap.Page_down ->
              m.nav.modal_edit_cursor
        in
        ( {
            m with
            inline_modal = Some next_modal;
            nav = { m.nav with modal_edit_cursor };
          }
        , [] )

let move_ask_answer (m : Model.t) (dir : Keymap.move_dir) =
  match m.ask_modal with
  | None -> (m, [])
  | Some modal ->
      let next_modal =
        if modal.editing_free_text then
          match dir with
          | Keymap.Left -> Ask_modal_draft.ask_modal_edit_free_text (Move Left) modal
          | Keymap.Right ->
              Ask_modal_draft.ask_modal_edit_free_text (Move Right) modal
          | Keymap.Home -> Ask_modal_draft.ask_modal_edit_free_text (Move Line_start) modal
          | Keymap.End -> Ask_modal_draft.ask_modal_edit_free_text (Move Line_end) modal
          | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down ->
              modal
        else
          match dir with
          | Keymap.Up -> Ask_modal_draft.ask_modal_move_cursor ~delta:(-1) modal
          | Keymap.Down -> Ask_modal_draft.ask_modal_move_cursor ~delta:1 modal
          | Keymap.Page_up -> Ask_modal_draft.ask_modal_move_cursor ~delta:(-5) modal
          | Keymap.Page_down -> Ask_modal_draft.ask_modal_move_cursor ~delta:5 modal
          | Keymap.Home -> Ask_modal_draft.ask_modal_set_cursor 0 modal
          | Keymap.End -> Ask_modal_draft.ask_modal_set_cursor Store_scroll.past_the_end modal
          | Keymap.Left | Keymap.Right -> modal
      in
      ({ m with ask_modal = Some next_modal }, [])

let scroll_queue_context ~delta ~tab (m : Model.t) (dir : Keymap.move_dir) =
  match dir with
  | Keymap.Left | Keymap.Right -> (m, [])
  | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
  | Keymap.Home | Keymap.End ->
      let max_scroll = Update_nav_scroll_limits.queue_context_max_scroll m tab in
      let queue_scroll_offset =
        Store_scroll.clamp_scroll ~max_scroll (m.nav.queue_scroll_offset + delta)
      in
      ({ m with nav = { m.nav with queue_scroll_offset } }, [])

let move_account ~delta (m : Model.t) =
  ({ m with account = Account_store.move_selection ~delta m.account }, [])

let scroll_help ~delta (m : Model.t) =
  let max_scroll = Update_nav_scroll_limits.help_max_scroll m in
  let help_scroll_offset =
    Store_scroll.clamp_scroll ~max_scroll (m.nav.help_scroll_offset + delta)
  in
  ({ m with nav = { m.nav with help_scroll_offset } }, [])

let media_viewer_max_scroll (m : Model.t) =
  let w = min (max 0 (m.viewport.cols - 4)) 78 in
  let h = min (max 0 (m.viewport.rows - 2)) 15 in
  if w < 2 || h < 2 then 0
  else
    let inner_w = max 0 (w - 2) in
    let inner_h = max 0 (h - 2) in
    let pad_x = if inner_w >= 48 then 2 else 1 in
    let content_w = max 1 (inner_w - (2 * pad_x)) in
    let content_h = inner_h in
    let body_h = max 0 (content_h - 3) in
    if body_h <= 0 then 0
    else
      let total_lines =
        match Pane_focus.focused_artifact m with
        | None -> 0
        | Some art -> (
            let detail_opt =
              Knowledge_documents_store.artifact_detail_for_entry art m.knowledge
            in
            let raw_body =
              match detail_opt with
              | Some d -> d.content
              | None -> ""
            in
            if String.equal (String.trim raw_body) "" then 0
            else
              let theme = Theme.of_preset m.theme_preset in
              match
                ( m.knowledge.artifact_view_mode
                , Wire_artifacts.artifact_format_of_entry art )
              with
              | `Document, `Html ->
                  List.length
                    (Masc_tui_ui.Html_doc.render_lines ~theme
                       ~width:content_w ~lang:m.lang raw_body)
              | `Document, `Markdown ->
                  let is_json = Knowledge_documents_store.is_json_artifact art in
                  if is_json then
                    let pretty =
                      match Yojson.Safe.from_string raw_body with
                      | j -> Yojson.Safe.pretty_to_string j
                      | exception Yojson.Json_error _ -> raw_body
                    in
                    List.length (String.split_on_char '\n' pretty)
                  else
                    List.length
                      (Masc_tui_ui.Markdown.render_lines ~theme ~width:content_w raw_body)
              | `Raw_source, (`Html | `Markdown) ->
                  List.length (String.split_on_char '\n' raw_body))
      in
      max 0 (total_lines - body_h)

let scroll_media_viewer ~delta (m : Model.t) (dir : Keymap.move_dir) =
  match dir with
  | Keymap.Left | Keymap.Right -> (m, [])
  | Keymap.Up | Keymap.Down | Keymap.Page_up | Keymap.Page_down
  | Keymap.Home | Keymap.End ->
      let max_scroll = media_viewer_max_scroll m in
      let detail_scroll_offset =
        Store_scroll.clamp_scroll ~max_scroll (m.knowledge.detail_scroll_offset + delta)
      in
      ( { m with knowledge = { m.knowledge with detail_scroll_offset } }
      , [] )

let apply_move ~delta ~viewport_rows (overlay : Nav.overlay) (m : Model.t) dir =
  match overlay with
  | Nav.Palette -> move_palette ~delta m
  | Nav.Settings _ -> move_settings ~delta ~viewport_rows m dir
  | Nav.Incidents -> move_incidents ~delta ~viewport_rows m
  | Nav.Inline_action _ -> move_inline_action ~delta m dir
  | Nav.Ask_answer -> move_ask_answer m dir
  | Nav.Queue_context tab -> scroll_queue_context ~delta ~tab m dir
  | Nav.Account -> move_account ~delta m
  | Nav.Help -> scroll_help ~delta m
  | Nav.System_gate Nav.Media_viewer -> scroll_media_viewer ~delta m dir
  | Nav.System_gate (Nav.Auth_gate | Nav.Server_offline | Nav.Micro_viewport) -> (m, [])
