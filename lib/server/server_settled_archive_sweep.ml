module Store = Lane_addon_store
module Owner = Lane_addon_tool_request_owner
module Progress = Lane_addon_request_progress
module Consumer = Server_tool_request_consumer
module Names = Set.Make (String)
open Result.Syntax

type report =
  { live_records : int
  ; named_ids : int
  ; kept_records : int
  ; removed_records : int
  ; removed_record_bytes : int64
  ; removed_bodies : int
  ; removed_body_bytes : int64
  }

type error =
  | Sweep_refused of string
  | Removal_stopped of
      { removed_records : int
      ; removed_bodies : int
      ; detail : string
      }

let error_to_string = function
  | Sweep_refused detail -> "settled archive sweep deleted nothing: " ^ detail
  | Removal_stopped { removed_records; removed_bodies; detail } ->
    Printf.sprintf
      "settled archive sweep stopped after deleting %d records and %d bodies: %s"
      removed_records removed_bodies detail

let progress_ids progress =
  List.concat_map
    (function
      | Progress.Preparation_intended { request_id; _ }
      | Progress.Replacement_intended { request_id; _ } -> [ request_id ]
      | Progress.Successor_intended { request_id; _ } -> [ request_id ]
      | Progress.Preparation_observed request_id
      | Progress.Replacement_observed request_id
      | Progress.Successor_observed request_id -> [ request_id ]
      (* An approval ID names the approval queue, not another original. *)
      | Progress.Transport_observed _ | Progress.Approval_intended _ | Progress.Approval_wait_retained _
      | Progress.Dispatch_intended | Progress.Admission_declined _
      | Progress.Execution_observed _ | Progress.Judgment_retained _
      | Progress.Commit_intended _ | Progress.Commit_uncertain _
      | Progress.Commit_retry_observed _ | Progress.Commit_observed _
      | Progress.Commit_conflicted _ | Progress.Refused _ | Progress.Refusal_settled _
      | Progress.Observer _ -> [])
    (Progress.events progress)

(* Parser errors can carry snippets of private records or bodies, so a
   refusal names only the class of failure. *)
let refuse detail _ = Sweep_refused detail

let live_names ~store =
  let* records =
    Store.fold_startup_tool_request_owners store ~init:[]
      ~f:(fun records ~directory_name ~file_name json ->
        let* record = Owner.decode_published ~directory_name ~file_name json in
        Ok (record :: records))
    |> Result.map_error (refuse "a live record could not be read")
  in
  let* names =
    List.fold_left
      (fun names record ->
        let* names = names in
        (* Every active or retired consumer's originals name only the request
           IDs of their progress events; unknown scopes still refuse the pass
           fail-closed. The body is decoded by the consumer and the install
           preflight, not here. *)
        let* (_ : Consumer.scope_classification) =
          Option.to_result ~none:(Sweep_refused "a live record is in a scope no owner claims")
            (Consumer.classify_scope (Owner.Record.scope record))
        in
        Ok
          (List.fold_left
             (fun names id -> Names.add id names)
             names
             (progress_ids (Owner.Record.progress record))))
      (Ok Names.empty) records
  in
  Ok (List.length records, names)

(* One archive file the pass decided to delete. *)
type doomed = { path : string; size : int64 }

type plan = { kept : int; records : doomed list; bodies : doomed list }

let sorted_entries path = Sys.readdir path |> Array.to_list |> List.sort String.compare

let is_directory path = (Unix.lstat path).Unix.st_kind = Unix.S_DIR

(* <archive>/<scope digest>/<date>/{records,bodies}/<name>.json. A staging
   file a settle left is skipped; any other shape refuses the pass. *)
let plan_archive ~root ~named_files =
  let archive = Filename.concat root Store.tool_request_archive_directory in
  let directory path =
    if is_directory path then Ok (sorted_entries path)
    else Error (Sweep_refused "an archive entry is not a directory")
  in
  let files path ~init ~f =
    let* names = directory path in
    List.fold_left
      (fun acc name ->
        let* acc = acc in
        if Fs_compat.is_atomic_orphan_name name then Ok acc
        else
          let file = Filename.concat path name in
          let stat = Unix.lstat file in
          if stat.Unix.st_kind = Unix.S_REG && Filename.check_suffix name ".json" then
            Ok (f acc name { path = file; size = Int64.of_int stat.Unix.st_size })
          else Error (Sweep_refused "an archive file is not a JSON record or body"))
      (Ok init) names
  in
  let day path plan =
    let* kinds = directory path in
    List.fold_left
      (fun plan kind ->
        let* plan = plan in
        let path = Filename.concat path kind in
        match kind with
        | "records" ->
          files path ~init:plan ~f:(fun plan name doomed ->
            if Names.mem name named_files then { plan with kept = plan.kept + 1 }
            else { plan with records = doomed :: plan.records })
        | "bodies" ->
          files path ~init:plan ~f:(fun plan _ doomed -> { plan with bodies = doomed :: plan.bodies })
        | _ -> Error (Sweep_refused "an archive day holds an unknown directory"))
      (Ok plan) kinds
  in
  let empty = { kept = 0; records = []; bodies = [] } in
  match Unix.lstat archive with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok empty
  | _ ->
    let* scopes = directory archive in
    List.fold_left
      (fun plan scope ->
        let* plan = plan in
        let path = Filename.concat archive scope in
        let* days = directory path in
        List.fold_left
          (fun plan date ->
            let* plan = plan in
            day (Filename.concat path date) plan)
          (Ok plan) days)
      (Ok empty) scopes

