(** See [.mli]. *)

module Day = Keeper_efficiency_day

let saved_dirname = Masc_entry.(name Keeper_efficiency)
let saved_schema = "masc.keeper-efficiency-cache/v13"

(* Batch saves by the size of the source read since the last checkpoint.
   Costs also retain the identity and usable amounts of automatic settlements
   so later duplicate claims can remove them after a restart. *)
let save_after_bytes = 16 * 1024 * 1024

type ledger =
  | Costs
  | Tool_calls

let string_of_ledger = function
  | Costs -> "costs"
  | Tool_calls -> "tool_calls"
;;

let ledger_of_string = function
  | "costs" -> Ok Costs
  | "tool_calls" -> Ok Tool_calls
  | other -> Error ("unknown ledger: " ^ other)
;;

(* Files of one ledger's month share a directory, so the inode names one of
   them. The device is left out: its number can change with a reboot. *)
module File_map = Map.Make (struct
    type t = ledger * int

    let compare (ledger, inode) (other_ledger, other_inode) =
      match ledger, other_ledger with
      | Costs, Tool_calls -> -1
      | Tool_calls, Costs -> 1
      | Costs, Costs | Tool_calls, Tool_calls -> Int.compare inode other_inode
    ;;
  end)

(* [read_to] is the offset behind the last row of each file that [count]
   holds. *)
type day = {
  count : Day.t;
  read_to : int File_map.t;
}

let no_rows = { count = Day.empty; read_to = File_map.empty }

module Date_map = Map.Make (String)

type month = {
  days : day Date_map.t;
  settlements : Day.month option;
  unsaved_bytes : int;  (** Rows counted since the last save was tried. *)
}

let nothing_read = { days = Date_map.empty; settlements = None; unsaved_bytes = 0 }

(* ------------------------------------------------------------------ *)
(* The saved month *)

let saved_path ~masc_root ~month =
  Filename.concat (Filename.concat masc_root saved_dirname) (month ^ ".json")
;;

module Decode = Json_decode_fields

let file_to_json ((ledger, inode), read_to) =
  `Assoc
    [ "ledger", `String (string_of_ledger ledger)
    ; "inode", `Int inode
    ; "read_to", `Int read_to
    ]
;;

let file_of_json json =
  let open Result.Syntax in
  let* ledger = Decode.required_string_field json "ledger" in
  let* ledger = ledger_of_string ledger in
  let* inode = Decode.required_int_field json "inode" in
  let* read_to = Decode.required_nonnegative_int_field json "read_to" in
  Ok ((ledger, inode), read_to)
;;

let day_to_json (date, { count; read_to }) =
  `Assoc
    (("date", `String date)
     :: ("files", `List (List.map file_to_json (File_map.bindings read_to)))
     :: Day.to_fields count)
;;

let day_of_json json =
  let open Result.Syntax in
  let* date = Decode.required_string_field json "date" in
  let* files = Decode.required_list_field json "files" in
  let* files = Decode.decode_list "files" file_of_json files in
  let* count = Day.of_json json in
  Ok (date, { count; read_to = File_map.of_list files })
;;

let days_to_json days =
  `Assoc
    [ "schema", `String saved_schema
    ; "days", `List (List.map day_to_json (Date_map.bindings days))
    ]
;;

let days_of_json json =
  let open Result.Syntax in
  let* schema = Decode.required_string_field json "schema" in
  if not (String.equal schema saved_schema) then Error ("another schema: " ^ schema)
  else
    let* days = Decode.required_list_field json "days" in
    let* days = Decode.decode_list "days" day_of_json days in
    Ok (Date_map.of_list days)
;;

let load path =
  match Fs_compat.load_file_opt path with
  | None -> Ok nothing_read
  | Some content ->
    (match Result.bind (Json_util.parse content) days_of_json with
     | Ok days -> Ok { nothing_read with days }
     | Error detail ->
       Log.Metrics.warn "efficiency month %s is counted again from the ledgers: %s" path detail;
       Ok nothing_read)
  | exception Sys_error detail -> Error ("saved efficiency month: " ^ detail)
;;

(* A month that is not saved is only counted again after a restart, so a failed
   save does not fail the read. *)
let save path days =
  let failed detail = Log.Metrics.warn "efficiency month %s was not saved: %s" path detail in
  match
    Fs_compat.mkdir_p (Filename.dirname path);
    Fs_compat.save_file_atomic path (Yojson.Safe.to_string (days_to_json days))
  with
  | Ok () -> ()
  | Error detail -> failed detail
  | exception Sys_error detail -> failed detail
  | exception Unix.Unix_error (error, operation, argument) ->
    failed (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))
