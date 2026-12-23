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
  | None when not (List.mem_assoc "event" fields) ->
    identified ()
    || (Option.is_some (Json_util.get_string_nonempty json "turn_verdict")
        && Option.is_some (Json_util.get_float json "wall_clock"))
  | None | Some _ -> false
;;

type decision_line =
  | Decision_row of Yojson.Safe.t
  | Other_event
  | Not_json of string
  | Not_an_object

let decision_line line =
  match Yojson.Safe.from_string line with
  | `Assoc fields as json -> if is_turn fields json then Decision_row json else Other_event
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Not_an_object
  | exception Yojson.Json_error detail -> Not_json detail

(* One cell for each decision record, under the name the file system gives
   the file. A record's writers and readers each make their path from the
   workspace and the Keeper's name, and the cell is asked for every time: no
   one holds it. *)
let cells : Yojson.Safe.t option Fact_cell.t File_system_named.t =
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
    | Decision_row json -> Some (Some json)
    | Other_event | Not_json _ | Not_an_object -> None)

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

let belongs_to_trace ~trace_id:expected = function
  | `Assoc fields as json ->
    (match trace_id json with
     | Some id -> String.equal id expected
     | None -> not (List.mem_assoc "trace_id" fields))
  | _ -> false
;;

type reference_turn =
  | Other_trace
  | During of { number : int; started_at : float }
  | After of { number : int; ended_at : float }

let belongs_to_turn ~trace_id:expected ~reference ~number_key ~observed_at row =
  let by_time () =
    match reference with
    | None -> true
    | Some Other_trace -> false
    | Some (During { started_at = boundary; _ } | After { ended_at = boundary; _ }) ->
      Option.exists (fun at -> Float.is_finite at && at >= boundary) (observed_at row)
  in
  belongs_to_trace ~trace_id:expected row &&
  match turn_number number_key row with
  | Some n ->
    let matches =
      match reference with
      | Some Other_trace -> false
      | Some (During { number; _ }) -> n = number
      | Some (After { number; _ }) -> n >= number
      | None -> true
    in
    matches && (Option.is_some (trace_id row) || by_time ())
  | None ->
    (* [unique_member] rejects a repeated key even when its copies agree. *)
    let unnumbered =
      match row with
      | `Assoc fields ->
        not (List.mem_assoc number_key fields) || unique_member number_key row = Some `Null
      | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> false
    in
    unnumbered && by_time ()
;;
