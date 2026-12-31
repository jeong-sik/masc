type outcome =
  | Saved of Agent_core_sha256.t
  | Failed of string
  | Unchanged

type save =
  { edited_at : float
  ; still_open : bool
  ; outcome : outcome
  }

type event =
  | Opened
  | Closed
  | File of save

type t =
  { being_edited : bool
  ; closings : int
  ; saves : save list
  }

let dirname = Masc_entry.(name Office_edits)

let path ~base_path (edit : Office_editor.edit) =
  Filename.concat
    (Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname)
    (edit.key ^ ".jsonl")
;;

let save_fields { edited_at; still_open; outcome } =
  [ "edited_at", `Float edited_at
  ; "still_open", `Bool still_open
  ; (match outcome with
     | Saved attachment -> "saved", `String (Agent_core_sha256.to_hex attachment)
     | Failed detail -> "failed", `String detail
     | Unchanged -> "unchanged", `Bool true)
  ]
;;

let row_to_json ~heard_at (edit : Office_editor.edit) event =
  let event =
    match event with
    | Opened -> [ "event", `String "opened" ]
    | Closed -> [ "event", `String "closed" ]
    | File save -> ("event", `String "file") :: save_fields save
  in
  `Assoc
    ([ "heard_at", `Float heard_at
     ; "document", `String (Agent_core_sha256.to_hex edit.document)
     ; "editor_name", `String edit.editor_name
     ]
     @ event)
;;

let time_field json name =
  Result.bind
    (Json_decode_fields.required_nullable_float_field json name)
    (Option.to_result ~none:(name ^ " is null"))
;;

let save_of_json json =
  let open Result.Syntax in
  let* edited_at = time_field json "edited_at" in
  let* still_open = Json_decode_fields.required_bool_field json "still_open" in
  let* outcome =
    let field name = Json_decode_fields.member name json in
    match field "saved", field "failed", field "unchanged" with
    | `String hex, `Null, `Null ->
      Agent_core_sha256.of_hex hex
      |> Result.map (fun digest -> Saved digest)
      |> Result.map_error (fun (_ : Agent_core_sha256.hex_error) ->
        "saved is not a SHA-256 digest")
    | `Null, `String detail, `Null -> Ok (Failed detail)
    | `Null, `Null, `Bool true -> Ok Unchanged
    | _, _, _ -> Error "a file is one of saved, failed and unchanged"
  in
  Ok { edited_at; still_open; outcome }
;;

let row_of_json json =
  let open Result.Syntax in
  let* heard_at = time_field json "heard_at" in
  let* event =
    let* name = Json_decode_fields.required_string_field json "event" in
    match name with
    | "opened" -> Ok Opened
    | "closed" -> Ok Closed
    | "file" -> Result.map (fun save -> File save) (save_of_json json)
    | other -> Error ("an unknown event: " ^ other)
  in
  Ok (heard_at, event)
;;

let append ~base_path ~edit ~heard_at event =
  let line = Yojson.Safe.to_string (row_to_json ~heard_at edit event) ^ "\n" in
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

(* A file that masc fetched while the editor opened again is appended after
   that opening, though masc heard of it before. *)
let of_rows rows =
  let events =
    List.stable_sort (fun (earlier, _) (later, _) -> Float.compare earlier later) rows
    |> List.map snd
  in
  let being_edited, closings =
    List.fold_left
      (fun (being_edited, closings) event ->
         match event with
         | Opened -> true, closings
         | Closed | File { still_open = false; _ } -> false, closings + 1
         | File { still_open = true; _ } -> being_edited, closings)
      (false, 0)
      events
  in
  let saves =
    List.filter_map
      (function
        | Opened | Closed -> None
        | File save -> Some save)
      events
    |> List.stable_sort (fun earlier later -> Float.compare earlier.edited_at later.edited_at)
  in
  { being_edited; closings; saves }
;;

let read ~base_path ~edit =
  let open Result.Syntax in
  let* snapshot =
    Fs_compat.read_private_jsonl_durable_locked_result (path ~base_path edit) ~after:None
    |> Result.map_error Fs_compat.private_jsonl_transaction_error_to_string
  in
  let rec rows line read = function
    | [] | [ "" ] -> Ok (of_rows (List.rev read))
    | text :: rest ->
      let* row =
        Result.bind (Json_util.parse text) row_of_json
        |> Result.map_error (fun detail -> Printf.sprintf "row %d: %s" line detail)
      in
      rows (line + 1) (row :: read) rest
  in
  rows 1 [] (String.split_on_char '\n' snapshot.Fs_compat.bytes)
;;