;;

(* ------------------------------------------------------------------ *)
(* Ledger files *)

let store_error ledger detail =
  Error (Printf.sprintf "%s store: %s" (string_of_ledger ledger) detail)
;;

let unix_error ledger error operation argument =
  store_error ledger
    (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message error))
;;

let store_of ledger ~masc_root =
  match ledger with
  | Costs -> Cost_ledger.store_of_masc_root masc_root
  | Tool_calls ->
    Dated_jsonl.open_store
      Dated_jsonl.Store.(at (root_of_masc_dir masc_root) Root.Tool_calls)
;;

(* The paths of each date, in the order of [dates]. *)
let paths ledger ~masc_root ~dates =
  match Dated_jsonl.observe_day_file_paths (store_of ledger ~masc_root) ~dates with
  | Ok (paths, _listing) -> Ok paths
  | Error error -> store_error ledger (Dated_jsonl.read_error_to_string error)
;;

let list_files ~masc_root ~dates =
  let open Result.Syntax in
  let* costs = paths Costs ~masc_root ~dates in
  let+ tool_calls = paths Tool_calls ~masc_root ~dates in
  let of_ledger ledger = List.map (fun path -> ledger, path) in
  List.map2
    (fun costs tool_calls -> of_ledger Costs costs @ of_ledger Tool_calls tool_calls)
    costs tool_calls
;;

type file = {
  ledger : ledger;
  path : string;
  inode : int;
  size : int;
}

let inspect (ledger, path) =
  match Unix.lstat path with
  | stats when stats.Unix.st_kind = Unix.S_REG ->
    Ok (Some { ledger; path; inode = stats.Unix.st_ino; size = stats.Unix.st_size })
  | _ -> store_error ledger ("not a regular file: " ^ path)
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (error, operation, argument) ->
    unix_error ledger error operation argument
;;

let count_rows { ledger; path; inode = _; size = _ } ~from count =
  let add_row =
    match ledger with
    | Costs -> Day.add_cost_row
    | Tool_calls -> Day.add_tool_row
  in
  match
    Fs_compat.fold_appended_lines ~path ~from ~init:count ~f:(fun count line ->
        match Yojson.Safe.from_string line with
        | json -> add_row count json
        | exception Yojson.Json_error _ ->
          (match ledger with Costs -> Day.reject_cost_row count | Tool_calls -> Day.reject_tool_row count))
  with
  | counted -> Ok counted
  | exception Sys_error detail -> store_error ledger detail
  | exception Unix.Unix_error (error, operation, argument) ->
    unix_error ledger error operation argument
;;

(* ------------------------------------------------------------------ *)
(* Counting *)

type step =
  | Unchanged
  | Counted of { day : day; bytes : int }
  | Files_renamed
      (** A file of the day got another name while it was read, so what was read
          under the old name may belong to another file. *)

let rec count_files (day, bytes) = function
  | [] -> Ok (day, bytes)
  | file :: rest ->
    let open Result.Syntax in
    let key = file.ledger, file.inode in
    let from = Option.value (File_map.find_opt key day.read_to) ~default:0 in
    let* count, read_to =
      if from = file.size then Ok (day.count, from) else count_rows file ~from day.count
    in
    count_files
      ({ count; read_to = File_map.add key read_to day.read_to }, bytes + read_to - from)
      rest
;;

let same_name (_ledger, path) (_other_ledger, other_path) = String.equal path other_path

