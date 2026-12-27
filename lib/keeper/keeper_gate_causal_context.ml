(* What a call gave back, or only how many bytes it was. *)
type returned =
  | Held of string
  | Left_out of int

type source = Ordinary | Additional

(* [bytes] is the length of [fields] as text, once a snapshot has asked for it.
   A finished call never changes, and every later question of the turn asks. *)
type completed_call =
  { fields : (string * Yojson.Safe.t) list
  ; bytes : int option Atomic.t
  ; returned : returned
  ; source : source
  }

let finished source ~operation ~input ~returned disposition =
  { fields =
      [ "operation", `String operation
      ; "input", input
      ; "disposition", `String (Tool_result.string_of_disposition disposition)
      ]
  ; bytes = Atomic.make None
  ; returned = Held returned
  ; source
  }
;;

let completed_call ~operation ~input ~returned disposition =
  finished Ordinary ~operation ~input ~returned disposition
;;

let answered_call ?whole_text ~operation ~input (answer : Agent_core.Types.tool_result) disposition =
  let returned =
    match whole_text, answer with
    | Some text, (Ok _ | Error _) -> text
    | None, Ok output -> output.content
    | None, Error error -> error.message
  in
  finished Additional ~operation ~input ~returned disposition
;;

type t =
  { turn_id : int option
  ; origin : Keeper_approval_origin.t
  ; initial : Yojson.Safe.t
  ; completed_rev : completed_call list Atomic.t
  }

let create ~turn_id ~origin ~initial =
  { turn_id; origin; initial; completed_rev = Atomic.make [] }
;;

let fork t =
  { t with completed_rev = Atomic.make (Atomic.get t.completed_rev) }
;;

