let ( let* ) = Result.bind

module Line = Keeper_slack_guest_inbox_line
module Table = Keeper_slack_guest_inbox_table
module Wire = Keeper_slack_guest_inbox_wire

let inbox_filename = "inbox.jsonl"

let path ~base_path ~engine_name =
  Filename.concat (Keeper_slack_guest_conversation.guests_dir ~base_path ~engine_name) inbox_filename
;;

type write_failure =
  | Append_failed of
      { error : Fs_compat.private_jsonl_append_error
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
      }
  | Io_failed of string

type row_problem =
  | Undecodable_row of Wire.decode_error
  | Refused_row of Table.apply_error

type error =
  | Invalid_engine_name of string
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Bad_row of
      { path : string
      ; offset : int
      ; problem : row_problem
      }
  | Write_failed of
      { path : string
      ; failure : write_failure
      }
  | Refused of Table.apply_error
  | Stale_claim of Table.stale_claim
  | Unwritable_row of
      { kind : Line.kind
      ; error : Wire.decode_error
      }
  | Start_refused of Table.restart_refusal

let with_cleanup_failure detail = function
  | None -> detail
  | Some cleanup_failure ->
    Printf.sprintf
      "%s; descriptor settlement also failed: %s"
      detail
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;

let error_to_string = function
  | Invalid_engine_name detail -> "Slack guest inbox: the Keeper name is not valid: " ^ detail
  | Read_failed { path; detail } ->
    Printf.sprintf "Slack guest inbox %s could not be read: %s" path detail
  | Bad_row { path; offset; problem } ->
    Printf.sprintf
      "Slack guest inbox %s: the row at byte %d %s"
      path
      offset
      (match problem with
       | Undecodable_row error -> "does not decode: " ^ Wire.decode_error_to_string error
       | Refused_row error -> "does not follow the rows before it: " ^ Table.apply_error_to_string error)
  | Write_failed { path; failure } ->
    Printf.sprintf
      "Slack guest inbox %s: the append failed: %s"
      path
      (match failure with
       | Append_failed { error; cleanup_failure } ->
         with_cleanup_failure (Fs_compat.private_jsonl_append_error_to_string error) cleanup_failure
       | Io_failed detail -> detail)
  | Refused error -> "Slack guest inbox: " ^ Table.apply_error_to_string error
  | Stale_claim stale -> "Slack guest inbox: " ^ Table.stale_claim_to_string stale
  | Unwritable_row { kind; error } ->
    Printf.sprintf
      "Slack guest inbox: a %s row would not read back (%s); nothing was written"
      (Line.kind_to_string kind)
      (Wire.decode_error_to_string error)
  | Start_refused refusal -> "Slack guest inbox: " ^ Table.restart_refusal_to_string refusal
;;

type claim = Table.Claim.t

(* Where the table stands against the file. After a failed append the file
   may hold rows the table does not, so the next write reads it again
   first. [unsettled_claim] is the claim that append carried: if its row
   reached the file anyway, no executor holds it. *)
type standing =
  | In_step
  | Unknown_end of { unsettled_claim : claim option }

type snapshot =
  { table : Table.t
  ; rows_end : int  (** The byte after the last row the table holds. *)
  ; standing : standing
  }

type t =
  { path : string
  ; engine_name : string
  ; lock : Eio.Mutex.t  (** Held across each append and the table update after it. *)
  ; current : snapshot Atomic.t
  }

