module Laws = Outside_text_laws
module Start = Conversation_start_laws

type mark = (string, int) Start.mark

type ('trace, 'number, 'writer) recorded_line =
  ('trace, 'number, 'writer) Start.line =
  | Started
  | Started_midway
  | Cleared of ('trace, 'number) Start.mark * 'writer list
  | Entered of 'writer list

type line = (string, int, Outside_text_writer.identity) recorded_line

let turn_of_ref turn_ref : (string, int) Start.turn =
  { trace = Ids.Turn_ref.trace_id turn_ref; number = Ids.Turn_ref.absolute_turn turn_ref }
;;

let ref_of_turn (turn : (string, int) Start.turn) =
  Ids.Turn_ref.make ~trace_id:turn.trace ~absolute_turn:turn.number
;;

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

let writers_to_json writers =
  `List (List.map Outside_text_writer.identity_to_json writers)
;;

let line_to_json = function
  | Entered writers ->
    `Assoc [ "kind", `String "entered"; "writers", writers_to_json writers ]
  | Started -> `Assoc [ "kind", `String "started" ]
  | Started_midway -> `Assoc [ "kind", `String "started_midway" ]
  | Cleared ({ next_turn; chat_end }, kept) ->
    `Assoc
      [ "kind", `String "cleared"
      ; "next_turn", Ids.Turn_ref.to_yojson (ref_of_turn next_turn)
      ; "chat_end", `Int chat_end
      ; "writers", writers_to_json kept
      ]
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

let mark_of_fields fields : (mark, string) result =
  match List.assoc_opt "next_turn" fields, List.assoc_opt "chat_end" fields with
  | Some next_turn, Some (`Int chat_end) when chat_end >= 0 ->
    Result.map
      (fun turn_ref : mark -> { next_turn = turn_of_ref turn_ref; chat_end })
      (Ids.Turn_ref.of_yojson next_turn)
  | (Some (_ : Yojson.Safe.t) | None), (Some (_ : Yojson.Safe.t) | None) ->
    Error "a cleared line needs its next_turn and the byte of its chat_end"
;;

let line_of_json : Yojson.Safe.t -> (line, string) result = function
  | `Assoc fields ->
    (match List.assoc_opt "kind" fields, List.assoc_opt "writers" fields with
     | Some (`String "entered"), Some (`List items) ->
       Result.map (fun writers -> Entered writers) (writers_of_json items)
     | Some (`String "started"), None -> Ok Started
     | Some (`String "started_midway"), None -> Ok Started_midway
     | Some (`String "cleared"), Some (`List items) ->
       Result.bind (mark_of_fields fields) (fun mark ->
         Result.map (fun kept -> Cleared (mark, kept)) (writers_of_json items))
     | Some (`String ("entered" | "cleared")), (Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None) ->
       Error "an entered or cleared line needs a writers list"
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

(* The durable append takes whole rows, each with its newline, and refuses any
   other suffix. *)
let row line = Yojson.Safe.to_string (line_to_json line) ^ "\n"

let not_written ~path detail =
  Printf.sprintf "session record not written path=%s: %s" path detail
;;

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

(* All of [lines] or none of them. *)
let append_unlocked ~path lines =
  append_settled ~path
    (Fs_compat.append_private_jsonl_durable_locked_result path
       (String.concat "" (List.map row lines)))
  |> Result.map_error (not_written ~path)
;;

type unlocked =
  | No_folder
  | Lock_failed of string

(* [f] under the record's lock, in the Keeper's folder as it is: deleting the
   Keeper takes the folder, and locking must not make it again. The descriptor
   body can raise; a caller gets the failure as a value, since a line not
   written is its answer to act on. *)
let under_record_lock place f =
  let path = path place in
  match
    File_lock_eio.with_durable_lock
      ~lock_path:(Filename.concat (directory place) entry_lock_name)
      (fun () -> f path)
  with
  | Ok answer -> Ok answer
  | Error error when error.phase = Open_lock_file && error.cause.error = Unix.ENOENT ->
    Error No_folder
  | Error error ->
    Error (Lock_failed (not_written ~path (File_lock_eio.durable_lock_error_to_string error)))
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Lock_failed (not_written ~path (Printexc.to_string exn)))
;;

(* An admitted turn and a clear make the folder. *)
let in_a_made_folder place f =
  let path = path place in
  match Keeper_fs.ensure_dir (directory place) with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (not_written ~path (Printexc.to_string exn))
  | (_ : string) ->
    under_record_lock place f
    |> Result.map_error (function
      | Lock_failed detail -> detail
      | No_folder -> not_written ~path "the Keeper's folder is gone")
;;

(* Bytes past the last newline are an append that never returned: its text
   did not enter the session, and the next append cuts them. *)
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

(* The lines of a record that reads. [None]: its first line starts no record,
   or one of them does not decode, so text entered that no line names. *)
let whole numbered : line list option =
  Start.whole (List.map (fun ((_ : int), read) -> Result.to_option read) numbered)
;;

let known lines : Outside_text_writer.identity Start.known =
  Start.known_of Laws.Unknown_writer lines
;;

let writers_here lines = (known lines).here
let writers_before lines = (known lines).earlier

let record place =
  match Result.map whole (read_lines place) with
  | Ok (Some lines) -> Laws.Recorded (writers_here lines)
  | Ok None | Error (_ : string) -> Laws.Unrecorded
;;

type conversation =
  { running : string
  ; start : mark option
  }

(* No complete line is no record: nothing was entered, and nothing cleared. *)
let conversation place ~trace_id =
  let read start = Ok { running = Keeper_id.Trace_id.to_string trace_id; start } in
  match read_optional_lines place with
  | Error unreadable -> Error unreadable
  | Ok (None | Some []) -> read None
  | Ok (Some ((_ : int * (line, string) result) :: _ as numbered)) ->
    (match whole numbered with
     | Some lines -> read (Start.start_of lines)
     | None ->
       Error
         (Printf.sprintf
            "session record path=%s does not read, so nobody can say where the \
             conversation starts"
            (path place)))
;;

let same_trace = String.equal
let not_after : int -> int -> bool = ( <= )

type written_at =
  { turn : Ids.Turn_ref.t option
  ; chat_at : int option
  }

let place_of { turn; chat_at } : (string, int) Start.place =
  { in_turn = Option.map turn_of_ref turn; in_chat = chat_at }
;;

let holds_row { running; start } ~turn ~chat_at =
  Start.shown same_trace not_after running start (place_of { turn; chat_at })
;;

let tool_turn_range { running; start } =
  match start with
  | None -> Keeper_tool_call_index.All_turns
  | Some { next_turn; _ } ->
    Keeper_tool_call_index.After_clear
      { first_trace=next_turn.trace; first_turn=next_turn.number; running_trace=running }
;;

let chat_start { running = (_ : string); start } =
  match start with
  | None -> 0
  | Some { next_turn = (_ : (string, int) Start.turn); chat_end } -> chat_end
;;

let writers_back ~trace_id lines written =
  Start.late_writers same_trace not_after Laws.Unknown_writer
    (Keeper_id.Trace_id.to_string trace_id)
    (place_of written)
    lines
;;

(* Text that notes its turn at most, and has no row in the chat file. *)
let late_writers ~trace_id lines made_in =
  writers_back ~trace_id lines { turn = made_in; chat_at = None }
;;

let holds held writer = Laws.mem_identity Authz_types.User_id.equal String.equal held writer

let record_with_row place ~trace_id written =
  match Result.map whole (read_lines place) with
  | Ok (Some lines) ->
    let behind_row =
      match trace_id with
      | Some trace_id -> writers_back ~trace_id lines written
      (* Nobody can say whether the row is of the running conversation. *)
      | None -> writers_before lines
    in
    Laws.Recorded (writers_here lines @ behind_row)
  | Ok None | Error (_ : string) -> Laws.Unrecorded
;;

(* One line with the writers the record does not name yet, or none. *)
let enter_missing ~path lines writers =
  let held = writers_here lines in
  let missing =
    List.rev
      (List.fold_left
         (fun acc writer -> if holds held writer || holds acc writer then acc else writer :: acc)
         []
         writers)
  in
  match missing with
  | [] -> Ok ()
  | (_ : Outside_text_writer.identity) :: (_ : Outside_text_writer.identity list) ->
    append_unlocked ~path [ Entered missing ]
;;

let begin_with ~path lines =
  Result.map (fun () -> Some lines) (append_unlocked ~path lines)
;;

(* The lines of the record under its lock, and its first ones written when it
   is not there yet and [start] gives them. *)
let lines_or_start place ~path ~start =
  let open Result.Syntax in
  let* recorded = read_optional_lines place in
  match recorded, start with
  | Some numbered, (Some (_ : unit -> line list) | None) -> Ok (whole numbered)
  | None, None -> Ok None
  | None, Some start -> begin_with ~path (start ())
;;

(* The record is read and the line written under one lock hold, so a clear's
   line cannot fall between them. A read that fails says nothing of the
   lines: the next read may succeed and show a record without these writers,
   so it refuses. Only lines that read and cannot start a record (no start
   line first, a line that does not decode) leave it unrecorded for good.
   [writers] is asked for with the lines under the lock, and [after] runs
   there once the line is written.
   Only an admitted turn has a [start] and makes the folder. Without one, a
   Keeper that has no record yet still gives the lock: a clear could begin the
   record while [after] stores a text. A folder that is not there has nothing
   to clear. *)
let enter_checked place ~start ~writers ~after =
  let enter path =
    let open Result.Syntax in
    let* lines = lines_or_start place ~path ~start in
    let* () =
      match lines with
      | None -> Ok ()
      | Some lines -> enter_missing ~path lines (writers lines)
    in
    after ()
  in
  match start with
  | Some (_ : unit -> line list) -> Result.join (in_a_made_folder place enter)
  | None ->
    (match under_record_lock place enter with
     | Ok answer -> answer
     | Error No_folder -> after ()
     | Error (Lock_failed detail) -> Error detail)
;;

let nothing_after () = Ok ()

(* Every tool call enters its writers, so the lock, the read and the append
   are one job. [enter_late] stays on its caller's domain: [store] is the
   caller's code. [store] may need a worker while it holds the lock, and a job
   that waits for the lock is an IO job, which leaves the worker room for it. *)
let enter place writers =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    enter_checked place ~start:None ~writers:(Fun.const writers) ~after:nothing_after)
;;

type late =
  | Result_of_call of { made_in : Ids.Turn_ref.t option; trace_id : Keeper_id.Trace_id.t }
  | Stored_row of
      { made_in : Ids.Turn_ref.t option list
      ; trace_id : Keeper_id.Trace_id.t option
      }

let enter_late place late ~store =
  enter_checked place ~start:None
    ~writers:(fun lines ->
      match late with
      | Result_of_call { made_in; trace_id } -> late_writers ~trace_id lines made_in
      | Stored_row { made_in; trace_id } ->
        let of_turn =
          match trace_id with
          | Some trace_id -> late_writers ~trace_id lines
          (* Nobody can say which turns are of the running conversation, so
             each counts as one that nobody noted. *)
          | None -> fun (_ : Ids.Turn_ref.t option) -> writers_before lines
        in
        Laws.entry_writers (Laws.Carried_row None) @ List.concat_map of_turn made_in)
    ~after:store
;;

let enter_read_back place ~trace_id rows =
  match rows with
  | [] -> Ok ()
  | (_ : written_at) :: (_ : written_at list) ->
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      enter_checked place ~start:None
        ~writers:(fun lines -> List.concat_map (writers_back ~trace_id lines) rows)
        ~after:nothing_after)
;;

(* The trace checkpoint alone is insufficient. An earlier Keeper with
   this name can still supply canonical turns, a compaction anchor or
   an official client's conversation, including a parked runtime. A late text
   can be stored before the first turn, when no record is there to name its
   writers, and the outbox is there from the first one on.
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
  && (match Keeper_official_client_paths.outbox_dir ~base_path ~keeper_name with
      | Error (_ : string) -> false
      | Ok outbox ->
        (match Fs_compat.path_kind ~follow:false outbox with
         | Fs_compat.Missing -> true
         | Fs_compat.Directory | Fs_compat.Other -> false))
  && (let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      match Keeper_canonical_turn_store.load_handoff_context ~keepers_dir ~keeper_id:keeper_name with
      | Ok { anchor = None; turns_after_anchor = [] } -> true
      | Ok _ | Error _ -> false)
;;

let with_taken_up ~trace_id ~made_in writers lines =
  writers @ List.concat_map (late_writers ~trace_id lines) made_in
;;

(* Only the initial checkpoint producer and the Owner before an original
   input may say that nothing was read before. Every row of the chat file is
   the new conversation's: a deleted Keeper's chat goes with it, and the row
   that woke this turn is there already. *)
let enter_turn place ~trace_id ~number ~made_in writers =
  let session_id = Keeper_id.Trace_id.to_string trace_id in
  let start () =
    let nothing_before =
      Eio_guard.run_in_systhread ~label:"keeper-session-initial-history" (fun () ->
        empty_history place ~session_id)
    in
    Start.first_lines nothing_before { next_turn = { trace = session_id; number }; chat_end = 0 }
  in
  enter_checked place ~start:(Some start)
    ~writers:(with_taken_up ~trace_id ~made_in writers)
    ~after:nothing_after
;;

(* A continuation cannot prove what its turn already read. *)
let enter_continuation place ~trace_id ~made_in writers =
  enter_checked place
    ~start:(Some (Fun.const [ Started_midway ]))
    ~writers:(with_taken_up ~trace_id ~made_in writers)
    ~after:nothing_after
;;

type clear_failure =
  | Does_not_read of { path : string }
  | Line_not_written of string

(* A name without a record may hold text of a conversation nobody noted. The
   record begins there, so what the clear left in place keeps that writer. A
   file whose first line was cut short has none either. A turn leaves that file
   as it is, so a clear is the way out of it. *)
let clear place ~next_turn ~chat_end ~everything_went =
  let open Result.Syntax in
  let written result = Result.map_error (fun detail -> Line_not_written detail) result in
  let end_conversation path =
    let* recorded = written (read_optional_lines place) in
    let* lines =
      match recorded with
      | None | Some [] -> written (begin_with ~path [ Started_midway ])
      | Some ((_ : int * (line, string) result) :: _ as numbered) -> Ok (whole numbered)
    in
    match lines with
    | None -> Error (Does_not_read { path })
    | Some lines ->
      let kept = Start.kept_by_a_clear Laws.Unknown_writer (everything_went ()) lines in
      let+ () =
        written
          (append_unlocked ~path
             [ Cleared ({ next_turn = turn_of_ref next_turn; chat_end }, kept) ])
      in
      kept
  in
  Result.join (written (in_a_made_folder place end_conversation))
;;
