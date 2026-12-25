open Masc_tui_core
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

let draw_pills ~(model : Model.t) ~grid ~rect ~theme =
  let infra = model.infra in
  let mode = infra.code.right_mode in
  let query = infra.filter_query in
  let filter =
    if String.equal (String.trim query) "" then []
    else
      [
        {
          H.label = "/" ^ query;
          active = true;
          tone = Some Theme.Status_active;
          glyph = None;
        };
      ]
  in
  ignore
    (H.draw_pills ~grid ~rect ~theme
       ~right_hint:
         (Say.resolve model.lang
            (Say.make ~ko:"[p] 파일 찾기 · [f] 코드 검색 · [v] Git · [y] 복사"
               ~en:"[p] Find · [f] Search · [v] Git · [y] Copy"))
       ({
          H.label = "[s] " ^ Wire_infra.workspace_scope_label infra.code.scope;
          active = true;
          tone = Some Theme.Status_active;
          glyph = Some Glyph.Live_healthy;
        }
       :: {
            H.label =
              "[v] "
              ^ Say.resolve model.lang (Infra_store.code_right_mode_label mode);
            active =
              not (Infra_store.equal_code_right_mode mode Infra_store.Code_file);
            tone = Some Theme.Status_ai;
            glyph = None;
          }
       :: filter)
      : int)

(* {1 The left side: the tree, or the changed files under review} *)

let draw_tree ~(model : Model.t) ~grid ~(rect : Rect.t) ~theme ~bp =
  let code = model.infra.code in
  match Infra_store.visible_code_tree_nodes model.infra with
  | [] ->
      H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp rect) ~theme
        (Say.resolve model.lang
           (if code.tree_loaded then
              Say.make ~ko:"일치하는 파일/디렉터리 없음"
                ~en:"No matching files or directories"
            else
              Say.make ~ko:"작업 공간 트리 불러오는 중…"
                ~en:"Loading workspace tree…"))
  | _ :: _ as nodes ->
      let focused = Pane_focus.pane_focused model 0 in
      H.draw_selectable_rows ~grid ~rect ~theme ~focused
        ~scroll:code.tree_scroll_offset ~selected:code.tree_selected_index nodes
        ~draw:(fun
            ~line ~bg ~selected (node : Wire_infra.workspace_tree_node) ->
          let style =
            if node.has_children && not selected then
              H.accent_style ~theme ~bg ()
            else H.row_text_style ~theme ~selected ~focused ~bg
          in
          let caret =
            if not node.has_children then "  "
            else if Infra_store.String_set.mem node.path code.expanded_dirs then
              Glyph.to_utf8 Glyph.Expand_open ^ " "
            else Glyph.to_utf8 Glyph.Expand_closed ^ " "
          in
          let indent = String.make (Int.min 12 (Int.max 0 node.depth * 2)) ' ' in
          ignore
            (H.put_clipped ~grid ~clip:line ~x:(line.x + 2) ~y:line.y
               ~max_w:(line.w - 4) ~style
               (indent ^ caret ^ node.label)
              : int))

let draw_left ~(model : Model.t) ~cache ~grid ~rect ~theme ~bp =
  let reviewing = Infra_store.code_review_active model.infra in
  let title, hotkey =
    if reviewing then
      ( Say.make ~ko:"바뀐 파일" ~en:"Changed Files",
        Say.make ~ko:"[</>] 파일 · [Enter] 열기" ~en:"[</>] File · [Enter] Open" )
    else
      ( Say.make ~ko:"작업 공간 트리" ~en:"Workspace Tree",
        Say.make ~ko:"[Enter] 열기 · [s] 범위" ~en:"[Enter] Open · [s] Scope" )
  in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec
         ~focused:(Pane_focus.pane_focused model 0)
         ~subtitle:(Wire_infra.workspace_scope_label model.infra.code.scope)
         ~hotkey:(Say.resolve model.lang hotkey)
         (Say.resolve model.lang title))
  in
  if not (Rect.is_empty inner) then
    if reviewing then
      Screen_code_review.draw_changes ~model ~grid ~rect:inner ~theme
    else draw_tree ~model ~grid ~rect:inner ~theme ~bp

(* {1 The right side} *)

