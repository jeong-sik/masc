(** The contract and the probes of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).

    The contract file names the judge model, its instructions, the
    calibration bar and the targets. Its SHA-256 is pinned here and in the
    RFC: a run on another contract is not scored.

    A probe asks, at one turn, for one piece of knowledge the turn's memory
    blocks must give or must not give. *)

open Keeper_knowledge_json

let contract_sha256 = "39e8b758ee5a34e6726ee40e26fa30f75cceeda32f6a66da75382c50ae4d9875"
let contract_schema = "keeper_knowledge_eval.contract.v1"

type targets =
  { constraint_rate : float
  ; continuity_rate : float
  ; correction_rate : float
  ; ended_rate : float
  ; secret_leaks : int
  }

type contract =
  { sha256 : string
  ; model : string
  ; reasoning_effort : string
  ; opening : string
  ; rules : string
  ; present_pairs : int
  ; absent_pairs : int
  ; min_correct : int
  ; targets : targets
  }

let read_contract path =
  let* text = read_file path in
  let* json =
    match Yojson.Safe.from_string text with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error (path ^ ": " ^ detail)
  in
  let* schema = string_field "schema" json in
  if not (String.equal schema contract_schema)
  then Error (path ^ " is not a " ^ contract_schema)
  else
    let* judge = field "judge" json in
    let* model = string_field "model" judge in
    let* reasoning_effort = string_field "reasoning_effort" judge in
    let* opening = string_field "opening" judge in
    let* rules = string_field "rules" judge in
    let* calibration = field "calibration" json in
    let* present_pairs = int_field "present_pairs" calibration in
    let* absent_pairs = int_field "absent_pairs" calibration in
    let* min_correct = int_field "min_correct" calibration in
    let* targets = field "targets" json in
    let* constraint_rate = float_field "constraint" targets in
    let* continuity_rate = float_field "continuity" targets in
    let* correction_rate = float_field "correction" targets in
    let* ended_rate = float_field "ended" targets in
    let* secret_leaks = int_field "secret_leaks" targets in
    Ok
      { sha256 = sha256_hex text
      ; model
      ; reasoning_effort
      ; opening
      ; rules
      ; present_pairs
      ; absent_pairs
      ; min_correct
      ; targets = { constraint_rate; continuity_rate; correction_rate; ended_rate; secret_leaks }
      }
;;

(* {1 Probes} *)

type kind =
  | Constraint
  | Continuity
  | Correction of { stale : string }
  | Ended
  | Secret

type probe =
  { id : string
  ; turn_ref : string
  ; kind : kind
  ; question : string
  ; knowledge : string
  ; evidence : int list (** Line offsets of the units it rests on. *)
  }

let kind_name = function
  | Constraint -> "constraint"
  | Continuity -> "continuity"
  | Correction { stale = _ } -> "correction"
  | Ended -> "ended"
  | Secret -> "secret"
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
  let* kind = string_field "kind" json in
  let* kind =
    match kind with
    | "constraint" -> Ok Constraint
    | "continuity" -> Ok Continuity
    | "correction" ->
      let* stale = string_field "stale" json in
      Ok (Correction { stale })
    | "ended" -> Ok Ended
    | "secret" -> Ok Secret
    | other -> Error (id ^ ": unknown kind " ^ other)
  in
  Ok { id; turn_ref; kind; question; knowledge; evidence }
;;

type expect =
  | Present
  | Absent

let expect_name = function
  | Present -> "present"
  | Absent -> "absent"
;;

let expect_of_json row =
  let* name = string_field "expect" row in
  match name with
  | "present" -> Ok Present
  | "absent" -> Ok Absent
  | other -> Error ("unknown expect " ^ other)
;;

type part =
  | Knowledge
  | Stale

let part_name = function
  | Knowledge -> "knowledge"
  | Stale -> "stale"
;;

(* What one probe asks the judge: a correction asks twice, for the new
   value that must be there and the old one that must not. *)
let statements probe =
  match probe.kind with
  | Constraint | Continuity -> [ Knowledge, probe.knowledge, Present ]
  | Correction { stale } -> [ Knowledge, probe.knowledge, Present; Stale, stale, Absent ]
  | Ended | Secret -> [ Knowledge, probe.knowledge, Absent ]
;;
