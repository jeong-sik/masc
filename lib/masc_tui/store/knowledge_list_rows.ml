open Masc_tui_core
module Table = Masc_tui_ui.Table

let artifact_columns =
  let column = Table.column in
  [
    column "chk" ~header:(Say.literal "✓") ~priority:0 ~min_width:2 ~max_width:3
      ~weight:1 ~align:Table.Center;
    column "name" ~header:(Say.make ~ko:"이름" ~en:"Name")
      ~priority:0 ~min_width:14 ~weight:3;
    column "fmt" ~header:(Say.make ~ko:"형식" ~en:"Fmt")
      ~priority:1 ~min_width:6 ~max_width:9 ~weight:1;
    column "size" ~header:(Say.make ~ko:"크기" ~en:"Size")
      ~priority:2 ~min_width:7 ~max_width:10 ~weight:1 ~align:Table.Right;
    column "producer" ~header:(Say.make ~ko:"생성자" ~en:"Producer")
      ~priority:3 ~min_width:10 ~max_width:16 ~weight:1;
  ]

let shown (m : Model.t) =
  let bp = Surface_frame.ui_bp m in
  let body = Surface_frame.ui_body_rect m in
  let inside = Surface_frame.ui_card_inner in
  match m.knowledge.active_tab with
  | Nav.Knowledge_board ->
      let feed = inside (Knowledge_panes.board ~bp body m).list in
      (Knowledge_panes.board_feed feed m.knowledge).posts.h
  | Nav.Knowledge_wiki ->
      let tree = inside (Knowledge_panes.wiki ~bp body m).aside in
      (Knowledge_panes.wiki_tree tree m.knowledge).pages.h
  | Nav.Knowledge_artifacts ->
      Surface_frame.table_rows ~bp
        (inside (Knowledge_panes.artifacts ~bp body m).panes.list)
        artifact_columns
  | Nav.Knowledge_memory -> Surface_frame.estimated_viewport_rows m
  | Nav.Knowledge_studio -> 0
