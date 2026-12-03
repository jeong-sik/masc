type matches =
  { rows : (string * Yojson.Safe.t) list
  ; complete : bool
  }

(* A rotation can rename several files during one scan. Observe identities on both
   sides so an old ".1" and the same file under ".2" never both reach the output. *)
let inventory dir =
  let open Result.Syntax in
  let seen = Hashtbl.create 16 in
  let rec inspect acc = function
    | [] -> Ok (List.rev acc)
    | (segment : Keeper_log_rotation.segment) :: rest ->
      let path = Filename.concat dir segment.filename in
      let stats = Unix.lstat path in
      let identity = stats.Unix.st_dev, stats.Unix.st_ino in
      if stats.Unix.st_kind <> Unix.S_REG then Error (path ^ " is not a regular file")
      else if Hashtbl.mem seen identity then Error (path ^ " repeats a manifest file identity")
      else begin
        Hashtbl.add seen identity ();
        inspect ((segment, stats) :: acc) rest
      end
  in
  try
    let* names =
      match Unix.lstat dir with
      | { Unix.st_kind = Unix.S_DIR; _ } -> Ok (Array.to_list (Sys.readdir dir))
      | _ -> Error (dir ^ " is not a directory")
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
    in
    names
    |> List.filter_map Keeper_log_rotation.jsonl_segment
    |> List.sort Keeper_log_rotation.compare_oldest_first
    |> inspect []
  with
  | Unix.Unix_error (error, operation, path) ->
    Error (Printf.sprintf "%s %s: %s" operation path (Unix.error_message error))
  | Sys_error detail -> Error detail

let same_segment ((segment : Keeper_log_rotation.segment), before)
                 ((other : Keeper_log_rotation.segment), after) =
  String.equal segment.filename other.filename
  && Fs_compat.jsonl_append_only_successor before after
  && (Option.is_none segment.backup || before.Unix.st_size = after.Unix.st_size)

let read ~dir ~matches ~warn =
  let open Result.Syntax in
  let read_segment history (segment : Keeper_log_rotation.segment) =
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
    match Dated_jsonl.fold_file_appended_entries_result path ~cursor:None ~init:history ~f:add with
    | Ok (Dated_jsonl.Appended (history, _)) -> Ok history
    | Ok Dated_jsonl.Cursor_invalidated -> Error (path ^ " changed during the scan")
    | Error error -> Error (Dated_jsonl.read_error_to_string error)
  in
  let rec scan history = function
    | [] -> Ok history
    | (segment, _) :: rest ->
      let* history = read_segment history segment in
      scan history rest
  in
  let* before = inventory dir in
  let* history = scan { rows = []; complete = true } before in
  let* after = inventory dir in
  if List.equal same_segment before after
  then Ok { history with rows = List.rev history.rows }
  else Error (dir ^ " changed during the manifest scan")
