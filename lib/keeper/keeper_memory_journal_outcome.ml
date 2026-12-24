type facts_at_hour =
  { recorded_at : float
  ; facts : int
  }

let trend_hours = 168
let seconds_per_hour = 3600.

(* The clock hour a time falls in, counted from the epoch. *)
let hour time = Float.to_int (Float.floor (time /. seconds_per_hour))

type skipped_rows =
  { count : int
  ; first_offset : int
  ; first_reason : Librarian_log_store.undecodable
  }

type t =
  { last_success_at : float option
  ; facts_by_hour : facts_at_hour list
  ; read_error : string option
  ; skipped_rows : skipped_rows option
  }

let empty =
  { last_success_at = None; facts_by_hour = []; read_error = None; skipped_rows = None }
;;

let kept : (string, t) Hashtbl.t = Hashtbl.create 16
let kept_mu = Stdlib.Mutex.create ()

(* Points stay oldest first, one per hour. A line from a clock that stepped
   back goes to its own hour's place. *)
let rec place point = function
  | [] -> [ point ]
  | held :: later ->
    let order = Int.compare (hour point.recorded_at) (hour held.recorded_at) in
    if order < 0
    then point :: held :: later
    else if order = 0
    then point :: later
    else held :: place point later
;;

(* Keep at most [trend_hours] points: the hours that end with the newest one. *)
let keep_newest_hours points =
  match List.rev points with
  | [] -> []
  | newest :: _ ->
    let first = hour newest.recorded_at - trend_hours + 1 in
    List.filter (fun point -> hour point.recorded_at >= first) points
;;

let is_librarian_cause = function
  | Librarian_log.Read _
  | Librarian_log.Make_room _
  | Librarian_log.Molt_and_synthesize _ -> true
  | Librarian_log.Direct _
  | Librarian_log.Adopt _
  | Librarian_log.Skip _
  | Librarian_log.Checkpoint _ -> false
;;

let note_skipped_row skipped ~at ~reason =
  match skipped with
  | None -> Some { count = 1; first_offset = at; first_reason = reason }
  | Some first -> Some { first with count = first.count + 1 }
;;

let skipped_rows_message { count; first_offset; first_reason } =
  let reason =
    match first_reason with
    | Librarian_log_store.Not_json -> "invalid JSON"
    | Librarian_log_store.Inconsistent fault -> Librarian_log_store.inconsistency_to_string fault
    | Librarian_log_store.Malformed _ -> "invalid commit log record"
  in
  Printf.sprintf
    "skipped %d unreadable %s (first at byte %d, %s)"
    count
    (if count = 1 then "row" else "rows")
    first_offset
    reason
;;

module Trend = Keeper_memory_journal_trend

let with_evidence ~keepers_dir ~keeper_id ~log_path resolve =
  let snapshot () =
    let project snap bytes = snap, Agent_core.Checkpoint_objects.digest_of_bytes bytes in
    Keeper_memory_snapshot_read.read ~keepers_dir ~keeper_id ~project
    |> Result.map_error (function
      | Keeper_memory_snapshot_read.Unreadable detail | Undecodable detail -> detail)
  in
  let successor () =
    match Librarian_log_store.read_tail log_path with
    | Ok (Written { last = Committed c; _ }) -> Some c
    | Ok (Written { last = Started _; _ } | Nothing_written) | Error _ -> None
  in
  resolve ~snapshot ~successor
;;

let counts ~keepers_dir ~keeper_id ~log_path trend =
  with_evidence ~keepers_dir ~keeper_id ~log_path (fun ~snapshot ~successor ->
    let snapshot () = Result.value (snapshot ()) ~default:None in
    Trend.points trend ~snapshot ~successor)
;;

let recent_inline ~keepers_dir ~keeper_id ~limit =
  if limit <= 0 then Ok []
  else
    let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
    let tail = Queue.create () in
    let before = ref 0 in
    let latest = ref None in
    let advance running (c : Librarian_log.commit) =
      let retained = max 0 (running - List.length c.effects.removed) in
      retained, retained + List.length c.effects.added
    in
    let push row =
      Queue.add row tail;
      if Queue.length tail > limit then
        match Queue.take tail with
        | _, Error _ -> ()
        | _, Ok commit -> before := snd (advance !before commit)
    in
    let scan () ({ at; line } : Librarian_log_store.scanned) =
      match line with
      | Ok (Librarian_log.Started _) -> ()
      | Ok (Librarian_log.Committed commit) ->
        (* Replay needs the original commit. Keep only its ordinary effects in the page. *)
        latest := Some commit;
        let effects = Librarian_effects.ordinary_projection commit.effects in
        push (at, Ok { commit with effects })
      | Error err -> push (at, Error err)
    in
    match Librarian_log_store.fold log_path ~init:() ~f:scan with
    | Error err -> Error (Private_jsonl_scan.error_to_string err)
    | Ok () ->
      let newest = Queue.fold (fun acc item -> item :: acc) [] tail in
      let closing =
        match !latest with
        | Some commit when List.exists (fun (_, line) -> Result.is_ok line) newest ->
          with_evidence ~keepers_dir ~keeper_id ~log_path (Trend.closing_count commit)
        | Some _ | None -> Ok None
      in
      let walk step initial rows =
        List.fold_left
          (fun (running, acc) (offset, row) ->
             match row with
             | Error err -> running, (offset, Error err) :: acc
             | Ok c ->
               let retained, next = step running c in
               next, (offset, Ok (c, retained)) :: acc)
          (initial, []) rows
        |> snd
      in
      match closing with
      | Error _ as error -> error
      | Ok None -> Ok (List.rev (walk advance !before (List.rev newest)))
      | Ok (Some count) ->
        let undo running (c : Librarian_log.commit) =
          let retained = max 0 (running - List.length c.effects.added) in
          retained, retained + List.length c.effects.removed
        in
        Ok (walk undo count newest)
;;

type scan =
  | Missing of string
  | Unavailable of t
  | Scanned of
      { keepers_dir : string
      ; keeper_id : string
      ; log_path : string
      ; trend : Trend.t
      ; last_success_at : float option
      ; skipped_rows : skipped_rows option
      }

let scan ~keepers_dir ~keeper_id =
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let unavailable detail =
    let prior = Stdlib.Mutex.protect kept_mu (fun () -> Hashtbl.find_opt kept log_path) in
    let prior = Option.value ~default:empty prior in
    Unavailable { prior with read_error = Some detail; skipped_rows = None }
  in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Unix.lstat log_path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Missing log_path
    | exception Unix.Unix_error (err, _, _) ->
      unavailable (Printf.sprintf "%s: %s" log_path (Unix.error_message err))
    | _ ->
      (match
         Librarian_log_store.fold log_path ~init:(Trend.empty, None, None)
           ~f:(fun (trend, last_success_at, skipped) ({ at; line } : Librarian_log_store.scanned) ->
             match line with
             | Ok line ->
               let last_success_at =
                 match line with
                 | Committed c when is_librarian_cause c.cause && Keeper_memory_time.displayable c.at ->
                   Some c.at
                 | Started _ | Committed _ -> last_success_at
               in
               Trend.append trend line, last_success_at, skipped
             | Error reason -> trend, last_success_at, note_skipped_row skipped ~at ~reason)
       with
       | Error err -> unavailable (Private_jsonl_scan.error_to_string err)
       | Ok (trend, last_success_at, skipped_rows) ->
         Scanned { keepers_dir; keeper_id; log_path; trend; last_success_at; skipped_rows }))
