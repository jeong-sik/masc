open Result.Syntax
open Tool_metrics_sql
module Hours = Map.Make (Int)

let hour_of ts = Float.to_int (Float.floor ts) / Masc_time_constants.hour_int
let start_of_hour hour = Float.of_int (hour * Masc_time_constants.hour_int)

let caller_of_statement statement index =
  match Sqlite3.column statement index with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.TEXT text ->
    Ok (if String.trim text = "" then None else Some text)
  | ( Sqlite3.Data.NONE
    | Sqlite3.Data.INT _
    | Sqlite3.Data.FLOAT _
    | Sqlite3.Data.BLOB _ ) as other ->
    Error ("tool metric caller is not text: " ^ Sqlite3.Data.to_string_debug other)

let select =
  "SELECT e.ts, e.tool_name, e.disposition, e.duration_ms, s.result_bytes, \
   c.failure_class, k.caller \
   FROM tool_metric_events e \
   LEFT JOIN tool_metric_result_sizes s ON s.record_id = e.record_id \
   LEFT JOIN tool_metric_failure_classes c ON c.record_id = e.record_id \
   LEFT JOIN tool_metric_callers k ON k.record_id = e.record_id"
;;

(* A tool and a Keeper are named by many calls. One string serves them all. *)
let shared names name =
  match Hashtbl.find_opt names name with
  | Some kept -> kept
  | None ->
    Hashtbl.add names name name;
    name
;;

let sample_of_statement ~names statement =
  let* disposition =
    Tool_metrics_series.disposition_of_string (Sqlite3.column_text statement 2)
  in
  (* NULL is a call whose size was not recorded, not a call of size zero. *)
  let* result_bytes =
    match Sqlite3.column statement 4 with
    | Sqlite3.Data.NULL -> Ok None
    | Sqlite3.Data.INT bytes -> Ok (Some (Int64.to_int bytes))
    | (Sqlite3.Data.NONE | Sqlite3.Data.FLOAT _ | Sqlite3.Data.TEXT _ | Sqlite3.Data.BLOB _) as other ->
      Error
        ("tool metric result size is not an integer: " ^ Sqlite3.Data.to_string_debug other)
  in
  (* NULL is a failure whose class was not recorded, or a call that did not fail. *)
  let* failure_class =
    match Sqlite3.column statement 5 with
    | Sqlite3.Data.NULL -> Ok None
    | Sqlite3.Data.TEXT text ->
      (match Tool_result.tool_failure_class_of_string text with
       | Some failure_class -> Ok (Some failure_class)
       | None -> Error ("unknown persisted tool metric failure class: " ^ text))
    | (Sqlite3.Data.NONE | Sqlite3.Data.INT _ | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _) as other ->
      Error
        ("tool metric failure class is not text: " ^ Sqlite3.Data.to_string_debug other)
  in
  let* caller = caller_of_statement statement 6 in
  Ok
    { Tool_metrics_series.ts = Sqlite3.column_double statement 0
    ; tool_name = shared names (Sqlite3.column_text statement 1)
    ; disposition
    ; duration_ms = Sqlite3.column_double statement 3
    ; result_bytes
    ; failure_class
    ; caller = Option.map (shared names) caller
    }
;;

(* Rows are only ever added, under a rowid above every other, or deleted by
   age. *)
type row = { rowid : int; record_id : string }

type unreadable = { ts : float; tool_name : string; error : string }

type calls = { samples : Tool_metrics_series.sample list; unreadable : unreadable list }

type t = calls Hours.t

let no_calls = { samples = []; unreadable = [] }

let add_at ts add hours =
  Hours.update
    (hour_of ts)
    (fun calls -> Some (add (Option.value calls ~default:no_calls)))
    hours
;;

type held =
  { file : Sqlite_database_file.t
  ; first_hour : int  (** every stored call of this hour and later is in [hours] *)
  ; read_to : row  (** the last row of the table when it was read *)
  ; asked_hour : int  (** the first hour a read asked for since [hours] last lost any *)
  ; hours : t
  ; names : (string, string) Hashtbl.t
  }

