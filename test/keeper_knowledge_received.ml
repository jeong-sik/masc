(** The received-memory export of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1): the memory blocks
    the named turns received, read from the Keeper's prompt captures, and the
    last working state committed when each capture was written, read from the
    commit log. A request can carry an older state, or none, so the README
    asks for each probe turn to be compared with what was sent. Each row also names where the current Librarian had read to when the
    blocks were assembled, which replay keeps. *)

open Masc
open Keeper_knowledge_json
open Keeper_knowledge_export
module String_map = Map.Make (String)

type position =
  { written_at : float
  ; offset : int
  ; working_state : string option (** The state in force once this line was written. *)
  ; unreadable_after : bool
    (** The line after it does not decode, so what was read and written next
        is not known. *)
  }

(* The positions the commit log names in [log_id], newest first, and how
   many of its lines do not decode. A line written for another turn log is
   not a position in this one. *)
let positions log_path ~log_id =
  Librarian_log_store.fold log_path ~init:([], 0)
    ~f:(fun (newest_first, undecodable) (scanned : Librarian_log_store.scanned) ->
      let here at turn_log offset working_state =
        if Turn_log.Log_id.equal turn_log log_id
        then
          { written_at = at; offset; working_state; unreadable_after = false } :: newest_first, undecodable
        else newest_first, undecodable
      in
      match scanned.line with
      | Ok (Started { at; turn_log; turn_log_offset; _ }) -> here at turn_log turn_log_offset None
      | Ok (Committed { at; turn_log; turn_log_offset; working_state; _ }) ->
        here at turn_log turn_log_offset working_state
      | Error (_ : Librarian_log_store.undecodable) ->
        (match newest_first with
         | [] -> []
         | newest :: older -> { newest with unreadable_after = true } :: older), undecodable + 1)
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

(* The last commit-log line written at or before [time]. [None] when no line
   is that old, as after the log was compacted: the archive is not read. *)
let position_at positions time =
  List.find_opt (fun { written_at; _ } -> Float.compare written_at time <= 0) positions
;;

(* Reading had passed every unit before [offset]; a unit read only in part is
   not passed. A unit the Librarian skipped is passed too: what it said is
   this system's loss (RFC §5.1). *)
let read_to = function
  | Some { written_at; offset; working_state = _; unreadable_after = _ } ->
    `Assoc [ "offset", `Int offset; "written_at", `Float written_at ]
  | None -> `Null
;;

let working_state = function
  | Some { working_state = Some text; _ } -> `String text
  | Some { working_state = None; _ } | None -> `Null
;;

let unreadable_after = function
  | Some { unreadable_after; _ } -> unreadable_after
  | None -> false
;;

type received =
  | Captured
  | Uncaptured
  | Failed

(* Where the current Librarian had read to, at two bounds: when the turn
   opened and when its capture was written. The blocks were assembled in
   between. Replay writes only to the first bound, so the new engine never
   sees a commit the current system could not have seen (RFC §5.1). The
   working state is that of the second bound, as the blocks are. *)
let received_row place ~positions ~opened turn_ref =
  let id = "turn_ref", `String (Ids.Turn_ref.to_string turn_ref) in
  match String_map.find_opt (Ids.Turn_ref.to_string turn_ref) opened with
  | None -> Failed, `Assoc [ id; "error", `String "turn not in the current turn log" ]
  | Some opened_at ->
    (match Keeper_prompt_capture.read_turn ~config:place.config ~keeper:place.keeper ~turn_ref with
     | Ok capture ->
       let at_open = position_at positions opened_at in
       let at_capture = position_at positions capture.captured_at in
       if unreadable_after at_open || unreadable_after at_capture
       then
         ( Failed
         , `Assoc
             [ id; "error", `String "a commit-log line after the last readable one does not decode" ] )
       else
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
             ; "librarian_read_to", `Assoc [ "by_open", read_to at_open; "by_capture", read_to at_capture ]
             ; "working_state", working_state at_capture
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

(* Which turns to export: the ones named, or every turn the Keeper's
   capture store keeps. *)
type turns =
  | Named of string list
  | Every_captured

(* Every turn the capture store keeps, oldest first, and how many of its
   rows the store refused. [max_int] asks for every row it keeps; no blob
   is opened. [Keeper_prompt_capture.read_turn] stops at a refused row, so
   each one also fails the turns captured before it. *)
let captured_turns place =
  match Keeper_prompt_capture.list_recent ~config:place.config ~keeper:place.keeper ~limit:max_int with
  | Ok { ip_entries; ip_skipped_rows; ip_keeper = _ } ->
    Ok
      ( List.rev_map (fun (entry : Keeper_prompt_capture.index_entry) -> Ids.Turn_ref.to_string entry.ie_turn_ref) ip_entries
      , ip_skipped_rows )
  | Error error -> Error (Keeper_prompt_capture.read_error_to_string error)
;;

let received place ~out turns =
  (* Named turns are read without listing the store, so its refused rows are
     not counted. *)
  let* turn_refs, refused_rows =
    match turns with
    | Named turn_refs -> Ok (turn_refs, None)
    | Every_captured ->
      let* turn_refs, refused_rows = captured_turns place in
      Ok (turn_refs, Some refused_rows)
  in
  let* start = log_start place.turns_path in
  let* opened = opened_times place.turns_path in
  let* positions, undecodable = positions (commit_log_path place) ~log_id:start.id in
  let* captured, uncaptured, failed =
    write_checked out ~read:Keeper_knowledge_case.read_received (fun channel ->
      write_row channel
        (`Assoc
            [ "schema", `String Keeper_knowledge_contract.received_schema
            ; "keeper", `String place.keeper
            ; "log_id", `String (Turn_log.Log_id.to_string start.id)
            ; "commit_log_undecodable", `Int undecodable
            ; ( "turns"
              , match turns with
                | Named (_ : string list) -> `String "named"
                | Every_captured -> `String "every_captured" )
            ; "capture_rows_refused", Option.fold refused_rows ~none:`Null ~some:(fun count -> `Int count)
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
    (Printf.sprintf
       "turns captured %d, not captured %d, failed %d, undecodable commit lines %d, capture rows refused %s"
       captured uncaptured failed undecodable
       (Option.fold refused_rows ~none:"not counted" ~some:string_of_int))
;;
