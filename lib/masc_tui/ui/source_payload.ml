module Theme = Masc_tui_core.Theme
module Color = Masc_tui_term.Color
module Style = Masc_tui_term.Style

type t =
  | File_text of { path : string; first_line : int option; text : string }
  | File_edit of { path : string; old_text : string; new_text : string }

let string_field fields key =
  match List.assoc_opt key fields with
  | Some (`String s) -> Some s
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
  | None ->
      None

let line_field fields key =
  match List.assoc_opt key fields with
  | Some (`Int n) when n >= 1 -> Some n
  | Some
      ( `Int _ | `Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _
      | `Assoc _ )
  | None ->
      None

(* Read, Write and Edit name their file [file_path]; a Read result and the
   tool_*_file tools name it [path]. *)
let path_of fields =
  match string_field fields "file_path" with
  | Some _ as path -> path
  | None -> string_field fields "path"

let without keys fields =
  List.filter (fun (key, _) -> not (List.exists (String.equal key) keys)) fields

let of_json = function
  | `Assoc fields -> (
      match path_of fields with
      | None -> None
      | Some path -> (
          match
            (string_field fields "old_string", string_field fields "new_string")
          with
          | Some old_text, Some new_text ->
              Some
                ( File_edit { path; old_text; new_text },
                  `Assoc (without [ "old_string"; "new_string" ] fields) )
          | (Some _ | None), (Some _ | None) -> (
              match string_field fields "content" with
              | Some "" | None -> None
              | Some text ->
                  Some
                    ( File_text
                        { path; first_line = line_field fields "offset"; text },
                      `Assoc (without [ "content" ] fields) ))))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

(* The plain tool-output renderer draws a tab as four spaces; code rows here
   sit next to its rows, so they draw it the same way. *)
let tab_as_spaces = "    "

let expand_tabs text = String.concat tab_as_spaces (String.split_on_char '\t' text)

(* A file's final newline, LF or CRLF, ends its last line; it does not open
   another. [Code_lexer.rows_of_source] reads the CRLFs before it as LF. *)
let without_final_newline text =
  let drop count = String.sub text 0 (String.length text - count) in
  if String.ends_with ~suffix:"\r\n" text then drop 2
  else if String.ends_with ~suffix:"\n" text then drop 1
  else text

let file_rows ~language text =
  let text = without_final_newline (expand_tabs text) in
  if String.equal text "" then []
  else Code_lexer.rows_of_source ~language text

(* An edit's text is a piece of a file: a newline at its end is part of the
   change, so it shows as an empty row. *)
let edit_rows ~language text =
  if String.equal text "" then []
  else Code_lexer.rows_of_source ~language (expand_tabs text)

let span style text : Markdown.styled_span = { text; style; hyperlink = None }

let code_spans ~theme ~bg segments =
  List.map
    (fun (seg : Code_lexer.segment) ->
      span (Code_lexer.style_of_token ~theme ~bg seg.kind) seg.text)
    segments

let display_lines ~(theme : Theme.t) ~width ~bg source =
  let gutter_style = Style.make ~fg:(Color.of_rgb theme.text_muted) ~bg () in
  let wrap ~gutter ~continuation segments =
    Markdown.wrap_styled_spans ~width
      ~prefix:[ span gutter_style gutter ]
      ~continuation:[ span gutter_style continuation ]
      (code_spans ~theme ~bg segments)
  in
  match source with
  | File_text { path; first_line; text } -> (
      let lexed = file_rows ~language:(Code_lexer.language_of_path path) text in
      match first_line with
      | None -> List.concat_map (wrap ~gutter:"" ~continuation:"") lexed
      | Some first ->
          let last = first + List.length lexed - 1 in
          let digits = String.length (Int.to_string last) in
          let blank = String.make (digits + 1) ' ' in
          List.concat
            (List.mapi
               (fun i row ->
                 wrap
                   ~gutter:(Printf.sprintf "%*d " digits (first + i))
                   ~continuation:blank row)
               lexed))
  | File_edit { path; old_text; new_text } ->
      let language = Code_lexer.language_of_path path in
      let side marker kind text =
        List.concat_map
          (fun row ->
            wrap ~gutter:marker ~continuation:"  "
              (List.map (Diff.tint kind) row))
          (edit_rows ~language text)
      in
      side "- " Code_lexer.Diff_removed old_text
      @ side "+ " Code_lexer.Diff_added new_text
