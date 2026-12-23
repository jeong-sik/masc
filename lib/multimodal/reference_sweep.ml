open Result.Syntax

module Name_set = Set.Make (String)

type error =
  | Invalid_store_root of
      { dir : string
      ; detail : string
      }
  | Entry_unreadable of
      { name : string
      ; detail : string
      }
  | Snapshot_read_failed of { detail : string }
  | Snapshot_write_failed of { detail : string }
  | Delete_failed of
      { name : string
      ; detail : string
      }

let error_to_string ~store = function
  | Invalid_store_root { dir; detail } ->
    Printf.sprintf "%s root rejected at %s: %s" store dir detail
  | Entry_unreadable { name; detail } ->
    Printf.sprintf "%s entry %s unreadable: %s" store name detail
  | Snapshot_read_failed { detail } ->
    Printf.sprintf "%s candidate snapshot read failed: %s" store detail
  | Snapshot_write_failed { detail } ->
    Printf.sprintf "%s candidate snapshot write failed: %s" store detail
  | Delete_failed { name; detail } ->
    Printf.sprintf "%s delete failed for %s: %s" store name detail
;;

type report =
  { scanned : int
  ; live : int
  ; candidates_recorded : int
  ; deleted : int
  ; reclaimed_bytes : Int64.t
  ; remaining_count : int
  ; remaining_bytes : Int64.t
  }

let empty_report =
  { scanned = 0
  ; live = 0
  ; candidates_recorded = 0
  ; deleted = 0
  ; reclaimed_bytes = 0L
  ; remaining_count = 0
  ; remaining_bytes = 0L
  }
;;

type entry =
  { name : string
  ; bytes : Int64.t
  }

let total_bytes entries =
  List.fold_left (fun total entry -> Int64.add total entry.bytes) 0L entries
;;

let unix_detail error operation argument =
  Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error)
;;

let root_is_directory dir =
  match Unix.lstat dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (error, _, _) ->
    Error (Invalid_store_root { dir; detail = Unix.error_message error })
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_DIR -> Ok true
     | Unix.S_LNK -> Error (Invalid_store_root { dir; detail = "symlinked store root" })
     | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
       Error (Invalid_store_root { dir; detail = "store root is not a directory" }))
;;

(* Regular files only. A symlink ends the pass: what it points at could be
   anywhere, and deleting through it is not this sweep's call. *)
let read_entry ~dir name =
  match Unix.lstat (Filename.concat dir name) with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (error, operation, argument) ->
    Error (Entry_unreadable { name; detail = unix_detail error operation argument })
  | stat ->
    (match stat.Unix.st_kind with
     | Unix.S_REG -> Ok (Some { name; bytes = Int64.of_int stat.Unix.st_size })
     | Unix.S_LNK -> Error (Entry_unreadable { name; detail = "it is a symlink" })
     | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Ok None)
;;

let rec read_entries ~dir entries = function
  | [] -> Ok (List.rev entries)
  | name :: names ->
    let* entry = read_entry ~dir name in
    read_entries ~dir (Option.fold ~none:entries ~some:(fun entry -> entry :: entries) entry) names
;;

let entries ~is_entry ~dir =
  match Sys.readdir dir with
  | exception Sys_error detail -> Error (Invalid_store_root { dir; detail })
  | names ->
    Array.to_list names
    |> List.filter is_entry
    |> List.sort String.compare
    |> read_entries ~dir []
;;

let rec split_live ~is_live live candidates = function
  | [] -> Ok (live, List.rev candidates)
  | entry :: entries ->
    (match is_live entry.name with
     | Ok true -> split_live ~is_live (live + 1) candidates entries
     | Ok false -> split_live ~is_live live (entry :: candidates) entries
     | Error detail -> Error (Entry_unreadable { name = entry.name; detail }))
;;

let decode_snapshot ~is_entry raw =
  match Yojson.Safe.from_string raw with
  | exception Yojson.Json_error detail -> Error ("snapshot is not JSON: " ^ detail)
  | `List values ->
    let rec collect names = function
      | [] -> Ok names
      | `String name :: rest when is_entry name -> collect (Name_set.add name names) rest
      | _ :: _ -> Error "snapshot holds a value that is not an entry name"
    in
    collect Name_set.empty values
  | _ -> Error "snapshot is not a JSON array"
;;

(* No snapshot means that no pass has completed yet, so nothing was a
   candidate before. *)
let load_candidates ~is_entry ~dir path =
  match Fs_compat.load_owned_regular_file ~ownership_root:dir path with
  | Ok None -> Ok Name_set.empty
  | Ok (Some content) ->
    decode_snapshot ~is_entry content
    |> Result.map_error (fun detail -> Snapshot_read_failed { detail })
  | Error rejection ->
    Error
      (Snapshot_read_failed
         { detail = Fs_compat.owned_regular_file_read_error_to_string rejection })
;;

let save_candidates path candidates =
  `List (List.map (fun entry -> `String entry.name) candidates)
  |> Yojson.Safe.to_string
  |> Fs_compat.save_file_atomic path
  |> Result.map_error (fun detail -> Snapshot_write_failed { detail })
;;

(* The entries this pass deleted. One that is gone already is not among them. *)
let rec delete ~dir deleted = function
  | [] -> Ok deleted
  | entry :: entries ->
    (match Unix.unlink (Filename.concat dir entry.name) with
     | () -> delete ~dir (entry :: deleted) entries
     | exception Unix.Unix_error (Unix.ENOENT, _, _) -> delete ~dir deleted entries
     | exception Unix.Unix_error (error, operation, argument) ->
       Error
         (Delete_failed { name = entry.name; detail = unix_detail error operation argument }))
;;

let run ~snapshot ~is_entry ~is_live ~dir =
  let* present = root_is_directory dir in
  if not present
  then Ok empty_report
  else
    let* entries = entries ~is_entry ~dir in
    let* live, candidates = split_live ~is_live 0 [] entries in
    let path = Filename.concat dir snapshot in
    let* previous = load_candidates ~is_entry ~dir path in
    let* () = save_candidates path candidates in
    let deletable, recorded =
      List.partition (fun entry -> Name_set.mem entry.name previous) candidates
    in
    let* deleted = delete ~dir [] deletable in
    let scanned = List.length entries in
    Ok
      { scanned
      ; live
      ; candidates_recorded = List.length candidates
      ; deleted = List.length deleted
      ; reclaimed_bytes = total_bytes deleted
      ; remaining_count = live + List.length recorded
      ; remaining_bytes = Int64.sub (total_bytes entries) (total_bytes deletable)
      }
;;
