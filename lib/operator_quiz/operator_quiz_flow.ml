module Event = Operator_quiz_event
module Session = Operator_quiz_session
module Store = Operator_quiz_store
module Listing = Operator_quiz_listing
module Bodies = Operator_quiz_bodies
module Draft = Operator_quiz_draft
module Grading = Operator_quiz_grading
module Results = Operator_quiz_results
module Grant = Addon_records.Grant
module Json = Addon_records.Json
module Read_result = Addon_records.Read_result
module Request = Addon_records.Request
open Operator_quiz_parts

type t = Store.t
type prompts = Bodies.prompts = { author : string; grade : string }
type error = Addon_records.Errors.t

let ( let* ) = Result.bind
let create = Store.create
let with_writes = Store.with_writes
let log_path = Store.log_path
let sessions = Store.sessions
let listing = Listing.listing

let all read items =
  let rec go done_ = function
    | [] -> Ok (List.rev done_)
    | item :: rest -> let* item = read item in go (item :: done_) rest in
  go [] items

let invalid_binding text = Error (`Invalid_binding text)

let language_of_binding binding =
  match List.assoc_opt "language" binding with
  | Some (`String language) when not (Json.is_blank language) -> Ok language
  | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) | None ->
    invalid_binding "binding.language must name the language questions are written in"

let no_sources binding =
  match List.assoc_opt "sources" binding, List.assoc_opt "since" binding with
  | Some (`List []), None -> Ok ()
  | Some (`List []), Some _ -> invalid_binding "binding.since is not read: this package follows no lesson"
  | Some (`List (_ :: _) | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _), _ | None, _ ->
    invalid_binding "binding.sources must be empty: this package reads binding.records and follows no lesson"

let compose store ~action_request_id ~questions ~binding ~opened_at =
  let* grants = Grant.of_binding binding in
  let* language = language_of_binding binding in
  Operator_quiz_actions.compose store ~action_request_id ~questions ~grants ~language ~opened_at

let dispute = Operator_quiz_actions.dispute

(* -- Consuming results. -- *)

let failed (session : Session.t) reason = Event.Session_failed { session_id = session.session_id; reason }

let deliver_read store sessions (session : Session.t) request result =
  (* Parsed before anything of it is kept: a result this package cannot read
     is refused, and the host keeps it and shows the failed delivery. *)
  let* parsed, _ = Read_result.parse request result session.grants in
  let* digest = Store.keep_page store (`Assoc [ "request", Request.to_json request; "result", result ]) in
  let request_id = Request.request_id request in
  let read = Event.Material_read { session_id = session.session_id; request_id; digest } in
  (* A file a commit deleted is not a file at that commit, and the host does
     not read a file larger than it captures. Such a refusal is kept as read
     and skipped; any other refusal ends the session. *)
  let refused = match parsed, Request.kind request with
    | Read_result.Answer (Read_result.Refused { reason }), (Request.Kind.Read_records | Request.Kind.Read_result) ->
      Some reason
    | Read_result.Answer (Read_result.Refused _), Request.Kind.Read_file
    | ( (Read_result.Answer (Read_result.Page _ | Read_result.File _) | Read_result.Retained _ | Read_result.Piece _),
        (Request.Kind.Read_records | Request.Kind.Read_file | Request.Kind.Read_result) ) -> None in
  match refused with
  | Some reason -> Store.append store [ read; failed session (Failure.Not_allowed { request_id; reason }) ]
  | None ->
    let* events = Store.events store in
    let* folded = Session.fold (events @ [ read ]) in
    let* after = match List.find_opt (fun (other : Session.t) -> String.equal other.session_id session.session_id) folded with
      | Some after -> Ok after
      | None -> Error (`Log_error ("session " ^ session.session_id ^ " is not in its own log")) in
    let* next = Store.next_read store after sessions in
    match next with
    | Some _ -> Store.append store [ read ]
    | None ->
      let* history = Store.history after sessions in
      let* records = Store.material store after ~history in
      (match records, history with
       | [], [] ->
         (* With no new record the author can still ask again an item asked
            before (§7); only a workspace with neither has nothing to ask. *)
         Store.append store [ read; failed session Failure.No_material ]
       | _ :: _, _ | [], _ :: _ ->
         let* requested = Store.request_author store after ~history ~scope:History_scope.All records in
         Store.append store (read :: requested))

(* RFC §7: send only the open debt, then the newer half of the material,
   each request smaller than the one before. *)
let reduce store sessions session ~request_id body refusal =
  let* payload = Bodies.author_payload body in
  let* history = Store.history session sessions in
  let narrower = match payload.history_scope with
    | History_scope.All -> List.exists (fun item -> not (Grading.open_debt item)) history
    | History_scope.Open_debt_only -> false in
  let request scope records =
    let* requested = Store.request_author store session ~history ~scope records in
    Store.append store requested in
  if narrower then request History_scope.Open_debt_only payload.material
  else
    match payload.material with
    | _ :: _ :: _ ->
      let dropped = List.length payload.material / 2 in
      request payload.history_scope (List.filteri (fun index _ -> index >= dropped) payload.material)
    | [] | [ _ ] -> Store.append store [ failed session (Failure.Author_input_refused { request_id; refusal }) ]

let deliver_drafts store sessions (session : Session.t) ~request_id body questions =
  let* payload = Bodies.author_payload body in
  let* history = Store.history session sessions in
  let known item_id = List.find_opt (fun (item : Grading.item) -> String.equal item.item_id item_id) history in
  let session_id = session.session_id in
  let ask_id = session_id ^ "-ask" in
  let rec go index rejected (posed : Event.Posed.t list) = function
    | [] -> Ok (List.rev rejected, List.rev posed)
    | value :: rest ->
      let reject reason =
        go (index + 1) (Event.Draft_rejected { session_id; request_id; index; reason } :: rejected) posed rest in
      let* draft = Result.map_error (fun detail -> `Invalid_result (Printf.sprintf
          "question %d does not have the author schema's shape: %s" index detail)) (Draft.of_json value) in
      match Draft.check draft ~material:payload.material ~known with
      | Error reason -> reject reason
      | Ok { sources; reask } ->
        if List.length posed = session.questions then
          reject (Printf.sprintf "the session asked for %d questions" session.questions)
        else
          match reask with
          | Some item_id when List.exists (fun (earlier : Event.Posed.t) -> String.equal earlier.item_id item_id) posed ->
            reject (item_id ^ " is already asked in this session")
          | Some _ | None ->
            let item_id = match reask with Some item_id -> item_id | None -> Draft.item_id ~session_id ~index in
            let question_id = Printf.sprintf "q%d" (List.length posed + 1) in
            let event = Draft.posed draft ~session_id ~ask_id ~question_id ~item_id sources in
            (* The log's own decoder decides what it can keep; a draft it
               would refuse is dropped alone, not the whole author result. *)
            (match Operator_quiz_log.unreadable (Event.Posed event) with
             | Some problem -> reject ("the log cannot keep it: " ^ problem)
             | None -> go (index + 1) rejected (event :: posed) rest) in
  let* rejected, posed = go 0 [] [] questions in
  let ending = match posed with
    | [] -> [ failed session Failure.No_question_passed ]
    | _ :: _ when not (Store.fits store (Bodies.ask ~ask_id posed)) ->
      [ failed session (Failure.Ask_request_exceeds_frame { request_id = ask_id }) ]
    | _ :: _ -> List.map (fun posed -> Event.Posed posed) posed in
  Store.append store (rejected @ ending)

