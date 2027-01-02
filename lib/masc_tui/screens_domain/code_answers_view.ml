open Masc_tui_core
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
module H = Domain_helpers

let row_style ({ theme; focused; _ } : Code_pane.t) = H.row_text_style ~theme ~focused

let put_place ({ grid; _ } : Code_pane.t) ~(line : Rect.t) ~style text =
  ignore
    (H.put_clipped ~grid ~clip:line ~x:(line.x + 2) ~y:line.y
       ~max_w:(line.w - 2) ~style text
      : int)

let draw_search (pane : Code_pane.t) =
  let code = pane.model.infra.code in
  match Infra_store.code_answer pane.model.infra code.search_result with
  | None ->
      Code_pane.headline pane
        ~style:(H.whisper_style ~theme:pane.theme ())
        "Press [f] to run ripgrep search";
      Code_pane.unanswered pane code.search_result
  | Some found ->
      Code_pane.headline pane
        (Printf.sprintf "Search \"%s\" · %d matches%s · [Enter] jump"
           found.query
           (List.length found.matches)
           (if found.truncated then " (truncated)" else ""));
      Code_pane.choices pane found.matches
        ~none:(Code_pane.say pane ~ko:"검색 결과 없음" ~en:"No search matches")
        ~selected:code.search_selected_index
        ~draw:(fun
            ~line ~bg ~selected (found : Wire_infra.workspace_search_match) ->
          put_place pane ~line
            ~style:(row_style pane ~selected ~bg)
            (Printf.sprintf "%s:%d  %s" found.path found.line
               (H.sanitize_single_line found.text)))

(* {1 The language server} *)

let question_label = function
  | Wire_infra.Lsp_definition -> Say.make ~ko:"정의" ~en:"Definition"
  | Wire_infra.Lsp_hover -> Say.make ~ko:"설명" ~en:"Hover"
  | Wire_infra.Lsp_references -> Say.make ~ko:"참조" ~en:"References"

let asked_label ~lang = function
  | Wire_infra.Lsp_at (request : Wire_infra.lsp_request) ->
      Printf.sprintf "%s · %s (%s)"
        (Say.resolve lang (question_label request.question))
        request.symbol
        (Say.resolve lang
           (Say.make
              ~ko:(Printf.sprintf "%d행" request.line)
              ~en:(Printf.sprintf "line %d" request.line)))
  | Wire_infra.Lsp_outline { path; _ } ->
      Printf.sprintf "%s · %s"
        (Say.resolve lang (Say.make ~ko:"개요" ~en:"Outline"))
        (H.sanitize_single_line path)
  | Wire_infra.Lsp_symbol_lookup { symbol; path; _ } ->
      let scope_suffix =
        match path with
        | Some p when String.trim p <> "" ->
            " (" ^ H.sanitize_single_line p ^ ")"
        | Some _ | None -> ""
      in
      Printf.sprintf "%s · %s%s"
        (Say.resolve lang
           (Say.make ~ko:"심볼 조회 (rg+ctags)" ~en:"Symbol lookup (rg+ctags)"))
        (H.sanitize_single_line symbol)
        scope_suffix

let draw_locations (pane : Code_pane.t) ~asked locations =
  let count = List.length locations in
  Code_pane.headline pane
    (Printf.sprintf "%s · %s" asked
       (Code_pane.say pane
          ~ko:(Printf.sprintf "%d곳 · [Enter] 열기 · [Esc] 파일" count)
          ~en:(Printf.sprintf "%d places · [Enter] open · [Esc] file" count)));
  let outside =
    Code_pane.say pane ~ko:"  · 작업 폴더 밖" ~en:"  · outside the tree"
  in
  Code_pane.choices pane locations
    ~none:
      (Code_pane.say pane ~ko:"언어 서버가 찾은 위치가 없습니다"
         ~en:"The language server found no place")
    ~selected:pane.model.infra.code.lsp_selected_index
    ~draw:(fun ~line ~bg ~selected (location : Wire_infra.lsp_location) ->
      let style, note =
        if location.in_workspace then (row_style pane ~selected ~bg, "")
        else (H.whisper_style ~theme:pane.theme ~bg (), outside)
      in
      put_place pane ~line ~style
        (Printf.sprintf "%s:%d:%d%s"
           (H.sanitize_single_line location.path)
           location.line location.character note))

(* One mark per family of kinds: what a reader scans for in an outline is
   where the functions, the types and the modules are. *)
let symbol_mark = function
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

