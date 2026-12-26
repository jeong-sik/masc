(* What a call gave back, or only how many bytes it was. *)
type returned =
  | Held of string
  | Left_out of int

(* [bytes] is the length of [fields] as text, once a snapshot has asked for it.
   A finished call never changes, and every later question of the turn asks. *)
type completed_call =
  { fields : (string * Yojson.Safe.t) list
  ; bytes : int option Atomic.t
  ; returned : returned
  }

let completed_call ~operation ~input ~returned disposition =
  { fields =
      [ "operation", `String operation
      ; "input", input
      ; "disposition", `String (Tool_result.string_of_disposition disposition)
      ]
  ; bytes = Atomic.make None
  ; returned = Held returned
  }
;;

let answered_call ?whole_text ~operation ~input (answer : Agent_core.Types.tool_result) disposition =
  let returned =
    match whole_text, answer with
    | Some text, (Ok _ | Error _) -> text
    | None, Ok output -> output.content
    | None, Error error -> error.message
  in
  completed_call ~operation ~input ~returned disposition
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
   reads as JSON and can hold half a secret value, so this one is masked whole. *)
let as_shown ~secrets text =
  String_util.sanitize_utf8 text
  |> Secret_key_name.mask_read_text
  |> Keeper_secret_redaction.redact_prose secrets
  |> head_and_tail
;;

(* The newest results that can be shown. The others are given up when a later
   call ends, so a turn of many calls does not hold every text it read. A result
   without room ends the walk, and so does one given up before: everything
   behind it is older. *)
let rec hold_newest room = function
  | [] -> []
  | { returned = Left_out (_ : int); _ } :: _ as older -> older
  | ({ returned = Held text; _ } as call) :: older ->
    let bytes = String.length text in
    let shown_bytes = Int.min bytes one_result_bytes in
    if shown_bytes <= room
    then call :: hold_newest (room - shown_bytes) older
    else { call with returned = Left_out bytes } :: hold_newest 0 older
;;

let rec record t call =
  let current = Atomic.get t.completed_rev in
  let next = hold_newest returned_budget_bytes (call :: current) in
  if not (Atomic.compare_and_set t.completed_rev current next) then record t call
;;

(* [completed_rev] is newest-first, which is already the order the budget wants,
   so the walk consumes it directly and prepending each kept call rebuilds call
   order without a second pass. A call larger than the remaining budget stops
   the walk instead of being skipped over: everything behind it is older, so
   continuing would hand the judge an older-but-smaller call while hiding the
   newer one it depends on. *)
let completed_calls_within_budget newest_first =
  let rec take budget kept = function
    | [] -> kept, 0
    | call :: older ->
      let size = bytes_of call in
      if size > budget
      then kept, List.length older + 1
      else take (budget - size) (call :: kept) older
  in
  take evidence_budget_bytes [] newest_first
;;

(* A call takes the calls that ended before it. They are written out only if that
   call is judged or its question kept. *)
let captured t ~calls ~more : Keeper_gate.causal_context =
  let newest_first = Atomic.get t.completed_rev in
  let snapshot () =
    let completed_calls, omitted = completed_calls_within_budget newest_first in
    `Assoc
      ([ "initial", t.initial
       ; "completed_tool_calls", `List (calls completed_calls)
       ; "completed_tool_calls_omitted", `Int omitted
       ]
       @ more)
  in
  { turn_id = t.turn_id; origin = t.origin; snapshot }
;;

let snapshot t = captured t ~calls:(List.map (fun call -> `Assoc call.fields)) ~more:[]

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
           `Assoc (call.fields @ [ "returned", `String returned ]))
        calls)
;;

let for_judge ~base_path ~keeper_name ?tool_description t =
  let described text =
    "tool_description", `String (String_util.sanitize_utf8 text |> head_and_tail)
  in
  captured
    t
    ~calls:(with_results ~base_path ~keeper_name)
    ~more:(Option.to_list (Option.map described tool_description))
;;
