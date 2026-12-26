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
module Course = Quiz_course_laws
open Operator_quiz_parts

type t = Store.t
type prompts = Bodies.prompts = { author : string; grade : string }
type error = Addon_records.Errors.t

open Result.Syntax
let create = Store.create
let with_writes = Store.with_writes
let log_path = Store.log_path
let sessions = Store.sessions
let listing = Listing.listing
let load_grade = Store.load_grade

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

type launch = Operator_quiz_actions.launch = Writing of string | Reviewing of string | Nothing_due

let compose ?(mode = Study.mixed) store ~action_request_id ~questions ~binding ~opened_at =
  let* grants = Grant.of_binding binding in
  let* scopes = Grant.scopes_of_binding binding in
  let* language = language_of_binding binding in
  Operator_quiz_actions.compose store ~action_request_id ~questions ~mode ~scopes ~grants ~language ~opened_at

let dispute ?scopes store ~action_request_id ~ask_id ~question_id ~note =
  let* () = match scopes with
    | None -> Ok ()
    | Some scopes ->
      let* sessions = Store.sessions store in
      match List.find_opt (fun session -> Session.ask_id session = Some ask_id) sessions with
      | Some session when not (Study.covers scopes session.study) ->
        Error (`Dispute_refused "the question's original record grants are not active")
      | Some _ | None -> Ok () in
  Operator_quiz_actions.dispute store ~action_request_id ~ask_id ~question_id ~note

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
  let kind = match Request.kind request with
    | Request.Kind.Read_records -> Course.A_page
    | Request.Kind.Read_file -> Course.A_file
    | Request.Kind.Read_result -> Course.A_piece in
  let refused = match parsed with
    | Read_result.Answer (Read_result.Refused { reason }) when Course.refusal_ends_it kind -> Some reason
    | Read_result.Answer (Read_result.Refused _ | Read_result.Page _ | Read_result.File _)
    | Read_result.Retained _ | Read_result.Piece _ -> None in
  let read_last once_read = Store.append store (Course.with_the_last_read read once_read) in
  match refused with
  | Some reason -> read_last (Course.The_reason (failed session (Failure.Not_allowed { request_id; reason })))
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
      let* once_read = match Course.when_all_is_read records history with
        | Course.Nothing_to_ask -> Ok (Course.The_reason (failed session Failure.No_material))
        | Course.Ask_for_questions -> Store.request_author store after ~history ~scope:History_scope.All records in
      read_last once_read

(* RFC §7: send only the open debt, then the newer half of the material. The
   history is read again each time, so an answer given since the refused
   request can add an item. *)
let reduce store sessions session ~request_id body refusal =
  let* payload = Bodies.author_payload body in
  let* history = Store.history session sessions in
  match Course.after_a_refusal Grading.open_debt history payload.history_scope payload.material with
  | Some (scope, records) ->
    let* requested = Store.request_author store session ~history ~scope records in
    Store.append store (match requested with
      | Course.The_request (first, more) -> first :: more
      | Course.The_reason why -> [ why ])
  | None -> Store.append store [ failed session (Failure.Author_input_refused { request_id; refusal }) ]

let check_format (session : Session.t) (draft : Draft.t) =
  match session.study with
  | Some { mode = Study.Read { format; _ }; _ } ->
    (match format, draft.mode with
     | Study.Mixed, (Draft.Single | Multi | Text) | Quick, Single | Explain, Text -> Ok ()
     | Quick, (Text | Multi) -> Error "quick mode needs a single-choice question"
     | Explain, (Single | Multi) -> Error "explain mode needs a written question")
  | Some { mode = Study.Review _; _ } | None -> Error "the session cannot take new drafts"

let deliver_drafts store sessions (session : Session.t) ~request_id body questions =
  let* payload = Bodies.author_payload body in
  let* history = Store.history session sessions in
  let known item_id = List.find_opt (fun (item : Grading.item) -> String.equal item.item_id item_id) history in
  let session_id = session.session_id in
  let ask_id = session_id ^ "-ask" in
  let* drafts = Masc_result_list.mapi (fun index value ->
      Result.map_error (fun detail -> `Invalid_result (Printf.sprintf
          "question %d does not have the author schema's shape: %s" index detail)) (Draft.of_json value)) questions in
  let check draft =
    let* () = check_format session draft in
    Draft.check draft ~material:payload.material ~known in
  let look index draft = match check draft with
    | Error reason -> Course.Unfit reason
    | Ok { sources = []; _ } -> Course.Unfit "a question must cite at least one source"
    | Ok { sources; reask } ->
      let item_id = match reask with Some item_id -> item_id | None -> Draft.item_id ~session_id ~index in
      Course.Fits (item_id, sources) in
  (* The log's own decoder decides what it can keep; a draft it would refuse
     is dropped alone, not the whole author result. *)
  let make number item_id sources draft =
    let question_id = Printf.sprintf "q%d" number in
    let event = Draft.posed draft ~session_id ~ask_id ~question_id ~item_id sources in
    match Operator_quiz_log.unreadable (Event.Posed event) with
    | Some problem -> Course.Unreadable problem
    | None -> Course.Readable event in
  let refused, asked = Course.choose String.equal look make session.questions 0 1 [] drafts in
  let rejected = List.map (fun (index, why) ->
      let reason = match why with
        | Course.Is_unfit reason -> reason
        | Course.One_too_many -> Printf.sprintf "the session asked for %d questions" session.questions
        | Course.Asked_already item_id -> item_id ^ " is already asked in this session"
        | Course.Is_unreadable problem -> "the log cannot keep it: " ^ problem in
      Event.Draft_rejected { session_id; request_id; index; reason }) refused in
  let posed = List.map snd asked in
  let ending = match Course.when_chosen (fun posed -> Store.fits store (Bodies.ask ~ask_id posed)) posed with
    | Course.No_question_left -> [ failed session Failure.No_question_passed ]
    | Course.Too_large_to_ask -> [ failed session (Failure.Ask_request_exceeds_frame { request_id = ask_id }) ]
    | Course.Ask_them -> List.map (fun posed -> Event.Posed posed) posed in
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
    let* grades = Masc_result_list.map (fun (posed : Event.Posed.t) ->
        match Grading.response_to received posed.question_id with
        | Some response when Grading.wants_a_grade session posed.question_id response ->
          Store.request_grade store session posed response ~dispute:None
        | Some _ | None -> Ok []) session.posed in
    Store.append store (Event.Answer_received received :: List.concat grades)

let deliver ?scopes store ~request_id result =
  let* fields, status = Results.status result in
  let* sessions = sessions store in
  let* found = Listing.find ?scopes store sessions ~request_id in
  match found with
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
