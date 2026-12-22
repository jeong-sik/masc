type row =
  | Blank
  | Accepted of {
      post : Board_types.post;
      diagnostics : Board_content_json.diagnostic list;
    }
  | Rejected of {
      error : Board_types.posts_row_error;
      diagnostics : Board_content_json.diagnostic list;
    }

module Content = Fs_compat.Private_jsonl_content

let is_whitespace = function
  | ' ' | '\012' | '\n' | '\r' | '\t' -> true
  | _ -> false

let rec slice_has_content_unchecked s idx stop =
  idx < stop
  && (not (is_whitespace (String.unsafe_get s idx))
      || slice_has_content_unchecked s (idx + 1) stop)

let slice_has_content s ~start ~stop =
  if start < 0 || stop > String.length s then
    invalid_arg "Board_posts_rows.slice_has_content";
  slice_has_content_unchecked s start stop

let line_span bytes ~start ~stop ~has_newline =
  if has_newline
     && stop > start
     && Char.equal bytes.[start] '{'
     && Char.equal bytes.[stop - 1] '}'
  then Some { Board_row_index.offset = start; length = stop - start + 1 }
  else None

let iter_lines_with_offsets bytes f =
  let len = String.length bytes in
  let rec loop line_number pos =
    if pos > len then ()
    else if pos = len then
      (* Match [String.split_on_char '\n']: empty string produces one blank
         line, trailing '\n' ends cleanly without a non-empty trailing row. *)
      ()
    else
      match String.index_from_opt bytes pos '\n' with
      | Some nl ->
        f ~line_number ~start:pos ~stop:nl ~has_newline:true;
        loop (line_number + 1) (nl + 1)
      | None ->
        f ~line_number ~start:pos ~stop:len ~has_newline:false
  in
  loop 1 0

let decode ~line text =
  if not (slice_has_content text ~start:0 ~stop:(String.length text)) then Blank
  else
    match Yojson.Safe.from_string text with
    | json ->
      let decoded = Board_content_json.post_of_yojson json in
      (match decoded.value with
       | Some post -> Accepted { post; diagnostics = decoded.diagnostics }
       | None -> Rejected {
           error = Board_types.Invalid_posts_row { line };
           diagnostics = decoded.diagnostics;
         })
    | exception Yojson.Json_error detail ->
      Rejected {
        error = Board_types.Invalid_posts_json { line; detail };
        diagnostics = [];
      }

(* [open_line] is what the pieces so far hold after their last newline; the
   next piece continues it. *)
let content_lines content =
  let open_line, lines =
    Content.fold_pieces content ~init:("", []) ~f:(fun (open_line, lines) ~offset:_ piece ->
      match String.split_on_char '\n' piece with
      | [] -> open_line, lines
      | first :: rest ->
        List.fold_left (fun (line, lines) next -> next, line :: lines)
          (open_line ^ first, lines) rest)
  in
  List.rev (open_line :: lines)

let rewrite_snapshot_receipt ~content result =
  Fs_compat.private_jsonl_cursor_success_receipt result
  |> Result.map (fun (receipt : Fs_compat.Private_jsonl_cursor.t
                       Fs_compat.private_jsonl_success_receipt) ->
    { Fs_compat.value = { Fs_compat.content; cursor = receipt.value };
      settlement_error = receipt.settlement_error })