;;

let finish = function
  | Missing _ -> empty
  | Unavailable outcome -> outcome
  | Scanned { keepers_dir; keeper_id; log_path; trend; last_success_at; skipped_rows } ->
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      let facts_by_hour =
        counts ~keepers_dir ~keeper_id ~log_path trend
        |> List.fold_left
             (fun points (recorded_at, facts) ->
                keep_newest_hours (place { recorded_at; facts } points))
             []
      in
      { last_success_at; facts_by_hour; read_error = None; skipped_rows })
;;

let read ~keepers_dir ~keeper_id =
  (* Keep both phases on the same I/O worker for a complete read. *)
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let journal = scan ~keepers_dir ~keeper_id in
    let outcome = finish journal in
    Stdlib.Mutex.protect kept_mu (fun () ->
      match journal with
      | Missing path -> Hashtbl.remove kept path
      | Unavailable _ -> ()
      | Scanned { log_path; _ } -> Hashtbl.replace kept log_path outcome);
    outcome)
;;

let within ~now points =
  if not (Keeper_memory_time.valid now) then []
  else
    let last = hour now in
    let first = last - trend_hours + 1 in
    List.filter
      (fun point ->
         Keeper_memory_time.displayable point.recorded_at &&
         let at = hour point.recorded_at in
         at >= first && at <= last)
      points
;;

let facts_by_hour_to_json points =
  `List
    (List.map
       (fun point ->
          `Assoc [ "recorded_at", `Float point.recorded_at; "facts", `Int point.facts ])
       points)
;;
