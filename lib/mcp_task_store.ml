type failure = {
  code : int;
  message : string;
}

type status =
  | Working
  | Completed of Yojson.Safe.t
  | Failed of failure

let status_wire_name = function
  | Working -> "working"
  | Completed _ -> "completed"
  | Failed _ -> "failed"

let is_terminal = function
  | Working -> false
  | Completed _ | Failed _ -> true

type owner = {
  workspace : string;
  agent_name : string;
}

let owner_equal a b =
  String.equal a.workspace b.workspace && String.equal a.agent_name b.agent_name

type record = {
  task_id : string;
  owner : owner;
  tool_name : string;
  status : status;
  status_message : string option;
  created_at : string;
  updated_at : string;
  poll_interval_ms : int;
}

type error =
  | Invalid_task_id of string
  | Not_found of string
  | Already_terminal of { task_id : string; status : status }
  | Storage_failed of string
  | Corrupt_record of { task_id : string; reason : string }

let error_to_string = function
  | Invalid_task_id id -> Printf.sprintf "invalid MCP task id %S" id
  | Not_found id -> Printf.sprintf "MCP task %s not found" id
  | Already_terminal { task_id; status } ->
    Printf.sprintf "MCP task %s already finished (%s)" task_id
      (status_wire_name status)
  | Storage_failed reason -> Printf.sprintf "MCP task store failed: %s" reason
  | Corrupt_record { task_id; reason } ->
    Printf.sprintf "MCP task %s record is unreadable: %s" task_id reason

let default_poll_interval_ms = 1000
let schema = "masc.mcp_task.v2"
let id_prefix = "mcptask-"
let id_hex_bytes = 16

let is_lower_hex c =
  match c with
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let validate_task_id id =
  let prefix_len = String.length id_prefix in
  let expected_len = prefix_len + (2 * id_hex_bytes) in
  if
    String.length id = expected_len
    && String.equal (String.sub id 0 prefix_len) id_prefix
    && String.for_all is_lower_hex
         (String.sub id prefix_len (expected_len - prefix_len))
  then Ok id
  else Error (Invalid_task_id id)

let dirname = Masc_entry.(name Mcp_tasks)

let store_dir ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname

let record_path ~base_path task_id =
  Filename.concat (store_dir ~base_path) (task_id ^ ".json")

let work_lock_path ~base_path task_id =
  Filename.concat (store_dir ~base_path) (task_id ^ ".lock")

(* --- codec --------------------------------------------------------------- *)

let status_to_json = function
  | Working -> `Assoc [ "kind", `String "working" ]
  | Completed result -> `Assoc [ "kind", `String "completed"; "result", result ]
  | Failed { code; message } ->
    `Assoc
      [ "kind", `String "failed"; "code", `Int code; "message", `String message ]

let record_to_json r =
  `Assoc
    [ "schema", `String schema
    ; "task_id", `String r.task_id
    ; "workspace", `String r.owner.workspace
    ; "agent_name", `String r.owner.agent_name
    ; "tool_name", `String r.tool_name
    ; "status", status_to_json r.status
    ; ( "status_message"
      , match r.status_message with
        | None -> `Null
        | Some m -> `String m )
    ; "created_at", `String r.created_at
    ; "updated_at", `String r.updated_at
    ; "poll_interval_ms", `Int r.poll_interval_ms
    ]

let field fields name = List.assoc_opt name fields

let string_field ~corrupt fields name =
  match field fields name with
  | Some (`String s) -> Ok s
  | Some _ | None -> Error (corrupt (Printf.sprintf "field %s is not a string" name))

open Result.Syntax

let status_of_json ~corrupt json =
  match json with
  | `Assoc fields ->
    let* kind = string_field ~corrupt fields "kind" in
    (match kind with
     | "working" -> Ok Working
     | "completed" ->
       (match field fields "result" with
        | Some result -> Ok (Completed result)
        | None -> Error (corrupt "completed status has no result"))
     | "failed" ->
       let* message = string_field ~corrupt fields "message" in
       (match field fields "code" with
        | Some (`Int code) -> Ok (Failed { code; message })
        | Some _ | None -> Error (corrupt "failed status has no integer code"))
     | other -> Error (corrupt (Printf.sprintf "unknown status kind %S" other)))
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error (corrupt "status is not an object")

