(** The evidence rule of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1): the units file a
    probe's evidence names, and how far before its turn that evidence lies.
    {!read_inputs} puts it together with the received memory: what the judge
    is asked about one Keeper. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract
open Keeper_knowledge_case
module String_map = Map.Make (String)
module Int_map = Map.Make (Int)

(* A turn's unit names where the turn opened. Its ref, [named], is [None] when the
   [Opened] line does not decode: the unit still counts in distances, and no
   probe can name its turn. *)
type turn =
  { opened : int (** The [Opened] line's offset. *)
  ; named : string option (** The turn ref. *)
  }

(* A unit of the units file. A reset announced between turns has no turn. *)
type unit_row =
  { index : int
  ; line : int
  ; closed_at : float (** When the turn closed, or the reset was announced. *)
  ; turn : turn option
  }

let unit_of_json row =
  let* index = int_field "index" row in
  let* line = int_field "line" row in
  let* closed_at = float_field "at" row in
  let* named =
    let* turn_ref_json = field "turn_ref" row in
    match turn_ref_json with
    | `String turn_ref -> Ok (Some turn_ref)
    | `Null -> Ok None
    | (_ : Yojson.Safe.t) -> Error (Printf.sprintf "unit %d: turn_ref is not a string or null" index)
  in
  let* opened =
    let* opened_json = field "opened_line" row in
    match opened_json with
    | `Int opened -> Ok (Some opened)
    | `Null -> Ok None
    | (_ : Yojson.Safe.t) -> Error (Printf.sprintf "unit %d: opened_line is not an offset or null" index)
  in
  let* turn =
    match named, opened with
    | named, Some opened -> Ok (Some { opened; named })
    | None, None -> Ok None
    | Some (_ : string), None ->
      Error (Printf.sprintf "unit %d: a turn ref without the line its turn opened at" index)
  in
  Ok { index; line; closed_at; turn }
;;

(* Offset 0 is the log's first line, which starts the log and is no unit. *)
let in_order path units =
  let rec go previous = function
    | [] -> Ok ()
    | unit :: rest when unit.line > previous -> go unit.line rest
    | unit :: (_ : unit_row list) ->
      Error (Printf.sprintf "%s: unit %d at line %d is not past line %d" path unit.index unit.line previous)
  in
  go 0 units
;;

(* The units file in log order. Each row's index is its place, lines
   increase, no turn appears twice, and the last row counts the units, so a
   cut or reordered file is refused. *)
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
    let* () = in_order path units in
    let* () =
      unique_ids (List.filter_map (fun unit -> Option.bind unit.turn (fun turn -> turn.named)) units)
    in
    Ok (sha256, units)
;;

let must_be_present = function
  | Constraint | Continuity | Correction { stale = _ } -> true
  | Ended { source = _; ended_at = _ } | Secret -> false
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
         | Some { opened; named = Some turn_ref } -> String_map.add turn_ref opened map
         | Some { opened = _; named = None } | None -> map)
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

(* When the last unit before [line] closed. The units are in line order. *)
let closed_before units line =
  List.fold_left (fun last unit -> if unit.line < line then Some unit.closed_at else last) None units
;;

(** What the judge is asked about one Keeper. *)
type inputs =
  { by_probe : (probe * statement list) list
  ; hashes : (string * string) list (** Each input's name in a header, with its SHA-256. *)
  }

(* The judge and the score read the inputs here, so a probe the score would
   refuse stops the judge before its first paid call. *)
let read_inputs contract ~probes ~units ~received =
  let* probes_sha256, probes = read_probes probes in
  let* units_sha256, units = read_units units in
  let* () = check_evidence contract units probes in
  let* received_sha256, turns = read_received received in
  let* by_probe =
    all
      (List.map
         (fun probe ->
            let* blocks = captured_blocks ~closed_before:(closed_before units) turns probe in
            Ok (probe, probe_statements ~blocks probe))
         probes)
  in
  Ok
    { by_probe
    ; hashes =
        [ "contract_sha256", contract.sha256
        ; "probes_sha256", probes_sha256
        ; "units_sha256", units_sha256
        ; "received_sha256", received_sha256
        ]
    }
;;
