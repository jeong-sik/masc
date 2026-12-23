open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

(* --- 2 & 3. Wiki and Artifacts Sub-Tabs (38/62 Split + Wide TOC Rail) --- *)

let wiki_source_badge ~lang = function
  | Wire_wiki.Source_direct_experience ->
      Say.resolve lang (Say.make ~ko:"직접경험" ~en:"Direct")
  | Wire_wiki.Source_research ->
      Say.resolve lang (Say.make ~ko:"리서치" ~en:"Research")
  | Wire_wiki.Source_experiment ->
      Say.resolve lang (Say.make ~ko:"실험" ~en:"Experiment")
  | Wire_wiki.Source_observation ->
      Say.resolve lang (Say.make ~ko:"관측" ~en:"Observation")

(* The wiki rail lists headings of level 1 to 3. It has six rows, and deeper
   headings would take them from the page's sections. *)
let wiki_rail_heading_depth = 3

let draw_wiki_preview ~show_inline_rail ~zoomed ~scroll ~grid ~cache
    ~(rect : Rect.t) ~(theme : Theme.t) ~bp ~lang ~(k : Knowledge_state.t)
    ~focused =
  let sel_summary = Knowledge_documents_store.selected_wiki_page k in
  let slug = Knowledge_documents_store.selected_wiki_slug k in
  let page_obs =
    match slug with
    | Some slug -> Knowledge_documents_store.wiki_page_for ~slug k
    | None -> Observed.unreported
  in
  let page_detail = Observed.to_option page_obs in
  let title, badge =
    match page_detail, sel_summary with
    | Some d, _ ->
        ( d.frontmatter.title
        , Some
            (H.make_badge ~glyph:Glyph.Live_healthy ~tone:Theme.Status_active
               (Printf.sprintf "r%d · %s" d.frontmatter.revision
                  (wiki_source_badge ~lang d.frontmatter.source))) )
    | None, Some s ->
        ( s.title
        , Some
            (H.make_badge ~tone:Theme.Status_active
               (Printf.sprintf "r%d · %s" s.revision
                  (wiki_source_badge ~lang s.source))) )
    | None, None ->
        let title =
          match slug with
          | Some slug -> slug
          | None -> Say.resolve lang (Say.make ~ko:"위키 페이지" ~en:"Wiki Page")
        in
        (title, None)
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?badge ~focused
         ~hotkey:
           (Say.resolve lang
              (if zoomed then
                 Say.make
                   ~ko:"[</>] 링크 · [e] 편집 · [Ctrl+E] $EDITOR · [z/Esc] 확대 해제"
                   ~en:"[</>] Links · [e] Edit · [Ctrl+E] $EDITOR · [z/Esc] Unzoom"
               else
                 Say.make
                   ~ko:"[Enter/z] 확대 · [e] 편집 · [^E] $EDITOR"
                   ~en:"[Enter/z] Zoom · [e] Edit · [^E] $EDITOR"))
         title)
  in
  if Rect.is_empty inner then ()
  else
    let pad_x = H.pad_x ~bp inner in
    (
        match page_detail with
        | Some d ->
            let embeds = Knowledge_documents_store.wiki_markdown_embeds ~lang k d in
            let tags =
              match d.frontmatter.tags with
              | [] -> ""
              | ts -> " · #" ^ String.concat " #" ts
            in
            (* The detail response owns link existence. The index only
               supplies a title and summary for the destination. *)
            let link_target =
              Option.bind (Knowledge_documents_store.selected_wiki_link ~slug:d.slug k)
                (fun link ->
                  List.find_map
                    (fun (raw, target) ->
                      if String.equal raw link then Some (link, target)
                      else None)
                    (Knowledge_documents_store.wiki_page_links d))
            in
            let selected_link = Option.map fst link_target in
            (* While a body link is selected, the subtitle says where Enter
               goes: the target page and its summary from the index. *)
            let sub =
              match link_target with
              | Some (_, target) ->
                  let summary =
                    Option.bind (Observed.to_option k.wiki_index)
                      (fun (idx : Wire_wiki.wiki_index) ->
                        List.find_map
                          (fun (p : Wire_wiki.wiki_page_summary) ->
                            if String.equal p.slug target
                               && not (String.equal p.summary "")
                            then Some p.summary
                            else None)
                          idx.pages)
                  in
                  Printf.sprintf "%s %s%s"
                    (Glyph.to_utf8 Glyph.External_arrow)
                    target
                    (Option.fold ~none:"" ~some:(fun s -> " · " ^ s) summary)
              | None ->
                  Printf.sprintf "%s · @%s%s" d.slug d.frontmatter.author tags
            in
            let layout =
              Wiki_card_layout.page bp ~inline_rail:show_inline_rail inner
            in
            let right_meta =
              let base =
                Printf.sprintf "%s · r%d" d.frontmatter.updated
                  d.frontmatter.revision
              in
              match Wiki_card_layout.page_markdown layout with
              | None -> base
              | Some md_rect ->
                let total_md_lines =
                  List.length
                    (Markdown.render_lines ~width:(Int.max 1 md_rect.w) ~theme ~embeds
                       d.body_markdown)
                in
                let visible_lines = Int.max 1 md_rect.h in
                if total_md_lines > visible_lines then
                  let cs =
                    Int.min (Int.max 0 (total_md_lines - visible_lines))
                      (Int.max 0 scroll)
                  in
                  let ve = Int.min total_md_lines (cs + visible_lines) in
                  let rem = Int.max 0 (total_md_lines - ve) in
                  if rem > 0 then
                    Printf.sprintf "%s · L%d-%d/%d ↓+%d" base (cs + 1) ve total_md_lines rem
                  else Printf.sprintf "%s · L%d-%d/%d" base (cs + 1) ve total_md_lines
                else base
            in
            Card.draw_section_band ~pad_x grid ~rect:layout.band ~theme
              ~left_title:d.frontmatter.title ~right_meta
              ?subtitle:(if layout.band.h >= 2 then Some sub else None)
              ();
            (match layout.body with
             | None -> ()
             | Some
                 (Wiki_card_layout.Rail
                   { prose = prose_rect; rule; rail = rail_rect }) -> begin
                Card.draw_v_hairline grid ~x:rule.x ~y:rule.y ~h:rule.h ~theme;
                if not (Rect.is_empty prose_rect) then
                  ignore
                    (Markdown.draw grid ~rect:prose_rect ~theme ~osc8:true
                       ~scroll ?selected_link ~embeds d.body_markdown);
                if not (Rect.is_empty rail_rect) then begin
                  let ry = ref rail_rect.y and rbot = Rect.bottom rail_rect in
                  let headings =
                    Markdown.headings d.body_markdown
                    |> List.filter (fun (heading : Markdown.heading) ->
                           heading.level <= wiki_rail_heading_depth)
                  in
                  if !ry < rbot then begin
                    ignore
                      (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x ~y:!ry
                         ~max_w:rail_rect.w
                         ~style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                         (Say.resolve lang (Say.make ~ko:"목차" ~en:"TOC")));
                    incr ry
                  end;
                  if headings = [] then begin
                    if !ry < rbot then begin
                      ignore
                        (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x
                           ~y:!ry ~max_w:rail_rect.w
                           ~style:(H.whisper_style ~theme ())
                           (Glyph.to_utf8 Glyph.Missing_absent));
                      incr ry
                    end
                  end
                  else
                    List.iter
                      (fun ({ level = lvl; text = htxt } : Markdown.heading) ->
                        if !ry < rbot then begin
                          let indent = if lvl >= 3 then "  " else if lvl = 2 then " " else "" in
                          ignore
                            (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x
                               ~y:!ry ~max_w:rail_rect.w
                               ~style:(H.whisper_style ~theme ~italic:false ())
                               (indent ^ htxt));
                          incr ry
                        end)
                      (H.safe_take 6 headings);
                  if !ry < rbot then begin
                    H.draw_divider ~grid ~rect:rail_rect ~y:!ry ~theme ();
                    incr ry
                  end;
                  if !ry < rbot then begin
                    ignore
                      (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x ~y:!ry
                         ~max_w:rail_rect.w
                         ~style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                         (Printf.sprintf "%s (%d)"
                            (Say.resolve lang
                               (Say.make ~ko:"역링크" ~en:"Backlinks"))
                            (List.length d.backlinks)));
                    incr ry
                  end;
                  (match d.backlinks with
                   | [] when !ry < rbot ->
                       ignore
                         (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x
                            ~y:!ry ~max_w:rail_rect.w
                            ~style:(H.whisper_style ~theme ())
                            (Say.resolve lang
                               (Say.make ~ko:"없음 (고아)" ~en:"none (orphan)")));
                       incr ry
                   | bls ->
                       List.iter
                         (fun bl ->
                           if !ry < rbot then begin
                             ignore
                               (H.put_link ~grid ~clip:rail_rect ~x:rail_rect.x
                                  ~y:!ry ~max_w:rail_rect.w
                                  ~style:(H.accent_style ~theme ())
                                  ~uri:("masc://wiki/" ^ bl)
                                  (Glyph.to_utf8 Glyph.External_arrow ^ " " ^ bl));
                             incr ry
                           end)
                         (H.safe_take 6 bls));
                  if d.lint_findings <> [] && !ry + 1 < rbot then begin
                    let has_warning =
                      List.exists
                        (fun (lf : Wire_wiki.wiki_lint_finding) ->
                          not (Wire_wiki.wiki_lint_kind_is_informational lf.kind))
                        d.lint_findings
                    in
                    let tone, glyph =
                      if has_warning then Theme.Status_attention, Glyph.Warning_triangle
                      else Theme.Status_active, Glyph.Focus_caret
                    in
                    H.draw_divider ~grid ~rect:rail_rect ~y:!ry ~theme ();
                    incr ry;
                    ignore
                      (H.put_clipped ~grid ~clip:rail_rect ~x:rail_rect.x ~y:!ry
                         ~max_w:rail_rect.w
                         ~style:(H.status_style ~theme tone)
                         (Printf.sprintf "%s %s %d"
                            (Glyph.to_utf8 glyph)
                            (Say.resolve lang (Say.make ~ko:"린트" ~en:"Lint"))
                            (List.length d.lint_findings)))
                  end
                end
              end
             | Some
                 (Wiki_card_layout.Stacked { backlinks; rule; markdown }) -> begin
                if not (Rect.is_empty backlinks) then begin
                  let bl_lbl =
                    Printf.sprintf "%s (%d): "
                      (Say.resolve lang (Say.make ~ko:"역링크" ~en:"Backlinks"))
                      (List.length d.backlinks)
                  in
                  let x = ref backlinks.x in
                  let adv =
                    H.put_clipped ~grid ~clip:backlinks ~x:!x ~y:backlinks.y
                      ~max_w:backlinks.w
                      ~style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                      bl_lbl
                  in
                  x := !x + adv;
                  (match d.backlinks with
                   | [] ->
                       ignore
                         (H.put_clipped ~grid ~clip:backlinks ~x:!x ~y:backlinks.y
                            ~max_w:(Rect.right backlinks - !x)
                            ~style:(H.whisper_style ~theme ())
                            (Say.resolve lang
                               (Say.make ~ko:"없음 (고아 후보)"
                                  ~en:"none (orphan)")))
                   | bls ->
                       List.iter
                         (fun bl ->
                           let rem = Rect.right backlinks - !x in
                           if rem >= 4 then begin
                             let w =
                               H.put_link ~grid ~clip:backlinks ~x:!x ~y:backlinks.y
                                 ~max_w:rem ~style:(H.accent_style ~theme ())
                                 ~uri:("masc://wiki/" ^ bl)
                                 ("[[" ^ bl ^ "]]")
                             in
                             x := !x + w + 1
                           end)
                         (H.safe_take 5 bls));
                end;
                if not (Rect.is_empty rule) then
                  H.draw_divider ~grid ~rect:rule ~y:rule.y ~theme ();
                if not (Rect.is_empty markdown) then
                  ignore
                    (Markdown.draw grid ~rect:markdown ~theme ~osc8:true ~scroll
                       ?selected_link ~embeds d.body_markdown)
              end)
        | None -> (
            match sel_summary with
            | Some s ->
                let rows = Wiki_card_layout.summary bp inner in
                let heading = rows.heading and counts = rows.counts in
                if not (Rect.is_empty heading) then begin
                  let uri = "masc://wiki/" ^ s.slug in
                  let adv =
                    H.put_link ~grid ~clip:heading ~x:heading.x ~y:heading.y
                      ~max_w:heading.w
                      ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                      ~uri s.slug
                  in
                  let rem = heading.w - adv - 2 in
                  if rem > 4 then
                    ignore
                      (H.put_clipped ~grid ~clip:heading
                         ~x:(heading.x + adv + 2) ~y:heading.y ~max_w:rem
                         ~style:(H.whisper_style ~theme ())
                         (Printf.sprintf "@%s · %s" s.author s.updated))
                end;
                if not (Rect.is_empty counts) then
                  H.put_kv ~grid ~clip:counts ~x:counts.x ~y:counts.y
                    ~max_w:counts.w ~theme
                    ~key:(Say.resolve lang (Say.make ~ko:"링크" ~en:"Links"))
                    (Printf.sprintf "%s%d back · %d out · %d src · %d hearsay"
                       (Glyph.to_utf8 Glyph.External_arrow)
                       s.backlink_count s.outgoing_link_count s.sources_count
                       s.hearsay_count);
                if not (Rect.is_empty rows.rule) then
                  H.draw_divider ~grid ~rect:rows.rule ~y:rows.rule.y ~theme ();
                if not (Rect.is_empty rows.markdown) then
                  ignore
                    (Markdown.draw grid ~rect:rows.markdown ~theme ~osc8:true
                       ~scroll s.summary)
            | None ->
                let content = H.pad_content ~bp inner in
                match slug with
                | Some _ ->
                    H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang page_obs
                | None ->
                    H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang k.wiki_index))

