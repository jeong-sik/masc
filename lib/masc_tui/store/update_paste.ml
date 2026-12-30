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
          ( { m with account = Account_store.edit_token_draft (fun draft -> draft ^ text) m.account }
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
            if not (Modal_form.is_editable m modal) then (m, [])
            else
              let paste_into_field () =
                Update_form_edit.edit_active_field m modal (Insert text)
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
                    Discord_reply_draft.attach_to_discord_reply ~now m modal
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
              Config_store.edit_field (Insert (Update_key_text.strip_newlines text)) m.config;
          }
        , [] )
    | Some (Nav.Settings _ | Nav.Incidents | Nav.Help) when m.nav.filter_focused ->
        Nav_filter.edit
          (fun query -> query ^ Update_key_text.strip_newlines text)
          m
    | Some Nav.Ask_answer -> (
        match m.ask_modal with
        | Some modal when modal.editing_free_text && not modal.submitting ->
            (Ask_modal_draft.ask_modal_edit_free_text (Insert text) m modal, [])
        | Some _ | None -> (m, []))
    | Some
        ( Nav.Settings _
        | Nav.Incidents
        | Nav.Queue_context _
        | Nav.Help
        | Nav.System_gate Nav.Media_viewer ) ->
        (m, [])
    | None ->
        match Update_models.paste (Update_key_text.strip_newlines text) m with
        | Here next -> (next, [])
        | Not_here ->
        if m.nav.filter_focused then
          Nav_filter.edit
            (fun query -> query ^ Update_key_text.strip_newlines text)
            m
        else if Pane_focus.personal_memory_confirming m then
          ( { m with
              personal_memory =
                Personal_memory_store.edit_reason
                  (fun reason -> reason ^ Update_key_text.strip_newlines text)
                  m.personal_memory
            }
          , [] )
        else if
          Pane_focus.is_keeper_config_active m && Config_store.is_editing_field m.config
        then
          ( {
              m with
              config =
                Config_store.edit_field (Insert (Update_key_text.strip_newlines text)) m.config;
            }
          , [] )
        else
          Notice.if_allowed ~now Rbac.Workspace_write m (fun m ->
            if Model.shows_personal_keepers m then
              ( Model.with_toast ~now ~level:Model.Toast_warning
                  (Say.make
                     ~ko:"개인 Keeper 화면에서는 [s]로 메시지 창을 열어 붙여 넣으세요."
                     ~en:"On Personal Keepers, press [s] to open the message form before pasting.")
                  m
              , [] )
            else
              match Wire_attachment.resolve_local_media_file text with
              | Some path ->
                  let keeper = Model.target_keeper_key m in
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
                  ({ m with drafts }, []))
