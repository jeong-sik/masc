open Model_inference_metrics_entry
open Model_inference_metrics_reader

module String_map = Map.Make (String)

(* The rows of one file that still count, newest first, and how many rows of
   the file did not parse as JSON. A malformed row counts wherever its file is
   read, as the one-pass reader counts it. *)
type rows =
  { readings : row_reading list
  ; malformed_rows : int
  }

let no_rows = { readings = []; malformed_rows = 0 }

type decision_file =
  { cursor : Dated_jsonl.append_cursor
  ; rows : rows
  ; written_at : float option
      (** The log's write time seen before this read. A later write only
          moves it forward, so the instant named from it comes no later than
          the log really leaves the window. *)
  }

type reading =
  { entries : raw_entry list
  ; cost_read : cost_read_result
  ; decision_read : (unit, decision_read_error) result
  }

type cached_reading =
  { cr_window_minutes : int
  ; cr_observed_at : float
  ; cr_next_change_at : float option
  ; cr_reading : reading
  }

type t =
  { decisions : decision_file String_map.t
  ; unreadable_written_at : float list
      (** Write times of the logs that did not read in the last refresh. Such
          a log stops making the reading unreadable once the window passes
          its write time, with no write. *)
  ; costs : rows Dated_jsonl_kept_days.t
  ; cached_reading : cached_reading option
  }

let empty =
  { decisions = String_map.empty
  ; unreadable_written_at = []
  ; costs = Dated_jsonl_kept_days.empty
  ; cached_reading = None
  }

let take_row ~classify ~since_unix ~source rows = function
  | Dated_jsonl.Malformed_json { path; line_number; detail } ->
    Log.Model_inference_metrics.warn "%s malformed row: %s%s detail=%s" source path
      (match line_number with
       | Some line -> ":" ^ string_of_int line
       | None -> "")
      detail;
    { rows with malformed_rows = rows.malformed_rows + 1 }
  | Dated_jsonl.Parsed json ->
    (match classify ~since_unix json with
     | Row_ignored -> rows
     | Row_schema_violation { error; _ } as reading ->
       Log.Model_inference_metrics.warn "%s schema drop: reason=%s detail=%s" source
         (parse_error_label error) (parse_error_detail error);
       { rows with readings = reading :: rows.readings }
     | Row_entry _ as reading -> { rows with readings = reading :: rows.readings })

let prune ~since_unix rows =
  { rows with readings = List.filter (row_in_window ~since_unix) rows.readings }

(* [Cursor_invalidated] answers only a cursor that was passed, so the read
   from the start cannot be invalidated again. *)
let refresh_decision_file ~since_unix path previous =
  let f = take_row ~classify:decision_row_reading ~since_unix ~source:"decisions.jsonl" in
  let read cursor rows = Dated_jsonl.fold_file_appended_entries_result path ~cursor ~init:rows ~f in
  let from_start () =
    match read None no_rows with
    | Error _ as error -> error
    | Ok (Dated_jsonl.Appended (rows, cursor)) -> Ok (cursor, rows)
    | Ok Dated_jsonl.Cursor_invalidated ->
      Error
        (Dated_jsonl.Io_error
           { operation = Dated_jsonl.Read_file
           ; path
           ; detail = "a read from the start was refused as a moved cursor"
           })
  in
  match previous with
  | None -> from_start ()
  | Some file ->
    (match read (Some file.cursor) file.rows with
     | Error _ as error -> error
     | Ok (Dated_jsonl.Appended (rows, cursor)) -> Ok (cursor, rows)
     | Ok Dated_jsonl.Cursor_invalidated -> from_start ())

let check_eio_cancelled () =
  match Eio_guard.execution_context () with
  | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
  | Eio_guard.Non_eio -> ()
;;

(* A file that does not read this time keeps what it said before; the reading
   counts it unreadable. A file no longer listed is dropped, and so is a file
   last written before the window starts: it is not opened, and once written
   again it is read from its start, as the one-pass reader reads it.

   [nothing_expired] says that no kept row left the window since the last
   refresh. The last value answered is whether the logs still say the same:
   most rows a log gains are ones the reading does not count. *)
