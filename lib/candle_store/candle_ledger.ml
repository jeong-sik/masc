(* See candle_ledger.mli. *)

let file_name = "candle-ledger.jsonl"

let path ~base_path =
  Filename.concat
    (Common.masc_dir_from_base_path ~base_path)
    file_name
;;

type view =
  { events : Candle_event.t list
  ; cursor : Fs_compat.Private_jsonl_cursor.t
  }

let events view = view.events
let is_missing view = Fs_compat.Private_jsonl_cursor.is_missing view.cursor

type read_error =
  | Store_failed of
      { path : string
      ; detail : string
      }
  | Row_rejected of
      { path : string
      ; line_number : int
      ; detail : string
      }
  | Locked of { path : string }

let read_error_to_string = function
  | Store_failed { path; detail } ->
    Printf.sprintf "candle ledger %s could not be read: %s" path detail
  | Row_rejected { path; line_number; detail } ->
    Printf.sprintf "candle ledger %s row %d does not read: %s" path line_number detail
  | Locked { path } -> Printf.sprintf "candle ledger %s is locked by another process" path
;;

type 'error update_error =
  | Read_failed of read_error
  | Refused of 'error
  | Event_unwritable of string
  | Write_failed of
      { path : string
      ; detail : string
      }
  | Write_locked of { path : string }

let update_error_to_string refusal_to_string = function
  | Read_failed error -> read_error_to_string error
  | Refused error -> refusal_to_string error
  | Event_unwritable detail ->
    Printf.sprintf "candle ledger event would not read back: %s" detail
  | Write_failed { path; detail } ->
    Printf.sprintf "candle ledger %s could not be written: %s" path detail
  | Write_locked { path } -> Printf.sprintf "candle ledger %s is locked by another process" path
;;

(* The blocking file work runs in a system thread when there is an Eio fiber to
   keep unblocked, and inline when the caller is not under Eio. *)
let run_blocking label operation =
  match Eio.Fiber.is_cancelled () with
  | true | false -> Eio_unix.run_in_systhread ~label operation
  | exception Effect.Unhandled _ -> operation ()
;;

let store_error = Fs_compat.private_jsonl_transaction_error_to_string

(* How a failure of the cursor family bears on a writer. Every failure is named
   here so that a new one in [Fs_compat] fails to compile until it is placed.
   A lock that another process holds is not a round that another writer
   finished: it can last as long as that process wants, so it is reported and
   never retried in a loop. *)
type contention =
  | Lock_held_by_another_process
  | Appended_meanwhile
  | Other_failure

let contention : Fs_compat.private_jsonl_transaction_error -> contention = function
  | Fs_compat.Stable_lock_contended _ -> Lock_held_by_another_process
  | Fs_compat.Cursor_mismatch _ -> Appended_meanwhile
  | Fs_compat.Unexpected_stable_lock_permissions _
  | Fs_compat.Invalid_stable_lock_state _
  | Fs_compat.Unexpected_transaction_file_kind _
  | Fs_compat.Ambiguous_transaction_file_identity _
  | Fs_compat.Transaction_path_binding_changed _
  | Fs_compat.Transaction_content_changed _
  | Fs_compat.Incomplete_transaction_tail _
  | Fs_compat.Invalid_transaction_suffix
  | Fs_compat.Private_jsonl_operation_failed _
  | Fs_compat.Rewrite_stage_failed _
  | Fs_compat.Rewrite_published_durability_unknown _
  | Fs_compat.Transaction_settlement_failed _
  | Fs_compat.Transaction_append_failed _ -> Other_failure
;;

let observe_settlement ~path error =
  Log.Misc.warn
    "candle ledger: descriptor settlement incomplete path=%s detail=%s"
    path
    (store_error error)
;;

(* A row is one JSON line. A complete store ends with a newline, so the piece
   after the last one is empty. *)
module Goal_records = Map.Make (String)

