open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let caps = Presenter.default_capabilities

(* ---------- Overlay 3: I / Alt+I Muted Incident & Diagnostics Drawer ---------- *)

let incident_source_label ~lang = function
  | Health.Source_keeper name ->
      Say.resolve lang (Say.make ~ko:("키퍼:" ^ name) ~en:("Keeper:" ^ name))
  | Health.Source_runtime id ->
      Say.resolve lang (Say.make ~ko:("런타임:" ^ id) ~en:("Runtime:" ^ id))
  | Health.Source_sandbox name ->
      Say.resolve lang (Say.make ~ko:("샌드박스:" ^ name) ~en:("Sandbox:" ^ name))
  | Health.Source_client_http ->
      Say.resolve lang (Say.make ~ko:"클라이언트 HTTP" ~en:"Client HTTP")
  | Health.Source_stream ->
      Say.resolve lang (Say.make ~ko:"SSE 스트림" ~en:"SSE Stream")

let incident_status_label ~lang = function
  | Health.Resolved ->
      (Glyph.Historical_incident, Say.resolve lang (Say.make ~ko:"해결됨" ~en:"RESOLVED"))
  | Health.Retried ->
      (Glyph.Recovered, Say.resolve lang (Say.make ~ko:"재시도됨" ~en:"RETRIED"))
  | Health.Superseded ->
      (Glyph.Historical_incident, Say.resolve lang (Say.make ~ko:"대체됨" ~en:"SUPERSEDED"))
  | Health.Dismissed ->
      (Glyph.Live_idle, Say.resolve lang (Say.make ~ko:"숨김" ~en:"DISMISSED"))

let incident_source_raw = function
  | Health.Source_keeper k -> ("keeper", Some k)
  | Health.Source_runtime r -> ("runtime:" ^ r, None)
  | Health.Source_sandbox s -> ("sandbox:" ^ s, Some s)
  | Health.Source_client_http -> ("client_http", None)
  | Health.Source_stream -> ("sse_stream", None)

let incident_log_level_badge = function
  | Wire_infra.Log_error -> ("ERR", Theme.Status_critical)
  | Wire_infra.Log_warn -> ("WRN", Theme.Status_attention)
  | Wire_infra.Log_info -> ("INF", Theme.Status_ok)
  | Wire_infra.Log_debug -> ("DBG", Theme.Status_historical)

let incident_log_hhmmss ~tz_offset_sec (ts : string) =
  match Wire_common.parse_rfc3339_unix ts with
  | Ok unix_ts ->
      let shifted =
        Int64.add (Int64.of_float (Float.floor unix_ts))
          (Int64.of_int tz_offset_sec)
      in
      let rem = Int64.rem shifted 86400L in
      let day_s =
        Int64.to_int
          (if Int64.compare rem 0L < 0 then Int64.add rem 86400L else rem)
      in
      let h = day_s / 3600 in
      let m = (day_s mod 3600) / 60 in
      let s = day_s mod 60 in
      Printf.sprintf "%02d:%02d:%02d" h m s
  | Error _ ->
      if String.length ts >= 19 && Char.equal ts.[10] 'T' then
        String.sub ts 11 8
      else Grapheme.truncate_to_width ~max_width:8 ts