let deliver_author store sessions session ~request_id body fields status =
  let* outcome = Results.author ~request_id fields status in
  match outcome with
  | Results.Drafts questions -> deliver_drafts store sessions session ~request_id body questions
  | Results.Input_refused refusal -> reduce store sessions session ~request_id body refusal
  | Results.Author_failed failure -> Store.append store [ failed session failure ]

(* An answer and the grade request of each written answer are one write, so
   no answer waits for a request that was never made. *)
let deliver_ask store (session : Session.t) ~ask_id fields status =
  let* outcome = Results.ask ~ask_id session.posed fields status in
  match outcome with
  | Results.Ask_failed failure -> Store.append store [ failed session failure ]
  | Results.Answered received ->
    let* grades = all (fun (posed : Event.Posed.t) ->
        match Grading.response_to received posed.question_id with
        | Some (Response.Wrote _ as response) -> Store.request_grade store session posed response ~dispute:None
        | Some (Response.Chose _ | Response.Skipped) | None -> Ok []) session.posed in
    Store.append store (Event.Answer_received received :: List.concat grades)

let deliver store ~request_id result =
  let* fields, status = Results.status result in
  let* sessions = sessions store in
  let* listed = Listing.listed store sessions in
  match List.find_opt (fun listed -> String.equal (Listing.request_id listed) request_id) listed with
  | None -> Ok false
  | Some found ->
    let* () = match found with
      | Listing.Read { session; request } -> deliver_read store sessions session request result
      | Listing.Author { session; request_id; body } ->
        deliver_author store sessions session ~request_id body fields status
      | Listing.Grade { requested; _ } ->
        let* event = Results.grade requested fields status in
        Store.append store [ Event.Grading event ]
      | Listing.Ask { session; ask_id; _ } -> deliver_ask store session ~ask_id fields status in
    Ok true