let record_goal (event : Candle_event.t) =
  match event.body with
  | Candle_event.Snapshot s -> Some s.goal_id
  | Candle_event.Payout_owed p -> Some p.goal_id
  | Candle_event.Candidates c | Candle_event.Candidates_fenced c -> Some c.goal_id
  | Candle_event.Candidate_window_held held -> Some held.goal_id
  | Candle_event.Candidate_window_released released -> Some released.goal_id
  | Candle_event.Paid p -> Some p.identity.goal_id
  | Candle_event.Unattributed u -> Some u.goal_id
  | Candle_event.Payout_failed f -> Some f.goal_id
  | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _
  | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ -> None
;;

let remember records event =
  match record_goal event with
  | None -> records
  | Some goal_id ->
    let reversed = match Goal_records.find_opt goal_id records with
      | Some events -> events | None -> [] in
    Goal_records.add goal_id (event :: reversed) records
;;

(* A settlement is admitted under today's rules when it enters the ledger
   ([Append]), and read back against the candidate list recorded when it was
   written ([Replay]). Re-deciding that list under a later rule would make one
   old row unreadable for every Goal. *)
type admission =
  | Append
  | Replay

(* Payout admission depends only on the same Goal's preceding records. Keep
   their file order without rescanning unrelated payouts and purchases. *)
let validate_record ~admission records (event : Candle_event.t) =
  let verdict = match event.body with
    | Candle_event.Paid _ | Candle_event.Unattributed _ | Candle_event.Payout_failed _
    | Candle_event.Candidates _ | Candle_event.Candidates_fenced _ | Candle_event.Candidate_window_held _
    | Candle_event.Candidate_window_released _
    | Candle_event.Payout_owed _ ->
      let preceding = match record_goal event with
        | None -> []
        | Some goal_id ->
          match Goal_records.find_opt goal_id records with
          | None -> [] | Some reversed -> List.rev reversed in
      (match admission with
       | Append -> Candle_payout.validate_record preceding event.body
       | Replay -> Candle_payout.validate_replay preceding event.body)
    | Candle_event.Snapshot _
    | Candle_event.Half_life_set _ | Candle_event.Equipped _ | Candle_event.Purchased _
    | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ -> Ok () in
  Result.map (fun () -> remember records event) verdict
;;

let parse_rows ~path bytes =
  let rec go line_number records acc = function
    | [] | [ "" ] -> Ok (List.rev acc)
    | line :: rest ->
      (match Candle_event.of_line line with
       | Ok event ->
         (match validate_record ~admission:Replay records event with
          | Ok records -> go (line_number + 1) records (event :: acc) rest
          | Error detail -> Error (Row_rejected { path; line_number; detail }))
       | Error detail -> Error (Row_rejected { path; line_number; detail }))
  in
  go 1 Goal_records.empty [] (String.split_on_char '\n' bytes)
;;

type snapshot_outcome =
  | Snapshot_read of Fs_compat.private_jsonl_snapshot
  | Snapshot_locked
  | Snapshot_changed of string
  | Snapshot_failed of string

let snapshot_outcome ~path result =
  match Fs_compat.private_jsonl_snapshot_success_receipt result with
  | Error error ->
    (match contention error with
     | Lock_held_by_another_process -> Snapshot_locked
     | Appended_meanwhile -> Snapshot_changed (store_error error)
     | Other_failure -> Snapshot_failed (store_error error))
  | Ok { Fs_compat.value; settlement_error } ->
    Option.iter (observe_settlement ~path) settlement_error;
    Snapshot_read value
;;

let parsed_rows_cache_mu = Stdlib.Mutex.create ()
let parsed_rows_cache : (string, string * Candle_event.t list) Hashtbl.t = Hashtbl.create 8
let parsed_rows_cache_max = 16

