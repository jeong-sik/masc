(* Goal store — shared planning goals with a dedicated lifecycle phase.
   [phase] is the only persisted lifecycle representation.

   The store is read through one closed sum, [source]. A store this
   build cannot read is [Unavailable], carrying the reason, the state of the
   .last-good mirror and the operator's next step; it never reads as an empty
   state. The only empty state is [Uninitialized]: neither goals.json nor its
   mirror exists. 2026-09-08 (#34459) 97 goals read as 0 for 7h29m because
   the reader folded a decode failure into a default state. *)

include Goal_document

open Result.Syntax

type rollup = {
  active_count : int;
  verifying_count : int;
  awaiting_confirmation_count : int;
  done_count : int;
  dropped_count : int;
  paused_count : int;
  blocked_count : int;
}
[@@deriving yojson]

let goals_filename = Workspace_goal_membership.goals_filename
let goals_path = Workspace_goal_membership.goals_path

let goals_recovery_path config =
  goals_path config ^ Common.recovery_mirror_suffix

let goal_events_filename = Masc_entry.(name Goal_events)

let goal_events_path config =
  Filename.concat (Workspace_utils.masc_dir config) goal_events_filename

let ensure_dirs config =
  Workspace_utils.mkdir_p (Workspace_utils.masc_dir config)

(* The one empty state this module constructs. Its only call is the first
   write on an [Uninitialized] store; no reader
   builds it. *)
let default_state : unit -> state = fun () ->
  { version = 1; updated_at = Masc_domain.now_iso (); goals = []; pending_events = [];
    measurement_revision_bound = None }

(* With no prior certificate, the loaded version itself is a conservative
   upper bound. A non-measurement write carries it forward, including an ACK
   or deletion that owns a revision without emitting a ledger event. *)
let measurement_bound (state : state) =
  match state.measurement_revision_bound with
  | Some bound -> bound
  | None -> state.version

(* {1 Source} *)

type source =
  | Uninitialized
  | Available of state
  | Unavailable of unavailable

(* The value itself is defined in masc_types ([Goal_store_unavailable]) so
   the task-creation contract below this library can carry it; the manifest
   re-export keeps every constructor addressable as [Goal_store.X]. *)
and unavailable = Goal_store_unavailable.t =
  { file : string
  ; reason : reason
  ; mirror : mirror_status
  ; reset_step : reset_step
  }

and nonregular_kind = Goal_store_unavailable.nonregular_kind =
  | Nonregular_directory
  | Nonregular_character_device
  | Nonregular_block_device
  | Nonregular_symbolic_link
  | Nonregular_fifo
  | Nonregular_socket

and reason = Goal_store_unavailable.reason =
  | Missing_after_init
  | Unreadable of Unix.error
  | Nonregular of nonregular_kind
  | Not_json of string
  | Schema_rejected of { field : string; detail : string }

and mirror_status = Goal_store_unavailable.mirror_status =
  | Mirror_absent
  | Mirror_unreadable of Unix.error
  | Mirror_nonregular of nonregular_kind
  | Mirror_decodes of { goal_count : int; updated_at : string }
  | Mirror_rejected of reason

and reset_step = Goal_store_unavailable.reset_step =
  | Repair_field of string
  | Reset_goal_store
  | Restore_permission
  | Inspect_path

type lookup =
  | Goal_found of goal
  | Goal_absent
  | Store_unavailable of unavailable

(* An I/O failure is not evidence that resetting the store is appropriate. *)
let reset_step_of_reason = function
  | Schema_rejected { field; _ } -> Repair_field field
  | Unreadable error -> if error = Unix.EACCES then Restore_permission else Inspect_path
  | Nonregular _ -> Inspect_path
  | Missing_after_init -> Reset_goal_store
  | Not_json _ -> Reset_goal_store

let unavailable_to_string = Goal_store_unavailable.to_string

(* {2 Reading a file with its errno}

   The shared read chain ([Workspace_utils.read_json_doc] →
   [Safe_ops.read_file_result] → [Fs_compat.load_file]) renders every read
   failure to a sentence, so [Unreadable of Unix.error] cannot come out of it.
   The store opens the file itself. The read is inline on the calling
   fiber: goals.json holds the current set only (97 rows ≈ 40 KB on
   2026-09-08), well under the reads that measured on the main domain
   (RFC main-domain-scheduler-latency §8.8). *)

type file_read =
  | File_absent
  | File_unreadable of Unix.error
  | File_nonregular of nonregular_kind
  | File_bytes of string

let read_chunk_bytes = 65536

let rec missing_parent_result path : file_read =
  match Unix.lstat path with
  | stat ->
      if stat.Unix.st_kind = Unix.S_LNK then
        (match Unix.stat path with
         | target -> if target.Unix.st_kind = Unix.S_DIR then File_absent else File_unreadable Unix.ENOTDIR
         | exception Unix.Unix_error (error, _, _) -> File_unreadable error)
      else if stat.Unix.st_kind = Unix.S_DIR then File_absent
      else File_unreadable Unix.ENOTDIR
  | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      let parent = Filename.dirname path in
      if String.equal parent path then File_unreadable Unix.ENOENT
      else missing_parent_result parent
  | exception Unix.Unix_error (error, _, _) -> File_unreadable error

let read_path_error path error : file_read =
  if error = Unix.ENOENT then
      (* A dangling symlink is an existing entry, not an uninitialized store.
         A concurrent creation between the failed lookup and lstat is also
         not safe to classify as absent. *)
      (match Unix.lstat path with
       | _ -> File_unreadable Unix.ENOENT
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> missing_parent_result (Filename.dirname path)
       | exception Unix.Unix_error (error, _, _) -> File_unreadable error)
  else File_unreadable error

let unsupported_kind = function
  | Unix.S_REG -> None
  | Unix.S_DIR -> Some Nonregular_directory
  | Unix.S_CHR -> Some Nonregular_character_device
  | Unix.S_BLK -> Some Nonregular_block_device
  | Unix.S_LNK -> Some Nonregular_symbolic_link
  | Unix.S_FIFO -> Some Nonregular_fifo
  | Unix.S_SOCK -> Some Nonregular_socket

let read_file path : file_read =
  (* Follow links to regular files as before. Check the opened descriptor as
     well, since the path can change after [stat]. [O_NONBLOCK] prevents a
     replacement FIFO from waiting for a writer during [open], but that open
     can still wake a FIFO writer. It does not make opening an arbitrary
     device safe if the path changes to one. *)
  match Unix.stat path with
  | exception Unix.Unix_error (error, _, _) -> read_path_error path error
  | stat ->
      (match unsupported_kind stat.Unix.st_kind with
       | Some kind -> File_nonregular kind
       | None ->
           match Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 with
           | exception Unix.Unix_error (error, _, _) -> read_path_error path error
           | fd ->
               Fun.protect
                 ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
                 (fun () ->
                   match Unix.fstat fd with
                   | exception Unix.Unix_error (error, _, _) -> File_unreadable error
                   | opened ->
                       match unsupported_kind opened.Unix.st_kind with
                       | Some kind -> File_nonregular kind
                       | None ->
                           let buffer = Buffer.create read_chunk_bytes in
                           let chunk = Bytes.create read_chunk_bytes in
                           let rec drain () =
                             match Unix.read fd chunk 0 read_chunk_bytes with
                             | 0 -> File_bytes (Buffer.contents buffer)
                             | count ->
                                 Buffer.add_subbytes buffer chunk 0 count;
                                 drain ()
                             | exception Unix.Unix_error (Unix.EINTR, _, _) -> drain ()
                             | exception Unix.Unix_error (error, _, _) -> File_unreadable error
                           in
                           drain ()))

let decode_bytes bytes : (state, reason) result =
  match Yojson.Safe.from_string bytes with
  | exception Yojson.Json_error detail -> Error (Not_json detail)
  | json ->
      (match state_of_yojson json with
       | Ok state -> Ok state
       | Error { field; detail } -> Error (Schema_rejected { field; detail }))

module Goal_id_map = Map.Make (String)

type prepared_state = {
  state : state;
  goals_by_id : goal Goal_id_map.t;
  sorted_goals : goal list;
}

let sort_goals goals =
  (* Sort key is [(priority asc, updated_at desc)]. *)
  List.sort
    (fun left right ->
      let by_priority = Int.compare left.priority right.priority in
      if by_priority <> 0 then
        by_priority
      else
        String.compare right.updated_at left.updated_at)
    goals

let prepare_state (state : state) : prepared_state =
  let goals_by_id =
    List.fold_left
      (fun acc (goal : goal) ->
        (* Preserve first-row precedence so [Goal_id_map.find_opt] agrees with
           [find_goal_in] when [state.goals] contains duplicate goal IDs. *)
        Goal_id_map.update
          goal.id
          (function
            | Some existing -> Some existing
            | None -> Some goal)
          acc)
      Goal_id_map.empty
      state.goals
  in
  { state; goals_by_id; sorted_goals = sort_goals state.goals }

let kept_goals : prepared_state File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:16 ()

(* The mirror is evidence of how far the primary drifted, never state: a
   mirror that decodes is reported with its size and stamp and is not
   served. *)
let mirror_status_of_read = function
  | File_absent -> Mirror_absent
  | File_unreadable error -> Mirror_unreadable error
  | File_nonregular kind -> Mirror_nonregular kind
  | File_bytes bytes ->
      (match decode_bytes bytes with
       | Ok state ->
           Mirror_decodes
             { goal_count = List.length state.goals; updated_at = state.updated_at }
       | Error reason -> Mirror_rejected reason)

let make_unavailable config ~reason ~mirror =
  let reset_step = match mirror with
    | Mirror_unreadable _ | Mirror_nonregular _ -> Inspect_path
    | Mirror_absent | Mirror_decodes _ | Mirror_rejected _ -> reset_step_of_reason reason in
  { file = goals_path config; reason; mirror; reset_step }

let load_prepared_source config =
  let path = goals_path config in
  let decode () =
    match read_file path with
    | File_absent -> Error Missing_after_init
    | File_unreadable error -> Error (Unreadable error)
    | File_nonregular kind -> Error (Nonregular kind)
    | File_bytes bytes -> Result.map prepare_state (decode_bytes bytes)
  in
  match File_version_cache.Strict.load_regular kept_goals path ~decode with
  | Ok prepared -> `Available prepared
  | Error reason ->
      (match reason, mirror_status_of_read (read_file (goals_recovery_path config)) with
       | Missing_after_init, Mirror_absent -> `Uninitialized
       | ( Missing_after_init
         , ((Mirror_unreadable _ | Mirror_nonregular _ | Mirror_decodes _ | Mirror_rejected _) as mirror) )
       | (Unreadable _ | Nonregular _ | Not_json _ | Schema_rejected _), mirror ->
         `Unavailable (make_unavailable config ~reason ~mirror))

(* Only opens and reads: no directory creation, rename, write, delete or log
   line. A primary that decodes is [Available] without the mirror being
   opened at all. *)
let load_source config : source =
  match load_prepared_source config with
  | `Uninitialized -> Uninitialized
  | `Unavailable u -> Unavailable u
  | `Available prepared -> Available prepared.state

let find_goal config ~goal_id : lookup =
  match load_prepared_source config with
  | `Uninitialized -> Goal_absent
  | `Unavailable u -> Store_unavailable u
  | `Available prepared ->
      (match Goal_id_map.find_opt goal_id prepared.goals_by_id with
       | Some goal -> Goal_found goal
       | None -> Goal_absent)

type creation_row = Creation_absent | Creation_found of goal | Creation_ambiguous

let creation_row goals goal_id =
  let rec scan found = function
    | [] -> found
    | (goal : goal) :: rest ->
        if not (String.equal (String.trim goal.id) goal_id) then scan found rest
        else match found with
          | Creation_absent when String.equal goal.id goal_id -> scan (Creation_found goal) rest
          | Creation_absent | Creation_found _ | Creation_ambiguous -> Creation_ambiguous
  in
  scan Creation_absent goals

let read_creation config ~goal_id =
  match load_source config with
  | Unavailable reason -> Error reason
  | Uninitialized -> Ok Creation_absent
  | Available state -> Ok (creation_row state.goals goal_id)

(* {1 Writing} *)

(* The local JSON writer publishes by rename, which replaces a final symlink
   rather than updating its target. Preserve an observed mirror link. *)
let refuse_symlink_replacement path =
  match Unix.lstat path with
  | stat ->
      if stat.Unix.st_kind = Unix.S_LNK then
        Error (Printf.sprintf "refusing to replace symbolic link: %s" path)
      else Ok ()
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (error, _, _) ->
      Error (Printf.sprintf "cannot inspect %s: %s" path (Unix.error_message error))

type projection_effect = Projection_changed | Projection_unchanged

let notify_projection_change config =
  try
    (Atomic.get Workspace_hooks.on_goal_projection_mutation_fn)
      ~base_path:config.Workspace_utils.base_path
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn ->
      Log.Misc.error "goal_store: projection observer failed for %s: %s"
        config.base_path (Printexc.to_string exn)

let projection_source_changed config =
  Goal_projection_generation.advance ();
  notify_projection_change config

let publish_state ~after_primary_commit ~projection_effect config state =
  ensure_dirs config;
  let* json =
    Workspace_utils.readable_json ~read:validate_state_json (state_to_yojson state)
  in
  (* [load_source] reads the local primary for every workspace backend. Publish
     to that same authority through the shared encoder and atomic writer. *)
  let* () = Workspace_utils.write_json_local (goals_path config) json in
  Goal_projection_generation.advance ();
  after_primary_commit ();
  (match projection_effect with
   | Projection_changed -> notify_projection_change config
   | Projection_unchanged -> ());
  (match
     let mirror = goals_recovery_path config in
     let* () = refuse_symlink_replacement mirror in
     Workspace_utils.write_json_local mirror json
   with
   | Ok () -> ()
   | Error msg ->
     Log.Misc.warn
       "goal_store: primary goals.json committed; recovery mirror write failed for %s: %s"
       (goals_recovery_path config)
       msg);
  Ok ()

(* A verifier or an assignment may have yielded long enough for a
   different writer to take over. Validate ownership under the same
   fence as the primary replacement and the recovery copy. *)
let write_state_with_effect ?(after_primary_commit=Fun.id) ~projection_effect config state =
  match Workspace_utils.commit_under_held_lease config (goals_path config)
          (fun () -> publish_state ~after_primary_commit ~projection_effect config state) with
  | Ok result -> result
  | Error refusal -> Error (Workspace_utils.lease_commit_refusal_to_string refusal)

let write_state_result config state =
  write_state_with_effect ~projection_effect:Projection_changed config state

let write_state config state =
  match write_state_result config state with
  | Ok () -> ()
  | Error msg ->
    Log.Misc.warn "goal_store.write_state failed for %s: %s"
      (goals_path config)
      msg

let now_ms () =
  int_of_float (Time_compat.now () *. 1000.0)

(* The suffix separates goals minted in the same millisecond, so it is not
   derived from a clock value: two clock hashes taken that close are nearly the
   same. [Random_id] is the entropy source the rest of the tree uses; take 4
   bytes from it. *)
let gen_goal_id () =
  Printf.sprintf "goal-%d-%s" (now_ms ()) (Random_id.hex ~bytes:4)

let replace_goal goals updated =
  List.map (fun goal -> if String.equal goal.id updated.id then updated else goal) goals

type delete_goal_outcome =
  | Deleted
  | Deleted_with_orphaned_links of string

type delete_goal_error =
  | Unknown_goal of string
  | Ambiguous_goal of string
  | Store_unavailable of unavailable
  | Persistence_failed of string

let delete_goal_error_to_string = function
  | Unknown_goal msg -> msg
  | Ambiguous_goal goal_id -> "goal ID has multiple rows: " ^ goal_id
  | Store_unavailable u -> unavailable_to_string u
  | Persistence_failed msg -> "goal persistence failed: " ^ msg

type goal_reference_error =
  | Goal_source_unavailable of unavailable
  | Goal_lock_failed of Masc_domain.masc_error
  | Goal_missing of string

(* Defined after [lookup] and [delete_goal_error] on purpose: a bare
   [Store_unavailable] resolves to this type, and the two functions that
   build the other two annotate their result. *)
type write_error =
  | Store_unavailable of unavailable
  | Goal_not_found of string
  | Goal_identity_ambiguous of string
  | Rejected of string
  | Persist_failed of string

let write_error_to_string = function
  | Store_unavailable u -> unavailable_to_string u
  | Goal_not_found goal_id -> "goal not found: " ^ goal_id
  | Goal_identity_ambiguous goal_id -> "goal ID has multiple rows: " ^ goal_id
  | Rejected detail -> detail
  | Persist_failed detail -> "goal persistence failed: " ^ detail

type goal_row_match = No_goal_row | One_goal_row of goal | Multiple_goal_rows

(* Callers use this classification after the document decoder has rejected
   duplicate JSON members, to detect multiple decoded rows with one ID. *)
let classify_goal_rows goals goal_id =
  match List.filter (fun (goal : goal) -> String.equal goal.id goal_id) goals with
  | [] -> No_goal_row
  | [goal] -> One_goal_row goal
  | _ :: _ :: _ -> Multiple_goal_rows

(* The caller must hold the Goal lock. *)
let unique_goal_in goals goal_id =
  match classify_goal_rows goals goal_id with
  | No_goal_row -> Ok None
  | One_goal_row goal -> Ok (Some goal)
  | Multiple_goal_rows -> Error (Goal_identity_ambiguous goal_id)

(* Goal membership and the dependent commit share the Goal lock. Callbacks
   may acquire backlog then link locks, never re-enter the Goal store. *)
let with_existing_goals config ~goal_ids f =
  match goal_ids with
  | [] -> Ok (f ())
  | first_id :: _ ->
    (match Workspace_utils.with_file_lock_r config (goals_path config) (fun () ->
      match load_prepared_source config with
      | `Unavailable u -> Error (Goal_source_unavailable u)
      | `Uninitialized -> Error (Goal_missing first_id)
      | `Available prepared ->
        match List.find_opt
          (fun id -> not (Goal_id_map.mem id prepared.goals_by_id))
          goal_ids with
        | Some id -> Error (Goal_missing id)
        | None -> Ok (f ())) with
     | Ok result -> result
     | Error error -> Error (Goal_lock_failed error))

