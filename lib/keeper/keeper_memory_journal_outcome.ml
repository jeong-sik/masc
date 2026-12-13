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

let counts ~keepers_dir ~keeper_id ~log_path trend =
  let snapshot () =
    let project snap bytes = snap, Agent_core.Checkpoint_objects.digest_of_bytes bytes in
    match Keeper_memory_snapshot_read.read ~keepers_dir ~keeper_id ~project with
    | Ok image -> image
    | Error _ -> None
  in
  let successor () =
    match Librarian_log_store.read_tail log_path with
    | Ok (Written { last = Committed c; _ }) -> Some c
    | Ok (Written { last = Started _; _ } | Nothing_written) | Error _ -> None
  in
  Trend.points trend ~snapshot ~successor
;;

let read_after_scan ~after_scan ~keepers_dir ~keeper_id =
  let log_path = Librarian_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let previous () = Stdlib.Mutex.protect kept_mu (fun () -> Hashtbl.find_opt kept log_path) in
  let store value = Stdlib.Mutex.protect kept_mu (fun () -> Hashtbl.replace kept log_path value) in
  let clear () = Stdlib.Mutex.protect kept_mu (fun () -> Hashtbl.remove kept log_path) in
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    match Unix.lstat log_path with
    | exception Unix.Unix_error (Unix.ENOENT, _, _) ->
      clear ();
      empty
    | exception Unix.Unix_error (err, _, _) ->
      let prior = Option.value ~default:empty (previous ()) in
      { prior with
        read_error = Some (Printf.sprintf "%s: %s" log_path (Unix.error_message err))
      ; skipped_rows = None
      }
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
       | Error err ->
         let prior = Option.value ~default:empty (previous ()) in
         { prior with
           read_error = Some (Private_jsonl_scan.error_to_string err)
         ; skipped_rows = None
         }
       | Ok (trend, last_success_at, skipped_rows) ->
         after_scan ();
         let facts_by_hour =
           counts ~keepers_dir ~keeper_id ~log_path trend
           |> List.fold_left
                (fun points (recorded_at, facts) ->
                   keep_newest_hours (place { recorded_at; facts } points))
                []
         in
         let outcome = { last_success_at; facts_by_hour; read_error = None; skipped_rows } in
         store outcome;
         outcome))
;;

let read ~keepers_dir ~keeper_id =
  read_after_scan ~after_scan:Fun.id ~keepers_dir ~keeper_id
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

module For_testing = struct
  let read = read_after_scan
end