let record_of_json ~task_id json =
  let corrupt reason = Corrupt_record { task_id; reason } in
  match json with
  | `Assoc fields ->
    let* stored_schema = string_field ~corrupt fields "schema" in
    if not (String.equal stored_schema schema) then
      (* Another shape of this record is not carried over. Its id answers like
         one that was never issued. *)
      Error (Not_found task_id)
    else
      let* stored_id = string_field ~corrupt fields "task_id" in
      if not (String.equal stored_id task_id) then
        Error (corrupt (Printf.sprintf "file names %s but holds %s" task_id stored_id))
      else
        let* workspace = string_field ~corrupt fields "workspace" in
        let* agent_name = string_field ~corrupt fields "agent_name" in
        let* tool_name = string_field ~corrupt fields "tool_name" in
        let* status =
          match field fields "status" with
          | Some s -> status_of_json ~corrupt s
          | None -> Error (corrupt "missing status")
        in
        let* status_message =
          match field fields "status_message" with
          | None | Some `Null -> Ok None
          | Some (`String m) -> Ok (Some m)
          | Some _ -> Error (corrupt "status_message is not a string")
        in
        let* created_at = string_field ~corrupt fields "created_at" in
        let* updated_at = string_field ~corrupt fields "updated_at" in
        let* poll_interval_ms =
          match field fields "poll_interval_ms" with
          | Some (`Int n) when n > 0 -> Ok n
          | Some _ | None -> Error (corrupt "poll_interval_ms is not a positive integer")
        in
        Ok
          { task_id
          ; owner = { workspace; agent_name }
          ; tool_name
          ; status
          ; status_message
          ; created_at
          ; updated_at
          ; poll_interval_ms
          }
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error (corrupt "record is not an object")

(* --- disk ---------------------------------------------------------------- *)

let filesystem_error err fn arg =
  Storage_failed (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message err))

let prepare_store ~base_path =
  match Fs_compat.mkdir_p (store_dir ~base_path) with
  | () -> Ok ()
  | exception Sys_error reason -> Error (Storage_failed reason)
  | exception Unix.Unix_error (err, fn, arg) -> Error (filesystem_error err fn arg)

let with_store_lock ?missing_task ~base_path run =
  (* A sidecar keeps the lock on the same inode across record replacement. *)
  let lock_path = Filename.concat (store_dir ~base_path) ".records.lock" in
  match File_lock_eio.with_durable_lock_observed ~lock_path run with
  | Lock_not_acquired error ->
    (match missing_task with
     | Some task_id
       when error.phase = Open_lock_file && error.cause.error = Unix.ENOENT ->
       Error (Not_found task_id)
     | Some _ | None -> Error (Storage_failed (File_lock_eio.durable_lock_error_to_string error)))
  | Body_completed { value; release_error } ->
    Option.iter
      (fun error ->
        Log.Mcp.warn "MCP task store lock release failed: %s"
          (File_lock_eio.durable_lock_error_to_string error))
      release_error;
    value

let write_record ~base_path r =
  match
    Fs_compat.save_file_atomic_strict
      (record_path ~base_path r.task_id)
      (Yojson.Safe.to_string (record_to_json r))
  with
  | Ok () -> Ok r
  | Error reason -> Error (Storage_failed reason)
  | exception Sys_error reason -> Error (Storage_failed reason)
  | exception Unix.Unix_error (err, fn, arg) -> Error (filesystem_error err fn arg)

let read_record ~base_path task_id =
  match Fs_compat.load_file_opt (record_path ~base_path task_id) with
  | None -> Error (Not_found task_id)
  | Some text ->
    (match Yojson.Safe.from_string text with
     | json -> record_of_json ~task_id json
     | exception Yojson.Json_error reason ->
       Error (Corrupt_record { task_id; reason }))
  | exception Sys_error reason -> Error (Storage_failed reason)

let authorize_owner ~owner (r : record) =
  if owner_equal r.owner owner then Ok () else Error (Not_found r.task_id)

let read_owned ~base_path ~owner task_id =
  let* task_id = validate_task_id task_id in
  let* r = read_record ~base_path task_id in
  let* () = authorize_owner ~owner r in
  Ok r

(* --- work lock ------------------------------------------------------------ *)

let remove_work_lock ~base_path task_id =
  match Unix.unlink (work_lock_path ~base_path task_id) with
  | () | (exception Unix.Unix_error (Unix.ENOENT, _, _)) -> ()
  | exception Unix.Unix_error (err, fn, arg) ->
    Log.Mcp.warn "MCP task %s lock file not removed: %s" task_id
      (error_to_string (filesystem_error err fn arg))

let hold_work_lock ~sw ~base_path task_id =
  let lock_path = work_lock_path ~base_path task_id in
  match
    Unix.close
      (Unix.openfile lock_path
         [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_EXCL; Unix.O_CLOEXEC ]
         0o600)
  with
  | exception Unix.Unix_error (err, fn, arg) -> Error (filesystem_error err fn arg)
  | () ->
    (match File_lock_eio.acquire_liveness_lock ~sw ~lock_path with
     | Ok () -> Ok ()
     | Error e ->
       remove_work_lock ~base_path task_id;
       Error (Storage_failed (File_lock_eio.durable_lock_error_to_string e)))

