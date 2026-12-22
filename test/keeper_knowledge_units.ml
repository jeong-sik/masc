(** The units export of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1): every unit of one
    Keeper's turn log as a reading question shows it, one JSON row each, in
    log order with its ordinal [index]. Probes name their evidence by the
    unit's line, and the row keeps the content after the stores that hold it
    are cleaned. *)

open Masc
open Keeper_knowledge_json
open Keeper_knowledge_export
module Int_map = Map.Make (Int)

let turn_refs turns_path =
  Turn_store.fold turns_path ~init:Int_map.empty ~f:(fun refs (scanned : Turn_store.scanned) ->
    match scanned.line with
    | Ok (Opened { turn_ref; _ }) -> Int_map.add scanned.at turn_ref refs
    | Ok (Log_started _ | Closed _ | Reset _) | Error (_ : Turn_store.undecodable) -> refs)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

(* Reading takes only the file id, the offset, the covered mark and how far
   the last unit was read from the line it starts at ({!Librarian_cursor}).
   The other fields name Memory, and this export reads no Memory. *)
let no_memory = Agent_core.Checkpoint_objects.digest_of_bytes ""

(* The line production writes for a new turn log. *)
let started ({ id; at; mark } : Turn_store.start) =
  Librarian_log.Started
    { at; turn_log = id; snapshot = no_memory; revision = 0; turn_log_offset = 0; covered = mark }
;;

(* The line a Librarian's skip of [line] writes: reading stands just past
   it, with [line] read whole and the stores at [covered]
   ({!Librarian_store.commit_skip}). *)
let skipped ({ id; at; mark = _ } : Turn_store.start) ~line ~past_line ~covered hole =
  Librarian_log.Committed
    { seq = 0
    ; at
    ; basis = no_memory
    ; after = no_memory
    ; revision = 0
    ; cause = Skip { hole }
    ; effects = Librarian_effects.empty
    ; turn_log = id
    ; turn_log_offset = past_line
    ; covers_through = Through { line; within = Whole }
    ; covered
    ; working_state = None
    }
;;

let input_fault_text : Librarian_unit.input_fault -> string = function
  | Line_unreadable { offset } -> Printf.sprintf "line unreadable at %d" offset
  | Turn_log_replaced { expected = _; observed = _ } -> "turn log replaced"
  | Position_lost { offset; length } -> Printf.sprintf "position %d lost in %d bytes" offset length
  | Content_unreadable { line } -> Printf.sprintf "content unreadable at %d" line
;;

let read_error_text : Librarian_unread.read_error -> string = function
  | Fault fault -> input_fault_text fault
  | Unread { detail } -> detail
;;

(* A line reading stops at, which a Librarian passes only with an
   operator's skip. *)
type passed =
  | Reset_passed of { line : int } (** An unannounced reset. *)
  | Line_passed of { offset : int } (** A line that does not read. *)

let passed_json = function
  | Reset_passed { line } -> `Assoc [ "unannounced_reset", `Int line ]
  | Line_passed { offset } -> `Assoc [ "unreadable_line", `Int offset ]
;;

(* Every unit from the log start. At a line reading stops at, it goes on
   from the line a skip of it writes: past an unannounced reset with the
   stores where the reset left them, past an unreadable line with the stores
   where the units before it ended. The line is recorded. Each pass moves
   past a line break, so reading ends. *)
let rec read_all ~turns_path start line spans passed =
  let* { spans = more; stop; bytes = _ } =
    Librarian_unread.read ~turns_path ~until:To_end line |> Result.map_error read_error_text
  in
  let spans = List.rev_append more spans in
  match stop with
  | Log_end -> Ok (List.rev spans, List.rev passed)
  | Limit_reached -> Error "reading stopped at a limit it was not given"
  | Unannounced_reset { line; past_line; before; after } ->
    read_all ~turns_path start
      (skipped start ~line ~past_line ~covered:after (Unknown_span { before; after }))
      spans
      (Reset_passed { line } :: passed)
  | Unreadable_line { offset; past_line; from; sha; reason = _ } ->
    read_all ~turns_path start
      (skipped start ~line:offset ~past_line ~covered:from (Line_unreadable { offset; sha }))
      spans
      (Line_passed { offset } :: passed)
