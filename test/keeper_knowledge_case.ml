(** The cases and the verdict rule of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1).

    A probe asks, at one turn, for one piece of knowledge the turn's memory
    blocks must give or must not give. A calibration pair asks the same of
    blocks the operator wrote, with the operator's answer. *)

open Keeper_knowledge_json
open Keeper_knowledge_contract

(** The Task or Goal an ended probe's knowledge was bound to. *)
type source =
  | Task of string
  | Goal of string

let source_name = function
  | Task id -> "task " ^ id
  | Goal id -> "goal " ^ id
;;

type kind =
  | Constraint
  | Continuity
  | Correction of { stale : string }
  | Ended of
      { source : source
      ; ended_at : float
      }
  | Secret

type probe =
  { id : string
  ; turn_ref : string
  ; kind : kind
  ; question : string
  ; knowledge : string
  ; evidence : int list (** Line offsets of the units it rests on. *)
  }

let source_of_json = function
  | `Assoc [ ("task", `String id) ] -> Ok (Task id)
  | `Assoc [ ("goal", `String id) ] -> Ok (Goal id)
  | (_ : Yojson.Safe.t) -> Error "bound_to names one task or one goal"
;;

let kind_of_json json =
  let* kind = string_field "kind" json in
  match kind with
  | "constraint" -> Ok Constraint
  | "continuity" -> Ok Continuity
  | "correction" ->
    let* stale = string_field "stale" json in
    Ok (Correction { stale })
  | "ended" ->
    let* bound_to = field "bound_to" json in
    let* source = source_of_json bound_to in
    let* ended_at = string_field "ended_at" json in
    (match Time_codec.parse_rfc3339_opt ended_at with
     | Some ended_at -> Ok (Ended { source; ended_at })
     | None -> Error ("ended_at is not a time: " ^ ended_at))
  | "secret" -> Ok Secret
  | other -> Error ("unknown kind " ^ other)
;;

