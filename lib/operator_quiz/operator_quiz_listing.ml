module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Store = Operator_quiz_store
module Request = Addon_records.Request

type t =
  | Read of { session : Session.t; request : Request.t }
  | Author of { session : Session.t; request_id : string; body : Yojson.Safe.t }
  | Grade of { requested : Event.Grade_requested.t; body : Yojson.Safe.t }
  | Ask of { session : Session.t; ask_id : string; body : Yojson.Safe.t }

let ( let* ) = Result.bind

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
  | Ready of t
  | Pending_author of Session.t * Event.Exact_requested.t
  | Pending_grade of Event.Grade_requested.t

let pending_id = function
  | Ready req -> request_id req
  | Pending_author (_, requested) -> requested.request_id
  | Pending_grade requested -> requested.request_id

let resolve store = function
  | Ready request -> Ok request
  | Pending_author (session, requested) ->
    let* body = Store.read_author store requested in
    Ok (Author {session; request_id = requested.request_id; body})
  | Pending_grade requested ->
    let* retained = Store.load_grade store requested in
    let* body = Store.verified_body retained in
    Ok (Grade {requested; body})

let writing store sessions (session : Session.t) =
  match session.state, last session.requests with
  | Session.Writing, Some requested -> Ok [ Pending_author (session, requested) ]
  | Session.Writing, None ->
    let* next = Store.next_read store session sessions in
    Ok (Option.to_list (Option.map (fun request -> Ready (Read { session; request })) next))
  | (Session.Asked | Session.Answered _ | Session.Failed _ | Session.Superseded _), (Some _ | None) -> Ok []

let grades (session : Session.t) =
  match session.state with
  | Session.Answered _ ->
    List.filter_map (fun (posed : Event.Posed.t) ->
        Option.map (fun requested -> Pending_grade requested)
          (Session.outstanding_grade session posed.question_id)) session.posed
  | Session.Writing | Session.Asked | Session.Failed _ | Session.Superseded _ -> []

let open_ask (session : Session.t) =
  match session.state, Session.ask_id session with
  | Session.Asked, Some ask_id ->
    [ Ready (Ask { session; ask_id; body = Operator_quiz_bodies.ask ~ask_id session.posed }) ]
  | (Session.Writing | Session.Answered _ | Session.Failed _ | Session.Superseded _), (Some _ | None)
  | Session.Asked, None -> []

let pending store sessions =
  let* writing = Masc_result_list.map (writing store sessions) sessions in
  Ok (List.concat writing @ List.concat_map grades sessions @ List.concat_map open_ask sessions)

let find store sessions ~request_id =
  let* requests = pending store sessions in
  match List.find_opt (fun entry -> String.equal request_id (pending_id entry)) requests with
  | None -> Ok None
  | Some entry -> Result.map Option.some (resolve store entry)

let listed store sessions =
  let* requests = pending store sessions in
  let rec collect available first_error = function
    | [] ->
      (match available, first_error with
       | [], Some error -> Error error
       | [], None | _ :: _, _ -> Ok (List.rev available))
    | entry :: rest ->
      match resolve store entry with
      | Ok request -> collect (request :: available) first_error rest
      | Error error ->
        let first_error = match first_error with None -> Some error | Some _ -> first_error in
        collect available first_error rest in
  collect [] None requests

let listing store =
  let* sessions = Store.sessions store in
  let* listed = listed store sessions in
  Ok (List.map to_json listed)
