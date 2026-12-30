open Result.Syntax

module Cursor = struct
  type t =
    | Start_of_file
    | After_line of { position : int; line_sha256 : string }

  let digest line = Agent_core_sha256.hex line

  let after_line ~position line = After_line { position; line_sha256 = digest line }

  let equal a b =
    match a, b with
    | Start_of_file, Start_of_file -> true
    | After_line a, After_line b ->
        Int.equal a.position b.position && String.equal a.line_sha256 b.line_sha256
    | Start_of_file, After_line _ | After_line _, Start_of_file -> false

  let to_string = function
    | Start_of_file -> "start of file"
    | After_line { position; line_sha256 } ->
        Printf.sprintf "after the line ending at byte %d (sha256 %s)" position line_sha256

  let to_yojson = function
    | Start_of_file -> `Assoc [ "kind", `String "start_of_file" ]
    | After_line { position; line_sha256 } ->
        `Assoc
          [ "kind", `String "after_line"; "position", `Int position; "line_sha256", `String line_sha256 ]

  let of_yojson json =
    match json with
    | `Assoc members ->
        let exact required = Json_decode_fields.object_members ~context:"goal ledger cursor" ~required members in
        (match List.assoc_opt "kind" members with
         | Some (`String "start_of_file") -> let+ () = exact [ "kind" ] in Start_of_file
         | Some (`String "after_line") ->
             let* () = exact [ "kind"; "position"; "line_sha256" ] in
             (match List.assoc_opt "position" members, List.assoc_opt "line_sha256" members with
              | Some (`Int position), Some (`String line_sha256)
                when position >= 1 && String.trim line_sha256 <> "" ->
                  Ok (After_line { position; line_sha256 })
              | _ -> Error "goal ledger cursor: after_line needs a position from 1 and a digest")
         | Some (`String kind) -> Error ("goal ledger cursor: unknown kind " ^ kind)
         | _ -> Error "goal ledger cursor: kind must be a string")
    | _ -> Error "goal ledger cursor must be an object"
end

type window =
  | No_ledger
  | Window of {
      length : int;
      rows_end : int;
      starts_row : bool;
      previous_row : (int * string) option;
      next_row : (string * int) option;
    }

type error =
  | Ledger_unreadable of string
  | Ledger_missing of { cursor : Cursor.t }
  | Cursor_past_end of { position : int; length : int }
  | Cursor_off_row of { cursor : Cursor.t; found : string }
  | Ledger_moved of { position : int }
  | Malformed_row of { position : int; detail : string }

let error_to_string = function
  | Ledger_unreadable detail -> "goal ledger unreadable: " ^ detail
  | Ledger_missing { cursor } ->
      Printf.sprintf "goal ledger is gone although the cursor stands %s"
        (Cursor.to_string cursor)
  | Cursor_past_end { position; length } ->
      Printf.sprintf "goal ledger cursor %d is past the end of a %d-byte ledger" position length
  | Cursor_off_row { cursor; found } ->
      Printf.sprintf "goal ledger cursor %s no longer follows its row: found %s"
        (Cursor.to_string cursor) found
  | Ledger_moved { position } ->
      Printf.sprintf "goal ledger changed while it was read at byte %d" position
  | Malformed_row { position; detail } ->
      Printf.sprintf "goal ledger %s: the row at byte %d cannot be read: %s"
        Goal_store.goal_events_filename position detail

type window_reader = from:int -> with_previous:bool -> (window, error) result

(* One row forward, and the row before [from] only when asked: a step never
   reads further back than the row its cursor names. *)
let ledger_window ~path ~from ~with_previous =
  let previous_row_wanted =
    if with_previous
    then Fs_compat.Private_jsonl_window.Nearest_accepted (fun (_ : string) -> true)
    else Fs_compat.Private_jsonl_window.No_previous_row
  in
  let window_of = function
    | Fs_compat.Private_jsonl_window.Window_missing -> No_ledger
    | Fs_compat.Private_jsonl_window.Window_present
        { previous_row; from_starts_row; rows; window_end; rows_end; end_offset } ->
        let next_row =
          match String.length rows with
          | 0 -> None
          | length -> Some (String.sub rows 0 (length - 1), window_end)
        in
        Window { length = end_offset; rows_end; starts_row = from_starts_row; previous_row; next_row }
  in
  match
    Fs_compat.read_private_jsonl_window_locked_result path ~from ~max_rows:1 ~previous_row_wanted
  with
  | Fs_compat.Private_file_succeeded window
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = window; _ } ->
      Ok (window_of window)
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
      Error (Ledger_unreadable (Fs_compat.Private_jsonl_rows.error_to_string error))