let draw_incident_related_logs ~tz_offset_sec ~scroll ~grid ~(rect : Rect.t)
    ~(theme : Theme.t) ~bg ~lang ~filter_opt
    (logs : Wire_infra.system_log_entry list) =
  if Rect.is_empty rect then ()
  else
    let matching =
      match filter_opt with
      | None -> logs
      | Some needle ->
          List.filter
            (fun (e : Wire_infra.system_log_entry) ->
              Option.equal String.equal e.keeper (Some needle)
              || String.equal e.module_name needle)
            logs
    in
    if matching = [] then
      ignore
        (Cell_grid.put_text ~clip:rect grid ~x:rect.x ~y:rect.y
           ~style:(Typography.whisper ~bg theme)
           (Say.resolve lang
              (Say.make ~ko:"일치하는 최근 로그 없음" ~en:"No matching tail logs")))
    else
      let skip =
        Int.min
          (Int.max 0 (List.length matching - rect.h))
          (Int.max 0 scroll)
      in
      let y = ref rect.y and bot = Rect.bottom rect in
      List.iter
        (fun (e : Wire_infra.system_log_entry) ->
          if !y < bot then begin
            let lvl_s, tone = incident_log_level_badge e.level in
            let ts = incident_log_hhmmss ~tz_offset_sec e.ts in
            let row_r = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:1 in
            let tw =
              Cell_grid.put_text ~clip:row_r grid ~x:rect.x ~y:!y
                ~style:(Typography.whisper ~bg theme)
                ts
            in
            let lw =
              Cell_grid.put_text ~clip:row_r grid ~x:(rect.x + tw + 1) ~y:!y
                ~style:(Typography.status ~bg ~bold:true theme tone)
                ("[" ^ lvl_s ^ "]")
            in
            let msg_x = rect.x + tw + lw + 2 in
            let msg_w = Int.max 0 (Rect.right row_r - msg_x) in
            if msg_w > 0 then
              let raw_msg =
                Printf.sprintf "%s: %s" e.module_name
                  (Text_util.sanitize_single_line
                     (Chat_transcript.scrub_secrets_in_text e.message))
              in
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:msg_x ~y:!y
                   ~style:(Typography.primary ~bg theme)
                   (Grapheme.truncate_to_width ~max_width:msg_w raw_msg));
            incr y
          end)
        (Store_scroll.drop skip matching)

