open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let on_knowledge (m : Model.t) tab =
  Nav.equal_workspace m.nav.workspace Nav.Knowledge
  && Nav.equal_knowledge_tab m.knowledge.active_tab tab

let on_infra (m : Model.t) tab =
  Nav.equal_workspace m.nav.workspace Nav.Infra
  && Nav.equal_infra_tab m.infra.active_tab tab

let on_runtime (m : Model.t) tab =
  Nav.equal_workspace m.nav.workspace Nav.Runtime
  && Nav.equal_runtime_tab m.runtime.active_tab tab

let on_keepers (m : Model.t) tab =
  Nav.equal_workspace m.nav.workspace Nav.Keepers
  && Nav.equal_keeper_tab m.fleet.keeper_dive_tab tab

(* Korean typed at a chat goes into its message box, focused or not. Read as
   the Latin keys under it, it would open forms. *)
let write_korean (m : Model.t) (norm : Keymap.Input.key_event) =
  match (Update_key_text.key_char_opt norm.key, Model.selected_keeper_name m)
  with
  | Some typed, Some keeper
    when Update_key_text.is_printable_key norm
         && Update_key_text.is_korean_char typed
         && Model.is_in_keeper_chat m ->
      let drafts =
        m.drafts
        |> Drafts.set_active_keeper keeper
        |> Drafts.set_focus true |> Drafts.insert_text typed
      in
      Some ({ m with drafts }, [])
  | (Some _ | None), (Some _ | None) -> None

let scroll_goal_measure (m : Model.t) (key : Keymap.Input.key_event) =
  let goal =
    if Pane_layout.is_work_goal_zoomed m then Work_store.selected_goal m.work
    else None
  in
  match goal with
  | None -> None
  | Some goal ->
      let scroll delta =
        Some (Work_scroll_limits.scroll_goal_dive_criteria ~delta m goal, [])
      in
      let holds_shift arrow =
        key.mods.shift
        && Update_key_text.is_printable_key key
        && Keymap.Input.equal_key key.key arrow
      in
      let has_more () =
        Work_scroll_limits.goal_dive_criteria_max_scroll m goal > 0
      in
      if holds_shift Keymap.Input.Down then scroll 1
      else if holds_shift Keymap.Input.Up then scroll (-1)
      else if Update_key_text.types "K" key && has_more () then scroll (-1)
      else if
        Update_key_text.types "J" key
        && Option.is_none (Fast_approval_strip.fast_approval_strip_item m)
        && has_more ()
      then scroll 1
      else None

let board_images (m : Model.t) =
  match Knowledge_board_store.board_detail_post m.knowledge with
  | None -> []
  | Some post ->
      let on_comments =
        match Observed.to_option m.knowledge.active_thread with
        | Some (thread_post, comments)
          when String.equal thread_post.id post.id ->
            List.concat_map
              (fun (comment : Wire_board.board_comment) -> comment.attachments)
              comments
        | Some _ | None -> []
      in
      Wire_board.given_attachments (post.attachments @ on_comments)
      |> List.filter (fun (attachment : Wire_attachment.t) ->
             Wire_attachment.is_raster_image_mime attachment.mime_type)
      |> List.map Wire_chat_history.retained_image_of_attachment

let chat_images (m : Model.t) =
  match Model.target_keeper m with
  | Some keeper -> Chat_media.collect_chat_images ~model:m ~keeper
  | None -> []

let inspect ~now (m : Model.t) images ~when_none =
  match images with
  | [] -> (Model.with_toast ~now ~level:Model.Toast_info when_none m, [])
  | _ :: _ ->
      let m, opening =
        Nav_open.open_overlay
          (Image_inspector_model.open_image_inspector
             ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now)
             ~images m)
          (Nav.System_gate Nav.Media_viewer)
      in
      let fetch (image : Wire_chat_history.retained_image) =
        Cmd.Fetch_inspector_image
          { epoch = m.epoch; url = image.media_path; format_png = true }
      in
      let shown =
        Option.bind m.image_inspector
          Image_inspector_model.current_inspected_image
      in
      (m, opening @ List.map fetch (Option.to_list shown))

let open_media ~now (m : Model.t) =
  if on_knowledge m Nav.Knowledge_artifacts then
    if Option.is_none (Pane_focus.focused_artifact m) then None
    else
      Some
        (Nav_open.open_overlay
           (Image_inspector_model.close_image_inspector m)
           (Nav.System_gate Nav.Media_viewer))
  else if on_knowledge m Nav.Knowledge_board then
    Some
      (inspect ~now m (board_images m)
         ~when_none:
           (Say.make ~ko:"이 게시글에 검사할 이미지가 없습니다"
              ~en:"No images on this board post to inspect"))
  else if on_keepers m Nav.Keeper_chat then
    Some
      (inspect ~now m (chat_images m)
         ~when_none:
           (Say.make ~ko:"이 대화에 검사할 이미지가 없습니다"
              ~en:"No images in this conversation to inspect"))
  else None

let press_on_body ~now (m : Model.t) norm =
  let key = Keymap.replay_ime_event norm in
  let no_inspector = Option.is_none (Model.active_inspector m) in
  match if no_inspector then write_korean m norm else None with
  | Some _ as written -> written
  | None ->
      if
        Update_key_text.types "D" key
        && Pane_focus.is_memory_diff_pin_surface m
      then Some (Memory_diagram_open.pin_memory_diff_range m)
      else if not no_inspector then None
      else if on_runtime m Nav.Runtime_addons_browser && Update_key_text.types "H" key then
        Some (Addon_navigation.toggle History m)
      else if on_runtime m Nav.Runtime_addons_browser && Update_key_text.types "L" key then
        Some (Addon_navigation.logs ~now m)
      else if Update_key_text.types "M" key then open_media ~now m
      else scroll_goal_measure m key