type step =
  | Row of { row : Goal_event_row.ledger_row; after : Cursor.t }
  | End of { cursor : Cursor.t }

(* A producer without a cursor starts just after the last complete line. *)
let start (window : window_reader) =
  let* first = window ~from:0 ~with_previous:false in
  match first with
  | No_ledger | Window { rows_end = 0; _ } -> Ok Cursor.Start_of_file
  | Window { rows_end; _ } ->
      let* last = window ~from:rows_end ~with_previous:true in
      (match last with
       | Window { starts_row = true; previous_row = Some ((_ : int), line); _ } ->
           Ok (Cursor.after_line ~position:rows_end line)
       | No_ledger | Window { previous_row = None | Some _; _ } ->
           Error (Ledger_moved { position = rows_end }))

type anchor_match = Absent | Unique of int | Ambiguous

let relocate ~path cursor =
  match cursor with
  | Cursor.Start_of_file -> Ok Cursor.Start_of_file
  | Cursor.After_line { position; line_sha256 } ->
      let collect (offset, found) line =
        let next = offset + String.length line + 1 in
        let found =
          if String.equal (Cursor.digest line) line_sha256 then
            match found with Absent -> Unique next | Unique _ | Ambiguous -> Ambiguous
          else found
        in
        (next, found)
      in
      (match Fs_compat.fold_private_jsonl_locked_result path ~init:(0, Absent) ~f:collect with
       | Fs_compat.Private_file_succeeded snapshot
       | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = snapshot; _ } ->
           (match snapshot with
            | Fs_compat.Private_jsonl_fold.Missing -> Error (Ledger_missing { cursor })
            | Present { value = (_, Unique position); _ } ->
                Ok (Cursor.After_line { position; line_sha256 })
            | Present { value = (_, Absent); _ } ->
                Error (Cursor_off_row { cursor; found = "no copy of the last consumed row" })
            | Present { value = (_, Ambiguous); _ } ->
                Error (Cursor_off_row { cursor; found = "several copies of the last consumed row" }))
       | Fs_compat.Private_file_failed error
       | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
           (match error with
            | Fs_compat.Private_jsonl_fold.Snapshot_changed -> Error (Ledger_moved { position })
            | Read_error err -> Error (Ledger_unreadable (Fs_compat.Private_jsonl_rows.error_to_string err))))

let forward ~cursor ~at = function
  | None -> Ok (End { cursor })
  | Some (line, row_end) ->
      let after = Cursor.after_line ~position:row_end line in
      (match Goal_event_row.ledger_row_of_line line with
       | Ok row -> Ok (Row { row; after })
       | Error detail -> Error (Malformed_row { position = at; detail }))

let step (window : window_reader) cursor =
  let from =
    match cursor with
    | Cursor.Start_of_file -> 0
    | Cursor.After_line { position; line_sha256 = _ } -> position
  in
  let* found = window ~from ~with_previous:(from > 0) in
  match found, cursor with
  | No_ledger, Cursor.Start_of_file -> Ok (End { cursor })
  | No_ledger, Cursor.After_line _ -> Error (Ledger_missing { cursor })
  | Window { length; _ }, (Cursor.Start_of_file | Cursor.After_line _)
    when from > length ->
      Error (Cursor_past_end { position = from; length })
  | Window { starts_row = false; _ }, (Cursor.Start_of_file | Cursor.After_line _) ->
      Error (Cursor_off_row { cursor; found = "a position that is not just after a complete line" })
  | Window { next_row; _ }, Cursor.Start_of_file -> forward ~cursor ~at:from next_row
  | Window { previous_row; next_row; _ }, Cursor.After_line _ ->
      (match previous_row with
       | Some ((_ : int), line)
         when Cursor.equal cursor (Cursor.after_line ~position:from line) ->
           forward ~cursor ~at:from next_row
       | Some _ | None -> Error (Cursor_off_row { cursor; found = "another line before it" }))

