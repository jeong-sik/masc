open Masc_tui_core
open Masc_tui_protocol

(* The Markdown area of the loaded page in the wiki card, where
   [Knowledge_wiki_view.draw_wiki_preview] draws it; [None] when the title band
   fills the card. *)
let wiki_page_markdown_rect ~bp (frame : Wiki_card_layout.frame) =
  Wiki_card_layout.page bp ~inline_rail:frame.inline_rail
    (Masc_tui_ui.Card.inner_rect frame.preview)
  |> Wiki_card_layout.page_markdown

let wiki_preview_max_scroll ~bp ~theme ~lang (frame : Wiki_card_layout.frame)
    (k : Knowledge_state.t) =
  let inner = Masc_tui_ui.Card.inner_rect frame.preview in
  if Rect.is_empty inner then 0
  else
    let sel_summary = Knowledge_documents_store.selected_wiki_page k in
    let page_detail =
      Option.bind (Knowledge_documents_store.selected_wiki_slug k) (fun slug ->
        Observed.to_option (Knowledge_documents_store.wiki_page_for ~slug k))
    in
    let max_scroll_in ?embeds (r : Rect.t) text =
      Detail_text.markdown_max_scroll ~theme ~width:r.w ~height:r.h ?embeds text
    in
    match page_detail with
    | Some d -> (
        match wiki_page_markdown_rect ~bp frame with
        | Some r ->
            max_scroll_in ~embeds:(Knowledge_documents_store.wiki_markdown_embeds ~lang k d) r
              d.body_markdown
        | None -> 0)
    | None -> (
        match sel_summary with
        | Some s ->
            max_scroll_in (Wiki_card_layout.summary bp inner).markdown s.summary
        | None -> 0)

let memory_right_pane_max_scroll ~bp ~(rect : Rect.t)
    (k : Knowledge_state.t) =
  let inner = Surface_frame.ui_card_inner rect in
  let content = Surface_frame.ui_pad_content ~bp inner in
  if Rect.is_empty content then 0
  else
    match Observed.to_option (Knowledge_memory_store.current_memory_diff k) with
    | None -> 0
    | Some _ ->
        (* Matches draw_temporal_memory_diff (screen_knowledge.ml):
           Row 0 summary (1) + Stacked_bar (2 if y+1 < bottom, unconditionally
           for both Keeper_diff and World_diff) + OS line (1 if keeper matches)
           + Memory_flow Braille chart (chart_height_for ~avail_h:(bottom - y))
           + divider (1). *)
        let y = ref 0 in
        let bottom = content.h in
        if !y < bottom then incr y;
        if !y + 1 < bottom then y := !y + 2;
        (match
           Option.bind k.memory_diff_keeper (fun keeper ->
               Observed.to_option
                 (Knowledge_memory_store.memory_os_internals_for ~keeper k))
         with
        | Some _ when !y < bottom -> incr y
        | Some _ | None -> ());
        let flow_h =
          Masc_tui_ui.Memory_flow.chart_height_for ~avail_h:(bottom - !y)
        in
        if flow_h > 0 then y := !y + flow_h;
        if !y < bottom then incr y;
        let avail_h = max 1 (bottom - !y) in
        max 0 (Knowledge_memory_store.memory_diff_line_count k - avail_h)

