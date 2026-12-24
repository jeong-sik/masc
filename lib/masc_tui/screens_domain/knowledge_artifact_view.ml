open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

(* --- 2b. Rich HTML & Markdown Artifacts Renderer (1st-class sub-tab + Dive) --- *)

let draw_rich_artifact_pane ~grid ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp
    ~lang ~(k : Knowledge_state.t) ~scroll ~show_published_fallback ~focused
    (art_opt : Wire_artifacts.artifact_entry option) =
  let detail_opt =
    match art_opt with
    | Some a -> Knowledge_documents_store.artifact_detail_for_entry a k
    | None -> None
  in
  let fmt_tok =
    match art_opt with
    | Some a -> (
        match Wire_artifacts.artifact_format_of_entry a with
        | `Html -> "HTML"
        | `Markdown -> "MD")
    | None -> "MD"
  in
  let mode_lbl =
    match k.artifact_view_mode with
    | `Document -> Say.resolve lang (Say.make ~ko:"문서" ~en:"Doc")
    | `Raw_source -> Say.resolve lang (Say.make ~ko:"원본" ~en:"Raw")
  in
  let sharing = Option.bind detail_opt (fun d -> d.sharing) in
  let badge =
    match art_opt with
    | None -> None
    | Some a ->
        let eff_rev =
          match detail_opt with
          | Some d -> d.artifact.revision
          | None -> a.revision
        in
        let revision =
          match detail_opt with
          | Some d when d.revisions <> [] ->
              Printf.sprintf "r%d/%d" eff_rev (List.length d.revisions)
          | Some _ | None -> Printf.sprintf "r%d" eff_rev
        in
        let chk_s =
          match Knowledge_documents_store.artifact_check_for ~id:a.id ~revision:eff_rev k with
          | Some c when c.checked -> Glyph.to_utf8 Glyph.Check_mark ^ " "
          | Some _ | None -> ""
        in
        let share_s =
          match sharing with
          | Some { shared = true; _ } ->
              " · " ^ Say.resolve lang (Say.make ~ko:"외부 공유 중" ~en:"Shared")
          | Some { shared = false; _ } | None -> ""
        in
        Some
          (H.make_badge ~tone:Theme.Status_active
             (Printf.sprintf "%s%s · %s · %s%s" chk_s fmt_tok revision
                mode_lbl share_s))
  in
  let is_html_artifact =
    match art_opt with
    | Some a -> Wire_artifacts.artifact_format_of_entry a = `Html
    | None -> false
  in
  let hotkey =
    if is_html_artifact then
      Say.resolve lang
        (Say.make ~ko:"[y] 복사 · [e] .html" ~en:"[y] Copy · [e] .html")
    else if show_published_fallback then
      Say.resolve lang
        (Say.make ~ko:"[v] 뷰 · [/] 검색" ~en:"[v] View · [/] Search")
    else
      Say.resolve lang
        (Say.make ~ko:"[v] 뷰 · [Enter/z] 확대" ~en:"[v] View · [Enter/z] Zoom")
  in
  let title =
    if show_published_fallback then
      Say.resolve lang
        (Say.make ~ko:"지식 > 아티팩트 뷰어" ~en:"Knowledge > Artifact Viewer")
    else Say.resolve lang (Say.make ~ko:"아티팩트 프리뷰" ~en:"Artifact Preview")
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?badge ~focused ~hotkey title)
  in
  if Rect.is_empty inner then ()
  else
    match art_opt with
    | None ->
        let content = H.pad_content ~bp inner in
        H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang k.artifacts
    | Some a ->
        let eff_art =
          match detail_opt with Some d -> d.artifact | None -> a
        in
        let pad_x = H.pad_x ~bp inner in
        let title_s =
          if String.trim eff_art.title <> "" then eff_art.title else eff_art.id
        in
        let fmt = Wire_artifacts.artifact_format_of_entry eff_art in
        let band_h = if inner.h >= 7 then 2 else 1 in
        let eff_rev = eff_art.revision in
        let check_opt =
          Knowledge_documents_store.artifact_check_for ~id:eff_art.id ~revision:eff_rev k
        in
        let check_label =
          match (check_opt, Observed.to_option k.artifact_checks) with
          | Some { checked = true; _ }, _ ->
              Some
                (Glyph.to_utf8 Glyph.Check_mark ^ " "
                 ^ Say.resolve lang (Say.make ~ko:"확인됨" ~en:"Checked"))
          | Some { checked = false; _ }, _ | None, Some _ ->
              Some
                (Glyph.to_utf8 Glyph.Live_idle ^ " "
                 ^ Say.resolve lang (Say.make ~ko:"미확인" ~en:"Unchecked"))
          | None, None -> None
        in
        let share_label =
          Option.map
            (fun (s : Wire_artifacts.artifact_sharing) ->
              Say.resolve lang
                (if s.shared then Say.make ~ko:"외부 공유 중" ~en:"Shared"
                 else Say.make ~ko:"비공개" ~en:"Private"))
            sharing
        in
        let sub_s =
          String.concat " · "
            ([ eff_art.id; eff_art.body.mime ]
             @ List.filter_map Fun.id [ check_label; share_label ])
        in
        Card.draw_section_band ~pad_x grid
          ~rect:(Rect.make ~x:inner.x ~y:inner.y ~w:inner.w ~h:band_h)
          ~theme ~left_title:title_s
          ~right_meta:
            (Format_val.format_value Format_val.Bytes
               (float_of_int eff_art.body.bytes))
          ?subtitle:(if band_h >= 2 then Some sub_s else None)
          ();
        let content =
          Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
            ~h:(Int.max 0 (inner.h - band_h))
          |> H.pad_content ~bp
        in
        if Rect.is_empty content then ()
        else
          let y = ref content.y and bot = Rect.bottom content in
          (* Compact metadata strip *)
          if !y < bot then begin
            let prod_s =
              if String.trim eff_art.author <> "" then eff_art.author else "—"
            in
            let meta_line =
              Printf.sprintf "SHA:%s · %s"
                (H.short_hash ~len:10 eff_art.body.sha256)
                prod_s
            in
            ignore
              (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                 ~max_w:content.w ~style:(H.whisper_style ~theme ()) meta_line);
            incr y
          end;
          let raw_body =
            match detail_opt with
            | Some d -> d.content
            | None -> ""
          in
          let is_json = Knowledge_documents_store.is_json_artifact eff_art in
          let json_pretty_lines =
            match (k.artifact_view_mode, fmt) with
            | `Document, `Markdown
              when is_json && not (String.equal (String.trim raw_body) "") ->
                Some
                  (Inspector_lines.artifact_json_wrapped_lines
                     ~width:(Int.max 1 content.w) raw_body)
            | `Document, (`Html | `Markdown) | `Raw_source, (`Html | `Markdown) ->
                None
          in
          let search_q = String.trim k.artifact_search_query in
          let active_match_line =
            if not (String.equal search_q "") && !y < bot then begin
              let matches =
                let q_lc = String.lowercase_ascii search_q in
                let collect_strings lines =
                  let rec collect i acc = function
                    | [] -> List.rev acc
                    | ln :: rest ->
                        let next =
                          if Text_util.contains_ci ~needle:q_lc ln then i :: acc
                          else acc
                        in
                        collect (i + 1) next rest
                  in
                  collect 0 [] lines
                in
                match (k.artifact_view_mode, fmt) with
                | `Document, `Html ->
                    Html_doc.search_match_lines ~theme ~width:content.w ~lang
                      ~query:search_q raw_body
                | `Document, `Markdown when is_json ->
                    collect_strings (Option.value ~default:[] json_pretty_lines)
                | `Document, `Markdown ->
                    let rendered =
                      Markdown.render_lines ~width:content.w ~theme raw_body
                    in
                    let line_texts =
                      List.map
                        (fun (ln : Markdown.rendered_line) ->
                          ln.spans
                          |> List.map (fun (s : Markdown.styled_span) -> s.text)
                          |> String.concat "")
                        rendered
                    in
                    collect_strings line_texts
                | `Raw_source, (`Html | `Markdown) ->
                    collect_strings (String.split_on_char '\n' raw_body)
              in
              let n_matches = List.length matches in
              let cur_idx =
                if n_matches = 0 then 0
                else Int.max 0 (Int.min (n_matches - 1) k.artifact_search_match_idx)
              in
              let banner =
                if n_matches = 0 then
                  Printf.sprintf "/%s · 0 matches" search_q
                else
                  Printf.sprintf "/%s · %d/%d ([n]/[N])" search_q (cur_idx + 1)
                    n_matches
              in
              ignore
                (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                   ~max_w:content.w
                   ~style:(H.status_style ~theme ~attrs:Attr.bold Theme.Status_attention)
                   banner);
              incr y;
              List.nth_opt matches cur_idx
            end
            else None
          in
          if !y < bot then begin
            H.draw_divider ~grid ~rect:content ~y:!y ~theme ();
            incr y
          end;
          let doc_r =
            Rect.make ~x:content.x ~y:!y ~w:content.w
              ~h:(Int.max 0 (bot - !y))
          in
          if not (Rect.is_empty doc_r) then begin
            let rev_lines : (Detail_text.line_tone * string) list =
              match detail_opt with
              | Some d when d.revisions <> [] ->
                  ( Detail_text.Line_section
                  , Say.resolve lang
                        (Say.make ~ko:"리비전 이력 (< / >)"
                           ~en:"Revision History (< / >)") )
                  :: List.map
                       (fun (r : Wire_artifacts.artifact_revision_summary) ->
                         let cur =
                           if Int.equal r.revision eff_art.revision then "● "
                           else "  "
                         in
                         ( Detail_text.Line_plain
                         , Printf.sprintf "%sr%d · %s · %s · %s" cur r.revision
                             r.title r.author (H.short_hash ~len:8 r.sha256) ))
                       d.revisions
              | Some _ | None ->
                  if not show_published_fallback then []
                  else (
                    match Observed.to_option k.artifacts with
                    | Some items when List.length items > 1 ->
                        ( Detail_text.Line_section
                        , Say.resolve lang
                              (Say.make ~ko:"발행 아티팩트 목록"
                                 ~en:"Published Artifacts") )
                        :: List.map
                             (fun (it : Wire_artifacts.artifact_entry) ->
                               let cur =
                                 if String.equal it.id a.id then "● " else "  "
                               in
                               ( Detail_text.Line_plain
                               , Printf.sprintf "%sr%d · %s · %s" cur
                                   it.revision
                                   (if String.trim it.title <> "" then it.title
                                    else it.id)
                                   (H.short_hash ~len:8 it.body.sha256) ))
                             items
                    | Some _ | None -> [])
            in
            let draw_trailing_revs ~body_total =
              if rev_lines <> [] then begin
                let start_in_doc = body_total - Int.max 0 scroll in
                let rev_skip = Int.max 0 (-start_in_doc) in
                let dy = ref (doc_r.y + Int.max 0 start_in_doc) in
                let bg = Color.of_rgb theme.surface_1 in
                let clear_style = H.secondary_style ~theme () in
                List.iter
                  (fun (tone, ln) ->
                    if !dy < Rect.bottom doc_r then begin
                      let row_rect =
                        Rect.make ~x:doc_r.x ~y:!dy ~w:doc_r.w ~h:1
                      in
                      Cell_grid.fill_rect ~clip:doc_r grid ~rect:row_rect
                        ~style:clear_style ();
                      (match tone with
                       | Detail_text.Line_section ->
                           Card.draw_hairline ~pad_x:0 ~bg ~label:ln grid
                             ~rect:doc_r ~y:!dy ~theme
                       | Detail_text.Line_accent ->
                           ignore
                             (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                                ~max_w:doc_r.w ~style:(H.accent_style ~theme ())
                                ln)
                       | Detail_text.Line_plain
                       | Detail_text.Line_selected
                       | Detail_text.Line_ok
                       | Detail_text.Line_warn
                       | Detail_text.Line_error ->
                           ignore
                             (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                                ~max_w:doc_r.w
                                ~style:(H.secondary_style ~theme ())
                                ln));
                      incr dy
                    end)
                  (List.drop rev_skip rev_lines)
              end
            in
            if String.equal (String.trim raw_body) "" then
              (match detail_opt with
              | Some _ ->
                  if rev_lines <> [] then draw_trailing_revs ~body_total:0
                  else
                    H.draw_empty_notice ~grid ~rect:doc_r ~theme
                      (Say.resolve lang
                         (Say.make ~ko:"(아티팩트 본문이 비어 있습니다)"
                            ~en:"(Empty artifact body)"))
              | None -> (
                  match Knowledge_documents_store.artifact_detail_failure_for_entry a k with
                  | Some reason ->
                      H.draw_empty_notice ~grid ~rect:doc_r ~theme
                        (Say.resolve lang
                           (Say.make
                              ~ko:(Printf.sprintf "본문 조회 실패: %s · [r] 재시도"
                                     reason)
                              ~en:(Printf.sprintf "Body fetch failed: %s · [r] retry"
                                     reason)))
                  | None -> (
                      match k.active_artifact_detail with
                      | Observed.Failed _ | Observed.Absent ->
                          H.draw_observed_placeholder ~grid ~rect:doc_r ~theme
                            ~lang k.active_artifact_detail
                      | Observed.Loading _ | Observed.Unreported
                      | Observed.Value _ ->
                          H.draw_empty_notice ~grid ~rect:doc_r ~theme
                            (Say.resolve lang
                               (Say.make ~ko:"아티팩트 본문을 불러오는 중..."
                                  ~en:"Loading artifact body...")))))
            else
              let body_total =
                match (k.artifact_view_mode, fmt) with
                | `Document, `Html ->
                    Html_doc.draw grid ~rect:doc_r ~theme ~lang
                      ~scroll:(Int.max 0 scroll)
                      ~clamp_scroll:(rev_lines = [])
                      ?search_query:
                        (if String.equal search_q "" then None
                         else Some search_q)
                      ?active_match_line
                      ~image_rows:Html_doc.default_workspace_image_rows
                      raw_body
                | `Document, `Markdown -> (
                    match json_pretty_lines with
                    | Some lines ->
                        let skip = Int.max 0 scroll in
                        let dy = ref doc_r.y in
                        List.iter
                          (fun ln ->
                            if !dy < Rect.bottom doc_r then begin
                              ignore
                                (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                                   ~max_w:doc_r.w ~style:(H.text_style ~theme ())
                                   ln);
                              incr dy
                            end)
                          (List.drop skip lines);
                        List.length lines
                    | None ->
                        Markdown.draw grid ~rect:doc_r ~theme ~osc8:true
                          ~scroll:(Int.max 0 scroll) raw_body)
                | `Raw_source, (`Html | `Markdown) ->
                    let lines = String.split_on_char '\n' raw_body in
                    let skip = Int.max 0 scroll in
                    let dy = ref doc_r.y in
                    List.iteri
                      (fun idx ln ->
                        if !dy < Rect.bottom doc_r then begin
                          let line_num = skip + idx + 1 in
                          let num_s = Printf.sprintf "%4d " line_num in
                          let nw = Grapheme.display_width num_s in
                          ignore
                            (H.put_clipped ~grid ~clip:doc_r ~x:doc_r.x ~y:!dy
                               ~max_w:nw ~style:(H.whisper_style ~theme ())
                               num_s);
                          ignore
                            (H.put_clipped ~grid ~clip:doc_r ~x:(doc_r.x + nw)
                               ~y:!dy ~max_w:(Int.max 0 (doc_r.w - nw))
                               ~style:(H.text_style ~theme ()) ln);
                          incr dy
                        end)
                      (List.drop skip lines);
                    List.length lines
              in
              draw_trailing_revs ~body_total:(body_total + 1)
          end

let render_artifacts ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let k = model.knowledge in
  let art_n =
    match Observed.to_option k.artifacts with Some xs -> List.length xs | None -> 0
  in
  let show_doc_tabs =
    Knowledge_documents_store.has_open_doc_tabs_for Nav.Knowledge_artifacts k
  in
  let bar_rect, tab_strip_rect, body_rect =
    if show_doc_tabs && rect.h >= Wiki_card_layout.doc_tab_strip_min_h then
      match
        Layout.split_v rect [ Layout.Fixed 1; Layout.Fixed 1; Layout.Flex 1 ]
      with
      | [ a; b; c ] -> (a, b, c)
      | _ -> (Rect.empty, Rect.empty, rect)
    else
      match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
      | [ a; b ] -> (a, Rect.empty, b)
      | _ -> (Rect.empty, Rect.empty, rect)
  in
  let mode_lbl =
    match k.artifact_view_mode with
    | `Document -> Say.resolve lang (Say.make ~ko:"[v] 문서 뷰" ~en:"[v] Doc View")
    | `Raw_source -> Say.resolve lang (Say.make ~ko:"[v] 원본 소스" ~en:"[v] Raw Source")
  in
  let pills =
    [
      {
        H.label =
          Printf.sprintf "%s (%d)"
            (Say.resolve lang (Say.make ~ko:"산출물" ~en:"Artifacts"))
            art_n;
        active = true;
        tone = Some Theme.Status_ok;
        glyph = Some Glyph.Tool_square;
      };
      {
        H.label = mode_lbl;
        active = false;
        tone = Some Theme.Status_active;
        glyph = None;
      };
    ]
  in
  let zoomed = Model.is_zoomed_active model in
  ignore
    (H.draw_pills ~grid ~rect:bar_rect ~theme
       ~right_hint:
         (Say.resolve lang
            (Say.make ~ko:"< / > 리비전 · [c] 확인 · [P] 공유 · [Y] URL"
               ~en:"< / > Rev · [c] Check · [P] Share · [Y] URL"))
       pills);
  Knowledge_doc_tabs_view.draw_doc_tab_strip ~grid ~rect:tab_strip_rect ~theme ~lang
    ~tab:Nav.Knowledge_artifacts k;
  let sel_art = Knowledge_documents_store.selected_artifact k in
  if zoomed then
    draw_rich_artifact_pane ~grid ~cache ~rect:body_rect ~theme ~bp ~lang ~k
      ~scroll:k.detail_scroll_offset ~show_published_fallback:true
      ~focused:(Pane_focus.body_has_focus model) sel_art
  else
    let left_rect, right_rect =
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.44
          model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.48 bp body_rect
    in
    let left_inner =
      Card.draw ~cache grid ~rect:left_rect ~theme
        (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
           ~hotkey:
             (Say.resolve lang
                (Say.make ~ko:"[c] 확인 · [P] 공유 · [M] 뷰어 · [Enter/z] 확대"
                   ~en:"[c] Check · [P] Share · [M] Viewer · [Enter/z] Zoom"))
           (Say.resolve lang
              (Say.make ~ko:"발행 아티팩트 / 보고서"
                 ~en:"Published Artifacts & Reports")))
    in
    if not (Rect.is_empty left_inner) then begin
      match k.artifacts with
      | Observed.Value _ ->
          let q = String.trim k.filter_query in
          let visible_items = Knowledge_documents_store.artifacts_filtered k in
          if visible_items = [] then
            H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp left_inner) ~theme
              (Say.resolve lang
                 (if String.equal q "" then
                    Say.make ~ko:"발행된 아티팩트가 없습니다"
                      ~en:"No published artifacts"
                  else
                    Say.make ~ko:"필터에 일치하는 아티팩트 없음"
                      ~en:"No artifacts match filter"))
          else
            let columns : Table.column list =
              [
                {
                  id = "chk";
                  header = Say.literal "✓";
                  priority = 0;
                  min_width = 2;
                  max_width = Some 3;
                  weight = 1;
                  align = Table.Center;
                };
                {
                  id = "name";
                  header = Say.make ~ko:"이름" ~en:"Name";
                  priority = 0;
                  min_width = 14;
                  max_width = None;
                  weight = 3;
                  align = Table.Left;
                };
                {
                  id = "fmt";
                  header = Say.make ~ko:"형식" ~en:"Fmt";
                  priority = 1;
                  min_width = 6;
                  max_width = Some 9;
                  weight = 1;
                  align = Table.Left;
                };
                {
                  id = "size";
                  header = Say.make ~ko:"크기" ~en:"Size";
                  priority = 2;
                  min_width = 7;
                  max_width = Some 10;
                  weight = 1;
                  align = Table.Right;
                };
                {
                  id = "producer";
                  header = Say.make ~ko:"생성자" ~en:"Producer";
                  priority = 3;
                  min_width = 10;
                  max_width = Some 16;
                  weight = 1;
                  align = Table.Left;
                };
              ]
            in
            let rows =
              List.map
                (fun (a : Wire_artifacts.artifact_entry) ->
                  let display =
                    if String.trim a.title <> "" then a.title else a.id
                  in
                  let prod =
                    if String.trim a.author <> "" then a.author
                    else Glyph.to_utf8 Glyph.Missing_absent
                  in
                  let checked =
                    match
                      Knowledge_documents_store.artifact_check_for ~id:a.id
                        ~revision:a.revision k
                    with
                    | Some c -> c.checked
                    | None -> false
                  in
                  let chk_cell =
                    if checked then
                      Table.text_cell ~fg:(Color.of_rgb theme.status_ok)
                        ~attrs:Attr.bold (Glyph.to_utf8 Glyph.Check_mark)
                    else
                      Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                        (Glyph.to_utf8 Glyph.Live_idle)
                  in
                  let fmt_s =
                    Printf.sprintf "%s r%d"
                      (match Wire_artifacts.artifact_format_of_entry a with
                       | `Html -> "HTML"
                       | `Markdown -> "MD")
                      a.revision
                  in
                  {
                    Table.id =
                      if not (String.equal a.id "") then a.id else a.body.sha256;
                    cells =
                      [
                        ("chk", chk_cell);
                        ("name", Table.text_cell display);
                        ( "fmt"
                        , Table.text_cell ~fg:(Color.of_rgb theme.text_secondary)
                            fmt_s );
                        ( "size"
                        , Table.text_cell
                            (Format_val.format_value Format_val.Bytes
                               (float_of_int a.body.bytes)) );
                        ("producer", Table.text_cell prod);
                      ];
                  })
                visible_items
            in
            let sel =
              Text_util.clamp_index (List.length visible_items) k.selected_index
            in
            ignore
              (Table.draw grid ~rect:left_inner ~theme ~caps:H.default_caps ~lang
                 ~col_gap:(Layout.table_col_gap bp) ~scroll:k.scroll_offset
                 ~selected:sel ~focused:(Pane_focus.pane_focused model 0) ~columns
                 rows)
      | ( Observed.Loading _
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ) as obs ->
          H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp left_inner)
            ~theme ~lang obs
    end;
    draw_rich_artifact_pane ~grid ~cache ~rect:right_rect ~theme ~bp ~lang ~k
      ~scroll:k.detail_scroll_offset ~show_published_fallback:false
      ~focused:(Pane_focus.pane_focused model 1) sel_art
