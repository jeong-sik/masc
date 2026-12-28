(* See lsp_position.mli. Moved from keeper_tool_code_query.ml when the REST
   route became the second caller: two copies of the column search would
   drift, and the drift would show as two surfaces disagreeing about where a
   name sits. *)

let line_of_document (document : Lsp_questions.document) ~line_index =
  let lines = String.split_on_char '\n' document.text in
  match List.nth_opt lines line_index with
  | Some line -> Ok line
  | None ->
    Error
      (Printf.sprintf
         "%s has %d lines, so line %d is past its end"
         document.path
         (List.length lines)
         (line_index + 1))
;;

(* Advance by one byte, including overlapping starts. String.find_all
   skips overlaps, which would make "aa" look unique in "aaa". *)
let columns_of ~line ~symbol =
  let find = String.find_first ~sub:symbol in
  let rec scan from acc =
    match find ~start:from line with
    | None -> List.rev acc
    | Some at -> scan (at + 1) (at :: acc)
  in
  if String.equal symbol "" then [] else scan 0 []
;;

(* Only offer a correction at a Unicode identifier boundary. The input is
   valid UTF-8 and both offsets are character boundaries. Keep explicitly
   requested positions literal, including operators and overlapping starts. *)
let inside_identifier text offset =
  let continues i =
    String.get_utf_8_uchar text i |> Uchar.utf_decode_uchar |> Uucp.Id.is_xid_continue
  in
  offset > 0 && offset < String.length text
  && continues offset
  && continues (Utf8_boundary.at_or_before text (offset - 1))
;;

let unique_literal_line ~text ~symbol =
  if String.equal symbol "" || String.contains symbol '\n'
     || not (String.is_valid_utf_8 symbol && String.is_valid_utf_8 text)
  then None
  else
    let find = String.find_first ~sub:symbol in
    match find text with
    | None -> None
    | Some at when inside_identifier text at
                   || inside_identifier text (at + String.length symbol) -> None
    | Some at ->
      match find ~start:(at + 1) text with
      | Some _ -> None
      | None ->
        let rec line_number start number =
          match String.index_from_opt text start '\n' with
          | Some next when next < at -> line_number (next + 1) (number + 1)
          | None | Some _ -> number
        in
        Some (line_number 0 1)
;;

let column_of ~line ~symbol ~occurrence ~line_number =
  if not (String.is_valid_utf_8 line) then
    Error (Printf.sprintf "line %d is not valid UTF-8" line_number)
  else if not (String.is_valid_utf_8 symbol) then
    Error "symbol is not valid UTF-8"
  else match columns_of ~line ~symbol with
  | [] -> Error (Printf.sprintf "%S is not on line %d" symbol line_number)
  | columns ->
    (match List.nth_opt columns (occurrence - 1) with
     | Some column ->
       (* The pool advertises no alternative position encoding, so LSP uses
          UTF-16. Search literal UTF-8 bytes, then count the selected prefix
          in protocol code units. Supplementary scalars use a surrogate pair;
          combining marks and tabs each remain one code unit. *)
       let rec count offset units =
         if offset = column then units
         else
           let decoded = String.get_utf_8_uchar line offset in
           let scalar = Uchar.to_int (Uchar.utf_decode_uchar decoded) in
           count (offset + Uchar.utf_decode_length decoded)
             (units + if scalar > 0xffff then 2 else 1)
       in
       Ok (count 0 0)
     | None ->
       Error
         (Printf.sprintf
            "%S occurs %d time(s) on line %d, so there is no occurrence %d"
            symbol
            (List.length columns)
            line_number
            occurrence))
;;

let language_of ~path =
  match Lsp_process_manager.language_of_path path with
  | Some language -> Ok language
  | None ->
    Error
      (Printf.sprintf
         "no language server covers %s; this answers about %s"
         (Filename.extension path)
         (String.concat ", " (Lsp_process_manager.covered_extensions ())))
;;

let not_in_a_project ~path ~markers =
  Printf.sprintf
    "%s is in the workspace but not inside a project: no %s above it. A \
     language server rooted at the workspace would answer about unrelated \
     trees."
    path
    (String.concat " or " markers)
;;