(* The name of a lint kind. *)
let wiki_lint_kind_say = function
  | Wire_wiki.Broken_link -> Say.make ~ko:"깨진 링크" ~en:"Broken link"
  | Wire_wiki.Unsupported_link ->
      Say.make ~ko:"지원하지 않는 링크" ~en:"Unsupported link"
  | Wire_wiki.Broken_media_embed ->
      Say.make ~ko:"없는 그림 임베드" ~en:"Missing image embed"
  | Wire_wiki.Broken_wiki_embed ->
      Say.make ~ko:"없는 문서 임베드" ~en:"Missing page embed"
  | Wire_wiki.Broken_artifact_embed ->
      Say.make ~ko:"없는 아티팩트 임베드" ~en:"Missing artifact embed"
  | Wire_wiki.Invalid_embed -> Say.make ~ko:"잘못 쓴 임베드" ~en:"Invalid embed"
  | Wire_wiki.Unsupported_embed ->
      Say.make ~ko:"지원하지 않는 임베드" ~en:"Unsupported embed"
  | Wire_wiki.Orphan_page -> Say.make ~ko:"고아 문서" ~en:"Orphan page"
  | Wire_wiki.Orphan_unconfirmed ->
      Say.make ~ko:"고아 후보" ~en:"Possible orphan"
  | Wire_wiki.Missing_sources -> Say.make ~ko:"출처 없음" ~en:"No sources"
  | Wire_wiki.Hearsay_only ->
      Say.make ~ko:"들은 말(said:)만 출처로 있음" ~en:"Hearsay sources only"
  | Wire_wiki.Unreadable_page ->
      Say.make ~ko:"읽을 수 없는 문서" ~en:"Unreadable page"
  | Wire_wiki.Revision_log_gap ->
      Say.make ~ko:"로그 리비전이 문서보다 앞섬" ~en:"Log ahead of page"
  | Wire_wiki.Revision_log_hole ->
      Say.make ~ko:"로그에 빠진 리비전" ~en:"Revision missing from log"

