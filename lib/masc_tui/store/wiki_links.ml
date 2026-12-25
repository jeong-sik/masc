open Masc_tui_core
open Masc_tui_protocol

(* The page the selected body link of the shown wiki page goes to, when the
   server resolved that link to an existing page. *)
let wiki_selected_link_target (k : Knowledge_state.t) =
  match Knowledge_documents_store.selected_wiki_slug k with
  | None -> None
  | Some slug -> (
      match
        ( Knowledge_documents_store.selected_wiki_link ~slug k,
          Observed.to_option (Knowledge_documents_store.wiki_page_for ~slug k) )
      with
      | Some link, Some detail ->
          List.find_map
            (fun (raw, target) ->
              if String.equal raw link then Some (link, target) else None)
            (Knowledge_documents_store.wiki_page_links detail)
      | (Some _ | None), _ -> None)

(* Selects the next or previous body link to an existing wiki page, in the
   order the rendered page shows them. With no link selected, it starts from
   the links in view. The scroll moves only when the link is out of view. *)
let step_wiki_link ~now ~delta (m : Model.t) =
  let k = m.knowledge in
  let page =
    Option.bind (Knowledge_documents_store.selected_wiki_slug k) (fun slug ->
      Option.map (fun detail -> slug, detail)
        (Observed.to_option (Knowledge_documents_store.wiki_page_for ~slug k)))
  in
  let bp = Surface_frame.ui_bp m in
  let size =
    Knowledge_panes.wiki ~bp (Surface_frame.ui_body_rect m) m
    |> Knowledge_scroll_limits.wiki_page_markdown_rect ~bp
    |> Option.map (fun (r : Rect.t) -> (r.w, r.h))
  in
  match (page, size) with
  | Some (slug, (detail : Wire_wiki.wiki_page_detail)), Some (width, height)
    ->
      let theme = Theme.of_preset m.theme_preset in
      let lines =
        Masc_tui_ui.Markdown.render_lines ~theme ~width
          ~embeds:(Knowledge_documents_store.wiki_markdown_embeds ~lang:m.lang k detail)
          detail.body_markdown
      in
      let page_links = Knowledge_documents_store.wiki_page_links detail in
      let links =
        Masc_tui_ui.Markdown.link_first_lines lines
        |> List.filter (fun (uri, _) ->
               List.exists (fun (raw, _) -> String.equal raw uri) page_links)
        |> Array.of_list
      in
      let count = Array.length links in
      if count = 0 then
        ( Model.with_toast ~now ~level:Model.Toast_info
            (Say.make ~ko:"이 문서에는 다른 Wiki 페이지로 연결된 링크가 없습니다"
               ~en:"No links to other Wiki pages on this page")
            m,
          [] )
      else
        let max_scroll = Int.max 0 (List.length lines - height) in
        let scroll = Int.min max_scroll k.detail_scroll_offset in
        let current =
          Option.bind (Knowledge_documents_store.selected_wiki_link ~slug k) (fun uri ->
              Array.find_index (fun (seen, _) -> String.equal seen uri) links)
        in
        let index =
          match current with
          | Some i -> Int.max 0 (Int.min (count - 1) (i + delta))
          | None when delta > 0 ->
              Option.value ~default:0
                (Array.find_index (fun (_, line) -> line >= scroll) links)
          | None ->
              let rec last_in_view i =
                if i < 0 then count - 1
                else if snd links.(i) < scroll + height then i
                else last_in_view (i - 1)
              in
              last_in_view (count - 1)
        in
        let uri, line = links.(index) in
        let detail_scroll_offset =
          if line >= scroll && line < scroll + height then scroll
          else Int.min max_scroll line
        in
        let knowledge =
          {
            (Knowledge_documents_store.select_wiki_link ~slug (Some uri) k) with
            detail_scroll_offset;
          }
        in
        ({ m with knowledge }, [])
  | (Some _ | None), (Some _ | None) -> (m, [])

let wiki_link_back_knowledge (m : Model.t) =
  if not (Pane_focus.is_wiki_detail_active m) then None
  else
    Option.bind (Knowledge_documents_store.selected_wiki_slug m.knowledge)
      (fun slug -> Knowledge_documents_store.wiki_link_back ~slug m.knowledge)

let wiki_link_back_ready m = Option.is_some (wiki_link_back_knowledge m)

(* The restored scroll is clamped: the card may have been resized since. *)
let wiki_link_back (m : Model.t) =
  match wiki_link_back_knowledge m with
  | Some knowledge ->
      let next = { m with knowledge } in
      let detail_scroll_offset =
        Int.min
          (Knowledge_scroll_limits.knowledge_detail_max_scroll next)
          knowledge.detail_scroll_offset
      in
      let next =
        { next with knowledge = { knowledge with detail_scroll_offset } }
      in
      (next, View_fetches.fetches_for_current_view next)
  | None -> (m, [])