(* Two snapshots that ask at once find the same length. *)
let bytes_of call =
  match Atomic.get call.bytes with
  | Some bytes -> bytes
  | None ->
    let bytes = String.length (Yojson.Safe.to_string (`Assoc call.fields)) in
    Atomic.set call.bytes (Some bytes);
    bytes
;;

(* #26081 bounded [initial.history_messages] against a measured "~41 KB
   remainder of the bundle" ([Keeper_run_tools_setup.gate_history_budget_bytes]
   carries that measurement); [completed_tool_calls] is that remainder and was
   never bounded, which is how the premise decayed unnoticed. A tool [input] can
   itself be large, and the axis with no declared ceiling is the one that grows
   until a provider refuses the prompt. Every axis reads this one number so none
   can drift alone. *)
let evidence_budget_bytes = 64 * 1024

(* What the calls gave back is an axis of its own. Counted with the calls, one
   long result would push out the calls before it: on 2026-08-09 a single result
   of 623,999 B made 791,432 B of an 860,589 B question, the judge's model refused
   it (code 1261, "Prompt exceeds max length"), and 45 of 52 judgments failed. So a
   call stays in the list whatever its result weighs, and a long result gives the
   judge its head and its tail. *)
let returned_budget_bytes = evidence_budget_bytes
let one_result_bytes = returned_budget_bytes / 4

let left_out bytes = Printf.sprintf "[%d bytes left out]" bytes

let head_and_tail text =
  let bytes = String.length text in
  if bytes <= one_result_bytes
  then text
  else (
    let tail_bytes = one_result_bytes / 4 in
    let head = String_util.utf8_prefix ~max_bytes:(one_result_bytes - tail_bytes) text in
    let tail = String_util.utf8_suffix ~max_bytes:tail_bytes text in
    let missing = bytes - String.length head - String.length tail in
    String.concat "\n" [ head; left_out missing; tail ])
;;

(* The question masks everything it holds. A text that is cut before that no longer
   reads as JSON and can hold half a secret value, so this one is masked whole. The names
   and the numbers of JSON are left to the last pass. *)
let as_shown ~secrets text =
  let redact = Keeper_secret_redaction.redact_prose secrets in
  String_util.sanitize_utf8 text
  |> Secret_key_name.mask_read_text ~redact
  |> redact
  |> head_and_tail
;;

let after_result room call =
  match call.returned with
  | Left_out (_ : int) -> None
  | Held text ->
    let shown_bytes = Int.min (String.length text) one_result_bytes in
    if shown_bytes <= room then Some (room - shown_bytes) else None
;;

let without_text call =
  match call.returned with
  | Left_out (_ : int) -> call
  | Held text -> { call with returned = Left_out (String.length text) }
;;

(* A result without room is dropped when a later call ends, so a turn of many calls
   does not hold every text it read. No question changes by that
   ([proofs/judge_evidence]). *)
let hold_newest calls =
  Judge_evidence_laws.held after_result without_text returned_budget_bytes calls
;;

let rec record t call =
  let current = Atomic.get t.completed_rev in
  let next = hold_newest (call :: current) in
  if not (Atomic.compare_and_set t.completed_rev current next) then record t call
;;

(* A call larger than the remaining budget stops the walk instead of being skipped
   over: everything behind it is older, so continuing would hand the judge an
   older-but-smaller call while hiding the newer one it depends on. *)
let completed_calls_within_budget newest_first =
  let after_call room call =
    let left = room - bytes_of call in
    if left < 0 then None else Some left
  in
  let shown, rest =
    Judge_evidence_laws.newest_that_fit after_call evidence_budget_bytes newest_first
  in
  List.rev shown, List.length rest
;;

let ordinary call = match call.source with Ordinary -> true | Additional -> false

let captured t snapshot : Keeper_gate.causal_context =
  { turn_id = t.turn_id; origin = t.origin; snapshot }
;;

let render t calls omitted more =
  `Assoc
    ([ "initial", t.initial
     ; Keeper_gate_types.completed_calls_key, `List calls
     ; Keeper_gate_types.omitted_calls_key, `Int omitted
     ]
     @ more)
;;

let ordinary_calls newest_first =
  List.filter ordinary newest_first |> completed_calls_within_budget
;;

let ordinary_snapshot t newest_first =
  captured t (fun () ->
    let calls, omitted = ordinary_calls newest_first in
    render t (List.map (fun call -> `Assoc call.fields) calls) omitted [])
;;

let snapshot t = ordinary_snapshot t (Atomic.get t.completed_rev)

let only enabled fields =
  `Assoc ((Keeper_gate_types.only_when_reading_results_key, `Bool enabled) :: fields)
;;

let row call extra =
  let fields = call.fields @ extra in
  match call.source with
  | Ordinary -> `Assoc fields
  | Additional -> only true fields
;;

(* A waiting question may lose permission. Both windows spend the same byte
   budget independently. Ordinary calls that fit beside the additions form a
   suffix of the ordinary window. Keep just its displaced prefix as well, once,
   without returned text. The question omits these internal markers. The second
   count is written even where it is the same as the first: it says that an empty
   list of calls leaves none out. *)
let extended t newest_first ~calls ~more =
  captured t (fun () ->
    let shown, omitted = completed_calls_within_budget newest_first in
    let basic, basic_omitted = ordinary_calls newest_first in
    let shared = List.length (List.filter ordinary shown) in
    let displaced =
      List.take (List.length basic - shared) basic
      |> List.map (fun call -> only false call.fields)
    in
    render t (displaced @ calls shown) omitted
      ((Keeper_gate_types.ordinary_omitted_key, `Int basic_omitted) :: more))
;;

let with_results ~base_path ~keeper_name = function
  | [] -> []
  | _ :: _ as calls ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
      let secrets = Keeper_secret_redaction.snapshot ~base_path ~keeper_name in
      List.map
        (fun call ->
           let returned =
             match call.returned with
             | Held text -> as_shown ~secrets text
             | Left_out bytes -> left_out bytes
           in
           row call [ Keeper_gate_types.returned_key, `String returned ])
        calls)
;;

let for_judge ~base_path ~keeper_name ?tool_description t =
  let described text =
    ( Keeper_gate_types.tool_description_key
    , `String (String_util.sanitize_utf8 text |> head_and_tail) )
  in
  extended
    t
    (Atomic.get t.completed_rev)
    ~calls:(with_results ~base_path ~keeper_name)
    ~more:(Option.to_list (Option.map described tool_description))
;;

let for_media t =
  let initial = Atomic.get t.completed_rev in
  let original = ordinary_snapshot t initial in
  fun () ->
    if File_setting.(read judge_reads_instructions_and_results)
    then (
      let current = Atomic.get t.completed_rev in
      let later = List.length current - List.length initial in
      let calls =
        List.mapi (fun i call -> if i < later then { call with source = Additional } else call)
          current
      in
      extended t calls ~calls:(List.map (fun call -> row call [])) ~more:[])
    else original
;;
