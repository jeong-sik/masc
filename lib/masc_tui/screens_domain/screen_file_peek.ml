open Masc_tui_core
open Masc_tui_ui
open Masc_tui_store

module Color = Masc_tui_term.Color
module H = Domain_helpers

let line_number_cells = 6

type peek_mode = File_peek_mode.t =
  | Peek_code of Code_lexer.language option
  | Peek_json of Yojson.Safe.t
  | Peek_diff of Diff.numbered list
  | Peek_markdown
  | Peek_alphatex
  | Peek_media of { kind_label : string }

let classify_peek = File_peek_mode.classify

let draw_code_rows ~grid ~vis ~theme ~focused ~target_line ~skip ~language content =
  let rows = Code_lexer.rows_of_source ~language content in
  let rail_offset = 2 in
  let body_x = vis.Rect.x + rail_offset in
  let body_w = Int.max 0 (vis.w - rail_offset) in
  let lnum_w = Int.min line_number_cells body_w in
  let code_w = Int.max 0 (body_w - lnum_w) in
  List.iteri
    (fun i segments ->
      let y = vis.y + i in
      let number = skip + i + 1 in
      if y < Rect.bottom vis then begin
        let target = Int.equal number target_line in
        let row_rect = Rect.make ~x:vis.x ~y ~w:vis.w ~h:1 in
        if target then
          H.paint_selected_row_bg ~grid ~clip:vis ~row_rect ~theme ~focused ();
        let row_bg_rgb =
          if target then H.selected_row_bg ~theme ~focused else theme.surface_1
        in
        ignore
          (H.put_clipped ~grid ~clip:row_rect ~x:body_x ~y ~max_w:lnum_w
             ~style:(H.whisper_style ~theme ~bg:row_bg_rgb ())
             (Printf.sprintf "%*d " (line_number_cells - 1) number));
        ignore
          (Code_lexer.draw_row ~clip:row_rect grid ~x:(body_x + lnum_w) ~y
             ~max_w:code_w ~theme ~bg:(Color.of_rgb row_bg_rgb) segments)
      end)
    (Store_scroll.drop skip rows)

let draw_wrapped_rows ~grid ~(vis : Rect.t) ~theme ~focused ~target_line ~skip display_lines =
  let rail_offset = 2 in
  let body_x = vis.x + rail_offset in
  let body_w = Int.max 0 (vis.w - rail_offset) in
  let lnum_w = Int.min line_number_cells body_w in
  let last_line_num = ref 0 in
  List.iter
    (fun (num_opt, _) ->
      match num_opt with Some n -> last_line_num := n | None -> ())
    (H.safe_take skip display_lines);
  List.iteri
    (fun i (num_opt, text) ->
      (match num_opt with Some n -> last_line_num := n | None -> ());
      let y = vis.y + i in
      if y < Rect.bottom vis then begin
        let target = Int.equal !last_line_num target_line in
        let row_rect = Rect.make ~x:vis.x ~y ~w:vis.w ~h:1 in
        if target then
          H.paint_selected_row_bg ~grid ~clip:vis ~row_rect ~theme
            ~focused ();
        let row_bg =
          if target then H.selected_row_bg ~theme ~focused
          else theme.surface_1
        in
        let gutter =
          match num_opt with
          | Some number ->
              Printf.sprintf "%*d " (line_number_cells - 1) number
          | None -> String.make line_number_cells ' '
        in
        ignore
          (H.put_clipped ~grid ~clip:row_rect ~x:body_x ~y
             ~max_w:lnum_w
             ~style:(H.whisper_style ~theme ~bg:row_bg ())
             gutter);
        ignore
          (H.put_clipped ~grid ~clip:row_rect ~x:(body_x + lnum_w) ~y
             ~max_w:(Int.max 0 (body_w - lnum_w))
             ~style:
               (H.row_text_style ~theme ~selected:target ~focused
                  ~bg:row_bg)
             text)
      end)
    (Store_scroll.drop skip display_lines)


