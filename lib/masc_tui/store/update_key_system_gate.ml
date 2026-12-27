open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

let dispatch_system_gate_key ~now (m : Model.t) gate
    (raw_norm : Keymap.Input.key_event) =
  match gate with
  | Nav.Auth_gate when m.account.token_editor.active ->
      Some (Update_key_account.dispatch_token_editor_key ~now m raw_norm)
  | Nav.Auth_gate | Nav.Server_offline | Nav.Media_viewer | Nav.Micro_viewport ->
  let norm = Keymap.replay_ime_event raw_norm in
  match gate, norm.key with
  | Nav.Auth_gate, Keymap.Input.Char "t" when Update_key_text.is_printable_key norm ->
      Some ({ m with account = Account_store.open_token_editor m.account }, [])
  | Nav.Auth_gate, Keymap.Input.Char "c" when Update_key_text.is_printable_key norm ->
      if m.account.clear_token_armed then
        Some
          (Update_session.apply_runtime_token_swap ~now ~token:None
             { m with account = Account_store.disarm_clear_token m.account })
      else
        Some
          ( Model.with_toast ~now ~level:Model.Toast_warning
              (Say.make
                 ~ko:"한 번 더 [c]를 누르면 토큰을 해제합니다 (Esc 취소)"
                 ~en:"Press [c] again to clear token (Esc to cancel)")
              { m with account = Account_store.arm_clear_token m.account }
          , [] )
  | Nav.Auth_gate, Keymap.Input.Char "f" when Update_key_text.is_printable_key norm ->
      Some (Update_session.revert_runtime_token_to_default ~now m)
  | Nav.Server_offline, Keymap.Input.Char "s" when Update_key_text.is_printable_key norm -> (
      match m.server_identity.mismatch_state with
      | Model.Mismatch_halted ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Say.make
                   ~ko:"작업 공간 불일치 상태에서는 로컬 서버 자동 시작이 차단됩니다"
                   ~en:"Cannot autostart local server during workspace mismatch")
                m
            , [] )
      | Model.Mismatch_none | Model.Mismatch_recovering ->
          let next, cmds = Update_session.start_local_server m in
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"로컬 MASC 서버 시작 요청 중..."
                   ~en:"Starting local MASC server...")
                next
            , cmds ))
  | (Nav.Server_offline | Nav.Auth_gate), Keymap.Input.Char "r"
    when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Refresh)
  | Nav.Media_viewer, _ when Option.is_some m.image_inspector -> (
      match m.image_inspector with
      | None -> None
      | Some st ->
          let fetch_current (m' : Model.t) (st' : Model.image_inspector_state) =
            match Image_inspector_model.current_inspected_image st' with
            | Some img ->
                ( { m' with image_inspector = Some st' }
                , [
                    Cmd.Fetch_inspector_image
                      { epoch = m'.epoch; url = img.media_path; format_png = true };
                  ] )
            | None -> ({ m' with image_inspector = Some st' }, [])
          in
          let update_st st' = Some ({ m with image_inspector = Some st' }, []) in
          match norm.key with
          | Keymap.Input.Char ("+" | "=") when Update_key_text.is_printable_key norm ->
              update_st (Image_inspector_model.inspector_zoom_by ~factor:1.5 st)
          | Keymap.Input.Char ("-" | "_") when Update_key_text.is_printable_key norm ->
              update_st (Image_inspector_model.inspector_zoom_by ~factor:(1.0 /. 1.5) st)
          | Keymap.Input.Char "0" when Update_key_text.is_printable_key norm ->
              update_st (Image_inspector_model.inspector_reset_view st)
          | Keymap.Input.Left when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:(-0.2) ~dy:0.0 st)
          | Keymap.Input.Right when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:0.2 ~dy:0.0 st)
          | Keymap.Input.Up when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:0.0 ~dy:(-0.2) st)
          | Keymap.Input.Down when (not norm.mods.ctrl) && not norm.mods.alt ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:0.0 ~dy:0.2 st)
          | Keymap.Input.Char "h" when Update_key_text.is_printable_key norm ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:(-0.2) ~dy:0.0 st)
          | Keymap.Input.Char "l" when Update_key_text.is_printable_key norm ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:0.2 ~dy:0.0 st)
          | Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:0.0 ~dy:(-0.2) st)
          | Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
              update_st (Image_inspector_model.inspector_pan_by ~dx:0.0 ~dy:0.2 st)
          | Keymap.Input.Char ("[" | "<") when Update_key_text.is_printable_key norm ->
              let st' =
                Image_inspector_model.inspector_select_delta
                  ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now) ~delta:(-1) st
              in
              if st'.index = st.index then Some (m, [])
              else Some (fetch_current m st')
          | Keymap.Input.Char ("]" | ">") when Update_key_text.is_printable_key norm ->
              let st' =
                Image_inspector_model.inspector_select_delta
                  ~read:(Cmd.read_of_inspector_image ~epoch:m.epoch ~now) ~delta:1 st
              in
              if st'.index = st.index then Some (m, [])
              else Some (fetch_current m st')
          | Keymap.Input.Char "r" when Update_key_text.is_printable_key norm ->
              let st' =
                (* The image is dropped while it is re-read, as before: the
                   inspector shows a spinner only for [Loading]. *)
                { st with
                  fetched =
                    Observed.reserve (Cmd.read_of_inspector_image ~epoch:m.epoch ~now)
                      Observed.unreported }
              in
              Some (fetch_current m st')
          | Keymap.Input.Char "y" when Update_key_text.is_printable_key norm -> (
              match Image_inspector_model.current_inspected_image st with
              | Some img ->
                  let payload =
                    Option.value img.attachment_id ~default:img.media_path
                  in
                  Some
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:("복사됨: " ^ payload)
                           ~en:("Copied: " ^ payload))
                        m
                    , [ Cmd.Copy_clipboard payload ] )
              | None -> Some (m, []))
          | Keymap.Input.Char "e" when Update_key_text.is_printable_key norm -> (
              match Image_inspector_model.current_inspected_image st with
              | Some img ->
                  let raw_name =
                    Option.value img.filename
                      ~default:
                        (Option.value img.attachment_id ~default:"masc-image")
                  in
                  let filename_stem = Filename.remove_extension raw_name in
                  let ext =
                    Wire_attachment.extension_of_mime
                      (Option.value img.mime_type ~default:"image/png")
                  in
                  Some
                    ( Model.with_toast ~now ~level:Model.Toast_info
                        (Say.make ~ko:"이미지 파일 저장 중…"
                           ~en:"Saving image file…")
                        m
                    , [
                        Cmd.Export_attachment
                          {
                            epoch = m.epoch;
                            url = img.media_path;
                            filename_stem;
                            ext;
                            open_after = false;
                          };
                      ] )
              | None -> Some (m, []))
          | Keymap.Input.Char "o" when Update_key_text.is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Open_external)
          | Keymap.Input.Char "q" when Update_key_text.is_printable_key norm ->
              Some
                ( {
                    m with
                    nav = { m.nav with overlay = None; return_overlay = None };
                    image_inspector = None;
                  }
                , [] )
          | Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
              Some (Update_actions.execute_action ~now m Keymap.Open_help)
          | Keymap.Input.Char _
          | Keymap.Input.Enter
          | Keymap.Input.Tab
          | Keymap.Input.Backspace
          | Keymap.Input.Escape
          | Keymap.Input.Delete
          | Keymap.Input.Insert
          | Keymap.Input.Home
          | Keymap.Input.End
          | Keymap.Input.Up
          | Keymap.Input.Down
          | Keymap.Input.Left
          | Keymap.Input.Right
          | Keymap.Input.Page_up
          | Keymap.Input.Page_down
          | Keymap.Input.Function _ ->
              None)
  | Nav.Media_viewer, Keymap.Input.Up
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Up)
  | Nav.Media_viewer, Keymap.Input.Down
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Down)
  | Nav.Media_viewer, Keymap.Input.Page_up
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Page_up)
  | Nav.Media_viewer, Keymap.Input.Page_down
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Page_down)
  | Nav.Media_viewer, Keymap.Input.Home
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.Home)
  | Nav.Media_viewer, Keymap.Input.End
    when (not norm.mods.ctrl) && not norm.mods.alt ->
      Some (Update_nav_move.apply_move m Keymap.End)
  | Nav.Media_viewer, Keymap.Input.Char "k" when Update_key_text.is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.Up)
  | Nav.Media_viewer, Keymap.Input.Char "j" when Update_key_text.is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.Down)
  | Nav.Media_viewer, Keymap.Input.Char "g" when Update_key_text.is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.Home)
  | Nav.Media_viewer, Keymap.Input.Char "G" when Update_key_text.is_printable_key norm ->
      Some (Update_nav_move.apply_move m Keymap.End)
  | Nav.Media_viewer, Keymap.Input.Char "?" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_help)
  | Nav.Media_viewer, Keymap.Input.Char "r" when Update_key_text.is_printable_key norm -> (
      match Pane_focus.focused_artifact m with
      | Some art ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_info
                (Say.make ~ko:"산출물 본문을 다시 불러오는 중…"
                   ~en:"Refetching artifact body…")
                m
            , [
                Cmd.Http_get
                  { epoch = m.epoch; req = View_fetches.artifact_detail_req art m };
              ] )
      | None ->
          Some
            ( Model.with_toast ~now ~level:Model.Toast_warning
                (Say.make ~ko:"선택된 산출물이 없습니다"
                   ~en:"No artifact selected")
                m
            , [] ))
  | Nav.Media_viewer, Keymap.Input.Char "y" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Copy_selected)
  | Nav.Media_viewer, Keymap.Input.Char "Y" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Copy_public_url)
  | Nav.Media_viewer, Keymap.Input.Char "P" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Toggle_artifact_share)
  | Nav.Media_viewer, Keymap.Input.Char "H" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Copy_hash)
  | Nav.Media_viewer, Keymap.Input.Char "e" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Edit_or_export)
  | Nav.Media_viewer, Keymap.Input.Char "o" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Open_external)
  | Nav.Media_viewer, Keymap.Input.Char "v" when Update_key_text.is_printable_key norm ->
      Some (Update_actions.execute_action ~now m Keymap.Cycle_view_mode)
  | ( ( Nav.Server_offline
      | Nav.Auth_gate
      | Nav.Media_viewer
      | Nav.Micro_viewport )
    , ( Keymap.Input.Char _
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
      | Keymap.Input.Function _ ) ) ->
      None