let read window = function
  | None -> Result.map (fun cursor -> End { cursor }) (start window)
  | Some cursor -> step window cursor

type goal_fact = Patchbay_producer.goal_move =
  | Phase_moved of Patchbay_signal.goal_phase
  | Criterion_reviewed
  | Measured

type review_verdict = Verdict_viable | Verdict_needs_revision | Verdict_deferred
[@@deriving enumerate, eq]

let review_outcome_of_verdict : review_verdict -> Goal_event_row.review_outcome = function
  | Verdict_viable -> Goal_event_row.Review_viable
  | Verdict_needs_revision -> Goal_event_row.Review_needs_revision
  | Verdict_deferred -> Goal_event_row.Review_deferred

let review_verdict_to_string verdict =
  Goal_event_row.review_outcome_to_string (review_outcome_of_verdict verdict)

let review_verdict_of_string raw =
  List.find_opt
    (fun verdict -> String.equal (review_verdict_to_string verdict) raw)
    all_of_review_verdict

type review_standing =
  | Not_reviewed
  | Reviewed of review_verdict

type last_review = {
  criterion_revision : string;
  verdict : review_verdict;
}

type measurement = { measured_criterion : string; content_digest : string }

type memory = {
  last_measurement : measurement option;
  outside_move : string option;
  last_review : last_review option;
}

let no_memory = { outside_move = None; last_review = None; last_measurement = None }

let review_standing memory ~criterion_revision =
  match memory.last_review with
  | Some last when String.equal last.criterion_revision criterion_revision ->
      Reviewed last.verdict
  | Some _ | None -> Not_reviewed

type signal = {
  event_id : string;
  goal_id : string;
  recorded_at : float;
  fact : goal_fact;
  revision_digest : string;
  actor : string option;
}

type next_memory =
  | Remember of memory
  | Forget

type routed = {
  signal : signal option;
  memory : next_memory;
}

let signal_phase : Goal_phase.Kind.t -> Patchbay_signal.goal_phase = function
  | Goal_phase.Kind.Executing -> Patchbay_signal.Goal_executing
  | Goal_phase.Kind.Verifying -> Patchbay_signal.Goal_verifying
  | Goal_phase.Kind.Awaiting_confirmation -> Patchbay_signal.Goal_awaiting_confirmation
  | Goal_phase.Kind.Completed -> Patchbay_signal.Goal_completed
  | Goal_phase.Kind.Dropped -> Patchbay_signal.Goal_dropped
  | Goal_phase.Kind.Paused -> Patchbay_signal.Goal_paused
  | Goal_phase.Kind.Blocked -> Patchbay_signal.Goal_blocked

(* A Keeper, the verification run that judges its work and the criterion
   review are the loop a cable drives. A person or a service acts from
   outside it, and only that act gives the Goal a revision the loop has not
   seen. *)
let outside_the_loop : Goal_event_row.actor_kind -> bool = function
  | Goal_event_row.Person_actor | Goal_event_row.Service_actor -> true
  | Goal_event_row.Keeper_actor | Goal_event_row.Verification_run_actor
  | Goal_event_row.Criterion_review_actor ->
      false

(* Only a Keeper is named: [exclude_actor] compares the actor with Keeper
   names, so any other id could hold back a Keeper that shares it. *)
let keeper_actor (kind : Goal_event_row.actor_kind) id =
  match kind with
  | Goal_event_row.Keeper_actor -> Some id
  | Goal_event_row.Person_actor | Goal_event_row.Service_actor
  | Goal_event_row.Verification_run_actor | Goal_event_row.Criterion_review_actor ->
      None

let revision_digest ~goal_id ~phase ~criterion_revision ~outside_move ~review =
  let field value = Printf.sprintf "%d:%s" (String.length value) value in
  let outside = match outside_move with None -> "-" | Some event_id -> "+" ^ field event_id in
  let reviewed =
    match review with
    | Not_reviewed -> "-"
    | Reviewed verdict -> "+" ^ field (review_verdict_to_string verdict)
  in
  String.concat ""
    [ field goal_id
    ; field (Yojson.Safe.to_string (Goal_phase.to_yojson phase))
    ; field criterion_revision
    ; outside
    ; reviewed
    ]
  |> Agent_core_sha256.digest_string
  |> Agent_core_sha256.to_hex

