(* Answers questions about campaign steps with the extracted model
   (trpg_campaigns_laws.ml). scripts/ci/tests/test_rocq_trpg_campaigns.py
   asks campaigns.py the same questions and compares the answers line by
   line.

   Standard input holds words only, because the verifier image has no JSON
   library. Each line is a question, and the answer repeats the question
   before its result:

     S state ; request                -> the state the request leads to, or none
     N state                          -> the number of the last campaign opened
     X state                          -> the number the next campaign opens with
     O then ; ending                  -> whether the next campaign opens
     D then ; ending                  -> whether it waits for a design
     T then ; state                   -> the same, read from a state
     R n goal_limit danger_limit goal danger ; points ; rolls ; standing
                                      -> the state after the round, plus points if over
     P goal success survivor ; rolls ; standing ; ending
                                      -> the points of an ended campaign

   A state is "empty", "playing n" or "over n ending". A request is "open",
   "play", "picture" or "finish ending". An ending is "goal_met", "goal_missed",
   "party_down", "stopped_by_operator" or "broken cause", and a cause is
   "operator_answer_unkeepable", "decision_unanswered",
   "narration_request_unfit" or "narration_answer_unkeepable". A then is
   "next", "design" or "stop". Rolls and standing
   are 1 for a success or a character up and 0 otherwise, possibly none. *)

open Trpg_campaigns_laws

let cause_of = function
  | "operator_answer_unkeepable" -> OperatorAnswerUnkeepable
  | "decision_unanswered" -> DecisionUnanswered
  | "narration_request_unfit" -> NarrationRequestUnfit
  | "narration_answer_unkeepable" -> NarrationAnswerUnkeepable
  | word -> failwith ("no such cause: " ^ word)

let cause_words = function
  | OperatorAnswerUnkeepable -> [ "operator_answer_unkeepable" ]
  | DecisionUnanswered -> [ "decision_unanswered" ]
  | NarrationRequestUnfit -> [ "narration_request_unfit" ]
  | NarrationAnswerUnkeepable -> [ "narration_answer_unkeepable" ]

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

let choice_of = function
  | [ "next" ] -> Next
  | [ "design" ] -> Design
  | [ "stop" ] -> Stop
  | words -> failwith ("no such then: " ^ String.concat " " words)

let flag_of = function
  | "1" -> true
  | "0" -> false
  | word -> failwith ("no such flag: " ^ word)

let request_of = function
  | [ "open" ] -> Open
  | [ "play" ] -> Play
  | [ "picture" ] -> Picture
  | "finish" :: ending -> Finish (ending_of ending)
  | words -> failwith ("no such request: " ^ String.concat " " words)

(* The words between each ";". *)
let rec segments = function
  | [] -> [ [] ]
  | ";" :: rest -> [] :: segments rest
  | word :: rest -> (
      match segments rest with
      | first :: others -> (word :: first) :: others
      | [] -> failwith "segments always holds one")

let flag b = if b then "true" else "false"

let points_of = function
  | [ goal; success; survivor ] ->
      { goal = int_of_string goal; success = int_of_string success; survivor = int_of_string survivor }
  | _ -> failwith "expected goal, check and survivor points"

(* Compose both extracted entry points across the same boundary as
   [round_request] in Composition.v. The rules decision reads just the
   two tracks and the surviving seats. *)
let after_round n goal_limit danger_limit goal danger points rolls standing =
  let module R = Trpg_rules_laws in
  let rules = { R.sound with goal_track = int_of_string goal_limit;
                              danger_track = int_of_string danger_limit } in
  let standing = List.map flag_of standing in
  let request =
    match R.decided rules standing (int_of_string goal) (int_of_string danger) with
    | None -> Play
    | Some R.PartyDown -> Finish PartyDown
    | Some R.GoalMet -> Finish GoalMet
    | Some R.GoalMissed -> Finish GoalMissed
  in
  match step (Playing (int_of_string n)) request with
  | Some (Playing _ as state) -> state_words state
  | Some (Over (_, result) as state) ->
      let tally = { rolls = List.map flag_of rolls; standing; result } in
      state_words state @ [ string_of_int (score (points_of points) tally) ]
  | Some Empty | None -> failwith "a closed round lost its campaign"

let answer question =
  match question with
  | "S" :: words -> (
      match segments words with
      | [ state; request ] -> (
          match step (state_of state) (request_of request) with
          | Some after -> state_words after
          | None -> [ "none" ])
      | _ -> failwith "S takes a state and a request")
  | "N" :: state -> [ string_of_int (number (state_of state)) ]
  | "X" :: state -> [ string_of_int (next_number (state_of state)) ]
  | "O" :: words -> (
      match segments words with
      | [ choice; ending ] -> [ flag (opens_next (choice_of choice) (ending_of ending)) ]
      | _ -> failwith "O takes a then and an ending")
  | "D" :: words -> (
      match segments words with
      | [ choice; ending ] -> [ flag (designs_next (choice_of choice) (ending_of ending)) ]
      | _ -> failwith "D takes a then and an ending")
  | "T" :: words -> (
      match segments words with
      | [ choice; state ] -> [ flag (state_opens_next (choice_of choice) (state_of state)) ]
      | _ -> failwith "T takes a then and a state")
  | "R" :: words -> (
      match segments words with
      | [ [ n; goal_limit; danger_limit; goal; danger ]; points; rolls; standing ] ->
          after_round n goal_limit danger_limit goal danger points rolls standing
      | _ -> failwith "R takes a campaign number, tracks, points, rolls and standing")
  | "P" :: words -> (
      match segments words with
      | [ points; rolls; standing; ending ] ->
          let points = points_of points in
          let tally =
            { rolls = List.map flag_of rolls; standing = List.map flag_of standing; result = ending_of ending }
          in
          [ string_of_int (score points tally) ]
      | _ -> failwith "P takes points, rolls, standing and an ending")
  | words -> failwith ("no such question: " ^ String.concat " " words)

let () =
  In_channel.input_all stdin
  |> String.split_on_char '\n'
  |> List.filter (fun line -> line <> "")
  |> List.iter (fun line ->
         let question = String.split_on_char ' ' line in
         print_endline (String.concat " " (question @ ("->" :: answer question))))
