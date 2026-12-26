(** Read-only view and boot quarantine of a Keeper's ordinary current Memory OS
    snapshot ([<keeper>.memory-current.json]). *)

include Keeper_memory_os_current_types
include Keeper_memory_os_current_layout

open Result.Syntax
module Snapshot_codec = Keeper_memory_os_snapshot_codec

let source_kind_to_string = Snapshot_codec.source_kind_to_string
let to_json = Snapshot_codec.to_json
let snapshot_sha256 snapshot = Agent_core_sha256.hex (Snapshot_codec.snapshot_bytes snapshot)

module Snapshot_file = Keeper_memory_snapshot_file
module Reader = Keeper_memory_snapshot_read

let parse = Reader.parse

type read_classified =
  | No_snapshot
  | Readable of t
  | Undecodable of { rejection : string }
  | Io_unreadable of { detail : string }

let read_classified_with ~from_content ~keepers_dir ~keeper_id =
  let project snapshot content = Reader.ordinary_projection snapshot, from_content content in
  match Reader.read ~keepers_dir ~keeper_id ~project with
  | Ok None -> No_snapshot, None
  | Ok (Some (snapshot, extra)) -> Readable snapshot, extra
  | Error (Undecodable rejection) -> Undecodable { rejection }, None
  | Error (Unreadable detail) -> Io_unreadable { detail }, None
;;

let read_classified ~keepers_dir ~keeper_id =
  fst (read_classified_with ~from_content:(Fun.const None) ~keepers_dir ~keeper_id)
;;

let read_classified_with_fingerprint ~keepers_dir ~keeper_id =
  read_classified_with ~from_content:(fun content -> Some (String.length content, Agent_core_sha256.hex content))
    ~keepers_dir ~keeper_id
;;

let read_with_content ~keepers_dir ~keeper_id =
  Reader.read ~keepers_dir ~keeper_id ~project:(fun snapshot content -> snapshot, content)
  |> Result.map_error (function
       | Reader.Unreadable detail | Undecodable detail -> detail)
;;

let read_for_keepers_dir ~keepers_dir ~keeper_id =
  read_with_content ~keepers_dir ~keeper_id
  |> Result.map (Option.map (fun (snapshot, _) -> Reader.ordinary_projection snapshot))
;;

let read_personal_facts ~keepers_dir ~keeper_id ~scope =
  read_with_content ~keepers_dir ~keeper_id
  |> Result.map (function
    | None -> []
    | Some (snapshot, _) -> List.filter (Keeper_memory_os_types.in_personal_scope scope) snapshot.facts)
;;

type personal_inventory =
  { snapshot_revision : int
  ; personal_facts :
      (Keeper_memory_os_types.fact * Keeper_memory_os_types.personal_observation) list
  }

let personal_row (fact : Keeper_memory_os_types.fact) =
  match fact.basis with
  | Observed (Personal observation) -> Some (fact, observation)
  | Observed (Transcript | Board _) | Derived _ -> None
;;

let read_personal_inventory ~keepers_dir ~keeper_id =
  read_with_content ~keepers_dir ~keeper_id
  |> Result.map
       (Option.map (fun (snapshot, _) ->
          { snapshot_revision = snapshot.revision
          ; personal_facts = List.filter_map personal_row snapshot.facts
          }))
;;

let read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id =
  read_with_content ~keepers_dir ~keeper_id
  |> Result.map
       (Option.map (fun (snapshot, content) ->
          Reader.ordinary_projection snapshot,
          fun () -> Agent_core.Checkpoint_objects.digest_of_bytes content))
;;

let read_with_snapshot_sha256 ~keepers_dir ~keeper_id =
  read_with_deferred_snapshot_digest ~keepers_dir ~keeper_id
  |> Result.map
       (Option.map (fun (snapshot, digest) ->
          snapshot, (digest () : Agent_core.Checkpoint_objects.digest :> string)))
;;

let keeper_id_of_filename filename = Filename.chop_suffix_opt ~suffix filename

let list_present_keeper_ids ~keepers_dir ~suffix =
  if not (Fs_compat.is_directory keepers_dir)
  then []
  else
    Sys.readdir keepers_dir
    |> Array.to_list
    |> List.filter_map (Filename.chop_suffix_opt ~suffix)
    |> List.sort String.compare
;;

