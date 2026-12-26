open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

(* --- 2b. Rich HTML & Markdown Artifacts Renderer (1st-class sub-tab + Dive) --- *)

(* [top] is the row of [rect] that the first one goes on. Negative when the
   first ones are scrolled away. *)
let draw_history ~grid ~(rect : Rect.t) ~(theme : Theme.t) ~top history =
  let first = Int.max 0 top in
  let draw_row y row =
    Cell_grid.fill_rect ~clip:rect grid
      ~rect:(Rect.make ~x:rect.x ~y ~w:rect.w ~h:1)
      ~style:(H.secondary_style ~theme ()) ();
    match row with
    | Artifact_body.Heading label ->
        Card.draw_hairline ~pad_x:0 ~bg:(Color.of_rgb theme.surface_1) ~label grid ~rect ~y
          ~theme
    | Artifact_body.Entry text ->
        ignore
          (H.put_clipped ~grid ~clip:rect ~x:rect.x ~y ~max_w:rect.w
             ~style:(H.secondary_style ~theme ()) text)
  in
  List.drop (first - top) history
  |> List.take (Int.max 0 (rect.h - first))
  |> List.iteri (fun offset row -> draw_row (rect.y + first + offset) row)

let draw_body ~grid ~(rect : Rect.t) ~theme ~scroll ?search rows history =
  let max_scroll = Int.max 0 (Artifact_body.total_rows rows history - rect.h) in
  let scroll = Store_scroll.clamp_scroll ~max_scroll scroll in
  Masc_tui_screens_core.Artifact_body_view.draw grid ~rect ~theme ~scroll ?search rows;
  let above_history = match rows with [] -> 0 | _ :: _ -> List.length rows + 1 in
  draw_history ~grid ~rect ~theme ~top:(above_history - scroll) history

let draw_absent_body ~grid ~rect ~theme ~lang (k : Knowledge_state.t) artifact =
  let notice text = H.draw_empty_notice ~grid ~rect ~theme (Say.resolve lang text) in
  let detail = Knowledge_documents_store.artifact_observation_for_entry artifact k in
  match detail with
  | Observed.Value _ ->
      notice (Say.make ~ko:"(산출물 본문이 비어 있습니다)" ~en:"(Empty artifact body)")
  | Observed.Failed { reason; _ } ->
      notice
        (Say.make
           ~ko:(Printf.sprintf "본문 조회 실패: %s · [r] 재시도" reason)
           ~en:(Printf.sprintf "Body fetch failed: %s · [r] retry" reason))
  | Observed.Absent -> H.draw_observed_placeholder ~grid ~rect ~theme ~lang detail
  | Observed.Loading _ | Observed.Unreported ->
      notice (Say.make ~ko:"산출물 본문을 불러오는 중..." ~en:"Loading artifact body...")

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
          | Knowledge_documents_store.Check_known (Some { checked = true; _ }) ->
              Glyph.to_utf8 Glyph.Check_mark ^ " "
          | Knowledge_documents_store.Check_known (Some { checked = false; _ } | None)
          | Knowledge_documents_store.Check_unreadable _
          | Knowledge_documents_store.Check_not_read ->
              ""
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
        (Say.make ~ko:"지식 > 산출물 뷰어" ~en:"Knowledge > Artifact Viewer")
    else Say.resolve lang (Say.make ~ko:"산출물 프리뷰" ~en:"Artifact Preview")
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
        let band_h = if inner.h >= 7 then 2 else 1 in
        let eff_rev = eff_art.revision in
        let check_label =
          match
            Knowledge_documents_store.artifact_check_for ~id:eff_art.id ~revision:eff_rev k
          with
          | Knowledge_documents_store.Check_known (Some { checked = true; _ }) ->
              Some
                (Glyph.to_utf8 Glyph.Check_mark ^ " "
                 ^ Say.resolve lang (Say.make ~ko:"확인됨" ~en:"Checked"))
          | Knowledge_documents_store.Check_known (Some { checked = false; _ } | None) ->
              Some
                (Glyph.to_utf8 Glyph.Live_idle ^ " "
                 ^ Say.resolve lang (Say.make ~ko:"미확인" ~en:"Unchecked"))
          | Knowledge_documents_store.Check_unreadable _ ->
              Some
                (Glyph.to_utf8 Glyph.Missing_unreported ^ " "
                 ^ Say.resolve lang
                     (Say.make ~ko:"확인 여부 모름" ~en:"Check unknown"))
          | Knowledge_documents_store.Check_not_read -> None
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
          let rows = Artifact_body.rows ~theme ~lang ~width:content.w k a in
          let search =
            Artifact_body.search ~query:k.artifact_search_query
              ~position:k.artifact_search_match_idx rows
          in
          (match search with
           | Some { query; found; position; _ } when !y < bot ->
               let banner =
                 match List.length found with
                 | 0 -> Printf.sprintf "/%s · 0 matches" query
                 | count ->
                     Printf.sprintf "/%s · %d/%d ([n]/[N])" query (position + 1) count
               in
               ignore
                 (H.put_clipped ~grid ~clip:content ~x:content.x ~y:!y
                    ~max_w:content.w
                    ~style:(H.status_style ~theme ~attrs:Attr.bold Theme.Status_attention)
                    banner);
               incr y
           | Some _ | None -> ());
          if !y < bot then begin
            H.draw_divider ~grid ~rect:content ~y:!y ~theme ();
            incr y
          end;
          let doc_r =
            Rect.make ~x:content.x ~y:!y ~w:content.w
              ~h:(Int.max 0 (bot - !y))
          in
          if not (Rect.is_empty doc_r) then
            let history =
              Artifact_body.history ~lang ~published:show_published_fallback k a
            in
            match rows, history with
            | [], [] -> draw_absent_body ~grid ~rect:doc_r ~theme ~lang k a
            | rows, history ->
                draw_body ~grid ~rect:doc_r ~theme ~scroll ?search rows history

