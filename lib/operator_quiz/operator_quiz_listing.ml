module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Store = Operator_quiz_store
module Request = Addon_records.Request
module Course = Quiz_course_laws

type t =
  | Read of { session : Session.t; request : Request.t }
  | Author of { session : Session.t; request_id : string; body : Yojson.Safe.t;
                payload : Operator_quiz_bodies.author_payload }
  | Grade of { requested : Event.Grade_requested.t; body : Yojson.Safe.t }
  | Ask of { session : Session.t; ask_id : string; body : Yojson.Safe.t }

open Result.Syntax

let rec last = function [] -> None | [ only ] -> Some only | _ :: rest -> last rest

let request_id = function
  | Read { request; _ } -> Request.request_id request
  | Author { request_id; _ } -> request_id
  | Grade { requested; _ } -> requested.request_id
  | Ask { ask_id; _ } -> ask_id

let to_json = function
  | Read { request; _ } -> Request.to_json request
  | Author { body; _ } | Grade { body; _ } | Ask { body; _ } -> body

(* Identify requests before opening any retained bodies. A delivery only
   needs its own body. A listing can still serve the readable requests. *)
type pending =
  | Next_read of Session.t
  | Pending_author of Session.t * Event.Exact_requested.t
  | Pending_grade of Session.t * Event.Grade_requested.t
  | Open_ask of Session.t * string

let pending_id = function
  | Next_read session -> Store.next_read_id session
  | Pending_author (_, requested) -> requested.request_id
  | Pending_grade (_, requested) -> requested.request_id
  | Open_ask (_, ask_id) -> ask_id

let resolve ~scopes store sessions entry =
  (* The operator can still answer a question that was already posed.
     A grade it needs will have to pass its own grant check before leaving
     the worker. An unbound worker exposes no retained request. *)
  let* () = match scopes with
    | [] -> Error (`Invalid_binding "the worker has not observed the record grants")
    | _ :: _ -> Ok () in
  match entry with
  | (Next_read session | Pending_author (session, _))
    when not (Operator_quiz_parts.Study.covers scopes session.study) ->
    Error (`Invalid_binding
      ("the original record grants are not active for " ^ session.session_id
       ^ ". Start a new mixed, quick or explain round to read with the current grants."))
  | Next_read session ->
    let* next = Store.next_read store session sessions in
    Ok (Option.map (fun request -> Read { session; request }) next)
  | Pending_author (session, requested) ->
    let* body = Store.read_author store requested in
    let* payload = Operator_quiz_bodies.author_payload ~phase:requested.phase body in
    Ok (Some (Author { session; request_id = requested.request_id; body; payload }))
  | Pending_grade (session, _) when not (Operator_quiz_parts.Study.covers scopes session.study) ->
    (* A withheld grade stays pending and the question reports grants_changed. *)
    Ok None
  | Pending_grade (_, requested) ->
    let* retained = Store.load_grade store requested in
    let* body = Store.verified_body retained in
    Ok (Some (Grade { requested; body }))
  | Open_ask (session, ask_id) ->
    let body = Operator_quiz_bodies.ask ~ask_id session.posed in
    Ok (Some (Ask { session; ask_id; body }))

let pending sessions =
  let wanted (session : Session.t) = Course.wanted session.state (last session.requests) in
  List.concat_map (fun ((session : Session.t), want) ->
      match want with
      | Course.The_next_record -> [ Next_read session ]
      | Course.The_questions requested -> [ Pending_author (session, requested) ]
      | Course.The_grades ->
        List.filter_map (fun (posed : Event.Posed.t) ->
            Option.map (fun requested -> Pending_grade (session, requested))
              (Session.outstanding_grade session posed.question_id)) session.posed
      | Course.The_answer ->
        Option.to_list (Option.map (fun ask_id -> Open_ask (session, ask_id)) (Session.ask_id session)))
    (Course.in_order wanted sessions)

let find ~scopes store sessions ~request_id =
  let requests = pending sessions in
  match List.find_opt (fun entry -> String.equal request_id (pending_id entry)) requests with
  | None -> Ok None
  | Some entry -> resolve ~scopes store sessions entry

let listed ~scopes store sessions =
  let requests = pending sessions in
  let rec collect available first_error = function
    | [] ->
      (match available, first_error with
       | [], Some error -> Error error
       | [], None | _ :: _, _ -> Ok (List.rev available))
    | entry :: rest ->
      match resolve ~scopes store sessions entry with
      | Ok None -> collect available first_error rest
      | Ok (Some request) -> collect (request :: available) first_error rest
      | Error error ->
        let first_error = match first_error with None -> Some error | Some _ -> first_error in
        collect available first_error rest in
  collect [] None requests

let listing ~scopes store =
  let* sessions = Store.sessions store in
  let* listed = listed ~scopes store sessions in
  Ok (List.map to_json listed)
