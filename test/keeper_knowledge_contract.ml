(** The contract of the Keeper knowledge evaluation (RFC
    a-keeper-keeps-knowledge-until-its-source-ends §5.5).

    The contract file holds everything the commands send the judge model
    apart from the case itself: the prompt, the layout of a memory block and
    the answer schema, with the calibration bar and the targets. Its SHA-256
    is pinned here and in the RFC, and no command reads another contract.
    What Codex adds to a request is outside it (RFC §5.5). The cases are in
    {!Keeper_knowledge_case}. *)

open Keeper_knowledge_json

let contract_sha256 = "3a87041d44afe38b343ca457e1476e097ec6a33c073807cb1b94982e6cc3595c"
let contract_schema = "keeper_knowledge_eval.contract.v1"
let pairs_schema = "keeper_knowledge_eval.pairs.v1"
let probes_schema = "keeper_knowledge_eval.probes.v1"
let received_schema = "keeper_knowledge_eval.received.v2"
let calibration_schema = "keeper_knowledge_eval.calibration.v1"
let verdicts_schema = "keeper_knowledge_eval.verdicts.v1"
let units_schema = "keeper_knowledge_eval.units.v1"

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
  ; evidence_distance : int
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
    let* probes = field "probes" json in
    let* evidence_distance = int_field "evidence_distance" probes in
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
      ; evidence_distance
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
let quoted blocks quote =
  (not (is_blank quote)) && List.exists (fun { text; _ } -> contains ~sub:quote text) blocks
;;
