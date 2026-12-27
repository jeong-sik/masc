module Event = Operator_quiz_event
module Grant = Addon_records.Grant
module Course = Quiz_course_laws
module Laws = Quiz_grade_laws
module Parts = Operator_quiz_parts
open Parts

type ('answer, 'failure, 'name) state_of = ('answer, 'failure, 'name) Course.state =
  | Writing
  | Asked
  | Answered of 'answer
  | Failed of 'failure
  | Superseded of 'name

type state = (Event.Answer_received.t, Failure.t, string) state_of

type t = {
  session_id : string;
  action_request_id : string;
  questions : int;
  grants : Grant.t list;
  language : string;
  opened_at : float;
  study : Study.t option;
  state : state;
  material : Event.Material_read.t list;
  requests : Event.Exact_requested.t list;
  rejected : Event.Draft_rejected.t list;
  posed : Event.Posed.t list;
  grading : Event.grading list;
  history_scope : History_scope.t option;
}

let state_name = function
  | Writing -> "writing"
  | Asked -> "asked"
  | Answered _ -> "answered"
  | Failed _ -> "failed"
  | Superseded _ -> "superseded"

let answer session = match session.state with
  | Answered answer -> Some answer
  | Writing | Asked | Failed _ | Superseded _ -> None

let failure session = match session.state with
  | Failed failure -> Some failure
  | Writing | Asked | Answered _ | Superseded _ -> None

let superseded_by session = match session.state with
  | Superseded by -> Some by
  | Writing | Asked | Answered _ | Failed _ -> None

let ask_id session = match session.posed with (first : Event.Posed.t) :: _ -> Some first.ask_id | [] -> None

let grading_of session question_id =
  List.filter (fun grading -> String.equal (Event.grading_question_id grading) question_id) session.grading

let judgments_of session question_id =
  List.filter_map (function
    | Event.Judged judged -> Some judged
    | Event.Grade_requested _ | Event.Grade_failed _ | Event.Disputed _ -> None) (grading_of session question_id)

let disputes_of session question_id =
  List.filter_map (function
    | Event.Disputed disputed -> Some disputed
    | Event.Grade_requested _ | Event.Grade_failed _ | Event.Judged _ -> None) (grading_of session question_id)

(* A grading event as the proved rules read it. *)
let line : Event.grading -> string Laws.line = function
  | Event.Grade_requested { request_id; _ } -> Asked_for request_id
  | Event.Judged { request_id; judgment; _ } ->
    Judged (request_id, match judgment with
      | Judgment.Correct -> Right
      | Judgment.Incorrect -> Wrong
      | Judgment.Void -> Not_counted)
  | Event.Grade_failed { request_id; _ } -> Could_not request_id
  | Event.Disputed _ -> Objected