let parse_rows_cached ~path bytes =
  let cached =
    Stdlib.Mutex.protect parsed_rows_cache_mu (fun () ->
      match Hashtbl.find_opt parsed_rows_cache path with
      | Some (prev_bytes, events) when String.equal prev_bytes bytes -> Some events
      | Some _ | None -> None)
  in
  match cached with
  | Some events -> Ok events
  | None ->
    (match parse_rows ~path bytes with
     | Ok events as ok ->
       Stdlib.Mutex.protect parsed_rows_cache_mu (fun () ->
         if Hashtbl.length parsed_rows_cache >= parsed_rows_cache_max then
           Hashtbl.clear parsed_rows_cache;
         Hashtbl.replace parsed_rows_cache path (bytes, events));
       ok
     | Error _ as err -> err)
;;

let view_of_snapshot ~path (snapshot : Fs_compat.private_jsonl_snapshot) =
  Result.map
    (fun events -> { events; cursor = snapshot.cursor })
    (parse_rows_cached ~path snapshot.bytes)
;;

let view_of_outcome ~path = function
  | Snapshot_read snapshot -> view_of_snapshot ~path snapshot
  | Snapshot_locked -> Error (Locked { path })
  | Snapshot_changed detail | Snapshot_failed detail -> Error (Store_failed { path; detail })
;;

let read_outcome ~path =
  run_blocking "candle-ledger-read" (fun () ->
    snapshot_outcome
      ~path
      (Fs_compat.read_private_jsonl_durable_locked_result path ~after:None))
;;

let read ~base_path =
  let path = path ~base_path in
  view_of_outcome ~path (read_outcome ~path)
;;

let recover_at_start ~base_path =
  let path = path ~base_path in
  view_of_outcome
    ~path
    (run_blocking "candle-ledger-recover" (fun () ->
       snapshot_outcome ~path (Fs_compat.recover_private_jsonl_durable_locked_result path)))
;;

type reader =
  { position : Fs_compat.Private_jsonl_cursor.t option
  ; pending_row : string list
  ; next_line : int
  ; goal_records : Candle_event.t list Goal_records.t
  }

let reader = { position = None; pending_row = []; next_line = 1; goal_records = Goal_records.empty }

type read_chunk =
  | More of reader * (int * Candle_event.t) list
  | At_tip of reader * (int * Candle_event.t) list
  | Source_changed

let reader_matches_file ~base_path reader =
  let path = path ~base_path in
  match reader.position with
  | None -> Ok false
  | Some cursor ->
    run_blocking "candle-ledger-check-tip" (fun () ->
      match Unix.lstat path with
      | stats -> Ok (Fs_compat.Private_jsonl_cursor.matches_regular_stats cursor stats)
      | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
        Ok (Fs_compat.Private_jsonl_cursor.is_missing cursor)
      | exception Unix.Unix_error (error, _, _) ->
        Error (Store_failed { path; detail = Unix.error_message error }))
;;

let reader_chunk_bytes = 256 * 1024

let stream_lines ~path (state : reader) bytes =
  let rec advance state rows = function
    | [] -> Ok (state, List.rev rows)
    | [ tail ] ->
      let pending_row =
        if String.equal tail "" then state.pending_row else tail :: state.pending_row
      in
      Ok ({ state with pending_row }, List.rev rows)
    | line :: rest ->
      let line =
        match state.pending_row with
        | [] -> line
        | parts -> String.concat "" (List.rev (line :: parts))
      in
      let line_number = state.next_line in
      let decoded =
        Result.bind (Candle_event.of_line line) (fun event ->
          Result.map (fun records -> event, records)
            (validate_record ~admission:Replay state.goal_records event))
      in
      (match decoded with
       | Error detail -> Error (Row_rejected { path; line_number; detail })
       | Ok (event, goal_records) ->
         advance
           { state with pending_row = []; next_line = line_number + 1; goal_records }
           ((line_number, event) :: rows)
           rest)
  in
  advance state [] (String.split_on_char '\n' bytes)
;;

