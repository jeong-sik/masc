open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

module H = Domain_helpers

let render ~(model : Model.t) ~cache ~rect:(body_rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let rt = model.runtime in
  let left_rect, right_rect =
    if Model.is_zoomed_active model then
      (Rect.empty, body_rect)
    else
      let left_ratio =
        Model.effective_split_ratio_for_width ~total_w:body_rect.w
          ~base:0.46 model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.48 bp body_rect
  in
  let sec_title =
    match rt.pp_section with
    | Runtime_store.Sec_prompts ->
        Say.resolve lang (Say.make ~ko:"프롬프트 레지스트리" ~en:"Prompts Registry")
    | Runtime_store.Sec_presets ->
        Say.resolve lang (Say.make ~ko:"프롬프트 프리셋" ~en:"Prompt Presets")
    | Runtime_store.Sec_params ->
        Say.resolve lang (Say.make ~ko:"런타임 파라미터" ~en:"Runtime Params")
    | Runtime_store.Sec_async_requests ->
        Say.resolve lang (Say.make ~ko:"비동기 요청 브로커" ~en:"Async Requests")
  in
  let left_hotkey =
    match rt.pp_section with
    | Runtime_store.Sec_prompts ->
        Say.resolve lang
          (Say.make ~ko:"[e] 오버라이드 · [x] 해제"
             ~en:"[e] Override · [x] Clear")
    | Runtime_store.Sec_presets ->
        Say.resolve lang
          (Say.make ~ko:"[n] 생성 · [a] 복원 · [x] 삭제"
             ~en:"[n] New · [a] Restore · [x] Del")
    | Runtime_store.Sec_params ->
        Say.resolve lang
          (Say.make ~ko:"[e] 설정 · [x] 기본값" ~en:"[e] Set · [x] Clear")
    | Runtime_store.Sec_async_requests ->
        Say.resolve lang (Say.make ~ko:"[j/k] 선택" ~en:"[j/k] Select")
  in
  let left_inner =
    Card.draw ~cache grid ~rect:left_rect ~theme
      (H.card_spec ~focused:(Model.pane_focused model 0)
         ~hotkey:left_hotkey sec_title)
  in
  let lc = H.pad_content ~bp left_inner in
  if not (Rect.is_empty lc) then begin
    let focus_status_label () =
      let hidden = Runtime_store.pp_hidden_default_count rt in
      if rt.pp_customized_only then
        if hidden > 0 then
          Some
            (Say.resolve lang
               (Say.make
                  ~ko:(Printf.sprintf "+%d 기본값 숨김 · Alt+M" hidden)
                  ~en:(Printf.sprintf "+%d defaults hidden · Alt+M" hidden)))
        else None
      else
        Some
          (Say.resolve lang
             (Say.make ~ko:"전체 · Alt+M" ~en:"All · Alt+M"))
    in
    let focus_status_opt =
      match rt.pp_section with
      | Runtime_store.Sec_prompts -> (
          match rt.prompts_catalog with
          | Observed.Value _ -> focus_status_label ()
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              None)
      | Runtime_store.Sec_params -> (
          match rt.runtime_params with
          | Observed.Value _ -> focus_status_label ()
          | Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ->
              None)
      | Runtime_store.Sec_presets | Runtime_store.Sec_async_requests -> None
    in
    let sec_bar, focus_bar_opt, list_r =
      match focus_status_opt with
      | Some _ when lc.h >= 3 -> (
          match
            Layout.split_v lc
              [ Layout.Fixed 1; Layout.Fixed 1; Layout.Flex 1 ]
          with
          | [ a; f; b ] -> (a, Some f, b)
          | _ -> (Rect.empty, None, lc))
      | Some _ | None -> (
          match Layout.split_v lc [ Layout.Fixed 1; Layout.Flex 1 ] with
          | [ a; b ] -> (a, None, b)
          | _ -> (Rect.empty, None, lc))
    in
    let sec_pills =
      [
        {
          H.label = Say.resolve lang (Say.make ~ko:"프롬프트" ~en:"Prompts");
          active =
            Runtime_store.equal_prompts_presets_section rt.pp_section
              Runtime_store.Sec_prompts;
          tone = Some Theme.Status_active;
          glyph = None;
        };
        {
          H.label = Say.resolve lang (Say.make ~ko:"프리셋" ~en:"Presets");
          active =
            Runtime_store.equal_prompts_presets_section rt.pp_section
              Runtime_store.Sec_presets;
          tone = Some Theme.Status_ai;
          glyph = None;
        };
        {
          H.label = Say.resolve lang (Say.make ~ko:"파라미터" ~en:"Params");
          active =
            Runtime_store.equal_prompts_presets_section rt.pp_section
              Runtime_store.Sec_params;
          tone = Some Theme.Status_ok;
          glyph = None;
        };
        {
          H.label = Say.resolve lang (Say.make ~ko:"비동기" ~en:"Async");
          active =
            Runtime_store.equal_prompts_presets_section rt.pp_section
              Runtime_store.Sec_async_requests;
          tone = Some Theme.Status_attention;
          glyph = None;
        };
      ]
    in
    ignore (H.draw_pills ~grid ~rect:sec_bar ~theme sec_pills);
    let bg = Color.of_rgb theme.surface_1 in
    (match (focus_bar_opt, focus_status_opt) with
    | Some focus_r, Some focus_s ->
        ignore
          (H.put_clipped ~grid ~clip:focus_r ~x:focus_r.x ~y:focus_r.y
             ~max_w:focus_r.w ~style:(Typography.whisper ~bg theme) focus_s)
    | Some _, None | None, (Some _ | None) -> ());
    let pane0_focused = Model.pane_focused model 0 in
    let draw_list_rows rows =
      if rows = [] then
        ignore
          (H.put_clipped ~grid ~clip:list_r ~x:list_r.x ~y:list_r.y
             ~max_w:list_r.w ~style:(Typography.whisper ~bg theme)
             (Say.resolve lang (Say.make ~ko:"항목 없음" ~en:"No entries")))
      else
        let sel = Int.max 0 (Int.min (List.length rows - 1) rt.pp_selected_index) in
        let skip =
          Int.min
            (Int.max 0 (List.length rows - Int.max 1 list_r.h))
            (Int.max 0 rt.pp_scroll_offset)
        in
        List.iteri
          (fun rel_i (badge, text, tone_opt) ->
            let y = list_r.y + rel_i in
            if y < Rect.bottom list_r then begin
              let abs_i = skip + rel_i in
              let is_sel = Int.equal abs_i sel in
              let prefix =
                if is_sel && pane0_focused then "▸ "
                else if is_sel then "· "
                else "  "
              in
              let b_style =
                match tone_opt with
                | Some tone -> H.status_style ~theme ~attrs:Attr.bold tone
                | None -> Typography.whisper ~bg theme
              in
              let adv =
                H.put_clipped ~grid ~clip:list_r ~x:list_r.x ~y ~max_w:14
                  ~style:b_style (prefix ^ badge ^ " ")
              in
              let row_st =
                if is_sel && pane0_focused then
                  H.accent_style ~theme ~attrs:Attr.bold ()
                else Typography.primary ~bg theme
              in
              ignore
                (H.put_clipped ~grid ~clip:list_r ~x:(list_r.x + adv) ~y
                   ~max_w:(Int.max 0 (list_r.w - adv)) ~style:row_st text)
            end)
          (Store_scroll.drop skip rows)
    in
    match rt.pp_section with
    | Runtime_store.Sec_prompts -> (
        match rt.prompts_catalog with
        | Observed.Value { data = cat; _ } ->
            let items = Runtime_store.filtered_prompts rt in
            let prompt_rows =
              List.map
                (fun (p : Wire_runtime.prompt_item) ->
                  let b, tone =
                    if String.equal p.source "missing" then
                      ("[MISS]", Some Theme.Status_critical)
                    else if p.has_override && p.override_default_moved then
                      ("[DRIFT]", Some Theme.Status_attention)
                    else if p.has_override then
                      ("[OVR]", Some Theme.Status_attention)
                    else ("[DEF]", Some Theme.Status_ok)
                  in
                  (b, Printf.sprintf "%s (%dB)" p.key p.char_count, tone))
                items
            in
            let held_rows =
              List.map
                (fun (h : Wire_runtime.prompt_held_back) ->
                  ( "[HELD]"
                  , Printf.sprintf "%s (%dB: %s)" h.key h.bytes
                      (H.redact_secrets_in_text h.reason)
                  , Some Theme.Status_critical ))
                cat.held_back
            in
            draw_list_rows (prompt_rows @ held_rows)
        | ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) as obs ->
            H.draw_observed_placeholder ~grid ~rect:list_r ~theme ~lang obs)
    | Runtime_store.Sec_presets -> (
        match rt.presets_listing with
        | Observed.Value { data = listing; _ } ->
            let items = Runtime_store.filtered_presets rt in
            let preset_rows =
              List.map
                (fun (p : Wire_runtime.preset_manifest) ->
                  ( Printf.sprintf "[%d/%d]" p.override_count
                      (List.length p.keepers)
                  , p.name
                    ^ (if String.equal (String.trim p.description) "" then ""
                       else " · " ^ H.redact_secrets_in_text p.description)
                  , Some Theme.Status_ai ))
                items
            in
            let unreadable_rows =
              List.map
                (fun (u : Wire_runtime.preset_unreadable) ->
                  ( "[ERR]"
                  , Printf.sprintf "%s: %s" u.name
                      (H.redact_secrets_in_text u.reason)
                  , Some Theme.Status_critical ))
                listing.unreadable
            in
            draw_list_rows (preset_rows @ unreadable_rows)
        | ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) as obs ->
            H.draw_observed_placeholder ~grid ~rect:list_r ~theme ~lang obs)
    | Runtime_store.Sec_params -> (
        match rt.runtime_params with
        | Observed.Value _ ->
            let items = Runtime_store.filtered_runtime_params rt in
            draw_list_rows
              (List.map
                 (fun (p : Wire_runtime.runtime_param_item) ->
                   let b = if p.has_override then "[SET]" else "[DEF]" in
                   let tone =
                     if p.has_override then Some Theme.Status_attention
                     else Some Theme.Status_ok
                   in
                   let val_s =
                     H.redact_secrets_in_text (Yojson.Safe.to_string p.current)
                   in
                   (b, Printf.sprintf "%s = %s" p.key val_s, tone))
                 items)
        | ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) as obs ->
            H.draw_observed_placeholder ~grid ~rect:list_r ~theme ~lang obs)
    | Runtime_store.Sec_async_requests -> (
        match rt.async_requests with
        | Observed.Value { data = snap; _ } -> (
            match snap.state, snap.requests with
            | Wire_runtime.Async_unavailable { status; error_detail }, [] ->
                let msg =
                  match error_detail with
                  | Some e ->
                      Printf.sprintf "Broker %s: %s" status
                        (H.redact_secrets_in_text e)
                  | None ->
                      Printf.sprintf "Broker %s (counts unavailable)" status
                in
                draw_list_rows
                  [ ("[unavailable]", msg, Some Theme.Status_attention) ]
            | Wire_runtime.Async_ready _, _
            | Wire_runtime.Async_unavailable _, _ :: _ ->
                let items = Runtime_store.filtered_async_requests rt in
                draw_list_rows
                  (List.map
                     (fun (r : Wire_runtime.async_request_row) ->
                       let tone =
                         match r.ok with
                         | Some true -> Some Theme.Status_ok
                         | Some false -> Some Theme.Status_critical
                         | None -> Some Theme.Status_attention
                       in
                       ( "[" ^ r.status ^ "]"
                       , Printf.sprintf "@%s · %s" r.keeper_name r.request_id
                       , tone ))
                     items))
        | ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) as obs ->
            H.draw_observed_placeholder ~grid ~rect:list_r ~theme ~lang obs)
  end;
  let right_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ~focused:(Model.detail_pane_focused ~detail_index:1 model)
         ~hotkey:
           (Say.resolve lang
              (Say.make ~ko:"[Space] 접기/펼치기 · [↑↓] 스크롤"
                 ~en:"[Space] Fold/Expand · [↑↓] Scroll"))
         (Say.resolve lang
            (Say.make ~ko:"상세 인스펙터" ~en:"Detail Inspector")))
  in
  let rc = H.pad_content ~bp right_inner in
  if not (Rect.is_empty rc) then begin
    let detail_lines =
      Runtime_detail_lines.runtime_pp_detail_lines ~width:rc.w model
    in
    let skip =
      Int.max 0
        (Int.min
           (Int.max 0 (List.length detail_lines - rc.h))
           rt.detail_scroll_offset)
    in
    let bg = Color.of_rgb theme.surface_1 in
    let st_primary = Typography.primary ~bg theme in
    List.iteri
      (fun idx (ln : Detail_text.styled_line) ->
        if idx >= skip && idx - skip < rc.h then
          let py = rc.y + idx - skip in
          match ln.tone with
          | Detail_text.Line_section ->
              Card.draw_hairline ~pad_x:0 ~bg ~label:ln.text grid ~rect:rc
                ~y:py ~theme
          | Detail_text.Line_accent ->
              ignore
                (Cell_grid.put_text ~clip:rc grid ~x:rc.x ~y:py
                   ~style:(Typography.accent ~bg ~bold:true theme)
                   (Grapheme.truncate_to_width ~max_width:rc.w ln.text))
          | Detail_text.Line_warn ->
              ignore
                (Cell_grid.put_text ~clip:rc grid ~x:rc.x ~y:py
                   ~style:(H.status_style ~theme Theme.Status_attention)
                   (Grapheme.truncate_to_width ~max_width:rc.w ln.text))
          | Detail_text.Line_error ->
              ignore
                (Cell_grid.put_text ~clip:rc grid ~x:rc.x ~y:py
                   ~style:(H.status_style ~theme Theme.Status_critical)
                   (Grapheme.truncate_to_width ~max_width:rc.w ln.text))
          | Detail_text.Line_ok ->
              ignore
                (Cell_grid.put_text ~clip:rc grid ~x:rc.x ~y:py
                   ~style:(H.status_style ~theme Theme.Status_ok)
                   (Grapheme.truncate_to_width ~max_width:rc.w ln.text))
          | Detail_text.Line_plain | Detail_text.Line_selected ->
              ignore
                (Cell_grid.put_text ~clip:rc grid ~x:rc.x ~y:py
                   ~style:st_primary
                   (Grapheme.truncate_to_width ~max_width:rc.w ln.text)))
      detail_lines
  end
