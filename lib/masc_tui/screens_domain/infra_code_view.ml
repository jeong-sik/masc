open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

let cached_code_lexer_mu = Stdlib.Mutex.create ()
let cached_code_lexer_rows :
    (string * string * string * Code_lexer.segment list list) option ref =
  ref None

let cached_rows_of_source ~(path : string) ~(revision : string) ~(content : string) =
  match
    Stdlib.Mutex.protect cached_code_lexer_mu (fun () -> !cached_code_lexer_rows)
  with
  | Some (p, r, c, rows)
    when String.equal p path && String.equal r revision && c == content ->
      rows
  | Some _ | None ->
      let lang_opt = Code_lexer.language_of_path path in
      let rows = Code_lexer.rows_of_source ~language:lang_opt content in
      Stdlib.Mutex.protect cached_code_lexer_mu (fun () ->
          cached_code_lexer_rows := Some (path, revision, content, rows));
      rows

let workspace_scope_label = Wire_infra.workspace_scope_label

let lsp_question_label = function
  | Wire_infra.Lsp_definition -> Say.make ~ko:"정의" ~en:"Definition"
  | Wire_infra.Lsp_hover -> Say.make ~ko:"설명" ~en:"Hover"
  | Wire_infra.Lsp_references -> Say.make ~ko:"참조" ~en:"References"

let lsp_asked_label ~lang = function
  | Wire_infra.Lsp_at (request : Wire_infra.lsp_request) ->
      Printf.sprintf "%s · %s (%s)"
        (Say.resolve lang (lsp_question_label request.question))
        request.symbol
        (Say.resolve lang
           (Say.make
              ~ko:(Printf.sprintf "%d행" request.line)
              ~en:(Printf.sprintf "line %d" request.line)))
  | Wire_infra.Lsp_outline { path; _ } ->
      Printf.sprintf "%s · %s"
        (Say.resolve lang (Say.make ~ko:"개요" ~en:"Outline"))
        (H.sanitize_single_line path)

(* One mark per family of kinds: what a reader scans for in an outline is
   where the functions, the types and the modules are. *)
let lsp_symbol_mark = function
  | Wire_infra.Symbol_function | Wire_infra.Symbol_method
  | Wire_infra.Symbol_constructor | Wire_infra.Symbol_operator ->
      "ƒ"
  | Wire_infra.Symbol_class | Wire_infra.Symbol_interface | Wire_infra.Symbol_struct
  | Wire_infra.Symbol_enum | Wire_infra.Symbol_type_parameter ->
      "τ"
  | Wire_infra.Symbol_module | Wire_infra.Symbol_namespace | Wire_infra.Symbol_package
  | Wire_infra.Symbol_file ->
      "M"
  | Wire_infra.Symbol_variable | Wire_infra.Symbol_field | Wire_infra.Symbol_property
  | Wire_infra.Symbol_constant | Wire_infra.Symbol_enum_member | Wire_infra.Symbol_key
  | Wire_infra.Symbol_event ->
      "v"
  | Wire_infra.Symbol_string | Wire_infra.Symbol_number | Wire_infra.Symbol_boolean
  | Wire_infra.Symbol_array | Wire_infra.Symbol_object | Wire_infra.Symbol_null ->
      "·"
  | Wire_infra.Symbol_other _ -> "?"

