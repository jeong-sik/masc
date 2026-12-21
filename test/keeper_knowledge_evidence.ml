(** The evidence rule of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1): the units file a
    probe's evidence names, and how far before its turn that evidence lies. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
module String_map = Map.Make (String)
module Int_map = Map.Make (Int)

(* A unit of the units file. A turn's unit names the turn and where it
   opened; a reset announced between turns names neither. *)
type unit_row =
  { index : int
  ; line : int
  ; turn : (string * int) option (** The turn ref and the [Opened] line's offset. *)
  }

let unit_of_json row =
  let* index = int_field "index" row in
  let* line = int_field "line" row in
  let* turn_ref = field "turn_ref" row in
  let* opened = field "opened_line" row in
  let* turn =
    match turn_ref, opened with
    | `String turn_ref, `Int opened -> Ok (Some (turn_ref, opened))
    | `Null, `Null -> Ok None
    | (_ : Yojson.Safe.t), (_ : Yojson.Safe.t) ->
      Error (Printf.sprintf "unit %d: a turn ref needs the line its turn opened at" index)
  in
  Ok { index; line; turn }
;;

(* The units file in log order. Each row's index is its place, no line or
   turn appears twice, and the last row counts the units, so a cut or
   reordered file is refused. *)
let read_units path =
  let* sha256, (_ : Yojson.Safe.t), rows = read_rows ~schema:units_schema path in
  match List.rev rows with
  | [] -> Error (path ^ " has no end row")
  | last :: units_newest_first ->
    let* ending = field "end" last in
    let* count = int_field "units" ending in
    let* units = all (List.map unit_of_json (List.rev units_newest_first)) in
    let* () =
      if count = List.length units
      then Ok ()
      else Error (Printf.sprintf "%s ends with %d units but holds %d" path count (List.length units))
    in
    let* () =
      all
        (List.mapi
           (fun place unit ->
              if unit.index = place
              then Ok ()
              else Error (Printf.sprintf "%s: unit %d is in place %d" path unit.index place))
           units)
      |> Result.map ignore
    in
    let* () = unique_ids (List.map (fun unit -> "line " ^ Int.to_string unit.line) units) in
    let* () = unique_ids (List.filter_map (fun unit -> Option.map fst unit.turn) units) in
    Ok (sha256, units)
;;

let must_be_present = function
  | Constraint | Continuity | Correction { stale = _ } -> true
  | Ended | Secret -> false
;;

(* RFC §5.1: a probe rests on units before its turn, and a must-be-present
   probe's evidence lies at least [evidence_distance] units back. A turn's
   place is the number of units that end before it opens, so a reset
   announced inside the turn is not before it. *)
let check_evidence contract units probes =
  let by_line = List.fold_left (fun map unit -> Int_map.add unit.line unit.index map) Int_map.empty units in
  let opened =
    List.fold_left
      (fun map unit ->
         match unit.turn with
         | Some (turn_ref, opened) -> String_map.add turn_ref opened map
         | None -> map)
      String_map.empty units
  in
  all
    (List.map
       (fun probe ->
          let* turn =
            match String_map.find_opt probe.turn_ref opened with
            | Some opened -> Ok (List.length (List.filter (fun unit -> unit.line < opened) units))
            | None -> Error (probe.id ^ ": its turn is not a unit")
          in
          let* () = if List.is_empty probe.evidence then Error (probe.id ^ ": no evidence") else Ok () in
          all
            (List.map
               (fun line ->
                  match Int_map.find_opt line by_line with
                  | None -> Error (Printf.sprintf "%s: evidence %d is not a unit's line" probe.id line)
                  | Some index when index >= turn ->
                    Error (Printf.sprintf "%s: evidence %d is not before its turn" probe.id line)
                  | Some index when must_be_present probe.kind && turn - index < contract.evidence_distance ->
                    Error
                      (Printf.sprintf "%s: evidence %d is %d units before its turn, under %d" probe.id line
                         (turn - index) contract.evidence_distance)
                  | Some (_ : int) -> Ok ())
               probe.evidence)
          |> Result.map ignore)
       probes)
  |> Result.map ignore
;;
