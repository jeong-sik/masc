open Masc_tui_core
open Masc_tui_protocol

let apply_paste ~now (m : Model.t) text =
  if Option.is_some (Model.active_machine_view m) then (m, [])
  else
  if
    String.equal text ""
    || Model.is_too_small_viewport m.viewport
    || (Model.equal_breakpoint m.breakpoint Model.Micro
        && Option.is_none m.nav.overlay)
  then (m, [])
  else
    match m.nav.overlay with
    | Some (Nav.System_gate Nav.Auth_gate) | Some Nav.Account ->
        if m.account.token_editor.active then
          ( { m with account = Account_store.append_token_text text m.account }
          , [] )
        else (m, [])
    | Some (Nav.System_gate (Nav.Micro_viewport | Nav.Server_offline)) ->
        (m, [])
    | Some Nav.Palette ->
        let query = m.palette.query ^ Update_key_text.strip_newlines text in
        ( {
            m with
            palette = { m.palette with query; selected = 0 };
            nav = { m.nav with palette_scroll_offset = 0 };
          }
        , [] )
    | Some (Nav.Inline_action _) -> (
        match m.inline_modal with
        | None -> (m, [])
        | Some modal ->
            let editable =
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
                  | Nav.Runtime_assign_form
                  | Nav.Setup_account_key_form
                  | Nav.Setup_login_start_form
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
                  | Nav.Default_route_edit
                  | Nav.Lane_rename_form _
                  | Nav.Addon_decl_form _
                  | Nav.Addon_act_form _
                  | Nav.Browser_interact_form _
                  | Nav.Runtime_lane_create
                  | Nav.Runtime_lane_edit _
                  | Nav.Runtime_lane_delete _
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
            in
            if not editable then (m, [])
            else
              let paste_into_field () =
                let cur_val = Model.modal_active_field_value modal in
                let cur_pos =
                  Int.max 0
                    (Int.min (String.length cur_val) m.nav.modal_edit_cursor)
                in
                Update_form_edit.edit_modal_field m modal
                  (Update_nav.insert_at_cursor ~text:cur_val ~cursor:cur_pos ~insert:text)
              in
              if Nav.equal_inline_action_kind modal.kind Nav.Board_new_post then
                match Wire_attachment.resolve_local_media_file text with
                | Some path ->
                    let name = Filename.basename path in
                    Update_form_edit.start_board_upload ~now
                      ~notice:(Say.make
                        ~ko:(Printf.sprintf "첨부 업로드 중: %s…" name)
                        ~en:(Printf.sprintf "Uploading attachment: %s…" name))
                      ~upload:(fun target -> Cmd.Upload_attachment_file { epoch = m.epoch; target; path })
                      modal m
                | None -> paste_into_field ()
              else if
                Option.is_some (Discord_reply_store.target_of_form modal.kind)
              then
                match Wire_attachment.resolve_local_media_file text with
                | Some path ->
                    Update_nav.attach_to_discord_reply ~now m modal
                      ~name:(Filename.basename path)
                      ~upload:(fun target ->
                        Cmd.Upload_attachment_file
                          { epoch = m.epoch; target; path })
                | None -> (
                    match Wire_attachment.pasted_media_files text with
                    | [] -> paste_into_field ()
                    | _ :: _ ->
                        (* Several files in one paste. The reply text is not
                           the place for their local paths. *)
                        ( Model.with_toast ~now ~level:Model.Toast_warning
                            (Say.make
                               ~ko:"파일 경로는 한 번에 하나씩 붙여 넣으세요. 글에는 넣지 않았습니다"
                               ~en:"Paste one file path at a time. Nothing was added to the reply")
                            m
                        , [] ))
              else paste_into_field ())
    | Some (Nav.Settings _) when Config_store.is_editing_field m.config ->
        ( {
            m with
            config =
              Config_store.append_edit_char (Update_key_text.strip_newlines text) m.config;
          }
        , [] )
    | Some (Nav.Settings _ | Nav.Incidents | Nav.Help) when m.nav.filter_focused ->
        let q = Update_nav.current_filter_query m ^ Update_key_text.strip_newlines text in
        Update_nav.set_active_filter_query q m
    | Some Nav.Ask_answer -> (
        match m.ask_modal with
        | Some modal when modal.editing_free_text && not modal.submitting ->
            ( {
                m with
                ask_modal =
                  Some
                    (Model.ask_modal_insert_free_text (Update_key_text.strip_newlines text)
                       modal);
              }
            , [] )
        | Some _ | None -> (m, []))
    | Some
        ( Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Help
        | Nav.System_gate Nav.Media_viewer ) ->
        (m, [])
    | None ->
        if m.nav.filter_focused then
          let prev_q = Update_nav.current_filter_query m in
          let q = prev_q ^ Update_key_text.strip_newlines text in
          let next_m, cmds = Update_nav.set_active_filter_query q m in
          let trimmed = String.trim next_m.knowledge.filter_query in
          let norm_next = String.lowercase_ascii trimmed in
          let norm_prev = String.lowercase_ascii (String.trim prev_q) in
          let already_matched =
            Option.is_some
              (Knowledge_documents_store.wiki_search_matching_query next_m.knowledge)
          in
          if
            Nav.equal_workspace next_m.nav.workspace Nav.Knowledge
            && Nav.equal_knowledge_tab next_m.knowledge.active_tab
                 Nav.Knowledge_wiki
            && (not (String.equal trimmed ""))
            && (not (String.equal norm_next norm_prev))
            && not already_matched
          then
            ( next_m
            , cmds
              @ [
                  Cmd.Http_get
                    {
                      epoch = next_m.epoch;
                      req =
                        Cmd.Get_wiki_search { query = trimmed; limit = 30 };
                    };
                ] )
          else (next_m, cmds)
        else if Model.personal_memory_confirming m then
          ( { m with
              personal_memory =
                Personal_memory_store.append_reason (Update_key_text.strip_newlines text)
                  m.personal_memory
            }
          , [] )
        else if
          Model.is_keeper_config_active m && Config_store.is_editing_field m.config
        then
          ( {
              m with
              config =
                Config_store.append_edit_char (Update_key_text.strip_newlines text) m.config;
            }
          , [] )
        else
          match Wire_attachment.resolve_local_media_file text with
          | Some path ->
              let keeper =
                Option.value (Update_nav.resolve_target_keeper m)
                  ~default:(Drafts.target_keeper_key m.drafts)
              in
              let drafts =
                m.drafts
                |> Drafts.set_active_keeper keeper
                |> Drafts.set_focus true
                |> Drafts.inc_uploading ~keeper
              in
              let fname = Filename.basename path in
              ( Model.with_toast ~now ~level:Model.Toast_info
                  (Say.make
                     ~ko:(Printf.sprintf "첨부 업로드 중: %s…" fname)
                     ~en:(Printf.sprintf "Uploading attachment: %s…" fname))
                  { m with drafts }
              , [
                  Cmd.Upload_attachment_file
                    {
                      epoch = m.epoch;
                      target = Cmd.Upload_for_keeper keeper;
                      path;
                    };
                ] )
          | None ->
              let drafts =
                m.drafts |> Drafts.set_focus true |> Drafts.insert_text text
              in
              ({ m with drafts }, [])
