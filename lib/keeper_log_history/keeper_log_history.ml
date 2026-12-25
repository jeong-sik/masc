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

(* Rows are only appended to the current file. A backup stays as it was. *)
let rec same_segments ~dir before after =
  match before, after with
  | [], [] -> Ok true
  | ((segment : Keeper_log_rotation.segment), prior) :: before,
    ((other : Keeper_log_rotation.segment), current) :: after
    when String.equal segment.filename other.filename ->
    let path = Filename.concat dir segment.filename in
    let unchanged () =
      match segment.backup with
      | None -> Fs_compat.jsonl_appended_since path ~prior current
      | Some _ ->
        Fs_compat.jsonl_append_only_successor prior current
        && prior.Unix.st_size = current.Unix.st_size
    in
    (match unchanged () with
     | true -> same_segments ~dir before after
     | false -> Ok false
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
     | exception Unix.Unix_error (error, _, _) -> Error (path ^ ": " ^ Unix.error_message error))
  | [], _ :: _ | _ :: _, [] | _ :: _, _ :: _ -> Ok false

let observe ?current_filename ~dir ~storage_error ~changed f =
  let open Result.Syntax in
  let snapshot () = Result.map_error storage_error (inventory ?current_filename dir) in
  let* before = snapshot () in
  let reading = f before in
  let* after = snapshot () in
  let* same = Result.map_error storage_error (same_segments ~dir before after) in
  if same then reading else Error changed

let with_snapshot ?current_filename ~dir f =
  observe ?current_filename ~dir ~storage_error:Fun.id ~changed:(dir ^ " changed during the manifest scan") f

type extent = All_rows | Earlier_rows | Continued_page
type cursor = Keeper_log_cursor.t
type page_error = Invalid_cursor | Source_changed | Read_error of string
type line = { text : string; before : cursor }
type tail = { lines : line list; extent : extent; older : cursor option }

let cursor_of_string text =
  match Keeper_log_cursor.decode text with Some cursor -> Ok cursor | None -> Error Invalid_cursor

let cursor_to_string = Keeper_log_cursor.encode

(* An append that is half done has new times on the old length, as an edit in
   place has. Only then look again between appends before giving the cursor up:
   a shorter file was cut, however long it is by the second look. *)
let cursor_reaches ~current_path stamp active =
  if Keeper_log_cursor.still_current stamp active then Ok true
  else match stamp, active with
    | Some prior, Some stats when prior.Keeper_log_cursor.size = stats.Unix.st_size ->
      (match Fs_compat.lstat_between_appends current_path with
       | settled -> Ok (Keeper_log_cursor.still_current stamp (Some settled))
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
       | exception Unix.Unix_error (error, _, _) ->
         Error (Read_error (current_path ^ ": " ^ Unix.error_message error)))
    | None, _ | _, None | Some _, Some _ -> Ok false

let read_page ~current_path ~trace_id ~turn_id ~limit ~max_lines ?cursor () =
  let open Result.Syntax in
  let dir = Filename.dirname current_path and current_filename = Filename.basename current_path in
  let storage_error detail = Read_error detail in
  let rec older_segments generation = function
    | [] -> Error Source_changed
    | (((segment : Keeper_log_rotation.segment), _) :: _) as files
      when segment.backup = generation -> Ok files
    | _ :: rest -> older_segments generation rest
  in
  if max_lines <= 0 then Error Invalid_cursor
  else observe ~current_filename ~dir ~storage_error ~changed:Source_changed (fun files ->
    let scope = Keeper_log_cursor.scope ~current_path ~trace_id ~turn_id ~limit in
    let inventory = Keeper_log_cursor.inventory files in
    let active = List.find_map (fun ((s : Keeper_log_rotation.segment), stats) ->
        if Option.is_none s.backup then Some stats else None) files in
    let* pending, before, stamp =
      match cursor with
      | None -> Ok (List.rev files, None, Option.map Keeper_log_cursor.stamp active)
      | Some (c : cursor) when not (Agent_core_sha256.equal c.scope scope) -> Error Invalid_cursor
      | Some c when not (Agent_core_sha256.equal c.inventory inventory) -> Error Source_changed
      | Some c ->
        let* reached = cursor_reaches ~current_path c.active active in
        if not reached then Error Source_changed else
        let* files = older_segments c.generation (List.rev files) in
        (match files with
         | (_, stats) :: _ when c.before <= stats.Unix.st_size ->
           Ok (files, Some c.before, c.active)
         | [] | _ :: _ -> Error Invalid_cursor)
    in
    let rec collect remaining before acc = function
      | [] -> Ok acc
      | _ when remaining = 0 -> Ok acc
      | ((segment : Keeper_log_rotation.segment), captured) :: rest ->
        let path = Filename.concat dir segment.filename in
        let* rows = Dated_jsonl.read_file_snapshot_tail_result ?before path ~captured ~max_lines:remaining
          |> Result.map_error (function
            | Dated_jsonl.Invalid_offset _ -> Invalid_cursor
            | (Invalid_date_range _ | Not_a_directory _ | Invalid_layout_entry _ | Non_regular_file _
              | Io_error _) as error -> Read_error (Dated_jsonl.read_error_to_string error)) in
        let batch = List.map (fun row -> segment.backup, row) rows in
        collect (remaining - List.length batch) None (batch @ acc) rest
    in
    let count = if max_lines = max_int then max_int else max_lines + 1 in
    let* rows = collect count before [] pending in
    let locate (generation, (row : Dated_jsonl.tail_row)) =
      { text = row.line; before = Keeper_log_cursor.make ~scope ~inventory ~active:stamp
                                    ~generation ~before:row.offset } in
    let kept, older =
      match rows with
      | _ :: (oldest :: _ as kept) when List.length rows > max_lines ->
        List.map locate kept, Some (locate oldest).before
      | rows -> List.map locate rows, None
    in
    let extent = match cursor, older with
      | Some _, _ -> Continued_page | None, Some _ -> Earlier_rows | None, None -> All_rows in
    Ok { lines = kept; extent; older })