let render ~(peek : Nav.file_peek) ~(model : Model.t) ~cache ~(rect : Rect.t) grid =
  if not (Rect.is_empty rect) then begin
    let theme = Theme.of_preset model.theme_preset in
    let lang = model.lang in
    let bp = H.layout_bp ~model ~rect in
    let body = H.body_rect ~bp rect in
    match
      Rbac_policy.decide_inspector model.auth_session (Nav.File_inspector peek)
    with
    | Rbac.Denied reason ->
        Masc_tui_screens_core.Render_util.draw_locked_panel grid ~cache
          ~rect:body ~theme ~model ~title:(Say.literal peek.path) ~reason
    | Rbac.Allowed ->
        let focused = Model.pane_focused model 0 in
        let file_and_mode =
          Infra_store.file_peek_content ~keeper:peek.keeper ~path:peek.path model.infra
          |> Option.map (fun (file : Masc_tui_protocol.Wire_infra.workspace_file_content) ->
                 let mode = classify_peek ~line:peek.line ~path:peek.path
                     ~content:file.content in
                 (file, mode))
        in
        let can_wrap = Option.fold ~none:false
            ~some:(fun (_, mode) -> File_peek_mode.can_wrap_source mode) file_and_mode in
        let wrapped = can_wrap &&
            Model.equal_fold_mode model.nav.inspector_fold Model.Fold_expanded in
        let inner =
          Card.draw ~cache grid ~rect:body ~theme
            (H.card_spec ~focused ~subtitle:peek.keeper
               ~hotkey:
                 (Say.resolve lang
                    (if wrapped then
                       Say.make ~ko:"[Space] 원래 보기 · [Enter] 코드 열기 · [Esc] 닫기"
                         ~en:"[Space] Original view · [Enter] Open · [Esc] Close"
                     else if can_wrap then
                       Say.make ~ko:"[Space] 원문 줄바꿈 · [Enter] 코드 열기 · [Esc] 닫기"
                         ~en:"[Space] Wrap source · [Enter] Open · [Esc] Close"
                     else Say.make ~ko:"[Enter] 코드 열기 · [Esc] 닫기"
                            ~en:"[Enter] Open · [Esc] Close"))
               peek.path)
        in
        let content = H.pad_content ~bp inner in
        if not (Rect.is_empty content) then
          match file_and_mode with
          | None ->
              H.draw_observed_placeholder ~grid ~rect:content ~theme ~lang
                (Infra_store.file_peek_state ~keeper:peek.keeper ~path:peek.path model.infra)
          | Some (file, mode) -> (
              let vis =
                Rect.make ~x:content.x ~y:(content.y + 1) ~w:content.w
                  ~h:(Int.max 0 (content.h - 1))
              in
              let skip = Int.max 0 model.nav.inspector_scroll_offset in
              let badge = File_peek_mode.badge mode in
              let rows_label =
                Say.resolve lang (Say.make ~ko:"행" ~en:"rows")
              in
              let line_label =
                Say.resolve lang (Say.make ~ko:"줄" ~en:"Line")
              in
              let draw_header text =
                ignore
                  (H.put_clipped ~grid ~clip:content ~x:content.x ~y:content.y
                     ~max_w:content.w ~style:(H.whisper_style ~theme ()) text)
              in
              if wrapped then begin
                let rows = Inspector_lines.file_peek_display_lines ~width:content.w
                    ~wrapped:true file.content in
                draw_header (Printf.sprintf "[%s] %d %s" badge (List.length rows) rows_label);
                if not (Rect.is_empty vis) then
                  let skip = Int.min skip (Int.max 0 (List.length rows - vis.h)) in
                  draw_wrapped_rows ~grid ~vis ~theme ~focused ~target_line:peek.line ~skip rows
              end else match mode with
              | Peek_code language ->
                  let total =
                    List.length (String.split_on_char '\n' file.content)
                  in
                  draw_header
                    (Printf.sprintf "[%s] %s %d/%d" badge line_label peek.line
                       total);
                  if not (Rect.is_empty vis) then
                    let bounded_skip =
                      Int.min (Int.max 0 (total - Int.max 1 vis.h)) skip
                    in
                    draw_code_rows ~grid ~vis ~theme ~focused
                      ~target_line:peek.line ~skip:bounded_skip ~language
                      file.content
              | Peek_json json ->
                  let lines = Json_tree.flatten json in
                  let total_rows = List.length lines in
                  draw_header
                    (Printf.sprintf "[%s] %d %s" badge total_rows rows_label);
                  if not (Rect.is_empty vis) then
                    let bounded_skip =
                      Int.min (Int.max 0 (total_rows - Int.max 1 vis.h)) skip
                    in
                    ignore
                      (Json_tree.draw grid ~rect:vis ~theme ~scroll:bounded_skip
                         lines)
              | Peek_diff rows ->
                  let total_rows = List.length rows in
                  draw_header
                    (Printf.sprintf "[%s] %d %s" badge total_rows rows_label);
                  if not (Rect.is_empty vis) then
                    let bounded_skip =
                      Int.min (Int.max 0 (total_rows - Int.max 1 vis.h)) skip
                    in
                    ignore
                      (Diff.draw grid ~rect:vis ~theme ~scroll:bounded_skip rows)
              | Peek_markdown ->
                  let total_rows =
                    if Rect.is_empty vis then 0
                    else
                      let md_lines =
                        Markdown.render_lines ~width:vis.w ~theme file.content
                      in
                      let n = List.length md_lines in
                      let bounded_skip =
                        Int.min (Int.max 0 (n - Int.max 1 vis.h)) skip
                      in
                      List.iteri
                        (fun i line ->
                          let y = vis.y + i in
                          if y < Rect.bottom vis then
                            Markdown.draw_line grid
                              ~rect:(Rect.make ~x:vis.x ~y ~w:vis.w ~h:1)
                              line)
                        (Store_scroll.drop bounded_skip md_lines);
                      n
                  in
                  draw_header
                    (Printf.sprintf "[%s] %d %s" badge total_rows rows_label)
              | Peek_alphatex -> (
                  if Rect.is_empty vis then
                    draw_header (Printf.sprintf "[%s]" badge)
                  else
                    match Alphatex.render_tab ~max_width:vis.w file.content with
                    | Ok tab_rows ->
                        let total_rows = List.length tab_rows in
                        draw_header
                          (Printf.sprintf "[%s] %d %s" badge total_rows
                             rows_label);
                        let bounded_skip =
                          Int.min
                            (Int.max 0 (total_rows - Int.max 1 vis.h))
                            skip
                        in
                        List.iteri
                          (fun i line ->
                            let y = vis.y + i in
                            if y < Rect.bottom vis then
                              ignore
                                (H.put_clipped ~grid ~clip:vis ~x:vis.x ~y
                                   ~max_w:vis.w ~style:(Typography.primary theme)
                                   line))
                          (Store_scroll.drop bounded_skip tab_rows)
                    | Error failure ->
                        let total =
                          List.length (String.split_on_char '\n' file.content)
                        in
                        draw_header
                          (Printf.sprintf "[%s] %s %d/%d" badge line_label
                             peek.line total);
                        ignore
                          (H.put_clipped ~grid ~clip:vis ~x:vis.x ~y:vis.y
                             ~max_w:vis.w ~style:(H.whisper_style ~theme ())
                             (Alphatex.failure_text failure));
                        let below =
                          Rect.make ~x:vis.x ~y:(vis.y + 1) ~w:vis.w
                            ~h:(Int.max 0 (vis.h - 1))
                        in
                        if not (Rect.is_empty below) then
                          let bounded_skip =
                            Int.min (Int.max 0 (total - Int.max 1 below.h)) skip
                          in
                          draw_code_rows ~grid ~vis:below ~theme ~focused
                            ~target_line:peek.line ~skip:bounded_skip
                            ~language:None file.content)
              | Peek_media { kind_label } ->
                  let byte_len = String.length file.content in
                  draw_header
                    (Printf.sprintf "[%s] %d bytes" kind_label byte_len);
                  if not (Rect.is_empty vis) then begin
                    ignore
                      (H.put_clipped ~grid ~clip:vis ~x:vis.x ~y:vis.y
                         ~max_w:vis.w ~style:(Typography.accent ~bold:true theme)
                         (Printf.sprintf "[%s] %s (%d bytes)" kind_label
                            peek.path byte_len));
                    if vis.h > 1 then
                      let hint =
                        Say.resolve lang
                          (Say.make
                             ~ko:"바이너리 미디어 파일 · [Enter] Infra > Code 에서 열기 · [Esc] 닫기"
                             ~en:"Binary media file · [Enter] Open in Infra > Code · [Esc] Close")
                      in
                      ignore
                        (H.put_clipped ~grid ~clip:vis ~x:vis.x ~y:(vis.y + 1)
                           ~max_w:vis.w ~style:(H.whisper_style ~theme ()) hint)
                  end)
  end
