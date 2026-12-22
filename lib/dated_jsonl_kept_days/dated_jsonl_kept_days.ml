type day =
  { date : string
  ; starts_at : float
  }

let seconds_per_day = 86_400.0

(* [Float.rem] takes the sign of the dividend. Before the epoch, a
   nonzero remainder puts midnight one day below the truncated multiple. *)
let day_of ts =
  let remainder = Float.rem ts seconds_per_day in
  let multiple = ts -. remainder in
  let starts_at = if remainder < 0. then multiple -. seconds_per_day else multiple in
  { date = Jsonl_writer.day_key ~ts:starts_at; starts_at }
;;

let days_between ~since ~until =
  if since > until
  then []
  else (
    let last = day_of until in
    let rec from (day : day) acc =
      if day.starts_at > last.starts_at
      then List.rev acc
      else from (day_of (day.starts_at +. seconds_per_day)) (day :: acc)
    in
    from (day_of since) [])
;;

type 'a file =
  { path : string
  ; day : day
  ; cursor : Dated_jsonl.append_cursor
  ; value : 'a
  }

(* Oldest day first; a day's files in the order the store lists them. *)
type 'a t = 'a file list

let empty = []

(* [Cursor_invalidated] answers only a cursor that was passed, so the read
   from the start below cannot be invalidated again. *)
let read_file ~init ~f ~(previous : 'a file option) path =
  let read cursor value =
    Dated_jsonl.fold_selected_file_appended_entries_result path ~cursor ~init:value ~f
  in
  let from_start () =
    match read None init with
    | Error _ as error -> error
    | Ok (Dated_jsonl.Appended (value, cursor)) -> Ok (cursor, value)
    | Ok Dated_jsonl.Cursor_invalidated ->
      Error
        (Dated_jsonl.Io_error
           { operation = Dated_jsonl.Check_selection
           ; path
           ; detail = "a read from the start was refused as a moved cursor"
           })
  in
  match previous with
  | None -> from_start ()
  | Some file ->
    (match read (Some file.cursor) file.value with
     | Error _ as error -> error
     | Ok (Dated_jsonl.Appended (value, cursor)) -> Ok (cursor, value)
     | Ok Dated_jsonl.Cursor_invalidated -> from_start ())
;;

let same_kept_files left right =
  List.equal
    (fun (a : 'a file) (b : 'a file) ->
       a.cursor == b.cursor
       && a.value == b.value
       && String.equal a.path b.path
       && String.equal a.day.date b.day.date
       && Float.equal a.day.starts_at b.day.starts_at)
    left
    right
;;

module Months = Map.Make (String)

(* Request each selected month once. A sparse list of dates must not
   inspect directories for the intervening months. Layout owns all day
   and rotation syntax, including the order of numbered segments. *)
let paths_by_date store ~refresh days =
  let open Result.Syntax in
  let rec group months = function
    | [] -> Ok months
    | { date; _ } :: rest ->
      (match Dated_jsonl.Layout.parse_date date with
       | None -> Error (Dated_jsonl.Invalid_date_range { since = date; until = date })
       | Some (month, _) ->
         let extend = function
           | None -> Some (date, date)
           | Some (first, last) ->
             Some ((if String.compare date first < 0 then date else first),
                   (if String.compare date last > 0 then date else last))
         in
         group (Months.update month extend months) rest)
  in
  let* months = group Months.empty days in
  let by_date = Hashtbl.create (List.length days) in
  let rec list_months = function
    | [] -> Ok by_date
    | (month, (since, until)) :: rest ->
      let* paths = Dated_jsonl.range_day_file_paths_result ~refresh store ~since ~until in
      (* Prepend from the newest file so that each day keeps store order. *)
      List.iter
        (fun path ->
          let day = Dated_jsonl.Layout.day_number_of_day_file_name (Filename.basename path) in
          let date = month ^ "-" ^ day in
          let others = Option.value (Hashtbl.find_opt by_date date) ~default:[] in
          Hashtbl.replace by_date date (path :: others))
        (List.rev paths);
      list_months rest
  in
  list_months (Months.bindings months)
;;

let selected_files store ~refresh days =
  let open Result.Syntax in
  match days with
  | [] -> Ok []
  | [ day ] ->
    let* paths =
      Dated_jsonl.range_day_file_paths_result ~refresh store ~since:day.date ~until:day.date
    in
    Ok [ day, paths ]
  | _ :: _ :: _ ->
    let* by_date = paths_by_date store ~refresh days in
    Ok
      (List.map (fun day ->
         day, Option.value (Hashtbl.find_opt by_date day.date) ~default:[]) days)
;;

let previous_files = function
  | [] -> (fun _ -> None)
  | [ file ] -> (fun path -> if String.equal path file.path then Some file else None)
  | kept ->
    let index = Hashtbl.create (List.length kept) in
    List.iter (fun file -> Hashtbl.replace index file.path file) kept;
    Hashtbl.find_opt index
;;

let refresh store ~days ~init ~f kept =
  let open Result.Syntax in
  let previous = previous_files kept in
  let rec over_files (day : day) acc = function
    | [] -> Ok acc
    | path :: rest ->
      (match read_file ~init ~f ~previous:(previous path) path with
       | Error _ as error -> error
       | Ok (cursor, value) -> over_files day ({ path; day; cursor; value } :: acc) rest)
  in
  let rec over_days acc = function
    | [] -> Ok (List.rev acc)
    | (day, paths) :: rest ->
      let* acc = over_files day acc paths in
      over_days acc rest
  in
  let* selected = selected_files store ~refresh:false days in
  let* next = over_days [] selected in
  if same_kept_files next kept then Ok kept
  else (
    (* A rotation between two reads can change which rows a current
       filename holds. Check the ordered membership independently before
       publishing any new cursors. Never replay [f] on a failed read. *)
    let* after = selected_files store ~refresh:true days in
    if List.equal (fun (_, a) (_, b) -> List.equal String.equal a b) selected after
    then (
      let rec check = function
        | [] -> Ok next
        | file :: rest ->
          let* () = Dated_jsonl.check_append_cursor file.cursor in
          check rest
      in
      check next)
    else
      Error
        (Dated_jsonl.Io_error
           { operation = Dated_jsonl.Check_selection
           ; path = Dated_jsonl.base_dir store
           ; detail = "selected day files changed during incremental read"
           }))
;;

let fold kept ~init ~f =
  List.fold_left (fun acc (file : _ file) -> f acc file.day file.value) init kept
;;
