[@@@warning "-a"]
module Operator_quiz_event = Operator_quiz.Event
module Operator_quiz_parts = Operator_quiz.Parts
module Operator_quiz_row = Operator_quiz.Row
module Operator_quiz_session = Old_quiz_session
module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Source = Addon_records.Source
open Operator_quiz_parts

type verdict = Correct | Incorrect | Skipped | Awaiting_judgment | Void

let verdict_name = function
  | Correct -> "correct"
  | Incorrect -> "incorrect"
  | Skipped -> "skipped"
  | Awaiting_judgment -> "awaiting_judgment"
  | Void -> "void"

let equal_verdict left right =
  match left, right with
  | Correct, Correct | Incorrect, Incorrect | Skipped, Skipped | Awaiting_judgment, Awaiting_judgment | Void, Void ->
    true
  | ( (Correct | Incorrect | Skipped | Awaiting_judgment | Void),
      (Correct | Incorrect | Skipped | Awaiting_judgment | Void) ) -> false

let is_miss = function Incorrect | Skipped -> true | Correct | Awaiting_judgment | Void -> false

let same_choices chosen key =
  List.equal String.equal (List.sort_uniq String.compare chosen) (List.sort_uniq String.compare key)

let by_key (posed : Event.Posed.t) response =
  match response, posed.key with
  | Response.Chose chosen, Key.Choices key -> Ok (if same_choices chosen key then Correct else Incorrect)
  | Response.Chose _, Key.Rubric _ ->
    Error (`Log_error (Printf.sprintf "%s/%s has no choices to choose" posed.ask_id posed.question_id))
  | Response.Skipped, (Key.Choices _ | Key.Rubric _) -> Ok Skipped
  | Response.Wrote _, (Key.Choices _ | Key.Rubric _) -> Ok Awaiting_judgment

let judged = function Judgment.Correct -> Correct | Judgment.Incorrect -> Incorrect | Judgment.Void -> Void

let verdict posed response (judgments : Event.Judged.t list) =
  match List.rev judgments with
  | last :: _ -> Ok (judged last.judgment)
  | [] -> by_key posed response

let changed_verdicts posed response (judgments : Event.Judged.t list) =
  Result.map (fun first ->
    let step (current, changes) (event : Event.Judged.t) =
      let next = judged event.judgment in
      let replaced = match current with
        | Awaiting_judgment -> false
        | Correct | Incorrect | Skipped | Void -> not (equal_verdict next current) in
      (next, if replaced then changes + 1 else changes) in
    snd (List.fold_left step (first, 0) judgments))
    (by_key posed response)

type attempt = { session_id : string; question_id : string; answered_at : float; verdict : verdict }
type item = {
  item_id : string;
  topic : string;
  first_posed_at : float;
  sources : Source.t list;
  attempts : attempt list;
}

let latest item = match List.rev item.attempts with last :: _ -> Some last.verdict | [] -> None

let correct_streak item =
  let rec count streak = function
    | { verdict = Correct; _ } :: earlier -> count (streak + 1) earlier
    | { verdict = Incorrect | Skipped | Awaiting_judgment | Void; _ } :: _ | [] -> streak in
  count 0 (List.rev item.attempts)

let open_debt item = match latest item with Some verdict -> is_miss verdict | None -> false

(* The response an answer gives a question: the last that names it, as a
   Python dict built from the answers keeps the last. *)
let response_to (answer : Event.Answer_received.t) question_id =
  List.fold_left (fun found (given : Answer.t) ->
    if String.equal given.question_id question_id then Some given.response else found) None answer.answers

let same_source left right = Yojson.Safe.equal (Source.to_json left) (Source.to_json right)

module Items = Map.Make (String)

let ( let* ) = Result.bind

let items (sessions : Session.t list) =
  let pose (order, items) (session : Session.t) (posed : Event.Posed.t) =
    let order, item = match Items.find_opt posed.item_id items with
      | Some item -> (order, item)
      | None ->
        (posed.item_id :: order,
         { item_id = posed.item_id; topic = posed.topic; first_posed_at = session.opened_at; sources = [];
           attempts = [] }) in
    let add sources source = if List.exists (same_source source) sources then sources else sources @ [ source ] in
    let sources = List.fold_left add item.sources posed.sources in
    let answered = Option.bind (Session.answer session) (fun answer ->
        Option.map (fun response -> (answer, response)) (response_to answer posed.question_id)) in
    let* attempts = match answered with
      | None -> Ok item.attempts
      | Some (answer, response) ->
        let* verdict = verdict posed response (Session.judgments_of session posed.question_id) in
        (match verdict with
         | Void -> Ok item.attempts
         | Correct | Incorrect | Skipped | Awaiting_judgment ->
           Ok ({ session_id = session.session_id; question_id = posed.question_id;
                 answered_at = answer.answered_at; verdict } :: item.attempts)) in
    Ok (order, Items.add posed.item_id { item with sources; attempts } items) in
  let rec each_session state = function
    | [] -> Ok state
    | (session : Session.t) :: rest ->
      let rec each_posed state = function
        | [] -> Ok state
        | posed :: more -> let* state = pose state session posed in each_posed state more in
      let* state = each_posed state session.posed in
      each_session state rest in
  let* order, items = each_session ([], Items.empty) sessions in
  let by_time left right = Float.compare left.answered_at right.answered_at in
  (* Every id in [order] was added to [items] with it. *)
  Ok (List.filter_map (fun item_id ->
      Option.map (fun item -> { item with attempts = List.stable_sort by_time (List.rev item.attempts) })
        (Items.find_opt item_id items)) (List.rev order))
