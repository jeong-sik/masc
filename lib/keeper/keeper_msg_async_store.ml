open Result.Syntax
open Keeper_msg_async_types
open Keeper_msg_async_locks
module Record = Keeper_msg_async_record

let requests_dirname = "keeper_msg_requests"

let request_dir ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) requests_dirname
;;

let active_request_dir ~base_path = Filename.concat (request_dir ~base_path) "active"
let terminal_request_dir ~base_path = Filename.concat (request_dir ~base_path) "terminal"
let atomic_staging_dir ~base_path =
  Filename.concat (request_dir ~base_path) ".atomic-staging"
;;

let canonical_base_path base_path =
  let normalized = Workspace_utils_backend_setup.normalize_base_path base_path in
  if String.equal normalized ""
  then Error (Invalid_base_path { reason = "base_path is empty" })
  else
    try Ok (Fs_compat.realpath normalized) with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
      Error
        (Invalid_base_path
           { reason =
               Printf.sprintf
                 "cannot canonicalize base_path: %s"
                 (Printexc.to_string exn)
           })
;;

let validate_caller caller =
  let trimmed = String.trim caller in
  if String.equal trimmed "" || not (String.equal caller trimmed)
  then Error Invalid_caller
  else Ok caller
;;

let resolve_access_identity ~base_path ~caller =
  let* base_path = canonical_base_path base_path in
  let* submitted_by = validate_caller caller in
  Ok (base_path, submitted_by)
;;

let max_request_id_len = 128

let is_safe_request_id request_id =
  let len = String.length request_id in
  if len = 0
  then false
  else if request_id = "." || request_id = ".."
  then false
  else if len > max_request_id_len
  then false
  else (
    let rec loop i =
      if i = len
      then true
      else (
        match request_id.[i] with
        | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' | '.' -> loop (i + 1)
        | _ -> false)
    in
    loop 0)
;;

let record_path directory ~request_id = Filename.concat directory (request_id ^ ".json")

let safe_record_path directory ~request_id =
  if is_safe_request_id request_id then Some (record_path directory ~request_id) else None
;;

let active_record_path ~base_path ~request_id =
  safe_record_path (active_request_dir ~base_path) ~request_id
;;

let terminal_record_path ~base_path ~request_id =
  safe_record_path (terminal_request_dir ~base_path) ~request_id
;;

(* A record is written again when its command starts, and removed when its run
   is settled. A read that meets one of the two is taken again. *)
let read_record_file ~base_path path =
  let read () = Fs_compat.load_owned_regular_file ~ownership_root:base_path path in
  match read () with
  | Error { Fs_compat.failure = Fs_compat.Filesystem_identity_changed _; close_failure = _ } ->
    read ()
  | ( Ok _
    | Error
        { failure =
            ( Fs_compat.Ownership_boundary_rejected _
            | Fs_compat.Path_is_not_regular_file _
            | Fs_compat.Owned_path_owner_mismatch _
            | Fs_compat.Owned_path_writable_by_others _
            | Fs_compat.Owned_file_operation_failed _ )
        ; close_failure = _
        } ) as result -> result
;;

let load_record_file ~of_json ~directory ~base_path ~request_id =
  let* path =
    safe_record_path directory ~request_id
    |> Option.to_result ~none:"the request id cannot be the name of a record"
  in
  let loaded =
    match read_record_file ~base_path path with
    | Ok None -> Ok None
    | Error error -> Error (Fs_compat.owned_regular_file_read_error_to_string error)
    | Ok (Some content) ->
      (match Yojson.Safe.from_string content with
       | exception Yojson.Json_error detail -> Error detail
       | json -> of_json ~base_path ~request_id json |> Result.map Option.some)
  in
  Result.iter_error
    (fun reason ->
       Log.Keeper.warn
         "keeper_msg_async: load failed request_id=%s path=%s error=%s"
         request_id
         path
         reason)
    loaded;
  loaded
;;

let load_opened ~base_path ~request_id =
  load_record_file
    ~of_json:Record.opened_of_json
    ~directory:(active_request_dir ~base_path)
    ~base_path
    ~request_id
;;

let load_ended ~base_path ~request_id =
  load_record_file
    ~of_json:Record.ended_of_json
    ~directory:(terminal_request_dir ~base_path)
    ~base_path
    ~request_id
;;

(* The end record is saved before the open one is removed. In this order a
   reader that finds no open record finds the end of a run that had one. *)
let load_request ~base_path ~request_id =
  let* opened = load_opened ~base_path ~request_id in
  match opened with
  | Some opened -> Ok (Some (Open opened))
  | None ->
    load_ended ~base_path ~request_id
    |> Result.map (Option.map (fun ended -> Closed ended))
;;

let load_record ~base_path ~request_id : load_result =
  match canonical_base_path base_path with
  | Error rejection -> Rejected rejection
  | Ok base_path ->
    (match load_request ~base_path ~request_id with
     | Ok (Some request) -> Found request
     | Ok None -> Absent
     | Error reason -> Unreadable reason)
;;

let note_failure ~operation (record : _ record) detail =
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string FsFailures)
    ~labels:[ "subsystem", "keeper_msg_async"; "operation", operation ]
    ();
  Log.Keeper.error
    ~keeper_name:(Keeper_id.Keeper_name.to_string record.keeper_name)
    "keeper_msg_async: %s failed request_id=%s path_identity=%s error=%s"
    operation
    record.request_id
    record.base_path
    detail
;;

let open_runs_changed (record : opened record) =
  Keeper_msg_async_broadcast.requests_changed
    ~keeper_name:(Keeper_id.Keeper_name.to_string record.keeper_name)
;;

