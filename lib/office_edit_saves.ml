type outcome =
  | Saved of Agent_core_sha256.t
  | Failed of string
  | Unchanged

type row =
  { at : float
  ; document : Agent_core_sha256.t
  ; editor_name : string
  ; still_open : bool
  ; outcome : outcome
  }

let dirname = Masc_entry.(name Office_edits)

let path ~base_path (edit : Office_editor.edit) =
  Filename.concat
    (Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname)
    (edit.key ^ ".jsonl")
;;

let row_to_json row =
  let outcome =
    match row.outcome with
    | Saved attachment -> "saved", `String (Agent_core_sha256.to_hex attachment)
    | Failed detail -> "failed", `String detail
    | Unchanged -> "unchanged", `Bool true
  in
  `Assoc
    [ "at", `Float row.at
    ; "document", `String (Agent_core_sha256.to_hex row.document)
    ; "editor_name", `String row.editor_name
    ; "still_open", `Bool row.still_open
    ; outcome
    ]
;;

let digest_field json name =
  Result.bind (Json_decode_fields.required_string_field json name) (fun hex ->
    Agent_core_sha256.of_hex hex
    |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
      name ^ " is not a SHA-256 digest"))
;;

let row_of_json json =
  let open Result.Syntax in
  let* at = Json_decode_fields.required_nullable_float_field json "at" in
  let* at = Option.to_result ~none:"at is null" at in
  let* document = digest_field json "document" in
  let* editor_name = Json_decode_fields.required_string_field json "editor_name" in
  let* still_open = Json_decode_fields.required_bool_field json "still_open" in
  let* outcome =
    let field name = Json_decode_fields.member name json in
    match field "saved", field "failed", field "unchanged" with
    | `String _, `Null, `Null ->
      Result.map (fun digest -> Saved digest) (digest_field json "saved")
    | `Null, `String detail, `Null -> Ok (Failed detail)
    | `Null, `Null, `Bool true -> Ok Unchanged
    | _, _, _ -> Error "a row is one of saved, failed and unchanged"
  in
  Ok { at; document; editor_name; still_open; outcome }
;;

let append ~base_path ~edit row =
  let line = Yojson.Safe.to_string (row_to_json row) ^ "\n" in
  match
    Fs_compat.append_private_jsonl_durable_stable_result (path ~base_path edit) line
    |> Fs_compat.private_jsonl_cursor_success_receipt
  with
  | Ok receipt ->
    (* The row is committed; what failed after it is closing the file. *)
    Option.iter
      (fun error ->
         Log.Server.warn
           "an edit's save was recorded and its file was not settled: %s"
           (Fs_compat.private_jsonl_transaction_error_to_string error))
      receipt.Fs_compat.settlement_error;
    Ok ()
  | Error error -> Error (Fs_compat.private_jsonl_transaction_error_to_string error)
;;

(* The last save of an open editor and the save of its closing are two requests,
   and the larger file can arrive second. *)
let in_order earlier later =
  match Bool.compare later.still_open earlier.still_open with
  | 0 -> Float.compare earlier.at later.at
  | open_first -> open_first
;;

let read ~base_path ~edit =
  let open Result.Syntax in
  let* snapshot =
    Fs_compat.read_private_jsonl_durable_locked_result (path ~base_path edit) ~after:None
    |> Result.map_error Fs_compat.private_jsonl_transaction_error_to_string
  in
  let rec rows line read = function
    | [] | [ "" ] -> Ok (List.stable_sort in_order (List.rev read))
    | text :: rest ->
      let* row =
        Result.bind (Json_util.parse text) row_of_json
        |> Result.map_error (fun detail -> Printf.sprintf "row %d: %s" line detail)
      in
      rows (line + 1) (row :: read) rest
  in
  rows 1 [] (String.split_on_char '\n' snapshot.Fs_compat.bytes)
;;
