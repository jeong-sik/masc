module Board = Patchbay_drop_board
module Intake = Patchbay_drop_intake
module Commit = Patchbay_drop_commit

type rejection =
  | Answer_missing of string
  | Answer_invalid of
      { field_id : string
      ; detail : string
      }
  | Answers_refused of Board.refusal_reason

let rejection_to_string = function
  | Answer_missing field_id ->
      Printf.sprintf "missing required answer for '%s'" field_id
  | Answer_invalid { field_id; detail } ->
      Printf.sprintf "invalid answer for '%s': %s" field_id detail
  | Answers_refused reason -> Board.refusal_reason_to_string reason

type outcome =
  | Committed of Intake.dock_commit
  | Refused of Board.refusal_reason
  | Needs_answers of
      { questions : Intake.intake_question list
      ; rejected : rejection option
      }

let rejection_of_failure = function
  | Intake.Missing_required_answer field_id -> Ok (Answer_missing field_id)
  | Intake.Invalid_answer { field_id; detail } ->
      Ok (Answer_invalid { field_id; detail })
  | Intake.Commit_refused reason -> Ok (Answers_refused reason)
  | Intake.Layout_failed error ->
      Error (Patchbay_bay_layout.layout_error_to_string error)

let drop ~ctx ~subject ~target ~answers =
  let commit ~(asked : Intake.intake_question list) answers =
    Commit.commit_drop ~ctx
      ~asked_fields:(List.map (fun (q : Intake.intake_question) -> q.field_id) asked)
      ~subject ~target ~answers
  in
  let questions_for answers = Patchbay_drop_questions.questions_for_drop ~ctx ~subject ~answers target in
  let asks field_id = List.exists (fun (q : Intake.intake_question) -> String.equal q.field_id field_id) in
  let newly_asked questions =
    let first = lazy (questions_for []) in
    List.mem_assoc "out_port" answers && List.exists
      (fun (q : Intake.intake_question) ->
        not (List.mem_assoc q.field_id answers)
        && not (asks q.field_id (Lazy.force first)))
      questions
  in
  let with_answers (questions : Intake.intake_question list) =
    match answers with
    | [] -> Ok (Needs_answers { questions; rejected = None })
    | _ :: _ when newly_asked questions ->
        (* First show the questions the choice of output revealed.
           A missing answer to an unseen question is not a refusal. *)
        Ok (Needs_answers { questions; rejected = None })
    | _ :: _ -> (
        match commit ~asked:questions answers with
        | Commit.Committed change -> Ok (Committed change)
        | Commit.Commit_failed failure ->
            Result.map
              (fun rejection ->
                Needs_answers { questions; rejected = Some rejection })
              (rejection_of_failure failure)
        | Commit.Need_feedback_questions more ->
            Ok
              (Needs_answers
                 { questions = questions @ more
                 ; rejected = Some (Answer_missing "exclude_actor")
                 }))
  in
  match Patchbay_drop_target.evaluate_target_compatibility ~ctx ~subject target with
  | Error reason -> Ok (Refused reason)
  | Ok () -> (
      match questions_for answers with
      | questions when List.mem_assoc Intake.channel_question.field_id answers
                       && not (asks Intake.channel_question.field_id questions) ->
          let why = Board.Refuse_no_compatible_ports "the selected output takes no channel filter" in
          if List.is_empty questions then Ok (Refused why)
          else Ok (Needs_answers { questions; rejected = Some (Answers_refused why) })
      | _ :: _ as questions -> with_answers questions
      | [] -> (
          (* A target may now have one possible connection. A submitted
             choice from the previous target still has to match it. *)
          match commit ~asked:[] answers with
          | Commit.Committed change -> Ok (Committed change)
          | Commit.Need_feedback_questions questions -> with_answers questions
          | Commit.Commit_failed failure -> (
              match rejection_of_failure failure with
              | Ok (Answers_refused reason) -> Ok (Refused reason)
              | Ok (Answer_invalid _ as stale) when not (List.is_empty answers) ->
                  Ok (Refused (Board.Refuse_no_compatible_ports (rejection_to_string stale)))
              | Ok ((Answer_missing _ | Answer_invalid _) as unasked) ->
                  Error (rejection_to_string unasked)
              | Error detail -> Error detail)))
