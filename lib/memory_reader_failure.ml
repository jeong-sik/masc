module Visit = Exact_lane_slot_visit
module Walk = Exact_lane_walk
module Slots = Exact_lane_slots
module Outcome = Exact_lane_slot_outcome

(* Why an answer cannot be used. The shape's own words can repeat a field name
   the model wrote, so they stay out of the log. *)
type rejection = Unfinished | Not_json | Invalid

let bodies = { Visit.empty_or_partial = Unfinished; not_json = Not_json }

let unanswered passed =
  let slot =
    match passed with
    | Walk.Held { slot; until = (_ : float) } | Walk.Failed { slot; failure = _ } -> Slots.id slot
  in
  match Visit.of_passed passed with
  | Ok (Visit.Http_visit ((_ : string), visit)) ->
    slot, Visit.classify_unanswered bodies (Visit.Http visit)
  | Ok (Visit.Cli_visit ((_ : string), visit)) ->
    slot, Visit.classify_unanswered bodies (Visit.Cli visit)
  | Error _ -> slot, Outcome.Silent Outcome.Lost
;;

(* A full window does not cut the list. The model had already written an answer
   by then, and one that writes without end would do it again for every piece,
   down to a single memory. *)
let refused_the_size = function
  | Outcome.Refused (Outcome.Sized Outcome.Input_too_large) -> true
  | Outcome.Refused (Outcome.Sized (Outcome.Output_over_reserve | Outcome.Window_reached))
  | Outcome.Refused Outcome.Unsized
  | Outcome.Silent
      ( Outcome.Not_called | Outcome.Unavailable | Outcome.Busy | Outcome.Overdue | Outcome.Lost
      | Outcome.Unusable (Unfinished | Not_json | Invalid) ) -> false
;;

let outcome_text ~invalid = function
  | Outcome.Refused (Outcome.Sized Outcome.Input_too_large) -> "input too large"
  | Outcome.Refused (Outcome.Sized Outcome.Output_over_reserve) -> "output too large"
  | Outcome.Refused (Outcome.Sized Outcome.Window_reached) -> "context window reached"
  | Outcome.Refused Outcome.Unsized -> "request refused"
  | Outcome.Silent Outcome.Not_called -> "not called"
  | Outcome.Silent Outcome.Unavailable -> "unavailable"
  | Outcome.Silent Outcome.Busy -> "busy"
  | Outcome.Silent Outcome.Overdue -> "overdue"
  | Outcome.Silent Outcome.Lost -> "lost"
  | Outcome.Silent (Outcome.Unusable Unfinished) -> "stopped before its answer was whole"
  | Outcome.Silent (Outcome.Unusable Not_json) -> "answered no JSON"
  | Outcome.Silent (Outcome.Unusable Invalid) -> invalid
;;


type t = (string * rejection Outcome.unanswered) list

let collect passed = List.map unanswered passed

let input_too_large outcomes =
  not (List.is_empty outcomes) && List.for_all (fun (_, o) -> refused_the_size o) outcomes
;;

let describe ~invalid outcomes =
  let text (slot, outcome) = slot ^ ": " ^ outcome_text ~invalid outcome in
  String.concat "; " (List.map text outcomes)
;;
