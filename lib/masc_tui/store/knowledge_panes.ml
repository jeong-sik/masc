open Masc_tui_core

let board ~bp = Pane_split.tab ~bp ~beside:0.48 ~over:0.54

let memory ~bp rect (m : Model.t) =
  let k = m.knowledge in
  let diagram_open =
    Option.fold k.memory_diagram ~none:false
      ~some:(Knowledge_memory_store.memory_diagram_matches_scope
               ~keeper_opt:k.memory_diff_keeper)
  in
  if diagram_open then
    let bar, detail = Pane_split.under_bar rect in
    { Pane_split.bar; list = Rect.empty; detail }
  else Pane_split.tab ~bp ~beside:0.48 ~over:0.48 rect m

type artifacts = {
  doc_tabs : Rect.t;
  panes : Pane_split.t;
}

let artifacts ~bp (rect : Rect.t) (m : Model.t) =
  let bar, body = Pane_split.under_bar rect in
  let doc_tabs, body =
    Rect.split_v body
      ~top_h:
        (if
           rect.h >= Wiki_card_layout.doc_tab_strip_min_h
           && Knowledge_documents_store.has_open_doc_tabs_for
                Nav.Knowledge_artifacts m.knowledge
         then 1
         else 0)
  in
  let list, detail = Pane_split.list_and_detail ~bp ~beside:0.44 ~over:0.48 body m in
  { doc_tabs; panes = { bar; list; detail } }

let wiki ~bp rect (m : Model.t) =
  Wiki_card_layout.frame bp rect ~split_ratio_delta:m.nav.split_ratio_delta
    ~show_tab_strip:
      (Knowledge_documents_store.has_open_doc_tabs_for Nav.Knowledge_wiki m.knowledge)
    ~zoomed:(Model.is_zoomed_active m)

let in_focus_order ~bp rect (m : Model.t) =
  let both (panes : Pane_split.t) = [ panes.list; panes.detail ] in
  match m.knowledge.active_tab with
  | Nav.Knowledge_board -> both (board ~bp rect m)
  | Nav.Knowledge_wiki ->
      let frame = wiki ~bp rect m in
      [ frame.aside; frame.preview ]
  | Nav.Knowledge_artifacts -> both (artifacts ~bp rect m).panes
  | Nav.Knowledge_memory -> both (memory ~bp rect m)
  | Nav.Knowledge_studio -> [ rect ]
