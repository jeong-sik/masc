type matches =
  { rows : (string * Yojson.Safe.t) list
  ; complete : bool
  }

let read ~dir ~matches ~warn =
  let open Result.Syntax in
  let read_segment history ((segment : Keeper_log_rotation.segment), captured) =
    let path = Filename.concat dir segment.filename in
    let add acc entry =
      let malformed detail =
        warn ~path detail;
        { acc with complete = false }
      in
      match entry with
      | Dated_jsonl.Parsed (`Assoc _ as json) ->
        if matches json then { acc with rows = (segment.filename, json) :: acc.rows }
        else acc
      | Dated_jsonl.Parsed _ -> malformed "expected a JSON object"
      | Dated_jsonl.Malformed_json { detail; _ } -> malformed detail
    in
    Dated_jsonl.fold_file_snapshot_entries_result path ~captured ~init:history ~f:add
    |> Result.map_error Dated_jsonl.read_error_to_string
  in
  let rec scan history = function
    | [] -> Ok history
    | segment :: rest ->
      let* history = read_segment history segment in
      scan history rest
  in
  Keeper_log_history.with_snapshot ~dir (fun files ->
    let* history = scan { rows = []; complete = true } files in
    Ok { history with rows = List.rev history.rows })