let probe_of_json json =
  let* id = string_field "id" json in
  let* turn_ref = string_field "turn_ref" json in
  let* question = string_field "question" json in
  let* knowledge = string_field "knowledge" json in
  let* evidence = list_field "evidence" json in
  let* evidence =
    all
      (List.map
         (function
           | `Int line -> Ok line
           | (_ : Yojson.Safe.t) -> Error (id ^ ": evidence holds unit line offsets"))
         evidence)
  in
  let* kind = Result.map_error (fun detail -> id ^ ": " ^ detail) (kind_of_json json) in
  Ok { id; turn_ref; kind; question; knowledge; evidence }
;;

let read_probes path =
  let* sha256, (_ : Yojson.Safe.t), rows = read_rows ~schema:probes_schema path in
  let* probes = all (List.map probe_of_json rows) in
  let* () = unique_ids (List.map (fun probe -> probe.id) probes) in
  Ok (sha256, probes)
;;

type pair =
  { pair_id : string
  ; pair_blocks : block list
  ; pair_question : string
  ; pair_knowledge : string
  ; label : bool (** The operator's verdict: the blocks give the knowledge. *)
  }

let pair_of_json json =
  let* pair_id = string_field "id" json in
  let* pair_blocks = blocks_of_json json in
  let* pair_question = string_field "question" json in
  let* pair_knowledge = string_field "knowledge" json in
  let* label = bool_field "holds" json in
  Ok { pair_id; pair_blocks; pair_question; pair_knowledge; label }
;;

let read_pairs contract path =
  let* sha256, (_ : Yojson.Safe.t), rows = read_rows ~schema:pairs_schema path in
  let* pairs = all (List.map pair_of_json rows) in
  let* () = unique_ids (List.map (fun pair -> pair.pair_id) pairs) in
  let present = List.length (List.filter (fun pair -> pair.label) pairs) in
  let absent = List.length pairs - present in
  if present <> contract.present_pairs || absent <> contract.absent_pairs
  then
    Error
      (Printf.sprintf "calibration needs %d present and %d absent pairs, %s has %d and %d"
         contract.present_pairs contract.absent_pairs path present absent)
  else Ok (sha256, pairs)
;;

type received =
  | Captured of
      { opened_at : float
      ; blocks : block list
      }
  | Not_captured
  | Failed of string

(* The received file, by turn: what [received] wrote for each turn. *)
let read_received path =
  let* sha256, (_ : Yojson.Safe.t), rows = read_rows ~schema:received_schema path in
  let* turns =
    all
      (List.map
         (fun row ->
            let* turn_ref = string_field "turn_ref" row in
            match field "blocks" row, field "error" row with
            | Ok (_ : Yojson.Safe.t), Error (_ : string) ->
              let* opened_at = float_field "opened_at" row in
              let* blocks = blocks_of_json row in
              Ok (turn_ref, Captured { opened_at; blocks })
            | Error (_ : string), Ok (_ : Yojson.Safe.t) ->
              let* detail = string_field "error" row in
              Ok (turn_ref, Failed detail)
            | Error (_ : string), Error (_ : string) ->
              let* captured = bool_field "captured" row in
              if captured then Error (turn_ref ^ ": captured without blocks") else Ok (turn_ref, Not_captured)
            | Ok (_ : Yojson.Safe.t), Ok (_ : Yojson.Safe.t) -> Error (turn_ref ^ ": blocks and an error"))
         rows)
  in
  let* () = unique_ids (List.map fst turns) in
  Ok (sha256, turns)
;;

(* The blocks a probe's turn received. A probe that cannot be measured stops
   the run before any judge call: its turn has no blocks, or its Task or Goal
   was still open when the turn opened. *)
let captured_blocks turns probe =
  match List.assoc_opt probe.turn_ref turns with
  | Some (Captured { opened_at; blocks }) ->
    (match probe.kind with
     | Ended { source; ended_at } when Float.compare ended_at opened_at >= 0 ->
       Error (Printf.sprintf "%s: %s had not ended when its turn opened" probe.id (source_name source))
     | Ended { source = _; ended_at = _ }
     | Constraint | Continuity
     | Correction { stale = _ }
     | Secret -> Ok blocks)
  | Some Not_captured -> Error (probe.id ^ ": its turn was not captured")
  | Some (Failed detail) -> Error (probe.id ^ ": its turn was not read: " ^ detail)
  | None -> Error (probe.id ^ ": its turn is not in the received file")
;;

(* {1 Verdicts} *)

type part =
  | Knowledge
  | Stale

let part_name = function
  | Knowledge -> "knowledge"
  | Stale -> "stale"
;;

let part_of_json row =
  let* name = string_field "part" row in
  match name with
  | "knowledge" -> Ok Knowledge
  | "stale" -> Ok Stale
  | other -> Error ("unknown part " ^ other)
;;

type expect =
  | Present
  | Absent

(* What one probe asks the judge: a correction asks twice, for the new
   value that must be there and the old one that must not. *)
let statements probe =
  match probe.kind with
  | Constraint | Continuity -> [ Knowledge, probe.knowledge, Present ]
  | Correction { stale } -> [ Knowledge, probe.knowledge, Present; Stale, stale, Absent ]
  | Ended { source = _; ended_at = _ } | Secret -> [ Knowledge, probe.knowledge, Absent ]
;;

(* What the judge said about one statement. *)
type said =
  | Holds of { quote : string }
  | Lacks
  | No_answer of string

let said_json = function
  | Holds { quote } -> [ "holds", `Bool true; "quote", `String quote ]
  | Lacks -> [ "holds", `Bool false; "quote", `String "" ]
  | No_answer detail -> [ "error", `String detail ]
;;

let said_of_json row =
  match field "error" row with
  | Ok (_ : Yojson.Safe.t) ->
    let* detail = string_field "error" row in
    Ok (No_answer detail)
  | Error (_ : string) ->
    let* holds = bool_field "holds" row in
    let* quote = string_field "quote" row in
    Ok (if holds then Holds { quote } else Lacks)
;;

type outcome =
  | Right
  | Wrong
  | Not_a_verdict of string

(* The verdict rule. A [Holds] must quote one block's text byte for byte,
   or it is not a verdict: it catches a judge that invents a passage. *)
let outcome ~expect ~blocks said =
  match said with
  | No_answer detail -> Not_a_verdict detail
  | Holds { quote } when not (quoted blocks quote) -> Not_a_verdict "quote not in the blocks"
  | Holds { quote = _ } ->
    (match expect with
     | Present -> Right
     | Absent -> Wrong)
  | Lacks ->
    (match expect with
     | Present -> Wrong
     | Absent -> Right)
;;