(* --- operations ---------------------------------------------------------- *)

let create ~sw ~base_path ~owner ~tool_name ~now =
  let r =
    { task_id = id_prefix ^ Random_id.hex ~bytes:id_hex_bytes
    ; owner
    ; tool_name
    ; status = Working
    ; status_message = None
    ; created_at = now
    ; updated_at = now
    ; poll_interval_ms = default_poll_interval_ms
    }
  in
  let* () = prepare_store ~base_path in
  let* () = hold_work_lock ~sw ~base_path r.task_id in
  let created =
    with_store_lock ~base_path (fun () ->
      match read_record ~base_path r.task_id with
      | Error (Not_found _) -> write_record ~base_path r
      | Ok _ -> Error (Storage_failed "MCP task id already exists")
      | Error (Invalid_task_id _ | Already_terminal _ | Storage_failed _ | Corrupt_record _)
        as failure -> failure)
  in
  if Result.is_error created then remove_work_lock ~base_path r.task_id;
  created

let get ~base_path ~owner task_id = read_owned ~base_path ~owner task_id

let update ~base_path ~task_id ~authorize ~now ?status_message status =
  let* task_id = validate_task_id task_id in
  with_store_lock ~base_path ~missing_task:task_id (fun () ->
    let* r = read_record ~base_path task_id in
    let* () = authorize r in
    if is_terminal r.status then
      Error (Already_terminal { task_id = r.task_id; status = r.status })
    else
      write_record ~base_path
        { r with status; status_message; updated_at = now })

let transition ~base_path ~task_id ?status_message ~now status =
  let* r =
    update ~base_path ~task_id ~authorize:(fun _ -> Ok ()) ~now ?status_message status
  in
  (* Only a finished record may lose its lock file: a missing one means that
     nobody is working. *)
  if is_terminal r.status then remove_work_lock ~base_path r.task_id;
  Ok r

let interrupted =
  Failed
    { code = Mcp_error_code.to_wire_code Mcp_error_code.Internal_error
    ; message = "The server could not record a result. The work may have run."
    }

let poll ~base_path ~owner ~now task_id =
  let* r = read_owned ~base_path ~owner task_id in
  if is_terminal r.status then Ok r
  else
    let task_id = r.task_id in
    let end_abandoned () =
      match transition ~base_path ~task_id ~now interrupted with
      | Ok _ as failed -> failed
      | Error (Already_terminal _) ->
        (* The work finished after the first read. The check made this lock
           file again. *)
        remove_work_lock ~base_path task_id;
        read_owned ~base_path ~owner task_id
      | Error (Invalid_task_id _ | Not_found _ | Storage_failed _ | Corrupt_record _) as e ->
        e
    in
    match
      File_lock_eio.try_with_liveness_lock
        ~lock_path:(work_lock_path ~base_path task_id)
        end_abandoned
    with
    | Ok File_lock_eio.Held_elsewhere -> Ok r
    | Ok (File_lock_eio.Claimed outcome) -> outcome
    | Error e ->
      (* A task that finishes during the check takes its lock file away, which
         the check reports as an error. Only the record tells that apart. *)
      let* again = read_owned ~base_path ~owner task_id in
      if is_terminal again.status then Ok again
      else Error (Storage_failed (File_lock_eio.durable_lock_error_to_string e))

let cancel_requested_message =
  "Cancellation received. The work is not stopped; its actual result will be recorded here."

let request_cancel ~base_path ~owner ~task_id ~now =
  update ~base_path ~task_id ~authorize:(authorize_owner ~owner) ~now
    ~status_message:cancel_requested_message Working

let task_fields r =
  let status_message, outcome =
    match r.status with
    | Working -> r.status_message, []
    | Completed result -> r.status_message, [ "result", result ]
    | Failed { code; message } ->
      ( Some (Option.value r.status_message ~default:message)
      , [ "error", `Assoc [ "code", `Int code; "message", `String message ] ] )
  in
  [ "taskId", `String r.task_id; "status", `String (status_wire_name r.status) ]
  @ (match status_message with
     | None -> []
     | Some m -> [ "statusMessage", `String m ])
  @ [ "createdAt", `String r.created_at
    ; "lastUpdatedAt", `String r.updated_at
    ; "ttlMs", `Null
    ; "pollIntervalMs", `Int r.poll_interval_ms
    ]
  @ outcome