let press ~now (m : Model.t) norm =
  if Sidebar_layout.sidebar_has_focus m then None
  else if Pane_focus.personal_memory_confirming m then
    Some
      (Update_key_personal_memory.dispatch_personal_memory_reason_key ~now m
         norm)
  else if Pane_focus.models_takes_keys m then Update_models.press norm m
  else if Drafts.is_focused m.drafts then None
  else if Pane_focus.is_keeper_config_active m then
    Update_key_keeper_config.dispatch_keeper_config_key ~now m norm
  else if Update_key_personal_keepers.takes_keys m then
    Update_key_personal_keepers.dispatch_ma_personal_keepers_key ~now m norm
  else press_on_body ~now m norm

let action (m : Model.t) norm =
  let no_inspector = Option.is_none (Model.active_inspector m) in
  let on_knowledge tab = no_inspector && on_knowledge m tab in
  let on_infra tab = no_inspector && on_infra m tab in
  let on_runtime tab = no_inspector && on_runtime m tab in
  let on_board = on_knowledge Nav.Knowledge_board in
  let on_work tab =
    no_inspector && Nav.equal_workspace m.nav.workspace Nav.Work
    && Nav.equal_work_tab m.work.active_tab tab
  in
  let on_code = on_infra Nav.Infra_code in
  let on_documents =
    on_knowledge Nav.Knowledge_wiki || on_knowledge Nav.Knowledge_artifacts
  in
  let has_pages () =
    on_documents || Option.is_some (Update_action_reads.flow_pager_keeper m)
  in
  (* [d], [h] and [r] ask about the picked name only while the names are
     listed. Otherwise they keep their meaning, and [r] refreshes. *)
  let lists_names = on_code && Option.is_some m.infra.code.name_picker in
  let on_keeper_sandbox () =
    no_inspector
    && (m.nav.pane_index >= 1 || Model.is_zoomed_active m)
    && on_keepers m Nav.Keeper_work_sandbox
  in
  let key = Keymap.replay_ime_event norm in
  let character =
    if Update_key_text.is_printable_key key then
      Update_key_text.key_char_opt key.key
    else None
  in
  if Drafts.is_focused m.drafts || Sidebar_layout.sidebar_has_focus m then None
  else if on_documents && Update_key_text.holds_only_ctrl "w" norm then
    Some Keymap.Close_doc_tab
  else
    match character with
    | Some "(" when has_pages () -> Some (Keymap.Cycle_doc_tab Keymap.Prev)
    | Some ")" when has_pages () -> Some (Keymap.Cycle_doc_tab Keymap.Next)
    | Some "w" when on_documents -> Some Keymap.Close_doc_tab
    | Some "q" when on_code -> Some Keymap.Ask_code_name
    (* [o] opens nothing external in the Code view, so it asks for the open
       file's outline there. *)
    | Some "o" when on_code -> Some Keymap.Ask_code_outline
    | Some "d" when lists_names -> Some (Keymap.Ask_code_question `Definition)
    | Some "h" when lists_names -> Some (Keymap.Ask_code_question `Hover)
    | Some "r" when lists_names -> Some (Keymap.Ask_code_question `References)
    | Some "l" when lists_names -> Some (Keymap.Ask_code_question `Symbol_lookup)
    | Some "s" when on_board || on_code || on_infra Nav.Infra_activity_logs ->
        Some Keymap.Cycle_signal_or_source
    | Some "m" when on_knowledge Nav.Knowledge_memory ->
        Some Keymap.Toggle_memory_scope
    | Some key when on_board && String.equal key Keymap.board_number_key ->
        Some Keymap.Copy_board_post_number
    | Some "Y"
      when on_knowledge Nav.Knowledge_artifacts
           && Option.is_none (Fast_approval_strip.fast_approval_strip_item m) ->
        Some Keymap.Copy_public_url
    | Some "N" when Pane_focus.is_artifact_dive_search_active m ->
        Some Keymap.Search_prev_match
    | Some "p"
      when on_board || on_code
           || on_infra Nav.Infra_sandboxes
           || on_runtime Nav.Runtime_addons_browser
           || on_keeper_sandbox () ->
        Some Keymap.Probe_sandbox
    | Some "B" when on_work Nav.Work_pipeline -> Some Keymap.Block_goal
    | Some key when on_work Nav.Work_pipeline && String.equal key Keymap.goal_measurement_key ->
        Some Keymap.Record_goal_measurement
    | Some "g" when on_work Nav.Work_tasks -> Some Keymap.Link_task_goal
    | Some "R" when on_board -> Some Keymap.Context_primary_action
    | Some "t" when on_runtime Nav.Runtime_addons_browser ->
        Some Keymap.Refresh_browser_tabs
    | Some "W" when Pane_focus.is_keeper_lifecycle_surface m ->
        Some Keymap.Keeper_wake_or_online
    | Some "D" when Pane_focus.is_keeper_lifecycle_surface m ->
        Some Keymap.Keeper_stop_armed
    | Some _ | None -> None