let list_keeper_ids_with_suffix ~keepers_dir ~suffix =
  try
    let stat = Unix.stat keepers_dir in
    if stat.Unix.st_kind <> Unix.S_DIR
    then Error (keepers_dir ^ ": not a directory")
    else
      Sys.readdir keepers_dir
      |> Array.to_list
      |> List.filter_map (Filename.chop_suffix_opt ~suffix)
      |> List.sort_uniq String.compare
      |> fun ids -> Ok ids
  with
  | Unix.Unix_error (Unix.ENOENT, _, _) ->
    (* A trailing slash would make lstat follow the directory link. *)
    let entry = Filename.dirname (Filename.concat keepers_dir "snapshot") in
    let* check = Snapshot_file.confirm_absence entry in
    (match check with
     | Snapshot_file.Absent -> Ok []
     | Appeared_regular -> Error (keepers_dir ^ ": directory entry changed"))
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | (Unix.Unix_error _ | Sys_error _) as exn ->
    Error (keepers_dir ^ ": " ^ Printexc.to_string exn)
;;

let rejected_marker = ".rejected-"

let is_digits text =
  text <> "" && String.for_all (function '0' .. '9' -> true | _ -> false) text
;;

let rejected_base name =
  let marker = String.length rejected_marker in
  let rec find from =
    if from + marker > String.length name
    then None
    else if String.sub name from marker = rejected_marker
    then (
      let rest =
        String.sub name (from + marker) (String.length name - from - marker)
      in
      let stamped =
        match String.index_opt rest '-' with
        | None -> is_digits rest
        | Some dash ->
          is_digits (String.sub rest 0 dash)
          && is_digits
               (String.sub rest (dash + 1) (String.length rest - dash - 1))
      in
      if stamped && from > 0
      then Some (String.sub name 0 from)
      else find (from + 1))
    else find (from + 1)
  in
  find 0
;;

let unused_rejected_path ~snapshot_path ~now =
  let base = Printf.sprintf "%s%s%.0f" snapshot_path rejected_marker now in
  if not (Fs_compat.file_exists base)
  then base
  else (
    let rec next attempt =
      let candidate = Printf.sprintf "%s-%d" base attempt in
      if Fs_compat.file_exists candidate then next (attempt + 1) else candidate
    in
    next 2)
;;

let quarantine_regular_path path =
  try
    match (Unix.lstat path).Unix.st_kind with
    | Unix.S_REG -> Ok ()
    | Unix.S_LNK -> Error (path ^ ": snapshot symlink requires manual reconciliation")
    | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
      Error (path ^ ": snapshot is not a regular file")
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | (Unix.Unix_error _ | Sys_error _) as exn ->
    Error (path ^ ": " ^ Printexc.to_string exn)
;;

type boot_observation =
  | Boot_absent
  | Boot_readable
  | Boot_undecodable of
      { rejection : string
      ; snapshot_sha256 : string
      }
  | Boot_unreadable of { detail : string }

let inspect_for_boot ~keepers_dir ~keeper_id =
  let path = path_for_keepers_dir ~keepers_dir ~keeper_id in
  let observed =
    let* content = Snapshot_file.preflight path in
    match content with
    | None -> Ok Boot_absent
    | Some content ->
      (match parse path content with
       | Ok _ -> Ok Boot_readable
       | Error rejection ->
         let+ () = quarantine_regular_path path in
         Boot_undecodable { rejection; snapshot_sha256 = Agent_core_sha256.hex content })
  in
  match observed with
  | Ok observation -> observation
  | Error detail -> Boot_unreadable { detail }
;;

let move_aside_for_keepers_dir
      ?clock
      ~keepers_dir
      ~turns_dir
      ~keeper_id
      ~now
      ~by
      ~rejection
      ~expected_snapshot_sha256
      ()
  =
  let snapshot_path = path_for_keepers_dir ~keepers_dir ~keeper_id in
  File_lock_eio.with_lock ?clock snapshot_path (fun () ->
    let* () = quarantine_regular_path snapshot_path in
    let* content = Snapshot_file.preflight snapshot_path in
    let* content =
      Option.to_result ~none:"snapshot disappeared before quarantine" content
    in
    let* () =
      if String.equal (Agent_core_sha256.hex content) expected_snapshot_sha256
      then Ok ()
      else Error "snapshot changed before quarantine"
    in
    let* () =
      match parse snapshot_path content with
      | Ok _ -> Error "snapshot is readable; quarantine refused"
      | Error actual when String.equal actual rejection -> Ok ()
      | Error _ -> Error "snapshot decoder rejection changed before quarantine"
    in
    let* () = quarantine_regular_path snapshot_path in
    let rejected_path = unused_rejected_path ~snapshot_path ~now in
    match
      Librarian_store.quarantine
        ~memory_dir:keepers_dir
        ~turns_dir
        ~keeper_id
        ~at:now
        ~by
        ~rejected_path
    with
    | Ok after -> Ok (rejected_path, after)
    | Error detail ->
      Error
        (Printf.sprintf
           "moving the current Memory OS file aside did not finish path=%s rejected_path=%s: %s (rejected: %s)"
           snapshot_path
           rejected_path
           detail
           rejection))
;;

module For_testing = struct
  let decode_snapshot text = parse "captured snapshot" text
end
