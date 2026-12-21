(** Exports from a live workspace for the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).

    [units] writes every unit of one Keeper's turn log as a reading question
    shows it, one JSON row each, in log order with its ordinal [index].
    Probes name their evidence by the unit's line, and the row keeps the
    content after the stores that hold it are cleaned.

    [received] writes the memory blocks the named turns received, read from
    the Keeper's prompt captures: what the current system gave each probe
    turn. Each row also names where the current Librarian had read to when
    the blocks were assembled, which replay keeps.

    The rows hold conversation content, so their file belongs in the
    operator's private evaluation directory, never in the repository. *)

open Masc
open Keeper_knowledge_json
module Turn_log = Keeper_turn_log
module Turn_store = Keeper_turn_log_store
module Int_map = Map.Make (Int)
module String_map = Map.Make (String)


type place =
  { config : Workspace.config
  ; keeper : string
  ; turns_path : string
  }

let place ~config ~keeper =
  { config
  ; keeper
  ; turns_path =
      Turn_store.path_for_keepers_dir ~keepers_dir:(Workspace.keepers_runtime_dir config) ~keeper_id:keeper
  }
;;

(* The blocks that carry the Keeper's own memory into a turn. Every
   constructor is listed so a new block needs a decision here. The personal
   facts a connector adds to [Dynamic_context] are also the Keeper's memory,
   but the capture leaves them out, so the baseline cannot see them (RFC
   §5.1). *)
let is_memory_block : Prompt_block_id.t -> bool = function
  | Memory_os_recall | Librarian_working_context | Recalled_memory | Recalled_memory_status ->
    true
  | Keeper_instructions
  | Dynamic_context
  | Active_goals
  | Direct_input_source
  | Completion_authority
  | Goals_awaiting_proof
  | Constitution_amendments
  | Temporal_summary
  | Operator_note
  | Skill_compositions
  | Arrived_stimuli
  | Meter -> false
;;

let log_start turns_path =
  match Turn_store.read_start turns_path with
  | Error error -> Error (Turn_store.read_error_to_string error)
  | Ok None -> Error ("no turn log at " ^ turns_path)
  | Ok (Some start) -> Ok start
;;

let commit_log_path place =
  Librarian_log_store.path_for_keepers_dir
    ~keepers_dir:(Config_dir_resolver.keepers_dir_for_base_path ~base_path:place.config.base_path)
    ~keeper_id:place.keeper
;;

(* {1 Units} *)

let turn_refs turns_path =
  Turn_store.fold turns_path ~init:Int_map.empty ~f:(fun refs (scanned : Turn_store.scanned) ->
    match scanned.line with
    | Ok (Opened { turn_ref; _ }) -> Int_map.add scanned.at turn_ref refs
    | Ok (Log_started _ | Closed _ | Reset _) | Error (_ : Turn_store.undecodable) -> refs)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

(* The line a Librarian holds before it reads anything, the one production
   writes for a new turn log. Reading checks the file's id, offset 0 and the
   covered mark. It does not look at [snapshot] or [revision], which name
   Memory, and this export reads no Memory. Used only when the commit log
   names no position in this turn log. *)
let started ({ id; at; mark } : Turn_store.start) =
  Librarian_log.Started
    { at
    ; turn_log = id
    ; snapshot = Agent_core.Checkpoint_objects.digest_of_bytes ""
    ; revision = 0
    ; turn_log_offset = 0
    ; covered = mark
    }
;;

(* The oldest line the commit log keeps for [log_id]. Reading starts there,
   where the current Librarian started: a line before it, such as a reset
   an operator passed, is not read again, and units before it are not
   exported. *)
let first_line log_path ~log_id =
  Librarian_log_store.fold log_path ~init:None ~f:(fun first (scanned : Librarian_log_store.scanned) ->
    match first, scanned.line with
    | Some _, (Ok (Started _ | Committed _) | Error (_ : Librarian_log_store.undecodable)) -> first
    | None, Error (_ : Librarian_log_store.undecodable) -> None
    | None, (Ok (Started { turn_log; _ } | Committed { turn_log; _ }) as line) ->
      if Turn_log.Log_id.equal turn_log log_id then Result.to_option line else None)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

