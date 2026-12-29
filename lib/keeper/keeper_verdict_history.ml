(** In the verdict transaction a shared worker can already be waiting on
    this queue owner. Neither the read nor a lock it waits for may depend
    on that executor. Ordinary delivery scans have their own cache. *)
module Q = Keeper_event_queue
module State = Keeper_event_queue_state
module Wire = Keeper_reaction_ledger_wire
module Retained = Keeper_event_queue_transition_laws.Retained
module Index = Map.Make (String)
module Finished = Set.Make (String)
module Sources = Set.Make (struct
  type t = string * Wire.stimulus_kind
  let compare = Stdlib.compare
end)

type day =
  { verdicts : string Retained.evidence Index.t
  ; board : string Retained.evidence Index.t
  ; board_invalid : bool
  ; finished : Finished.t
  ; invalid : Wire.row_quarantine_reason option
  ; ended : Sources.t
      (** Every event this Keeper finished or cancelled. A handover does not end
          one: it gives the row to another Keeper, and the row can come back. *)
  ; ended_unread : Wire.row_quarantine_reason option
      (** Why the first row that could have ended an event could not be read. *)
  }

let empty = { verdicts = Index.empty; board = Index.empty; board_invalid = false;
              finished = Finished.empty; invalid = None;
              ended = Sources.empty; ended_unread = None }

let invalidate day reason =
  if Option.is_some day.invalid then day else { day with invalid = Some reason }

let add key signature index =
  let evidence = Retained.Exact signature in
  let update = function
    | None -> Some evidence
    | Some previous -> Some (Retained.combine String.equal previous evidence) in
  Index.update key update index

let verdict_post (source : Q.stimulus) =
  match source.payload with
  | Task_outcome outcome -> Some (Q.task_outcome_post_id outcome)
  | Completion_authority_rejected rejection ->
    Some (Q.completion_authority_rejection_post_id rejection)
  | Board_routing_pending _ | Board_signal _ | Board_attention _ | Bootstrap
  | Tool_result_ready _ | Schedule_due _ | Connector_attention _
  | Hitl_resolved _ | Ask_answered _ | Task_cancelled _ | Workspace_message _
  | Delegate_completed _ | Check_run_finished _ | Fork_completed _
  | Patchbay_event _ -> None

let belongs_to_owner ~keeper_name = function
  | State.Transfer_accepted transfer ->
    Keeper_event_queue_transition_laws.TransferOwner.accepts String.equal Outgoing keeper_name
      transfer.from_keeper transfer.to_keeper
  | State.Cancel_accepted _ | State.Ack_source_terminal _ -> true

let canonical_receipt ~encode (metadata : Wire.current_row_metadata) receipt source =
  (* Int64 revisions emitted as Intlit can decode as Int. Compare the
     persisted shape, including source index/count and duplicate keys. *)
  match encode receipt source |> Yojson.Safe.to_string |> Yojson.Safe.from_string with
  | canonical -> Yojson.Safe.equal metadata.raw canonical
  | exception Yojson.Json_error _ -> false

let add_receipt ~keeper_name ~encode day (metadata : Wire.current_row_metadata)
    (receipt : State.transition_receipt) =
  let source = State.transition_source receipt.transition in
  let malformed () = invalidate day Wire.Transition_source_identity_mismatch in
  match verdict_post source with
  | None ->
    (* A verdict envelope with a different kind of embedded source cannot
       count as evidence of absence either. *)
    (match Json_util.assoc_member_opt "reaction" metadata.raw with
     | None -> malformed ()
     | Some payload ->
       match Wire.decode_reaction_stimulus_reference payload with
       | Error reason -> invalidate day reason
       | Ok (_, kind) ->
         if kind = Wire.Task_outcome || kind = Wire.Completion_authority_rejected
         then malformed ()
         else
           let board = Keeper_event_queue_persistence.board_identity source in
           if Option.is_none board && kind <> Wire.Board_signal then day
           else if not (Keeper_event_queue_time.finite source
                        && belongs_to_owner ~keeper_name receipt.transition
                        && canonical_receipt ~encode metadata receipt source)
           then { day with board_invalid = true }
           else match board with
             | None -> day
             | Some (id, signature) ->
               { day with board = add id signature day.board })
  | Some post ->
    if not (Float.is_finite source.arrived_at)
    then invalidate day Wire.Non_finite_stimulus_arrived_at
    else if not (String.equal post source.post_id && belongs_to_owner ~keeper_name receipt.transition)
    then malformed ()
    else
      if not (canonical_receipt ~encode metadata receipt source) then malformed ()
      else
        let signature = Keeper_event_queue_persistence.verdict_fingerprint source in
        let day = { day with verdicts = add post signature day.verdicts } in
        match receipt.transition with
        | Transfer_accepted _ -> day
        | Cancel_accepted _ | Ack_source_terminal _ ->
          { day with finished = Finished.add post day.finished }

