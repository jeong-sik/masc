(* Answers questions about campaign steps with the extracted model
   (trpg_campaigns_laws.ml). scripts/ci/tests/test_rocq_trpg_campaigns.py
   asks campaigns.py the same questions and compares the answers line by
   line.

   Standard input holds words only, because the verifier image has no JSON
   library. Each line is a question, and the answer repeats the question
   before its result:

     S state ; request  -> the state the request leads to, or none
     N state            -> the number of the last campaign opened

   A state is "empty", "playing n" or "over n ending". A request is "open",
   "play" or "finish ending". An ending is "goal_met", "goal_missed",
   "party_down", "stopped_by_operator" or "broken cause", and a cause is
   "operator_answer_unkeepable", "decision_unanswered" or
   "narration_request_unfit". *)

open Trpg_campaigns_laws

let cause_of = function
  | "operator_answer_unkeepable" -> OperatorAnswerUnkeepable
  | "decision_unanswered" -> DecisionUnanswered
  | "narration_request_unfit" -> NarrationRequestUnfit
  | word -> failwith ("no such cause: " ^ word)

let cause_words = function
  | OperatorAnswerUnkeepable -> [ "operator_answer_unkeepable" ]
  | DecisionUnanswered -> [ "decision_unanswered" ]
  | NarrationRequestUnfit -> [ "narration_request_unfit" ]

let ending_of = function
  | [ "goal_met" ] -> GoalMet
  | [ "goal_missed" ] -> GoalMissed
  | [ "party_down" ] -> PartyDown
  | [ "stopped_by_operator" ] -> StoppedByOperator
  | [ "broken"; cause ] -> Broken (cause_of cause)
  | words -> failwith ("no such ending: " ^ String.concat " " words)

let ending_words = function
  | GoalMet -> [ "goal_met" ]
  | GoalMissed -> [ "goal_missed" ]
  | PartyDown -> [ "party_down" ]
  | StoppedByOperator -> [ "stopped_by_operator" ]
  | Broken cause -> "broken" :: cause_words cause

let state_of = function
  | [ "empty" ] -> Empty
  | [ "playing"; n ] -> Playing (int_of_string n)
  | "over" :: n :: ending -> Over (int_of_string n, ending_of ending)
  | words -> failwith ("no such state: " ^ String.concat " " words)

let state_words = function
  | Empty -> [ "empty" ]
  | Playing n -> [ "playing"; string_of_int n ]
  | Over (n, ending) -> "over" :: string_of_int n :: ending_words ending

let request_of = function
  | [ "open" ] -> Open
  | [ "play" ] -> Play
  | "finish" :: ending -> Finish (ending_of ending)
  | words -> failwith ("no such request: " ^ String.concat " " words)

(* The words before ";" and the words after it. *)
let rec split = function
  | ";" :: rest -> ([], rest)
  | word :: rest ->
      let before, after = split rest in
      (word :: before, after)
  | [] -> failwith "a step question has no ;"

let answer = function
  | "S" :: words -> (
      let state, request = split words in
      match step (state_of state) (request_of request) with
      | Some after -> state_words after
      | None -> [ "none" ])
  | "N" :: state -> [ string_of_int (number (state_of state)) ]
  | words -> failwith ("no such question: " ^ String.concat " " words)

let () =
  In_channel.input_all stdin
  |> String.split_on_char '\n'
  |> List.filter (fun line -> line <> "")
  |> List.iter (fun line ->
         let question = String.split_on_char ' ' line in
         print_endline (String.concat " " (question @ ("->" :: answer question))))