let offset_of : Librarian_log.line -> int = function
  | Started { turn_log_offset; _ } | Committed { turn_log_offset; _ } -> turn_log_offset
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

type stop =
  | Whole_log
  | Stopped_at of string
  (** Reading stops at a line a Librarian passes only with an operator's
      skip. The units after it are not in the file. *)

let stop_of : Librarian_unread.stop -> stop = function
  | Log_end -> Whole_log
  | Limit_reached -> Stopped_at "limit reached"
  | Unannounced_reset { line; past_line = _; before = _; after = _ } ->
    Stopped_at (Printf.sprintf "unannounced reset at %d" line)
  | Unreadable_line { offset; past_line = _; from = _; sha = _; reason = _ } ->
    Stopped_at (Printf.sprintf "unreadable line at %d" offset)
;;

type shown =
  | Shown of { lacks_parts : bool }
  | Unreadable
  | Unread

let unit_row ~stores ~refs index (span : Librarian_unread.span) =
  let turn_ref =
    match span.source with
    | Turn { turn; _ } -> Int_map.find_opt turn refs
    | Announced_reset _ -> None
  in
  let identity =
    [ "index", `Int index
    ; "line", `Int span.line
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

(* [Ok (summary, stop)]. A [Stopped_at] file holds a prefix of the log. *)
let units place ~out =
  let stores : Librarian_unit_content.stores =
    { session_dir = (fun ~session -> Keeper_types_support.keeper_session_dir place.config session)
    ; base_path = place.config.base_path
    ; keeper_name = place.keeper
    }
  in
  let turns_path = place.turns_path in
  let* start = log_start turns_path in
  let* first = first_line (commit_log_path place) ~log_id:start.id in
  let from, line =
    match first with
    | Some line -> "commit_log", line
    | None -> "log_start", started start
  in
  let* { spans; stop; bytes = _ } =
    Librarian_unread.read ~turns_path ~until:To_end line |> Result.map_error read_error_text
  in
  (* Read after the units, so every [Opened] they name is in the map. *)
  let* refs = turn_refs turns_path in
  let stop = stop_of stop in
  let* tally =
    write_private out (fun channel ->
      write_row channel
        (`Assoc
            [ "schema", `String Keeper_knowledge_contract.units_schema
            ; "keeper", `String place.keeper
            ; "log_id", `String (Turn_log.Log_id.to_string start.id)
            ; "from", `String from
            ; "from_offset", `Int (offset_of line)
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
            [ ( "end"
              , `Assoc
                  [ "units", `Int units
                  ; ( "stop"
                    , match stop with
                      | Whole_log -> `String "log_end"
                      | Stopped_at where -> `String where )
                  ] )
            ]);
      Ok tally)
  in
  Ok
    ( Printf.sprintf "units %d (%d lack parts), unreadable %d, unread %d" tally.shown tally.lacking
        tally.unreadable tally.unread
    , stop )
;;

(* {1 Received} *)

type position =
  { written_at : float
  ; offset : int
  }

(* The positions the commit log names in [log_id], newest first, and how
   many of its lines do not decode. A line written for another turn log is
   not a position in this one. *)
let positions log_path ~log_id =
  Librarian_log_store.fold log_path ~init:([], 0)
    ~f:(fun (newest_first, undecodable) (scanned : Librarian_log_store.scanned) ->
      let here at turn_log offset =
        if Turn_log.Log_id.equal turn_log log_id
        then { written_at = at; offset } :: newest_first, undecodable
        else newest_first, undecodable
      in
      match scanned.line with
      | Ok (Started { at; turn_log; turn_log_offset; _ }) -> here at turn_log turn_log_offset
      | Ok (Committed { at; turn_log; turn_log_offset; _ }) -> here at turn_log turn_log_offset
      | Error (_ : Librarian_log_store.undecodable) -> newest_first, undecodable + 1)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

