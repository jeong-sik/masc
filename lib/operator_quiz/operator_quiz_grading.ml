module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Source = Addon_records.Source
module Laws = Quiz_grade_laws
open Operator_quiz_parts

type verdict = Laws.verdict = Correct | Incorrect | Skipped | Awaiting_judgment | Void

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

let is_miss = Laws.missed
let is_graded = Laws.graded

let answered = function
  | Response.Chose chosen -> Laws.Chose chosen
  | Response.Wrote _ -> Laws.Wrote
  | Response.Skipped -> Laws.Left_out

let right (posed : Event.Posed.t) = match posed.key with
  | Key.Choices ids -> Laws.Choices ids
  | Key.Rubric _ -> Laws.Points

let worth (posed : Event.Posed.t) = function
  | Laws.Worth verdict -> Ok verdict
  | Laws.No_choices ->
    Error (`Log_error (Printf.sprintf "%s/%s has no choices to choose" posed.ask_id posed.question_id))

let by_key posed response = worth posed (Laws.by_key String.equal (answered response) (right posed))

let verdict (session : Session.t) (posed : Event.Posed.t) response =
  worth posed (Laws.worth_of String.equal (answered response) (right posed) (Session.lines_of session posed.question_id))

let changed_verdicts (session : Session.t) (posed : Event.Posed.t) response =
  Result.map (fun (_ : verdict) ->
      Laws.replaced String.equal (answered response) (right posed) (Session.lines_of session posed.question_id))
    (by_key posed response)

let wants_a_grade session question_id response =
  Laws.wants_a_grade (answered response) (Session.lines_of session question_id)

type attempt = { session_id : string; question_id : string; answered_at : float; verdict : verdict }
type item = {
  item_id : string;
  topic : string;
  first_posed_at : float;
  sources : Source.t list;
  attempts : attempt list;
}

(* The verdicts of its attempts, newest first. *)
let tries item = List.rev_map (fun attempt -> attempt.verdict) item.attempts
let latest item = match tries item with last :: _ -> Some last | [] -> None
let correct_streak item = Laws.streak (tries item)
let open_debt item = Laws.owed (tries item)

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
        let* verdict = verdict session posed response in
        if Laws.is_a_try verdict then
          Ok ({ session_id = session.session_id; question_id = posed.question_id;
                answered_at = answer.answered_at; verdict } :: item.attempts)
        else Ok item.attempts in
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