let draw_symbol ({ grid; theme; _ } as pane : Code_pane.t) ~(line : Rect.t) ~bg
    ~selected (depth, (symbol : Wire_infra.lsp_symbol)) =
  let number = Int.to_string symbol.line in
  let number_w = String.length number in
  let detail =
    match symbol.detail with
    | Some detail when String.trim detail <> "" ->
        "  " ^ H.sanitize_single_line detail
    | Some _ | None -> ""
  in
  ignore
    (H.put_clipped ~grid ~clip:line ~x:(line.x + 1) ~y:line.y
       ~max_w:(line.w - 3 - number_w)
       ~style:(row_style pane ~selected ~bg)
       (Printf.sprintf "%s%s %s%s"
          (String.make (2 * depth) ' ')
          (symbol_mark symbol.kind)
          (H.sanitize_single_line symbol.name)
          detail)
      : int);
  ignore
    (H.put_clipped ~grid ~clip:line
       ~x:(Rect.right line - 1 - number_w)
       ~y:line.y ~max_w:number_w
       ~style:(H.whisper_style ~theme ~bg ())
       number
      : int)

let draw_symbols (pane : Code_pane.t) ~asked =
  let symbols = Infra_store.lsp_symbol_rows pane.model.infra in
  let count = List.length symbols in
  Code_pane.headline pane
    (Printf.sprintf "%s · %s" asked
       (Code_pane.say pane
          ~ko:(Printf.sprintf "%d개 · [Enter] 이동 · [Esc] 파일" count)
          ~en:(Printf.sprintf "%d symbols · [Enter] go · [Esc] file" count)));
  Code_pane.choices pane symbols
    ~none:
      (Code_pane.say pane ~ko:"언어 서버가 찾은 심볼이 없습니다"
         ~en:"The language server found no symbol")
    ~selected:pane.model.infra.code.lsp_selected_index ~draw:(draw_symbol pane)

let draw_hover ({ model; grid; theme; body; _ } as pane : Code_pane.t) ~asked
    text =
  Code_pane.headline pane asked;
  match text with
  | None ->
      Code_pane.notice pane
        (Code_pane.say pane ~ko:"언어 서버의 설명이 없습니다"
           ~en:"The language server has nothing to say here")
  | Some _ ->
      let style = H.text_style ~theme () in
      Code_pane.scrolled pane
        (Infra_store.lsp_hover_lines model.infra)
        ~draw:(fun ~y line ->
          ignore
            (H.put_clipped ~grid ~clip:body ~x:(body.x + 1) ~y
               ~max_w:(body.w - 1) ~style line
              : int))