let read_day ~masc_root ~date ~files prior =
  let open Result.Syntax in
  let* inspected = Masc_result_list.map inspect files in
  let inspected = List.filter_map Fun.id inspected in
  let sizes =
    File_map.of_list
      (List.map (fun { ledger; inode; size; path = _ } -> (ledger, inode), size) inspected)
  in
  if File_map.equal Int.equal prior.read_to sizes then Ok Unchanged
  else
    let same_names () =
      let+ now = list_files ~masc_root ~dates:[ date ] in
      List.equal (List.equal same_name) [ files ] now
    in
    let* inspected_what_was_listed = same_names () in
    if not inspected_what_was_listed then Ok Files_renamed
    else
      let rows_are_gone =
        File_map.exists
          (fun file read_to ->
             match File_map.find_opt file sizes with
             | Some size -> size < read_to
             | None -> true)
          prior.read_to
      in
      let* day, bytes =
        count_files ((if rows_are_gone then no_rows else prior), 0) inspected
      in
      let+ read_what_was_inspected = same_names () in
      if read_what_was_inspected then Counted { day; bytes } else Files_renamed
;;

(* ------------------------------------------------------------------ *)
(* Months *)

(* A gateway window reads the months it touches, and the month view one. *)
let kept_months = 8

(* By [saved_path]. Read and changed only by the holder of [turn]. *)
let months : (string, month) Hashtbl.t = Hashtbl.create kept_months

let keep path month =
  let month =
    if month.unsaved_bytes < save_after_bytes then month
    else (
      save path month.days;
      { month with unsaved_bytes = 0 })
  in
  if Hashtbl.length months >= kept_months && not (Hashtbl.mem months path)
  then Hashtbl.reset months;
  Hashtbl.replace months path month;
  month
;;

let with_day { days; unsaved_bytes; settlements } ~date ~day ~bytes =
  { settlements
  ; days =
      (if File_map.is_empty day.read_to then Date_map.remove date days
       else Date_map.add date day days)
  ; unsaved_bytes = unsaved_bytes + bytes
  }
;;

(* Every counted day is kept at once. The first read of a month is long (7 GB
   of rows on a live workspace, 2026-12), and its caller may stop waiting
   before it ends. *)
let rec read_days ~masc_root ~path ~dates month =
  let open Result.Syntax in
  let* listed = list_files ~masc_root ~dates in
  let rec each month = function
    | [] -> Ok month
    | (date, files) :: rest ->
      let prior = Option.value (Date_map.find_opt date month.days) ~default:no_rows in
      let* step = read_day ~masc_root ~date ~files prior in
      (match step with
       | Unchanged -> each month rest
       | Counted { day; bytes } -> each (keep path (with_day month ~date ~day ~bytes)) rest
       | Files_renamed -> read_days ~masc_root ~path ~dates month)
  in
  each month (List.combine dates listed)
;;

let dates_of month =
  List.init 31 (fun day -> Printf.sprintf "%s-%02d" month (day + 1))
  |> List.filter (fun date -> Option.is_some (Dated_jsonl.Layout.parse_date date))
;;

(* A read suspends while it holds its turn: a file is read by a system-thread
   job. [Query.keeperEfficiency] runs as a job of a pool worker, where several
   jobs are fibers of one domain, so the next read has to wait as a fiber. An
   OS mutex is locked again by the thread that already holds it, which
   [Stdlib.Mutex] refuses with [Sys_error] (#52360). *)
let turn = Cross_context_mutex.create ()

let read ~masc_root ~month =
  match dates_of month with
  | [] -> Error ("invalid month: " ^ month)
  | dates ->
    Cross_context_mutex.with_lock turn (fun () ->
        let open Result.Syntax in
        let path = saved_path ~masc_root ~month in
        let* known =
          match Hashtbl.find_opt months path with
          | Some known -> Ok known
          | None -> load path
        in
        let+ month = read_days ~masc_root ~path ~dates known in
        let days =
          List.map (fun (date, day) -> date, day.count) (Date_map.bindings month.days)
        in
        let settlements = Day.collect ~previous:month.settlements days in
        let _ = keep path { month with settlements = Some settlements } in
        days, settlements)
;;