let subtitle ~(model : Model.t) =
  let infra = model.infra in
  let code = infra.code in
  match code.right_mode with
  | Infra_store.Code_file ->
      Option.map
        (fun (file : Wire_infra.workspace_file_content) -> file.path)
        (Infra_store.open_file_for_current infra)
  | Infra_store.Code_search_results ->
      Option.map
        (fun (found : Wire_infra.workspace_search_result) ->
          Printf.sprintf "/%s (%d)" found.query (List.length found.matches))
        (Infra_store.code_answer infra code.search_result)
  | Infra_store.Code_lsp_results ->
      Option.map (Code_answers_view.asked_label ~lang:model.lang) code.lsp_asked
  | Infra_store.Code_git_status | Infra_store.Code_git_branches
  | Infra_store.Code_git_worktrees | Infra_store.Code_git_blame
  | Infra_store.Code_git_log | Infra_store.Code_review ->
      Some (Wire_infra.workspace_scope_label code.scope)

(* A Keeper's open file can be asked about ([q], the name picker) and outlined
   ([o]). *)
let asks_names (code : Infra_store.code_state) =
  Infra_store.equal_code_right_mode code.right_mode Infra_store.Code_file
  &&
  match code.scope with
  | Wire_infra.Ws_keeper _ -> true
  | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> false

let hotkey ~(model : Model.t) =
  let zoomed = Model.is_zoomed_active model in
  if Infra_store.code_review_active model.infra then
    Say.make ~ko:"[{/}] 덩어리 · [Enter] 이 줄 열기 · [v] Git"
      ~en:"[{/}] Hunk · [Enter] Open line · [v] Git"
  else
    match (asks_names model.infra.code, zoomed) with
    | true, true ->
        Say.make ~ko:"[↑↓] 줄 · [q] 이름 묻기 · [o] 개요 · [z/Esc] 확대 해제"
          ~en:"[↑↓] Line · [q] Ask a name · [o] Outline · [z/Esc] Unzoom"
    | true, false ->
        Say.make ~ko:"[q] 이름 묻기 · [o] 개요 · [Tab] 줄 · [z] 확대"
          ~en:"[q] Ask a name · [o] Outline · [Tab] Lines · [z] Zoom"
    | false, true ->
        Say.make ~ko:"[↑↓] 스크롤 · [y] 복사 · [z/Esc] 확대 해제"
          ~en:"[↑↓] Scroll · [y] Copy · [z/Esc] Unzoom"
    | false, false ->
        Say.make ~ko:"[Tab] 스크롤 · [z] 확대" ~en:"[Tab] Scroll · [z] Zoom"

let draw_right ~(model : Model.t) ~cache ~grid ~rect ~theme ~bp =
  let mode = model.infra.code.right_mode in
  let focused = Pane_focus.detail_pane_focused ~detail_index:1 model in
  let inner =
    Card.draw ~cache grid ~rect ~theme
      (H.card_spec ?subtitle:(subtitle ~model) ~focused
         ~hotkey:(Say.resolve model.lang (hotkey ~model))
         (Say.resolve model.lang (Infra_store.code_right_mode_label mode)))
  in
  let { Rect.x; y; w; h } = H.pad_content ~bp inner in
  if w > 0 && h > 0 then
    let pane =
      {
        Code_pane.model;
        grid;
        theme;
        focused;
        header = Rect.make ~x ~y ~w ~h:1;
        body = Rect.make ~x ~y:(y + 1) ~w ~h:(h - 1);
      }
    in
    match mode with
    | Infra_store.Code_file -> Code_file_view.draw ~cache pane
    | Infra_store.Code_search_results -> Code_answers_view.draw_search pane
    | Infra_store.Code_lsp_results -> Code_answers_view.draw_language_server pane
    | Infra_store.Code_git_status -> Code_git_view.draw_status pane
    | Infra_store.Code_git_branches -> Code_git_view.draw_branches pane
    | Infra_store.Code_git_worktrees -> Code_git_view.draw_worktrees pane
    | Infra_store.Code_git_blame -> Code_git_view.draw_blame pane
    | Infra_store.Code_git_log -> Code_git_view.draw_log pane
    | Infra_store.Code_review ->
        Screen_code_review.draw_diff ~model ~grid ~hdr_rect:pane.header
          ~vis_rect:pane.body ~theme

let render_code ~(model : Model.t) ~cache ~(rect : Rect.t) ~theme ~bp grid =
  let bar, body =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ bar; body ] -> (bar, body)
    | _ -> (Rect.empty, rect)
  in
  let left, right =
    if Model.is_zoomed_active model then (Rect.empty, body)
    else
      Layout.adaptive_split_2 ~stack_on_compact:true
        ~left_ratio:
          (Sidebar_layout.effective_split_ratio_for_width ~total_w:body.w
             ~base:0.32 model)
        ~top_ratio:0.42 bp body
  in
  draw_pills ~model ~grid ~rect:bar ~theme;
  draw_left ~model ~cache ~grid ~rect:left ~theme ~bp;
  draw_right ~model ~cache ~grid ~rect:right ~theme ~bp