type assignable_goal_error =
  | Assignment_source_unavailable of unavailable
  | Assignment_lock_failed of Masc_domain.masc_error
  | Assignment_goal_missing of string
  | Assignment_goal_ambiguous of string
  | Assignment_goal_closed of { goal_id : string; phase : Goal_phase.t }

(* Assignment and Task creation must recheck every row under the same lock
   held through the link write. A map lookup loses duplicate rows and misses
   whitespace aliases. *)
let with_assignable_goals config ~goal_ids f =
  match goal_ids with
  | [] -> Ok (f ())
  | first_id :: _ ->
    (match Workspace_utils.with_file_lock_r config (goals_path config) (fun () ->
      match load_prepared_source config with
      | `Unavailable u -> Error (Assignment_source_unavailable u)
      | `Uninitialized -> Error (Assignment_goal_missing first_id)
      | `Available prepared ->
        let rec first_rejection = function
          | [] -> None
          | goal_id :: remaining ->
            (match creation_row prepared.state.goals goal_id with
             | Creation_absent -> Some (Assignment_goal_missing goal_id)
             | Creation_found goal ->
               if Goal_phase.accepts_task goal.phase then first_rejection remaining
               else Some (Assignment_goal_closed { goal_id; phase = goal.phase })
             | Creation_ambiguous -> Some (Assignment_goal_ambiguous goal_id))
        in
        (match first_rejection goal_ids with
         | Some error -> Error error
         | None -> Ok (f ()))) with
     | Ok result -> result
     | Error error -> Error (Assignment_lock_failed error))

let with_assignable_goal config ~goal_id f =
  with_assignable_goals config ~goal_ids:[goal_id] f

type 'a state_commit = {
  next_state : state;
  value : 'a;
}

(* Rejection leaves an uninitialized store without a file. An accepted plan
   always commits, including upserts that preserve every editable field. *)
let commit_state config prepare =
  Workspace_utils.with_file_lock config (goals_path config) (fun () ->
      let current : (state, write_error) result =
        match load_source config with
        | Unavailable u -> Error (Store_unavailable u)
        (* The first write creates the store; nothing writes an empty state
           ahead of it. *)
        | Uninitialized -> Ok (default_state ())
        | Available state -> Ok state
      in
      let* state = current in
      let* { next_state; value } = prepare state in
      match write_state_result config next_state with
      | Ok () -> Ok value
      | Error detail -> Error (Persist_failed detail))

(* The intents a commit adds to the outbox, in order. The store fills each
   row from the Goal before and after this commit, so a phase row names the
   phases that actually moved. *)
let pending_rows ~previous_measurement_bound ~previous (updated : goal) ~revision ~now rows =
  let rec encode acc = function
    | [] -> Ok (List.rev acc)
    | row :: rest ->
        (match Goal_event_row.encode ~previous_measurement_bound ~previous updated row with
         | Error detail -> Error (Rejected detail)
         | Ok (kind, payload) ->
             (* The checks below judge the row in the form goals.json keeps,
                which is the form the ledger pass reads it in. *)
             let payload = Safe_ops.sanitize_json_utf8 payload in
             let event_id = match row with
               | Goal_event_row.Measured { measurement_id; _ } -> measurement_id
               | Phase_changed _ | Proof_reopened _ | Criterion_reviewed _ -> Random_id.hex ~bytes:16 in
             let event = {event_id; goal_id=updated.id; store_revision=revision;
                          recorded_at=now; kind; payload} in
             let* () = match kind with
               | Measured | Criterion_reviewed ->
                   (match Goal_event_row.commit_evidence event with
                    | Ok (Measurement_write _ | Other_goal_write) -> Ok ()
                    | Ok Supporting_row -> Error (Rejected "expected a measurement or review")
                    | Error detail -> Error (Rejected detail))
               | Created | Updated | Phase | Edited | Proof_reopened -> Ok () in
             encode (event :: acc) rest)
  in
  match rows with
  | [] | [_] -> encode [] rows
  | _ :: _ :: _ ->
      let measured = function
        | Goal_event_row.Measured _ -> true
        | Phase_changed _ | Proof_reopened _ | Criterion_reviewed _ -> false in
      if List.exists measured rows then
        Error (Rejected "a measurement must own a separate Goal revision")
      else encode [] rows

let transact_goal_with_input_state ?effects ?on_primary_commit config ~goal_id f =
  Workspace_utils.with_file_lock config (goals_path config) (fun () ->
      let loaded : (goal * state, write_error) result =
        match load_source config with
        | Unavailable u -> Error (Store_unavailable u)
        | Uninitialized -> Error (Goal_not_found goal_id)
        | Available state ->
          (match unique_goal_in state.goals goal_id with
           | Error error -> Error error
           | Ok None -> Error (Goal_not_found goal_id)
           | Ok (Some goal) -> Ok (goal, state))
      in
      let* current, state = loaded in
      match f state current with
      | Error detail -> Error (Rejected detail)
      | Ok (updated, result) ->
        if not (String.equal updated.id current.id) then
          Error (Rejected "goal transaction cannot replace goal identity")
        else
          let now = Masc_domain.now_iso () in
          let changed = updated <> current in
          let updated = if changed then { updated with updated_at = now } else current in
          let rows = match effects with None -> [] | Some make -> make updated result in
          match changed, rows with
          | false, [] -> Ok (current, result)
          | true, _ | false, _ :: _ ->
            let revision = state.version + 1 in
            let previous_measurement_bound = measurement_bound state in
            let* events = pending_rows ~previous_measurement_bound ~previous:current updated ~revision ~now rows in
            let measured = List.exists (fun (event : pending_event) -> event.kind = Measured) events in
            let next =
              { version = revision
              ; updated_at = now
              ; goals = if changed then replace_goal state.goals updated else state.goals
              ; pending_events = state.pending_events @ events
              ; measurement_revision_bound = Some (if measured then revision else previous_measurement_bound)
              } in
            let projection_effect =
              if changed || measured
              then Projection_changed else Projection_unchanged in
            let after_primary_commit () = Option.iter (fun notify -> notify updated result) on_primary_commit in
            (match write_state_with_effect ~after_primary_commit ~projection_effect config next with
             | Ok () -> Ok (updated, result)
             | Error detail -> Error (Persist_failed detail)))

(* Only the interval between the two primary writes and the acknowledgement
   needs reconciliation. The Goal lock also orders us against outbox flushes. *)
let criterion_review_recorded config ~(state : state) ~goal_id ~request_id
    ~criterion_revision verdict =
  let matches payload = Json_util.get_string payload "request_id" = Some request_id in
  let verify found (event : pending_event) =
    if event.kind <> Criterion_reviewed || not (matches event.payload) then Ok found
    else
      let* same = Goal_event_row.review_matches ~request_id ~criterion_revision
          verdict event.payload in
      if found then Error ("Duplicate Goal review request: " ^ request_id)
      else if not (same && String.equal goal_id event.goal_id) then
        Error ("Conflicting Goal review request: " ^ request_id)
      else Ok true in
  let* queued = List.fold_left (fun acc event ->
    let* found = acc in verify found event) (Ok false) state.pending_events in
  if queued then Ok true else
  let inspect acc line =
    let* found = acc in
    if String.trim line = "" then Ok found else
    match Yojson.Safe.from_string line with
    | exception Yojson.Json_error detail -> Error ("Unreadable Goal ledger row: " ^ detail)
    | json ->
      (match Json_util.assoc_member_opt "payload" json with
       | Some payload when matches payload
           && Json_util.get_string json "event_type" = Some (event_kind_to_string Criterion_reviewed) ->
         let* event = pending_event_of_yojson json
           |> Result.map_error (fun (error : schema_rejection) -> error.detail) in
         verify found event
       | Some _ | None -> Ok found) in
  match Fs_compat.fold_private_jsonl_locked_result (goal_events_path config)
          ~init:(Ok false) ~f:inspect with
  | Fs_compat.Private_file_succeeded Fs_compat.Private_jsonl_fold.Missing -> Ok false
  | Fs_compat.Private_file_succeeded (Present {value; _}) -> value
  | Fs_compat.Private_file_succeeded_with_cleanup_failure _ ->
    Error "Goal ledger read could not be finalized"
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure {error; _} ->
    (match error with
     | Fs_compat.Private_jsonl_fold.Snapshot_changed -> Error "Goal ledger changed during review recovery"
     | Read_error detail -> Error (Fs_compat.Private_jsonl_rows.error_to_string detail))

let transact_goal ?effects ?on_primary_commit config ~goal_id f =
  transact_goal_with_input_state ?effects ?on_primary_commit config ~goal_id (fun _ goal -> f goal)

let delete_goal config ~goal_id : (delete_goal_outcome, delete_goal_error) result =
  Workspace_utils.with_file_lock config (goals_path config)
    (fun () : (delete_goal_outcome, delete_goal_error) result ->
      let deleted : (unit, delete_goal_error) result =
        match load_source config with
        | Unavailable u -> Error (Store_unavailable u)
        | Uninitialized -> Error (Unknown_goal "Goal not found")
        | Available state ->
          (match classify_goal_rows state.goals goal_id with
          | No_goal_row -> Error (Unknown_goal "Goal not found")
          | Multiple_goal_rows -> Error (Ambiguous_goal goal_id)
          | One_goal_row _ ->
            match
              write_state_result
                config
                { state with version = state.version + 1
                ; measurement_revision_bound = Some (measurement_bound state)
                ; goals =
                    List.filter
                      (fun goal -> not (String.equal goal.id goal_id))
                      state.goals
                ; updated_at = Masc_domain.now_iso ()
                }
            with
            | Ok () -> Ok ()
            | Error msg -> Error (Persistence_failed msg))
      in
      match deleted with
      | Error _ as error -> error
      | Ok () ->
        (* Keep the Goal lock across cleanup. The index takes the backlog
           then the links lock and freezes any affected pending Task facts
           before pruning. A cleanup failure leaves the deletion committed. *)
        (match Workspace_goal_index.prune_links_for_goal_result config ~goal_id with
         | Ok () -> Ok Deleted
         | Error detail ->
           Log.Misc.warn
             "goal_store.delete_goal: goal %s removed but goal_task_links prune failed: %s"
             goal_id
             detail;
           let warning =
             Printf.sprintf
               "goal deleted but failed to prune goal_task_links for %s: %s"
               goal_id
               detail
           in
           Ok (Deleted_with_orphaned_links warning)))

let list_goals_result config ?phase ?kind () : (goal list, unavailable) result =
  match load_prepared_source config with
  | `Unavailable u -> Error u
  | `Uninitialized -> Ok []
  | `Available prepared ->
      let filtered =
        match phase with
        | None -> prepared.sorted_goals
        | Some phase ->
            List.filter (fun (goal : goal) -> goal.phase = phase) prepared.sorted_goals
      in
      let filtered =
        match kind with
        | None -> filtered
        | Some kind ->
            List.filter
              (fun (goal : goal) -> Goal_phase.kind goal.phase = kind)
              filtered
      in
      Ok filtered

let load_goals_by_id_result config : (goal Goal_id_map.t, unavailable) result =
  match load_prepared_source config with
  | `Unavailable u -> Error u
  | `Uninitialized -> Ok Goal_id_map.empty
  | `Available prepared -> Ok prepared.goals_by_id

let goals_of_task_result config ~task_id =
  let open Result.Syntax in
  let* goals_by_task = Workspace_goal_index.read_task_goal_map_authoritative_r config in
  match Workspace_goal_index.goals_for_task goals_by_task ~task_id with
  | [] -> Ok []
  | _ :: _ as goal_ids ->
    let* goals_by_id =
      Result.map_error unavailable_to_string (load_goals_by_id_result config)
    in
    let rec find found = function
      | [] -> Ok (List.rev found)
      | goal_id :: rest ->
        (match Goal_id_map.find_opt goal_id goals_by_id with
         | Some goal -> find (goal :: found) rest
         | None -> Error ("linked Goal is missing: " ^ goal_id))
    in
    find [] goal_ids

let blank_opt = function
  | None -> true
  | Some raw -> String.trim raw = ""

type due_date_update = Keep_due_date | Clear_due_date | Set_due_date of string

let apply_due_date update current =
  match update with
  | Keep_due_date -> current
  | Clear_due_date -> None
  | Set_due_date raw -> Some raw

(* A due date is refused where it is written, so an unreadable one never
   reaches the store. Reading it back is {!Goal_due}'s job. *)
let due_date_refusal = function
  | Keep_due_date | Clear_due_date -> None
  | Set_due_date raw ->
    (match Goal_due.read (Some raw) with
     | Goal_due.Unreadable_due_date _ ->
       Some
         (Printf.sprintf
            "due_date must be a calendar date written YYYY-MM-DD (it falls due \
             at 23:59:59 UTC that day), got %S"
            raw)
     | Goal_due.No_due_date | Goal_due.Due_date _ -> None)

(* A priority is refused where it is written too. The decoder refuses a row
   outside the range, so a write that stored one would make the whole store
   unreadable. *)
let priority_refusal = function
  | None -> None
  | Some priority when priority_in_range priority -> None
  | Some priority ->
    Some
      (Printf.sprintf
         "priority must be an integer from %d to %d, got %d"
         min_priority
         max_priority
         priority)

let upsert_input_refusal ~due_date ~priority =
  match due_date_refusal due_date with
  | Some _ as refusal -> refusal
  | None -> priority_refusal priority

(* What an accepted upsert adds to the outbox: the snapshot, then the phase
   a criterion edit moved and the due date and priority it changed. *)
let upsert_rows ~actor ~revision (goal : goal) action =
  let rows = match action with
    | `created -> [ Goal_event_row.created ~by:actor ~store_version:revision goal ]
    | `updated previous ->
        Goal_event_row.updated ~by:actor ~store_version:revision goal
        :: Option.to_list
             (Goal_event_row.phase_changed ~previous goal
                (Goal_event_row.Criterion_edit { by = actor }))
        @ Option.to_list (Goal_event_row.edited ~by:actor ~previous goal) in
  List.map (fun (kind, payload) ->
      { event_id = Random_id.hex ~bytes:16; goal_id = goal.id;
        store_revision = revision; recorded_at = goal.updated_at; kind; payload })
    rows

(* All writers of this ledger use the same durable transaction, including
   writers already holding the Goal lock. This function never takes that lock
   or calls back into the Goal store. *)
let append_audit_event config json =
  Fun.protect ~finally:(fun () -> Goal_event_observation.attempted ~base_path:config.Workspace_utils.base_path)
    (fun () ->
  let path = goal_events_path config in
  try
    (* The rows end after the last newline. Bytes after it are an append a
       crash cut short, never an event: this append cuts them under the same
       path mutex and exclusive lock and writes after the last complete row.
       It carries no end offset because the event is unconditional; the
       ledger's order is the lock's order. *)
    let outcome =
      Fs_compat.append_private_jsonl_durable_locked_result
        path (Yojson.Safe.to_string json ^ "\n") in
    match outcome with
    | Fs_compat.Private_file_succeeded () ->
        projection_source_changed config;
        Ok ()
    | Private_file_succeeded_with_cleanup_failure { cleanup_failure; _ } ->
        (* The durable effect committed; the cleanup failure is descriptor
           settlement, and reporting it as an append failure would invite a
           retry that writes the event twice. *)
        Log.Misc.warn "goal event transaction cleanup failed: %s"
          (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
        projection_source_changed config;
        Ok ()
    | Private_file_failed error ->
        Error (Fs_compat.private_jsonl_append_error_to_string error)
    | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
        Error (Fs_compat.private_jsonl_append_error_to_string error ^ "; "
               ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn))

(* The Goal lock orders the outbox against every mutation and acknowledgement.
   Delivery uses the existing durable JSONL transaction, never a caller callback.
   Its path mutex also serializes ordinary cached writers. Stable IDs make an
   append followed by an unsuccessful outbox acknowledgement safe to retry. *)
let flush_pending_events_locked config =
  try
      match load_source config with
      | Uninitialized -> Ok ()
      | Unavailable unavailable -> Error (unavailable_to_string unavailable)
      | Available { pending_events = []; _ } -> Ok ()
      | Available state ->
          let* () = Goal_measurement_snapshot.materialize config state in
          let path = goal_events_path config in
          let append_requested = ref false in
          let outcome = Fun.protect
            ~finally:(fun () ->
              if !append_requested then
                Goal_event_observation.attempted ~base_path:config.Workspace_utils.base_path)
            (* [decide] receives the complete rows only. Bytes after the last
               newline are an append a crash cut short, never an event; a
               suffix written here goes in after the update cuts them. *)
            (fun () -> Fs_compat.update_private_jsonl_after_cursor_durable_locked_result path
               ~after:(fun (_ : Fs_compat.private_jsonl_locked_file) ->
                 (None : (Fs_compat.private_jsonl_rows_end * unit) option))
               (fun { Fs_compat.rows = existing; _ } ->
            let inspect () =
                let rec decode acc malformed = function
                  | [] ->
                      if malformed > 0 then
                        Log.Misc.warn
                          "goal event ledger retained %d malformed complete rows during audit delivery"
                          malformed;
                      Ok (List.rev acc)
                  | "" :: rest -> decode acc malformed rest
                  | line :: rest ->
                      (match Yojson.Safe.from_string line with
                       | json -> decode (json :: acc) malformed rest
                       | exception Yojson.Json_error _ ->
                           (* Complete historical rows remain byte-for-byte in
                              the ledger; they cannot witness event identity. *)
                           decode acc (malformed + 1) rest) in
                let* rows = decode [] 0 (String.split_on_char '\n' existing) in
                let rec select acc = function
                  | [] -> Ok (List.rev acc)
                  | event :: rest ->
                      let matching = List.filter (fun json ->
                        Json_util.get_string json "event_id" = Some event.event_id) rows in
                      let expected = pending_event_to_yojson event in
                      if List.exists (fun json -> not (Yojson.Safe.equal json expected)) matching then
                        Error ("goal event identity has different content: " ^ event.event_id)
                      else select (if matching = [] then event :: acc else acc) rest in
                select [] state.pending_events in
            match inspect () with
            | Error detail -> None, Error detail
            | Ok missing ->
                let suffix, changed = match missing with
                  | [] -> None, false
                  | events -> Some (String.concat "" (List.map (fun event ->
                      Yojson.Safe.to_string (pending_event_to_yojson event) ^ "\n") events)), true in
                (* An uncertain transaction may leave visible bytes. A later
                   binding refusal may conservatively produce this read hint
                   too; it is never a durable-write receipt. Empty/duplicate
                   suffixes and rejected ledger reads owe no hint. *)
                if changed then append_requested := true;
                suffix, Ok changed)) in
          let appended = match outcome with
            | Fs_compat.Private_file_succeeded result -> result
            | Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
                Log.Misc.warn "goal event transaction cleanup failed: %s"
                  (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure);
                value
            | Private_file_failed error -> Error (Fs_compat.durable_append_error_to_string error)
            | Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
                Error (Fs_compat.durable_append_error_to_string error ^ "; "
                       ^ Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure) in
          let* changed = appended in
          if changed then projection_source_changed config;
          (match write_state_with_effect ~projection_effect:Projection_unchanged config
                   { state with pending_events = []; version = state.version + 1;
                     measurement_revision_bound = Some (measurement_bound state);
                     updated_at = Masc_domain.now_iso () } with
           | Ok () -> ()
           | Error detail ->
               Log.Misc.warn "goal events committed; outbox acknowledgement retained for retry: %s" detail);
          Ok ()
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

let flush_pending_events config =
  try
    Workspace_utils.with_file_lock config (goals_path config) (fun () ->
      flush_pending_events_locked config)
  with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | exn -> Error (Printexc.to_string exn)

let append_audit_event_after_pending_locked config json =
  let* () = flush_pending_events_locked config in
  append_audit_event config json

let goal_with_fields ~now ?title ?measure ?procedure ~due_date ?priority
    (existing : goal) =
  let updated =
    { existing with
      title = Option.value title ~default:existing.title;
      measure = Option.value measure ~default:existing.measure;
      procedure = Option.value procedure ~default:existing.procedure;
      due_date = apply_due_date due_date existing.due_date;
      priority = Option.value priority ~default:existing.priority;
      updated_at = now;
    }
  in
  let criterion_changed =
    not (String.equal existing.title updated.title)
    || not (Goal_measure.equal existing.measure updated.measure)
    || not (String.equal existing.procedure updated.procedure)
  in
  updated, criterion_changed

let validate_changed_criterion (goal : goal) : (unit, write_error) result =
  if blank_opt (Some goal.title) || blank_opt (Some goal.procedure) then
    Error (Rejected
      "a changed goal criterion requires a non-blank title and procedure; \
       omitted fields retain their stored values")
  else Ok ()

let goal_with_new_criterion ~criterion_revision (goal : goal) =
  { goal with criterion_revision; phase = Goal_phase.criterion_changed goal.phase;
    last_review_note = None; last_review_at = None }

let new_goal ~now ~id ~criterion_revision ~title ~measure ~procedure ~due_date
    ~priority : goal =
  { id; criterion_revision; title; measure; procedure; due_date;
    priority = Option.value priority ~default:3;
    phase = Goal_phase.Executing;
    last_review_note = None; last_review_at = None;
    created_at = now; updated_at = now }

type goal_id_error = Goal_id_rule.error = Goal_id_blank | Goal_id_padded of string

let goal_id_error_to_string = Goal_id_rule.error_to_string
let validate_goal_id = Goal_id_rule.validate

let resolve_goal_id = function
  | None -> Ok (gen_goal_id ())
  | Some raw_id ->
      let* () = Result.map_error (fun error -> Rejected (goal_id_error_to_string error))
          (validate_goal_id raw_id) in
      Ok raw_id

type upsert_precondition =
  | Unconditional
  | Require_absent
  | Require_current of
      { criterion_revision : string
      ; priority : int
      ; due_date : string option
      ; phase : Goal_phase.t
      }

(* The criterion revision covers title, measure and procedure. An edit to
   priority or due date does not change it, and a phase transition can make
   an edit withdraw a proof the editor never saw. Compare all four values
   while holding the same lock as the write. *)
let goal_for_upsert goals id = function
  | Unconditional -> unique_goal_in goals id
  | Require_absent ->
      (match creation_row goals id with
       | Creation_absent -> Ok None
       | Creation_found _ | Creation_ambiguous -> Error (Rejected "goal ID is already present"))
  | Require_current expected ->
      let* current = unique_goal_in goals id in
      match current with
      | None -> Error (Goal_not_found id)
      | Some goal ->
          if String.equal expected.criterion_revision goal.criterion_revision
             && Int.equal expected.priority goal.priority
             && Option.equal String.equal expected.due_date goal.due_date
             && expected.phase = goal.phase
          then Ok current
          else Error (Rejected "the Goal changed while you were editing it. Read it again before saving")

let upsert_goal_with_events config ~actor ?id ?title ?measure ?procedure
    ?(due_date = Keep_due_date)
    ?priority ?(precondition = Unconditional) () =
  let is_new_goal = id = None in
  if is_new_goal && blank_opt title then
    Error (Rejected "title required for new goal")
  else
    let* resolved_id = resolve_goal_id id in
    match upsert_input_refusal ~due_date ~priority with
    | Some message -> Error (Rejected message)
    | None ->
        commit_state config (fun state ->
          let now = Masc_domain.now_iso () in
          let* existing_goal = goal_for_upsert state.goals resolved_id precondition in
          let* goal, action =
            match existing_goal with
            | Some existing ->
                let updated, criterion_changed =
                  goal_with_fields ~now ?title ?measure ?procedure ~due_date
                    ?priority existing in
                let* () =
                  if criterion_changed then validate_changed_criterion updated
                  else Ok () in
                let updated =
                  if criterion_changed then
                    let criterion_revision = Random_id.hex ~bytes:16 in
                    goal_with_new_criterion ~criterion_revision updated
                  else updated in
                Ok (updated, `updated existing)
            | None ->
                (* Creation gates run after the authoritative read under the
                   write lock. Updates may be backdated and omit unchanged
                   condition fields; changed criteria are checked above. *)
                let* title =
                  match title with
                  | Some title when String.trim title <> "" -> Ok title
                  | None | Some _ ->
                      Error (Rejected
                        "a non-blank title is required for a new goal \
                         (a goal without a name states no success condition \
                         to hold it to)") in
                match measure, procedure with
                | Some measure, Some procedure when String.trim procedure <> "" ->
                  let criterion_revision = Random_id.hex ~bytes:16 in
                  let goal = new_goal ~now ~id:resolved_id ~criterion_revision
                      ~title ~measure ~procedure
                      ~due_date:(apply_due_date due_date None) ~priority in
                  Ok (goal, `created)
                | None, _ | Some _, (None | Some _) ->
                  Error (Rejected
                    "measure and a non-blank procedure are required for a new goal \
                     (a goal must declare a measurable success condition)")
          in
          let revision = state.version + 1 in
          let goals = match action with
            | `created -> state.goals @ [goal]
            | `updated _ -> replace_goal state.goals goal in
          let pending = upsert_rows ~actor ~revision goal action in
          Ok {
            next_state =
              { version = revision; updated_at = now; goals;
                pending_events = state.pending_events @ pending;
                measurement_revision_bound = Some (measurement_bound state) };
            value = goal, action, pending;
          })

let compute_rollup goals =
  let count predicate =
    List_util.count_if predicate goals
  in
  {
    active_count = count (fun goal -> goal.phase = Goal_phase.Executing);
    verifying_count = count (fun goal -> goal.phase = Goal_phase.Verifying);
    awaiting_confirmation_count = count (fun goal -> goal.phase = Goal_phase.Awaiting_confirmation);
    done_count = count (fun goal -> goal.phase = Goal_phase.Completed);
    dropped_count = count (fun goal -> goal.phase = Goal_phase.Dropped);
    paused_count = count (fun goal -> Goal_phase.kind goal.phase = Goal_phase.Kind.Paused);
    blocked_count = count (fun goal -> Goal_phase.kind goal.phase = Goal_phase.Kind.Blocked);
  }