(* When each turn of the current log opened. *)
let opened_times turns_path =
  Turn_store.fold turns_path ~init:String_map.empty ~f:(fun times (scanned : Turn_store.scanned) ->
    match scanned.line with
    | Ok (Opened { turn_ref; at; _ }) -> String_map.add (Ids.Turn_ref.to_string turn_ref) at times
    | Ok (Log_started _ | Closed _ | Reset _) | Error (_ : Turn_store.undecodable) -> times)
  |> Result.map_error Private_jsonl_scan.error_to_string
;;

(* The last commit-log line written at or before [time]. Every unit before
   its [offset] was written; a unit read only in part counts as unread.
   [`Null] when no line is that old, as after the log was compacted: the
   archive is not read. *)
let read_to positions time =
  match List.find_opt (fun { written_at; _ } -> Float.compare written_at time <= 0) positions with
  | Some { written_at; offset } -> `Assoc [ "offset", `Int offset; "written_at", `Float written_at ]
  | None -> `Null
;;

type received =
  | Captured
  | Uncaptured
  | Failed

(* Where the current Librarian had read to, at two bounds: when the turn
   opened and when its capture was written. The blocks were assembled in
   between. Replay writes only to the first bound, so the new engine never
   sees a commit the current system could not have seen (RFC §5.1). *)
let received_row place ~positions ~opened turn_ref =
  let id = "turn_ref", `String (Ids.Turn_ref.to_string turn_ref) in
  match String_map.find_opt (Ids.Turn_ref.to_string turn_ref) opened with
  | None -> Failed, `Assoc [ id; "error", `String "turn not in the current turn log" ]
  | Some opened_at ->
    (match Keeper_prompt_capture.read_turn ~config:place.config ~keeper:place.keeper ~turn_ref with
     | Ok capture ->
       let blocks =
         List.filter_map
           (fun ({ id; text } : Keeper_prompt_capture.block) ->
              if is_memory_block id
              then
                Some
                  (`Assoc
                      [ "id", `String (Prompt_block_id.to_string id)
                      ; "sha256", `String (sha256_hex text)
                      ; "text", `String text
                      ])
              else None)
           capture.blocks
       in
       ( Captured
       , `Assoc
           [ id
           ; "opened_at", `Float opened_at
           ; "captured_at", `Float capture.captured_at
           ; ( "librarian_read_to"
             , `Assoc
                 [ "by_open", read_to positions opened_at
                 ; "by_capture", read_to positions capture.captured_at
                 ] )
           ; "blocks", `List blocks
           ] )
     | Error (Turn_not_captured _) -> Uncaptured, `Assoc [ id; "captured", `Bool false ]
     | Error
         (( Unknown_keeper _
          | Not_captured
          | Store_read_failed _
          | Malformed _
          | Invalid_artifact_reference _
          | Artifact_read_failed _
          | Artifact_missing _
          | Artifact_length_mismatch _ ) as error) ->
       Failed, `Assoc [ id; "error", `String (Keeper_prompt_capture.read_error_to_string error) ])
;;

let received place ~out turn_refs =
  let* start = log_start place.turns_path in
  let* opened = opened_times place.turns_path in
  let* positions, undecodable = positions (commit_log_path place) ~log_id:start.id in
  let* captured, uncaptured, failed =
    write_private out (fun channel ->
      write_row channel
        (`Assoc
            [ "schema", `String Keeper_knowledge_contract.received_schema
            ; "keeper", `String place.keeper
            ; "log_id", `String (Turn_log.Log_id.to_string start.id)
            ; "commit_log_undecodable", `Int undecodable
            ]);
      List.fold_left
        (fun (captured, uncaptured, failed) turn_ref ->
           let kind, row =
             match Ids.Turn_ref.of_string turn_ref with
             | Some turn_ref -> received_row place ~positions ~opened turn_ref
             | None -> Failed, `Assoc [ "turn_ref", `String turn_ref; "error", `String "not a turn ref" ]
           in
           write_row channel row;
           match kind with
           | Captured -> captured + 1, uncaptured, failed
           | Uncaptured -> captured, uncaptured + 1, failed
           | Failed -> captured, uncaptured, failed + 1)
        (0, 0, 0) turn_refs
      |> Result.ok)
  in
  Ok
    (Printf.sprintf "turns captured %d, not captured %d, failed %d, undecodable commit lines %d"
       captured uncaptured failed undecodable)
;;
