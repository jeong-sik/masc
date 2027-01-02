open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

(* {1 The colored rows of the file drawn last} *)

let lexed_mu = Stdlib.Mutex.create ()

let lexed :
    (Wire_infra.workspace_file_content * Code_lexer.segment list list) option
    ref =
  ref None

let rows_of (file : Wire_infra.workspace_file_content) =
  match Stdlib.Mutex.protect lexed_mu (fun () -> !lexed) with
  | Some (last, rows)
    when String.equal last.path file.path && last.content == file.content ->
      rows
  | Some _ | None ->
      let rows =
        Code_lexer.rows_of_source
          ~language:(Code_lexer.language_of_path file.path)
          file.content
      in
      Stdlib.Mutex.protect lexed_mu (fun () -> lexed := Some (file, rows));
      rows

(* {1 No file} *)

let draw_unopened ({ model; theme; _ } as pane : Code_pane.t) =
  let code = model.infra.code in
  match (code.active_file_path, code.open_file) with
  | None, _ ->
      Code_pane.headline pane
        ~style:(H.whisper_style ~theme ())
        (Code_pane.say pane ~ko:"파일 미선택" ~en:"No file open");
      Code_pane.notice pane
        (Code_pane.say pane ~ko:"왼쪽 트리에서 파일을 선택하거나 [p]로 검색하세요"
           ~en:"Select a file from the tree or press [p] to fuzzy-find")
  | Some path, Observed.Loading { since_ns; _ } ->
      let elapsed =
        Float.max 0.
          (Clock.Mono.seconds_since model.freshness.last_mono ~since:since_ns)
      in
      Code_pane.headline pane
        ~style:(H.status_style ~theme ~attrs:Attr.bold Theme.Status_active)
        (Printf.sprintf "%s %s · %ds · %s"
           (Glyph.to_utf8 (Chat_live_phase.progress_glyph model))
           (Code_pane.say pane ~ko:"파일 읽는 중" ~en:"Reading file")
           (Int.of_float elapsed) path)
  | Some path, (Observed.Failed _ as reading) ->
      Code_pane.headline pane
        ~style:(H.status_style ~theme ~attrs:Attr.bold Theme.Status_critical)
        (Code_pane.say pane ~ko:"파일 읽기 실패" ~en:"File read failed"
        ^ " · " ^ path);
      Code_pane.unanswered pane reading
  | Some path, (Observed.Value _ | Observed.Absent | Observed.Unreported) ->
      Code_pane.headline pane
        ~style:(H.whisper_style ~theme ())
        (Code_pane.say pane ~ko:"파일 읽기 미확인" ~en:"File read unconfirmed"
        ^ " · " ^ path)