let draw_wiki_links_lint_card ~slug ~lang ~(k : Knowledge_state.t) ~cache
    ~(rect : Rect.t) ~(theme : Theme.t) ~bp grid =
  let side_inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?subtitle:slug
         (Say.resolve lang
            (Say.make ~ko:"역링크 · 외부 링크 · 린트"
               ~en:"Backlinks · Links · Lint")))
    |> H.pad_content ~bp
  in
  if not (Rect.is_empty side_inner) then begin
    let y = ref side_inner.y and bottom = Rect.bottom side_inner in
    match slug with
    | None ->
        H.draw_observed_placeholder ~grid ~rect:side_inner ~theme ~lang
          k.wiki_index
    | Some sl -> (
        let page_obs = Knowledge_documents_store.wiki_page_for ~slug:sl k in
        match Observed.to_option page_obs with
        | Some d ->
            if !y < bottom then begin
              H.draw_divider ~grid ~rect:side_inner ~y:!y ~theme
                ~label:
                  (Printf.sprintf "%s (%d)"
                     (Say.resolve lang (Say.make ~ko:"역링크" ~en:"Backlinks"))
                     (List.length d.backlinks))
                ();
              incr y
            end;
            List.iter
              (fun bl ->
                if !y < bottom then begin
                  ignore
                    (H.put_link ~grid ~clip:side_inner ~x:side_inner.x ~y:!y
                       ~max_w:side_inner.w ~style:(H.accent_style ~theme ())
                       ~uri:("masc://wiki/" ^ bl)
                       (Glyph.to_utf8 Glyph.External_arrow ^ " " ^ bl));
                  incr y
                end)
              (H.safe_take 6 d.backlinks);
            if !y < bottom then begin
              H.draw_divider ~grid ~rect:side_inner ~y:!y ~theme
                ~label:
                  (Printf.sprintf "%s (%d)"
                     (Say.resolve lang
                        (Say.make ~ko:"나가는 링크" ~en:"Outgoing"))
                     (List.length d.outgoing_links))
                ();
              incr y
            end;
            List.iter
              (fun (ol : Wire_wiki.wiki_outgoing_link) ->
                if !y < bottom then begin
                  let tone, g, shown, uri =
                    match ol.target with
                    | Wire_wiki.Link_page { slug; exists = true } ->
                        ( Theme.Status_ok,
                          Glyph.Check_mark,
                          slug,
                          Some ("masc://wiki/" ^ slug) )
                    | Wire_wiki.Link_page { slug; exists = false } ->
                        ( Theme.Status_critical,
                          Glyph.Live_failing,
                          slug,
                          Some ("masc://wiki/" ^ slug) )
                    | Wire_wiki.Link_invalid_name raw ->
                        (Theme.Status_critical, Glyph.Live_failing, raw, None)
                    | Wire_wiki.Link_external url ->
                        (Theme.Status_active, Glyph.Focus_caret, url, Some url)
                    | Wire_wiki.Link_own_file file ->
                        (Theme.Status_active, Glyph.Focus_caret, file, None)
                    | Wire_wiki.Link_unsupported _ ->
                        (Theme.Status_active, Glyph.Focus_caret, ol.raw, None)
                  in
                  let lbl =
                    Printf.sprintf "%s %s -> %s" (Glyph.to_utf8 g) ol.text shown
                  in
                  let style = H.status_style ~theme tone in
                  ignore
                    (match uri with
                    | Some uri ->
                        H.put_link ~grid ~clip:side_inner ~x:side_inner.x ~y:!y
                          ~max_w:side_inner.w ~style ~uri lbl
                    | None ->
                        H.put_clipped ~grid ~clip:side_inner ~x:side_inner.x
                          ~y:!y ~max_w:side_inner.w ~style lbl);
                  incr y
                end)
              (H.safe_take 6 d.outgoing_links);
            if d.lint_findings <> [] && !y < bottom then begin
              H.draw_divider ~grid ~rect:side_inner ~y:!y ~theme ~label:"Lint"
                ();
              incr y;
              List.iter
                (fun (lf : Wire_wiki.wiki_lint_finding) ->
                  if !y < bottom then begin
                    let tone, glyph =
                      if Wire_wiki.wiki_lint_kind_is_informational lf.kind then
                        Theme.Status_active, Glyph.Focus_caret
                      else Theme.Status_attention, Glyph.Warning_triangle
                    in
                    Card.draw_left_rail ~tone grid ~x:side_inner.x ~y:!y ~h:1 ~theme;
                    (* The card is about one page, so the row names the
                       finding and what it points at, not the page again. *)
                    let txt =
                      Printf.sprintf "%s %s%s"
                        (Glyph.to_utf8 glyph)
                        (Say.resolve lang (wiki_lint_kind_say lf.kind))
                        (match lf.target with
                         | Some target -> " · " ^ target
                         | None -> "")
                    in
                    ignore
                      (H.put_clipped ~grid ~clip:side_inner
                         ~x:(side_inner.x + 2) ~y:!y
                         ~max_w:(Int.max 0 (side_inner.w - 2))
                         ~style:(H.status_style ~theme tone)
                         txt);
                    incr y
                  end)
                (H.safe_take 4 d.lint_findings)
            end
        | None ->
            H.draw_observed_placeholder ~grid ~rect:side_inner ~theme ~lang
              page_obs)
  end