let draw_symbol_lookup (pane : Code_pane.t) ~asked
    (res : Wire_infra.symbol_lookup_result) =
  let rows = Infra_store.lsp_symbol_lookup_rows pane.model.infra in
  let def_count = List.length res.definitions in
  let other_count =
    List.fold_left
      (fun acc (entry : Wire_infra.symbol_lookup_other_places) ->
        acc + List.length entry.lines)
      0 res.other_places
  in
  let flags =
    (if res.truncated then [ Code_pane.say pane ~ko:"잘림" ~en:"truncated" ]
     else [])
    @
    if not res.definitions_complete then
      [ Code_pane.say pane ~ko:"정의 불완전" ~en:"definitions incomplete" ]
    else []
  in
  let flag_suffix =
    match flags with
    | [] -> ""
    | parts ->
        " · " ^ Glyph.to_utf8 Glyph.Warning_triangle ^ " "
        ^ String.concat ", " parts
  in
  Code_pane.headline pane
    (Printf.sprintf "%s · %s%s · %s" asked
       (Code_pane.say pane
          ~ko:(Printf.sprintf "정의 %d · 기타 %d" def_count other_count)
          ~en:(Printf.sprintf "%d defs · %d other" def_count other_count))
       flag_suffix
       (Code_pane.say pane ~ko:"[Enter] 열기 · [Esc] 파일"
          ~en:"[Enter] open · [Esc] file"));
  let body = pane.body in
  let y = ref body.y and bot = Rect.bottom body in
  let warn_banner =
    match (res.truncated, res.definitions_complete) with
    | true, false ->
        Some
          (Code_pane.say pane
             ~ko:"결과가 잘렸고 일부 정의 분류가 완료되지 않았습니다 (truncated · definitions_complete=false)"
             ~en:"Results truncated and definition classification is incomplete (truncated · definitions_complete=false)")
    | true, true ->
        Some
          (Code_pane.say pane
             ~ko:"검색 상한으로 일부 결과가 잘렸습니다 (truncated)"
             ~en:"Some results were omitted at the search limit (truncated)")
    | false, false ->
        Some
          (Code_pane.say pane
             ~ko:"정의 분류가 완전하지 않습니다 · 분류되지 않은 정의가 기타 위치에 있을 수 있습니다"
             ~en:"Definitions incomplete · unrecognized definitions may remain in other places")
    | false, true -> None
  in
  let clean_notes =
    List.filter_map
      (fun note ->
        let s = H.sanitize_single_line note |> String.trim in
        if String.equal s "" then None else Some s)
      res.notes
  in
  let put_banner ~style text =
    let line_rect = Rect.make ~x:body.x ~y:!y ~w:body.w ~h:1 in
    ignore
      (H.put_clipped ~grid:pane.grid ~clip:line_rect ~x:(body.x + 2) ~y:!y
         ~max_w:(Int.max 0 (body.w - 2)) ~style text
        : int);
    incr y
  in
  let warn_style =
    H.status_style ~theme:pane.theme ~attrs:Attr.bold Theme.Status_attention
  in
  let notes_text = String.concat " · " clean_notes in
  let avail = bot - !y in
  let has_rows = match rows with [] -> false | _ :: _ -> true in
  let reserve = if has_rows then 1 else 0 in
  (match (warn_banner, clean_notes) with
   | Some warn, _ :: _ ->
       if avail >= 2 + reserve then begin
         put_banner ~style:warn_style
           (Glyph.to_utf8 Glyph.Warning_triangle ^ " " ^ warn);
         put_banner ~style:(H.whisper_style ~theme:pane.theme ())
           (Glyph.to_utf8 Glyph.Separator_dot ^ " " ^ notes_text)
       end
       else if avail >= 1 + reserve then
         put_banner ~style:warn_style
           (Glyph.to_utf8 Glyph.Warning_triangle ^ " " ^ warn ^ " · "
          ^ notes_text)
   | Some warn, [] ->
       if avail >= 1 + reserve then
         put_banner ~style:warn_style
           (Glyph.to_utf8 Glyph.Warning_triangle ^ " " ^ warn)
   | None, _ :: _ ->
       if avail >= 1 + reserve then
         put_banner ~style:(H.whisper_style ~theme:pane.theme ())
           (Glyph.to_utf8 Glyph.Separator_dot ^ " " ^ notes_text)
   | None, [] -> ());
  let list_body =
    Rect.make ~x:body.x ~y:!y ~w:body.w ~h:(Int.max 0 (bot - !y))
  in
  if not (Rect.is_empty list_body) then
    let list_pane = { pane with body = list_body } in
    Code_pane.choices list_pane rows
      ~none:
        (Code_pane.say pane ~ko:"심볼 위치를 찾지 못했습니다"
           ~en:"No symbol occurrences found")
      ~selected:pane.model.infra.code.lsp_selected_index
      ~draw:(fun ~line ~bg ~selected row ->
        match row with
        | Infra_store.Lookup_definition d ->
            let detail =
              match (d.declaration, d.comment) with
              | Some decl, _ when String.trim decl <> "" ->
                  "  " ^ H.sanitize_single_line decl
              | (Some _ | None), Some cmt when String.trim cmt <> "" ->
                  "  " ^ H.sanitize_single_line cmt
              | (Some _ | None), (Some _ | None) -> ""
            in
            put_place list_pane ~line
              ~style:(row_style list_pane ~selected ~bg)
              (Printf.sprintf "[def] %s:%d%s"
                 (H.sanitize_single_line d.path)
                 d.line detail)
        | Infra_store.Lookup_other_place { path; line = line_no } ->
            put_place list_pane ~line
              ~style:(row_style list_pane ~selected ~bg)
              (Printf.sprintf "[ref] %s:%d"
                 (H.sanitize_single_line path)
                 line_no))

let draw_language_server (pane : Code_pane.t) =
  let code = pane.model.infra.code in
  match code.lsp_asked with
  | None ->
      Code_pane.headline pane
        ~style:(H.whisper_style ~theme:pane.theme ())
        (Code_pane.say pane
           ~ko:"Keeper 파일의 심볼을 선택해 조회하거나 [o]로 개요를 확인하세요"
           ~en:"Pick a name in a Keeper's file to ask about it, or [o] for its outline");
      Code_pane.unanswered pane code.lsp_answer
  | Some asked -> (
      let asked = asked_label ~lang:pane.model.lang asked in
      match Observed.to_option code.lsp_answer with
      | Some (Wire_infra.Lsp_locations locations) ->
          draw_locations pane ~asked locations
      | Some (Wire_infra.Lsp_symbols _) -> draw_symbols pane ~asked
      | Some (Wire_infra.Lsp_hover_text text) -> draw_hover pane ~asked text
      | Some (Wire_infra.Lsp_symbol_lookup_result res) ->
          draw_symbol_lookup pane ~asked res
      | None ->
          Code_pane.headline pane
            (Printf.sprintf "%s · %s" asked
               (Code_pane.say pane ~ko:"[Esc] 파일" ~en:"[Esc] file"));
          Code_pane.unanswered pane code.lsp_answer)
