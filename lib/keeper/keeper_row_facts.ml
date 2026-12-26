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

let unique_string key json =
  match unique_member key json with
  | Some (`String value) when String.trim value <> "" -> Some value
  | _ -> None
;;

let trace_id = unique_string "trace_id"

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

let unique_time key json =
  let display ts = if Keeper_memory_time.displayable ts then Some ts else None in
  match unique_member key json with
  | Some (`Float ts) -> display ts
  | Some (`Int n) -> display (float_of_int n)
  | Some _ | None -> None
;;

let receipt_end json =
  match unique_member "ended_at" json with
  | Some (`String raw) ->
    Option.map (fun ts -> ts, raw) (Masc_domain.parse_iso8601_opt raw)
  | Some _ | None -> None
;;

let time = unique_time "ts_unix"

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

(* The two observations have independent stopping points. An untimed
   turn still supplies the verdict. Only the row with the clock can
   supply the turn ID of that activity. *)
let observe_lines ~on_invalid lines =
  let rec scan last observed = function
    | [] -> observed
    | line :: rest ->
      let next =
        match decision_line line with
        | Decision_row json ->
          let row = of_turn json in
          let first a b = match a with Some _ -> a | None -> b in
          { turn = first observed.turn row.turn; activity = first observed.activity row.activity }
        | Tool_call ts ->
          if Option.is_some observed.activity then observed
          else { observed with activity = Some (ts, None) }
        | Other_event -> observed
        | Not_json detail ->
          on_invalid ~last (Some detail);
          observed
        | Not_an_object ->
          on_invalid ~last None;
          observed
      in
      if Option.is_some next.turn && Option.is_some next.activity then next
      else scan false next rest
  in
  scan true empty (List.rev lines)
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

(* What a read finds in the row when it is the file's last. *)
type decision_row = observation option

let decision_row text =
  Jsonl_row.require_single text;
  if not (fits_tail text)
  then None
  else (
    match decision_line text with
    | Decision_row json -> Some (of_turn json)
    | Tool_call _ | Other_event | Not_json _ | Not_an_object -> None)

type appended =
  | To_the_file_there
  | After_a_rotation

(* A new turn without a clock may displace the last activity beyond
   either tail boundary. Re-read in that case. With no prior activity,
   or on a fresh file, the turn is sufficient to answer both questions. *)
let decision_after appended row previous =
  match row with
  | None -> None
  | Some current ->
    (match appended, current.activity, previous.activity with
     | To_the_file_there, None, Some _ -> None
     | To_the_file_there, Some _, _ | To_the_file_there, None, None
     | After_a_rotation, _, _ -> Some current)

let appending_decision ~path append =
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
  | row, appended ->
    (match appended with
     | After_a_rotation -> File_system_named.removed cells
     | To_the_file_there -> ());
    Fact_cell.settle cell seen ~step:(decision_after appended row);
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
