open Masc_tui_core
open Masc_tui_protocol

let board ~bp = Pane_split.tab ~bp ~beside:0.48 ~over:0.54

type board_feed = {
  hearths : Rect.t;
  rule : Rect.t;
  unread : Rect.t;
  posts : Rect.t;
}

let row_if shown rect = Rect.split_v rect ~top_h:(if shown then 1 else 0)

let board_feed (inner : Rect.t) (k : Knowledge_state.t) =
  let partly_read =
    match Observed.to_option k.board with
    | Some { Wire_board.unreadable_sources = _ :: _; _ } -> true
    | Some { Wire_board.unreadable_sources = []; _ } | None -> false
  in
  let hearths, rest = row_if (inner.h >= 4) inner in
  let rule, rest = row_if (inner.h >= 6) rest in
  let unread, posts = row_if partly_read rest in
  { hearths; rule; unread; posts }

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

type wiki_tree = {
  pages : Rect.t;
  lint : Rect.t;
  log : Rect.t;
}

(* Each under a heading of its own. *)
let lint_max_rows = 3
let log_max_rows = 4

let wiki_tree (inner : Rect.t) knowledge =
  let lint_rows =
    match Knowledge_documents_store.wiki_lint knowledge with
    | Some { tally; duplicates; orphans }
      when (tally.duplicates > 0 || tally.orphans > 0) && inner.h >= 10 ->
        let orphan_rows = match orphans with [] -> 0 | _ :: _ -> 1 in
        Int.min lint_max_rows (1 + List.length duplicates + orphan_rows)
    | Some _ | None -> 0
  in
  let log_rows =
    match Knowledge_documents_store.wiki_log_entries knowledge with
    | _ :: _ as entries when inner.h >= 8 ->
        Int.min log_max_rows (1 + List.length entries)
    | _ :: _ | [] -> 0
  in
  let pages, below = Rect.split_v inner ~top_h:(inner.h - lint_rows - log_rows) in
  let lint, log = Rect.split_v below ~top_h:lint_rows in
  { pages; lint; log }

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
