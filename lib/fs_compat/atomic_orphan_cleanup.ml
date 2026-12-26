(* See [atomic_orphan_cleanup.mli] for the ownership contract. *)

open Result.Syntax

type atomic_orphan_cleanup_operation =
  | Inspect_cleanup_root
  | Read_cleanup_directory
  | Inspect_orphan
  | Create_recovery_directory
  | Sync_recovery_parent
  | Link_preserved_orphan
  | Verify_preserved_orphan
  | Sync_preserved_orphan
  | Sync_recovery_directory
  | Delete_empty_orphan
  | Delete_preserved_source
  | Sync_source_directory
  | Close_cleanup_descriptor

type atomic_orphan_cleanup_cause =
  | Unix_failure of Unix.error * string * string
  | Sys_failure of string
  | Unexpected_file_kind of Unix.file_kind
  | Outside_ownership_root of { ownership_root : string }
  | Identity_changed
  | Other_failure of exn

type atomic_orphan_cleanup_failure =
  { operation : atomic_orphan_cleanup_operation
  ; path : string
  ; cause : atomic_orphan_cleanup_cause
  }

type atomic_orphan_cleanup_report =
  { inspected : int
  ; deleted : int
  ; preserved : int
  ; failures : atomic_orphan_cleanup_failure list
  }

let atomic_orphan_cleanup_operation_to_string = function
  | Inspect_cleanup_root -> "inspect_cleanup_root"
  | Read_cleanup_directory -> "read_cleanup_directory"
  | Inspect_orphan -> "inspect_orphan"
  | Create_recovery_directory -> "create_recovery_directory"
  | Sync_recovery_parent -> "sync_recovery_parent"
  | Link_preserved_orphan -> "link_preserved_orphan"
  | Verify_preserved_orphan -> "verify_preserved_orphan"
  | Sync_preserved_orphan -> "sync_preserved_orphan"
  | Sync_recovery_directory -> "sync_recovery_directory"
  | Delete_empty_orphan -> "delete_empty_orphan"
  | Delete_preserved_source -> "delete_preserved_source"
  | Sync_source_directory -> "sync_source_directory"
  | Close_cleanup_descriptor -> "close_cleanup_descriptor"
;;

let atomic_orphan_cleanup_cause_to_string = function
  | Unix_failure (error, fn, arg) ->
    Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error)
  | Sys_failure detail -> detail
  | Unexpected_file_kind kind ->
    Printf.sprintf
      "unexpected file kind: %s"
      (Owned_directory_chain.file_kind_to_string kind)
  | Outside_ownership_root { ownership_root } ->
    Printf.sprintf "path is outside ownership root: %s" ownership_root
  | Identity_changed -> "filesystem identity changed during cleanup"
  | Other_failure exn -> Printexc.to_string exn
;;

let atomic_orphan_cleanup_failure_to_string failure =
  Printf.sprintf
    "operation=%s path=%s reason=%s"
    (atomic_orphan_cleanup_operation_to_string failure.operation)
    failure.path
    (atomic_orphan_cleanup_cause_to_string failure.cause)
;;

let cleanup_cause_of_exn = function
  | Unix.Unix_error (error, fn, arg) -> Unix_failure (error, fn, arg)
  | Sys_error detail -> Sys_failure detail
  | exn -> Other_failure exn
;;

let same_inode left right =
  left.Unix.st_dev = right.Unix.st_dev && left.Unix.st_ino = right.Unix.st_ino
;;

(* ------------------------------------------------------------------ *)
(* Steps: a few [Unix] calls each, which stop at the first that fails *)

let fail operation path cause = Error { operation; path; cause }

let failed_call operation path = function
  | Eio.Cancel.Cancelled _ as cancellation -> raise cancellation
  | exn -> fail operation path (cleanup_cause_of_exn exn)
;;

let attempt operation path call =
  match call () with
  | result -> Ok result
  | exception exn -> failed_call operation path exn
;;

(* An entry as this sweep saw it. [Unix] has no calls relative to a directory
   descriptor, so what is at [path] is compared with [stat] before each
   change. *)
type seen =
  { path : string
  ; stat : Unix.stats
  }

let look operation path =
  match Unix.lstat path with
  | stat -> Ok (Some { path; stat })
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception exn -> failed_call operation path exn
;;

let is_same seen now =
  seen.stat.Unix.st_kind = now.Unix.st_kind && same_inode seen.stat now
;;

let unchanged operation seen =
  let* now = look operation seen.path in
  match now with
  | Some now when is_same seen now.stat -> Ok ()
  | Some now when now.stat.Unix.st_kind <> seen.stat.Unix.st_kind ->
    fail operation seen.path (Unexpected_file_kind now.stat.Unix.st_kind)
  | Some _ | None -> fail operation seen.path Identity_changed
;;

let open_to_read operation path =
  attempt operation path (fun () ->
    Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC; Unix.O_NONBLOCK ] 0)
;;

let close path fd = attempt Close_cleanup_descriptor path (fun () -> Unix.close fd)

