module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Store = Operator_quiz_store
module Bodies = Operator_quiz_bodies
module Grading = Operator_quiz_grading
open Operator_quiz_parts

open Result.Syntax

let response (answer : Event.Answer_received.t) question_id =
  match Grading.response_to answer question_id with
  | Some response -> Ok response
  | None -> Error (`Log_error (Printf.sprintf "the answer to %s gives no response to %s" answer.ask_id question_id))

type grade = { session : Session.t; posed : Event.Posed.t; answer : Response.t }

(* Planning does no I/O. Both a new compose and the verification of a
   recovered one use the sessions as they stood just before the opening. *)
let grades_due scopes sessions =
  let for_session (session : Session.t) =
    match session.state with
    | Session.Answered answer ->
      let* grades = Masc_result_list.map (fun (posed : Event.Posed.t) ->
          let* answer = response answer posed.question_id in
          if Grading.wants_a_grade session posed.question_id answer then
            Ok (Some { session; posed; answer })
          else Ok None) session.posed in
      Ok (List.filter_map Fun.id grades)
    | Session.Writing | Session.Asked | Session.Failed _ | Session.Superseded _ -> Ok [] in
  let authorized = List.filter (fun (session : Session.t) -> Study.covers scopes session.study) sessions in
  Result.map List.concat (Masc_result_list.map for_session authorized)

let objection session (posed : Event.Posed.t) response ~note ~records =
  let* prior = Grading.verdict session posed response in
  Ok { Bodies.note; prior; records }

(* A request takes along the last objection that no judgment has answered
   yet. A page that is gone must not stop the next quiz, so it goes with the
   records that can still be read. *)
let request_due store sessions { session; posed; answer } =
  let* dispute = match Session.unheard_dispute session posed.question_id with
    | None -> Ok None
    | Some disputed ->
      let* records = Store.readable_record_texts store sessions posed.sources in
      Result.map Option.some (objection session posed answer ~note:disputed.note ~records) in
  Store.request_grade store session posed answer ~dispute

(* The fold into sessions removes intervening actions. Read adjacent
   lines in the log when checking which action wrote a grade request. *)
type line =
  | Opening of Event.Session_opened.t * Study.t
  | Dispute of Event.Disputed.t
  | Grade of Event.Grade_requested.t
  | Failure of Event.Grade_failed.t
  | Other

let line = function
  | Event.Study_requested (opening, study) -> Opening (opening, study)
  | Grading (Disputed disputed) -> Dispute disputed
  | Grading (Grade_requested requested) -> Grade requested
  | Grading (Grade_failed failed) -> Failure failed
  | Session_opened _ | Material_read _ | Exact_requested _ | Author_context_recorded _
  | Posed _ | Draft_rejected _ | Session_failed _ | Answer_received _ | Grading (Judged _) -> Other

let following_grade = function
  | [] -> None
  | next :: _ ->
    match line next with
    | Grade requested -> Some requested
    | Opening _ | Dispute _ | Failure _ | Other -> None

let after_grade request_id = function
  | [] -> []
  | next :: rest as events ->
    match line next with
    | Failure failed when String.equal failed.request_id request_id
                          && failed.kind = Grade_failure.Request_exceeds_frame -> rest
    | Failure _ | Grade _ | Dispute _ | Opening _ | Other -> events

(* A grade too large to list is written together with its terminal
   failure. Its first line alone is insufficient. A later judgment or
   failure already consumed the request, even if the frame has changed. *)
let check_grade store sessions (request : Event.Grade_requested.t) =
  let waiting = List.find_map (fun session ->
      if Session.ask_id session = Some request.ask_id then Session.outstanding_grade session request.question_id
      else None) sessions in
  match waiting with
  | Some pending when String.equal pending.request_id request.request_id ->
    let* retained = Store.load_grade store request in
    let* body = Store.verified_body retained in
    if Store.fits store body then Ok ()
    else Error (`Log_error (Printf.sprintf "grade %s does not fit and has no recorded failure" request.request_id))
  | None | Some _ -> Ok ()

let rec check_grades store sessions events = function
  | [] -> Ok ()
  | { session; posed; answer = _ } :: grades ->
    match events, following_grade events with
    | _ :: rest, Some request when
        String.equal request.ask_id posed.ask_id && String.equal request.question_id posed.question_id
        && String.equal request.request_id (Bodies.grade_request_id session posed) ->
      let* () = check_grade store sessions request in
      check_grades store sessions (after_grade request.request_id rest) grades
    | _, Some _ | _, None ->
      Error (`Log_error (Printf.sprintf "missing grade for %s/%s" posed.ask_id posed.question_id))

type launch = Writing of string | Reviewing of string | Nothing_due

let launch session_id = function
  | Study.Read _ -> Writing session_id
  | Study.Review [] -> Nothing_due
  | Study.Review (_ :: _) -> Reviewing session_id

let verify_opening store sessions ~action_request_id ~session_id ~questions ~mode events =
  let incomplete = Error (`Log_error (Printf.sprintf "incomplete compose action %s" action_request_id)) in
  let rec find prior = function
    | [] -> incomplete
    | event :: rest ->
      match line event with
      | Opening (first, study) when String.equal first.action_request_id action_request_id ->
        if first.questions <> questions || not (String.equal first.session_id session_id)
           || Study.requested study <> mode then incomplete
        else
          let* () = match study.mode with
            | Study.Review _ -> Ok ()
            | Study.Read _ ->
              let* before = Session.fold (List.rev prior) in
              let* grades = grades_due study.scopes before in
              check_grades store sessions rest grades in
          Ok (launch session_id study.mode)
      | Opening _ | Dispute _ | Grade _ | Failure _ | Other -> find (event :: prior) rest in
  find [] events

