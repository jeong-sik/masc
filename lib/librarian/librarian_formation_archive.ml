module Digest = Agent_core.Checkpoint_objects
module Row = Librarian_formation_row

type segment =
  { previous : Digest.digest option
  ; rows : Row.t list
  }

let ( let* ) = Result.bind
let segment_dir_suffix = ".formation"
let directory_suffix = Librarian_log_store.suffix ^ segment_dir_suffix

let directory_of_log_path path = path ^ segment_dir_suffix

let directory_for_keepers_dir ~keepers_dir ~keeper_id =
  Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id |> directory_of_log_path
;;

let segment_path ~log_path (sha : Digest.digest) =
  Filename.concat (directory_of_log_path log_path) ((sha :> string) ^ ".json")
;;

let decode_log_row raw = Result.to_option (Librarian_log_store.decode raw)

let previous_segment = function
  | Librarian_log.Committed { cause = Checkpoint { formation_segment; _ }; _ } -> formation_segment
  | Started _
  | Committed { cause = (Direct _ | Read _ | Make_room _ | Adopt _ | Skip _ | Molt_and_synthesize _); _ } ->
    None
;;

let encode segment =
  let previous =
    match segment.previous with
    | None -> `Null
    | Some sha -> `String (sha :> string)
  in
  Yojson.Safe.to_string
    (`List [ `String "librarian.formation.v1"; previous; `List (List.map Row.to_json segment.rows) ])
;;

let decode ?max_rows bytes =
  let previous = function
    | `Null -> Ok None
    | `String sha -> Result.map Option.some (Digest.digest_of_hex sha)
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ ->
      Error "invalid previous formation segment"
  in
  let rec parse_rows acc = function
    | [] -> Ok (List.rev acc)
    | raw :: rest ->
      let* row = Result.map_error Keeper_memory_os_types.wire_error_to_string (Row.of_json raw) in
      parse_rows (row :: acc) rest
  in
  match Yojson.Safe.from_string bytes with
  | `List [ `String "librarian.formation.v1"; link; `List (_ :: _ as rows) ] ->
    let* () =
      match max_rows with
      | Some n when List.compare_length_with rows n > 0 -> Error "formation row limit"
      | Some _ | None -> Ok ()
    in
    let* previous = previous link in
    let* rows = parse_rows [] rows in
    Ok { previous; rows }
  | _ -> Error "invalid formation segment"
  | exception Yojson.Json_error _ -> Error "invalid formation segment JSON"
;;

let publish ~log_path segment =
  let bytes = encode segment in
  let sha = Digest.digest_of_bytes bytes in
  let dir = directory_of_log_path log_path in
  let path = segment_path ~log_path sha in
  let* () =
    match Fs_compat.mkdir_p dir with
    | () -> Ok ()
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception (Sys_error detail) -> Error detail
    | exception (Unix.Unix_error _ as exn) -> Error (Printexc.to_string exn)
  in
  let* existing = Fs_compat.load_owned_regular_file ~ownership_root:(Filename.dirname log_path) path
    |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string in
  let* () =
    match existing with
    | None -> Fs_compat.save_file_atomic_strict path bytes
    | Some existing when String.equal existing bytes -> Fs_compat.sync_file_and_parent_strict path
    | Some _ -> Error "existing formation segment has different bytes"
  in
  (* The segment's parent sync does not publish a newly created directory
     entry in the Keeper directory. Do that before a checkpoint can link it. *)
  let* () = Fs_compat.sync_file_and_parent_strict dir in
  Ok sha
;;

let capture ~current ~log_path ~expected_rows_end ~expected_tail =
  let collect rows raw = raw :: rows in
  let* raw =
    match Fs_compat.fold_private_jsonl_locked_result log_path ~init:[] ~f:collect with
    | Private_file_succeeded (Present { value; rows_end; _ })
    | Private_file_succeeded_with_cleanup_failure { value = Present { value; rows_end; _ }; _ }
      when rows_end = expected_rows_end -> Ok value
    | Private_file_succeeded (Missing | Present _)
    | Private_file_succeeded_with_cleanup_failure { value = (Missing | Present _); _ } ->
      Error "live Librarian journal changed before formation capture"
    | Private_file_failed (Read_error error)
    | Private_file_failed_with_cleanup_failure { error = Read_error error; _ } ->
      Error (Fs_compat.Private_jsonl_rows.error_to_string error)
    | Private_file_failed Snapshot_changed
    | Private_file_failed_with_cleanup_failure { error = Snapshot_changed; _ } ->
      Error "live Librarian journal moved during formation capture"
  in
  let* raw =
    match raw with
    | last :: _ when decode_log_row last = Some expected_tail -> Ok (List.rev raw)
    | [] | _ :: _ -> Error "live Librarian journal no longer has the expected formation tail"
  in
  let module Evidence = Librarian_history_effects in
  let rec project rows = function
    | [] -> Evidence.project ~current rows
    | raw :: rest ->
      (match decode_log_row raw with
       | None -> None
       | Some line -> project (Evidence.entry line :: rows) rest)
  in
  match raw with
  | [] -> Error "live Librarian journal is empty"
  | first :: rest ->
    (match decode_log_row first with
     | None -> Ok None
     | Some line ->
       match project [Evidence.entry line] rest with
       | None -> Ok None
       | Some rows ->
         let* sha = publish ~log_path { previous = previous_segment line; rows } in
         Ok (Some sha))
;;

let read_chain ~log_path ~bounds head =
  let ownership_root = Filename.dirname log_path in
  let load remaining path =
    match remaining with
    | None ->
      Fs_compat.load_owned_regular_file ~ownership_root path
      |> Result.map_error Fs_compat.owned_regular_file_read_error_to_string
    | Some (bytes, _, _) when bytes <= 0 -> Error "formation byte limit"
    | Some (bytes, _, _) ->
      match Fs_compat.load_owned_regular_file_prefix ~ownership_root ~max_bytes:bytes path with
      | Error e -> Error (Fs_compat.owned_regular_file_read_error_to_string e)
      | Ok None -> Ok None
      | Ok (Some file) when file.truncated -> Error "formation byte limit"
      | Ok (Some file) -> Ok (Some file.content)
  in
  let rec follow seen remaining rows sha =
    let key = (sha : Digest.digest :> string) in
    if Set_util.StringSet.mem key seen then Error "cyclic formation segments"
    else
      let* bytes = load remaining (segment_path ~log_path sha) in
      match bytes with
      | None -> Error "missing formation segment"
      | Some bytes when not (String.equal (Digest.digest_of_bytes bytes :> string) key) ->
        Error "formation segment digest mismatch"
      | Some bytes ->
        let max_rows = Option.map (fun (_, lines, _) -> lines) remaining in
        let* segment = decode ?max_rows bytes in
        let rows = List.append segment.rows rows in
        let continue budget previous =
          follow (Set_util.StringSet.add key seen) budget rows previous
        in
        match remaining with
        | None ->
          (match segment.previous with None -> Ok rows | Some previous -> continue None previous)
        | Some (left, lines, target) ->
          let lines = lines - List.length segment.rows in
          let matches = function
            | Row.Started _ -> target = 0
            | Row.Committed c -> c.seq = target
          in
          if List.exists matches segment.rows then Ok rows
          else
            match segment.previous with
            | None -> Error "missing formation predecessor"
            | Some _ when lines = 0 -> Error "formation row limit"
            | Some previous ->
              continue (Some (left - String.length bytes, lines, target)) previous
  in
  follow Set_util.StringSet.empty bounds [] head
;;

let read ~log_path head = read_chain ~log_path ~bounds:None head

let read_suffix ~log_path ~max_bytes ~max_rows ~predecessor head =
  if predecessor < 0 || max_rows <= 0 then Error "invalid formation bounds"
  else read_chain ~log_path ~bounds:(Some (max_bytes, max_rows, predecessor)) head
;;