let ending_unread day reason =
  if Option.is_some day.ended_unread then day else { day with ended_unread = Some reason }

let add_ending day (metadata : Wire.current_row_metadata) (reaction : Wire.reaction) =
  let source () =
    match Json_util.assoc_member_opt "reaction" metadata.raw with
    | None -> Error Wire.Missing_reaction
    | Some payload -> Wire.decode_reaction_stimulus_reference payload
  in
  match reaction with
  | Turn_started_reaction | Turn_finished_reaction _ -> day
  | Event_queue_ack_reaction receipt | Event_queue_cancelled_reaction receipt ->
    match receipt.transition, source () with
    | _, Error reason -> ending_unread day reason
    | Transfer_accepted _, Ok _ -> day
    | (Cancel_accepted _ | Ack_source_terminal _), Ok source ->
      { day with ended = Sources.add source day.ended }

let observe ~keeper_name ~encode day = function
  | Dated_jsonl.Malformed_json _ ->
    ending_unread (invalidate day Wire.Malformed_json_row) Wire.Malformed_json_row
  | Dated_jsonl.Parsed json ->
    match Wire.decode_current_row ~keeper_name json with
    | Error reason -> ending_unread (invalidate day reason) reason
    | Ok (Current_stimulus _) -> day
    | Ok (Current_reaction { metadata; reaction }) ->
      let day = add_ending day metadata reaction in
      match Wire.transition_receipt_of_reaction reaction with
      | None -> day
      | Some receipt -> add_receipt ~keeper_name ~encode day metadata receipt

(* Retain immutable, append-only cursors for whole Keeper histories. No IO
   or executor submission takes place under this mutex. Losing an entry
   only causes a fresh scan. An invalidated file loses its entire prefix. *)
type files = (day * Dated_jsonl.append_cursor) Index.t
let cache : (string * files) list ref = ref []
let mutex = Stdlib.Mutex.create ()
let previous key =
  Stdlib.Mutex.protect mutex (fun () ->
    Option.value (List.assoc_opt key !cache) ~default:Index.empty)

let remember key files =
  Stdlib.Mutex.protect mutex (fun () ->
    cache := (key, files) :: List.take 255 (List.remove_assoc key !cache))

let checked result = Result.map_error Dated_jsonl.read_error_to_string result

module Ids = Set.Make (struct
  type t = int * int
  let compare = Stdlib.compare
end)

let inventory store =
  let open Result.Syntax in
  let* months = checked (Dated_jsonl.month_dir_paths_newest_first_result store) in
  let rec paths seen acc = function
    | [] -> Ok (List.rev acc)
    | (path :: more) :: rest ->
      (match Unix.lstat path with
       | ({ Unix.st_dev; st_ino; _ } as stats) when stats.st_kind = Unix.S_REG ->
         let id = st_dev, st_ino in
         if Ids.mem id seen then Error ("aliased reaction ledger file: " ^ path)
         else paths (Ids.add id seen) ((path, stats) :: acc) (more :: rest)
       | _ -> Error ("invalid reaction ledger file: " ^ path)
       | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error ^ ": " ^ path))
    | [] :: rest -> paths seen acc rest
  in
  let rec list_months days = function
    | [] -> paths Ids.empty [] (List.rev days)
    | month :: rest ->
      let* files = checked (Dated_jsonl.day_file_paths_newest_first_result month) in
      list_months (files :: days) rest
  in
  list_months [] months

let read_file ~f path prior =
  let open Result.Syntax in
  let read cursor init =
    checked (Dated_jsonl.fold_file_appended_entries_result path ~cursor ~init ~f) in
  let from_start () =
    let* result = read None empty in
    match result with
    | Appended (day, cursor) -> Ok (day, cursor)
    | Cursor_invalidated -> Error ("reaction ledger changed: " ^ path)
  in
  match prior with
  | None -> from_start ()
  | Some (day, cursor) ->
    let* result = read (Some cursor) day in
    match result with
    | Appended (day, cursor) -> Ok (day, cursor)
    | Cursor_invalidated -> from_start ()

