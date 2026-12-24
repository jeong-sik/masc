module Laws = Outside_text_laws

type line =
  | Started
  | Started_midway
  | Entered of Outside_text_writer.identity list

type place =
  { base_path : string
  ; keeper_name : string
  }

let place ~base_path ~keeper_name = { base_path; keeper_name }

let directory { base_path; keeper_name } =
  Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name
;;

let file_name = "session-record.jsonl"
let path place = Filename.concat (directory place) file_name

(* Held over a read and the append that follows it. Each locks the record file
   itself while it runs, so this lock is a file of its own. *)
let entry_lock_name = "session-record.lock"

let line_to_json = function
  | Entered writers ->
    `Assoc
      [ "kind", `String "entered"
      ; "writers", `List (List.map Outside_text_writer.identity_to_json writers)
      ]
  | Started -> `Assoc [ "kind", `String "started" ]
  | Started_midway -> `Assoc [ "kind", `String "started_midway" ]
;;

let writers_of_json items =
  List.fold_right
    (fun item acc ->
       match acc, Outside_text_writer.identity_of_json item with
       | Ok writers, Ok writer -> Ok (writer :: writers)
       | (Error _ as error), (Ok _ | Error _) -> error
       | Ok _, Error error -> Error error)
    items
    (Ok [])
;;

let line_of_json : Yojson.Safe.t -> (line, string) result = function
  | `Assoc fields ->
    (match List.assoc_opt "kind" fields, List.assoc_opt "writers" fields with
     | Some (`String "entered"), Some (`List items) ->
       Result.map (fun writers -> Entered writers) (writers_of_json items)
     | Some (`String "started"), None -> Ok Started
     | Some (`String "started_midway"), None -> Ok Started_midway
     | Some (`String "entered"), (Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None) ->
       Error "an entered line needs a writers list"
     | Some (`String ("started" | "started_midway")), Some (_ : Yojson.Safe.t) ->
       Error "a start line has no writers"
     | Some (`String other), (_ : Yojson.Safe.t option) ->
       Error ("unknown session record line kind: " ^ other)
     | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null), (_ : Yojson.Safe.t option)
     | None, (_ : Yojson.Safe.t option) ->
       Error "a session record line needs a string kind")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error "a session record line must be an object"
;;

let decode text =
  match Yojson.Safe.from_string text with
  | json -> line_of_json json
  | exception Yojson.Json_error message -> Error ("not JSON: " ^ message)
;;

(* The durable append takes a row with its newline and refuses any other
   suffix. *)
let row line = Yojson.Safe.to_string (line_to_json line) ^ "\n"

let append_settled ~path outcome =
  let settled cleanup_failure =
    Log.Keeper.warn
      "session record line committed; descriptor settlement failed path=%s: %s"
      path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
  in
  match outcome with
  | Fs_compat.Private_file_succeeded () -> Ok ()
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = (); cleanup_failure } ->
    settled cleanup_failure;
    Ok ()
  | Fs_compat.Private_file_failed error ->
    Error (Fs_compat.private_jsonl_append_error_to_string error)
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    Error
      (Printf.sprintf
         "%s; descriptor settlement also failed: %s"
         (Fs_compat.private_jsonl_append_error_to_string error)
         (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure))
;;

let not_written ~path detail =
  Printf.sprintf "session record not written path=%s: %s" path detail
;;

let append_unlocked ~path line =
  append_settled ~path (Fs_compat.append_private_jsonl_durable_locked_result path (row line))
;;

(* Directory creation and the descriptor body can raise; a caller gets the
   failure as a value, since a line not written is its answer to act on. *)
let under_record_lock place f =
  let path = path place in
  match
    let directory = Keeper_fs.ensure_dir (directory place) in
    File_lock_eio.with_durable_lock
      ~lock_path:(Filename.concat directory entry_lock_name)
      (fun () -> f path)
  with
  | Error error ->
    Error (not_written ~path (File_lock_eio.durable_lock_error_to_string error))
  | Ok (Error detail) -> Error (not_written ~path detail)
  | Ok (Ok ()) -> Ok ()
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (not_written ~path (Printexc.to_string exn))
;;

let append place line =
  under_record_lock place (fun path -> append_unlocked ~path line)
;;

(* Bytes past the last newline are an append that never returned: its text
   did not enter the session ({!append}), and the next append cuts them. *)
let numbered rows =
  match List.rev (String.split_on_char '\n' rows) with
  | [] -> []
  | (_after_last_newline : string) :: reversed ->
    List.mapi (fun index text -> index + 1, decode text) (List.rev reversed)
;;

let read_optional_lines place =
  let path = path place in
  let of_rows = function
    | Fs_compat.Private_jsonl_rows.Rows_missing -> Ok None
    | Fs_compat.Private_jsonl_rows.Rows_present
        { rows; rows_end = (_ : int); end_offset = (_ : int) } ->
      Ok (Some (numbered rows))
  in
  let settled cleanup_failure =
    Log.Keeper.warn
      "session record read; descriptor settlement failed path=%s: %s"
      path
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
  in
  let unreadable error =
    Error
      (Printf.sprintf
         "session record unreadable path=%s: %s"
         path
         (Fs_compat.Private_jsonl_rows.error_to_string error))
  in
  match Fs_compat.read_private_jsonl_rows_locked_result path with
  | Fs_compat.Private_file_succeeded rows -> of_rows rows
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    settled cleanup_failure;
    of_rows value
  | Fs_compat.Private_file_failed error -> unreadable error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    settled cleanup_failure;
    unreadable error
;;

let read_lines place =
  Result.map (Option.value ~default:[]) (read_optional_lines place)
;;

(* A conversation older than its record holds text nobody named, which is what
   the law says an unrecorded session carries. The line adds that writer and
   takes none out, wherever it stands in the file. *)
let event = function
  | Started -> Laws.New_session
  | Started_midway -> Laws.Entered (Laws.carried Laws.Unrecorded)
  | Entered writers -> Laws.Entered writers
;;

let record_of_lines lines =
  let rec events acc = function
    | [] -> Some (List.rev acc)
    | ((_ : int), Ok line) :: rest -> events (event line :: acc) rest
    | ((_ : int), Error (_ : string)) :: (_ : (int * (line, string) result) list) -> None
  in
  match lines with
  | ((_ : int), Ok (Started | Started_midway)) :: (_ : (int * (line, string) result) list) ->
    (match events [] lines with
     | Some events -> Laws.Recorded (Laws.session_run [] events)
     | None -> Laws.Unrecorded)
  | []
  | ((_ : int), (Ok (Entered (_ : Outside_text_writer.identity list)) | Error (_ : string)))
    :: (_ : (int * (line, string) result) list) ->
    Laws.Unrecorded
;;

let record place =
  match read_lines place with
  | Error (_ : string) -> Laws.Unrecorded
  | Ok lines -> record_of_lines lines
;;

let holds held writer = Laws.mem_identity Authz_types.User_id.equal String.equal held writer

(* The record is read and the line written under one lock hold, so a clear's
   [Started] cannot fall between them. A read that fails says nothing of the
   lines: the next read may succeed and show a record without these writers,
   so it refuses. Only lines that read and cannot start a record (no start
   line first, a line that does not decode) leave it unrecorded for good.
   [start] gives the first line of a record that is not there yet. *)
let enter_checked place ~start writers =
  under_record_lock place (fun path ->
    let open Result.Syntax in
    let* recorded = read_optional_lines place in
    let* lines =
      match recorded, start with
      | Some lines, (Some (_ : unit -> line) | None) -> Ok lines
      | None, None -> Ok []
      | None, Some start ->
        let line = start () in
        let* () = append_unlocked ~path line in
        Ok [ 1, Ok line ]
    in
    match record_of_lines lines with
    | Laws.Unrecorded -> Ok ()
    | Laws.Recorded held ->
      let missing =
        List.rev
          (List.fold_left
             (fun acc writer ->
                if holds held writer || holds acc writer then acc else writer :: acc)
             []
             writers)
      in
      (match missing with
       | [] -> Ok ()
       | (_ : Outside_text_writer.identity) :: (_ : Outside_text_writer.identity list) ->
         append_unlocked ~path (Entered missing)))
;;

(* A tool call starts no record. The lock makes the folder it lives in, so a
   call that ends after its Keeper was deleted looks first and leaves it
   deleted. Any other failure to look is the locked read's to report. *)
let enter place writers =
  match Unix.lstat (path place) with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | (_ : Unix.stats) | (exception Unix.Unix_error (_, _, _)) ->
    enter_checked place ~start:None writers
;;

(* The trace checkpoint alone is insufficient. An earlier Keeper with
   this name can still supply canonical turns, a compaction anchor or
   an official client's conversation, including a parked runtime.
   Check the cheap count first so missing records on long-lived sessions
   do not load their whole checkpoint at every turn. *)
let empty_history { base_path; keeper_name } ~session_id =
  let module Checkpoint = Keeper_checkpoint_store in
  let session_dir =
    Filename.concat (Keeper_fs.session_store_path_for_base_path base_path) session_id
  in
  let empty_checkpoint =
    match Checkpoint.canonical_message_count ~session_dir ~session_id with
    | Ok (Some 0) ->
      (match Checkpoint.load_agent_core ~session_dir ~session_id with
       | Ok { agent_name; session_id = trace; messages = []; turn_count = 0;
              working_context = None; pending_input = None; _ } ->
         String.equal trace session_id && String.equal agent_name keeper_name
       | Ok _ | Error _ -> false)
    | Ok (Some _ | None) | Error _ -> false
  in
  empty_checkpoint
  && (match Keeper_official_client_session_store.retained_bindings ~base_path ~keeper_name with
      | Ok [] -> true
      | Ok (_ :: _) | Error _ -> false)
  && (let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      match Keeper_canonical_turn_store.load_handoff_context ~keepers_dir ~keeper_id:keeper_name with
      | Ok { anchor = None; turns_after_anchor = [] } -> true
      | Ok _ | Error _ -> false)
;;

(* Only the initial checkpoint producer and the Owner before an original
   input may say that nothing was read before. *)
let enter_turn place ~trace_id writers =
  let session_id = Keeper_id.Trace_id.to_string trace_id in
  let start () =
    if
      Eio_guard.run_in_systhread ~label:"keeper-session-initial-history" (fun () ->
        empty_history place ~session_id)
    then Started
    else Started_midway
  in
  enter_checked place ~start:(Some start) writers
;;

(* A continuation cannot prove what its turn already read. *)
let enter_continuation place writers =
  enter_checked place ~start:(Some (Fun.const Started_midway)) writers
;;