(* Deletes in order and stops at the first failure with how many it deleted. *)
let remove doomed =
  List.fold_left
    (fun acc { path; size } ->
      let* count, bytes = acc in
      match Unix.unlink path with
      | () -> Ok (count + 1, Int64.add bytes size)
      | exception Unix.Unix_error (error, _, _) -> Error (count, Unix.error_message error))
    (Ok (0, 0L)) doomed

(* Best-effort empty directory cleanup after files have been unlinked.
   Only removes empty directories via [Unix.rmdir] without following symlinks;
   non-empty or concurrently modified directories are left intact. *)
let try_rmdir path =
  match Unix.lstat path with
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
    (try Unix.rmdir path with Unix.Unix_error _ -> ())
  | _ -> ()
  | exception Unix.Unix_error _ -> ()
;;

let prune_empty_directories ~root =
  let list_dirs path =
    match Unix.lstat path with
    | stat when stat.Unix.st_kind = Unix.S_DIR ->
      (try sorted_entries path with Unix.Unix_error _ | Sys_error _ -> [])
    | _ -> []
    | exception Unix.Unix_error _ -> []
  in
  let archive = Filename.concat root Store.tool_request_archive_directory in
  List.iter
    (fun scope_dir ->
       let scope_path = Filename.concat archive scope_dir in
       List.iter
         (fun date_dir ->
            let date_path = Filename.concat scope_path date_dir in
            try_rmdir (Filename.concat date_path "bodies");
            try_rmdir (Filename.concat date_path "records");
            try_rmdir date_path)
         (list_dirs scope_path);
       try_rmdir scope_path)
    (list_dirs archive);
  let owners = Filename.concat root Store.tool_request_owners_directory in
  List.iter
    (fun scope_dir -> try_rmdir (Filename.concat owners scope_dir))
    (list_dirs owners)
;;

let run ~store =
  let* live_records, names = live_names ~store in
  let named_files = Names.map (fun id -> Agent_core_sha256.hex id ^ ".json") names in
  let root = Store.root store in
  let* plan =
    try plan_archive ~root ~named_files with
    | Unix.Unix_error (error, operation, _) ->
      Error (Sweep_refused (operation ^ ": " ^ Unix.error_message error))
    | Sys_error _ -> Error (Sweep_refused "an archive directory could not be listed")
  in
  let* removed_bodies, removed_body_bytes =
    remove plan.bodies
    |> Result.map_error (fun (removed_bodies, detail) ->
      Removal_stopped { removed_records = 0; removed_bodies; detail })
  in
  let* removed_records, removed_record_bytes =
    remove plan.records
    |> Result.map_error (fun (removed_records, detail) ->
      Removal_stopped { removed_records; removed_bodies; detail })
  in
  prune_empty_directories ~root;
  Ok
    { live_records
    ; named_ids = Names.cardinal names
    ; kept_records = plan.kept
    ; removed_records
    ; removed_record_bytes
    ; removed_bodies
    ; removed_body_bytes
    }

let run_at_startup ~base_path =
  let runtime_root = Common.masc_dir_from_base_path ~base_path in
  match Unix.lstat runtime_root with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
    Ok
      { live_records = 0
      ; named_ids = 0
      ; kept_records = 0
      ; removed_records = 0
      ; removed_record_bytes = 0L
      ; removed_bodies = 0
      ; removed_body_bytes = 0L
      }
  | exception Unix.Unix_error (error, operation, _) ->
    Error (Sweep_refused (operation ^ ": " ^ Unix.error_message error))
  | stat when stat.Unix.st_kind = Unix.S_DIR ->
    run ~store:(Store.create ~root:(Store.directory ~masc_dir:runtime_root))
  | _ -> Error (Sweep_refused "workspace runtime root is not a directory")