let warn_settlement ~path ~operation cleanup_failure =
  Log.Keeper.warn
    "Slack guest inbox %s; descriptor settlement failed path=%s: %s"
    operation
    path
    (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;

(* Unlike the conversation store, which stops at a bad row and keeps the
   newer ones, the inbox refuses to load past one. The inbox is the only
   record of messages Slack was told we received, and of who took them: a
   skipped [received] row is a guest nobody answers, and a skipped
   [claimed], [acting] or [answering] row runs a walk or sends an answer
   again. A conversation row only adds context to the next walk. *)
let table_of_rows ~path ~engine_name rows =
  let rec take table offset = function
    | [] | [ (_ : string) ] -> Ok table
    | row :: rest ->
      let bad problem = Error (Bad_row { path; offset; problem }) in
      (match Wire.of_row row with
       | Error error -> bad (Undecodable_row error)
       | Ok line ->
         (match Table.apply table line with
          | Error error -> bad (Refused_row error)
          | Ok table -> take table (offset + String.length row + 1) rest))
  in
  (* Both read results end at a '\n', so the piece after the last one is
     empty and is no row. *)
  take (Table.empty ~engine_name) 0 (String.split_on_char '\n' rows)
;;

let read_snapshot ~path ~engine_name =
  let read_failed detail = Error (Read_failed { path; detail }) in
  let rows_error = Fs_compat.Private_jsonl_rows.error_to_string in
  let* rows =
    match Fs_compat.read_private_jsonl_rows_locked_result path with
    | Fs_compat.Private_file_succeeded rows -> Ok rows
    | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
      warn_settlement ~path ~operation:"read" cleanup_failure;
      Ok value
    | Fs_compat.Private_file_failed error -> read_failed (rows_error error)
    | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
      read_failed (with_cleanup_failure (rows_error error) (Some cleanup_failure))
    | exception Unix.Unix_error (code, operation, argument) ->
      read_failed (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code))
    | exception Sys_error detail -> read_failed detail
  in
  match rows with
  | Fs_compat.Private_jsonl_rows.Rows_missing ->
    Ok { table = Table.empty ~engine_name; rows_end = 0; standing = In_step }
  | Fs_compat.Private_jsonl_rows.Rows_present { rows; rows_end; end_offset = _ } ->
    let* table = table_of_rows ~path ~engine_name rows in
    Ok { table; rows_end; standing = In_step }
;;

(* One [t] per inbox in the process, by canonical path, so the gateway's
   [received] rows and a runner's claims meet in one table at once. The
   mutex guards only the map: the file is read outside it, and a load that
   lost the race to a concurrent one drops its own read. A failed load
   leaves nothing behind, so the next load reads the file again. *)
let loaded : (string, t) Hashtbl.t = Hashtbl.create 16
let loaded_lock = Stdlib.Mutex.create ()

let load ~base_path ~engine_name =
  let* engine_name =
    Keeper_id.Keeper_name.of_string engine_name
    |> Result.map Keeper_id.Keeper_name.to_string
    |> Result.map_error (fun detail -> Invalid_engine_name detail)
  in
  let path = path ~base_path ~engine_name in
  let key = Fs_compat.realpath_lenient path in
  match Stdlib.Mutex.protect loaded_lock (fun () -> Hashtbl.find_opt loaded key) with
  | Some shared -> Ok shared
  | None ->
    let* snapshot = read_snapshot ~path ~engine_name in
    let mine = { path; engine_name; lock = Eio.Mutex.create (); current = Atomic.make snapshot } in
    Ok
      (Stdlib.Mutex.protect loaded_lock (fun () ->
         match Hashtbl.find_opt loaded key with
         | Some first -> first
         | None ->
           Hashtbl.replace loaded key mine;
           mine))
;;

(* The new end of the rows. A file that does not end at [expected_end_offset]
   is refused with nothing written. *)
let append ~path ~expected_end_offset rows =
  match
    Fs_compat.append_private_jsonl_durable_locked_at_end_offset_result
      path
      ~expected_end_offset
      rows
  with
  | Fs_compat.Private_file_succeeded rows_end -> Ok rows_end
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    warn_settlement ~path ~operation:"append" cleanup_failure;
    Ok value
  | Fs_compat.Private_file_failed error -> Error (Append_failed { error; cleanup_failure = None })
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    Error (Append_failed { error; cleanup_failure = Some cleanup_failure })
  | exception Unix.Unix_error (code, operation, argument) ->
    Error (Io_failed (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code)))
  | exception Sys_error detail -> Error (Io_failed detail)
;;

(* Each row as it goes to the file, read back first: a row the writer takes
   but the decoder refuses would stop the next load of the whole inbox. *)
let rows_of lines =
  List.fold_right
    (fun line rows ->
       let* rows = rows in
       let row = Wire.to_row line in
       match Wire.of_row (String.sub row 0 (String.length row - 1)) with
       | Ok (_ : Line.t) -> Ok (row :: rows)
       | Error error -> Error (Unwritable_row { kind = Line.kind line; error }))
    lines
    (Ok [])
  |> Result.map (String.concat "")
;;

let apply_all table lines =
  List.fold_left
    (fun table line ->
       let* table = table in
       Table.apply table line |> Result.map_error (fun error -> Refused error))
    (Ok table)
    lines
;;

(* What a write decided against the table: the rows to append ([] writes
   nothing), the table with them, the answer, and the claim a [claimed]
   row among them makes. *)
type 'a decision =
  { lines : Line.t list
  ; table : Table.t
  ; answer : 'a
  ; claim_row : claim option
  }

