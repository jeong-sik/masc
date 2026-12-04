(* A rotation can rename several files during one scan. Observe identities on both
   sides so an old ".1" and the same file under ".2" never both reach the output. *)
let inventory ?current_filename dir =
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
      match (Unix.lstat dir).Unix.st_kind with
      | Unix.S_DIR -> Ok (Array.to_list (Sys.readdir dir))
      | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK ->
        Error (dir ^ " is not a directory")
      | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
    in
    names
    |> List.filter_map Keeper_log_rotation.jsonl_segment
    |> List.filter (fun (segment : Keeper_log_rotation.segment) ->
         match current_filename with
         | None -> true
         | Some name -> String.equal name segment.current_filename)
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

let with_snapshot ?current_filename ~dir f =
  let open Result.Syntax in
  let* before = inventory ?current_filename dir in
  let* value = f before in
  let* after = inventory ?current_filename dir in
  if List.equal same_segment before after then Ok value
  else Error (dir ^ " changed during the manifest scan")

type extent = All_rows | Earlier_rows
type tail = { lines : string list; extent : extent }

let read_tail ~current_path ~max_lines =
  let open Result.Syntax in
  let dir = Filename.dirname current_path in
  let current_filename = Filename.basename current_path in
  let rec newest_first remaining lines = function
    | [] -> Ok lines
    | _ when remaining = 0 -> Ok lines
    | ((segment : Keeper_log_rotation.segment), captured) :: rest ->
      let path = Filename.concat dir segment.filename in
      let* rows = Dated_jsonl.read_file_snapshot_tail_result path ~captured ~max_lines:remaining
        |> Result.map_error Dated_jsonl.read_error_to_string in
      let batch = List.map (fun (row : Dated_jsonl.tail_row) -> row.line) rows in
      newest_first (remaining - List.length batch) (batch @ lines) rest
  in
  if max_lines < 0 then Error "negative manifest tail limit"
  else
    with_snapshot ~dir ~current_filename (fun files ->
      (* The one older row distinguishes a full window from one that exactly fits. *)
      let count = if max_lines = max_int then max_int else max_lines + 1 in
      let* lines = newest_first count [] (List.rev files) in
      match lines with
      | _ :: kept when List.length lines > max_lines -> Ok { lines = kept; extent = Earlier_rows }
      | lines -> Ok { lines; extent = All_rows })