(* {1 The names on the cursor's line} *)

(* In a card just under the line, or over it when the view ends first, so that
   the line stays in sight while a name is picked. *)
let picker_rect ~(body : Rect.t) ~code_x ~cursor_y ~min_w names =
  let h = Int.min (List.length names + 2) (Int.max 3 (body.h / 2)) in
  let y =
    if cursor_y + 1 + h <= Rect.bottom body then cursor_y + 1
    else Int.max body.y (cursor_y - h)
  in
  let longest =
    List.fold_left
      (fun longest (pick : Infra_store.name_pick) ->
        Int.max longest (Grapheme.display_width pick.name))
      0 names
  in
  let w = Int.min body.w (Int.max min_w (longest + 6)) in
  Rect.make ~x:(Int.min code_x (Rect.right body - w)) ~y ~w ~h

let draw_picker ~cache ({ grid; theme; body; _ } as pane : Code_pane.t) ~code_x
    ~cursor_y (picker : Infra_store.name_picker) =
  let title =
    Code_pane.say pane
      ~ko:(Printf.sprintf "%d행의 이름" picker.line)
      ~en:(Printf.sprintf "Names on line %d" picker.line)
  in
  let hotkey = Code_pane.say pane ~ko:"[Esc] 닫기" ~en:"[Esc] Close" in
  let full_footer =
    Code_pane.say pane
      ~ko:"[d] 정의 · [h] 설명 · [r] 참조 · [l] 심볼(rg+ctags)"
      ~en:"[d] Def · [h] Hover · [r] Refs · [l] Lookup(rg+ctags)"
  in
  let compact_footer =
    Code_pane.say pane
      ~ko:"[d]정의 [h]설명 [r]참조 [l]심볼"
      ~en:"[d]Def [h]Hov [r]Ref [l]Lookup"
  in
  let top_min_w =
    Grapheme.display_width title + Grapheme.display_width hotkey + 10
  in
  let footer_min_w = Grapheme.display_width full_footer + 6 in
  let min_w = Int.max 52 (Int.max top_min_w footer_min_w) in
  let rect = picker_rect ~body ~code_x ~cursor_y ~min_w picker.names in
  let footer_budget = Int.max 0 (rect.w - 6) in
  let footer_hint =
    if Grapheme.display_width full_footer <= footer_budget then full_footer
    else if Grapheme.display_width compact_footer <= footer_budget then
      compact_footer
    else "[d][h][r][l]"
  in
  let inner =
    Card.draw ~cache grid ~theme ~rect
      (H.card_spec ~focused:true ~elevated:true ~hotkey ~footer_hint title)
  in
  H.draw_selectable_rows ~grid ~rect:inner ~theme ~focused:true
    ~bg:theme.surface_2 ~scroll:0 ~selected:picker.selected picker.names
    ~draw:(fun ~line ~bg ~selected (pick : Infra_store.name_pick) ->
      ignore
        (H.put_clipped ~grid ~clip:line ~x:(line.x + 1) ~y:line.y
           ~max_w:(line.w - 1)
           ~style:(H.row_text_style ~theme ~selected ~focused:true ~bg)
           pick.name
          : int))

(* {1 The file} *)

let draw_source ~cache ({ model; grid; theme; body; focused; _ } as pane : Code_pane.t)
    rows =
  let code = model.infra.code in
  let count = List.length rows in
  let gutter = Int.max 4 (String.length (Int.to_string count) + 1) in
  let code_x = body.x + gutter + 1 in
  let top =
    Int.min
      (Int.max 0 (count - body.h))
      (Int.max 0 code.file_scroll_offset)
  in
  List.iteri
    (fun i segments ->
      let y = body.y + i and row = top + i in
      let at_cursor = Int.equal row code.file_cursor_line in
      if at_cursor then
        H.paint_selected_row_bg ~grid ~clip:body
          ~row_rect:(Rect.make ~x:body.x ~y ~w:body.w ~h:1)
          ~theme ~focused ();
      let bg =
        if at_cursor then H.selected_row_bg ~theme ~focused
        else theme.surface_1
      in
      ignore
        (H.put_clipped ~grid ~clip:body ~x:body.x ~y ~max_w:gutter
           ~style:(H.whisper_style ~theme ~bg ())
           (Printf.sprintf "%*d " (gutter - 1) (row + 1))
          : int);
      let code_w = Rect.right body - code_x in
      if code_w > 0 then
        ignore
          (Code_lexer.draw_row ~clip:body grid ~x:code_x ~y ~max_w:code_w ~theme
             ~bg:(Color.of_rgb bg) segments
            : int))
    (List.take body.h (List.drop top rows));
  Option.iter
    (draw_picker ~cache pane ~code_x
       ~cursor_y:(body.y + code.file_cursor_line - top))
    code.name_picker

let draw_file ~cache ({ model; theme; _ } as pane : Code_pane.t)
    (file : Wire_infra.workspace_file_content) =
  let rows = rows_of file in
  let headline =
    Printf.sprintf "%s · %d lines · rev %s" file.path (List.length rows)
      (H.short_hash ~len:10 file.revision)
  in
  if Observed.is_stale model.infra.code.open_file then
    Code_pane.headline pane
      ~style:(H.status_style ~theme ~attrs:Attr.bold Theme.Status_attention)
      (Code_pane.say pane ~ko:"마지막 조회 · " ~en:"Last read · " ^ headline)
  else Code_pane.headline pane headline;
  if not (Rect.is_empty pane.body) then draw_source ~cache pane rows

let draw ~cache (pane : Code_pane.t) =
  match Infra_store.open_file_for_current pane.model.infra with
  | Some file -> draw_file ~cache pane file
  | None -> draw_unopened pane
