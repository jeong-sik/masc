open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store

let default_caps = Presenter.default_capabilities

let say (lang : Say.lang) ~ko ~en = Say.resolve lang (Say.make ~ko ~en)

let sanitize_single_line = Text_util.sanitize_single_line

let short_hash = Text_util.short_hash

let format_age = Format_val.format_age_short

let wrap_lines = Knowledge_store.wrap_lines

let put_clipped ~grid ~clip ~x ~y ~max_w ~style s =
  if max_w <= 0 then 0
  else
    let clipped = Grapheme.truncate_to_width ~max_width:max_w s in
    Cell_grid.put_text ~clip grid ~x ~y ~style clipped

let put_right ~grid ~clip ~right_x ~y ~max_w ~style s =
  if max_w <= 0 then 0
  else
    let clipped = Grapheme.truncate_to_width ~max_width:max_w s in
    let w = Grapheme.display_width clipped in
    let x = Int.max clip.Rect.x (right_x - w) in
    Cell_grid.put_text ~clip grid ~x ~y ~style clipped

let put_left_right ~grid ~clip ~x ~right_x ~y ?(gap = 2) ?(min_left = 6)
    ~left_style ~right_style ~left ~right () =
  let gap = Int.max 0 gap in
  let min_left = Int.max 0 min_left in
  let avail = Int.max 0 (right_x - x) in
  if avail <= 0 || Rect.is_empty clip then ()
  else
    let right_clean = sanitize_single_line right in
    let rw = Grapheme.display_width right_clean in
    if rw <= 0 then
      ignore (put_clipped ~grid ~clip ~x ~y ~max_w:avail ~style:left_style left)
    else if avail >= min_left + gap + rw then begin
      let left_w = avail - rw - gap in
      ignore
        (put_clipped ~grid ~clip ~x ~y ~max_w:left_w ~style:left_style left);
      ignore
        (put_right ~grid ~clip ~right_x ~y ~max_w:rw ~style:right_style
           right_clean)
    end
    else if avail >= min_left + gap + 3 then begin
      let left_w = Int.max min_left ((avail - gap) / 2) in
      let rw_fit = Int.max 0 (avail - left_w - gap) in
      ignore
        (put_clipped ~grid ~clip ~x ~y ~max_w:left_w ~style:left_style left);
      if rw_fit > 0 then
        ignore
          (put_right ~grid ~clip ~right_x ~y ~max_w:rw_fit ~style:right_style
             right_clean)
    end
    else
      ignore (put_clipped ~grid ~clip ~x ~y ~max_w:avail ~style:left_style left)

let paint_selected_row ~grid ~clip ~(row_rect : Rect.t) ~(theme : Theme.t)
    ?tone () =
  let bg = Color.of_rgb theme.selection_bg in
  Cell_grid.fill_rect ~clip grid ~rect:row_rect
    ~style:(Style.make ~bg ())
    ();
  let rail_fg =
    match tone with
    | Some tok -> Color.of_rgb (Theme.status_color theme tok)
    | None -> Color.of_rgb theme.accent
  in
  Cell_grid.put_glyph ~clip grid ~x:row_rect.x ~y:row_rect.y
    ~style:(Style.make ~fg:rail_fg ~bg ~attrs:Attr.bold ())
    Glyph.Left_rail

let draw_failed_notice ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~bg ~cy ~reason ~retryable =
  let suffix =
    if retryable then say lang ~ko:" (재시도 가능 · [r])" ~en:" (retryable · [r])"
    else ""
  in
  Card.draw_left_rail ~bg ~tone:Theme.Status_critical grid ~x:rect.x ~y:cy
    ~h:1 ~theme;
  let txt =
    Glyph.to_utf8 Glyph.Live_failing ^ " "
    ^ say lang
        ~ko:("조회 실패: " ^ reason ^ suffix)
        ~en:("Fetch failed: " ^ reason ^ suffix)
  in
  ignore
    (put_clipped ~grid ~clip:rect ~x:(rect.x + 2) ~y:cy
       ~max_w:(Int.max 0 (rect.w - 2))
       ~style:(Typography.status ~bg ~bold:true theme Theme.Status_critical)
       txt)