let unwritten table answer = { lines = []; table; answer; claim_row = None }

(* Appends [decision]'s rows at the end the table knows, then puts the table
   in place. A failed append leaves the table where it was and marks the
   file's end unknown. *)
let commit t (snapshot : snapshot) decision =
  match decision.lines with
  | [] -> Ok (Ok snapshot)
  | _ :: _ ->
    let* rows = rows_of decision.lines in
    (match append ~path:t.path ~expected_end_offset:snapshot.rows_end rows with
     | Ok rows_end ->
       let committed = { table = decision.table; rows_end; standing = In_step } in
       Atomic.set t.current committed;
       Ok (Ok committed)
     | Error failure ->
       Atomic.set
         t.current
         { snapshot with standing = Unknown_end { unsettled_claim = decision.claim_row } };
       Ok (Error failure))
;;

let write_failed t failure = Error (Write_failed { path = t.path; failure })

let reread t =
  match read_snapshot ~path:t.path ~engine_name:t.engine_name with
  | Ok snapshot ->
    Atomic.set t.current snapshot;
    Ok snapshot
  | Error _ as error -> error
;;

(* The table before a write. After a failed append the file is read again;
   a claim whose append failed but whose row reached the file holds a
   message no executor runs, so it is given back as [released]
   (exit_without_state) before anything else is decided. *)
let settle t =
  let snapshot : snapshot = Atomic.get t.current in
  match snapshot.standing with
  | In_step -> Ok snapshot
  | Unknown_end { unsettled_claim } ->
    let* fresh = reread t in
    let landed =
      match unsettled_claim with
      | None -> None
      | Some claim ->
        (match Table.holding fresh.table claim with
         | Error (_ : Table.stale_claim) -> None
         | Ok entry ->
           (match entry.state with
            | Table.Claimed (_ : claim) -> Some claim
            | Table.Received | Table.Released _ | Table.Acting _ | Table.Answering _
            | Table.Answered | Table.Failed -> None))
    in
    (match landed with
     | None -> Ok fresh
     | Some claim ->
       let line =
         Line.Released
           { event_id = Table.Claim.event_id claim
           ; reason = Line.Before_answer_cause.Exit_without_state
           }
       in
       let* table = apply_all fresh.table [ line ] in
       let decision = { lines = [ line ]; table; answer = (); claim_row = Some claim } in
       (match commit t fresh decision with
        | Error error -> Error error
        | Ok (Ok settled) -> Ok settled
        | Ok (Error failure) -> write_failed t failure))
;;

(* The file did not end where the table believed, and nothing was written. *)
let end_moved = function
  | Append_failed { error = Fs_compat.End_offset_mismatch _; cleanup_failure = _ } -> true
  | Append_failed
      { error =
          ( Fs_compat.Incomplete_jsonl_tail
          | Fs_compat.Incomplete_jsonl_tail_truncate_failed _
          | Fs_compat.Existing_jsonl_refused _
          | Fs_compat.Invalid_jsonl_suffix
          | Fs_compat.Negative_expected_end_offset _
          | Fs_compat.Durable_jsonl_append_failed _ )
      ; cleanup_failure = _
      }
  | Io_failed (_ : string) -> false
;;

(* [decide] gets the table and gives a {!decision}. The rows go to the file
   first and to the table only once they are durable, under the lock, with
   cancellation held off so the two do not part. A file that no longer ends
   where the table believes has rows the table does not know and none of
   ours: it is read again and [decide] runs once more on what it holds. *)
let write t decide =
  Eio.Mutex.use_rw ~protect:true t.lock (fun () ->
    let* snapshot = settle t in
    let attempt (snapshot : snapshot) =
      let* decision = decide snapshot.table in
      let* committed = commit t snapshot decision in
      Ok (decision.answer, committed)
    in
    let* answer, committed = attempt snapshot in
    match committed with
    | Ok (_ : snapshot) -> Ok answer
    | Error failure when end_moved failure ->
      (* Nothing of ours reached the file, so no claim is left unsettled. *)
      Atomic.set t.current { snapshot with standing = Unknown_end { unsettled_claim = None } };
      let* fresh = reread t in
      let* answer, committed = attempt fresh in
      (match committed with
       | Ok (_ : snapshot) -> Ok answer
       | Error failure -> write_failed t failure)
    | Error failure -> write_failed t failure)
;;

type receipt =
  | Received_new
  | Duplicate

let receive t (received : Line.received) =
  write t (fun table ->
    match Table.find table received.event_id with
    | Some (_ : Table.entry) -> Ok (unwritten table Duplicate)
    | None ->
      let line = Line.Received received in
      let* table = apply_all table [ line ] in
      Ok { lines = [ line ]; table; answer = Received_new; claim_row = None })
;;

type claimed =
  { claim : claim
  ; received : Line.received
  }

let claim_next t run_id =
  write t (fun table ->
    match Table.take_next table ~run_id with
    | None -> Ok (unwritten table None)
    | Some { Table.line; table; claim; received } ->
      Ok { lines = [ line ]; table; answer = Some { claim; received }; claim_row = Some claim })
;;

(* A write about a claimed message: refused unless [claim] holds it now.
   [row] picks the row from the message as the table has it. *)
let held t claim row =
  write t (fun table ->
    let* entry = Table.holding table claim |> Result.map_error (fun stale -> Stale_claim stale) in
    let line, answer = row entry in
    let* table = apply_all table [ line ] in
    Ok { lines = [ line ]; table; answer; claim_row = None })
;;

let mark_acting t claim =
  held t claim (fun (_ : Table.entry) -> Line.Acting { event_id = Table.Claim.event_id claim }, ())
;;

let answering t claim ~text =
  held t claim (fun (_ : Table.entry) ->
    Line.Answering { event_id = Table.Claim.event_id claim; text }, ())
;;

let answered t claim ~reply_ts =
  held t claim (fun (_ : Table.entry) ->
    Line.Answered { event_id = Table.Claim.event_id claim; reply_ts }, ())
;;

let fail t claim failure =
  held t claim (fun (_ : Table.entry) ->
    Line.Failed { event_id = Table.Claim.event_id claim; reason = Line.Executor failure }, ())
;;

type closed =
  | Put_back
  | Closed_after_acting
  | Already_answering

(* RFC §3.2 step 4 and the exit rule before [answering]: without an [acting]
   row the claim goes back; with one the message is closed. A message the
   table has as [answering] gets no row here: its [answering] append
   reported a failure, yet the row landed, and only [failed] closes it. *)
let close_before_answer t claim cause =
  let event_id = Table.Claim.event_id claim in
  write t (fun table ->
    let* entry = Table.holding table claim |> Result.map_error (fun stale -> Stale_claim stale) in
    let closing line answer =
      let* table = apply_all table [ line ] in
      Ok { lines = [ line ]; table; answer; claim_row = None }
    in
    match entry.state with
    | Table.Answering (_ : claim) -> Ok (unwritten table Already_answering)
    | Table.Acting (_ : claim) ->
      closing (Line.Failed { event_id; reason = Line.After_acting cause }) Closed_after_acting
    | Table.Claimed (_ : claim) | Table.Received | Table.Released _ | Table.Answered | Table.Failed ->
      closing (Line.Released { event_id; reason = cause }) Put_back)
;;

type restart_plan =
  { rerunnable : Line.Event_id.t list
  ; notify : Line.received list
  ; closed_silently : Line.Event_id.t list
  }

let event_ids entries = List.map (fun (entry : Table.entry) -> entry.received.event_id) entries

let on_start t run_id =
  write t (fun table ->
    let* plan =
      Table.restart table ~run_id |> Result.map_error (fun refusal -> Start_refused refusal)
    in
    let closing reason entries =
      List.map (fun (entry : Table.entry) -> entry.order, Line.Failed { event_id = entry.received.event_id; reason }) entries
    in
    let lines =
      closing Line.Restart_after_acting plan.notify
      @ closing Line.Restart_while_answering plan.close_silently
      |> List.sort (fun (a, _) (b, _) -> Int.compare a b)
      |> List.map snd
    in
    let* table = apply_all table lines in
    Ok
      { lines
      ; table
      ; answer =
          { rerunnable = event_ids plan.rerunnable
          ; notify = List.map (fun (entry : Table.entry) -> entry.received) plan.notify
          ; closed_silently = event_ids plan.close_silently
          }
      ; claim_row = None
      })
;;

let joined_thread t ~grant_id ~team_id ~channel_id ~thread_ts =
  Table.joined_thread
    (Atomic.get t.current).table
    ~grant_id
    ~team_id:(Authz_types.Slack_team_id.to_string team_id)
    ~channel_id:(Authz_types.Slack_channel_id.to_string channel_id)
    ~root_ts:thread_ts
;;

let table t = (Atomic.get t.current).table