let refresh_decisions ~base_path ~since_unix ~nothing_expired kept =
  match decision_log_paths ~base_path with
  | Error () -> kept, [], Error Decision_directory_unavailable, false
  | Ok paths ->
    let decisions, unreadable, unreadable_written_at, changed =
      List.fold_left
        (fun (decisions, unreadable, unreadable_written_at, changed) path ->
          check_eio_cancelled ();
          let written_at = decision_log_written_at path in
          if written_before_window ~since_unix written_at
          then
            let changed = changed || String_map.mem path kept in
            decisions, unreadable, unreadable_written_at, changed
          else
          let previous = String_map.find_opt path kept in
          match refresh_decision_file ~since_unix path previous with
          | Ok (cursor, rows) ->
            (match previous with
             | Some prev when nothing_expired && prev.rows == rows ->
               ( String_map.add path { cursor; rows; written_at } decisions
               , unreadable
               , unreadable_written_at
               , changed )
             | Some _ | None ->
               ( String_map.add path { cursor; rows = prune ~since_unix rows; written_at } decisions
               , unreadable
               , unreadable_written_at
               , true ))
          | Error error ->
            Log.Model_inference_metrics.error "decisions.jsonl read failed: path=%s detail=%s" path
              (Dated_jsonl.read_error_to_string error);
            ( (match previous with
               | Some file -> String_map.add path file decisions
               | None -> decisions)
            , unreadable + 1
            , Option.fold written_at ~none:unreadable_written_at ~some:(fun at ->
                at :: unreadable_written_at)
            , true ))
        (String_map.empty, 0, [], false)
        paths
    in
    let unchanged =
      (not changed)
      && unreadable = 0
      && Int.equal (String_map.cardinal decisions) (String_map.cardinal kept)
    in
    ( decisions
    , unreadable_written_at
    , (if unreadable > 0 then Error (Decision_files_unreadable unreadable) else Ok ())
    , unchanged )

let counted ~since_unix rows =
  let readings = List.filter (row_in_window ~since_unix) rows.readings in
  let entries =
    List.filter_map
      (function
        | Row_entry entry -> Some entry
        | Row_schema_violation _ | Row_ignored -> None)
      readings
  in
  let violations =
    List.length
      (List.filter
         (function
           | Row_schema_violation _ -> true
           | Row_entry _ | Row_ignored -> false)
         readings)
  in
  entries, violations, rows.malformed_rows

let sum_counted ~since_unix all =
  List.fold_left
    (fun (entries, violations, malformed) rows ->
      let e, v, m = counted ~since_unix rows in
      List.rev_append e entries, violations + v, malformed + m)
    ([], 0, 0)
    all

