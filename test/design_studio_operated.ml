(* The tool of masc.design_studio_worker that the board of the dashboard calls,
   as the host calls it. *)

open Design_studio_worker
open Design_studio_played
open Design_studio_called
module Call = Lane_addon_call_context

let action kind more : Yojson.Safe.t = `Assoc [ "action", `Assoc (("kind", string kind) :: more) ]

(* How it ended and what it says, and what it does to the lanes. *)
let operates run arguments = match structured (State.answer run.worker Operator.tool.name (Some arguments)) with
  | None -> Alcotest.fail "the host ends this worker"
  | Some answer ->
    let does_, answer = Call.inspect_operator_reply answer in
    text_of (get "status" answer), get "result" answer, does_

let confirms does_ run shape kind more = match operates run (action kind more) with
  | "confirmed", result, Some found when found = does_ -> ok (Argument_shape.read shape kind result)
  | ending, result, (Some _ | None) -> Alcotest.failf "%s: %s %s" kind ending (Yojson.Safe.to_string result)

let reads run shape = confirms Call.Reads_only run shape
let changes run shape kind more = confirms Call.May_change run shape kind (show more)