let render_wiki ~(model : Model.t) ~cache ~(rect : Rect.t) ~(theme : Theme.t) ~bp
    grid =
  let lang = model.lang in
  let k = model.knowledge in
  let now_unix = model.freshness.last_wall_unix in
  let wiki_n =
    match Observed.to_option k.wiki_index with
    | Some idx -> idx.pages_total
    | None -> 0
  in
  let lint_summary =
    match Observed.to_option k.wiki_lint with
    | Some rep ->
        let finding_orphans =
          List.filter_map
            (fun (f : Wire_wiki.wiki_lint_finding) ->
              match f.kind with
              | Wire_wiki.Orphan_page | Wire_wiki.Orphan_unconfirmed -> (
                  match f.page with
                  | Some p when not (String.equal (String.trim p) "") -> Some p
                  | Some _ | None -> Some f.subject)
              | Wire_wiki.Broken_link
              | Wire_wiki.Unsupported_link
              | Wire_wiki.Broken_media_embed
              | Wire_wiki.Broken_wiki_embed
              | Wire_wiki.Broken_artifact_embed
              | Wire_wiki.Invalid_embed
              | Wire_wiki.Unsupported_embed
              | Wire_wiki.Missing_sources
              | Wire_wiki.Hearsay_only
              | Wire_wiki.Unreadable_page
              | Wire_wiki.Revision_log_gap
              | Wire_wiki.Revision_log_hole ->
                  None)
            rep.findings
          |> Knowledge_board_view.unique_strings
        in
        let orphans =
          if finding_orphans <> [] then finding_orphans
          else
            match Observed.to_option k.wiki_index with
            | Some idx -> idx.lint.orphans
            | None -> []
        in
        Some
          ( Wire_wiki.wiki_lint_tally rep.counts
          , rep.duplicate_title_candidates
          , orphans )
    | None -> (
        match Observed.to_option k.wiki_index with
        | Some idx ->
            Some
              ( Wire_wiki.wiki_lint_tally idx.lint.counts
              , idx.lint.duplicate_title_candidates
              , idx.lint.orphans )
        | None -> None)
  in
  let frame =
    Wiki_card_layout.frame
      ~split_ratio_delta:model.nav.split_ratio_delta
      ~show_tab_strip:(Knowledge_documents_store.has_open_doc_tabs_for Nav.Knowledge_wiki k)
      ~zoomed:(Model.is_zoomed_active model) bp rect
  in
  let bar_rect = frame.bar in
  let lint_hint_str =
    match lint_summary with
    | None ->
        Say.resolve lang
          (Say.make ~ko:"wiki-lint: 미보고" ~en:"wiki-lint: Unreported")
    | Some ({ Wire_wiki.duplicates; orphans; broken; other; informational }, _, _) ->
        let confirmed = orphans + broken + other in
        let glyph =
          if confirmed > 0 then Glyph.Warning_triangle else Glyph.Focus_caret
        in
        if confirmed + duplicates + informational = 0 then
          Printf.sprintf "%s %s"
            (Glyph.to_utf8 Glyph.Check_mark)
            (Say.resolve lang
               (Say.make ~ko:"wiki-lint 정상" ~en:"wiki-lint clean"))
        else
          (* The hint gets a third of the bar, so a zero count is left out. *)
          let part ~ko ~en n =
            if n > 0 then
              Some (Printf.sprintf "%s %d" (Say.resolve lang (Say.make ~ko ~en)) n)
            else None
          in
          Printf.sprintf "%s %s: %s"
            (Glyph.to_utf8 glyph)
            (Say.resolve lang (Say.make ~ko:"린트" ~en:"lint"))
            (String.concat " · "
               (List.filter_map Fun.id
                  [
                    part ~ko:"중복" ~en:"dup" duplicates;
                    part ~ko:"고아" ~en:"orphan" orphans;
                    part ~ko:"깨짐" ~en:"broken" broken;
                    part ~ko:"그 밖" ~en:"other" other;
                    part ~ko:"정보" ~en:"info" informational;
                  ]))
  in
  let wiki_search_label =
    match Knowledge_documents_store.wiki_search_matching_query k with
    | Some resp ->
        Some
          (Printf.sprintf " · %s %d"
             (Say.resolve lang (Say.make ~ko:"검색" ~en:"search"))
             (List.length resp.results))
    | None -> None
  in
  let mode_pills =
    [
      {
        H.label =
          Printf.sprintf "%s (%d)%s"
            (Say.resolve lang (Say.make ~ko:"위키 페이지" ~en:"Wiki Pages"))
            wiki_n
            (Option.value ~default:"" wiki_search_label);
        active = true;
        tone = Some Theme.Status_active;
        glyph = Some Glyph.Live_healthy;
      };
    ]
  in
  ignore
    (H.draw_pills ~grid ~rect:bar_rect ~theme ~right_hint:lint_hint_str
       mode_pills);
  Knowledge_doc_tabs_view.draw_doc_tab_strip ~grid ~rect:frame.tab_strip ~theme ~lang
    ~tab:Nav.Knowledge_wiki k;
  if Model.is_zoomed_active model then begin
    let main_rect = frame.preview and side_rect = frame.aside in
    draw_wiki_preview ~show_inline_rail:frame.inline_rail ~zoomed:true
      ~scroll:k.detail_scroll_offset ~grid ~cache ~rect:main_rect ~theme ~bp
      ~lang ~k ~focused:(Model.body_has_focus model);
    let slug = Knowledge_documents_store.selected_wiki_slug k in
    draw_wiki_links_lint_card ~slug ~lang ~k ~cache ~rect:side_rect ~theme ~bp
      grid
  end
  else
    let left_rect = frame.aside and right_rect = frame.preview in
    let left_inner =
      Card.draw ~cache grid ~rect:left_rect ~theme
        (H.card_spec ~focused:(Model.pane_focused model 0)
           (Say.resolve lang
              (Say.make ~ko:"위키 주제 트리 · log.md"
                 ~en:"Wiki Topic Tree · log.md")))
    in
    if not (Rect.is_empty left_inner) then begin
      let pad_x = H.pad_x ~bp left_inner in
      let log_entries =
        match Observed.to_option k.wiki_log with
        | Some log -> log.entries
        | None -> []
      in
      let lint_rows =
        match lint_summary with
        | Some ({ Wire_wiki.duplicates; orphans; _ }, dups, orphs)
          when (duplicates > 0 || orphans > 0) && left_inner.h >= 10 ->
            Int.min 3 (1 + List.length dups + if orphs <> [] then 1 else 0)
        | Some _ | None -> 0
      in
      let log_rows =
        if log_entries <> [] && left_inner.h >= 8 then
          Int.min 4 (1 + List.length log_entries)
        else 0
      in
      let list_h = Int.max 0 (left_inner.h - lint_rows - log_rows) in
      let cur_y = ref left_inner.y in
      let list_area =
        Rect.make ~x:left_inner.x ~y:!cur_y ~w:left_inner.w ~h:list_h
      in
      cur_y := !cur_y + list_h;
      let pad_r = if left_inner.w >= 24 then 2 else 1 in
      (match k.wiki_index with
       | Observed.Value _ ->
           let q = String.trim k.filter_query in
           let visible_pages = Knowledge_documents_store.wiki_pages_filtered k in
           if visible_pages = [] then
             H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp list_area) ~theme
               (Say.resolve lang
                  (if String.equal q "" then
                     Say.make ~ko:"위키 페이지가 없습니다" ~en:"No wiki pages"
                   else
                     Say.make ~ko:"필터에 일치하는 위키 페이지 없음"
                       ~en:"No wiki pages match filter"))
           else
             let clusters = Knowledge_documents_store.cluster_wiki_pages visible_pages in
             let sel_slug =
               match Knowledge_documents_store.selected_wiki_page k with
               | Some s -> Some s.slug
               | None -> None
             in
             let rows_acc = ref [] in
             List.iter
               (fun (topic_opt, ps) ->
                 let topic =
                   match topic_opt with
                   | Some t -> t
                   | None -> Say.resolve lang (Say.make ~ko:"일반" ~en:"General")
                 in
                 rows_acc := (`Topic (topic, List.length ps)) :: !rows_acc;
                 List.iter
                   (fun (p : Wire_wiki.wiki_page_summary) ->
                     let is_sel =
                       match sel_slug with
                       | Some sl -> String.equal sl p.slug
                       | None -> false
                     in
                     rows_acc := (`Page (p, is_sel)) :: !rows_acc)
                   ps)
               clusters;
             let arr = Array.of_list (List.rev !rows_acc) in
             let total = Array.length arr in
             let sel_row =
               let found = ref None in
               for i = 0 to total - 1 do
                 match arr.(i) with
                 | `Page (_, true) -> found := Some i
                 | `Page (_, false) | `Topic _ -> ()
               done;
               !found
             in
             let start, _ =
               Table.compute_viewport ~total_rows:total
                 ~viewport_rows:list_area.h ~scroll:k.scroll_offset
                 ~selected:sel_row
             in
             for i = 0 to list_area.h - 1 do
               let idx_row = start + i in
               if idx_row < total then begin
                 let py = list_area.y + i in
                 let r_rect =
                   Rect.make ~x:list_area.x ~y:py ~w:list_area.w ~h:1
                 in
                 let right_edge = Rect.right list_area - pad_r in
                 match arr.(idx_row) with
                 | `Topic (topic, cnt) ->
                     let hdr =
                       Printf.sprintf "%s #%s"
                         (Glyph.to_utf8 Glyph.Expand_open) topic
                     in
                     let cnt_s = Printf.sprintf "(%d)" cnt in
                     H.put_left_right ~grid ~clip:r_rect ~x:(list_area.x + 2)
                       ~right_x:right_edge ~y:py ~min_left:6
                       ~left_style:(H.secondary_style ~theme ~attrs:Attr.bold ())
                       ~right_style:(H.whisper_style ~theme ())
                       ~left:hdr ~right:cnt_s ()
                 | `Page (p, is_sel) ->
                     let left_focused = Model.pane_focused model 0 in
                     let row_bg =
                       if is_sel then
                         H.selected_row_bg ~theme ~focused:left_focused
                       else theme.surface_1
                     in
                     if is_sel then
                       H.paint_selected_row_bg ~grid ~clip:list_area
                         ~row_rect:r_rect ~theme ~focused:left_focused ();
                     let meta =
                       Printf.sprintf "%s%d r%d"
                         (Glyph.to_utf8 Glyph.External_arrow)
                         p.backlink_count p.revision
                     in
                     let tx = list_area.x + 4 in
                     let title_style =
                       H.row_text_style ~theme ~selected:is_sel
                         ~focused:left_focused ~bg:row_bg
                     in
                     H.put_left_right ~grid ~clip:r_rect ~x:tx
                       ~right_x:right_edge ~y:py ~min_left:4
                       ~left_style:title_style
                       ~right_style:(H.whisper_style ~theme ~bg:row_bg ())
                       ~left:p.title ~right:meta ()
               end
             done
       | ( Observed.Loading _
         | Observed.Absent
         | Observed.Unreported
         | Observed.Failed _ ) as obs ->
           H.draw_observed_placeholder ~grid ~rect:(H.pad_content ~bp list_area)
             ~theme ~lang obs);
      if lint_rows > 0 then begin
        let l_rect =
          Rect.make ~x:left_inner.x ~y:!cur_y ~w:left_inner.w ~h:lint_rows
        in
        cur_y := !cur_y + lint_rows;
        let ly = ref l_rect.y and l_bot = Rect.bottom l_rect in
        H.draw_divider ~grid ~rect:l_rect ~y:!ly ~theme ~pad_x ~label:"wiki-lint"
          ();
        incr ly;
        let tx = l_rect.x + pad_x in
        let tw = Int.max 0 (l_rect.w - (2 * pad_x)) in
        match lint_summary with
        | Some (_, dups, orphs) ->
            List.iter
              (fun (d : Wire_wiki.wiki_duplicate_candidate) ->
                if !ly < l_bot then begin
                  Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:tx
                    ~y:!ly ~h:1 ~theme;
                  let txt = Printf.sprintf "dup: %s / %s" d.page_a d.page_b in
                  ignore
                    (H.put_clipped ~grid ~clip:l_rect ~x:(tx + 2) ~y:!ly
                       ~max_w:(Int.max 0 (tw - 2))
                       ~style:(H.status_style ~theme Theme.Status_attention) txt);
                  incr ly
                end)
              dups;
            if orphs <> [] && !ly < l_bot then begin
              Card.draw_left_rail ~tone:Theme.Status_attention grid ~x:tx ~y:!ly
                ~h:1 ~theme;
              let txt =
                Printf.sprintf "orphan: %s"
                  (String.concat ", " (H.safe_take 4 orphs))
              in
              ignore
                (H.put_clipped ~grid ~clip:l_rect ~x:(tx + 2) ~y:!ly
                   ~max_w:(Int.max 0 (tw - 2))
                   ~style:(H.status_style ~theme Theme.Status_attention) txt)
            end
        | None -> ()
      end;
      if log_rows > 0 then begin
        let log_rect =
          Rect.make ~x:left_inner.x ~y:!cur_y ~w:left_inner.w ~h:log_rows
        in
        let ly = ref log_rect.y and l_bot = Rect.bottom log_rect in
        H.draw_divider ~grid ~rect:log_rect ~y:!ly ~theme ~pad_x ~label:"log.md"
          ();
        incr ly;
        let tx = log_rect.x + pad_x in
        let right_e = Rect.right log_rect - pad_x in
        List.iter
          (fun (e : Wire_wiki.wiki_log_entry) ->
            if !ly < l_bot then begin
              let age = H.format_age ~now_unix e.written_at_unix in
              let line = Printf.sprintf "r%d %s %s" e.revision e.action e.page in
              H.put_left_right ~grid ~clip:log_rect ~x:tx ~right_x:right_e
                ~y:!ly ~min_left:4 ~left_style:(H.secondary_style ~theme ())
                ~right_style:(H.whisper_style ~theme ()) ~left:line ~right:age ();
              incr ly
            end)
          (H.safe_take (log_rows - 1) log_entries)
      end
    end;
    draw_wiki_preview ~show_inline_rail:frame.inline_rail ~zoomed:false
      ~scroll:k.detail_scroll_offset ~grid ~cache ~rect:right_rect ~theme ~bp
      ~lang ~k ~focused:(Model.pane_focused model 1)
