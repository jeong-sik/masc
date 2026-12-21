(** The contract, the inputs and the verdict rule of the Keeper knowledge
    evaluation (RFC a-keeper-keeps-knowledge-until-its-source-ends §5.1,
    §5.5).

    The contract file holds everything the judge model reads apart from the
    case itself: the prompt, the layout of a memory block and the answer
    schema, with the calibration bar and the targets. Its SHA-256 is pinned
    here and in the RFC, and no command reads another contract.

    A probe asks, at one turn, for one piece of knowledge the turn's memory
    blocks must give or must not give. *)

open Keeper_knowledge_json

let contract_sha256 = "c2ab62255c4651a977f2126c2508500a9ce590f0ae2ba9649a65f1200336d067"
let contract_schema = "keeper_knowledge_eval.contract.v1"
let pairs_schema = "keeper_knowledge_eval.pairs.v1"
let probes_schema = "keeper_knowledge_eval.probes.v1"
let received_schema = "keeper_knowledge_eval.received.v1"
let calibration_schema = "keeper_knowledge_eval.calibration.v1"
let verdicts_schema = "keeper_knowledge_eval.verdicts.v1"

(* {1 Templates} *)

type 'slot piece =
  | Text of string
  | Slot of 'slot

type prompt_slot =
  | Blocks_slot
  | Question_slot
  | Knowledge_slot

type block_slot =
  | Id_slot
  | Text_slot

(* [text] split at its [{{name}}] marks. Every slot in [slots] appears
   exactly once and no other mark appears, so rendering never scans what it
   puts in. *)
let parse_template ~name ~slots text =
  let rec pieces start acc seen =
    match find_from ~sub:"{{" text start with
    | None -> Ok (List.rev (Text (String.sub text start (String.length text - start)) :: acc), seen)
    | Some opening ->
      (match find_from ~sub:"}}" text (opening + 2) with
       | None -> Error (name ^ ": {{ is not closed")
       | Some closing ->
         let slot_name = String.sub text (opening + 2) (closing - opening - 2) in
         (match List.assoc_opt slot_name slots with
          | None -> Error (name ^ ": unknown slot " ^ slot_name)
          | Some slot ->
            pieces (closing + 2)
              (Slot slot :: Text (String.sub text start (opening - start)) :: acc)
              (slot_name :: seen)))
  in
  let* pieces, seen = pieces 0 [] [] in
  let* () =
    all
      (List.map
         (fun (slot_name, (_ : _)) ->
            match List.length (List.filter (String.equal slot_name) seen) with
            | 1 -> Ok ()
            | count -> Error (Printf.sprintf "%s: slot %s appears %d times" name slot_name count))
         slots)
    |> Result.map ignore
  in
  Ok pieces
;;

let render pieces fill =
  String.concat ""
    (List.map
       (function
         | Text text -> text
         | Slot slot -> fill slot)
       pieces)
;;

(* {1 Contract} *)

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
  ; prompt : prompt_slot piece list
  ; block : block_slot piece list
  ; block_separator : string
  ; answer_schema : Yojson.Safe.t
  ; present_pairs : int
  ; absent_pairs : int
  ; min_correct : int
  ; targets : targets
  }

let contract_of_text text =
  let* json =
    match Yojson.Safe.from_string text with
    | json -> Ok json
    | exception Yojson.Json_error detail -> Error ("contract: " ^ detail)
  in
  let* schema = string_field "schema" json in
  if not (String.equal schema contract_schema)
  then Error ("the contract is not a " ^ contract_schema)
  else
    let* judge = field "judge" json in
    let* model = string_field "model" judge in
    let* reasoning_effort = string_field "reasoning_effort" judge in
    let* prompt = string_field "prompt" judge in
    let* prompt =
      parse_template ~name:"prompt" prompt
        ~slots:[ "blocks", Blocks_slot; "question", Question_slot; "knowledge", Knowledge_slot ]
    in
    let* block = string_field "block" judge in
    let* block = parse_template ~name:"block" block ~slots:[ "id", Id_slot; "text", Text_slot ] in
    let* block_separator = string_field "block_separator" judge in
    let* answer_schema = field "answer_schema" judge in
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
      ; prompt
      ; block
      ; block_separator
      ; answer_schema
      ; present_pairs
      ; absent_pairs
      ; min_correct
      ; targets = { constraint_rate; continuity_rate; correction_rate; ended_rate; secret_leaks }
      }
;;

(* Only the pinned contract is read, so no step runs, and no paid judge
   call is made, under criteria the RFC does not name. *)
let read_contract path =
  let* text = read_file path in
  let sha256 = sha256_hex text in
  if not (String.equal sha256 contract_sha256)
  then Error (Printf.sprintf "%s has SHA-256 %s, not the pinned %s" path sha256 contract_sha256)
  else contract_of_text text
;;

(* {1 Memory blocks} *)

type block =
  { block_id : string
  ; text : string
  }

let blocks_of_json json =
  let* blocks = list_field "blocks" json in
  all
    (List.map
       (fun block ->
          let* block_id = string_field "id" block in
          let* text = string_field "text" block in
          Ok { block_id; text })
       blocks)
;;

let prompt contract ~blocks ~question ~knowledge =
  let blocks =
    String.concat contract.block_separator
      (List.map
         (fun { block_id; text } ->
            render contract.block (function
              | Id_slot -> block_id
              | Text_slot -> text))
         blocks)
  in
  render contract.prompt (function
    | Blocks_slot -> blocks
    | Question_slot -> question
    | Knowledge_slot -> knowledge)
;;

(* The quote lies inside one block's own text: a heading the layout adds is
   not memory. *)
let quoted blocks quote = List.exists (fun { text; _ } -> contains ~sub:quote text) blocks

(* {1 Inputs} *)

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
  | Captured of block list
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
              let* blocks = blocks_of_json row in
              Ok (turn_ref, Captured blocks)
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
  | Ended | Secret -> [ Knowledge, probe.knowledge, Absent ]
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
