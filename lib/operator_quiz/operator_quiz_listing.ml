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

let all read items =
  let rec go done_ = function
    | [] -> Ok (List.rev done_)
    | item :: rest -> let* item = read item in go (item :: done_) rest in
  go [] items

let rec last = function [] -> None | [ only ] -> Some only | _ :: rest -> last rest

let request_id = function
  | Read { request; _ } -> Request.request_id request
  | Author { request_id; _ } -> request_id
  | Grade { requested; _ } -> requested.request_id
  | Ask { ask_id; _ } -> ask_id

let to_json = function
  | Read { request; _ } -> Request.to_json request
  | Author { body; _ } | Grade { body; _ } | Ask { body; _ } -> body

let writing store sessions (session : Session.t) =
  match session.state, last session.requests with
  | Session.Writing, Some (requested : Event.Exact_requested.t) ->
    let* body = Store.request_body store requested.digest in
    Ok [ Author { session; request_id = requested.request_id; body } ]
  | Session.Writing, None ->
    let* next = Store.next_read store session sessions in
    Ok (Option.to_list (Option.map (fun request -> Read { session; request }) next))
  | (Session.Asked | Session.Answered _ | Session.Failed _ | Session.Superseded _), (Some _ | None) -> Ok []

let grades store (session : Session.t) =
  match session.state with
  | Session.Answered _ ->
    let* waiting = all (fun (posed : Event.Posed.t) ->
        match Session.outstanding_grade session posed.question_id with
        | Some requested ->
          let* body = Store.request_body store requested.digest in
          Ok [ Grade { requested; body } ]
        | None -> Ok []) session.posed in
    Ok (List.concat waiting)
  | Session.Writing | Session.Asked | Session.Failed _ | Session.Superseded _ -> Ok []

let open_ask (session : Session.t) =
  match session.state, Session.ask_id session with
  | Session.Asked, Some ask_id -> [ Ask { session; ask_id; body = Operator_quiz_bodies.ask ~ask_id session.posed } ]
  | (Session.Writing | Session.Answered _ | Session.Failed _ | Session.Superseded _), (Some _ | None)
  | Session.Asked, None -> []

let listed store sessions =
  let* writing = all (writing store sessions) sessions in
  let* grades = all (grades store) sessions in
  Ok (List.concat writing @ List.concat grades @ List.concat_map open_ask sessions)

let listing store =
  let* sessions = Store.sessions store in
  let* listed = listed store sessions in
  Ok (List.map to_json listed)