let next_change_of_parts ~decisions ~unreadable_written_at ~costs ~window_minutes ~after =
  let window_s = Float.of_int window_minutes *. 60.0 in
  let since_unix = after -. window_s in
  let leaves_window written_at = Float.succ (written_at +. window_s) in
  let sooner earliest instant =
    if instant <= after
    then earliest
    else (
      match earliest with
      | Some at when at <= instant -> earliest
      | Some _ | None -> Some instant)
  in
  let row earliest = function
    | Row_entry (entry : raw_entry) -> sooner earliest (leaves_window entry.ts_unix)
    | Row_schema_violation { ts_unix = Some ts; _ } -> sooner earliest (leaves_window ts)
    | Row_schema_violation { ts_unix = None; _ } | Row_ignored -> earliest
  in
  let every_row earliest rows = List.fold_left row earliest rows.readings in
  let timeless_rows rows =
    rows.malformed_rows > 0
    || List.exists
         (function
           | Row_schema_violation { ts_unix = None; _ } -> true
           | Row_schema_violation { ts_unix = Some _; _ } | Row_entry _ | Row_ignored -> false)
         rows.readings
  in
  (* A decision log's rows with no time stop counting once the window's start
     passes the log's write time. *)
  let decision_log _path file earliest =
    let earliest = every_row earliest file.rows in
    match file.written_at with
    | Some written_at when timeless_rows file.rows -> sooner earliest (leaves_window written_at)
    | Some _ | None -> earliest
  in
  (* A day file leaves the date range once the window's start passes its
     day, and its malformed rows and timeless violations stop counting. *)
  let cost_day earliest (day : Dated_jsonl_kept_days.day) rows =
    let earliest = every_row earliest rows in
    if rows.malformed_rows > 0 || List.exists (row_in_window ~since_unix) rows.readings
    then sooner earliest (day.starts_at +. Dated_jsonl_kept_days.seconds_per_day +. window_s)
    else earliest
  in
  let earliest = String_map.fold decision_log decisions None in
  let earliest =
    List.fold_left
      (fun earliest written_at -> sooner earliest (leaves_window written_at))
      earliest
      unreadable_written_at
  in
  Dated_jsonl_kept_days.fold costs ~init:earliest ~f:cost_day

(* Between the instant it was read and its next change no kept row leaves the
   window, so both the reading and that next change still stand. *)
let stands_at ~window_minutes ~at cached =
  Int.equal cached.cr_window_minutes window_minutes
  && at >= cached.cr_observed_at
  && (match cached.cr_next_change_at with
      | None -> true
      | Some change -> at < change)

let next_change kept ~window_minutes ~after =
  match kept.cached_reading with
  | Some cached when stands_at ~window_minutes ~at:after cached -> cached.cr_next_change_at
  | Some _ | None ->
    next_change_of_parts
      ~decisions:kept.decisions
      ~unreadable_written_at:kept.unreadable_written_at
      ~costs:kept.costs
      ~window_minutes
      ~after

let refresh ~base_path ~now ~window_minutes kept =
  let since_unix = now -. (Float.of_int window_minutes *. 60.0) in
  let reusable_cached =
    Option.bind kept.cached_reading (fun cached ->
      if stands_at ~window_minutes ~at:now cached then Some cached else None)
  in
  let decisions, unreadable_written_at, files_read, same_decision_rows =
    refresh_decisions
      ~base_path
      ~since_unix
      ~nothing_expired:(Option.is_some reusable_cached)
      kept.decisions
  in
  check_eio_cancelled ();
  let costs_read =
    Dated_jsonl_kept_days.refresh
      (Cost_ledger.store_of_base_path ~base_path)
      ~days:(Dated_jsonl_kept_days.days_between ~since:since_unix ~until:now)
      ~init:no_rows
      ~f:(take_row ~classify:cost_row_reading ~since_unix ~source:"cost ledger")
      kept.costs
  in
  match reusable_cached, same_decision_rows, costs_read with
  | Some cached, true, Ok costs when Dated_jsonl_kept_days.same_values costs kept.costs ->
    { kept with decisions; costs }, cached.cr_reading
  | (Some _ | None), (true | false), Ok costs ->
    let decision_entries, decision_violations, decision_malformed =
      sum_counted ~since_unix (String_map.fold (fun _ file acc -> file.rows :: acc) decisions [])
    in
    let decision_read =
      match files_read with
      | Error _ as error -> error
      | Ok () when decision_malformed > 0 || decision_violations > 0 ->
        Error
          (Decision_rows_invalid
             { malformed_rows = decision_malformed; schema_violation_rows = decision_violations })
      | Ok () -> Ok ()
    in
    let cost_entries, cost_violations, cost_malformed =
      sum_counted ~since_unix (Dated_jsonl_kept_days.fold costs ~init:[] ~f:(fun acc _ rows -> rows :: acc))
    in
    let entries, identity_conflict_rows =
      merge_decision_and_cost_entries decision_entries cost_entries
    in
    if identity_conflict_rows > 0
    then
      Log.Model_inference_metrics.warn "cost ledger exact identity conflict: rows=%d action=excluded"
        identity_conflict_rows;
    let reading =
      { entries
      ; cost_read =
          Ok
            { malformed_rows = cost_malformed
            ; schema_violation_rows = cost_violations
            ; identity_conflict_rows
            }
      ; decision_read
      }
    in
    let cached_reading =
      match decision_read with
      | Ok () ->
        let cr_next_change_at =
          next_change_of_parts
            ~decisions
            ~unreadable_written_at
            ~costs
            ~window_minutes
            ~after:now
        in
        Some
          { cr_window_minutes = window_minutes
          ; cr_observed_at = now
          ; cr_next_change_at
          ; cr_reading = reading
          }
      | Error _ -> None
    in
    { decisions; unreadable_written_at; costs; cached_reading }, reading
  | (Some _ | None), (true | false), Error error ->
    let decision_entries, decision_violations, decision_malformed =
      sum_counted ~since_unix (String_map.fold (fun _ file acc -> file.rows :: acc) decisions [])
    in
    let decision_read =
      match files_read with
      | Error _ as error -> error
      | Ok () when decision_malformed > 0 || decision_violations > 0 ->
        Error
          (Decision_rows_invalid
             { malformed_rows = decision_malformed; schema_violation_rows = decision_violations })
      | Ok () -> Ok ()
    in
    Log.Model_inference_metrics.error "costs/dated read failed: %s"
      (Dated_jsonl.read_error_to_string error);
    ( { decisions; unreadable_written_at; costs = kept.costs; cached_reading = None }
    , { entries = decision_entries; cost_read = Error error; decision_read } )

let max_cached_windows = 8
let max_cached_staleness_s = 900.0

module Window_map = Map.Make (struct
  type t = string * int

  let compare (left_path, left_window) (right_path, right_window) =
    let c = String.compare left_path right_path in
    if c <> 0 then c else Int.compare left_window right_window
end)

type cached_kept_entry =
  { kept_value : t
  ; kept_access_seq : int
  ; kept_updated_at : float
  }

type shared_kept_state =
  { entries : cached_kept_entry Window_map.t
  ; next_seq : int
  }

let empty_shared_state = { entries = Window_map.empty; next_seq = 0 }

(* Lock-free immutable LRU updated via CAS, shared by [Runtime_metrics_history]
   and [Server_model_metrics_stream] across Eio fibers and pool domains. *)
let shared_kept_state : shared_kept_state Atomic.t =
  Atomic.make empty_shared_state

let shared_observer : (base_path:string -> window_minutes:int -> unit) Atomic.t =
  Atomic.make (fun ~base_path:_ ~window_minutes:_ -> ())

let refresh_hook : (base_path:string -> window_minutes:int -> unit) option Atomic.t =
  Atomic.make None

let install_shared_observer observer = Atomic.set shared_observer observer

let rec update_shared_kept_state f =
  let current = Atomic.get shared_kept_state in
  let next, output = f current in
  if Atomic.compare_and_set shared_kept_state current next
  then output
  else update_shared_kept_state f
;;

let entry_is_fresh ~now entry =
  now < entry.kept_updated_at
  || now -. entry.kept_updated_at <= max_cached_staleness_s
;;

let prune_stale_shared_kept ~now entries =
  Window_map.filter (fun _key entry -> entry_is_fresh ~now entry) entries
;;

let oldest_shared_kept_key entries =
  Window_map.fold
    (fun key entry oldest ->
       match oldest with
       | None -> Some (key, entry.kept_access_seq)
       | Some (_oldest_key, oldest_seq) ->
         if entry.kept_access_seq < oldest_seq
         then Some (key, entry.kept_access_seq)
         else oldest)
    entries
    None
  |> Option.map fst
;;

let rec evict_excess_shared_kept entries =
  if Window_map.cardinal entries > max_cached_windows
  then (
    match oldest_shared_kept_key entries with
    | None -> entries
    | Some oldest_key ->
      evict_excess_shared_kept (Window_map.remove oldest_key entries))
  else entries
;;

let load_shared ~base_path ~window_minutes ~now ~fallback =
  let key = base_path, window_minutes in
  update_shared_kept_state (fun state ->
    let entries = prune_stale_shared_kept ~now state.entries in
    match Window_map.find_opt key entries with
    | Some entry when now >= entry.kept_updated_at ->
      let seq = state.next_seq + 1 in
      let entries =
        Window_map.add key { entry with kept_access_seq = seq } entries
      in
      { entries; next_seq = seq }, entry.kept_value
    | Some _ | None -> { state with entries }, fallback)
;;

let peek_shared ~base_path ~window_minutes =
  match
    Window_map.find_opt (base_path, window_minutes)
      (Atomic.get shared_kept_state).entries
  with
  | Some entry -> Some entry.kept_value
  | None -> None
;;

let store_shared ~base_path ~window_minutes ~now kept_value =
  let key = base_path, window_minutes in
  let stored =
    update_shared_kept_state (fun state ->
      let entries = prune_stale_shared_kept ~now state.entries in
      match Window_map.find_opt key entries with
      | Some existing when existing.kept_updated_at > now ->
        { state with entries }, false
      | Some _ | None ->
        let kept_access_seq = state.next_seq + 1 in
        let entries =
          Window_map.add
            key
            { kept_value; kept_access_seq; kept_updated_at = now }
            entries
          |> evict_excess_shared_kept
        in
        { entries; next_seq = kept_access_seq }, true)
  in
  if stored then (Atomic.get shared_observer) ~base_path ~window_minutes
;;

type shared_reading =
  { observed_at : float
  ; kept : t
  ; reading : reading
  }

type path_gate =
  { gate : Cross_context_mutex.t
  ; mutable users : int
  }

let path_gates_mu = Stdlib.Mutex.create ()
let path_gates : (string, path_gate) Hashtbl.t = Hashtbl.create 4

(* Serialize cold/incremental refreshes across distinct windows of the same
   workspace before entering the pool, so concurrent requests for e.g. 30m and
   24h never occupy both read-pool workers simultaneously. Already-active pool
   workers never block on the cross-window gate to stay deadlock-free. *)
let with_base_path_gate base_path f =
  let entry =
    Stdlib.Mutex.protect path_gates_mu (fun () ->
      match Hashtbl.find_opt path_gates base_path with
      | Some entry ->
        entry.users <- entry.users + 1;
        entry
      | None ->
        let entry = { gate = Cross_context_mutex.create (); users = 1 } in
        Hashtbl.replace path_gates base_path entry;
        entry)
  in
  let release_ref () =
    Stdlib.Mutex.protect path_gates_mu (fun () ->
      entry.users <- entry.users - 1;
      if entry.users <= 0 then Hashtbl.remove path_gates base_path)
  in
  Fun.protect ~finally:release_ref (fun () ->
    if Executor_pool_ref.in_worker_context ()
    then
      match Cross_context_mutex.try_with_lock entry.gate f with
      | Some value -> value
      | None -> f ()
    else Cross_context_mutex.with_lock entry.gate f)
;;

let shared_flights : (string * int, shared_reading) Single_flight.t =
  Single_flight.create ()

let run_refresh_once ~base_path ~window_minutes ~fallback ~now =
  let fallback_value =
    match fallback with
    | Some (fallback_at, fallback_val) when now >= fallback_at -> fallback_val
    | Some _ | None -> empty
  in
  let previous =
    load_shared ~base_path ~window_minutes ~now ~fallback:fallback_value
  in
  Option.iter
    (fun hook -> hook ~base_path ~window_minutes)
    (Atomic.get refresh_hook);
  let next, reading = refresh ~base_path ~now ~window_minutes previous in
  store_shared ~base_path ~window_minutes ~now next;
  { observed_at = now; kept = next; reading }
;;

let submit_for_base_path ~name base_path body =
  with_base_path_gate base_path (fun () ->
    Pool_work.submit (Pool_work.cpu ~name body))
;;

let refresh_shared_now ?(name = __FUNCTION__) ?fallback ~base_path ~window_minutes () =
  Single_flight.run shared_flights
    ~key:(base_path, window_minutes)
    ~submit:(submit_for_base_path ~name base_path)
    (fun () ->
      run_refresh_once ~base_path ~window_minutes ~fallback
        ~now:(Time_compat.now ()))
;;

let refresh_shared ?(name = __FUNCTION__) ?fallback ~base_path ~window_minutes ~now () =
  (* Explicit-timestamp refreshes stay separate from live-clock [shared_flights]
     so historical or mock timestamps never leak to live callers and never
     trigger a redundant fallback scan after coalescing on a different [now]. *)
  with_base_path_gate base_path (fun () ->
    Pool_work.submit
      (Pool_work.cpu ~name (fun () ->
         run_refresh_once ~base_path ~window_minutes ~fallback ~now)))
;;

module For_testing = struct
  let reset_shared () = Atomic.set shared_kept_state empty_shared_state

  let with_refresh_hook hook f =
    let previous = Atomic.exchange refresh_hook (Some hook) in
    Fun.protect ~finally:(fun () -> Atomic.set refresh_hook previous) f
  ;;
end