let read_chunk ~base_path state =
  let path = path ~base_path in
  let raw =
    run_blocking "candle-ledger-chunk" (fun () ->
      Fs_compat.read_private_jsonl_durable_locked_chunk_result
        path ~after:state.position ~max_bytes:reader_chunk_bytes)
  in
  match snapshot_outcome ~path raw with
  | Snapshot_changed _ -> Ok Source_changed
  | Snapshot_locked -> Error (Locked { path })
  | Snapshot_failed detail -> Error (Store_failed { path; detail })
  | Snapshot_read snapshot ->
    let position = Some snapshot.cursor in
    let at_tip = String.length snapshot.bytes < reader_chunk_bytes in
    stream_lines ~path { state with position } snapshot.bytes
    |> Result.map (fun (state, rows) ->
      if at_tip then At_tip (state, rows) else More (state, rows))
;;

type append_outcome =
  | Appended
  | Appended_after_another_writer
  | Append_locked
  | Append_failed of string

let append ~path cursor suffix =
  run_blocking "candle-ledger-append" (fun () ->
    match
      Fs_compat.private_jsonl_cursor_success_receipt
        (Fs_compat.append_private_jsonl_durable_locked_at_cursor_result
           path
           ~expected:cursor
           suffix)
    with
    | Ok { Fs_compat.value = _; settlement_error } ->
      Option.iter (observe_settlement ~path) settlement_error;
      Appended
    | Error error ->
      (match contention error with
       | Appended_meanwhile -> Appended_after_another_writer
       | Lock_held_by_another_process -> Append_locked
       | Other_failure -> Append_failed (store_error error)))
;;

let encode ~preceding events =
  let rec go records lines = function
    | [] -> Ok (String.concat "" (List.rev_map (fun line -> line ^ "\n") lines))
    | (event : Candle_event.t) :: rest ->
      let arithmetic = match event.body with
        | Candle_event.Paid payment -> Candle_payment.validate_for_append payment
        | Candle_event.Snapshot _ | Candle_event.Payout_owed _ | Candle_event.Candidates _ | Candle_event.Candidates_fenced _
        | Candle_event.Candidate_window_held _ | Candle_event.Candidate_window_released _
        | Candle_event.Unattributed _ | Candle_event.Payout_failed _
        | Candle_event.Half_life_set _ | Candle_event.Purchased _ | Candle_event.Equipped _
        | Candle_event.Granted _ | Candle_event.Gifted _ | Candle_event.Gifted_item _ -> Ok () in
      Result.bind arithmetic (fun () ->
        Result.bind (validate_record ~admission:Append records event) (fun records ->
          Result.bind (Candle_event.to_line event) (fun line ->
            go records (line :: lines) rest)))
  in
  go (List.fold_left remember Goal_records.empty preceding) [] events
;;

type 'a update_attempt = Updated of 'a | Changed

let append_observer : (Candle_event.t list -> unit) Atomic.t = Atomic.make (fun _ -> ())
let install_append_observer observer = Atomic.set append_observer observer

let update_once ~base_path decide =
  let path = path ~base_path in
  match view_of_outcome ~path (read_outcome ~path) with
  | Error error -> Error (Read_failed error)
  | Ok view ->
    (match decide view with
     | Error error -> Error (Refused error)
     | Ok ([], result) -> Ok (Updated result)
     | Ok ((_ :: _ as events), result) ->
       (match encode ~preceding:view.events events with
        | Error detail -> Error (Event_unwritable detail)
        | Ok suffix ->
          (* A failed durable append can still have reached the file, so its
             readers are told as for a committed one. Another writer's append
             and a held lock wrote nothing of these events. *)
          let observe () = (Atomic.get append_observer) events in
          (match append ~path view.cursor suffix with
           | Appended -> observe (); Ok (Updated result)
           | Appended_after_another_writer -> Ok Changed
           | Append_locked -> Error (Write_locked { path })
           | Append_failed detail -> observe (); Error (Write_failed { path; detail }))))
;;

let rec update ~base_path decide =
  match update_once ~base_path decide with
  | Ok (Updated result) -> Ok result
  | Ok Changed -> update ~base_path decide
  | Error error -> Error error
;;