let render_incidents_drawer grid ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) =
  let drawer_w =
    if rect.w >= 110 then Int.min 94 (rect.w * 2 / 3)
    else Int.max 0 (rect.w - 2)
  in
  let drawer_h = Int.max 0 (rect.h - 2) in
  let drawer_r =
    if rect.w >= 110 then
      Rect.make ~x:(Rect.right rect - drawer_w - 1) ~y:(rect.y + 1) ~w:drawer_w
        ~h:drawer_h
    else Rect.centered ~outer:rect ~w:drawer_w ~h:drawer_h
  in
  if Rect.is_empty drawer_r then ()
  else
    let lang = model.lang in
    let active_n = Incidents.active_count model.incidents in
    let selected_inc = Incidents.selected_entry model.incidents in
    let zoomed = model.incidents.zoomed && Option.is_some selected_inc in
    let title =
      match zoomed, selected_inc with
      | true, Some inc ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "%s 장애 상세 #%d (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident) inc.id)
               ~en:(Printf.sprintf "%s Incident Detail #%d (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident) inc.id))
      | true, None | false, (Some _ | None) ->
          Say.resolve lang
            (Say.make
               ~ko:(Printf.sprintf "%s 장애 · 진단 이력 (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident))
               ~en:(Printf.sprintf "%s Incident & Diagnostics Ledger (Ch 3)"
                      (Glyph.to_utf8 Glyph.Historical_incident)))
    in
    let dismissed_tag =
      if model.incidents.show_dismissed then
        Say.resolve lang (Say.make ~ko:" · 숨김 포함" ~en:" · +dismissed")
      else ""
    in
    let badge : Card.badge =
      if model.incidents.clear_confirm_armed then
        {
          glyph = Some Glyph.Warning_triangle;
          text =
            Say.resolve lang
              (Say.make ~ko:"[c/D] 재입력 시 전체 삭제" ~en:"[c/D] again to clear");
          tone = Some Theme.Status_critical;
        }
      else if zoomed then
        {
          glyph = Some Glyph.Historical_incident;
          text =
            (if model.incidents.show_raw_json then "[Space] Json_tree ON"
             else "[Space] Json_tree");
          tone =
            Some
              (if model.incidents.show_raw_json then Theme.Status_active
               else Theme.Status_historical);
        }
      else
        {
          glyph = Some Glyph.Historical_incident;
          text =
            Say.resolve lang
              (Say.make
                 ~ko:(Printf.sprintf "활성 %d%s" active_n dismissed_tag)
                 ~en:(Printf.sprintf "%d active%s" active_n dismissed_tag));
          tone = Some Theme.Status_historical;
        }
    in
    let hotkey =
      if zoomed then
        Say.resolve lang
          (Say.make
             ~ko:"[Space] JSON · [o] 이동 · [Esc]"
             ~en:"[Space] JSON · [o] Jump · [Esc]")
      else
        Say.resolve lang
          (Say.make
             ~ko:"[Enter/z] 상세 · [d] 숨김 · [Esc]"
             ~en:"[Enter/z] Expand · [d] Dismiss · [Esc]")
    in
    let inner =
      Card.draw ~cache grid ~rect:drawer_r ~theme
        {
          (Card.default_spec ~title) with
          badge = Some badge;
          hotkey = Some hotkey;
          focused = model.terminal_focused;
          elevated = true;
        }
    in
    if not (Rect.is_empty inner) then begin
      let pad_x = if inner.w >= 56 then 2 else 1 in
      let bg = Color.of_rgb theme.surface_2 in
      let hist_st =
        Typography.status ~bg ~bold:true theme Theme.Status_historical
      in
      let struct_st = Typography.structure ~bg theme in
      let whisper_st = Typography.whisper ~bg theme in
      let entries = Incidents.visible_entries model.incidents in
      let hdr_r =
        Rect.make ~x:(inner.x + pad_x) ~y:inner.y
          ~w:(Int.max 0 (inner.w - (2 * pad_x)))
          ~h:1
      in
      let note =
        Say.resolve lang
          (Say.make
             ~ko:"과거/해결 이력은 실시간 상태 표시줄을 붉게 물들이지 않습니다."
             ~en:"Historical Channel-3 trail — never taints live SSOT health.")
      in
      if zoomed then begin
        if hdr_r.w > 8 then
          ignore
            (Cell_grid.put_text ~clip:hdr_r grid ~x:hdr_r.x ~y:inner.y
               ~style:whisper_st
               (Grapheme.truncate_to_width ~max_width:hdr_r.w note))
      end
      else begin
        let q_inc = String.trim model.incidents.filter_query in
        let tail_window ~max_w s =
          if Grapheme.display_width s <= max_w then s
          else
            let keep = Int.max 1 (max_w - 1) in
            "…" ^ Grapheme.suffix_within_width ~limit:keep s
        in
        let max_q_w = Int.max 8 (hdr_r.w / 2) in
        let filter_pill, filter_st =
          if model.nav.filter_focused then
            ( Printf.sprintf " / %s▏ "
                (tail_window ~max_w:max_q_w model.incidents.filter_query),
              Typography.anchor ~bg:(Color.of_rgb theme.selection_bg) theme )
          else if not (String.equal q_inc "") then
            ( Printf.sprintf " / %s (%d) "
                (tail_window ~max_w:max_q_w q_inc) (List.length entries),
              Typography.accent ~bg:(Color.of_rgb theme.surface_1) ~bold:true
                theme )
          else
            ( Say.resolve lang (Say.make ~ko:"[/] 필터" ~en:"[/] Filter"),
              whisper_st )
        in
        let fp_w = Grapheme.display_width filter_pill in
        let note_max = Int.max 0 (hdr_r.w - fp_w - 2) in
        if note_max > 8 then
          ignore
            (Cell_grid.put_text ~clip:hdr_r grid ~x:hdr_r.x ~y:inner.y
               ~style:whisper_st
               (Grapheme.truncate_to_width ~max_width:note_max note));
        let fpx = Int.max hdr_r.x (Rect.right hdr_r - fp_w) in
        ignore
          (Cell_grid.put_text ~clip:hdr_r grid ~x:fpx ~y:inner.y
             ~style:filter_st
             (Grapheme.truncate_to_width ~max_width:hdr_r.w filter_pill))
      end;
      let content_r =
        Rect.make ~x:inner.x ~y:(inner.y + 1) ~w:inner.w
          ~h:(Int.max 0 (inner.h - 1))
      in
      if entries = [] then
        ignore
          (Cell_grid.put_text ~clip:content_r grid ~x:(content_r.x + pad_x)
             ~y:(content_r.y + 1) ~style:whisper_st
             (Say.resolve lang
                (Say.make
                   ~ko:(Glyph.to_utf8 Glyph.Live_healthy ^ " 기록된 과거 장애 이력이 없습니다.")
                   ~en:(Glyph.to_utf8 Glyph.Live_healthy ^ " No historical incidents recorded."))))
      else if zoomed then begin
        match selected_inc with
        | None -> ()
        | Some inc ->
            let d_pad = Card.pad_inner ~pad_x content_r in
            if not (Rect.is_empty d_pad) then begin
              let src_raw, filter_opt = incident_source_raw inc.source in
              let embedded_json = Render_util.extract_embedded_json inc.detail in
              if model.incidents.show_raw_json then begin
                let _, st_lbl = incident_status_label ~lang inc.status in
                let detail_fields =
                  match embedded_json with
                  | Some (prefix_opt, parsed_json) ->
                      let pref_field =
                        match prefix_opt with
                        | Some p when not (String.equal p "") ->
                            [
                              ( "detail_prefix"
                              , `String (Render_util.redact_plain_text_secrets p)
                              );
                            ]
                        | Some _ | None -> []
                      in
                      pref_field @ [ ("detail", parsed_json) ]
                  | None ->
                      [
                        ( "detail"
                        , `String
                            (Render_util.redact_plain_text_secrets inc.detail) );
                      ]
                in
                let json =
                  `Assoc
                    ([
                       ("id", `Int inc.id);
                       ( "occurred_at"
                       , `String
                           (Wire_common.format_unix_rfc3339 inc.occurred_at_unix)
                       );
                       ("source", `String src_raw);
                       ("status", `String st_lbl);
                       ("summary", `String (Say.resolve lang inc.summary));
                     ]
                    @ detail_fields)
                in
                let lines =
                  Json_tree.flatten ~max_depth:5 ~redact_secrets:true json
                in
                ignore
                  (Json_tree.draw grid ~rect:d_pad ~theme
                     ~scroll:model.incidents.detail_scroll_offset lines)
              end
              else begin
                let g, st_lbl = incident_status_label ~lang inc.status in
                let src = incident_source_label ~lang inc.source in
                let ts_s = Wire_common.format_unix_rfc3339 inc.occurred_at_unix in
                let head =
                  Printf.sprintf "%s [%s] %s · %s · %s" (Glyph.to_utf8 g) st_lbl
                    src (Say.resolve lang inc.summary) ts_s
                in
                ignore
                  (Cell_grid.put_text ~clip:d_pad grid ~x:d_pad.x ~y:d_pad.y
                     ~style:hist_st
                     (Grapheme.truncate_to_width ~max_width:d_pad.w head));
                let payload_r =
                  Rect.make ~x:d_pad.x ~y:(d_pad.y + 1) ~w:d_pad.w
                    ~h:(Int.max 0 (d_pad.h - 1))
                in
                if not (Rect.is_empty payload_r) then begin
                  let y = ref payload_r.y and bot = Rect.bottom payload_r in
                  let rem = Int.max 0 (bot - !y) in
                  let detail_h = Int.max 0 (rem / 2) in
                  let detail_max =
                    if detail_h <= 0 then 0
                    else
                      match embedded_json with
                      | Some (prefix_opt, parsed_json) ->
                          let used =
                            match prefix_opt with
                            | Some p when not (String.equal p "") && detail_h >= 2
                              ->
                                1
                            | Some _ | None -> 0
                          in
                          let tree_h = Int.max 1 (detail_h - used) in
                          let lines =
                            Json_tree.flatten ~max_depth:4 ~redact_secrets:true
                              parsed_json
                          in
                          Int.max 0 (List.length lines - tree_h)
                      | None ->
                          let safe_detail =
                            Render_util.redact_plain_text_secrets inc.detail
                          in
                          let total_md =
                            List.length
                              (Markdown.render_lines ~theme ~width:payload_r.w
                                 ~osc8:caps.osc8_hyperlinks safe_detail)
                          in
                          Int.max 0 (total_md - detail_h)
                  in
                  let top_scroll =
                    Int.min detail_max model.incidents.detail_scroll_offset
                  in
                  let log_scroll =
                    Int.max 0 (model.incidents.detail_scroll_offset - detail_max)
                  in
                  if detail_h > 0 then begin
                    (match embedded_json with
                     | Some (prefix_opt, parsed_json) ->
                         let used = ref 0 in
                         (match prefix_opt with
                          | Some prefix
                            when not (String.equal prefix "")
                                 && detail_h >= 2 && !used < detail_h ->
                              let safe_prefix =
                                Render_util.redact_plain_text_secrets prefix
                              in
                              let prefix_r =
                                Rect.make ~x:payload_r.x ~y:(!y + !used)
                                  ~w:payload_r.w ~h:1
                              in
                              ignore
                                (Cell_grid.put_text ~clip:prefix_r grid
                                   ~x:payload_r.x ~y:(!y + !used)
                                   ~style:struct_st
                                   (Grapheme.truncate_to_width
                                      ~max_width:payload_r.w safe_prefix));
                              incr used
                          | Some _ | None -> ());
                         let tree_h = Int.max 0 (detail_h - !used) in
                         if tree_h > 0 then begin
                           let tree_rect =
                             Rect.make ~x:payload_r.x ~y:(!y + !used)
                               ~w:payload_r.w ~h:tree_h
                           in
                           let lines =
                             Json_tree.flatten ~max_depth:4 ~redact_secrets:true
                               parsed_json
                           in
                           ignore
                             (Json_tree.draw grid ~rect:tree_rect ~theme
                                ~scroll:top_scroll lines)
                         end
                     | None ->
                         let md_rect =
                           Rect.make ~x:payload_r.x ~y:!y ~w:payload_r.w
                             ~h:detail_h
                         in
                         let safe_detail =
                           Render_util.redact_plain_text_secrets inc.detail
                         in
                         ignore
                           (Markdown.draw grid ~rect:md_rect ~theme
                              ~osc8:caps.osc8_hyperlinks ~scroll:top_scroll
                              safe_detail));
                    y := !y + detail_h
                  end;
                  if !y < bot then begin
                    let lbl =
                      Say.resolve lang
                        (Say.make ~ko:"연관 로그" ~en:"Related Logs")
                    in
                    Card.draw_hairline ~pad_x:0 ~bg ~label:lbl grid
                      ~rect:payload_r ~y:!y ~theme;
                    incr y;
                    let log_area =
                      Rect.make ~x:payload_r.x ~y:!y ~w:payload_r.w
                        ~h:(Int.max 0 (bot - !y))
                    in
                    draw_incident_related_logs
                      ~tz_offset_sec:model.tz_offset_sec ~scroll:log_scroll
                      ~grid ~rect:log_area ~theme ~bg ~lang ~filter_opt
                      model.infra.logs
                  end
                end
              end
            end
      end
      else
        let list_r, detail_r =
          if content_r.h >= 10 then
            match
              Layout.split_v ~gap:1 content_r
                [ Layout.Ratio 0.45; Layout.Flex 1 ]
            with
            | [ l; d ] -> (l, d)
            | _ -> (content_r, Rect.empty)
          else (content_r, Rect.empty)
        in
        let arr = Array.of_list entries in
        let total = Array.length arr in
        let sel =
          Int.max 0 (Int.min (total - 1) model.incidents.selected_index)
        in
        let start, _ =
          Table.compute_viewport ~total_rows:total ~viewport_rows:list_r.h
            ~scroll:model.incidents.scroll_offset ~selected:(Some sel)
        in
        let right_edge = Rect.right list_r - pad_x in
        for i = 0 to list_r.h - 1 do
          let idx = start + i in
          if idx < total then begin
            let inc = arr.(idx) in
            let py = list_r.y + i in
            let row_r = Rect.make ~x:list_r.x ~y:py ~w:list_r.w ~h:1 in
            let is_sel = Int.equal idx sel in
            let rbg =
              Color.of_rgb
                (if is_sel then theme.selection_bg else theme.surface_2)
            in
            let main_st =
              if is_sel then Typography.anchor ~bg:rbg theme
              else Typography.primary ~bg:rbg theme
            in
            let badge_st =
              Typography.status ~bg:rbg ~bold:true theme Theme.Status_historical
            in
            let age_st = Typography.whisper ~bg:rbg theme in
            Cell_grid.fill_rect ~clip:list_r grid ~rect:row_r
              ~style:(Typography.primary ~bg:rbg theme) ();
            if is_sel then
              Cell_grid.put_glyph ~clip:row_r grid ~x:list_r.x ~y:py
                ~style:badge_st Glyph.Left_rail;
            let g, st_lbl = incident_status_label ~lang inc.status in
            let src = incident_source_label ~lang inc.source in
            let age =
              match
                Render_util.format_relative_age
                  ~now_unix:model.freshness.last_wall_unix
                  ~at_unix:inc.occurred_at_unix
              with
              | Some a -> a
              | None -> (
                  match
                    Render_util.format_hhmm_with_offset
                      ~tz_offset_sec:model.tz_offset_sec inc.occurred_at_unix
                  with
                  | Some hh -> hh
                  | None -> "")
            in
            let lx = list_r.x + Int.max 2 pad_x in
            let prefix =
              Printf.sprintf "%s [%s] %s · " (Glyph.to_utf8 g) st_lbl src
            in
            let p_adv =
              Cell_grid.put_text ~clip:row_r grid ~x:lx ~y:py ~style:badge_st
                prefix
            in
            let age_w = Grapheme.display_width age in
            let ax = right_edge - age_w in
            let sw = Int.max 0 (ax - (lx + p_adv) - 1) in
            if sw > 2 then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:(lx + p_adv) ~y:py
                   ~style:main_st
                   (Grapheme.truncate_to_width ~max_width:sw
                      (Say.resolve lang inc.summary)));
            if age_w > 0 && ax > lx + p_adv then
              ignore
                (Cell_grid.put_text ~clip:row_r grid ~x:ax ~y:py ~style:age_st
                   age)
          end
        done;
        if not (Rect.is_empty detail_r) then begin
          Card.draw_hairline ~pad_x ~bg grid ~rect:content_r
            ~y:(Int.max content_r.y (detail_r.y - 1))
            ~theme;
          let d_pad = Card.pad_inner ~pad_x detail_r in
          match Incidents.selected_entry model.incidents with
          | None -> ()
          | Some inc ->
              let g, st_lbl = incident_status_label ~lang inc.status in
              let src = incident_source_label ~lang inc.source in
              let head =
                Printf.sprintf "%s [%s] %s · %s" (Glyph.to_utf8 g) st_lbl src
                  (Say.resolve lang inc.summary)
              in
              ignore
                (Cell_grid.put_text ~clip:d_pad grid ~x:d_pad.x ~y:d_pad.y
                   ~style:hist_st
                   (Grapheme.truncate_to_width ~max_width:d_pad.w head));
              let payload_r =
                Rect.make ~x:d_pad.x ~y:(d_pad.y + 1) ~w:d_pad.w
                  ~h:(Int.max 0 (d_pad.h - 1))
              in
              if not (Rect.is_empty payload_r) then
                match Render_util.extract_embedded_json inc.detail with
                | Some (prefix_opt, json) ->
                    let tree_r =
                      match prefix_opt with
                      | Some prefix when payload_r.h >= 2 ->
                          let safe_prefix =
                            Render_util.redact_plain_text_secrets prefix
                          in
                          let prefix_r =
                            Rect.make ~x:payload_r.x ~y:payload_r.y
                              ~w:payload_r.w ~h:1
                          in
                          ignore
                            (Cell_grid.put_text ~clip:prefix_r grid
                               ~x:payload_r.x ~y:payload_r.y ~style:struct_st
                               (Grapheme.truncate_to_width
                                  ~max_width:payload_r.w safe_prefix));
                          Rect.make ~x:payload_r.x ~y:(payload_r.y + 1)
                            ~w:payload_r.w ~h:(payload_r.h - 1)
                      | Some _ | None -> payload_r
                    in
                    let lines =
                      Json_tree.flatten ~max_depth:4 ~redact_secrets:true json
                    in
                    ignore
                      (Json_tree.draw grid ~rect:tree_r ~theme
                         ~scroll:model.incidents.detail_scroll_offset lines)
                | None ->
                    let safe_detail =
                      Render_util.redact_plain_text_secrets inc.detail
                    in
                    ignore
                      (Markdown.draw grid ~rect:payload_r ~theme
                         ~osc8:caps.osc8_hyperlinks
                         ~scroll:model.incidents.detail_scroll_offset
                         safe_detail)
        end
    end
