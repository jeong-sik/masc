module Laws = Trpg_campaigns_laws
module Rules = Trpg_rules_laws

let ( let* ) = Result.bind

type t = Laws.ending

let name = function
  | Laws.GoalMet -> "goal_met"
  | Laws.GoalMissed -> "goal_missed"
  | Laws.PartyDown -> "party_down"
  | Laws.StoppedByOperator -> "stopped_by_operator"
  | Laws.Broken _ -> "broken"

let cause_name = function
  | Laws.OperatorAnswerUnkeepable -> "operator_answer_unkeepable"
  | Laws.DecisionUnanswered -> "decision_unanswered"
  | Laws.NarrationRequestUnfit -> "narration_request_unfit"
  | Laws.NarrationAnswerUnkeepable -> "narration_answer_unkeepable"

let causes = List.map (fun cause -> cause_name cause, cause)
    [ Laws.OperatorAnswerUnkeepable; DecisionUnanswered; NarrationRequestUnfit; NarrationAnswerUnkeepable ]

let said ending = match ending with
  | Laws.Broken cause -> Printf.sprintf "broken (%s)" (cause_name cause)
  | Laws.GoalMet | GoalMissed | PartyDown | StoppedByOperator ->
    String.map (fun letter -> if Char.equal letter '_' then ' ' else letter) (name ending)

let to_fields ending =
  ("ending", `String (name ending))
  :: (match ending with
      | Laws.Broken cause -> [ "cause", `String (cause_name cause) ]
      | Laws.GoalMet | GoalMissed | PartyDown | StoppedByOperator -> [])

type named = Whole of t | Broken_for_a_cause

let names = ("broken", Broken_for_a_cause)
            :: List.map (fun ending -> name ending, Whole ending)
              [ Laws.GoalMet; GoalMissed; PartyDown; StoppedByOperator ]

let of_fields fields ~others label =
  let value : Yojson.Safe.t = `Assoc fields in
  let ending = Option.value (List.assoc_opt "ending" fields) ~default:`Null in
  let* named = Trpg_json.named names ending (label ^ ".ending") in
  match named with
  | Whole ending -> let* _ = Trpg_json.exact value ("ending" :: others) label in Ok ending
  | Broken_for_a_cause ->
    let* get = Trpg_json.exact value ("ending" :: "cause" :: others) label in
    let* cause = Trpg_json.named causes (get "cause") (label ^ ".cause") in
    Ok (Laws.Broken cause)

type decision = Rules.decision

let of_decision = function
  | Rules.GoalMet -> Laws.GoalMet
  | Rules.GoalMissed -> Laws.GoalMissed
  | Rules.PartyDown -> Laws.PartyDown

let decision = function
  | Laws.GoalMet -> Some Rules.GoalMet
  | Laws.GoalMissed -> Some Rules.GoalMissed
  | Laws.PartyDown -> Some Rules.PartyDown
  | Laws.StoppedByOperator | Laws.Broken _ -> None

let same_decision one another = match one, another with
  | Rules.GoalMet, Rules.GoalMet | Rules.GoalMissed, Rules.GoalMissed | Rules.PartyDown, Rules.PartyDown -> true
  | Rules.GoalMet, (Rules.GoalMissed | Rules.PartyDown)
  | Rules.GoalMissed, (Rules.GoalMet | Rules.PartyDown)
  | Rules.PartyDown, (Rules.GoalMet | Rules.GoalMissed) -> false

type next = Laws.choice

let next_name = function Laws.Next -> "next" | Laws.Design -> "design" | Laws.Stop -> "stop"

let next_of_json value label =
  Trpg_json.named (List.map (fun next -> next_name next, next) [ Laws.Next; Design; Stop ]) value label
