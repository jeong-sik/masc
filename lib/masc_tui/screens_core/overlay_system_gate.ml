open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

(* ---------- System / Auth / Media Gate Overlay ---------- *)

let render_system_gate grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~gate =
  let lang = model.lang in
  let modal_r =
    match gate, model.image_inspector with
    | Nav.Media_viewer, Some _ -> Image_inspector_model.inspector_modal_rect ~outer:rect
    | Nav.Media_viewer, None
    | (Nav.Server_offline | Nav.Auth_gate | Nav.Micro_viewport), (Some _ | None)
      ->
        let w = Int.min (Int.max 0 (rect.w - 4)) 78 in
        let h = Int.min (Int.max 0 (rect.h - 2)) 15 in
        Rect.centered ~outer:rect ~w ~h
  in
  if Rect.is_empty modal_r then ()
  else
    let bg = Color.of_rgb theme.surface_2 in
    let anchor_st = Typography.anchor ~bg theme in
    let pri_st = Typography.primary ~bg theme in
    let struct_st = Typography.structure ~bg theme in
    let whisper_st = Typography.whisper ~bg theme in
    let acc_st = Typography.accent ~bg ~bold:true theme in
    let ok_st = Typography.status ~bg ~bold:true theme Theme.Status_ok in
    let attn_st =
      Typography.status ~bg ~bold:true theme Theme.Status_attention
    in
    let crit_st =
      Typography.status ~bg ~bold:true theme Theme.Status_critical
    in
    let draw_lines (inner : Rect.t) ~rail_tone lines =
      let pad_x = if inner.w >= 48 then 2 else 1 in
      let pad_y = if inner.h >= 7 then 1 else 0 in
      let content = Card.pad_inner ~pad_x ~pad_y inner in
      if not (Rect.is_empty content) then begin
        (match rail_tone with
         | Some tone ->
             Card.draw_left_rail ~bg ~tone grid ~x:content.x ~y:content.y
               ~h:(Int.min 2 content.h) ~theme
         | None -> ());
        let tx =
          match rail_tone with Some _ -> content.x + 2 | None -> content.x
        in
        let tw = Int.max 0 (Rect.right content - tx) in
        let y = ref content.y in
        List.iter
          (fun (st, txt) ->
            if !y < Rect.bottom content then begin
              let rr = Rect.make ~x:tx ~y:!y ~w:tw ~h:1 in
              ignore
                (Cell_grid.put_text ~clip:rr grid ~x:tx ~y:!y ~style:st
                   (Grapheme.truncate_to_width ~max_width:tw txt));
              incr y
            end)
          lines
      end
    in
    match gate with
    | Nav.Server_offline ->
        let is_mismatch =
          match (model.server_identity.mismatch_state, model.freshness.observer) with
          | (Model.Mismatch_recovering | Model.Mismatch_halted), _
          | _, Health.Workspace_mismatch _ ->
              true
          | Model.Mismatch_none,
            ( Health.Connecting
            | Health.Live _
            | Health.Reconnecting _
            | Health.Stale _
            | Health.Disconnected _ ) ->
              false
        in
        if is_mismatch then begin
          let title =
            Say.resolve lang
              (Say.make ~ko:"작업 공간 불일치 복구 (409)"
                 ~en:"Workspace Mismatch Recovery (409)")
          in
          let inner =
            Card.draw ~cache grid ~rect:modal_r ~theme
              {
                (Card.default_spec ~title) with
                badge =
                  Some
                    {
                      glyph = Some Glyph.Warning_triangle;
                      text = "409";
                      tone = Some Theme.Status_critical;
                    };
                focused = true;
                elevated = true;
              }
          in
          let exp_obs =
            match model.freshness.observer with
            | Health.Workspace_mismatch { expected_instance; observed_instance } ->
                Say.resolve lang
                  (Say.make
                     ~ko:
                       (Printf.sprintf "기대값: %s · 관측값: %s"
                          expected_instance observed_instance)
                     ~en:
                       (Printf.sprintf "Expected: %s · Observed: %s"
                          expected_instance observed_instance))
            | Health.Connecting
            | Health.Live _
            | Health.Reconnecting _
            | Health.Stale _
            | Health.Disconnected _ ->
                Say.resolve lang
                  (Say.make ~ko:"서버 인스턴스가 재시작되었거나 다른 작업 공간입니다."
                     ~en:"Server restarted or points to a different workspace instance.")
          in
          let state_line =
            match model.server_identity.mismatch_state with
            | Model.Mismatch_recovering ->
                ( attn_st,
                  Say.resolve lang
                    (Say.make ~ko:"◌ 자동 핸드셰이크 재동기화 중..."
                       ~en:"◌ Automatic handshake resync in progress...") )
            | Model.Mismatch_halted | Model.Mismatch_none ->
                ( crit_st,
                  Say.resolve lang
                    (Say.make ~ko:"✕ 자동 복구 한도 도달 — 수동 재연결 필요"
                       ~en:"✕ Auto-recovery halted — manual re-handshake required") )
          in
          draw_lines inner ~rail_tone:(Some Theme.Status_critical)
            [
              (anchor_st, exp_obs);
              state_line;
              (whisper_st, "");
              ( ok_st,
                Say.resolve lang
                  (Say.make ~ko:"[r] 작업 공간 핸드셰이크 재시도  ·  [Ctrl+Q] 종료"
                     ~en:"[r] Retry workspace handshake  ·  [Ctrl+Q] Quit") );
            ]
        end
        else begin
          let title =
            Say.resolve lang (Say.make ~ko:"서버 오프라인" ~en:"Server Offline")
          in
          let inner =
            Card.draw ~cache grid ~rect:modal_r ~theme
              {
                (Card.default_spec ~title) with
                badge =
                  Some
                    {
                      glyph = Some Glyph.Live_idle;
                      text =
                        Say.resolve lang (Say.make ~ko:"연결 끊김" ~en:"OFFLINE");
                      tone = Some Theme.Status_critical;
                    };
                focused = true;
                elevated = true;
              }
          in
          let reason_line =
            match model.freshness.observer with
            | Health.Disconnected { reason; _ }
            | Health.Reconnecting { reason; _ } ->
                Render_util.string_of_transport_error ~lang reason
            | Health.Connecting
            | Health.Live _
            | Health.Stale _
            | Health.Workspace_mismatch _ ->
                Say.resolve lang
                  (Say.make ~ko:"MASC 서버에 연결할 수 없습니다."
                     ~en:"Unable to reach the MASC server.")
          in
          let autostart_line =
            Say.resolve lang
              (match model.server_starting with
               | Some _ ->
                   Say.make
                     ~ko:"로컬 서버를 시작하는 중입니다. 준비되면 자동으로 연결합니다."
                     ~en:"Starting a local server. The TUI will connect when it is ready."
               | None when model.server_identity.autostart_attempted ->
                   Say.make ~ko:"로컬 서버 자동 시작을 시도했습니다."
                     ~en:"Local server autostart was attempted."
               | None ->
                   Say.make ~ko:"로컬 MASC 서버를 시작하거나 재연결하세요."
                     ~en:"Start the local MASC server or retry connection.")
          in
          (* The toast that also says it is one cut line and leaves in seconds. *)
          let start_failure_lines =
            match model.server_identity.start_failure with
            | None -> []
            | Some reason ->
                let width = Int.max 1 (inner.w - 6) in
                (whisper_st, "")
                :: (Chat_secrets.scrub_secrets_in_text reason
                   |> String.split_on_char '\n'
                   |> List.concat_map (fun line ->
                          Grapheme.wrap_line ~width
                            (Text_util.sanitize_literal_line line))
                   |> List.map (fun line -> (attn_st, line)))
          in
          draw_lines inner ~rail_tone:(Some Theme.Status_critical)
            ([
               (crit_st, Glyph.to_utf8 Glyph.Live_failing ^ " " ^ reason_line);
               (whisper_st, autostart_line);
               (whisper_st, "");
               ( ok_st,
                 Say.resolve lang
                   (Say.make ~ko:"[s] 로컬 서버 시작  ·  [r] 재시도  ·  [Ctrl+Q] 종료"
                      ~en:"[s] Start local server  ·  [r] Retry  ·  [Ctrl+Q] Quit") );
             ]
            @ start_failure_lines)
        end
    | Nav.Auth_gate ->
        let title, badge, detail, remediation =
          match model.server_starting with
          | Some { step; _ } ->
              let detail =
                match step with
                | Some step -> Server_boot.progress step
                | None ->
                    Say.make ~ko:"서버 응답을 기다리는 중입니다."
                      ~en:"Waiting for the server to respond."
              in
              ( Say.make ~ko:"서버 시작 중" ~en:"Server starting"
              , Say.make ~ko:"연결 대기" ~en:"Waiting"
              , detail
              , Say.make ~ko:"서버가 준비되면 자동으로 연결합니다."
                  ~en:"The TUI will connect when the server is ready." )
          | None ->
              ( Rbac.auth_gate_title model.auth_session
              , Rbac.session_badge ~compact:true model.auth_session
              , Rbac.auth_gate_detail model.auth_session
              , Rbac.auth_gate_remediation model.auth_session )
        in
        let title = Say.resolve lang title in
        let badge_text = Say.resolve lang badge in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              badge =
                Some
                  {
                    glyph = Some Glyph.Locked;
                    text = badge_text;
                    tone = Some Theme.Status_attention;
                  };
              focused = true;
              elevated = true;
            }
        in
        let mode_str =
          match model.server_starting, model.auth_session with
          | Some _, _ ->
              Say.resolve lang (Say.make ~ko:"시작 중" ~en:"starting")
          | None, (Rbac.Probing_health | Rbac.Probing_identity _) ->
              Say.resolve lang (Say.make ~ko:"확인 중" ~en:"probing")
          | None, (Rbac.Signed_in _ | Rbac.Signed_out _ | Rbac.Auth_unavailable _) ->
              Say.resolve lang (Say.make ~ko:"다중 계정" ~en:"multi-account")
        in
        let scope_info =
          match model.server_identity.health with
          | Some { scope = Wire_common.Public_health; version; _ } ->
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "서버 %s (%s)" version mode_str)
                   ~en:(Printf.sprintf "Server %s (%s)" version mode_str))
          | Some { scope = Wire_common.Full_health ws; version; _ } ->
              Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf "서버 %s (%s) · %s" version mode_str
                        ws.base_path)
                   ~en:
                     (Printf.sprintf "Server %s (%s) · %s" version mode_str
                        ws.base_path))
          | None ->
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "모드: %s" mode_str)
                   ~en:(Printf.sprintf "Mode: %s" mode_str))
        in
        let detail_line =
          match model.server_starting with
          | Some _ -> (attn_st, Say.resolve lang detail)
          | None -> (crit_st, Glyph.to_utf8 Glyph.Locked ^ " " ^ Say.resolve lang detail)
        in
        let token_lines =
          if model.account.token_editor.active then
            let masked =
              Account_store.masked_draft_display model.account.token_editor
            in
            let prompt =
              Say.resolve lang
                (Say.make ~ko:"Bearer / PAT (마스킹): "
                   ~en:"Bearer / PAT (masked): ")
            in
            let err_lines =
              match model.account.token_editor.error with
              | Some err -> [ (crit_st, err) ]
              | None -> []
            in
            [ (anchor_st, prompt ^ masked ^ " ") ]
            @ err_lines
            @ [
                ( acc_st,
                  Say.resolve lang
                    (Say.make
                       ~ko:"[Enter] 토큰 적용 및 재시도  ·  [Ctrl+U] 지우기  ·  [Esc] 취소"
                       ~en:"[Enter] Apply token & retry  ·  [Ctrl+U] Wipe  ·  [Esc] Cancel") );
              ]
          else if model.account.clear_token_armed then
            [
              (attn_st,
                Say.resolve lang
                  (Say.make
                     ~ko:"토큰 해제 확인: 한 번 더 [c]를 누르면 토큰 해제 · [Esc] 취소"
                     ~en:"Press [c] again to clear token, [Esc] to cancel"));
              ( acc_st,
                Say.resolve lang
                  (Say.make
                     ~ko:"[c] 해제 확정  ·  [Esc] 취소  ·  [Ctrl+Q] 종료"
                     ~en:"[c] Confirm Clear  ·  [Esc] Cancel  ·  [Ctrl+Q] Quit") );
            ]
          else
            [
              (whisper_st, "");
              ( acc_st,
                Say.resolve lang
                  (Say.make
                     ~ko:"[t] 토큰/PAT 입력  ·  [c] 토큰 해제  ·  [f] 파일/환경  ·  [r] 재확인  ·  [Ctrl+Q] 종료"
                     ~en:"[t] Enter/Rotate Token  ·  [c] Clear Token  ·  [f] File/Env  ·  [r] Retry  ·  [Ctrl+Q] Quit") );
            ]
        in
        draw_lines inner ~rail_tone:(Some Theme.Status_attention)
          ([
             (anchor_st, scope_info);
             detail_line;
             (whisper_st, Say.resolve lang remediation);
           ]
          @ token_lines)
    | Nav.Media_viewer when Option.is_some model.image_inspector -> (
        match model.image_inspector with
        | None -> ()
        | Some st ->
            let total = List.length st.images in
            let zoom_pct = int_of_float (Float.round (st.zoom *. 100.0)) in
            let title =
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "이미지 인스펙터 (%d/%d)" (st.index + 1)
                          (Int.max 1 total))
                   ~en:(Printf.sprintf "Image Inspector (%d/%d)" (st.index + 1)
                          (Int.max 1 total)))
            in
            let inner =
              Card.draw ~cache grid ~rect:modal_r ~theme
                {
                  (Card.default_spec ~title) with
                  badge =
                    Some
                      {
                        glyph = None;
                        text = Printf.sprintf "%d%%" zoom_pct;
                        tone = Some Theme.Status_active;
                      };
                  hotkey =
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:"[+/-] 확대 · [hjkl] 이동 · [</>] 전환 · [Esc]"
                            ~en:"[+/-] Zoom · [hjkl] Pan · [</>] Prev/Next · [Esc]"));
                  footer_hint =
                    Some
                      (Say.resolve lang
                         (Say.make
                            ~ko:"[0] 원본 · [o] 열기 · [e] 저장 · [y] ID복사 · [r] 재조회"
                            ~en:"[0] Reset · [o] Open · [e] Save · [y] Copy ID · [r] Reload"));
                  focused = true;
                  elevated = true;
                }
            in
            let pad_x = if inner.w >= 48 then 2 else 1 in
            let content = Card.pad_inner ~pad_x inner in
            if not (Rect.is_empty content) then begin
              let img_opt = Image_inspector_model.current_inspected_image st in
              let meta_line =
                match img_opt with
                | None ->
                    Say.resolve lang
                      (Say.make ~ko:"선택된 이미지 없음" ~en:"No image selected")
                | Some img ->
                    let name =
                      Option.value img.filename
                        ~default:
                          (Option.value img.attachment_id ~default:img.media_path)
                    in
                    let dims_s =
                      match img.width, img.height with
                      | Some w, Some h when w > 0 && h > 0 ->
                          Printf.sprintf "%dx%d" w h
                      | Some _, (Some _ | None) | None, (Some _ | None) -> (
                          match st.fetched with
                          | Observed.Value
                              { data = { dims = Some (w, h); _ }; _ } ->
                              Printf.sprintf "%dx%d" w h
                          | Observed.Value { data = { dims = None; _ }; _ }
                          | Observed.Loading _
                          | Observed.Failed _
                          | Observed.Absent
                          | Observed.Unreported ->
                              "")
                    in
                    let bytes_s =
                      match img.bytes with
                      | Some b when b > 0 ->
                          if b >= 1024 * 1024 then
                            Printf.sprintf "%.1fMiB"
                              (float_of_int b /. 1048576.0)
                          else if b >= 1024 then
                            Printf.sprintf "%dKiB" (b / 1024)
                          else Printf.sprintf "%dB" b
                      | Some _ | None -> ""
                    in
                    let mime_s = Option.value img.mime_type ~default:"" in
                    let parts =
                      List.filter
                        (fun s -> not (String.equal s ""))
                        [ name; mime_s; dims_s; bytes_s ]
                    in
                    String.concat " · " parts
              in
              let hdr_r = Rect.make ~x:content.x ~y:content.y ~w:content.w ~h:1 in
              ignore
                (Cell_grid.put_text ~clip:hdr_r grid ~x:hdr_r.x ~y:hdr_r.y
                   ~style:anchor_st
                   (Grapheme.truncate_to_width ~max_width:hdr_r.w meta_line));
              if content.h >= 2 then
                Card.draw_hairline ~bg ~pad_x:0 grid
                  ~rect:(Rect.make ~x:content.x ~y:(content.y + 1) ~w:content.w ~h:1)
                  ~y:(content.y + 1) ~theme;
              let canvas = Image_inspector_model.inspector_canvas_rect_of_modal modal_r in
              if not (Rect.is_empty canvas) then
                match st.fetched with
                | Observed.Loading _ ->
                    ignore
                      (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x ~y:canvas.y
                         ~style:whisper_st
                         (Grapheme.truncate_to_width ~max_width:canvas.w
                            (Say.resolve lang
                               (Say.make ~ko:"◌ 이미지 불러오는 중…"
                                  ~en:"◌ Loading image…"))))
                | Observed.Failed { reason; _ } ->
                    ignore
                      (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x ~y:canvas.y
                         ~style:crit_st
                         (Grapheme.truncate_to_width ~max_width:canvas.w
                            (Say.resolve lang
                               (Say.make
                                  ~ko:("이미지 로드 실패: " ^ reason ^ " · [r] 재시도")
                                  ~en:("Failed to load image: " ^ reason ^ " · [r] Retry")))))
                | Observed.Absent | Observed.Unreported ->
                    ignore
                      (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x ~y:canvas.y
                         ~style:whisper_st
                         (Grapheme.truncate_to_width ~max_width:canvas.w
                            (Say.resolve lang
                               (Say.make ~ko:"[r] 이미지 불러오기"
                                  ~en:"[r] Load image"))))
                | Observed.Value { data = { dims; decoded_rgba; _ }; _ } -> (
                    match decoded_rgba with
                    | Ok img ->
                        let vw =
                          Image_inspector_model.inspector_viewport_window
                            ~img_px:(img.width, img.height) ~zoom:st.zoom
                            ~pan_x:st.pan_x ~pan_y:st.pan_y ~cols:canvas.w
                            ~rows:canvas.h
                        in
                        Halfblock.draw_rgba grid ~rect:canvas
                          ~bg_rgb:theme.surface_2
                          ~viewport:
                            {
                              Halfblock.src_x = vw.x;
                              src_y = vw.y;
                              src_w = vw.width;
                              src_h = vw.height;
                            }
                          img
                    | Error err ->
                        let dim_hint =
                          match dims with
                          | Some (w, h) -> Printf.sprintf " (%dx%d)" w h
                          | None -> ""
                        in
                        ignore
                          (Cell_grid.put_text ~clip:canvas grid ~x:canvas.x
                             ~y:canvas.y ~style:whisper_st
                             (Grapheme.truncate_to_width ~max_width:canvas.w
                                (Printf.sprintf
                                   "Image preview unavailable%s (%s) · [o] Open externally"
                                   dim_hint err))))
            end)
    | Nav.Media_viewer ->
        let title =
          Say.resolve lang
            (Say.make ~ko:"미디어 · 산출물 뷰어" ~en:"Media & Artifact Viewer")
        in
        let sel_art = Pane_focus.focused_artifact model in
        let fmt_tok, ext_tok =
          match sel_art with
          | Some a -> (
              match Wire_artifacts.artifact_format_of_entry a with
              | `Html -> ("HTML", ".html")
              | `Markdown -> ("MD", ".md"))
          | None -> ("MD", ".md")
        in
        let view_mode_lbl =
          match model.knowledge.artifact_view_mode with
          | `Document -> Say.resolve lang (Say.make ~ko:"문서" ~en:"Doc")
          | `Raw_source -> Say.resolve lang (Say.make ~ko:"원본" ~en:"Raw")
        in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              badge =
                Some
                  {
                    glyph = None;
                    text = Printf.sprintf "%s · %s" fmt_tok view_mode_lbl;
                    tone = Some Theme.Status_active;
                  };
              hotkey =
                Some
                  (Say.resolve lang
                     (Say.make
                        ~ko:
                          (Printf.sprintf
                             "[v] 문서/원본 · [y] %s 복사 · [e] %s 저장 · [Esc]"
                             fmt_tok ext_tok)
                        ~en:
                          (Printf.sprintf
                             "[v] Doc/Raw · [y] Copy %s · [e] Export %s · [Esc]"
                             fmt_tok ext_tok)));
              footer_hint =
                Some
                  (Say.resolve lang
                     (Say.make ~ko:"[r] 재조회 · [o] 열기 · [H] SHA"
                        ~en:"[r] Retry · [o] Open · [H] SHA"));
              focused = true;
              elevated = true;
            }
        in
        let pad_x = if inner.w >= 48 then 2 else 1 in
        let content = Card.pad_inner ~pad_x inner in
        if not (Rect.is_empty content) then begin
          match sel_art with
          | None ->
              draw_lines inner ~rail_tone:(Some Theme.Status_active)
                [
                  ( whisper_st,
                    Say.resolve lang
                      (Say.make ~ko:"선택된 미디어 또는 산출물이 없습니다."
                         ~en:"No media or artifact selected.") );
                  ( pri_st,
                    Say.resolve lang
                      (Say.make ~ko:"[Esc] 돌아가기" ~en:"[Esc] Return") );
                ]
          | Some art ->
              let detail_opt =
                Knowledge_documents_store.artifact_detail_for_entry art model.knowledge
              in
              let raw_body =
                match detail_opt with Some d -> d.content | None -> ""
              in
              let body_h_est = Int.max 0 (content.h - 3) in
              let is_json_art = Knowledge_documents_store.is_json_artifact art in
              let json_pretty_lines =
                match
                  ( model.knowledge.artifact_view_mode
                  , Wire_artifacts.artifact_format_of_entry art )
                with
                | `Document, `Markdown
                  when is_json_art && not (String.equal (String.trim raw_body) "") ->
                    let pretty =
                      match Yojson.Safe.from_string raw_body with
                      | j -> Yojson.Safe.pretty_to_string j
                      | exception Yojson.Json_error _ -> raw_body
                    in
                    Some (String.split_on_char '\n' pretty)
                | `Document, (`Html | `Markdown) | `Raw_source, (`Html | `Markdown) ->
                    None
              in
              let total_lines_est =
                if String.equal (String.trim raw_body) "" then 0
                else
                  match
                    ( model.knowledge.artifact_view_mode
                    , Wire_artifacts.artifact_format_of_entry art )
                  with
                  | `Document, `Html ->
                      List.length
                        (Html_doc.render_lines ~theme ~width:content.w ~lang
                           raw_body)
                  | `Document, `Markdown -> (
                      match json_pretty_lines with
                      | Some lines -> List.length lines
                      | None ->
                          List.length
                            (Markdown.render_lines ~theme ~width:content.w
                               raw_body))
                  | `Raw_source, (`Html | `Markdown) ->
                      List.length (String.split_on_char '\n' raw_body)
              in
              let scroll_suffix =
                if total_lines_est > body_h_est && body_h_est > 0 then
                  let max_s = Int.max 0 (total_lines_est - body_h_est) in
                  let cur_line =
                    1 + Int.min max_s (Int.max 0 model.knowledge.detail_scroll_offset)
                  in
                  Printf.sprintf " · [%d/%d]" cur_line total_lines_est
                else ""
              in
              let y = ref content.y and bot = Rect.bottom content in
              let put_hdr st txt =
                if !y < bot then begin
                  let rr = Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1 in
                  ignore
                    (Cell_grid.put_text ~clip:rr grid ~x:content.x ~y:!y
                       ~style:st
                       (Grapheme.truncate_to_width ~max_width:content.w txt));
                  incr y
                end
              in
              put_hdr anchor_st art.title;
              put_hdr struct_st
                (Printf.sprintf "ID: %s · r%d · %s · %s · SHA: %s%s" art.id
                   art.revision art.body.mime
                   (Format_val.format_value Format_val.Bytes
                      (float_of_int art.body.bytes))
                   (Grapheme.truncate_to_width ~max_width:14 art.body.sha256)
                   scroll_suffix);
              if !y < bot then begin
                Card.draw_hairline ~pad_x:0 ~bg grid ~rect:content ~y:!y ~theme;
                incr y
              end;
              let body_r =
                Rect.make ~x:content.x ~y:!y ~w:content.w
                  ~h:(Int.max 0 (bot - !y))
              in
              if not (Rect.is_empty body_r) then begin
                if String.equal (String.trim raw_body) "" then
                  match
                    Knowledge_documents_store.artifact_detail_failure_for_entry art
                      model.knowledge
                  with
                  | Some reason ->
                      ignore
                        (Cell_grid.put_text ~clip:body_r grid ~x:body_r.x
                           ~y:body_r.y ~style:acc_st
                           (Say.resolve lang
                              (Say.make
                                 ~ko:
                                   (Printf.sprintf "본문 조회 실패: %s · [r] 재시도"
                                      reason)
                                 ~en:
                                   (Printf.sprintf
                                      "Body fetch failed: %s · [r] retry" reason))))
                  | None ->
                      ignore
                        (Cell_grid.put_text ~clip:body_r grid ~x:body_r.x
                           ~y:body_r.y ~style:whisper_st
                           (Say.resolve lang
                              (Say.make ~ko:"본문 불러오는 중 또는 미리보기 없음"
                                 ~en:"Loading body or no inline preview")))
                else
                  let scroll = Int.max 0 model.knowledge.detail_scroll_offset in
                  match
                    ( model.knowledge.artifact_view_mode
                    , Wire_artifacts.artifact_format_of_entry art )
                  with
                  | `Document, `Html ->
                      ignore
                        (Html_doc.draw grid ~rect:body_r ~theme ~lang ~scroll
                           raw_body)
                  | `Document, `Markdown -> (
                      match json_pretty_lines with
                      | Some lines ->
                          let max_s =
                            Int.max 0 (List.length lines - Int.max 1 body_r.h)
                          in
                          let skip = Int.min max_s scroll in
                          let by = ref body_r.y in
                          List.iter
                            (fun ln ->
                              if !by < Rect.bottom body_r then begin
                                let rr =
                                  Rect.make ~x:body_r.x ~y:!by ~w:body_r.w ~h:1
                                in
                                ignore
                                  (Cell_grid.put_text ~clip:rr grid ~x:body_r.x
                                     ~y:!by ~style:pri_st
                                     (Grapheme.truncate_to_width
                                        ~max_width:body_r.w ln));
                                incr by
                              end)
                            (List.drop skip lines)
                      | None ->
                          ignore
                            (Markdown.draw grid ~rect:body_r ~theme
                               ~osc8:caps.osc8_hyperlinks ~scroll raw_body))
                  | `Raw_source, _ ->
                      let lines = String.split_on_char '\n' raw_body in
                      let max_s =
                        Int.max 0 (List.length lines - Int.max 1 body_r.h)
                      in
                      let skip = Int.min max_s scroll in
                      let by = ref body_r.y in
                      List.iter
                        (fun ln ->
                          if !by < Rect.bottom body_r then begin
                            let rr =
                              Rect.make ~x:body_r.x ~y:!by ~w:body_r.w ~h:1
                            in
                            ignore
                              (Cell_grid.put_text ~clip:rr grid ~x:body_r.x
                                 ~y:!by ~style:pri_st
                                 (Grapheme.truncate_to_width ~max_width:body_r.w
                                    ln));
                            incr by
                          end)
                        (List.drop skip lines)
              end
        end
    | Nav.Micro_viewport ->
        let title =
          Say.resolve lang
            (Say.make ~ko:"마이크로 뷰포트 가드" ~en:"Micro Viewport Guard")
        in
        let inner =
          Card.draw ~cache grid ~rect:modal_r ~theme
            {
              (Card.default_spec ~title) with
              focused = true;
              elevated = true;
            }
        in
        let draft_n =
          (if Drafts.has_non_empty_draft model.drafts then 1 else 0)
          + Drafts.other_keepers_draft_count model.drafts
        in
        let gcols = Cell_grid.cols grid in
        let grows = Cell_grid.rows grid in
        let g_warn = Glyph.to_utf8 Glyph.Warning_triangle in
        let g_act = Glyph.to_utf8 Glyph.Action_required in
        let attn_n = Attention.count model.attention in
        draw_lines inner ~rail_tone:(Some Theme.Status_attention)
          [
            ( attn_st,
              Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf "%s 화면 크기 %dx%d (< 80x24)" g_warn gcols
                        grows)
                   ~en:
                     (Printf.sprintf "%s Viewport %dx%d (< 80x24)" g_warn gcols
                        grows)) );
            ( pri_st,
              Say.resolve lang
                (Say.make
                   ~ko:(Printf.sprintf "%s 조치 대기열: %d건" g_act attn_n)
                   ~en:(Printf.sprintf "%s Action Queue: %d" g_act attn_n)) );
            ( whisper_st,
              Say.resolve lang
                (Say.make
                   ~ko:
                     (Printf.sprintf "보호된 초안: %d건 · 화면 80x24 이상 필요"
                        draft_n)
                   ~en:
                     (Printf.sprintf "Protected drafts: %d · Resize >= 80x24"
                        draft_n)) );
          ]
