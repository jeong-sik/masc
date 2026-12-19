module Event = Operator_quiz_event
module Json = Addon_records.Json
open Operator_quiz_parts

type fields = (string * Yojson.Safe.t) list

let ( let* ) = Result.bind
let invalid text = Error (`Invalid_result text)
let invalidf format = Printf.ksprintf invalid format
let get fields key = Option.value (List.assoc_opt key fields) ~default:`Null

let status = function
  | `Assoc fields ->
    (match get fields "status" with
     | `String status -> Ok (fields, status)
     | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
       invalid "a result must be an object with a status")
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    invalid "a result must be an object with a status"

let python_str = function
  | `String text -> text
  | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) as value -> Json.repr value

type author = Drafts of Yojson.Safe.t list | Input_refused of string | Author_failed of Failure.t

let author ~request_id fields status =
  let failed failure = Ok (Author_failed failure) in
  match status with
  | "answered" ->
    (match get fields "output" with
     | `Assoc output ->
       (match get output "questions" with
        | `List questions -> Ok (Drafts questions)
        | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
          invalid "an answered author request carries output.questions")
     | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
       invalid "an answered author request carries output.questions")
  | "input_refused" -> Ok (Input_refused (python_str (get fields "kind")))
  | "invalid_output" | "output_limit_reached" -> failed (Failure.Author_invalid_output { request_id })
  | "outcome_unknown" -> failed (Failure.Author_outcome_unknown { request_id })
  | "not_allowed" -> failed (Failure.Not_allowed { request_id; reason = python_str (get fields "reason") })
  | "request_id_reused" -> failed (Failure.Not_allowed { request_id; reason = "request_id_reused" })
  | "result_exceeds_frame" -> failed (Failure.Result_exceeds_frame { request_id })
  | other -> invalidf "an author request cannot end as %s" other

type ask = Answered of Event.Answer_received.t | Ask_failed of Failure.t

let all read items =
  let rec go done_ = function
    | [] -> Ok (List.rev done_)
    | item :: rest -> let* item = read item in go (item :: done_) rest in
  go [] items

let malformed detail = invalidf "an answered ask is malformed: %s" detail

(* The answers, responder and time an answered ask must name, refused in
   the order Python read them: a missing key as its KeyError named it. *)
let answered_parts fields =
  let required key = match List.assoc_opt key fields with
    | Some value -> Ok value
    | None -> malformed (Json.repr_string key) in
  let* answers = required "answers" in
  let* answers = match answers with
    | `List answers ->
      Result.map_error (fun (`Log_error text) -> `Invalid_result ("an answered ask is malformed: " ^ text))
        (all Answer.of_json answers)
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> malformed "answers must be an array" in
  let* responder = required "responder" in
  let* answered_at = required "answered_at" in
  let named = "an answered ask names its responder and time" in
  let* responder = match responder with
    | `Assoc responder -> Ok responder
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> invalid named in
  let* answered_at = match answered_at with
    | `Float seconds -> Ok seconds
    | `Int seconds -> Ok (Float.of_int seconds)
    | `Intlit digits -> Ok (float_of_string digits)
    | `Assoc _ | `Bool _ | `List _ | `Null | `String _ -> invalid named in
  Ok (answers, responder, answered_at)

let rubric (posed : Event.Posed.t list) question_id =
  List.exists (fun (posed : Event.Posed.t) ->
    String.equal posed.question_id question_id
    && match posed.key with Key.Rubric _ -> true | Key.Choices _ -> false) posed

let ask ~ask_id posed fields status =
  match status with
  | "answered" ->
    let* answers, responder, answered_at = answered_parts fields in
    (* The host refuses an answer that leaves a question out, so each posed
       question has exactly one response. *)
    let ids = List.sort String.compare in
    let named = ids (List.map (fun (answer : Answer.t) -> answer.question_id) answers) in
    if named <> ids (List.map (fun (posed : Event.Posed.t) -> posed.question_id) posed) then
      invalid "the answers do not name each posed question once"
    else if List.exists (fun (answer : Answer.t) ->
        match answer.response with
        | Response.Chose _ -> rubric posed answer.question_id
        | Response.Wrote _ | Response.Skipped -> false) answers then
      invalid "an answer chooses on a question that has no choices"
    else
      let received = { Event.Answer_received.ask_id; answers; responder; answered_at } in
      (match Operator_quiz_log.unreadable (Event.Answer_received received) with
       | Some problem -> invalidf "the answer cannot be kept: %s" problem
       | None -> Ok (Answered received))
  | "not_allowed" -> Ok (Ask_failed (Failure.Not_allowed { request_id = ask_id; reason = python_str (get fields "reason") }))
  | "request_id_reused" -> Ok (Ask_failed (Failure.Not_allowed { request_id = ask_id; reason = "request_id_reused" }))
  | "result_exceeds_frame" -> Ok (Ask_failed (Failure.Result_exceeds_frame { request_id = ask_id }))
  | other -> invalidf "an ask of this package cannot end as %s" other

(* A detail that says something, or none. *)
let detail = function
  | `String text when not (Json.is_blank text) -> Some text
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None

let judgment (requested : Event.Grade_requested.t) output =
  let carries = "an answered grade request carries the grade schema's verdict and rationale" in
  match output with
  | `Assoc output when List.sort_uniq String.compare (List.map fst output) = [ "rationale"; "verdict" ]
                       && List.length output = 2 ->
    let* rationale = match get output "rationale" with
      | `String rationale -> Ok rationale
      | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> invalid carries in
    let* judgment = match get output "verdict" with
      | `String "correct" -> Ok Judgment.Correct
      | `String "incorrect" -> Ok Judgment.Incorrect
      | `String "void" -> Ok Judgment.Void
      | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) as other ->
        invalidf "%s is not a verdict of the grade schema" (Json.repr other) in
    if Json.is_blank rationale then
      Ok (Event.Grade_failed { ask_id = requested.ask_id; question_id = requested.question_id;
                               request_id = requested.request_id; kind = Grade_failure.Invalid_output;
                               detail = Some "the rationale is only whitespace" })
    else
      Ok (Event.Judged { ask_id = requested.ask_id; question_id = requested.question_id; judgment; rationale;
                         request_id = requested.request_id })
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> invalid carries

let grade (requested : Event.Grade_requested.t) fields status =
  let failed kind detail =
    Ok (Event.Grade_failed { ask_id = requested.ask_id; question_id = requested.question_id;
                             request_id = requested.request_id; kind; detail }) in
  let* event = match status with
    | "answered" -> judgment requested (get fields "output")
    | "invalid_output" | "output_limit_reached" -> failed Grade_failure.Invalid_output (detail (get fields "detail"))
    | "input_refused" -> failed Grade_failure.Input_refused (detail (get fields "kind"))
    | "outcome_unknown" -> failed Grade_failure.Outcome_unknown None
    | "not_allowed" -> failed Grade_failure.Not_allowed (detail (get fields "reason"))
    | "request_id_reused" -> failed Grade_failure.Not_allowed (Some "request_id_reused")
    | "result_exceeds_frame" -> failed Grade_failure.Result_exceeds_frame None
    | other -> invalidf "a grade request cannot end as %s" other in
  (* The result is final either way; one the log cannot keep is the output's
     failure, so the answer waits visibly instead of the result being
     delivered again and again. *)
  match Operator_quiz_log.unreadable (Event.Grading event) with
  | None -> Ok event
  | Some _ -> failed Grade_failure.Invalid_output (Some "the output holds text the log cannot keep")
