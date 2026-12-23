let decision_window_bytes = 40_000
let decision_window_lines = 20

(* A row of at most this many bytes, newline counted, is the newest row a
   read finds after it was appended. The reader takes the file's last
   [decision_window_bytes] bytes and, when they do not start at the file's
   start, drops their first piece, up to the first newline. The row is the
   file's last line. When it is not also the first, the byte before it is
   the newline that ends the line before. With the row one byte shorter than
   the window, that newline is the window's first byte: the dropped piece
   ends there and is not the row. A row as long as the window then starts at
   the window's first byte, and the reader drops it as the piece the window
   may have cut. A row that is the file's only line is found whatever its
   length; the bound does not look at what the file held. *)
let fits_tail row =
  Fact_cell_laws.decision_visible
    decision_window_bytes decision_window_lines (String.length row)

let unique_member key = function
  | `Assoc fields ->
    let rec search = function
      | [] -> None
      | (name, value) :: rest ->
        if not (String.equal name key) then search rest
        else if List.mem_assoc key rest then None
        else Some value
    in
    search fields
  | _ -> None
;;

let turn_number key json =
  match unique_member key json with
  | Some (`Int n) when n >= 0 -> Some n
  | _ -> None
;;

let trace_id json =
  match unique_member "trace_id" json with
  | Some (`String id) when String.trim id <> "" -> Some id
  | _ -> None
;;

(* A turn, a tool call, a memory lookup and a later evaluation share
   this file. Only a turn can replace a turn. Older rows lack [event]. *)
let is_turn fields json =
  let identified () =
    Option.is_some (turn_number "turn_id" json)
    || (match unique_member "terminal_reason" json with
        | Some (`Assoc _) -> true
        | _ -> false)
  in
  match unique_member "event" json with
  | Some (`String "turn") -> identified ()
  | None when not (List.mem_assoc "event" fields) -> identified ()
  | None | Some _ -> false
;;

type observation =
  { turn : Yojson.Safe.t option
  ; activity : (float * int option) option
  }

let empty = { turn = None; activity = None }

let time json =
  match unique_member "ts_unix" json with
  | Some (`Float ts) when Float.is_finite ts -> Some ts
  | Some (`Int n) -> Some (float_of_int n)
  | Some _ | None -> None
;;

let of_turn json =
  { turn = Some json
  ; activity = Option.map (fun ts -> ts, turn_number "turn_id" json) (time json)
  }
;;

type decision_line =
  | Decision_row of Yojson.Safe.t
  | Tool_call of float
  | Other_event
  | Not_json of string
  | Not_an_object

let decision_line line =
  match Yojson.Safe.from_string line with
  | `Assoc fields as json ->
    if is_turn fields json then Decision_row json
    else (
      match unique_member "event" json with
      | Some (`String "tool_exec") ->
        (match time json with Some ts -> Tool_call ts | None -> Other_event)
      | Some _ | None -> Other_event)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Not_an_object
  | exception Yojson.Json_error detail -> Not_json detail
;;

(* The log is append ordered. A tool call can advance Goal activity but
   its position within a run is never a Keeper turn. Stop at the first
   turn. Both readers share this scan and the writer's invalidations. *)
let observe_lines ~on_invalid lines =
  let rec scan last activity = function
    | [] -> { turn = None; activity }
    | line :: rest ->
      match decision_line line with
      | Decision_row json ->
        (match activity with
         | None -> of_turn json
         | Some _ -> { turn = Some json; activity })
      | Tool_call ts ->
        let activity = match activity with None -> Some (ts, None) | Some _ -> activity in
        scan false activity rest
      | Other_event -> scan false activity rest
      | Not_json detail ->
        on_invalid ~last (Some detail);
        scan false activity rest
      | Not_an_object ->
        on_invalid ~last None;
        scan false activity rest
  in
  scan true None (List.rev lines)
;;

(* One cell for each decision record, under the name the file system gives
   the file. A record's writers and readers each make their path from the
   workspace and the Keeper's name, and the cell is asked for every time: no
   one holds it. *)
let cells : observation Fact_cell.t File_system_named.t =
  File_system_named.create Fact_cell.make

let absolute path =
  if Filename.is_relative path
  then Filename.concat (Config_dir_resolver.current_working_dir ()) path
  else path

let newest_decision ~path ~read =
  if Fact_cell.kept_in_this_process ()
  then (
    let resolved = File_system_named.resolve cells (absolute path) in
    Fact_cell.fill resolved.File_system_named.entry ~read)
  else (
    match read () with
    | Ok row -> Fact_cell.Read_not_kept row
    | Error error -> Fact_cell.Read_failed error)

type appended =
  | To_the_file_there
  | After_a_rotation

(* The value after [row] was appended, whatever it was before: the row is the
   record's last line. [None] when the row is not one a read is sure to
   answer with. *)
let decision_after row =
  if not (fits_tail row)
  then None
  else (
    match decision_line row with
    | Decision_row json -> Some (of_turn json)
    | Tool_call _ | Other_event | Not_json _ | Not_an_object -> None)

let appending_decision ~path ~row append =
  Jsonl_row.require_single row;
  let spelling = absolute path in
  let resolved = File_system_named.resolve cells spelling in
  let cell = resolved.File_system_named.entry in
  let seen = Fact_cell.see cell in
  (* The file may by now be another cell's: it did not exist and another
     spelling made it first, or it was renamed away and made again. The row
     then went by that cell unseen. *)
  let cell_the_file_has_now () = File_system_named.another_entry_now cells resolved spelling in
  match append () with
  | exception exn ->
    let backtrace = Printexc.get_raw_backtrace () in
    (* Whether the file was rotated before the failure is not known. *)
    File_system_named.removed cells;
    Fact_cell.forget cell;
    Option.iter Fact_cell.forget (cell_the_file_has_now ());
    Printexc.raise_with_backtrace exn backtrace
  | appended ->
    (match appended with
     | After_a_rotation -> File_system_named.removed cells
     | To_the_file_there -> ());
    Fact_cell.settle cell seen ~step:(fun _ -> decision_after row);
    (match cell_the_file_has_now () with
     | None -> ()
     | Some now ->
       Fact_cell.forget now;
       Fact_cell.forget cell)

let decision_records_removed () =
  File_system_named.removed cells;
  List.iter Fact_cell.forget (File_system_named.entries cells)