let draw_observed_notice ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~bg (obs : 'a Observed.t) =
  if Rect.is_empty rect then ()
  else
    let cy = rect.y + Int.min 1 (Int.max 0 (rect.h / 2)) in
    match obs with
    | Observed.Loading _ ->
        let txt =
          Glyph.to_utf8 Glyph.Transport_reconnecting ^ " "
          ^ say lang ~ko:"불러오는 중..." ~en:"Loading..."
        in
        ignore
          (put_clipped ~grid ~clip:rect ~x:rect.x ~y:cy ~max_w:rect.w
             ~style:(Typography.whisper ~bg theme) txt)
    | Observed.Absent ->
        let txt =
          Glyph.to_utf8 Glyph.Missing_absent ^ " "
          ^ say lang ~ko:"표시할 항목 없음" ~en:"No data available"
        in
        ignore
          (put_clipped ~grid ~clip:rect ~x:rect.x ~y:cy ~max_w:rect.w
             ~style:(Typography.whisper ~bg theme) txt)
    | Observed.Unreported ->
        let txt =
          Glyph.to_utf8 Glyph.Missing_unreported ^ " "
          ^ say lang ~ko:"서버 미보고" ~en:"Unreported by server"
        in
        ignore
          (put_clipped ~grid ~clip:rect ~x:rect.x ~y:cy ~max_w:rect.w
             ~style:(Typography.whisper ~bg theme) txt)
    | Observed.Failed { reason; retryable; _ } ->
        draw_failed_notice ~grid ~rect ~theme ~lang ~bg ~cy ~reason ~retryable
    | Observed.Value _ -> ()

let activity_kind_spec ~lang = function
  | Wire_knowledge.Activity_created ->
      ("+", say lang ~ko:"생성" ~en:"Created", Theme.Status_ok)
  | Wire_knowledge.Activity_reobserved ->
      ("↻", say lang ~ko:"재관측" ~en:"Reobserved", Theme.Status_active)
  | Wire_knowledge.Activity_revised ->
      ("~", say lang ~ko:"수정" ~en:"Revised", Theme.Status_active)
  | Wire_knowledge.Activity_absorbed ->
      ("⊕", say lang ~ko:"흡수" ~en:"Absorbed", Theme.Status_ai)
  | Wire_knowledge.Activity_retracted ->
      ("-", say lang ~ko:"철회" ~en:"Retracted", Theme.Status_critical)
  | Wire_knowledge.Activity_removed ->
      ("✕", say lang ~ko:"삭제" ~en:"Removed", Theme.Status_critical)
  | Wire_knowledge.Activity_invalidated ->
      ("!", say lang ~ko:"무효화" ~en:"Invalidated", Theme.Status_attention)
  | Wire_knowledge.Activity_relation_unavailable ->
      ("?", say lang ~ko:"관계 미확인" ~en:"Relation N/A", Theme.Status_attention)

let relation_label ~lang = function
  | Wire_knowledge.Revision -> say lang ~ko:"개정" ~en:"rev"
  | Wire_knowledge.Program_revision -> say lang ~ko:"규칙 개정" ~en:"prog-rev"
  | Wire_knowledge.Program_absorption -> say lang ~ko:"흡수" ~en:"absorb"

let heat_badge = function
  | Wire_knowledge.Heat_hot -> ("HOT", Theme.Status_attention)
  | Wire_knowledge.Heat_warm -> ("WARM", Theme.Status_active)
  | Wire_knowledge.Heat_cold -> ("COLD", Theme.Status_historical)
  | Wire_knowledge.Heat_never_retrieved -> ("0x", Theme.Status_historical)

let retrieval_unavailable lang =
  say lang ~ko:"조회 기록 확인 불가" ~en:"Retrieval unavailable"

let retrieval_badge ~lang = function
  | None -> say lang ~ko:"조회 불가" ~en:"Unavailable", Theme.Status_attention
  | Some ({ heat; retrieval_count; _ } : Wire_knowledge.fact_retrieval) ->
      let label, tone = heat_badge heat in
      Printf.sprintf "%s %dx" label retrieval_count, tone

let json_kv_summary = function
  | `Assoc fields ->
      List.filter_map
        (fun (k, v) ->
          match v with
          | `String s -> Some (k, sanitize_single_line s)
          | `Int n -> Some (k, string_of_int n)
          | `Float f -> Some (k, Printf.sprintf "%.2f" f)
          | `Bool b -> Some (k, string_of_bool b)
          | `Null | `List _ | `Assoc _ | `Intlit _ -> None)
        fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []

(* --- Full Reading Renderer (scrollable word-wrapped detail) --- *)

let style_of_reading_tone ~theme ~bg = function
  | Knowledge_store.Reading_anchor -> Typography.anchor ~bg theme
  | Knowledge_store.Reading_primary -> Typography.primary ~bg theme
  | Knowledge_store.Reading_structure { bold } ->
      Typography.structure ~bg ~bold theme
  | Knowledge_store.Reading_whisper { italic } ->
      Typography.whisper ~bg ~italic theme
  | Knowledge_store.Reading_status { tone; bold } ->
      Typography.status ~bg ~bold theme tone

let render_full_reading ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~now_unix ~entry ~scroll =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let hdr_rect, body_rect = Rect.split_v rect ~top_h:1 in
    let hdr_bg = Color.of_rgb theme.surface_2 in
    Cell_grid.fill_rect ~clip:hdr_rect grid ~rect:hdr_rect
      ~style:(Style.make ~bg:hdr_bg ())
      ();
    let title =
      say lang ~ko:"전문 읽기 (Full Reading)" ~en:"Full Reading"
    in
    let hint =
      say lang ~ko:"[j/k] 스크롤 · [y] 복사 · [Esc] 닫기"
        ~en:"[j/k] Scroll · [y] Copy · [Esc] Close"
    in
    let hw = Grapheme.display_width hint in
    ignore
      (put_clipped ~grid ~clip:hdr_rect ~x:(hdr_rect.x + 1) ~y:hdr_rect.y
         ~max_w:(Int.max 6 (hdr_rect.w - hw - 3))
         ~style:(Typography.anchor ~bg:hdr_bg theme)
         title);
    if hdr_rect.w > hw + 10 then
      ignore
        (put_right ~grid ~clip:hdr_rect ~right_x:(Rect.right hdr_rect - 1)
           ~y:hdr_rect.y ~max_w:hw
           ~style:(Typography.whisper ~bg:hdr_bg ~italic:false theme)
           hint);
    if not (Rect.is_empty body_rect) then begin
      let lines =
        Knowledge_store.project_memory_reading_lines ~theme ~width:body_rect.w ~lang
          ~now_unix entry
      in
      let vis_h = Int.max 1 body_rect.h in
      let max_scroll = Int.max 0 (List.length lines - vis_h) in
      let skip = Int.min max_scroll (Int.max 0 scroll) in
      let y = ref body_rect.y in
      let bottom = Rect.bottom body_rect in
      List.iter
        (fun (ln : Knowledge_store.reading_line) ->
          if !y < bottom then begin
            let tx =
              match ln.rail with
              | Some tone ->
                  Card.draw_left_rail ~bg ~tone grid ~x:body_rect.x ~y:!y ~h:1
                    ~theme;
                  body_rect.x + 2
              | None -> body_rect.x
            in
            (match ln.content with
            | Reading_plain (tone, text) ->
                let style = style_of_reading_tone ~theme ~bg tone in
                ignore
                  (put_clipped ~grid ~clip:body_rect ~x:tx ~y:!y
                     ~max_w:(Int.max 0 (Rect.right body_rect - tx)) ~style text)
            | Reading_markdown line ->
                let x = ref tx in
                List.iter
                  (fun (span : Markdown.styled_span) ->
                    let style =
                      match span.hyperlink with
                      | None -> span.style
                      | Some uri -> Style.with_hyperlink (Cell_grid.intern_hyperlink grid uri) span.style
                    in
                    x := !x + Cell_grid.put_text ~clip:body_rect grid ~x:!x ~y:!y ~style span.text)
                  line.spans;
                let rect = Rect.make ~x:tx ~y:!y ~w:(Rect.right body_rect - tx) ~h:1 in
                Option.iter (Cell_grid.register_document_image_part grid ~rect) line.image_part);
            incr y
          end)
        (Store_scroll.drop skip lines)
    end

(* --- Interactive Memory Diagram Renderer (Pele SVG / Mermaid / Formation Tree) --- *)

let active_diagram_body_rect = Memory_diagram.active_diagram_body_rect

let render_memory_diagram ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~now ~(diagram : Knowledge_store.memory_diagram_state) =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    let hdr_rect, after_hdr = Rect.split_v rect ~top_h:1 in
    let hdr_bg = Color.of_rgb theme.surface_2 in
    Cell_grid.fill_rect ~clip:hdr_rect grid ~rect:hdr_rect
      ~style:(Style.make ~bg:hdr_bg ())
      ();
    let kind_lbl =
      match diagram.kind with
      | Knowledge_store.Diagram_pele_card ->
          say lang ~ko:"Pele/Mermaid 카드" ~en:"Pele/Mermaid Card"
      | Knowledge_store.Diagram_formation_tree ->
          say lang ~ko:"기억 형성 트리" ~en:"Formation Tree"
      | Knowledge_store.Diagram_category_graph ->
          say lang ~ko:"카테고리 그래프" ~en:"Category Graph"
      | Knowledge_store.Diagram_merge_pipeline ->
          say lang ~ko:"병합 파이프라인" ~en:"Merge Pipeline"
      | Knowledge_store.Diagram_merge_metrics ->
          say lang ~ko:"병합 지표 차트" ~en:"Merge Metrics"
      | Knowledge_store.Diagram_world_graph ->
          say lang ~ko:"월드 메모리 그래프" ~en:"World Memory Graph"
    in
    let mode_lbl =
      match diagram.mode with
      | Knowledge_store.Diagram_mode_auto -> (
          match Knowledge_store.memory_diagram_rendered diagram with
          | Some (Knowledge_store.Diagram_pele_png { format_label; _ }) ->
              "Auto · " ^ format_label
          | Some (Knowledge_store.Diagram_text _) | None -> "Auto")
      | Knowledge_store.Diagram_mode_mermaid -> "Mermaid"
      | Knowledge_store.Diagram_mode_tree -> "Tree"
    in
    let title =
      match diagram.kind with
      | Knowledge_store.Diagram_world_graph ->
          Printf.sprintf "%s · %d%s [%s]" kind_lbl diagram.revision
            (say lang ~ko:"주장" ~en:" claims")
            mode_lbl
      | Knowledge_store.Diagram_pele_card
      | Knowledge_store.Diagram_formation_tree
      | Knowledge_store.Diagram_category_graph
      | Knowledge_store.Diagram_merge_pipeline
      | Knowledge_store.Diagram_merge_metrics ->
          Printf.sprintf "%s · r%d [%s]" kind_lbl diagram.revision mode_lbl
    in
    let hint =
      match diagram.kind with
      | Knowledge_store.Diagram_world_graph ->
          say lang ~ko:"[v] Pele/Mermaid/Tree · [y] 복사 · [Esc] 닫기"
            ~en:"[v] Pele/Mermaid/Tree · [y] Copy · [Esc] Close"
      | Knowledge_store.Diagram_pele_card
      | Knowledge_store.Diagram_formation_tree
      | Knowledge_store.Diagram_category_graph
      | Knowledge_store.Diagram_merge_pipeline
      | Knowledge_store.Diagram_merge_metrics ->
          say lang ~ko:"[t] 유형 · [v] Pele/Mermaid/Tree · [y] 복사 · [Esc] 닫기"
            ~en:"[t] Type · [v] Pele/Mermaid/Tree · [y] Copy · [Esc] Close"
    in
    let hw = Grapheme.display_width hint in
    ignore
      (put_clipped ~grid ~clip:hdr_rect ~x:(hdr_rect.x + 1) ~y:hdr_rect.y
         ~max_w:(Int.max 6 (hdr_rect.w - hw - 3))
         ~style:(Typography.anchor ~bg:hdr_bg theme)
         title);
    if hdr_rect.w > hw + 10 then
      ignore
        (put_right ~grid ~clip:hdr_rect ~right_x:(Rect.right hdr_rect - 1)
           ~y:hdr_rect.y ~max_w:hw
           ~style:(Typography.whisper ~bg:hdr_bg ~italic:false theme)
           hint);
    if not (Rect.is_empty after_hdr) then begin
      let body_rect, has_note =
        Memory_diagram.diagram_body_rect ~content_rect:rect diagram
      in
      let draw_note note_txt =
        if has_note then begin
          let note_r, _ = Rect.split_v after_hdr ~top_h:1 in
          Card.draw_left_rail ~bg ~tone:Theme.Status_attention grid ~x:note_r.x
            ~y:note_r.y ~h:1 ~theme;
          ignore
            (put_clipped ~grid ~clip:note_r ~x:(note_r.x + 2) ~y:note_r.y
               ~max_w:(Int.max 0 (note_r.w - 2))
               ~style:(Typography.status ~bg theme Theme.Status_attention)
               note_txt)
        end
      in
      let draw_text_lines lines =
        if not (Rect.is_empty body_rect) then begin
          let vis_h = Int.max 1 body_rect.h in
          let max_scroll = Int.max 0 (List.length lines - vis_h) in
          let skip = Int.min max_scroll (Int.max 0 diagram.scroll) in
          let y = ref body_rect.y in
          let bottom = Rect.bottom body_rect in
          List.iter
            (fun line ->
              if !y < bottom then begin
                ignore
                  (put_clipped ~grid ~clip:body_rect ~x:body_rect.x ~y:!y
                     ~max_w:body_rect.w
                     ~style:(Typography.primary ~bg theme)
                     line);
                incr y
              end)
            (Store_scroll.drop skip lines)
        end
      in
      match diagram.render with
      | Knowledge_store.Diagram_rendered (Knowledge_store.Diagram_pele_png { fallback_lines; _ }) ->
          if Memory_diagram.can_render_png_in_rect ~content_rect:rect diagram
          then
            (* Clean surface canvas so Kitty/iTerm2 pixel overlay paints without text bleed *)
            Cell_grid.fill_rect ~clip:body_rect grid ~rect:body_rect
              ~style:(Style.make ~bg ())
              ()
          else begin
            draw_note
              (say lang ~ko:"표시 영역이 좁아 텍스트 폴백으로 전환됨"
                 ~en:"Viewport narrow · showing text fallback");
            draw_text_lines fallback_lines
          end
      | Knowledge_store.Diagram_rendered (Knowledge_store.Diagram_text { lines; note }) ->
          (match note with
          | Some n when not (String.equal (String.trim n) "") -> draw_note n
          | Some _ | None -> ());
          draw_text_lines lines
      | Knowledge_store.Diagram_rendering { phase; started_at } ->
          let stage = match phase with
            | Knowledge_store.Preparing_diagram ->
                say lang ~ko:"다이어그램 준비 중" ~en:"Preparing diagram"
            | Starting_renderer ->
                say lang ~ko:"Pele 시작 중" ~en:"Starting Pele"
            | Preparing_image ->
                say lang ~ko:"이미지 원본 준비 중" ~en:"Preparing image source"
            | Loading_fonts ->
                say lang ~ko:"SVG와 글꼴 읽는 중" ~en:"Reading SVG and fonts"
            | Rasterizing ->
                say lang ~ko:"PNG 생성 중" ~en:"Creating PNG"
          in
          let elapsed = Float.max 0.0 (Clock.Mono.seconds_since now ~since:started_at) in
          let msg =
            Printf.sprintf "%s %s · %.0f%s" (Glyph.to_utf8 Glyph.Transport_reconnecting)
              stage (Float.floor elapsed) (say lang ~ko:"초" ~en:"s")
          in
          ignore
            (put_clipped ~grid ~clip:body_rect ~x:body_rect.x ~y:body_rect.y
               ~max_w:body_rect.w
               ~style:(Typography.whisper ~bg theme)
               msg)
      | Knowledge_store.Diagram_render_failed reason ->
          (* Same notice a failed read draws, so the screen reads as before. *)
          if not (Rect.is_empty body_rect) then
            let cy = body_rect.y + Int.min 1 (Int.max 0 (body_rect.h / 2)) in
            draw_failed_notice ~grid ~rect:body_rect ~theme ~lang ~bg ~cy ~reason
              ~retryable:true
    end

(* --- Mode Switch Pills Bar --- *)

let draw_mode_pills ~grid ~(rect : Rect.t) ~(theme : Theme.t) ~(lang : Say.lang)
    ~bg ~(k : Knowledge_store.t) ~keeper =
  if Rect.is_empty rect then ()
  else
    let ev_cnt =
      match
        Observed.to_option (Knowledge_store.keeper_memory_activity_for ~keeper k)
      with
      | Some act -> Printf.sprintf " (%d)" (List.length act.events)
      | None -> ""
    in
    let win_s =
      match k.memory_diff_window with
      | Knowledge_store.Window_24h -> "24h"
      | Knowledge_store.Window_7d -> "7d"
      | Knowledge_store.Window_30d -> "30d"
      | Knowledge_store.Window_revs { from_rev; to_rev } ->
          Printf.sprintf "r%d..%d" from_rev to_rev
    in
    let pills =
      [
        ( Printf.sprintf "[e] %s%s"
            (say lang ~ko:"변천" ~en:"Evolution")
            ev_cnt
        , Knowledge_store.equal_memory_view_mode k.memory_view_mode
            Knowledge_store.View_evolution
        , Theme.Status_active );
        ( Printf.sprintf "[f] %s"
            (say lang ~ko:"기억과 대화" ~en:"Memories & turns")
        , Knowledge_store.equal_memory_view_mode k.memory_view_mode
            Knowledge_store.View_facts
        , Theme.Status_ok );
        ( Printf.sprintf "[d] %s (%s)"
            (say lang ~ko:"기간 비교" ~en:"Diff")
            win_s
        , Knowledge_store.equal_memory_view_mode k.memory_view_mode
            Knowledge_store.View_diff
        , Theme.Status_ai );
      ]
    in
    let right_hint =
      match k.memory_view_mode with
      | Knowledge_store.View_evolution | Knowledge_store.View_facts -> ""
      | Knowledge_store.View_diff ->
          say lang ~ko:"[w] 기간 · [M] 흐름/총량 · [.] 다이어그램"
            ~en:"[w] Window · [M] Flow/Net · [.] Diagram"
    in
    let rh_w = Grapheme.display_width right_hint in
    let pills_width =
      List.fold_left
        (fun width (label, active, _) ->
          width + Grapheme.display_width label + (if active then 4 else 2))
        0 pills
    in
    let hint_fits = rh_w > 0 && pills_width + rh_w + 2 <= rect.w in
    let pills_limit =
      if hint_fits then Rect.right rect - rh_w - 2 else Rect.right rect
    in
    let cx = ref rect.x in
    List.iter
      (fun (label, active, tone) ->
        if !cx < pills_limit then begin
          let avail = pills_limit - !cx in
          if active then begin
            let pbg = Color.of_rgb theme.surface_2 in
            Cell_grid.put_glyph ~clip:rect grid ~x:!cx ~y:rect.y
              ~style:
                (Style.make
                   ~fg:(Color.of_rgb (Theme.status_color theme tone))
                   ~bg:pbg ~attrs:Attr.bold ())
              Glyph.Left_rail;
            let adv =
              put_clipped ~grid ~clip:rect ~x:(!cx + 1) ~y:rect.y
                ~max_w:(Int.max 0 (avail - 1))
                ~style:(Typography.anchor ~bg:pbg ~underline:true theme)
                (" " ^ label ^ " ")
            in
            cx := !cx + 1 + adv + 1
          end
          else begin
            let adv =
              put_clipped ~grid ~clip:rect ~x:!cx ~y:rect.y ~max_w:avail
                ~style:(Typography.structure ~bg theme)
                label
            in
            cx := !cx + adv + 2
          end
        end)
      pills;
    if hint_fits then
      ignore
        (put_right ~grid ~clip:rect ~right_x:(Rect.right rect) ~y:rect.y
           ~max_w:rh_w ~style:(Typography.whisper ~bg ~italic:false theme)
           right_hint)

let draw_keeper_memory_notice ~grid ~(rect : Rect.t) ~theme ~lang ~bg ~keeper k =
  match Knowledge_store.health_row_for_keeper ~keeper k with
  | None -> 0
  | Some row ->
      let notice =
        match row.read_error, row.source_read_error with
        | Some reason, _ ->
            Some
              ( Glyph.Live_failing
              , Theme.Status_critical
              , say lang ~ko:"스냅샷 읽기 오류" ~en:"Snapshot read error"
                ^ ": " ^ reason )
        | None, Some reason ->
            Some
              ( Glyph.Warning_triangle
              , Theme.Status_attention
              , say lang ~ko:"소스 기억 읽기 오류" ~en:"Source read error"
                ^ ": " ^ reason )
        | None, None when row.librarian_failures > 0 || row.alerts <> [] ->
            Some
              ( Glyph.Warning_triangle
              , Theme.Status_attention
              , say lang ~ko:"기억 헬스 경고" ~en:"Memory health warning" )
        | None, None when not row.snapshot_present ->
            Some
              ( Glyph.Missing_absent
              , Theme.Status_historical
              , say lang ~ko:"기억 스냅샷 없음" ~en:"No memory snapshot yet" )
        | None, None -> None
      in
      match notice with
      | None -> 0
      | Some (glyph, tone, text) ->
          ignore
            (put_clipped ~grid ~clip:rect ~x:rect.x ~y:rect.y ~max_w:rect.w
               ~style:(Typography.status ~bg theme tone)
               (Glyph.to_utf8 glyph ^ " " ^ text));
          1

let render_keeper_health_charts ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(model : Model.t) ~keeper =
  match Knowledge_store.memory_health_for_keeper ~keeper model.knowledge with
  | Some row when row.snapshot_present && Option.is_none row.read_error
                  && rect.h >= 3 && not (Rect.is_empty rect) ->
      let chart_h = Int.min 5 rect.h in
      let chart_rect = { rect with h = chart_h } in
      let lang = model.lang in
      let bg = Color.of_rgb theme.surface_1 in
      let observed_derived = (row.observed_facts, row.derived_facts) in
      let draw_age rect =
        Memory_charts.draw_age_ladder grid ~rect ~theme ~caps:default_caps ~lang
          ~bg ~observed_derived row.age_bins
      in
      if rect.w >= 62 && chart_h >= 4 then
        match Layout.split_h ~gap:2 chart_rect [ Layout.Fixed 30; Layout.Flex 1 ] with
        | [ left; right ] ->
            ignore (draw_age left);
            Card.draw_v_hairline ~bg grid ~x:(right.x - 1) ~y:chart_rect.y
              ~h:chart_h ~theme;
            ignore
              (Memory_charts.draw_facts_trend grid ~rect:right ~theme
                 ~caps:default_caps ~lang ~bg ~observed_derived row.facts_by_hour);
            chart_h
        | _ -> draw_age chart_rect
      else draw_age chart_rect
  | Some _ | None -> 0

(* --- Evolution (Activity) Table View --- *)

let render_evolution_view ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~now_unix ~bg ~keeper ~(k : Knowledge_store.t) ~focused =
  if Rect.is_empty rect then ()
  else
    match Knowledge_store.keeper_memory_activity_for ~keeper k with
    | Observed.Value { data = act; _ } as obs ->
        begin
          let stale = Observed.is_stale obs in
          let y = ref rect.y in
          let bottom = Rect.bottom rect in
          let events = Knowledge_store.filtered_memory_activity_events ~keeper k in
          let filtering = not (String.equal (String.trim k.filter_query) "") in
          let show_journal_limit = act.journal_lines = act.limit && rect.h > 1 in
          if !y < bottom
             && (filtering || stale || act.undecodable_lines > 0 || show_journal_limit)
          then begin
            let stale_s =
              if stale then " " ^ Glyph.to_utf8 Glyph.Transport_stale else ""
            in
            let undec_s =
              if act.undecodable_lines > 0 then
                Printf.sprintf " · %s %d undecodable"
                  (Glyph.to_utf8 Glyph.Warning_triangle)
                  act.undecodable_lines
              else ""
            in
            let hdr =
              Printf.sprintf "%d %s · %d/%d %s%s%s"
                (List.length events)
                (say lang ~ko:"변천 이벤트" ~en:"events")
                act.journal_lines act.limit
                (say lang ~ko:"저널 줄" ~en:"journal lines")
                undec_s stale_s
            in
            ignore
              (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                 ~style:(Typography.structure ~bg theme)
                 hdr);
            incr y
          end;
          if events = [] then begin
            if !y < bottom then
              let empty_msg =
                match act.notes with
                | first :: _ -> first
                | [] ->
                    if String.equal (String.trim k.filter_query) "" then
                      say lang ~ko:"기록된 기억 변천 이벤트가 없습니다."
                        ~en:"No memory evolution events recorded yet."
                    else
                      say lang ~ko:"필터에 일치하는 변천 이벤트가 없습니다."
                        ~en:"No evolution events match filter."
              in
              ignore
                (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                   ~style:(Typography.whisper ~bg theme)
                   empty_msg)
          end
          else begin
            if bottom - !y >= 12 && rect.w >= 32 then begin
              let breakdown_h = Int.min 3 (bottom - !y - 8) in
              let breakdown_rect =
                Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:breakdown_h
              in
              let used_breakdown =
                Memory_charts.draw_merge_breakdown grid ~rect:breakdown_rect
                  ~theme ~caps:default_caps ~lang ~bg
                  (Memory_diagram.merge_counts_of_activity act)
              in
              y := !y + used_breakdown;
              let vel_h =
                Memory_flow.merge_velocity_height_for ~avail_w:rect.w
                  ~avail_h:(bottom - !y)
              in
              if vel_h > 0 then begin
                let vel_input = Memory_diagram.merge_velocity_of_activity act in
                if List.length vel_input.ticks >= 2 then begin
                  let vel_rect = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:vel_h in
                  let used_vel =
                    Memory_flow.draw_merge_velocity grid ~rect:vel_rect ~theme
                      ~caps:default_caps ~lang ~now_unix vel_input
                  in
                  y := !y + used_vel
                end
              end
            end;
            let avail_rows = Int.max 1 (bottom - !y) in
            let rows_per_entry = if avail_rows >= 8 then 2 else 1 in
            let visible_entries = Int.max 1 (avail_rows / rows_per_entry) in
            let total = List.length events in
            let sel = Store_scroll.clamp_index total k.selected_activity_index in
            let start, _ =
              Table.compute_viewport ~total_rows:total
                ~viewport_rows:visible_entries ~scroll:k.activity_scroll_offset
                ~selected:(Some sel)
            in
            List.iteri
              (fun local_i (ev : Wire_knowledge.memory_activity_event) ->
                let abs_i = start + local_i in
                if !y < bottom then begin
                  let is_sel = Int.equal abs_i sel in
                  let row_bg =
                    if is_sel && focused then Color.of_rgb theme.selection_bg
                    else bg
                  in
                  let g, lbl, tone = activity_kind_spec ~lang ev.kind in
                  let row_h =
                    if rows_per_entry >= 2 && !y + 1 < bottom then 2 else 1
                  in
                  if is_sel && focused then
                    paint_selected_row ~grid ~clip:rect
                      ~row_rect:
                        (Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:row_h)
                      ~theme ~tone ()
                  else
                    Card.draw_left_rail ~bg:row_bg ~tone grid ~x:rect.x ~y:!y
                      ~h:row_h ~theme;
                  let tx = rect.x + 2 in
                  let tw = Int.max 0 (rect.w - 2) in
                  let age_s = format_age ~now_unix ev.recorded_at_unix in
                  let counts_s =
                    Printf.sprintf "%d→%d" (List.length ev.before)
                      (List.length ev.after)
                  in
                  let meta_right = Printf.sprintf "%s · %s" counts_s age_s in
                  let mw = Grapheme.display_width meta_right in
                  let left_head =
                    Printf.sprintf "%s %s · r%d" g lbl ev.revision
                  in
                  let primary_preview =
                    let first_claim xs =
                      List.find_map
                        (fun (f : Wire_knowledge.memory_activity_fact) ->
                          match f.claim with
                          | Some c when not (String.equal (String.trim c) "") ->
                              Some (sanitize_single_line c)
                          | Some _ | None -> None)
                        xs
                    in
                    match first_claim ev.after with
                    | Some c -> c
                    | None -> (
                        match first_claim ev.before with
                        | Some c -> c
                        | None -> (
                            match ev.reason with
                            | Some r -> sanitize_single_line r
                            | None -> ev.identity))
                  in
                  if row_h >= 2 then begin
                    put_left_right ~grid ~clip:rect ~x:tx
                      ~right_x:(Rect.right rect) ~y:!y ~min_left:6
                      ~left_style:
                        (Typography.status ~bg:row_bg ~bold:true theme tone)
                      ~right_style:
                        (Typography.whisper ~bg:row_bg ~italic:false theme)
                      ~left:left_head ~right:meta_right ();
                    incr y;
                    let preview_txt =
                      match ev.reason with
                      | Some r when not (String.equal (String.trim r) "") ->
                          Printf.sprintf "%s  (%s)" primary_preview
                            (sanitize_single_line r)
                      | Some _ | None -> primary_preview
                    in
                    ignore
                      (put_clipped ~grid ~clip:rect ~x:tx ~y:!y ~max_w:tw
                         ~style:
                           (if is_sel && focused then
                              Typography.anchor ~bg:row_bg theme
                            else Typography.primary ~bg:row_bg theme)
                         preview_txt);
                    incr y
                  end
                  else begin
                    let show_right = mw > 0 && tw >= 6 + mw + 2 in
                    let left_budget =
                      if show_right then tw - mw - 2 else tw
                    in
                    let head_adv =
                      put_clipped ~grid ~clip:rect ~x:tx ~y:!y
                        ~max_w:left_budget
                        ~style:
                          (Typography.status ~bg:row_bg ~bold:true theme tone)
                        (left_head ^ "  ")
                    in
                    let rem_w = left_budget - head_adv in
                    if rem_w > 4 then
                      ignore
                        (put_clipped ~grid ~clip:rect ~x:(tx + head_adv) ~y:!y
                           ~max_w:rem_w
                           ~style:(Typography.primary ~bg:row_bg theme)
                           primary_preview);
                    if show_right then
                      ignore
                        (put_right ~grid ~clip:rect ~right_x:(Rect.right rect)
                           ~y:!y ~max_w:mw
                           ~style:
                             (Typography.whisper ~bg:row_bg ~italic:false theme)
                           meta_right);
                    incr y
                  end
                end)
              (Store_scroll.drop start events |> fun xs ->
               let rec take n acc = function
                 | _ when n <= 0 -> List.rev acc
                 | [] -> List.rev acc
                 | hd :: tl -> take (n - 1) (hd :: acc) tl
               in
               take visible_entries [] xs)
          end
        end
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        draw_observed_notice ~grid ~rect ~theme ~lang ~bg obs

(* --- Full Facts Explorer View --- *)

let render_facts_view ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~now_unix ~bg ~keeper ~(k : Knowledge_store.t) ~capture_state ~focused =
  if Rect.is_empty rect then ()
  else
    match Knowledge_store.keeper_memory_facts_for ~keeper k with
    | Observed.Value { data = mf; _ } as obs ->
        begin
          let stale = Observed.is_stale obs in
          let y = ref rect.y in
          let bottom = Rect.bottom rect in
          let captures = Observed.to_option capture_state in
          let scoped = Option.fold ~none:false ~some:(fun (page : Wire_keeper_context.prompt_capture_index) -> page.pci_entries <> []) captures
            && Memory_turns.measured_searches mf.search_history in
          let limit = Memory_turns.limit k.memory_turn_window in
          let sort = match k.memory_facts_sort with
            | Knowledge_store.Sort_recency -> say lang ~ko:"최근" ~en:"Recent"
            | Knowledge_store.Sort_retrieved -> say lang ~ko:"자주 찾음" ~en:"Most retrieved" in
          let scope = match captures with
            | Some page when String.equal page.pci_keeper keeper ->
                let retained = Int.min limit (List.length page.pci_entries) in
                Printf.sprintf (match lang with Say.Lang_ko -> "최근 %d턴 · 캡처 %d개" | Say.Lang_en -> "Last %d turns · %d captures") limit retained
            | Some _ | None ->
                Printf.sprintf (match lang with Say.Lang_ko -> "최근 %d턴" | Say.Lang_en -> "Last %d turns") limit in
          let notice text =
            if !y < bottom then begin
              ignore (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                ~style:(Typography.structure ~bg theme) text);
              incr y
            end in
          notice (sort ^ " [s] · " ^ scope ^ " [w] · " ^ say lang ~ko:"[Enter] 원문 · [.] 관계" ~en:"[Enter] Read · [.] Relations"
                  ^ (if stale then " " ^ Glyph.to_utf8 Glyph.Transport_stale else ""));
          (match mf.ordinary with Wire_knowledge.Memory_store_read_error e -> notice e
           | Memory_store_absent | Memory_store_present _ -> ());
          (match mf.source_bound with Wire_knowledge.Memory_store_read_error e -> notice e
           | Memory_store_absent | Memory_store_present _ -> ());
          (match captures with
           | Some page ->
               let entries = List.take limit page.pci_entries in
               let missing = List.exists (fun (e : Wire_keeper_context.prompt_index_entry) ->
                 Option.is_none e.pie_ordinary_memory_ids) entries in
               if missing || page.pci_skipped_rows > 0 then notice (say lang ~ko:"일부 턴의 기억 포함 기록이 없습니다." ~en:"Memory inclusion is unrecorded for some turns.")
               else if entries = [] then notice (say lang ~ko:"보존된 턴 캡처 없음" ~en:"No retained turn captures.")
           | None ->
               (match capture_state with
                | Observed.Failed {reason; _} -> notice reason
                | Observed.Loading _ -> notice (say lang ~ko:"턴 캡처 읽는 중…" ~en:"Reading captured turns…")
                | Observed.Absent | Observed.Unreported | Observed.Value _ ->
                    notice (say lang ~ko:"턴 캡처 미확인" ~en:"Turn captures unavailable.")));
          (match mf.search_history with
           | Some Wire_knowledge.Search_partial -> notice (say lang ~ko:"조회 이력 일부만 확인됨" ~en:"Partial search history")
           | Some (Search_absent | Search_unavailable) | None -> notice (say lang ~ko:"턴별 조회 이력 미확인. 누적 조회를 표시합니다." ~en:"Per-turn searches unavailable. Showing cumulative retrievals.")
           | Some Search_available -> ());
          (match mf.events_read_error with
          | Some err when !y < bottom ->
              ignore
                (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                   ~style:(Typography.status ~bg theme Theme.Status_attention)
                   (Glyph.to_utf8 Glyph.Warning_triangle ^ " events: " ^ err));
              incr y
          | Some _ | None -> ());
          let rows = Knowledge_store.filtered_memory_fact_rows ?captures ~keeper k in
          if rows = [] then begin
            if !y < bottom then
              let msg =
                if String.equal (String.trim k.filter_query) "" then
                  say lang ~ko:"저장된 기억 사실이 없습니다."
                    ~en:"No memory facts stored."
                else
                  say lang ~ko:"필터에 일치하는 기억 사실이 없습니다."
                    ~en:"No memory facts match filter."
              in
              ignore
                (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                   ~style:(Typography.whisper ~bg theme)
                   msg)
          end
          else begin
            let avail_rows = Int.max 1 (bottom - !y) in
            let rows_per_entry = if avail_rows >= 8 then 2 else 1 in
            let visible_entries = Int.max 1 (avail_rows / rows_per_entry) in
            let total = List.length rows in
            let sel = Store_scroll.clamp_index total k.selected_fact_index in
            let start, _ =
              Table.compute_viewport ~total_rows:total
                ~viewport_rows:visible_entries ~scroll:k.facts_scroll_offset
                ~selected:(Some sel)
            in
            List.iteri
              (fun local_i (row : Knowledge_store.memory_fact_row) ->
                let abs_i = start + local_i in
                if !y < bottom then begin
                  let is_sel = Int.equal abs_i sel in
                  let row_bg =
                    if is_sel && focused then Color.of_rgb theme.selection_bg
                    else bg
                  in
                  let tone, left_meta, right_meta, claim_txt =
                    match row with
                    | Knowledge_store.Fact_ordinary { fact; turns; _ } ->
                        let detail = match turns with
                          | (turn : Memory_turns.t) :: _ ->
                              let label = if turn.included && turn.searches > 0 then say lang ~ko:"입력·조회" ~en:"in input and search"
                                          else if turn.included then say lang ~ko:"입력에 포함" ~en:"in input"
                                          else say lang ~ko:"검색 결과" ~en:"search result" in
                              Printf.sprintf "#%d · %s" turn.number label
                          | [] -> say lang ~ko:"최근 관측 " ~en:"Observed " ^ format_age ~now_unix fact.last_seen_unix in
                        let count = if scoped then
                            Printf.sprintf (match lang with Say.Lang_ko -> "조회 %d회" | Say.Lang_en -> "%d searches")
                              (List.fold_left (fun n (turn : Memory_turns.t) -> n + turn.searches) 0 turns)
                          else if mf.events_unreadable_lines > 0 || Option.is_some mf.events_read_error then
                            retrieval_unavailable lang
                          else
                            let n = match fact.events.retrieval with
                              | Wire_knowledge.Never_retrieved -> 0 | Retrieved { count; _ } -> count in
                            Printf.sprintf (match lang with Say.Lang_ko -> "누적 조회 %d회" | Say.Lang_en -> "%d lifetime retrievals") n in
                        (Theme.Status_active, detail, count, sanitize_single_line fact.claim)
                    | Knowledge_store.Fact_source sf ->
                        let age_s = format_age ~now_unix sf.first_seen_unix in
                        ( Theme.Status_ai
                        , "[source] " ^ sf.path
                        , age_s
                        , sanitize_single_line sf.claim )
                    | Knowledge_store.Fact_source_invalidation inv ->
                        let age_s = format_age ~now_unix inv.invalidated_at_unix in
                        ( Theme.Status_attention
                        , "! [source-inv] "
                          ^ Wire_knowledge.source_invalidation_reason_to_string
                              inv.reason
                        , age_s
                        , inv.source_path )
                  in
                  let row_h =
                    if rows_per_entry >= 2 && !y + 1 < bottom then 2 else 1
                  in
                  if is_sel && focused then
                    paint_selected_row ~grid ~clip:rect
                      ~row_rect:
                        (Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:row_h)
                      ~theme ~tone ()
                  else
                    Card.draw_left_rail ~bg:row_bg ~tone grid ~x:rect.x ~y:!y
                      ~h:row_h ~theme;
                  let tx = rect.x + 2 in
                  let tw = Int.max 0 (rect.w - 2) in
                  ignore (put_clipped ~grid ~clip:rect ~x:tx ~y:!y ~max_w:tw
                    ~style:(if is_sel && focused then Typography.anchor ~bg:row_bg theme
                            else Typography.primary ~bg:row_bg theme) claim_txt);
                  incr y;
                  if row_h >= 2 then begin
                    put_left_right ~grid ~clip:rect ~x:tx ~right_x:(Rect.right rect) ~y:!y
                      ~left_style:(Typography.structure ~bg:row_bg theme)
                      ~right_style:(Typography.whisper ~bg:row_bg theme)
                      ~left:left_meta ~right:right_meta ();
                    incr y
                  end
                end)
              (Store_scroll.drop start rows |> fun xs ->
               let rec take n acc = function
                 | _ when n <= 0 -> List.rev acc
                 | [] -> List.rev acc
                 | hd :: tl -> take (n - 1) (hd :: acc) tl
               in
               take visible_entries [] xs)
          end
        end
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        draw_observed_notice ~grid ~rect ~theme ~lang ~bg obs

(* --- Word-Wrapped Temporal Memory Diff View (Keeper & World) --- *)

type diff_visual_row =
  | Diff_header_heat_age of {
      rail : Theme.status_token;
      style : Style.t;
      left_txt : string;
      heat_lbl : string;
      heat_tone : Theme.status_token;
      age : string;
      selected : bool;
    }
  | Diff_header_right of {
      rail : Theme.status_token;
      style : Style.t;
      left_txt : string;
      right_txt : string;
      right_style : Style.t;
      selected : bool;
    }
  | Diff_plain of {
      rail : Theme.status_token;
      style : Style.t;
      text : string;
      selected : bool;
    }

let build_diff_visual_rows ~theme ~bg ~lang ~now_unix ~wrap_w ~selected_idx
    (items : Knowledge_store.memory_diff_item list) : diff_visual_row list =
  let acc = ref [] in
  let push r = acc := r :: !acc in
  let push_wrapped ~rail ~style ~selected ~prefix text =
    let avail = Int.max 8 (wrap_w - Grapheme.display_width prefix) in
    let wrapped = wrap_lines ~max_width:avail text in
    let indent = String.make (Grapheme.display_width prefix) ' ' in
    List.iteri
      (fun i ln ->
        let p = if i = 0 then prefix else indent in
        push (Diff_plain { rail; style; text = p ^ ln; selected }))
      wrapped
  in
  List.iteri
    (fun idx item ->
      let selected = Int.equal idx selected_idx in
      match item with
      | Knowledge_store.Keeper_added f ->
          let heat_lbl, heat_tone = retrieval_badge ~lang f.retrieval in
          let age = format_age ~now_unix f.first_seen_unix in
          let left_txt = Printf.sprintf "+ [%s] %s" f.category f.origin in
          push
            (Diff_header_heat_age
               {
                 rail = Theme.Status_ok;
                 style = Typography.status ~bg ~bold:true theme Theme.Status_ok;
                 left_txt;
                 heat_lbl;
                 heat_tone;
                 age;
                 selected;
               });
          push_wrapped ~rail:Theme.Status_ok
            ~style:(Typography.primary ~bg theme) ~selected ~prefix:"" f.text
      | Knowledge_store.Keeper_updated u ->
          let heat_lbl, heat_tone = retrieval_badge ~lang u.after.retrieval in
          let hdr =
            Printf.sprintf "~ [%s] %s %s" u.after.category
              (relation_label ~lang u.relation)
              (Knowledge_store.memory_change_time ~rev:u.at_rev ~at:u.at_unix)
          in
          push
            (Diff_header_right
               {
                 rail = Theme.Status_active;
                 style =
                   Typography.status ~bg ~bold:true theme Theme.Status_active;
                 left_txt = hdr;
                 right_txt = heat_lbl;
                 right_style = Typography.status ~bg theme heat_tone;
                 selected;
               });
          push_wrapped ~rail:Theme.Status_active
            ~style:(Typography.status ~bg theme Theme.Status_critical)
            ~selected ~prefix:"- " u.before.text;
          push_wrapped ~rail:Theme.Status_active
            ~style:(Typography.status ~bg theme Theme.Status_ok) ~selected
            ~prefix:"+ " u.after.text
      | Knowledge_store.Keeper_retracted r ->
          let why =
            match r.drop_reason with Some s -> " · " ^ s | None -> ""
          in
          let hdr =
            Printf.sprintf "- [%s] %s %s · %s%s" r.category
              (say lang ~ko:"대체/철회" ~en:"retracted")
              (Knowledge_store.memory_change_time ~rev:r.removed_at_rev ~at:r.at_unix) (Option.value ~default:"" r.removed_by) why
          in
          push
            (Diff_plain
               {
                 rail = Theme.Status_critical;
                 style = Typography.status ~bg theme Theme.Status_critical;
                 text = hdr;
                 selected;
               });
          push_wrapped ~rail:Theme.Status_critical
            ~style:(Typography.whisper ~bg theme) ~selected ~prefix:"- " r.text
      | Knowledge_store.Keeper_invalidated inv ->
          let prems = String.concat ", " inv.missing_premise_ids in
          let hdr =
            Printf.sprintf "! [invalidated] %s missing: %s" (Knowledge_store.memory_change_time ~rev:inv.at_rev ~at:inv.at_unix) prems
          in
          push
            (Diff_plain
               {
                 rail = Theme.Status_attention;
                 style = Typography.status ~bg theme Theme.Status_attention;
                 text = hdr;
                 selected;
               });
          push_wrapped ~rail:Theme.Status_attention
            ~style:(Typography.whisper ~bg theme) ~selected ~prefix:"- " inv.text
      | Knowledge_store.World_current c ->
          push_wrapped ~rail:Theme.Status_active ~style:(Typography.primary ~bg theme)
            ~selected ~prefix:"" c.claim
      | Knowledge_store.World_added e ->
          let ts =
            match String.index_opt e.recorded_at 'T' with
            | Some i when i + 9 <= String.length e.recorded_at ->
                let tail =
                  String.sub e.recorded_at (i + 1) (String.length e.recorded_at - i - 1)
                in
                String.sub tail 0 (Text_util.clamp_utf8_cursor tail 8)
            | Some _ | None -> e.recorded_at
          in
          let line =
            Printf.sprintf "+ #%d [%s] %s" e.seq (short_hash ~len:8 e.fact_id)
              e.summary
          in
          push
            (Diff_header_right
               {
                 rail = Theme.Status_ok;
                 style = Typography.status ~bg theme Theme.Status_ok;
                 left_txt = line;
                 right_txt = ts;
                 right_style = Typography.whisper ~bg theme;
                 selected;
               });
          Option.iter
            (push_wrapped ~rail:Theme.Status_ok
               ~style:(Typography.primary ~bg theme) ~selected ~prefix:"+ ")
            e.claim_text
      | Knowledge_store.World_updated u ->
          let ts =
            match String.index_opt u.recorded_at 'T' with
            | Some i when i + 9 <= String.length u.recorded_at ->
                let tail =
                  String.sub u.recorded_at (i + 1) (String.length u.recorded_at - i - 1)
                in
                String.sub tail 0 (Text_util.clamp_utf8_cursor tail 8)
            | Some _ | None -> u.recorded_at
          in
          let hdr =
            Printf.sprintf "~ #%d [%s] %s" u.seq (short_hash ~len:8 u.fact_id)
              u.summary
          in
          push
            (Diff_header_right
               {
                 rail = Theme.Status_active;
                 style =
                   Typography.status ~bg ~bold:true theme Theme.Status_active;
                 left_txt = hdr;
                 right_txt = ts;
                 right_style = Typography.whisper ~bg theme;
                 selected;
               });
          let fmt_kvs j =
            json_kv_summary j
            |> (fun xs ->
                 let rec take n acc = function
                   | _ when n <= 0 -> List.rev acc
                   | [] -> List.rev acc
                   | hd :: tl -> take (n - 1) (hd :: acc) tl
                 in
                 take 3 [] xs)
            |> List.map (fun (k, v) -> k ^ "=" ^ v)
            |> String.concat " · "
          in
          let b_s = Option.value ~default:(fmt_kvs u.before) u.before_text in
          if not (String.equal b_s "") then
            push_wrapped ~rail:Theme.Status_active
              ~style:(Typography.status ~bg theme Theme.Status_critical)
              ~selected ~prefix:"- " b_s;
          let a_s = Option.value ~default:(fmt_kvs u.after) u.claim_text in
          if not (String.equal a_s "") then
            push_wrapped ~rail:Theme.Status_active
              ~style:(Typography.status ~bg theme Theme.Status_ok) ~selected
              ~prefix:"+ " a_s
      | Knowledge_store.World_retracted r ->
          let ts =
            match String.index_opt r.recorded_at 'T' with
            | Some i when i + 9 <= String.length r.recorded_at ->
                let tail =
                  String.sub r.recorded_at (i + 1) (String.length r.recorded_at - i - 1)
                in
                String.sub tail 0 (Text_util.clamp_utf8_cursor tail 8)
            | Some _ | None -> r.recorded_at
          in
          let line =
            Printf.sprintf "- #%d [%s] %s" r.seq (short_hash ~len:8 r.fact_id)
              r.summary
          in
          push
            (Diff_header_right
               {
                 rail = Theme.Status_critical;
                 style = Typography.status ~bg theme Theme.Status_critical;
                 left_txt = line;
                 right_txt = ts;
                 right_style = Typography.whisper ~bg theme;
                 selected;
               });
          Option.iter
            (push_wrapped ~rail:Theme.Status_critical
               ~style:(Typography.whisper ~bg theme) ~selected ~prefix:"- ")
            r.claim_text)
    items;
  List.rev !acc

let diff_viewport_skip ~total_rows ~avail_h ~scroll ~selected_range =
  let vis_h = Int.max 1 avail_h in
  let max_skip = Int.max 0 (total_rows - vis_h) in
  let base_skip = Int.min max_skip (Int.max 0 scroll) in
  match selected_range with
  | None -> base_skip
  | Some (sel_start, sel_end) ->
      let target_end = Int.min sel_end (sel_start + vis_h - 1) in
      let adjusted =
        if sel_start < base_skip then sel_start
        else if target_end >= base_skip + vis_h then target_end - vis_h + 1
        else base_skip
      in
      Int.min max_skip (Int.max 0 adjusted)

let diff_row_selected = function
  | Diff_header_heat_age { selected; _ }
  | Diff_header_right { selected; _ }
  | Diff_plain { selected; _ } ->
      selected

let selected_visual_range rows =
  let rec scan idx first last = function
    | [] -> (
        match first, last with
        | Some s, Some e -> Some (s, e)
        | (Some _ | None), (Some _ | None) -> None)
    | row :: rest ->
        if diff_row_selected row then
          let first' = match first with Some _ -> first | None -> Some idx in
          scan (idx + 1) first' (Some idx) rest
        else scan (idx + 1) first last rest
  in
  scan 0 None None rows

let draw_diff_rows ~grid ~content ~y ~bottom ~(theme : Theme.t) ~bg ~scroll
    ~focused rows =
  let avail_h = Int.max 1 (bottom - !y) in
  let selected_range = selected_visual_range rows in
  let skip =
    diff_viewport_skip ~total_rows:(List.length rows) ~avail_h ~scroll
      ~selected_range
  in
  let tx = content.Rect.x + 2 in
  let tw = Int.max 0 (content.Rect.w - 2) in
  List.iter
    (fun row ->
      if !y < bottom then begin
        let sel = focused && diff_row_selected row in
        let row_bg = if sel then Color.of_rgb theme.selection_bg else bg in
        if sel then
          Cell_grid.fill_rect ~clip:content grid
            ~rect:(Rect.make ~x:content.x ~y:!y ~w:content.w ~h:1)
            ~style:(Style.make ~bg:row_bg ())
            ();
        (match row with
        | Diff_header_heat_age
            { rail; style; left_txt; heat_lbl; heat_tone; age; _ } ->
            Card.draw_left_rail ~bg:row_bg ~tone:rail grid ~x:content.x ~y:!y
              ~h:1 ~theme;
            let hw = Grapheme.display_width heat_lbl in
            let aw = Grapheme.display_width age in
            let st = { style with bg = row_bg } in
            if tw >= 6 + hw + aw + 4 then begin
              ignore
                (put_clipped ~grid ~clip:content ~x:tx ~y:!y
                   ~max_w:(tw - hw - aw - 4) ~style:st left_txt);
              ignore
                (put_right ~grid ~clip:content
                   ~right_x:(Rect.right content - aw - 2) ~y:!y ~max_w:hw
                   ~style:(Typography.status ~bg:row_bg theme heat_tone)
                   heat_lbl);
              ignore
                (put_right ~grid ~clip:content ~right_x:(Rect.right content)
                   ~y:!y ~max_w:aw ~style:(Typography.whisper ~bg:row_bg theme)
                   age)
            end
            else
              put_left_right ~grid ~clip:content ~x:tx
                ~right_x:(Rect.right content) ~y:!y ~min_left:6 ~left_style:st
                ~right_style:(Typography.whisper ~bg:row_bg theme)
                ~left:left_txt ~right:age ()
        | Diff_header_right { rail; style; left_txt; right_txt; right_style; _ }
          ->
            Card.draw_left_rail ~bg:row_bg ~tone:rail grid ~x:content.x ~y:!y
              ~h:1 ~theme;
            put_left_right ~grid ~clip:content ~x:tx
              ~right_x:(Rect.right content) ~y:!y ~min_left:6
              ~left_style:{ style with bg = row_bg }
              ~right_style:{ right_style with bg = row_bg } ~left:left_txt
              ~right:right_txt ()
        | Diff_plain { rail; style; text; _ } ->
            Card.draw_left_rail ~bg:row_bg ~tone:rail grid ~x:content.x ~y:!y
              ~h:1 ~theme;
            ignore
              (put_clipped ~grid ~clip:content ~x:tx ~y:!y ~max_w:tw
                 ~style:{ style with bg = row_bg } text));
        incr y
      end)
    (Store_scroll.drop skip rows)

let render_keeper_diff_view ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~now_unix ~bg ~keeper ~(k : Knowledge_store.t) ~focused
    ~diff_scroll =
  if Rect.is_empty rect then ()
  else
    match
      Knowledge_store.memory_diff_for ~keeper:(Some keeper)
        ~window:k.memory_diff_window k
    with
    | Observed.Value { data = diff; _ } -> (
        match diff.scope, diff.body with
        | Wire_knowledge.Scope_keeper kp, Wire_knowledge.Keeper_diff { counts; _ }
          when String.equal kp keeper ->
            let y = ref rect.y in
            let bottom = Rect.bottom rect in
            let win_str =
              match k.memory_diff_window with
              | Knowledge_store.Window_24h -> "24h"
              | Knowledge_store.Window_7d -> "7d"
              | Knowledge_store.Window_30d -> "30d"
              | Knowledge_store.Window_revs { from_rev; to_rev } ->
                  Printf.sprintf "rev %d→%d" from_rev to_rev
            in
            let rev_range =
              match diff.range.from_rev, diff.range.to_rev with
              | Some a, Some b -> Printf.sprintf "rev %d → %d" a b
              | Some a, None -> Printf.sprintf "rev %d+" a
              | None, Some b -> Printf.sprintf "..rev %d" b
              | None, None -> win_str
            in
            if !y < bottom then begin
              let summary =
                Printf.sprintf "%s · %d %s · +%d ~%d -%d !%d"
                  rev_range counts.total_facts_now
                  (say lang ~ko:"사실" ~en:"facts")
                  counts.added counts.updated counts.retracted counts.invalidated
              in
              let summary =
                match diff.retrieval_heat with
                | Some h ->
                    Printf.sprintf "%s · HOT:%d WARM:%d COLD:%d 0x:%d"
                      summary h.hot h.warm h.cold h.never_retrieved
                | None -> summary
              in
              ignore
                (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                   ~style:(Typography.structure ~bg ~bold:true theme)
                   summary);
              incr y
            end;
            if Option.is_none diff.retrieval_heat && !y < bottom then begin
              ignore
                (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                   ~style:(Typography.status ~bg theme Theme.Status_attention)
                   (retrieval_unavailable lang));
              incr y
            end;
            (match counts.history_coverage with
             | Some (Partial_history coverage) when !y < bottom ->
               let ranges = coverage.missing_sequences
                 |> List.map (fun (first, last) -> Printf.sprintf "%d–%d" first last) |> String.concat ", " in
               let limit_name = function
                 | Wire_knowledge.Live_rows -> say lang ~ko:"live 행" ~en:"live rows"
                 | Live_bytes -> say lang ~ko:"live 바이트" ~en:"live bytes"
                 | Archive_rows -> say lang ~ko:"보관 행" ~en:"archive rows"
                 | Archive_bytes -> say lang ~ko:"보관 바이트" ~en:"archive bytes"
                 | Result_rows -> say lang ~ko:"응답 행" ~en:"result rows"
                 | Result_bytes -> say lang ~ko:"응답 바이트" ~en:"result bytes" in
               let details = List.filter_map Fun.id
                 [ (match coverage.folded_detail with
                    | Some f when coverage.retention_applies ->
                      Some (Printf.sprintf "%s %d" (say lang ~ko:"상세 이력 요약 경계 seq" ~en:"detail folded through seq") f.through_seq)
                    | Some _ | None -> None)
                 ; (match coverage.limit_causes with [] -> None | causes ->
                      Some (String.concat ", " (List.map limit_name causes) ^ " " ^ say lang ~ko:"한도 도달" ~en:"limit reached"))
                 ; (if coverage.limit_causes = [] && coverage.input_limited then Some (say lang ~ko:"조회 한도 도달" ~en:"read limit reached") else None)
                 ; (if coverage.limit_causes = [] && coverage.output_limited then Some (say lang ~ko:"표시 한도 도달" ~en:"result limit reached") else None)
                 ; (if coverage.conflicting_sequences > 0 then Some (Printf.sprintf "%s %d" (say lang ~ko:"충돌" ~en:"conflicting sequences") coverage.conflicting_sequences) else None)
                 ; (if ranges <> "" then Some ("seq " ^ ranges) else None)
                 ; (if coverage.unreadable_lines > 0 then Some (Printf.sprintf "%s %d" (say lang ~ko:"판독 불가" ~en:"unreadable") coverage.unreadable_lines) else None)
                 ; (if coverage.unsequenced_in_window + coverage.unplaced_in_revision_range > 0 then
                      Some (Printf.sprintf "%s %d" (say lang ~ko:"revision 미상" ~en:"revision unknown")
                        (coverage.unsequenced_in_window + coverage.unplaced_in_revision_range)) else None)
                 ; (if coverage.unresolved_successors > 0 then
                      Some (Printf.sprintf "%s %d" (say lang ~ko:"후속 본문 미확인" ~en:"missing successor bodies") coverage.unresolved_successors) else None)
                 ; (if coverage.snapshot_ahead then Some (say lang ~ko:"스냅샷이 더 최신" ~en:"snapshot ahead") else None)
                 ; (if coverage.snapshot_behind then Some (say lang ~ko:"스냅샷 반영 전" ~en:"snapshot behind") else None) ] in
               ignore (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                         ~style:(Typography.status ~bg theme Theme.Status_attention)
                         (String.concat " · " (say lang ~ko:"부분 이력" ~en:"Partial history" :: details)));
               incr y
             | Some (Partial_history _ | Complete_history | Complete_with_retention _) | None -> ());
            (match diff.retrieval_heat with
            | None -> ()
            | Some h when h.hot + h.warm + h.cold + h.never_retrieved > 0
                          && bottom - !y >= 4 ->
              let bar_r = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:2 in
              let segments =
                [
                  (Say.literal "HOT", float_of_int h.hot, Theme.Status_attention);
                  (Say.literal "WARM", float_of_int h.warm, Theme.Status_active);
                  (Say.literal "COLD", float_of_int h.cold, Theme.Status_historical);
                  (Say.literal "0x", float_of_int h.never_retrieved, Theme.Status_historical);
                ]
                |> List.filter (fun (_, v, _) -> v > 0.0)
              in
              ignore
                (Chart.draw grid ~rect:bar_r ~theme ~caps:default_caps ~lang
                   ~show_title:false
                   {
                     Chart.Spec.title = Say.make ~ko:"기억 계층" ~en:"Heat";
                     hotkey_hint = None;
                     kind =
                       Chart.Spec.Stacked_bar
                         {
                           segments;
                           total_label =
                             Say.literal (Printf.sprintf "%d hits" h.total_events);
                           unit = Format_val.Count;
                         };
                   });
              y := !y + 2;
              if !y < bottom then begin
                Card.draw_hairline ~pad_x:0 ~bg grid ~rect ~y:!y ~theme;
                incr y
              end
            | Some _ -> ());
            (* Observed Memory Flow Braille chart (Flow ▲/▼ or [M] Net Total) *)
            let flow_h = Memory_flow.chart_height_for ~avail_h:(bottom - !y) in
            if flow_h > 0 then begin
              let flow_r = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:flow_h in
              let flow_inp =
                Knowledge_store.memory_flow_input_of_diff diff
                  k.memory_diff_window
              in
              Memory_flow.draw grid ~rect:flow_r ~theme ~caps:default_caps ~lang
                ~now_unix ~mode:k.memory_flow_mode flow_inp;
              y := !y + flow_h;
              if !y < bottom then begin
                Card.draw_hairline ~pad_x:0 ~bg grid ~rect ~y:!y ~theme;
                incr y
              end
            end;
            let items =
              Knowledge_store.filtered_memory_diff_items_for
                ~keeper_opt:(Some keeper) k
            in
            if items = [] then begin
              if !y < bottom then
                ignore
                  (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                     ~style:(Typography.whisper ~bg theme)
                     (say lang ~ko:"선택한 기간 내 기억 변경 사항이 없습니다."
                        ~en:"No memory changes recorded in this window."))
            end
            else
              let sel_idx =
                Store_scroll.clamp_index (List.length items) k.selected_diff_index
              in
              let rows =
                build_diff_visual_rows ~theme ~bg ~lang ~now_unix
                  ~wrap_w:(Int.max 10 (rect.w - 2)) ~selected_idx:sel_idx items
              in
              draw_diff_rows ~grid ~content:rect ~y ~bottom ~theme ~bg
                ~scroll:diff_scroll ~focused rows
        | ( (Wire_knowledge.Scope_keeper _ | Wire_knowledge.Scope_world)
          , (Wire_knowledge.Keeper_diff _ | Wire_knowledge.World_diff _) ) ->
            let msg =
              say lang
                ~ko:
                  (Printf.sprintf
                     "%s 기억 Diff 불러오기 대기 중 · [r] 키로 새로고침" keeper)
                ~en:
                  (Printf.sprintf
                     "Awaiting scoped memory diff for %s · press [r] to refresh"
                     keeper)
            in
            ignore
              (put_clipped ~grid ~clip:rect ~x:rect.x ~y:rect.y ~max_w:rect.w
                 ~style:(Typography.whisper ~bg theme)
                 (Glyph.to_utf8 Glyph.Transport_reconnecting ^ " " ^ msg)))
    | ( Observed.Loading _
      | Observed.Absent
      | Observed.Unreported
      | Observed.Failed _ ) as obs ->
        draw_observed_notice ~grid ~rect ~theme ~lang ~bg obs

(* --- Public Entrypoints --- *)

let render_keeper_memory ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp:_ ~(model : Model.t) ~keeper ~focused ~diff_scroll =
  if Rect.is_empty rect then ()
  else
    let lang = model.lang in
    let now_unix = model.freshness.last_wall_unix in
    let k = model.knowledge in
    let bg = Color.of_rgb theme.surface_1 in
    match k.memory_diagram with
    | Some diagram
      when Knowledge_store.memory_diagram_matches_scope
             ~keeper_opt:(Some keeper) diagram ->
        render_memory_diagram ~grid ~rect ~theme ~lang
          ~now:model.freshness.last_mono ~diagram
    | Some _ | None -> (
        match k.memory_reading with
        | Some entry
          when Knowledge_store.memory_reading_matches_scope
                 ~keeper_opt:(Some keeper) entry ->
            render_full_reading ~grid ~rect ~theme ~lang ~now_unix ~entry
              ~scroll:k.memory_reading_scroll
        | Some _ | None ->
            let bar_rect, body_rect = Rect.split_v rect ~top_h:1 in
            draw_mode_pills ~grid ~rect:bar_rect ~theme ~lang ~bg ~k ~keeper;
            if not (Rect.is_empty body_rect) then begin
              let notice_rows =
                (* Reserve a header, a possible coverage line, and one record. *)
                if body_rect.h > 3 then
                  draw_keeper_memory_notice ~grid ~rect:body_rect ~theme ~lang
                    ~bg ~keeper k
                else 0
              in
              let _, list_rect = Rect.split_v body_rect ~top_h:notice_rows in
              match k.memory_view_mode with
              | Knowledge_store.View_evolution ->
                  render_evolution_view ~grid ~rect:list_rect ~theme ~lang
                    ~now_unix ~bg ~keeper ~k ~focused
              | Knowledge_store.View_facts ->
                  render_facts_view ~grid ~rect:list_rect ~theme ~lang ~now_unix
                    ~bg ~keeper ~k ~capture_state:(Model.memory_prompt_captures ~keeper model) ~focused
              | Knowledge_store.View_diff ->
                  render_keeper_diff_view ~grid ~rect:list_rect ~theme ~lang
                    ~now_unix ~bg ~keeper ~k ~focused ~diff_scroll
            end)

let draw_world_stories ~grid ~(rect : Rect.t) ~theme ~lang ~bg ~(k : Knowledge_store.t) ~focused =
  let y = ref rect.y in
  let bottom = Rect.bottom rect in
  let notice text =
    if !y < bottom then begin
      ignore (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
        ~style:(Typography.structure ~bg theme) text);
      incr y
    end in
  let order = match k.world_order with
    | Knowledge_store.World_recent -> say lang ~ko:"최근 변화" ~en:"Latest changes"
    | World_changes -> say lang ~ko:"자주 바뀐 기억" ~en:"Frequently changed"
    | World_contributors -> say lang ~ko:"현재 참여 키퍼순" ~en:"Most current participants" in
  notice (order ^ " [s] · [Enter] " ^ say lang ~ko:"기록 · [.] 관계" ~en:"Record · [.] Relations");
  let coverage = function
    | Observed.Failed {reason; _} -> notice reason
    | Observed.Loading _ -> notice (say lang ~ko:"기록을 읽는 중…" ~en:"Reading records…")
    | Observed.Absent | Observed.Unreported -> notice (say lang ~ko:"기록 미확인" ~en:"Records unavailable")
    | Observed.Value {freshness = Observed.Stale; _} -> notice (say lang ~ko:"마지막 조회 표시 중" ~en:"Showing last read")
    | Observed.Value {freshness = Observed.Fresh; _} -> () in
  coverage k.world_memory;
  let diff = Knowledge_store.memory_diff_for ~keeper:None ~window:k.memory_diff_window k in
  coverage diff;
  (match Option.map (fun (d : Wire_knowledge.memory_diff) -> d.body) (Observed.to_option diff) with
   | Some (Wire_knowledge.World_diff {history = Some h; _})
     when h.missing_evidence > 0 || Option.fold ~none:false ~some:(fun rev -> rev > 1) h.retained_from_seq ->
       notice (say lang ~ko:"보존된 변경 기록 기준" ~en:"Retained change records")
   | Some (Wire_knowledge.World_diff {history = Some _ | None; _} | Wire_knowledge.Keeper_diff _)
   | None -> ());
  let stories = Knowledge_store.world_stories k in
  if stories = [] then
    notice (match k.world_order with
      | Knowledge_store.World_changes ->
          say lang ~ko:"조회한 기록에 수정·지지 변화·철회가 없습니다." ~en:"No revisions, support changes or retractions in the records read."
      | World_recent | World_contributors ->
          say lang ~ko:"표시할 공유 기억이 없습니다." ~en:"No shared memories to display.")
  else
    let avail = bottom - !y in
    let row_h = if avail >= 4 then 2 else 1 in
    let count = Int.max 0 (avail / row_h) in
    let total = List.length stories in
    let sel = Store_scroll.clamp_index total k.selected_diff_index in
    let start, _ = Table.compute_viewport ~total_rows:total ~viewport_rows:(Int.max 1 count)
        ~scroll:k.diff_scroll_offset ~selected:(Some sel) in
    List.drop start stories |> List.take count |> List.iteri (fun i (story : Knowledge_store.world_story) ->
      let chosen = sel = start + i && focused in
      let row_bg = if chosen then theme.Theme.selection_bg else theme.surface_1 in
      let br = Color.of_rgb row_bg in
      if chosen then paint_selected_row ~grid ~clip:rect
        ~row_rect:(Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:row_h) ~theme ();
      let kind = Knowledge_store.world_change_label ~lang story.latest in
      ignore (put_clipped ~grid ~clip:rect ~x:(rect.x + 2) ~y:!y ~max_w:(rect.w - 2)
        ~style:(if chosen then Typography.anchor ~bg:br theme else Typography.primary ~bg:br theme)
        (sanitize_single_line (kind ^ " · " ^ story.claim)));
      incr y;
      if row_h = 2 then begin
        let participants = match story.current_claim with
          | Some c ->
              let names = c.supporting_keepers in
              [Printf.sprintf (match lang with Say.Lang_ko -> "현재 참여 %d명" | Say.Lang_en -> "%d current participants")
                (List.length names) ^ (if names = [] then "" else " " ^ String.concat ", " names)]
          | None -> [] in
        let changes = if story.changes = 0 then [] else
          [Printf.sprintf (match lang with Say.Lang_ko -> "기간 내 변화 %d건" | Say.Lang_en -> "%d changes in period") story.changes] in
        let authors = if Knowledge_store.String_set.is_empty story.authors then [] else
          [say lang ~ko:"기록 작성 " ~en:"Recorded by " ^ String.concat ", " (Knowledge_store.String_set.elements story.authors)] in
        let meta = String.concat " · " (participants @ changes @ authors @ Option.to_list story.recorded_at) in
        ignore (put_clipped ~grid ~clip:rect ~x:(rect.x + 2) ~y:!y ~max_w:(rect.w - 2)
          ~style:(Typography.structure ~bg:br theme) (sanitize_single_line meta));
        incr y
      end)

let render_world_diff_body ~grid ~(rect : Rect.t) ~(theme : Theme.t)
    ~(lang : Say.lang) ~now ~now_unix ~(k : Knowledge_store.t) ~focused ~diff_scroll
    =
  if Rect.is_empty rect then ()
  else
    let bg = Color.of_rgb theme.surface_1 in
    match k.memory_diagram with
    | Some diagram
      when Knowledge_store.memory_diagram_matches_scope ~keeper_opt:None diagram
      ->
        render_memory_diagram ~grid ~rect ~theme ~lang ~now ~diagram
    | Some _ | None -> (
    match k.memory_reading with
    | Some entry
      when Knowledge_store.memory_reading_matches_scope ~keeper_opt:None entry
      ->
        render_full_reading ~grid ~rect ~theme ~lang ~now_unix ~entry
          ~scroll:k.memory_reading_scroll
    | Some _ | None when Option.is_none k.world_chart ->
        draw_world_stories ~grid ~rect ~theme ~lang ~bg ~k ~focused
    | Some _ | None -> (
        match
          Knowledge_store.memory_diff_for ~keeper:None
            ~window:k.memory_diff_window k
        with
        | Observed.Value { data = diff; _ } -> (
            match diff.scope, diff.body with
            | ( Wire_knowledge.Scope_world
              , Wire_knowledge.World_diff { counts; history; _ } ) ->
                let y = ref rect.y in
                let bottom = Rect.bottom rect in
                let win_str =
                  match k.memory_diff_window with
                  | Knowledge_store.Window_24h -> "24h"
                  | Knowledge_store.Window_7d -> "7d"
                  | Knowledge_store.Window_30d -> "30d"
                  | Knowledge_store.Window_revs { from_rev; to_rev } ->
                      Printf.sprintf "rev %d→%d" from_rev to_rev
                in
                if !y < bottom then begin
                  let rev_range =
                    match diff.range.from_rev, diff.range.to_rev with
                    | Some a, Some b -> Printf.sprintf "rev %d → %d" a b
                    | Some a, None -> Printf.sprintf "rev %d+" a
                    | None, Some b -> Printf.sprintf "..rev %d" b
                    | None, None -> win_str
                  in
                  let line =
                    Printf.sprintf "%s · %d %s · +%d ~%d -%d" rev_range
                      counts.total_claims_now
                      (say lang ~ko:"주장" ~en:"claims")
                      counts.added counts.updated counts.retracted
                  in
                  ignore
                    (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                       ~style:(Typography.anchor ~bg theme)
                       line);
                  incr y
                end;
                (match history with
                | Some h when !y < bottom ->
                    let items =
                      [ h.edge_changes, say lang ~ko:"관계" ~en:"edge changes"
                      ; h.index_updates, say lang ~ko:"색인" ~en:"index updates"
                      ; h.digest_commits, say lang ~ko:"요약" ~en:"digest commits"
                      ; h.missing_evidence, say lang ~ko:"근거 없는 과거 기록" ~en:"older records without evidence"
                      ]
                      |> List.filter_map (fun (count, label) ->
                        if count = 0 then None else Some (Printf.sprintf "%d %s" count label))
                    in
                    let items =
                      match h.retained_from_seq with
                      | Some rev when rev > 1 ->
                          items
                          @ [ Printf.sprintf "%s %d"
                                (say lang ~ko:"첫 보존 리비전" ~en:"first retained revision")
                                rev ]
                      | Some _ | None -> items
                    in
                    if items <> [] then begin
                      ignore
                        (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                           ~style:(Typography.anchor ~bg theme) (String.concat " · " items));
                      incr y
                    end
                | Some _ | None -> ());
                (match diff.retrieval_heat with
                | Some h when !y + 1 < bottom ->
                  let bar_rect = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:2 in
                  let heat_spec : Chart.Spec.t =
                    {
                      title = Say.make ~ko:"기억 계층" ~en:"Memory Tiers";
                      hotkey_hint = None;
                      kind =
                        Chart.Spec.Stacked_bar
                          {
                            segments =
                              [
                                ( Say.literal "HOT"
                                , float_of_int h.hot
                                , Theme.Status_attention );
                                ( Say.literal "WARM"
                                , float_of_int h.warm
                                , Theme.Status_active );
                                (Say.literal "COLD", float_of_int h.cold, Theme.Status_historical);
                                (Say.literal "0x", float_of_int h.never_retrieved, Theme.Status_historical);
                              ];
                            total_label =
                              Say.literal
                                (Printf.sprintf "%d hits" h.total_events);
                            unit = Format_val.Count;
                          };
                    }
                  in
                  ignore
                    (Chart.draw grid ~rect:bar_rect ~theme ~caps:default_caps
                       ~lang ~show_title:false heat_spec);
                  y := !y + 2
                | None when !y < bottom ->
                    ignore
                      (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y ~max_w:rect.w
                         ~style:(Typography.status ~bg theme Theme.Status_attention)
                         (retrieval_unavailable lang));
                    incr y
                | Some _ | None -> ());
                (* Fleet-aggregated 24-bin Age Ladder when fleet health is loaded *)
                (match Observed.to_option k.keeper_memory_health with
                | Some fleet when bottom - !y >= 10 ->
                    let fleet_bins =
                      List.filter_map
                        (fun (r : Wire_knowledge.keeper_memory_health_row) ->
                          r.age_bins)
                        fleet.keepers
                      |> Memory_charts.aggregate_fleet_age_bins
                    in
                    (match fleet_bins with
                    | Some _ ->
                        let obs_tot =
                          List.fold_left
                            (fun acc
                                 (r : Wire_knowledge.keeper_memory_health_row)
                             -> acc + r.observed_facts)
                            0 fleet.keepers
                        in
                        let drv_tot =
                          List.fold_left
                            (fun acc
                                 (r : Wire_knowledge.keeper_memory_health_row)
                             -> acc + r.derived_facts)
                            0 fleet.keepers
                        in
                        let ladder_r =
                          Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:4
                        in
                        let used =
                          Memory_charts.draw_age_ladder grid ~rect:ladder_r
                            ~theme ~caps:default_caps ~lang ~bg
                            ~title:
                              (say lang ~ko:"함대 기억 연령 분포 (24-bin)"
                                 ~en:"Fleet Fact Age Ladder (24-bin)")
                            ~observed_derived:(obs_tot, drv_tot) fleet_bins
                        in
                        y := !y + used
                    | None -> ())
                | Some _ | None -> ());
                (* Observed Memory Flow Braille chart (Flow ▲/▼ or [M] Net Total) *)
                let flow_h =
                  Memory_flow.chart_height_for ~avail_h:(bottom - !y)
                in
                if flow_h > 0 then begin
                  let flow_r = Rect.make ~x:rect.x ~y:!y ~w:rect.w ~h:flow_h in
                  let flow_inp =
                    Knowledge_store.memory_flow_input_of_diff diff
                      k.memory_diff_window
                  in
                  Memory_flow.draw grid ~rect:flow_r ~theme ~caps:default_caps
                    ~lang ~now_unix ~mode:(Option.value ~default:Masc_tui_ui.Memory_flow.Flow_io k.world_chart) flow_inp;
                  y := !y + flow_h
                end;
                if !y < bottom then begin
                  Card.draw_hairline ~pad_x:0 ~bg grid ~rect ~y:!y ~theme;
                  incr y
                end;
                let items =
                  Knowledge_store.filtered_memory_diff_items_for
                    ~keeper_opt:None k
                in
                if items = [] then begin
                  if !y < bottom then
                    let q = String.trim k.filter_query in
                    let msg =
                      if String.equal q "" then
                        say lang ~ko:"이 기간 내 월드 메모리 변동 없음"
                          ~en:"No world memory changes in this window"
                      else
                        say lang ~ko:"필터에 일치하는 월드 메모리 변동 없음"
                          ~en:"No world memory changes match filter"
                    in
                    ignore
                      (put_clipped ~grid ~clip:rect ~x:rect.x ~y:!y
                         ~max_w:rect.w ~style:(Typography.whisper ~bg theme) msg)
                end
                else
                  let sel_idx =
                    Store_scroll.clamp_index (List.length items)
                      k.selected_diff_index
                  in
                  let rows =
                    build_diff_visual_rows ~theme ~bg ~lang ~now_unix
                      ~wrap_w:(Int.max 10 (rect.w - 2)) ~selected_idx:sel_idx
                      items
                  in
                  draw_diff_rows ~grid ~content:rect ~y ~bottom ~theme ~bg
                    ~scroll:diff_scroll ~focused rows
            | ( (Wire_knowledge.Scope_world | Wire_knowledge.Scope_keeper _)
              , (Wire_knowledge.World_diff _ | Wire_knowledge.Keeper_diff _) )
              ->
                let msg =
                  say lang
                    ~ko:"월드 메모리 Diff 불러오기 대기 중 · [r] 키로 새로고침"
                    ~en:"Awaiting world memory diff · press [r] to refresh"
                in
                ignore
                  (put_clipped ~grid ~clip:rect ~x:rect.x ~y:rect.y
                     ~max_w:rect.w ~style:(Typography.whisper ~bg theme)
                     (Glyph.to_utf8 Glyph.Transport_reconnecting ^ " " ^ msg)))
        | ( Observed.Loading _
          | Observed.Absent
          | Observed.Unreported
          | Observed.Failed _ ) as obs ->
            draw_observed_notice ~grid ~rect ~theme ~lang ~bg obs))
