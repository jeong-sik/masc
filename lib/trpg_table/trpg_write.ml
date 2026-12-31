module State = Trpg_state
module Event = Trpg_event
module Turns = Trpg_turn_laws
module Answers = Trpg_answer_laws

open Result.Syntax

type host = {
  narrate : Trpg_prompt.t;
  draw : string;
  declare : string;
  next : string;
  fits : Yojson.Safe.t -> bool;
}

type special = (Turns.line * (State.t -> (Event.t list, string) result)) list

let escape : Answers.escape -> Trpg_ending.t =
  let module Laws = Trpg_campaigns_laws in
  function
  | The_operator_stops -> Laws.StoppedByOperator
  | An_answer_does_not_fit -> Laws.Broken Laws.AnswerUnkeepable
  | No_decision_came -> Laws.Broken Laws.DecisionUnanswered
  | The_request_does_not_fit -> Laws.Broken Laws.NarrationRequestUnfit
  | The_story_does_not_fit -> Laws.Broken Laws.NarrationAnswerUnkeepable

let ending (table : State.t) otherwise =
  match Answers.ending_of (fun (table : State.t) -> table.turns.decided) table otherwise with
  | Answers.As_decided how -> Trpg_ending.of_decision how
  | Answers.By_escape how -> escape how

let step table event = Result.map_error (fun (`Log_error why) -> why) (State.step table event)

(* What the lines leave behind, and the events that say so. *)
let rec fold table make = function
  | [] -> Ok (table, [])
  | one :: rest ->
    let* made = make table one in
    let* table = List.fold_left (fun table event -> Result.bind table (fun table -> step table event)) (Ok table) made in
    let* last, later = fold table make rest in
    Ok (last, made @ later)

let too_long_to_draw = "the scene is too long for a picture request"

let with_picture host (table : State.t) ~at told =
  if not table.draws then Ok [ told ]
  else
    let* told_table = step table told in
    let of_round = match told_table.told with
      | Some told -> told.of_round
      | None -> told_table.turns.round in
    let picture = { Event.request_id = Printf.sprintf "draw-%s-%d" table.opened.campaign_id of_round; of_round } in
    let asks = Event.Picture_requested { picture; at } in
    let* asked = step told_table asks in
    let request = Option.bind (List.find_opt (fun (one : State.drawing Trpg_scene_laws.asked) ->
        String.equal one.by_name.request_id picture.request_id) asked.pictures.waited_for)
        (Trpg_draw.request host.draw asked) in
    match request with
    | Some request when host.fits request -> Ok [ told; asks ]
    | Some _ | None -> Ok [ told; asks; Event.Picture_refused { picture; reason = too_long_to_draw; at } ]

let not_known = "the rules wrote a line that this call cannot fill"

(* A line that needs nothing from the caller. *)
let plain (table : State.t) ~at ~otherwise : Turns.line -> (Event.t list, string) result =
  let campaign = table.opened.campaign_id and round = table.turns.round in
  function
  | Closes_the_round -> Ok [ Event.Round_closed { round; at } ]
  | Asks_next ->
    let request_id = Printf.sprintf "narrate-%s-%d-%d" campaign (round + 1) (table.refusals + 1) in
    Ok [ Event.Narration_requested { request_id; round = round + 1; at } ]
  | Asks_the_operator -> Ok [ Event.Operator_asked { ask_id = Printf.sprintf "ask-%s-%d" campaign round; round; at } ]
  | Asks_the_decision ->
    (match table.stall with
     | Some stall ->
       Ok [ Event.Decision_asked { ask_id = "decision-" ^ stall.request_id; request_id = stall.request_id; at } ]
     | None -> Error not_known)
  | Ends -> Ok [ Event.Ended { ending = ending table otherwise; at } ]
  | Sits_down | Declares | Answers_the_question | Tells_the_scene | Tells_the_end | Refuses_the_telling
  | Answers_the_decision -> Error not_known

let events host table ~at ~otherwise (special : special) lines =
  let make otherwise table line = match List.assoc_opt line special with
    | Some made -> made table
    | None -> plain table ~at ~otherwise line in
  let* after, written = fold table (make otherwise) lines in
  let fits = match Trpg_narrate.request host.narrate ~fits:host.fits after with
    | Some request -> host.fits request
    | None -> Option.is_none (State.pending after) in
  if fits then Ok written
  else
    let* _, written = fold table (make Answers.The_request_does_not_fit) (Turns.when_measured false lines) in
    Ok written

let answer host (table : State.t) ~at ?(otherwise = Answers.The_operator_stops) special : Turns.answer -> _ = function
  | Refused why -> Error (State.refusal table why)
  | Write lines -> events host table ~at ~otherwise special lines