let sync operation seen =
  let* fd = open_to_read operation seen.path in
  let synced =
    let* opened = attempt operation seen.path (fun () -> Unix.fstat fd) in
    if is_same seen opened
    then attempt operation seen.path (fun () -> Unix.fsync fd)
    else fail operation seen.path Identity_changed
  in
  let closed = close seen.path fd in
  let* () = synced in
  closed
;;

(* ------------------------------------------------------------------ *)
(* The directory that keeps what is not empty *)

let owned_directory operation ~ownership_root path =
  match Owned_directory_chain.inspect ~ownership_root path with
  | Ok Owned_directory_chain.Owned_directory_missing -> Ok None
  | Ok (Owned_directory_chain.Owned_directory stat) -> Ok (Some { path; stat })
  | Error (Owned_directory_chain.Owned_path_outside_root _) ->
    fail operation path (Outside_ownership_root { ownership_root })
  | Error (Owned_directory_chain.Owned_path_non_directory { path; kind }) ->
    fail operation path (Unexpected_file_kind kind)
  | exception exn -> failed_call operation path exn
;;

let child_directory ~parent name =
  let path = Filename.concat parent.path name in
  let existing () =
    let* found = look Create_recovery_directory path in
    match found with
    | Some { stat; path = _ } when stat.Unix.st_kind <> Unix.S_DIR ->
      fail Create_recovery_directory path (Unexpected_file_kind stat.Unix.st_kind)
    | (Some _ | None) as directory -> Ok directory
  in
  let* before = existing () in
  match before with
  | Some directory -> Ok directory
  | None ->
    let* () =
      match Unix.mkdir path 0o700 with
      | () -> sync Sync_recovery_parent parent
      | exception Unix.Unix_error (Unix.EEXIST, _, _) -> Ok ()
      | exception exn -> failed_call Create_recovery_directory path exn
    in
    let* made = existing () in
    (match made with
     | Some directory -> Ok directory
     | None -> fail Create_recovery_directory path Identity_changed)
;;

(* The given parent is made when it is missing, but not the directories above
   it. *)
let given_recovery_parent ~ownership_root path =
  let* found = owned_directory Create_recovery_directory ~ownership_root path in
  match found with
  | Some parent -> Ok parent
  | None ->
    let above = Filename.dirname path in
    let* found = owned_directory Create_recovery_directory ~ownership_root above in
    (match found with
     | Some parent -> child_directory ~parent (Filename.basename path)
     | None ->
       fail Create_recovery_directory above (Unix_failure (Unix.ENOENT, "lstat", above)))
;;

(* ------------------------------------------------------------------ *)
(* One orphan *)

type change =
  | Left_alone
  | Deleted
  | Preserved

type handled =
  { change : change
  ; failed : atomic_orphan_cleanup_failure list
  }

let left_when_failed = function
  | Ok handled -> handled
  | Error failure -> { change = Left_alone; failed = [ failure ] }
;;

let remove operation ~directory orphan change =
  let* () = unchanged operation orphan in
  let* () = unchanged operation directory in
  let+ () = attempt operation orphan.path (fun () -> Unix.unlink orphan.path) in
  match sync Sync_source_directory directory with
  | Ok () -> { change; failed = [] }
  | Error failure -> { change; failed = [ failure ] }
;;

let copy_buffer_bytes = 65536

let copy_to_new_file ~source_fd path =
  let fd =
    Unix.openfile path [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ] 0o600
  in
  let buffer = Bytes.create copy_buffer_bytes in
  let rec copy () =
    match Unix.read source_fd buffer 0 copy_buffer_bytes with
    | 0 -> ()
    | length ->
      ignore (Unix.write fd buffer 0 length : int);
      copy ()
  in
  let close_quietly () = try Unix.close fd with Unix.Unix_error _ -> () in
  match
    ignore (Unix.lseek source_fd 0 Unix.SEEK_SET : int);
    copy ();
    Unix.fsync fd;
    Unix.fstat fd
  with
  | stat ->
    close_quietly ();
    { path; stat }
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    close_quietly ();
    (try Unix.unlink path with Unix.Unix_error _ -> ());
    Printexc.raise_with_backtrace exn backtrace
;;

(* A second name for the orphan, or a copy when [destination] is on another
   filesystem. A name that another file has is passed over, and the name that
   an interrupted sweep gave the same orphan is used again. *)