(* [held] is replaced, and its [names] added to, only under [lock]. Everything
   done under it is a blocking C call, so no fiber waits for the lock while
   another fiber of its own thread has it. *)
let lock = Mutex.create ()
let held : held option ref = ref None
let forget () = Mutex.protect lock (fun () -> held := None)

let in_snapshot db f =
  let* () = exec db ~operation:"begin reading tool metrics" "BEGIN" in
  match f () with
  | Ok value ->
    let* () = exec db ~operation:"finish reading tool metrics" "COMMIT" in
    Ok value
  | Error _ as error ->
    ignore (exec db ~operation:"roll back reading tool metrics" "ROLLBACK" : (unit, string) result);
    error
;;

let last_row db =
  let operation = "find the last tool metric" in
  with_statement
    db
    ~operation
    "SELECT rowid, record_id FROM tool_metric_events ORDER BY rowid DESC LIMIT 1"
    (fun statement ->
       let found = ref None in
       let* (_ : int) =
         fold_statement db statement ~operation ~f:(fun row ->
           found
           := Some { rowid = Sqlite3.column_int row 0; record_id = Sqlite3.column_text row 1 };
           Ok ())
       in
       Ok !found)
;;

(* The time of the oldest call still stored among the rows up to [row]. *)
let oldest_up_to db { rowid; record_id = _ } =
  let operation = "find the oldest tool metric read" in
  with_statement
    db
    ~operation
    "SELECT ts FROM tool_metric_events WHERE rowid <= ?1 ORDER BY ts LIMIT 1"
    (fun statement ->
       let* () = bind_all db statement ~operation [ Sqlite3.Data.INT (Int64.of_int rowid) ] in
       let oldest = ref None in
       let* (_ : int) =
         fold_statement db statement ~operation ~f:(fun row ->
           oldest := Some (Sqlite3.column_double row 0);
           Ok ())
       in
       Ok !oldest)
;;

let still_stored db { rowid; record_id } =
  let operation = "find the last tool metric read" in
  with_statement
    db
    ~operation
    "SELECT 1 FROM tool_metric_events WHERE rowid = ?1 AND record_id = ?2"
    (fun statement ->
       let* () =
         bind_all
           db
           statement
           ~operation
           [ Sqlite3.Data.INT (Int64.of_int rowid); Sqlite3.Data.TEXT record_id ]
       in
       let* rows = fold_statement db statement ~operation ~f:(fun _ -> Ok ()) in
       Ok (rows = 1))
;;

let add_rows db ~names ~where values hours =
  let operation = "read tool metric calls" in
  with_statement db ~operation (select ^ where) (fun statement ->
    let* () = bind_all db statement ~operation values in
    let hours = ref hours in
    let* (_ : int) =
      fold_statement db statement ~operation ~f:(fun row ->
        let read =
          let* call = sample_of_statement ~names row in
          let* () = Tool_metrics_series.validate_sample call in
          Ok call
        in
        match read with
        | Ok call ->
          hours
          := add_at
               call.ts
               (fun calls -> { calls with samples = call :: calls.samples })
               !hours;
          Ok ()
        | Error error ->
          let ts = Sqlite3.column_double row 0 in
          if Float.is_finite ts
          then (
            let failed = { ts; tool_name = shared names (Sqlite3.column_text row 1); error } in
            hours
            := add_at
                 ts
                 (fun calls -> { calls with unreadable = failed :: calls.unreadable })
                 !hours;
            Ok ())
          else Error error)
    in
    Ok !hours)
;;

(* Every call from [hour] on. [None] when the table is empty. *)
let load db ~file ~hour =
  let* last_row = last_row db in
  match last_row with
  | None -> Ok None
  | Some read_to ->
    let names = Hashtbl.create 256 in
    let* hours =
      add_rows
        db
        ~names
        ~where:" WHERE e.ts >= ?1"
        [ Sqlite3.Data.FLOAT (start_of_hour hour) ]
        Hours.empty
    in
    Ok (Some { file; first_hour = hour; read_to; asked_hour = hour; hours; names })
;;

let last_hour hours = Option.map fst (Hours.max_binding_opt hours)