let knowledge_detail_max_scroll (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let br = Surface_frame.ui_body_rect m in
  let theme = Theme.of_preset m.theme_preset in
  let k = m.knowledge in
  let zoomed = Model.is_zoomed_active m in
  match k.active_tab with
  | Nav.Knowledge_board -> (
      match Knowledge_board_store.board_detail_post k with
      | None -> 0
      | Some p ->
          let right_rect = (Knowledge_panes.board ~bp br m).detail in
          match k.thread_view with
          | Knowledge_state.Thread_comments -> (
              let content =
                Knowledge_memory_reading.board_comment_reading_rect ~bp k right_rect
              in
              match Knowledge_board_store.selected_thread_comment ~post_id:p.id k with
              | None -> 0
              | Some tc ->
                  Detail_text.markdown_max_scroll ~theme ~width:content.w ~height:content.h
                    tc.comment.body)
          | Knowledge_state.Thread_post ->
              let inner = Surface_frame.ui_card_inner right_rect in
              let band_h = if inner.h >= 7 then 2 else 1 in
              let content =
                Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
                  ~h:(max 0 (inner.h - band_h))
                |> Surface_frame.ui_pad_content ~bp
              in
              let vote_used =
                match k.armed_vote with
                | Some (Knowledge_state.Vote_post pid, _)
                  when String.equal pid p.id && content.h > 0 ->
                    1
                | Some ((Knowledge_state.Vote_post _ | Knowledge_state.Vote_comment _), _)
                | None ->
                    0
              in
              let after_vote = max 0 (content.h - vote_used) in
              let header_used =
                match p.line with
                | Some { Wire_board.position; _ } when position > 1 && after_vote > 0 ->
                    if after_vote >= 2 then 2 else 1
                | Some _ | None -> if after_vote >= 6 then 1 else 0
              in
              let rem = max 0 (after_vote - header_used) in
              let body_lines =
                if content.w <= 0 then 0
                else
                  List.length
                    (Masc_tui_ui.Markdown.render_lines ~width:content.w ~theme
                       p.body)
              in
              let comment_lines =
                let target_matches =
                  Option.equal String.equal k.active_thread_target (Some p.id)
                in
                match k.active_thread with
                | Observed.Value { data = tp, cs; _ }
                  when String.equal tp.id p.id ->
                    let threaded = Knowledge_board_store.order_comments_threaded cs in
                    if threaded = [] then 0
                    else
                      1
                      + Knowledge_board_store.wrapped_comment_lines_count ~theme
                          ~width:(max 8 (content.w - 2)) ~max_body_lines:12
                          threaded
                | Observed.Loading _ when target_matches -> 2
                | Observed.Failed _ when target_matches -> 2
                | Observed.Value _ | Observed.Loading _ | Observed.Failed _
                | Observed.Absent | Observed.Unreported ->
                    0
              in
              let total_lines = body_lines + comment_lines in
              let has_indicator = total_lines > rem && rem >= 2 in
              let eff_h = if has_indicator then rem - 1 else rem in
              max 0 (total_lines - max 1 eff_h))
  | Nav.Knowledge_wiki ->
      wiki_preview_max_scroll ~bp ~theme ~lang:m.lang (Knowledge_panes.wiki ~bp br m) k
  | Nav.Knowledge_artifacts -> (
      match Knowledge_documents_store.selected_artifact k with
      | None -> 0
      | Some a ->
          let right_rect = (Knowledge_panes.artifacts ~bp br m).panes.detail in
          let inner = Surface_frame.ui_card_inner right_rect in
          let band_h = if inner.h >= 7 then 2 else 1 in
          let content =
            Rect.make ~x:inner.x ~y:(inner.y + band_h) ~w:inner.w
              ~h:(max 0 (inner.h - band_h))
            |> Surface_frame.ui_pad_content ~bp
          in
          let fixed_hdr =
            if not (String.equal (String.trim k.artifact_search_query) "") then 3
            else 2
          in
          let doc_h = max 1 (content.h - fixed_hdr) in
          let detail_opt = Knowledge_documents_store.artifact_detail_for_entry a k in
          let raw_body =
            match detail_opt with Some d -> d.content | None -> ""
          in
          let fmt = Wire_artifacts.artifact_format_of_entry a in
          let body_rows =
            if String.equal (String.trim raw_body) "" then 0
            else
              match (k.artifact_view_mode, fmt) with
              | `Raw_source, (`Html | `Markdown) ->
                  List.length (String.split_on_char '\n' raw_body)
              | `Document, `Html ->
                  List.length
                    (Masc_tui_ui.Html_doc.render_lines ~width:(max 1 content.w)
                       ~theme ~lang:m.lang raw_body)
              | `Document, `Markdown ->
                  let is_json = Knowledge_documents_store.is_json_artifact a in
                  if is_json then
                    List.length
                      (Inspector_lines.artifact_json_wrapped_lines ~width:(max 1 content.w)
                         raw_body)
                  else
                    List.length
                      (Masc_tui_ui.Markdown.render_lines ~width:(max 1 content.w)
                         ~theme raw_body)
          in
          let rev_rows =
            match detail_opt with
            | Some d when d.revisions <> [] -> 1 + List.length d.revisions
            | Some _ ->
                if not zoomed then 0
                else (
                  match Observed.to_option k.artifacts with
                  | Some items when List.length items > 1 ->
                      1 + List.length items
                  | Some _ | None -> 0)
            | None -> 0
          in
          let total_rows =
            if rev_rows = 0 then body_rows
            else if body_rows = 0 then rev_rows
            else body_rows + 1 + rev_rows
          in
          max 0 (total_rows - doc_h))
  | Nav.Knowledge_studio -> 0
  | Nav.Knowledge_memory -> (
      let right_rect = (Knowledge_panes.memory ~bp br m).detail in
      match k.memory_subview with
      | Knowledge_state.Mem_diff_flow ->
          memory_right_pane_max_scroll ~bp ~rect:right_rect k
      | Knowledge_state.Mem_health_ledger | Knowledge_state.Mem_context ->
          let inner = Surface_frame.ui_card_inner right_rect |> Surface_frame.ui_pad_content ~bp in
          if Rect.is_empty inner then 0
          else
            let total =
              List.length (Memory_detail_lines.knowledge_memory_subview_lines ~width:inner.w k)
            in
            max 0 (total - max 1 inner.h))

let memory_reading_max_scroll (m : Model.t) =
  match m.knowledge.memory_reading with
  | None -> 0
  | Some entry ->
      let bp = Surface_frame.ui_bp m in
      let br = Surface_frame.ui_body_rect m in
      let keeper_padded_w cw =
        let pad_x =
          if cw < 20 then 0
          else if cw < 44 then 1
          else Masc_tui_ui.Layout.card_pad_x bp
        in
        max 0 (cw - (2 * pad_x))
      in
      let rect_w, rect_h =
        match Model.active_inspector m with
        | Some _ -> (0, 0)
        | None -> (
            match m.nav.workspace with
            | Nav.Keepers
              when Nav.equal_keeper_tab m.fleet.keeper_dive_tab Nav.Keeper_memory
              ->
                let zoomed_keeper =
                  Model.is_zoomed_active m
                in
                let cw, ch =
                  Chat_transcript.keeper_content_rect_size
                    ~embedded:(not zoomed_keeper) ~model:m
                in
                let subbar_h = if ch >= 4 then 1 else 0 in
                let ch_after = max 0 (ch - subbar_h) in
                let footer_h = if ch_after >= 7 then 2 else 0 in
                (keeper_padded_w cw, max 0 (ch_after - footer_h))
            | Nav.Knowledge
              when Nav.equal_knowledge_tab m.knowledge.active_tab
                     Nav.Knowledge_memory ->
                let content =
                  (Knowledge_panes.memory ~bp br m).detail
                  |> Surface_frame.ui_card_inner |> Surface_frame.ui_pad_content ~bp
                in
                (content.w, content.h)
            | Nav.Pulse
            | Nav.Work
            | Nav.Keepers
            | Nav.Knowledge
            | Nav.Runtime
            | Nav.Infra ->
                (0, 0))
      in
      if rect_w <= 0 || rect_h <= 1 then 0
      else
        (* [render_full_reading] reserves 1 row for the Full Reading header. *)
        let body_h = max 1 (rect_h - 1) in
        let total =
          List.length
            (Knowledge_memory_reading.project_memory_reading_lines ~width:rect_w
               ~theme:(Theme.of_preset m.theme_preset) ~lang:m.lang ~now_unix:m.freshness.last_wall_unix entry)
        in
        max 0 (total - body_h)

let memory_diagram_max_scroll (m : Model.t) =
  match
    Memory_diagram.active_diagram m, Memory_diagram.active_memory_scope_rect m
  with
  | Some d, Some (_, content_rect) ->
      let body_rect, _ = Memory_diagram.diagram_body_rect ~content_rect d in
      if Rect.is_empty body_rect then 0
      else
        let total =
          match Knowledge_memory_store.memory_diagram_rendered d with
          | Some (Knowledge_state.Diagram_text { lines; _ }) ->
              List.length lines
          | Some (Knowledge_state.Diagram_pele_png { fallback_lines; _ }) ->
              if Memory_diagram.can_render_png_in_rect ~content_rect d then 0
              else List.length fallback_lines
          | None -> 0
        in
        max 0 (total - body_rect.h)
  | (Some _ | None), (Some _ | None) -> 0