(* Whether [after] is [before] with rows appended. Rows can also start a day
   file, which is then listed before every file already read. Like a row that
   reached one of those files after it was read, it waits for the next read. *)
let only_appended before after =
  let rec same_files before after =
    match before, after with
    | [], [] -> Ok true
    | (path, prior) :: before, (name, current) :: after when String.equal path name ->
      (match Fs_compat.jsonl_appended_since path ~prior current with
       | true -> same_files before after
       | false -> Ok false
       | exception Unix.Unix_error (error, _, _) -> Error (Unix.error_message error ^ ": " ^ path))
    | [], _ :: _ | _ :: _, [] | _ :: _, _ :: _ -> Ok false
  in
  let rec skip_started = function
    | (path, _) :: after when not (List.mem_assoc path before) -> skip_started after
    | after -> after
  in
  same_files before (skip_started after)

let read ~store ~keeper_name ~encode =
  let open Result.Syntax in
  let key = Dated_jsonl.base_dir store in
  let cached = previous key in
  let* before = inventory store in
  let* files = List.fold_left (fun result (path, _) ->
      let* files = result in
      let+ entry = read_file ~f:(observe ~keeper_name ~encode) path (Index.find_opt path cached) in
      Index.add path entry files)
    (Ok Index.empty) before in
  let* after = inventory store in
  let* stable = only_appended before after in
  if not stable then Error "reaction ledger changed while reading verdicts"
  else (remember key files; Ok files)

let merge_entry a b =
  match a, b with
  | None, value | value, None -> value
  | Some a, Some b -> Some (Retained.combine String.equal a b)

let retained_board_result ~store ~keeper_name ~encode source =
  let open Result.Syntax in
  match Keeper_event_queue_persistence.board_identity source with
  | None -> Error "Board attention required"
  | Some (candidate_id, fingerprint) ->
    let* files = Eio_guard.run_in_systhread ~label:"keeper-board-history" (fun () ->
      read ~store ~keeper_name ~encode) in
    let combine _ (day, _) (entry, complete) =
      merge_entry entry (Index.find_opt candidate_id day.board),
      (complete && Option.is_none day.invalid && not day.board_invalid) in
    let entry, complete = Index.fold combine files (None, true) in
    Ok (Retained.lookup String.equal fingerprint entry complete)

let finished_result ~store ~keeper_name ~encode ~post_id ~stimulus_kind =
  let open Result.Syntax in
  let* files = Eio_guard.run_in_systhread ~label:"keeper-transfer-finished" (fun () ->
    read ~store ~keeper_name ~encode) in
  if Index.exists (fun _ (day, _) -> Sources.mem (post_id, stimulus_kind) day.ended) files
  then Ok true
  else
    let unread _ (day, _) first = if Option.is_some first then first else day.ended_unread in
    match Index.fold unread files None with
    | None -> Ok false
    | Some reason ->
      Error ("incomplete delivery history: " ^ Wire.row_quarantine_reason_to_string reason)

let retained_result ~store ~keeper_name ~encode (source : Q.stimulus) =
  let open Result.Syntax in
  let* files = Eio_guard.run_in_systhread ~label:"keeper-verdict-history" (fun () ->
    read ~store ~keeper_name ~encode) in
  let combine _ (day, _) (entry, finished, first_invalid) =
    let entry = merge_entry entry (Index.find_opt source.post_id day.verdicts) in
    let first_invalid = match first_invalid with None -> day.invalid | Some _ -> first_invalid in
    entry, (finished || Finished.mem source.post_id day.finished), first_invalid in
  let entry, finished, invalid = Index.fold combine files (None, false, None) in
  match Retained.lookup String.equal (Keeper_event_queue_persistence.verdict_fingerprint source)
          entry (Option.is_none invalid) with
  | Import ->
    (* One exact positive confirms the original handoff. Reopening the
       post requires stronger evidence that no terminal row superseded it. *)
    if finished then Ok Keeper_event_queue_persistence.Delivered
    else if Option.is_some invalid then Ok Keeper_event_queue_persistence.Incomplete_transfers
    else Ok Keeper_event_queue_persistence.Forwarded_only
  | Missing -> Ok Keeper_event_queue_persistence.No_record
  | Disagrees -> Error "Task verdict conflicts with a retained queue transition"
  | Incomplete ->
    Error ("incomplete Task verdict history: " ^
      Option.fold ~none:"unavailable" ~some:Wire.row_quarantine_reason_to_string invalid)