let without_calls_before ts hours =
  let hour = hour_of ts in
  let _, at_hour, later = Hours.split hour hours in
  match at_hour with
  | None -> later
  | Some calls ->
    Hours.add
      hour
      { samples =
          List.filter (fun (call : Tool_metrics_series.sample) -> call.ts >= ts) calls.samples
      ; unreadable = List.filter (fun (row : unreadable) -> row.ts >= ts) calls.unreadable
      }
      later
;;

(* [kept] as the table has it now. Finding its last row again says that the
   table was not rebuilt and that every row added since has a higher rowid.
   [None] when that row is gone. *)
let extend db (kept : held) ~hour =
  let* last_row = last_row db in
  let* same_table = still_stored db kept.read_to in
  let* oldest = oldest_up_to db kept.read_to in
  match last_row, oldest with
  | Some last_row, Some oldest when same_table ->
    let* hours =
      (* [+e.ts] keeps SQLite on the rowid range, which is the short one. *)
      add_rows
        db
        ~names:kept.names
        ~where:" WHERE e.rowid > ?1 AND +e.ts >= ?2"
        [ Sqlite3.Data.INT (Int64.of_int kept.read_to.rowid)
        ; Sqlite3.Data.FLOAT (start_of_hour kept.first_hour)
        ]
        (without_calls_before oldest kept.hours)
    in
    let asked_hour = Int.min hour kept.asked_hour in
    Ok
      (Some
         (if Option.equal Int.equal (last_hour hours) (last_hour kept.hours)
          then { kept with read_to = last_row; asked_hour; hours }
          else
            { kept with
              read_to = last_row
            ; first_hour = asked_hour
            ; asked_hour = hour
            ; hours = Hours.filter (fun held_hour _ -> held_hour >= asked_hour) hours
            }))
  | (Some _ | None), (Some _ | None) -> Ok None
;;

let reaches kept ~file ~hour =
  Sqlite_database_file.same kept.file file && kept.first_hour <= hour
;;

(* The snapshot is taken under the lock, so it is never older than the one
   [held] came from. *)
let extend_held db ~file ~hour =
  Mutex.protect lock (fun () ->
    match !held with
    | Some kept when reaches kept ~file ~hour ->
      let* extended = in_snapshot db (fun () -> extend db kept ~hour) in
      held := extended;
      Ok extended
    | Some _ | None -> Ok None)
;;

(* A first read of a month takes seconds, so it does not hold the lock. Of two
   that ran together, the one that reaches further back stays. *)
let load_and_hold db ~file ~hour =
  let* loaded = in_snapshot db (fun () -> load db ~file ~hour) in
  Option.iter
    (fun kept ->
       Mutex.protect lock (fun () ->
         match !held with
         | Some other when reaches other ~file ~hour -> ()
         | Some _ | None -> held := Some kept))
    loaded;
  Ok loaded
;;

let read ~file db ~since =
  let hour = hour_of since in
  let* extended = extend_held db ~file ~hour in
  let* current =
    match extended with
    | Some _ -> Ok extended
    | None -> load_and_hold db ~file ~hour
  in
  Ok
    (match current with
     | Some kept -> kept.hours
     | None -> Hours.empty)
;;

let iter calls ~since ~f ~unreadable =
  let rec each_unreadable : unreadable list -> _ = function
    | [] -> Ok ()
    | row :: rest when row.ts < since -> each_unreadable rest
    | row :: rest ->
      let* () = unreadable row in
      each_unreadable rest
  in
  let rec each_sample : Tool_metrics_series.sample list -> _ = function
    | [] -> Ok ()
    | call :: rest when call.ts < since -> each_sample rest
    | call :: rest ->
      (match f call with
       | Ok () -> each_sample rest
       | Error _ as error -> error)
  in
  let each calls =
    let* () = each_unreadable calls.unreadable in
    each_sample calls.samples
  in
  let rec each_hour hours =
    match Seq.uncons hours with
    | None -> Ok ()
    | Some ((_, calls), later) ->
      (match each calls with
       | Ok () -> each_hour later
       | Error _ as error -> error)
  in
  each_hour (Hours.to_seq_from (hour_of since) calls)
;;
