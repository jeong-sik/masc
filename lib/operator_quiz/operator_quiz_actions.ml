module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Store = Operator_quiz_store
module Bodies = Operator_quiz_bodies
module Grading = Operator_quiz_grading
open Operator_quiz_parts

let ( let* ) = Result.bind

let response (answer : Event.Answer_received.t) question_id =
  match Grading.response_to answer question_id with
  | Some response -> Ok response
  | None -> Error (`Log_error (Printf.sprintf "the answer to %s gives no response to %s" answer.ask_id question_id))

type grade = { session : Session.t; posed : Event.Posed.t; answer : Response.t }

(* Planning does no I/O. Both a new compose and the verification of a
   recovered one use the sessions as they stood just before the opening. *)
let grades_due sessions =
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
  Result.map List.concat (Masc_result_list.map for_session sessions)

let objection store sessions session (posed : Event.Posed.t) response ~note =
  let* prior = Grading.verdict session posed response in
  let* records = Store.record_texts store sessions posed.sources in
  Ok { Bodies.note; prior; records }

(* A request takes along the objection that no judgment has answered yet. *)
let request_due store sessions { session; posed; answer } =
  let* dispute = match Session.unheard_dispute session posed.question_id with
    | None -> Ok None
    | Some disputed ->
      Result.map Option.some (objection store sessions session posed answer ~note:disputed.note) in
  Store.request_grade store session posed answer ~dispute

(* The fold into sessions removes intervening actions. Read adjacent
   lines in the log when checking which action wrote a grade request. *)
type line =
  | Opening of Event.Session_opened.t
  | Dispute of Event.Disputed.t
  | Grade of Event.Grade_requested.t
  | Failure of Event.Grade_failed.t
  | Other

let line = function
  | Event.Session_opened opening -> Opening opening
  | Grading (Disputed disputed) -> Dispute disputed
  | Grading (Grade_requested requested) -> Grade requested
  | Grading (Grade_failed failed) -> Failure failed
  | Material_read _ | Exact_requested _ | Author_context_recorded _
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

let verify_opening store sessions ~action_request_id ~session_id ~questions events =
  let incomplete = Error (`Log_error (Printf.sprintf "incomplete compose action %s" action_request_id)) in
  let rec find prior = function
    | [] -> incomplete
    | event :: rest ->
      match line event with
      | Opening first when String.equal first.action_request_id action_request_id ->
        let* before = Session.fold (List.rev prior) in
        let* grades = grades_due before in
        if first.questions <> questions || not (String.equal first.session_id session_id) then incomplete
        else
          let* () = check_grades store sessions rest grades in
          Ok session_id
      | Opening _ | Dispute _ | Grade _ | Failure _ | Other -> find (event :: prior) rest in
  find [] events

let compose store ~action_request_id ~questions ~grants ~language ~opened_at =
  let session_id = Bodies.session_id_of action_request_id in
  let* events, sessions = Store.snapshot store in
  if List.exists (fun (session : Session.t) -> String.equal session.session_id session_id) sessions then begin
    let* () = Store.confirm store in
    verify_opening store sessions ~action_request_id ~session_id ~questions events
  end else
    let* due = grades_due sessions in
    let* again = Masc_result_list.map (request_due store sessions) due in
    let opened = Event.Session_opened { session_id; action_request_id; questions; grants; language; opened_at } in
    let* () = Store.append store (opened :: List.concat again) in
    Ok session_id

type written =
  | With_its_request of Event.Grade_requested.t
  | Without_its_request  (* the worker stopped between the two lines *)
  | Another_dispute

let written_with ~action_request_id ~ask_id ~question_id ~note =
  let rec find = function
    | [] -> None
    | event :: rest ->
      match line event with
      | Dispute disputed when String.equal disputed.action_request_id action_request_id ->
        let agrees = String.equal disputed.ask_id ask_id && String.equal disputed.question_id question_id
                     && String.equal disputed.note note in
        Some (match agrees, following_grade rest with
          | false, (Some _ | None) -> Another_dispute
          | true, Some requested when String.equal requested.ask_id ask_id
                                      && String.equal requested.question_id question_id -> With_its_request requested
          | true, (Some _ | None) -> Without_its_request)
      | Opening _ | Grade _ | Failure _ | Dispute _ | Other -> find rest
  in
  find

(* Writes the request that the worker did not get to. When a quiz has asked
   since, that request took the objection along. *)
let finish_dispute store sessions ~action_request_id ~ask_id ~question_id =
  let unmatched = Error (`Log_error (Printf.sprintf "dispute %s has no matching grade request" action_request_id)) in
  match List.find_opt (fun session -> Session.ask_id session = Some ask_id) sessions with
  | None -> unmatched
  | Some session ->
    match Session.unheard_dispute session question_id, Session.outstanding_grade session question_id,
          Session.dispute_standing session question_id with
    | Some disputed, Some waiting, (Session.Disputable _ | Session.Not_answered | Session.Grade_waiting _)
      when String.equal disputed.action_request_id action_request_id ->
      Ok waiting.request_id
    | Some disputed, None, Session.Disputable { posed; answer }
      when String.equal disputed.action_request_id action_request_id ->
      let* answer = response answer question_id in
      let* requested = request_due store sessions { session; posed; answer } in
      let* () = Store.append store requested in
      Ok (Bodies.grade_request_id session posed)
    | (Some _ | None), (Some _ | None), (Session.Disputable _ | Session.Not_answered | Session.Grade_waiting _) ->
      unmatched

let dispute store ~action_request_id ~ask_id ~question_id ~note =
  let* events, sessions = Store.snapshot store in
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
      match List.find_opt (fun session -> Session.ask_id session = Some ask_id) sessions with
      | None -> refused not_answered
      | Some session ->
        (match Session.dispute_standing session question_id with
         | Session.Not_answered -> refused not_answered
         | Session.Grade_waiting _ -> refused (Printf.sprintf "a grade request for %s/%s is still waiting" ask_id question_id)
         | Session.Disputable { posed; answer } ->
           let* response = response answer question_id in
           let* objection = objection store sessions session posed response ~note in
           let disputed = Event.Grading (Event.Disputed { ask_id; question_id; note; action_request_id }) in
           let* requested = Store.request_grade store session posed response ~dispute:(Some objection) in
           let* () = Store.append store (disputed :: requested) in
           Ok (Bodies.grade_request_id session posed))