let compose store ~action_request_id ~questions ~mode ~scopes ~grants ~language ~opened_at =
  let session_id = Bodies.session_id_of action_request_id in
  let* events, sessions = Store.snapshot store in
  let opened event = match line event with
    | Opening (first, _) -> String.equal first.session_id session_id
    | Dispute _ | Grade _ | Failure _ | Other -> false in
  if List.exists opened events
     || List.exists (fun (session : Session.t) -> String.equal session.session_id session_id) sessions then begin
    let* () = Store.confirm store in
    verify_opening store sessions ~action_request_id ~session_id ~questions ~mode events
  end else
    let* grants, study, again = match mode with
      | Study.Review () ->
        let* study = Operator_quiz_review.plan store sessions ~session_id ~scopes ~questions in
        let grants = List.filter (fun (grant : Addon_records.Grant.t) ->
            List.mem_assoc grant.source_id study.scopes) grants in
        Ok (grants, study, [])
      | Study.Read { format; initial_window_hours } ->
        let* due = grades_due scopes sessions in
        let* grades = Masc_result_list.map (request_due store sessions) due in
        let study = { Study.mode = Study.Read { format; initial_window_hours }; scopes } in
        Ok (grants, study, List.concat grades) in
    let opening = { Event.Session_opened.session_id; action_request_id; questions; grants; language; opened_at } in
    let* () = Store.append store (Event.Study_requested (opening, study) :: again) in
    Ok (launch session_id study.mode)

type written =
  | With_its_request of Event.Grade_requested.t  (* also one that a later quiz wrote *)
  | Without_its_request  (* the worker stopped between the two lines *)
  | Another_dispute

(* The first request for the question after its objection carries it, unless
   another objection to the same question came in between. *)
let written_with ~action_request_id ~ask_id ~question_id ~note =
  let same ask question = String.equal ask ask_id && String.equal question question_id in
  let rec request = function
    | [] -> Without_its_request
    | event :: rest ->
      match line event with
      | Grade requested when same requested.ask_id requested.question_id -> With_its_request requested
      | Dispute disputed when same disputed.ask_id disputed.question_id -> Another_dispute
      | Grade _ | Dispute _ | Opening _ | Failure _ | Other -> request rest in
  let rec find = function
    | [] -> None
    | event :: rest ->
      match line event with
      | Dispute disputed when String.equal disputed.action_request_id action_request_id ->
        Some (if same disputed.ask_id disputed.question_id && String.equal disputed.note note then request rest
              else Another_dispute)
      | Opening _ | Grade _ | Failure _ | Dispute _ | Other -> find rest
  in
  find

(* Writes the request that the worker did not get to. *)
let finish_dispute store sessions ~action_request_id ~ask_id ~question_id =
  let unmatched = Error (`Log_error (Printf.sprintf "dispute %s has no matching grade request" action_request_id)) in
  match List.find_opt (fun session -> Session.ask_id session = Some ask_id) sessions with
  | None -> unmatched
  | Some session ->
    match Session.dispute_standing session question_id with
    | Session.Disputable { posed; answer } ->
      let* answer = response answer question_id in
      let* requested = request_due store sessions { session; posed; answer } in
      let* () = Store.append store requested in
      Ok (Bodies.grade_request_id session posed)
    | Session.Not_answered | Session.Grade_waiting _ -> unmatched

let dispute ?scopes store ~action_request_id ~ask_id ~question_id ~note =
  let* events, sessions = Store.snapshot store in
  let target = List.find_opt (fun session -> Session.ask_id session = Some ask_id) sessions in
  let* () = match scopes, target with
    | Some active, Some session when not (Study.covers active session.study) ->
      Error (`Dispute_refused "the question's original record grants are not active")
    | Some _, (Some _ | None) | None, _ -> Ok () in
  match written_with ~action_request_id ~ask_id ~question_id ~note events with
  | Some (With_its_request request) ->
    let* () = Store.confirm store in
    let* () = check_grade store sessions request in
    Ok request.request_id
  | Some Without_its_request ->
    let* () = Store.confirm store in
    finish_dispute store sessions ~action_request_id ~ask_id ~question_id
  | Some Another_dispute ->
    let* () = Store.confirm store in
    Error (`Log_error (Printf.sprintf "dispute %s has no matching grade request" action_request_id))
  | None ->
    let refused text = Error (`Dispute_refused text) in
    let not_answered = Printf.sprintf "%s/%s is not an answered question of this package" ask_id question_id in
    if Addon_records.Json.is_blank note then refused "a dispute says what is wrong with the grade"
    else
      (* An ask belongs to one session (the log refuses a second). *)
      match target with
      | None -> refused not_answered
      | Some session ->
        (match Session.dispute_standing session question_id with
         | Session.Not_answered -> refused not_answered
         | Session.Grade_waiting _ -> refused (Printf.sprintf "a grade request for %s/%s is still waiting" ask_id question_id)
         | Session.Disputable { posed; answer } ->
           let* response = response answer question_id in
           let* records = Store.record_texts store sessions posed.sources in
           let* objection = objection session posed response ~note ~records in
           let disputed = Event.Grading (Event.Disputed { ask_id; question_id; note; action_request_id }) in
           let* requested = Store.request_grade store session posed response ~dispute:(Some objection) in
           let* () = Store.append store (disputed :: requested) in
           Ok (Bodies.grade_request_id session posed))