let name_in ~destination ~directory ~source_fd orphan name =
  let rec try_name collision =
    let path =
      Filename.concat destination.path
        (if collision = 0 then name else Printf.sprintf "%s.%d" name collision)
    in
    let* () = unchanged Verify_preserved_orphan orphan in
    let* () = unchanged Verify_preserved_orphan directory in
    let* () = unchanged Verify_preserved_orphan destination in
    match Unix.link ~follow:false orphan.path path with
    | () -> Ok { path; stat = orphan.stat }
    | exception Unix.Unix_error (Unix.EEXIST, _, _) ->
      let* holder = look Verify_preserved_orphan path in
      (match holder with
       | Some holder when is_same orphan holder.stat -> Ok holder
       | Some _ | None -> try_name (collision + 1))
    | exception Unix.Unix_error (Unix.EXDEV, _, _) ->
      (match copy_to_new_file ~source_fd path with
       | copy when copy.stat.Unix.st_size = orphan.stat.Unix.st_size -> Ok copy
       | _ -> fail Verify_preserved_orphan path Identity_changed
       | exception Unix.Unix_error (Unix.EEXIST, _, _) -> try_name (collision + 1)
       | exception exn -> failed_call Link_preserved_orphan path exn)
    | exception exn -> failed_call Link_preserved_orphan path exn
  in
  try_name 0
;;

let preserve ~recovery_directory ~directory ~source_fd orphan name =
  let* destination = recovery_directory () in
  let* kept = name_in ~destination ~directory ~source_fd orphan name in
  let* () = unchanged Verify_preserved_orphan kept in
  let* () = sync Sync_preserved_orphan kept in
  let* () = sync Sync_recovery_directory destination in
  remove Delete_preserved_source ~directory orphan Preserved
;;

(* A live writer holds [flock(2)] on its file from before it is published until
   it is renamed or removed. With the lock taken here there is no writer left,
   so the size that decides is read after it. *)
let clean_opened ~unlink_private_jsonl_stages ~recovery_directory ~directory ~fd found name =
  let path = found.path in
  let* writer_is_gone =
    attempt Inspect_orphan path (fun () -> Stage_flock.try_lock_exclusive_fd fd)
  in
  if not writer_is_gone
  then Ok { change = Left_alone; failed = [] }
  else
    let* stat = attempt Inspect_orphan path (fun () -> Unix.fstat fd) in
    let orphan = { path; stat } in
    if not (is_same found stat)
    then fail Inspect_orphan path Identity_changed
    else if stat.Unix.st_size = 0
            || (unlink_private_jsonl_stages
                && Atomic_temp_name.is_private_jsonl_stage_name name)
    then remove Delete_empty_orphan ~directory orphan Deleted
    else preserve ~recovery_directory ~directory ~source_fd:fd orphan name
;;

let clean_orphan ~unlink_private_jsonl_stages ~recovery_directory ~directory name =
  let path = Filename.concat directory.path name in
  left_when_failed
    (let* found = look Inspect_orphan path in
     match found with
     | None -> fail Inspect_orphan path Identity_changed
     | Some { stat; path = _ } when stat.Unix.st_kind <> Unix.S_REG ->
       fail Inspect_orphan path (Unexpected_file_kind stat.Unix.st_kind)
     | Some found ->
       let+ fd = open_to_read Inspect_orphan path in
       let handled =
         clean_opened ~unlink_private_jsonl_stages ~recovery_directory ~directory ~fd found name
         |> left_when_failed
       in
       (match close path fd with
        | Ok () -> handled
        | Error failure -> { handled with failed = handled.failed @ [ failure ] }))
;;

(* ------------------------------------------------------------------ *)
(* The sweep *)

let nothing_inspected = { inspected = 0; deleted = 0; preserved = 0; failures = [] }

(* [failures] is newest first until the sweep ends. *)
let count report { change; failed } =
  let report =
    { report with
      inspected = report.inspected + 1
    ; failures = List.rev_append failed report.failures
    }
  in
  match change with
  | Left_alone -> report
  | Deleted -> { report with deleted = report.deleted + 1 }
  | Preserved -> { report with preserved = report.preserved + 1 }
;;

let cleanup_atomic_orphans
      ?(unlink_private_jsonl_stages = false)
      ?recovery_parent
      ?recovery_ownership_root
      ~ownership_root
      ~base_path
      ()
  =
  let sweep directory names =
    let recovery_directory () =
      let* parent =
        match recovery_parent with
        | None -> Ok directory
        | Some path ->
          let ownership_root =
            Option.value recovery_ownership_root ~default:ownership_root
          in
          given_recovery_parent ~ownership_root path
      in
      let* recovered = child_directory ~parent ".recovered" in
      child_directory ~parent:recovered "root"
    in
    let is_orphan name =
      Atomic_temp_name.is_name name
      && not (Stage_flock.is_path_flocked (Filename.concat base_path name))
    in
    Array.fold_left
      (fun report name ->
         if is_orphan name
         then
           clean_orphan ~unlink_private_jsonl_stages ~recovery_directory ~directory name
           |> count report
         else report)
      nothing_inspected
      names
  in
  let swept =
    let* found = owned_directory Inspect_cleanup_root ~ownership_root base_path in
    match found with
    | None -> Ok nothing_inspected
    | Some directory ->
      let+ names =
        attempt Read_cleanup_directory base_path (fun () -> Sys.readdir base_path)
      in
      sweep directory names
  in
  match swept with
  | Ok report -> { report with failures = List.rev report.failures }
  | Error failure -> { nothing_inspected with failures = [ failure ] }
;;