let render_artifacts ~(model : Model.t) ~cache ~(rect : Rect.t)
    ~(theme : Theme.t) ~bp grid =
  let lang = model.lang in
  let k = model.knowledge in
  let { Knowledge_panes.doc_tabs; panes } = Knowledge_panes.artifacts ~bp rect model in
  let mode_lbl =
    match k.artifact_view_mode with
    | `Document -> Say.resolve lang (Say.make ~ko:"[v] 문서 뷰" ~en:"[v] Doc View")
    | `Raw_source -> Say.resolve lang (Say.make ~ko:"[v] 원본 소스" ~en:"[v] Raw Source")
  in
  let pills =
    [
      {
        H.label =
          Format_val.title_with_count
            (Say.resolve lang (Say.make ~ko:"산출물" ~en:"Artifacts"))
            (Observed.map List.length k.artifacts);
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
    (H.draw_pills ~grid ~rect:panes.bar ~theme
       ~right_hint:
         (Say.resolve lang
            (Say.make ~ko:"< / > 리비전 · [c] 확인 · [P] 공유 · [Y] URL"
               ~en:"< / > Rev · [c] Check · [P] Share · [Y] URL"))
       pills);
  Knowledge_doc_tabs_view.draw_doc_tab_strip ~grid ~rect:doc_tabs ~theme ~lang
    ~tab:Nav.Knowledge_artifacts k;
  let sel_art = Knowledge_documents_store.selected_artifact k in
  if zoomed then
    draw_rich_artifact_pane ~grid ~cache ~rect:panes.detail ~theme ~bp ~lang ~k
      ~scroll:k.detail_scroll_offset ~show_published_fallback:true
      ~focused:(Pane_focus.body_has_focus model) sel_art
  else
    let left_inner =
      Card.draw ~cache grid ~rect:panes.list ~theme
        (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
           ~hotkey:
             (Say.resolve lang
                (Say.make ~ko:"[c] 확인 · [P] 공유 · [M] 뷰어 · [Enter/z] 확대"
                   ~en:"[c] Check · [P] Share · [M] Viewer · [Enter/z] Zoom"))
           (Say.resolve lang
              (Say.make ~ko:"발행 산출물 / 보고서"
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
                    Say.make ~ko:"발행된 산출물이 없습니다"
                      ~en:"No published artifacts"
                  else
                    Say.make ~ko:"필터에 일치하는 산출물 없음"
                      ~en:"No artifacts match filter"))
          else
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
                  let chk_cell =
                    match
                      Knowledge_documents_store.artifact_check_for ~id:a.id
                        ~revision:a.revision k
                    with
                    | Knowledge_documents_store.Check_known (Some { checked = true; _ }) ->
                        Table.text_cell ~fg:(Color.of_rgb theme.status_ok)
                          ~attrs:Attr.bold (Glyph.to_utf8 Glyph.Check_mark)
                    | Knowledge_documents_store.Check_known
                        (Some { checked = false; _ } | None) ->
                        Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          (Glyph.to_utf8 Glyph.Live_idle)
                    | Knowledge_documents_store.Check_unreadable _
                    | Knowledge_documents_store.Check_not_read ->
                        Table.text_cell ~fg:(Color.of_rgb theme.text_muted)
                          (Glyph.to_utf8 Glyph.Missing_unreported)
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
                 ~selected:sel ~focused:(Pane_focus.pane_focused model 0)
                 ~columns:Knowledge_list_rows.artifact_columns rows)
      | ( Observed.Loading _
        | Observed.Absent
        | Observed.Unreported
        | Observed.Failed _ ) as obs ->
          H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp left_inner)
            ~theme ~lang obs
    end;
    draw_rich_artifact_pane ~grid ~cache ~rect:panes.detail ~theme ~bp ~lang ~k
      ~scroll:k.detail_scroll_offset ~show_published_fallback:false
      ~focused:(Pane_focus.pane_focused model 1) sel_art