(* The lines of one question, from a session's grading events newest first. *)
let lines newest_first question_id =
  List.filter_map (fun grading ->
      if String.equal (Event.grading_question_id grading) question_id then Some (line grading) else None) newest_first

let lines_of session question_id = lines (List.rev session.grading) question_id
let standing_of session question_id = Laws.standing_of (lines_of session question_id)

let unheard_dispute session question_id =
  if Laws.unheard (lines_of session question_id) then
    List.fold_left (fun _ disputed -> Some disputed) None (disputes_of session question_id)
  else None

let outstanding_grade session question_id =
  match standing_of session question_id with
  | Laws.Waits_for request_id ->
    List.find_map (function
      | Event.Grade_requested requested when String.equal requested.request_id request_id -> Some requested
      | Event.Grade_requested _ | Event.Judged _ | Event.Grade_failed _ | Event.Disputed _ -> None) session.grading
  | Laws.Nothing_asked | Laws.Failed_for _ | Laws.Settled | Laws.Only_objected -> None

type dispute_standing =
  | Disputable of { posed : Event.Posed.t; answer : Event.Answer_received.t }
  | Not_answered
  | Grade_waiting of string

let dispute_standing session question_id =
  let posed = List.find_opt (fun (posed : Event.Posed.t) -> String.equal posed.question_id question_id) session.posed in
  let answered = match session.state, posed with
    | Answered answer, Some posed -> Some (posed, answer)
    | (Writing | Asked | Failed _ | Superseded _), (Some _ | None) | Answered _, None -> None in
  match Laws.object_to (Option.is_some answered) (lines_of session question_id), answered with
  | Laws.Take_it, Some (posed, answer) -> Disputable { posed; answer }
  | Laws.After request_id, Some _ -> Grade_waiting request_id
  | Laws.Not_answered, (Some _ | None) | (Laws.Take_it | Laws.After _), None -> Not_answered

(* -- The fold. Each session's lists are kept newest first while folding. -- *)

module Names = Map.Make (String)
module Seen = Set.Make (String)

type folding = {
  sessions : t Names.t;
  order : string list;  (* newest first *)
  by_ask : string Names.t;
  grade_requests : Seen.t;
  disputes : Seen.t;
}

open Result.Syntax
let refuse text = Error (`Log_error text)
let refusef format = Printf.ksprintf refuse format

let opened study (event : Event.Session_opened.t) =
  { session_id = event.session_id; action_request_id = event.action_request_id; questions = event.questions;
    grants = event.grants; language = event.language; opened_at = event.opened_at; study; state = Writing;
    material = []; requests = []; rejected = []; posed = []; grading = []; history_scope = None }

let session folding session_id label =
  match Names.find_opt session_id folding.sessions with
  | Some session -> Ok session
  | None -> refusef "%s names session %s, which was never opened" label session_id

let writing folding session_id label =
  let* session = session folding session_id label in
  if Course.still_writing session.state then Ok session
  else refusef "%s for session %s, which is %s" label session_id (state_name session.state)

let put folding session = { folding with sessions = Names.add session.session_id session folding.sessions }

(* The session that posed [ask_id]. *)
let of_ask folding ask_id =
  Option.bind (Names.find_opt ask_id folding.by_ask) (fun id -> Names.find_opt id folding.sessions)

(* The session that posed [ask_id], when it is answered. *)
let answered_by_ask folding ask_id label =
  match of_ask folding ask_id with
  | Some session when Option.is_some (answer session) -> Ok session
  | Some _ | None -> refusef "%s for ask %s, which no answered session posed" label ask_id

let posed_it (session : t) question_id ask_id label =
  if List.exists (fun (posed : Event.Posed.t) -> String.equal posed.question_id question_id) session.posed then Ok ()
  else refusef "%s for question %s, which ask %s did not pose" label question_id ask_id

let open_session folding study (event : Event.Session_opened.t) =
  if Names.mem event.session_id folding.sessions then refusef "session %s was opened twice" event.session_id
  else
    let supersede session = { session with state = Course.when_another_opens event.session_id session.state } in
    (* A review already has questions. It never takes the writer's place. *)
    let sessions = match study with
      | Some { Study.mode = Review _; _ } -> folding.sessions
      | Some { mode = Read _; _ } | None -> Names.map supersede folding.sessions in
    let folding = { folding with sessions; order = event.session_id :: folding.order } in
    Ok (put folding (opened study event))

let record_context folding (event : Event.Author_context_recorded.t) =
  let* session = writing folding event.session_id "author_context_recorded" in
  let author = function Exact_output.Author -> true | Exact_output.Grade -> false in
  let* () = match session.requests with
    | latest :: _ when String.equal latest.request_id event.request_id && author latest.output -> Ok ()
    | _ :: _ | [] -> refuse "author context does not name the latest author request" in
  match session.history_scope with
  | Some _ -> refuse "author context is invalid or already recorded"
  | None -> Ok (put folding { session with history_scope = Some event.history_scope })

let pose folding (event : Event.Posed.t) =
  let* session = session folding event.session_id "posed" in
  let owned = Option.map (String.equal event.session_id) (Names.find_opt event.ask_id folding.by_ask) in
  let one_ask = List.for_all (fun (posed : Event.Posed.t) -> String.equal posed.ask_id event.ask_id) session.posed in
  let before = List.exists (fun (posed : Event.Posed.t) -> String.equal posed.question_id event.question_id)
      session.posed in
  match Course.may_pose session.state owned one_ask before with
  | Course.Too_late -> refusef "posed for session %s, which is %s" event.session_id (state_name session.state)
  | Course.Anothers_ask -> refusef "ask %s belongs to another session" event.ask_id
  | Course.Under_two_asks -> refusef "session %s posed under two asks" event.session_id
  | Course.Posed_before -> refusef "question %s was posed twice in session %s" event.question_id event.session_id
  | Course.Pose_it state ->
    let by_ask = Names.add event.ask_id event.session_id folding.by_ask in
    Ok (put { folding with by_ask } { session with state; posed = event :: session.posed })

(* The targets, including their order, are fixed by a single log event.
   Regrading an earlier answer must never change an ask after a restart. *)
let repeat ~session_id ~number (posed : Event.Posed.t) =
  let question_id = Printf.sprintf "q%d" number in
  let question = ("question_id", `String question_id) :: List.remove_assoc "question_id" posed.question in
  { posed with session_id; ask_id = session_id ^ "-ask"; question_id; question }

let study_requested folding (opening : Event.Session_opened.t) (study : Study.t) =
  match study.mode with
  | Study.Read _ -> open_session folding (Some study) opening
  | Study.Review [] -> Ok folding
  | Study.Review targets ->
    let* folding = open_session folding (Some study) opening in
    let rec each folding seen number = function
      | [] -> Ok folding
      | (target : Study.target) :: rest ->
        let* prior = answered_by_ask folding target.ask_id "review" in
        let named (p : Event.Posed.t) = String.equal target.question_id p.question_id in
        match List.find_opt named prior.posed with
        | Some p when number <= opening.questions && Study.covers study.scopes prior.study
                      && not (Seen.mem p.item_id seen) ->
          let* folding = pose folding (repeat ~session_id:opening.session_id ~number p) in
          each folding (Seen.add p.item_id seen) (number + 1) rest
        | Some _ | None -> refusef "invalid review target %s/%s" target.ask_id target.question_id in
    each folding Seen.empty 1 targets

let fail folding (event : Event.Session_failed.t) =
  (* An asked session fails when the host refuses its ask by rule. *)
  let* session = session folding event.session_id "session_failed" in
  match Course.when_failed event.reason session.state with
  | Some state -> Ok (put folding { session with state })
  | None -> refusef "session_failed for session %s, which is %s" event.session_id (state_name session.state)

let receive folding (event : Event.Answer_received.t) =
  let* session = match of_ask folding event.ask_id with
    | Some session -> Ok session
    | None -> refusef "answer_received for ask %s, which no session posed" event.ask_id in
  let* state = match Course.when_answered event session.state with
    | Some state -> Ok state
    | None -> refusef "answer_received for session %s, which is %s" session.session_id (state_name session.state) in
  (* A question asked with a rubric has no choices to choose. *)
  let rubric question_id = List.exists (fun (posed : Event.Posed.t) ->
      String.equal posed.question_id question_id
      && match posed.key with Key.Rubric _ -> true | Key.Choices _ -> false) session.posed in
  let chooses_on_rubric (answer : Answer.t) = match answer.response with
    | Response.Chose _ -> rubric answer.question_id
    | Response.Wrote _ | Response.Skipped -> false in
  if List.exists chooses_on_rubric event.answers then
    refusef "answer_received chooses on a question of ask %s that has no choices" event.ask_id
  else Ok (put folding { session with state })

let dispute folding (event : Event.Disputed.t) =
  let* session = answered_by_ask folding event.ask_id "disputed" in
  let* () = posed_it session event.question_id event.ask_id "disputed" in
  let known = Seen.mem event.action_request_id folding.disputes in
  match Laws.may_open known (lines session.grading event.question_id) with
  | Laws.While_one_waits request_id ->
    refusef "disputed for %s/%s while %s waits" event.ask_id event.question_id request_id
  | Laws.Twice -> refusef "dispute action %s was written twice" event.action_request_id
  | Laws.Open_it ->
    let folding = { folding with disputes = Seen.add event.action_request_id folding.disputes } in
    Ok (put folding { session with grading = Event.Disputed event :: session.grading })

(* A grade request, or the judgment or final failure that answers it. *)
let grade folding grading ~request_id =
  let label = Event.grading_name grading in
  let ask_id = Event.grading_ask_id grading and question_id = Event.grading_question_id grading in
  let* session = answered_by_ask folding ask_id label in
  let* () = posed_it session question_id ask_id label in
  let lines = lines session.grading question_id in
  let* folding = match grading with
    | Event.Grade_requested _ ->
      (match Laws.may_open (Seen.mem request_id folding.grade_requests) lines with
       | Laws.While_one_waits waiting -> refusef "%s for %s/%s while %s waits" label ask_id question_id waiting
       | Laws.Twice -> refusef "grade request %s was written twice" request_id
       | Laws.Open_it -> Ok { folding with grade_requests = Seen.add request_id folding.grade_requests })
    | Event.Judged _ | Event.Grade_failed _ | Event.Disputed _ ->
      if Laws.is_waited_for String.equal request_id lines then Ok folding
      else refusef "%s for %s, which is not the waiting grade request" label request_id in
  Ok (put folding { session with grading = grading :: session.grading })

let step folding = function
  | Event.Session_opened event -> open_session folding None event
  | Event.Study_requested (opening, study) -> study_requested folding opening study
  | Event.Material_read event ->
    let* session = writing folding event.session_id "material_read" in
    Ok (put folding { session with material = event :: session.material })
  | Event.Exact_requested event ->
    let* session = writing folding event.session_id "exact_requested" in
    Ok (put folding { session with requests = event :: session.requests; history_scope = None })
  | Event.Author_context_recorded event -> record_context folding event
  | Event.Draft_rejected event ->
    let* session = writing folding event.session_id "draft_rejected" in
    Ok (put folding { session with rejected = event :: session.rejected })
  | Event.Posed event -> pose folding event
  | Event.Session_failed event -> fail folding event
  | Event.Answer_received event -> receive folding event
  | Event.Grading (Event.Disputed event) -> dispute folding event
  | Event.Grading (Event.Grade_requested { request_id; _ } as grading)
  | Event.Grading (Event.Judged { request_id; _ } as grading)
  | Event.Grading (Event.Grade_failed { request_id; _ } as grading) -> grade folding grading ~request_id

let finished session =
  { session with material = List.rev session.material; requests = List.rev session.requests;
                 rejected = List.rev session.rejected; posed = List.rev session.posed;
                 grading = List.rev session.grading }

let fold events =
  let start = { sessions = Names.empty; order = []; by_ask = Names.empty; grade_requests = Seen.empty;
                disputes = Seen.empty } in
  let rec go folding = function
    | [] -> Ok folding
    | event :: rest -> let* folding = step folding event in go folding rest in
  let* folding = go start events in
  (* Every id in [order] was added to [sessions] with it, and none is removed. *)
  Ok (List.filter_map (fun session_id -> Option.map finished (Names.find_opt session_id folding.sessions))
        (List.rev folding.order))