let in_persistence_lane ?wait_budget (record : _ record) f =
  with_keeper_persistence_lock
    ?wait_budget
    ~base_path:record.base_path
    ~keeper_name:record.keeper_name
    f
;;

let save_record ~ops ~operation ~directory (record : _ record) json =
  let saved =
    ops.save_json_durable
      ~ownership_root:record.base_path
      ~temp_dir:(atomic_staging_dir ~base_path:record.base_path)
      (record_path directory ~request_id:record.request_id)
      json
  in
  Result.iter_error
    (fun error ->
       note_failure
         ~operation
         record
         (Printf.sprintf
            "published=%b %s"
            error.Keeper_fs.renamed
            (Keeper_fs.durable_write_error_to_string error)))
    saved;
  saved
;;

let save_opened ~ops ?wait_budget (record : opened record) =
  in_persistence_lane ?wait_budget record (fun () ->
    let saved =
      save_record
        ~ops
        ~operation:"save_open_record"
        ~directory:(active_request_dir ~base_path:record.base_path)
        record
        (Record.opened_to_json record)
    in
    (* A write whose rename may have landed can be read, so it is announced as
       a write that landed. *)
    (match saved with
     | Ok () | Error { Keeper_fs.renamed = true; _ } -> open_runs_changed record
     | Error { Keeper_fs.renamed = false; _ } -> ());
    Result.map_error Keeper_fs.durable_write_error_to_string saved)
;;

let save_ended ~ops (record : ended record) =
  in_persistence_lane record (fun () ->
    save_record
      ~ops
      ~operation:"save_end_record"
      ~directory:(terminal_request_dir ~base_path:record.base_path)
      record
      (Record.ended_to_json record)
    |> Result.map_error Keeper_fs.durable_write_error_to_string)
;;

(* A removal that a power loss can take back is a removal: the open record that
   comes back is settled with the end that was saved before it. *)
let remove_opened ~ops ?wait_budget (record : opened record) =
  in_persistence_lane ?wait_budget record (fun () ->
    let removed =
      ops.remove_file_durable
        ~ownership_root:record.base_path
        (record_path
           (active_request_dir ~base_path:record.base_path)
           ~request_id:record.request_id)
    in
    Result.iter_error
      (fun error ->
         note_failure
           ~operation:"remove_open_record"
           record
           (Printf.sprintf
              "removed=%b %s"
              error.Keeper_fs.removed
              (Keeper_fs.durable_remove_error_to_string error)))
      removed;
    match removed with
    | Ok () | Error { Keeper_fs.removed = true; _ } ->
      open_runs_changed record;
      Ok ()
    | Error ({ Keeper_fs.removed = false; _ } as error) ->
      Error (Keeper_fs.durable_remove_error_to_string error))
;;

let request_id_of_record_filename name =
  let suffix = ".json" in
  if String.ends_with ~suffix name
  then Some (String.sub name 0 (String.length name - String.length suffix))
  else None
;;

let read_active_inventory_record ~base_path ~dir name =
  let path = Filename.concat dir name in
  let record_error ?request_id kind =
    Error ({ path; request_id; kind } : active_inventory_record_error)
  in
  match request_id_of_record_filename name with
  | None -> record_error Invalid_record_name
  | Some request_id when not (is_safe_request_id request_id) ->
    record_error ~request_id Invalid_record_name
  | Some request_id ->
    (match Unix.lstat path with
     | { Unix.st_kind = Unix.S_REG; _ } ->
       (match load_opened ~base_path ~request_id with
        | Ok (Some opened) -> Ok opened
        | Ok None -> record_error ~request_id Record_missing
        | Error reason -> record_error ~request_id (Record_unreadable reason))
     | { Unix.st_kind =
           (Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK) as st_kind)
       ; _
       } -> record_error ~request_id (Record_not_regular st_kind)
     | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
       record_error ~request_id Record_missing
     | exception Unix.Unix_error (error, _, _) ->
       record_error
         ~request_id
         (Record_inspection_failed { reason = Unix.error_message error }))
;;

let compare_active_inventory_entry (left : _ record) (right : _ record) =
  let by_submitted_at = Float.compare left.submitted_at right.submitted_at in
  if by_submitted_at <> 0
  then by_submitted_at
  else String.compare left.request_id right.request_id
;;

let compare_active_inventory_record_error
    (left : active_inventory_record_error)
    (right : active_inventory_record_error) =
  let by_path = String.compare left.path right.path in
  if by_path <> 0
  then by_path
  else Option.compare String.compare left.request_id right.request_id
;;

let read_durable_active_inventory ~base_path =
  match canonical_base_path base_path with
  | Error rejection -> Error (Inventory_access_rejected rejection)
  | Ok base_path ->
    let dir = active_request_dir ~base_path in
    (match Fs_compat.inspect_owned_directory_chain ~ownership_root:base_path dir with
     | Error rejection -> Error (Inventory_directory_rejected rejection)
     | Ok Fs_compat.Owned_directory_missing ->
       Ok { entries = []; record_errors = [] }
     | Ok (Fs_compat.Owned_directory _) ->
       (try
          let entries, record_errors =
            Fs_compat.read_dir dir
            |> List.fold_left
                 (fun (entries, record_errors) name ->
                    match read_active_inventory_record ~base_path ~dir name with
                    | Ok entry -> entry :: entries, record_errors
                    | Error error -> entries, error :: record_errors)
                 ([], [])
          in
          Ok
            { entries = List.sort compare_active_inventory_entry entries
            ; record_errors =
                List.sort compare_active_inventory_record_error record_errors
            }
        with
        | Eio.Cancel.Cancelled _ as exn -> raise exn
        | exn ->
          Error
            (Inventory_directory_read_failed
               { path = dir; reason = Printexc.to_string exn })))
;;