;;

type shown =
  | Shown of { lacks_parts : bool }
  | Unreadable
  | Unread

(* A turn's unit also names where the turn opened, so a probe's turn is
   placed before the resets announced inside it (RFC §5.1). *)
let unit_row ~stores ~refs index (span : Librarian_unread.span) =
  let opened, turn_ref =
    match span.source with
    | Turn { turn; _ } -> `Int turn, Int_map.find_opt turn refs
    | Announced_reset _ -> `Null, None
  in
  let identity =
    [ "index", `Int index
    ; "line", `Int span.line
    ; "opened_line", opened
    ; "at", `Float span.at
    ; ( "turn_ref"
      , match turn_ref with
        | Some turn_ref -> `String (Ids.Turn_ref.to_string turn_ref)
        | None -> `Null )
    ]
  in
  match Librarian_unit_content.read stores span ~take:Rest_of_unit with
  | Ok { unit; ends = _ } ->
    let json = Librarian_question.unit_json 0 unit in
    ( Shown { lacks_parts = not (List.is_empty unit.missing) }
    , `Assoc (identity @ [ "sha256", `String (sha256_hex (Yojson.Safe.to_string json)); "unit", json ]) )
  | Error (Unreadable { line = _ }) -> Unreadable, `Assoc (identity @ [ "content", `String "unreadable" ])
  | Error (Unread { detail }) ->
    Unread, `Assoc (identity @ [ "content", `String "unread"; "detail", `String detail ])
;;

type tally =
  { shown : int
  ; lacking : int
  ; unreadable : int
  ; unread : int
  }

let count tally = function
  | Shown { lacks_parts } ->
    { tally with shown = tally.shown + 1; lacking = (tally.lacking + if lacks_parts then 1 else 0) }
  | Unreadable -> { tally with unreadable = tally.unreadable + 1 }
  | Unread -> { tally with unread = tally.unread + 1 }
;;

let units place ~out =
  let stores : Librarian_unit_content.stores =
    { session_dir = (fun ~session -> Keeper_types_support.keeper_session_dir place.config session)
    ; base_path = place.config.base_path
    ; keeper_name = place.keeper
    }
  in
  let turns_path = place.turns_path in
  let* start = log_start turns_path in
  let* spans, passed = read_all ~turns_path start (started start) [] [] in
  (* Read after the units, so every [Opened] they name is in the map. *)
  let* refs = turn_refs turns_path in
  let* tally =
    write_private out (fun channel ->
      write_row channel
        (`Assoc
            [ "schema", `String Keeper_knowledge_contract.units_schema
            ; "keeper", `String place.keeper
            ; "log_id", `String (Turn_log.Log_id.to_string start.id)
            ]);
      let units, tally =
        List.fold_left
          (fun (index, tally) span ->
             let shown, row = unit_row ~stores ~refs index span in
             write_row channel row;
             index + 1, count tally shown)
          (0, { shown = 0; lacking = 0; unreadable = 0; unread = 0 })
          spans
      in
      (* Written last, so a file cut before it is refused when read. *)
      write_row channel
        (`Assoc
            [ "end", `Assoc [ "units", `Int units; "passed", `List (List.map passed_json passed) ] ]);
      Ok tally)
  in
  (* Read back as the judge reads it: a row it would refuse shows here. *)
  let* (_ : string), (_ : Keeper_knowledge_evidence.unit_row list) = Keeper_knowledge_evidence.read_units out in
  Ok
    (Printf.sprintf "units %d (%d lack parts), unreadable %d, unread %d, lines passed %d" tally.shown
       tally.lacking tally.unreadable tally.unread (List.length passed))
;;
