open Masc_tui_core
open Masc_tui_term
open Masc_tui_store
module H = Domain_helpers

let draw_doc_tab_strip ~grid ~(rect : Rect.t) ~(theme : Theme.t) ~lang
    ~(tab : Nav.knowledge_tab) (k : Knowledge_state.t) =
  if Rect.is_empty rect then ()
  else
    let open_tabs = Knowledge_documents_store.open_doc_tabs_for tab k in
    match open_tabs with
    | [] -> ()
    | _ :: _ ->
        let total = List.length open_tabs in
        let active_tab = Knowledge_documents_store.active_doc_tab_for tab k in
        let active_idx =
          let rec find i = function
            | [] -> 0
            | key :: rest ->
                if Option.equal Knowledge_state.equal_doc_tab_key active_tab (Some key)
                then i
                else find (i + 1) rest
          in
          find 0 open_tabs
        in
        let hint_budget = if rect.w >= 36 then (rect.w / 3) + 4 else 2 in
        let pill_budget = Int.max 12 (rect.w - hint_budget) in
        let max_label_w =
          let per_tab = Int.max 4 ((pill_budget / Int.max 1 total) - 6) in
          Int.min 20 per_tab
        in
        let slot_w = max_label_w + 6 in
        let visible_cap = Int.max 1 (pill_budget / Int.max 1 slot_w) in
        let start_idx =
          if total <= visible_cap then 0
          else
            Int.max 0
              (Int.min (total - visible_cap) (active_idx - visible_cap + 1))
        in
        let pills =
          open_tabs
          |> List.mapi (fun idx key -> (idx, key))
          |> List.filter (fun (idx, _) -> idx >= start_idx)
          |> List.map (fun (idx, key) ->
                 let is_active =
                   Option.equal Knowledge_state.equal_doc_tab_key active_tab
                     (Some key)
                 in
                 let raw_label = Knowledge_documents_store.doc_tab_label k key in
                 let fitted =
                   Grapheme.truncate_to_width ~max_width:max_label_w
                     (H.sanitize_single_line raw_label)
                 in
                 let label = Printf.sprintf "%d:%s" (idx + 1) fitted in
                 let tone =
                   match key with
                   | Knowledge_state.Tab_wiki _ ->
                       if is_active then Some Theme.Status_active else None
                   | Knowledge_state.Tab_artifact _ ->
                       if is_active then Some Theme.Status_ok else None
                 in
                 { H.label; active = is_active; tone; glyph = None })
        in
        let right_hint =
          Printf.sprintf "%d/%d · %s" total Knowledge_state.max_open_doc_tabs
            (Say.resolve lang
               (Say.make ~ko:"( / ) 탭 · w 닫기" ~en:"( / ) Tab · w Close"))
        in
        ignore (H.draw_pills ~grid ~rect ~theme ~right_hint pills)