(* A Completed or Dropped Goal is forgotten: what it held would only grow the
   producer's file. A reopen by a person is an outside move again, and a
   reopen by a Keeper starts from a Goal that never moved from outside. *)
let after_phase phase memory =
  match Goal_phase.kind phase with
  | Goal_phase.Kind.Completed | Goal_phase.Kind.Dropped -> Forget
  | Goal_phase.Kind.Executing | Goal_phase.Kind.Verifying
  | Goal_phase.Kind.Awaiting_confirmation | Goal_phase.Kind.Paused
  | Goal_phase.Kind.Blocked ->
      Remember memory

let rings (row : Goal_event_row.ledger_row) ~fact ~phase ~criterion_revision ~actor memory =
  { event_id = row.event_id
  ; goal_id = row.goal_id
  ; recorded_at = row.recorded_at
  ; fact
  ; revision_digest =
      (let phase_digest = revision_digest ~goal_id:row.goal_id ~phase ~criterion_revision
         ~outside_move:memory.outside_move ~review:(review_standing memory ~criterion_revision) in
       match memory.last_measurement with
       | Some m when String.equal m.measured_criterion criterion_revision ->
           Agent_core_sha256.(digest_string
             (Yojson.Safe.to_string (`List [`String phase_digest; `String m.content_digest])) |> to_hex)
       | None | Some _ -> phase_digest)
  ; actor
  }

let verdict_of_outcome : Goal_event_row.review_outcome -> review_verdict option = function
  | Goal_event_row.Review_viable -> Some Verdict_viable
  | Goal_event_row.Review_needs_revision -> Some Verdict_needs_revision
  | Goal_event_row.Review_deferred -> Some Verdict_deferred
  | Goal_event_row.Review_superseded -> None

let route ~memory (row : Goal_event_row.ledger_row) =
  match row.recorded with
  | Goal_event_row.Phase_recorded { phase; criterion_revision; actor_kind; actor_id } ->
      let memory =
        if outside_the_loop actor_kind then { memory with outside_move = Some row.event_id }
        else memory
      in
      { signal =
          Some
            (rings row
               ~fact:(Phase_moved (signal_phase (Goal_phase.kind phase)))
               ~phase ~criterion_revision ~actor:(keeper_actor actor_kind actor_id) memory)
      ; memory = after_phase phase memory
      }
  | Goal_event_row.Criterion_reviewed_recorded { phase; criterion_revision; outcome } -> (
      match verdict_of_outcome outcome with
      (* A superseded review judged a criterion the Goal no longer has: its
         row names that old criterion, so it cannot name the Goal's revision,
         and the review of the new criterion is the one that rings. *)
      | None -> { signal = None; memory = Remember memory }
      | Some verdict ->
          let memory = { memory with last_review = Some { criterion_revision; verdict } } in
          { signal =
              Some (rings row ~fact:Criterion_reviewed ~phase ~criterion_revision ~actor:None memory)
          ; memory = after_phase phase memory
          })
  | Goal_event_row.Measured_recorded { criterion_revision; observed_value; evidence; by } ->
      let content_digest = Goal_event_row.measurement_content_revision ~goal_id:row.goal_id
          ~criterion_revision ~observed_value ~evidence in
      let last_measurement = Some { measured_criterion = criterion_revision; content_digest } in
      (* A measurement has its own revision. Do not infer a phase or read a
         newer snapshot: a replay must deliver the original Goal reference. *)
      let signal =
        if memory.last_measurement = last_measurement then None
        else
          let actor = match by with
            | Goal_event_row.Keeper name -> Some name
            | Goal_event_row.Person _ | Goal_event_row.Service _ -> None
          in
          Some { event_id = row.event_id; goal_id = row.goal_id; recorded_at = row.recorded_at;
                 fact = Measured; revision_digest = content_digest; actor }
      in
      { signal; memory = Remember { memory with last_measurement } }
  | Goal_event_row.Created_recorded | Goal_event_row.Updated_recorded
  | Goal_event_row.Edited_recorded | Goal_event_row.Proof_reopened_recorded
  ->
      { signal = None; memory = Remember memory }