let render_code ~(model : Model.t) ~cache ~(rect : Rect.t) ~(theme : Theme.t)
    ~bp grid =
  let lang = model.lang in
  let inf = model.infra in
  let code = inf.code in
  let bar_rect, body_rect =
    match Layout.split_v rect [ Layout.Fixed 1; Layout.Flex 1 ] with
    | [ a; b ] -> (a, b)
    | _ -> (Rect.empty, rect)
  in
  let scope_lbl = "[s] " ^ workspace_scope_label code.scope in
  let mode_lbl =
    "[v] " ^ Say.resolve lang (Infra_store.code_right_mode_label code.right_mode)
  in
  let pills =
    [
      {
        H.label = scope_lbl;
        active = true;
        tone = Some Theme.Status_active;
        glyph = Some Glyph.Live_healthy;
      };
      {
        H.label = mode_lbl;
        active =
          not
            (Infra_store.equal_code_right_mode code.right_mode
               Infra_store.Code_file);
        tone = Some Theme.Status_ai;
        glyph = None;
      };
    ]
    @
    if String.equal (String.trim inf.filter_query) "" then []
    else
      [
        {
          H.label = "/" ^ inf.filter_query;
          active = true;
          tone = Some Theme.Status_active;
          glyph = None;
        };
      ]
  in
  ignore
    (H.draw_pills ~grid ~rect:bar_rect ~theme
       ~right_hint:
         (Say.resolve lang
            (Say.make ~ko:"[p] 파일 찾기 · [f] 코드 검색 · [v] Git · [y] 복사"
               ~en:"[p] Find · [f] Search · [v] Git · [y] Copy"))
       pills);
  let left_rect, right_rect =
    if Model.is_zoomed_active model then
      (Rect.empty, body_rect)
    else
      let left_ratio =
        Sidebar_layout.effective_split_ratio_for_width ~total_w:body_rect.w ~base:0.32
          model
      in
      Layout.adaptive_split_2 ~stack_on_compact:true ~left_ratio
        ~top_ratio:0.42 bp body_rect
  in
  let reviewing = Infra_store.code_review_active inf in
  let left_inner =
    Card.draw ~cache grid ~rect:left_rect ~theme
      (H.card_spec ~focused:(Pane_focus.pane_focused model 0)
         ~subtitle:(workspace_scope_label code.scope)
         ~hotkey:
           (Say.resolve lang
              (if reviewing then
                 Say.make ~ko:"[</>] 파일 · [Enter] 열기" ~en:"[</>] File · [Enter] Open"
               else
                 Say.make ~ko:"[Enter] 열기 · [s] 범위" ~en:"[Enter] Open · [s] Scope"))
         (Say.resolve lang
            (if reviewing then Say.make ~ko:"바뀐 파일" ~en:"Changed Files"
             else Say.make ~ko:"작업 공간 트리" ~en:"Workspace Tree")))
  in
  if reviewing && not (Rect.is_empty left_inner) then
    Screen_code_review.draw_changes ~model ~grid ~rect:left_inner ~theme
  else if not (Rect.is_empty left_inner) then begin
    let nodes = Infra_store.visible_code_tree_nodes inf in
    if nodes = [] then
      H.draw_empty_notice ~grid ~rect:(H.pad_content ~bp left_inner) ~theme
        (if code.tree_loaded then
           Say.resolve lang
             (Say.make ~ko:"일치하는 파일/디렉터리 없음"
                ~en:"No matching files or directories")
         else
           Say.resolve lang
             (Say.make ~ko:"작업 공간 트리 불러오는 중…"
                ~en:"Loading workspace tree…"))
    else
      let total = List.length nodes in
      let sel = Text_util.clamp_index total code.tree_selected_index in
      let start_i, _ =
        Table.compute_viewport ~total_rows:total ~viewport_rows:left_inner.h
          ~scroll:code.tree_scroll_offset ~selected:(Some sel)
      in
      let y = ref left_inner.y and bot = Rect.bottom left_inner in
      List.iteri
        (fun local_i (nd : Wire_infra.workspace_tree_node) ->
          let idx = start_i + local_i in
          if !y < bot then begin
            let is_sel = Int.equal idx sel in
            let tree_focused = Pane_focus.pane_focused model 0 in
            let row_rect =
              Rect.make ~x:left_inner.x ~y:!y ~w:left_inner.w ~h:1
            in
            let row_bg =
              if is_sel then H.selected_row_bg ~theme ~focused:tree_focused
              else theme.surface_1
            in
            if is_sel then
              H.paint_selected_row_bg ~grid ~clip:left_inner ~row_rect ~theme
                ~focused:tree_focused ();
            let indent = String.make (Int.max 0 (Int.min 12 (nd.depth * 2))) ' ' in
            let caret =
              if nd.has_children then
                if Infra_store.String_set.mem nd.path code.expanded_dirs then
                  Glyph.to_utf8 Glyph.Expand_open ^ " "
                else Glyph.to_utf8 Glyph.Expand_closed ^ " "
              else "  "
            in
            let st =
              if is_sel then
                H.row_text_style ~theme ~selected:true ~focused:tree_focused
                  ~bg:row_bg
              else if nd.has_children then
                H.accent_style ~theme ~bg:row_bg ()
              else H.text_style ~theme ~bg:row_bg ()
            in
            ignore
              (H.put_clipped ~grid ~clip:row_rect ~x:(left_inner.x + 2) ~y:!y
                 ~max_w:(Int.max 0 (left_inner.w - 4))
                 ~style:st (indent ^ caret ^ nd.label));
            incr y
          end)
        (List.drop start_i nodes)
  end;
  let right_subtitle =
    match code.right_mode with
    | Infra_store.Code_file -> (
        match Infra_store.open_file_for_current inf with
        | Some f -> Some f.path
        | None -> None)
    | Infra_store.Code_search_results -> (
        match Observed.to_option code.search_result with
        | Some (sc, res) when Wire_infra.equal_workspace_scope sc code.scope ->
            Some (Printf.sprintf "/%s (%d)" res.query (List.length res.matches))
        | Some _ | None -> None)
    | Infra_store.Code_lsp_results ->
        Option.map (lsp_asked_label ~lang) code.lsp_asked
    | Infra_store.Code_git_status
    | Infra_store.Code_git_branches
    | Infra_store.Code_git_worktrees
    | Infra_store.Code_git_blame
    | Infra_store.Code_git_log
    | Infra_store.Code_review ->
        Some (workspace_scope_label code.scope)
  in
  (* A Keeper's open file can be asked about ([q], the name picker) and
     outlined ([o]). *)
  let asks_names =
    Infra_store.equal_code_right_mode code.right_mode Infra_store.Code_file
    &&
    match code.scope with
    | Wire_infra.Ws_keeper _ -> true
    | Wire_infra.Ws_project | Wire_infra.Ws_repo _ -> false
  in
  let right_inner =
    Card.draw ~cache grid ~rect:right_rect ~theme
      (H.card_spec ?subtitle:right_subtitle
         ~focused:(Pane_focus.detail_pane_focused ~detail_index:1 model)
         ~hotkey:
           (Say.resolve lang
              (if reviewing then
                 Say.make ~ko:"[{/}] 덩어리 · [Enter] 이 줄 열기 · [v] Git"
                   ~en:"[{/}] Hunk · [Enter] Open line · [v] Git"
               else if asks_names && Model.is_zoomed_active model then
                 Say.make ~ko:"[↑↓] 줄 · [q] 이름 묻기 · [o] 개요 · [z/Esc] 확대 해제"
                   ~en:"[↑↓] Line · [q] Ask a name · [o] Outline · [z/Esc] Unzoom"
               else if asks_names then
                 Say.make ~ko:"[q] 이름 묻기 · [o] 개요 · [Tab] 줄 · [z] 확대"
                   ~en:"[q] Ask a name · [o] Outline · [Tab] Lines · [z] Zoom"
               else if Model.is_zoomed_active model then
                 Say.make ~ko:"[↑↓] 스크롤 · [y] 복사 · [z/Esc] 확대 해제"
                   ~en:"[↑↓] Scroll · [y] Copy · [z/Esc] Unzoom"
               else
                 Say.make ~ko:"[Tab] 스크롤 · [z] 확대"
                   ~en:"[Tab] Scroll · [z] Zoom"))
         (Say.resolve lang (Infra_store.code_right_mode_label code.right_mode)))
  in
  let rc = H.pad_content ~bp right_inner in
  if not (Rect.is_empty rc) then begin
    let hdr_rect = Rect.make ~x:rc.x ~y:rc.y ~w:rc.w ~h:1 in
    let vis_rect =
      Rect.make ~x:rc.x ~y:(rc.y + 1) ~w:rc.w ~h:(Int.max 0 (rc.h - 1))
    in
    let draw_plain_scrolled ~scroll (lines : (Theme.status_token option * string) list) =
      let total = List.length lines in
      let vis_h = Int.max 1 vis_rect.h in
      let max_skip = Int.max 0 (total - vis_h) in
      let skip = Int.min max_skip (Int.max 0 scroll) in
      let y = ref vis_rect.y and bot = Rect.bottom vis_rect in
      List.iter
        (fun (tone_opt, txt) ->
          if !y < bot then begin
            let st =
              match tone_opt with
              | Some tone -> H.status_style ~theme tone
              | None -> H.text_style ~theme ()
            in
            ignore
              (H.put_clipped ~grid ~clip:vis_rect ~x:vis_rect.x ~y:!y
                 ~max_w:vis_rect.w ~style:st txt);
            incr y
          end)
        (List.drop skip lines)
    in
    match code.right_mode with
    | Infra_store.Code_file -> (
        match Infra_store.open_file_for_current inf with
        | None ->
            let status, style =
              match code.active_file_path, code.open_file with
              | Some path, Observed.Loading { since_ns; _ } ->
                  let elapsed =
                    Float.max 0.
                      (Clock.Mono.seconds_since model.freshness.last_mono
                         ~since:since_ns)
                  in
                  let spinner =
                    if Chat_live_phase.reduce_motion model then Glyph.Live_working
                    else
                      let fps = Chat_live_phase.animation_frames_per_second in
                      Glyph.Live_working_frame
                        (Int.of_float (mod_float elapsed 1. *. float fps))
                  in
                  let label =
                    Say.resolve lang (Say.make ~ko:"파일 읽는 중" ~en:"Reading file")
                  in
                  ( Printf.sprintf "%s %s · %ds · %s" (Glyph.to_utf8 spinner)
                      label (Int.of_float elapsed) path
                  , H.status_style ~theme ~attrs:Attr.bold Theme.Status_active )
              | Some path, Observed.Failed _ ->
                  let label =
                    Say.resolve lang
                      (Say.make ~ko:"파일 읽기 실패" ~en:"File read failed")
                  in
                  ( label ^ " · " ^ path
                  , H.status_style ~theme ~attrs:Attr.bold Theme.Status_critical )
              | Some path, (Observed.Value _ | Observed.Absent | Observed.Unreported) ->
                  let label =
                    Say.resolve lang
                      (Say.make ~ko:"파일 읽기 미확인" ~en:"File read unconfirmed")
                  in
                  (label ^ " · " ^ path, H.whisper_style ~theme ())
              | None, _ ->
                  ( Say.resolve lang (Say.make ~ko:"파일 미선택" ~en:"No file open")
                  , H.whisper_style ~theme () )
            in
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style status);
            (match code.active_file_path, code.open_file with
            | Some _, (Observed.Failed _ as obs) ->
                H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang obs
            | None, _ ->
                H.draw_empty_notice ~grid ~rect:vis_rect ~theme
                  (Say.resolve lang
                     (Say.make
                        ~ko:"왼쪽 트리에서 파일을 선택하거나 [p]로 검색하세요"
                        ~en:"Select a file from the tree or press [p] to fuzzy-find"))
            | Some _, (Observed.Loading _ | Observed.Value _ | Observed.Absent | Observed.Unreported) ->
                ())
        | Some f ->
            let rows =
              cached_rows_of_source ~path:f.path ~revision:f.revision
                ~content:f.content
            in
            let total = List.length rows in
            let freshness, style =
              if Observed.is_stale code.open_file then
                ( Say.resolve lang (Say.make ~ko:"마지막 조회 · " ~en:"Last read · ")
                , H.status_style ~theme ~attrs:Attr.bold Theme.Status_attention )
              else ("", H.accent_style ~theme ~attrs:Attr.bold ())
            in
            let hdr_txt =
              Printf.sprintf "%s%s · %d lines · rev %s" freshness f.path total
                (H.short_hash ~len:10 f.revision)
            in
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style
                 hdr_txt);
            if not (Rect.is_empty vis_rect) then begin
              let gutter_w =
                Int.max 4 (String.length (Int.to_string (Int.max 1 total)) + 1)
              in
              let vis_h = Int.max 1 vis_rect.h in
              let max_skip = Int.max 0 (total - vis_h) in
              let skip = Int.min max_skip (Int.max 0 code.file_scroll_offset) in
              let bg = Color.of_rgb theme.surface_1 in
              let code_x = vis_rect.x + gutter_w + 1 in
              let code_w = Int.max 0 (vis_rect.w - gutter_w - 1) in
              let focused = Pane_focus.detail_pane_focused ~detail_index:1 model in
              List.iteri
                (fun local_i segs ->
                  let py = vis_rect.y + local_i in
                  if py < Rect.bottom vis_rect then begin
                    let lnum =
                      Printf.sprintf "%*d " (gutter_w - 1) (skip + local_i + 1)
                    in
                    (* The cursor's row is painted as the File inspector
                       paints its target line. *)
                    let lnum_style, row_bg =
                      if Int.equal (skip + local_i) code.file_cursor_line then begin
                        let row_rect =
                          Rect.make ~x:vis_rect.x ~y:py ~w:vis_rect.w ~h:1
                        in
                        H.paint_selected_row_bg ~grid ~clip:vis_rect ~row_rect ~theme
                          ~focused ();
                        let rgb = H.selected_row_bg ~theme ~focused in
                        (H.whisper_style ~theme ~bg:rgb (), Color.of_rgb rgb)
                      end
                      else (H.whisper_style ~theme (), bg)
                    in
                    ignore
                      (H.put_clipped ~grid ~clip:vis_rect ~x:vis_rect.x ~y:py
                         ~max_w:gutter_w ~style:lnum_style lnum);
                    if code_w > 0 then
                      ignore
                        (Code_lexer.draw_row ~clip:vis_rect grid ~x:code_x ~y:py
                           ~max_w:code_w ~theme ~bg:row_bg segs)
                  end)
                (List.drop skip rows |> List.take vis_rect.h);
              (* The names on the cursor's line, in a card just under it (or
                 over it when the view ends first), so the line stays in
                 sight while one is picked. *)
              match code.name_picker with
              | None -> ()
              | Some picker ->
                  let names = picker.names in
                  let total = List.length names in
                  let box_h = Int.min (total + 2) (Int.max 3 (vis_h / 2)) in
                  let cursor_y = vis_rect.y + (code.file_cursor_line - skip) in
                  let box_y =
                    if cursor_y + 1 + box_h <= Rect.bottom vis_rect then cursor_y + 1
                    else Int.max vis_rect.y (cursor_y - box_h)
                  in
                  let longest =
                    List.fold_left
                      (fun acc (pick : Infra_store.name_pick) ->
                        Int.max acc (String.length pick.name))
                      0 names
                  in
                  let box_w = Int.min vis_rect.w (Int.max 40 (longest + 6)) in
                  let box_x =
                    vis_rect.x + Int.min (gutter_w + 1) (Int.max 0 (vis_rect.w - box_w))
                  in
                  let inner =
                    Card.draw ~cache grid
                      ~rect:(Rect.make ~x:box_x ~y:box_y ~w:box_w ~h:box_h)
                      ~theme
                      (H.card_spec ~focused:true ~elevated:true
                         ~hotkey:
                           (Say.resolve lang
                              (Say.make ~ko:"[d] 정의 · [h] 설명 · [r] 참조 · [Esc]"
                                 ~en:"[d] Def · [h] Hover · [r] Refs · [Esc]"))
                         (Say.resolve lang
                            (Say.make
                               ~ko:(Printf.sprintf "%d행의 이름" picker.line)
                               ~en:(Printf.sprintf "Names on line %d" picker.line))))
                  in
                  let sel = Text_util.clamp_index total picker.selected in
                  let start_i, _ =
                    Table.compute_viewport ~total_rows:total
                      ~viewport_rows:(Int.max 1 inner.h) ~scroll:0 ~selected:(Some sel)
                  in
                  List.iteri
                    (fun i (pick : Infra_store.name_pick) ->
                      let y = inner.y + i in
                      if y < Rect.bottom inner then begin
                        let is_sel = Int.equal (start_i + i) sel in
                        let row_rect = Rect.make ~x:inner.x ~y ~w:inner.w ~h:1 in
                        let row_bg =
                          if is_sel then H.selected_row_bg ~theme ~focused:true
                          else theme.surface_2
                        in
                        if is_sel then
                          H.paint_selected_row_bg ~grid ~clip:inner ~row_rect ~theme
                            ~focused:true ();
                        ignore
                          (H.put_clipped ~grid ~clip:row_rect ~x:(inner.x + 1) ~y
                             ~max_w:(Int.max 0 (inner.w - 1))
                             ~style:
                               (H.row_text_style ~theme ~selected:is_sel ~focused:true
                                  ~bg:row_bg)
                             pick.name)
                      end)
                    (List.drop start_i names)
            end)
    | Infra_store.Code_search_results -> (
        match Observed.to_option code.search_result with
        | Some (sc, res) when Wire_infra.equal_workspace_scope sc code.scope ->
            let trunc = if res.truncated then " (truncated)" else "" in
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                 (Printf.sprintf "Search \"%s\" · %d matches%s · [Enter] jump"
                    res.query (List.length res.matches) trunc));
            if res.matches = [] then
              H.draw_empty_notice ~grid ~rect:vis_rect ~theme
                (Say.resolve lang
                   (Say.make ~ko:"검색 결과 없음" ~en:"No search matches"))
            else
              let total = List.length res.matches in
              let sel = Text_util.clamp_index total code.search_selected_index in
              let start_i, _ =
                Table.compute_viewport ~total_rows:total
                  ~viewport_rows:(Int.max 1 vis_rect.h)
                  ~scroll:code.git_scroll_offset ~selected:(Some sel)
              in
              let y = ref vis_rect.y and bot = Rect.bottom vis_rect in
              List.iteri
                (fun local_i (mt : Wire_infra.workspace_search_match) ->
                  let idx = start_i + local_i in
                  if !y < bot then begin
                    let is_sel = Int.equal idx sel in
                    let res_focused =
                      Pane_focus.detail_pane_focused ~detail_index:1 model
                    in
                    let row_rect =
                      Rect.make ~x:vis_rect.x ~y:!y ~w:vis_rect.w ~h:1
                    in
                    let row_bg =
                      if is_sel then H.selected_row_bg ~theme ~focused:res_focused
                      else theme.surface_1
                    in
                    if is_sel then
                      H.paint_selected_row_bg ~grid ~clip:vis_rect ~row_rect
                        ~theme ~focused:res_focused ();
                    let st =
                      H.row_text_style ~theme ~selected:is_sel
                        ~focused:res_focused ~bg:row_bg
                    in
                    ignore
                      (H.put_clipped ~grid ~clip:row_rect ~x:(vis_rect.x + 2) ~y:!y
                         ~max_w:(Int.max 0 (vis_rect.w - 2)) ~style:st
                         (Printf.sprintf "%s:%d  %s" mt.path mt.line
                            (H.sanitize_single_line mt.text)));
                    incr y
                  end)
                (List.drop start_i res.matches)
        | Some _ | None ->
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style:(H.whisper_style ~theme ())
                 "Press [f] to run ripgrep search");
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang
              code.search_result)
    | Infra_store.Code_lsp_results -> (
        let header ?(style = H.accent_style ~theme ~attrs:Attr.bold ()) text =
          ignore
            (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
               ~max_w:hdr_rect.w ~style text)
        in
        match code.lsp_asked, Observed.to_option code.lsp_answer with
        | Some request, Some (Wire_infra.Lsp_locations locations) ->
            header
              (Printf.sprintf "%s · %s"
                 (lsp_asked_label ~lang request)
                 (Say.resolve lang
                    (Say.make
                       ~ko:(Printf.sprintf "%d곳 · [Enter] 열기 · [Esc] 파일"
                              (List.length locations))
                       ~en:(Printf.sprintf "%d places · [Enter] open · [Esc] file"
                              (List.length locations)))));
            if locations = [] then
              H.draw_empty_notice ~grid ~rect:vis_rect ~theme
                (Say.resolve lang
                   (Say.make ~ko:"언어 서버가 찾은 위치가 없습니다"
                      ~en:"The language server found no place"))
            else
              let total = List.length locations in
              let sel = Text_util.clamp_index total code.lsp_selected_index in
              let start_i, _ =
                Table.compute_viewport ~total_rows:total
                  ~viewport_rows:(Int.max 1 vis_rect.h)
                  ~scroll:code.git_scroll_offset ~selected:(Some sel)
              in
              let focused = Pane_focus.detail_pane_focused ~detail_index:1 model in
              let outside =
                Say.resolve lang (Say.make ~ko:"  · 작업 폴더 밖" ~en:"  · outside the tree")
              in
              let y = ref vis_rect.y and bot = Rect.bottom vis_rect in
              List.iteri
                (fun local_i (location : Wire_infra.lsp_location) ->
                  if !y < bot then begin
                    let is_sel = Int.equal (start_i + local_i) sel in
                    let row_rect = Rect.make ~x:vis_rect.x ~y:!y ~w:vis_rect.w ~h:1 in
                    let row_bg =
                      if is_sel then H.selected_row_bg ~theme ~focused else theme.surface_1
                    in
                    if is_sel then
                      H.paint_selected_row_bg ~grid ~clip:vis_rect ~row_rect ~theme ~focused ();
                    let style =
                      if location.in_workspace then
                        H.row_text_style ~theme ~selected:is_sel ~focused ~bg:row_bg
                      else H.whisper_style ~theme ~bg:row_bg ()
                    in
                    ignore
                      (H.put_clipped ~grid ~clip:row_rect ~x:(vis_rect.x + 2) ~y:!y
                         ~max_w:(Int.max 0 (vis_rect.w - 2)) ~style
                         (Printf.sprintf "%s:%d:%d%s"
                            (H.sanitize_single_line location.path)
                            location.line location.character
                            (if location.in_workspace then "" else outside)));
                    incr y
                  end)
                (List.drop start_i locations)
        | Some request, Some (Wire_infra.Lsp_symbols _) ->
            let rows = Infra_store.lsp_symbol_rows inf in
            let total = List.length rows in
            header
              (Printf.sprintf "%s · %s"
                 (lsp_asked_label ~lang request)
                 (Say.resolve lang
                    (Say.make
                       ~ko:(Printf.sprintf "%d개 · [Enter] 이동 · [Esc] 파일" total)
                       ~en:(Printf.sprintf "%d symbols · [Enter] go · [Esc] file" total))));
            if total = 0 then
              H.draw_empty_notice ~grid ~rect:vis_rect ~theme
                (Say.resolve lang
                   (Say.make ~ko:"언어 서버가 찾은 심볼이 없습니다"
                      ~en:"The language server found no symbol"))
            else
              let sel = Text_util.clamp_index total code.lsp_selected_index in
              let start_i, _ =
                Table.compute_viewport ~total_rows:total
                  ~viewport_rows:(Int.max 1 vis_rect.h)
                  ~scroll:code.git_scroll_offset ~selected:(Some sel)
              in
              let focused = Pane_focus.detail_pane_focused ~detail_index:1 model in
              let y = ref vis_rect.y and bot = Rect.bottom vis_rect in
              List.iteri
                (fun local_i (depth, (symbol : Wire_infra.lsp_symbol)) ->
                  if !y < bot then begin
                    let is_sel = Int.equal (start_i + local_i) sel in
                    let row_rect = Rect.make ~x:vis_rect.x ~y:!y ~w:vis_rect.w ~h:1 in
                    let row_bg =
                      if is_sel then H.selected_row_bg ~theme ~focused else theme.surface_1
                    in
                    if is_sel then
                      H.paint_selected_row_bg ~grid ~clip:vis_rect ~row_rect ~theme ~focused ();
                    let line_label = Printf.sprintf "%d" symbol.line in
                    let line_w = String.length line_label in
                    let name_w = Int.max 0 (vis_rect.w - 3 - line_w) in
                    ignore
                      (H.put_clipped ~grid ~clip:row_rect
                         ~x:(vis_rect.x + 1) ~y:!y ~max_w:name_w
                         ~style:(H.row_text_style ~theme ~selected:is_sel ~focused ~bg:row_bg)
                         (Printf.sprintf "%s%s %s%s"
                            (String.make (2 * depth) ' ')
                            (lsp_symbol_mark symbol.kind)
                            (H.sanitize_single_line symbol.name)
                            (match symbol.detail with
                             | Some detail when String.trim detail <> "" ->
                                 "  " ^ H.sanitize_single_line detail
                             | Some _ | None -> "")));
                    ignore
                      (H.put_clipped ~grid ~clip:row_rect
                         ~x:(vis_rect.x + vis_rect.w - 1 - line_w) ~y:!y ~max_w:line_w
                         ~style:(H.whisper_style ~theme ~bg:row_bg ())
                         line_label);
                    incr y
                  end)
                (List.drop start_i rows)
        | Some request, Some (Wire_infra.Lsp_hover_text text) -> (
            header (lsp_asked_label ~lang request);
            match text with
            | None ->
                H.draw_empty_notice ~grid ~rect:vis_rect ~theme
                  (Say.resolve lang
                     (Say.make ~ko:"언어 서버의 설명이 없습니다"
                        ~en:"The language server has nothing to say here"))
            | Some _ ->
                let lines = Infra_store.lsp_hover_lines inf in
                let skip =
                  Int.min (Int.max 0 (List.length lines - vis_rect.h))
                    (Int.max 0 code.git_scroll_offset)
                in
                List.iteri
                  (fun i line ->
                    let py = vis_rect.y + i in
                    if py < Rect.bottom vis_rect then
                      ignore
                        (H.put_clipped ~grid ~clip:vis_rect ~x:(vis_rect.x + 1) ~y:py
                           ~max_w:(Int.max 0 (vis_rect.w - 1))
                           ~style:(H.row_text_style ~theme ~selected:false ~focused:false
                                     ~bg:theme.surface_1)
                           (H.sanitize_single_line line)))
                  (List.drop skip lines))
        | Some request, None ->
            header (lsp_asked_label ~lang request);
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang code.lsp_answer
        | None, _ ->
            header ~style:(H.whisper_style ~theme ())
              (Say.resolve lang
                 (Say.make ~ko:"Keeper 파일의 심볼을 선택해 조회하거나 [o]로 개요를 확인하세요"
                    ~en:"Pick a name in a Keeper's file to ask about it, or [o] for its outline"));
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang code.lsp_answer)
    | Infra_store.Code_git_status -> (
        match Observed.to_option code.git_status with
        | Some (sc, st) when Wire_infra.equal_workspace_scope sc code.scope ->
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                 (Printf.sprintf "Git Status · %d changes" st.total));
            let rows =
              [
                ( Some Theme.Status_active
                , Printf.sprintf "HEAD: %s · Upstream: %s"
                    (Option.value ~default:"-" st.head)
                    (Option.value ~default:"-" st.upstream) );
                ( None
                , Printf.sprintf "Total changed paths: %d" st.total );
              ]
              @ List.map
                  (fun (ch : Wire_infra.git_status_change) ->
                    let flags =
                      Printf.sprintf "%s%s%s%s"
                        (if ch.staged then "S" else ".")
                        (if ch.unstaged then "M" else ".")
                        (if ch.untracked then "?" else ".")
                        (if ch.conflicted then "!" else ".")
                    in
                    let tone =
                      if ch.conflicted then Some Theme.Status_critical
                      else if ch.staged then Some Theme.Status_ok
                      else Some Theme.Status_attention
                    in
                    (tone, Printf.sprintf "[%s] %s" flags ch.path))
                  st.changes
            in
            draw_plain_scrolled ~scroll:code.git_scroll_offset rows
        | Some _ | None ->
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang
              code.git_status)
    | Infra_store.Code_git_branches -> (
        match Observed.to_option code.git_branches with
        | Some (sc, bs) when Wire_infra.equal_workspace_scope sc code.scope ->
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                 (Printf.sprintf "Git Branches (%d)" (List.length bs)));
            let rows =
              List.map
                (fun (b : Wire_infra.git_branch_entry) ->
                  let ab =
                    match b.ahead, b.behind with
                    | Some a, Some bh -> Printf.sprintf "+%d/-%d" a bh
                    | Some a, None -> Printf.sprintf "+%d" a
                    | None, Some bh -> Printf.sprintf "-%d" bh
                    | None, None -> ""
                  in
                  let tone = if b.current then Some Theme.Status_ok else None in
                  ( tone
                  , Printf.sprintf "%s %s %-8s %s"
                      (if b.current then "*" else " ")
                      (Grapheme.pad_right ~width:22 b.name)
                      ab
                      (H.sanitize_single_line b.subject) ))
                bs
            in
            draw_plain_scrolled ~scroll:code.git_scroll_offset rows
        | Some _ | None ->
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang
              code.git_branches)
    | Infra_store.Code_git_worktrees -> (
        match Observed.to_option code.git_worktrees with
        | Some (sc, ws) when Wire_infra.equal_workspace_scope sc code.scope ->
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                 (Printf.sprintf "Git Worktrees (%d)" (List.length ws)));
            let rows =
              List.map
                (fun (wt : Wire_infra.git_worktree_entry) ->
                  let flags =
                    String.trim
                      ((if wt.locked then "locked " else "")
                      ^ if wt.prunable then "prunable" else "")
                  in
                  let tone =
                    if wt.main then Some Theme.Status_ok
                    else if wt.prunable then Some Theme.Status_attention
                    else None
                  in
                  ( tone
                  , Printf.sprintf "%s %s [%s] %s %s"
                      (if wt.main then "*" else " ")
                      (Grapheme.pad_right ~width:18 wt.name)
                      wt.state
                      (Option.value ~default:"-" wt.branch)
                      flags ))
                ws
            in
            draw_plain_scrolled ~scroll:code.git_scroll_offset rows
        | Some _ | None ->
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang
              code.git_worktrees)
    | Infra_store.Code_git_blame -> (
        let expected_path = Infra_store.active_code_file_path inf in
        match Observed.to_option code.git_blame with
        | Some (sc, path, bs)
          when Wire_infra.equal_workspace_scope sc code.scope
               && (match expected_path with
                  | Some exp -> String.equal exp path
                  | None -> true) ->
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                 (Printf.sprintf "Git Blame · %s (%d spans)" path (List.length bs)));
            let rows =
              List.map
                (fun (b : Wire_infra.git_blame_entry) ->
                  ( Some Theme.Status_active
                  , Printf.sprintf "L%d-%d  @%s  [%s]  %s" b.line_start
                      b.line_end b.keeper_id b.kind b.file_path ))
                bs
            in
            draw_plain_scrolled ~scroll:code.git_scroll_offset rows
        | Some _ | None ->
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang
              code.git_blame)
    | Infra_store.Code_git_log -> (
        let expected_path = Infra_store.active_code_file_path inf in
        match Observed.to_option code.git_log with
        | Some (sc, path, cs)
          when Wire_infra.equal_workspace_scope sc code.scope
               && (match expected_path with
                  | Some exp -> String.equal exp path
                  | None -> true) ->
            let p_lbl = if String.equal path "" then "repo" else path in
            ignore
              (H.put_clipped ~grid ~clip:hdr_rect ~x:hdr_rect.x ~y:hdr_rect.y
                 ~max_w:hdr_rect.w ~style:(H.accent_style ~theme ~attrs:Attr.bold ())
                 (Printf.sprintf "Git Log · %s (%d commits)" p_lbl
                    (List.length cs)));
            let rows =
              List.map
                (fun (c : Wire_infra.git_log_commit) ->
                  ( None
                  , Printf.sprintf "%s  %s  %s"
                      (H.short_hash ~len:8 c.hash)
                      (Grapheme.pad_right ~width:14 c.author)
                      (H.sanitize_single_line c.subject) ))
                cs
            in
            draw_plain_scrolled ~scroll:code.git_scroll_offset rows
        | Some _ | None ->
            H.draw_observed_placeholder ~grid ~rect:vis_rect ~theme ~lang
              code.git_log)
    | Infra_store.Code_review ->
        Screen_code_review.draw_diff ~model ~grid ~hdr_rect ~vis_rect ~theme
  end
