module Field = Addon_records.Field
module Grant = Addon_records.Grant
module Json = Addon_records.Json
module Source = Addon_records.Source
open Operator_quiz_parts

type fields = (string * Yojson.Safe.t) list

let ( let* ) = Result.bind
let refuse text = Error (`Log_error text)

let all read items =
  let rec go done_ = function
    | [] -> Ok (List.rev done_)
    | item :: rest -> let* item = read item in go (item :: done_) rest in
  go [] items

module Session_opened = struct
  type t = {
    session_id : string;
    action_request_id : string;
    questions : int;
    grants : Grant.t list;
    language : string;
    opened_at : float;
  }
end

module Material_read = struct
  type t = { session_id : string; request_id : string; digest : string }
end

module Exact_requested = struct
  type t = { session_id : string; request_id : string; output : Exact_output.t; digest : string }
end

module Author_context_recorded = struct
  type t = { session_id : string; request_id : string; history_scope : History_scope.t }
end

module Posed = struct
  type t = {
    session_id : string;
    ask_id : string;
    question_id : string;
    item_id : string;
    topic : string;
    question : fields;
    key : Key.t;
    sources : Source.t list;
  }
end

module Draft_rejected = struct
  type t = { session_id : string; request_id : string; index : int; reason : string }
end

module Session_failed = struct
  type t = { session_id : string; reason : Failure.t }
end

module Answer_received = struct
  type t = { ask_id : string; answers : Answer.t list; responder : fields; answered_at : float }
end

module Grade_requested = struct
  type t = { ask_id : string; question_id : string; request_id : string; digest : string }
end

module Judged = struct
  type t = { ask_id : string; question_id : string; judgment : Judgment.t; rationale : string; request_id : string }
end

module Grade_failed = struct
  type t = {
    ask_id : string;
    question_id : string;
    request_id : string;
    kind : Grade_failure.t;
    detail : string option;
  }
end

module Disputed = struct
  type t = { ask_id : string; question_id : string; note : string; action_request_id : string }
end

type grading =
  | Grade_requested of Grade_requested.t
  | Judged of Judged.t
  | Grade_failed of Grade_failed.t
  | Disputed of Disputed.t

type t =
  | Session_opened of Session_opened.t
  | Material_read of Material_read.t
  | Exact_requested of Exact_requested.t
  | Author_context_recorded of Author_context_recorded.t
  | Posed of Posed.t
  | Draft_rejected of Draft_rejected.t
  | Session_failed of Session_failed.t
  | Answer_received of Answer_received.t
  | Grading of grading

let grading_name = function
  | Grade_requested _ -> "GradeRequested"
  | Judged _ -> "Judged"
  | Grade_failed _ -> "GradeFailed"
  | Disputed _ -> "Disputed"

let name = function
  | Session_opened _ -> "SessionOpened"
  | Material_read _ -> "MaterialRead"
  | Exact_requested _ -> "ExactRequested"
  | Author_context_recorded _ -> "AuthorContextRecorded"
  | Posed _ -> "Posed"
  | Draft_rejected _ -> "DraftRejected"
  | Session_failed _ -> "SessionFailed"
  | Answer_received _ -> "AnswerReceived"
  | Grading grading -> grading_name grading

let grading_ask_id = function
  | Grade_requested { ask_id; _ } | Judged { ask_id; _ } | Grade_failed { ask_id; _ } | Disputed { ask_id; _ } -> ask_id

let grading_question_id = function
  | Grade_requested { question_id; _ } | Judged { question_id; _ } | Grade_failed { question_id; _ }
  | Disputed { question_id; _ } -> question_id

let event name rest = `Assoc (("event", `String name) :: rest)

let grading_to_json = function
  | Grade_requested { ask_id; question_id; request_id; digest } ->
    event "grade_requested" [ "ask_id", `String ask_id; "question_id", `String question_id;
                              "request_id", `String request_id; "digest", `String digest ]
  | Judged { ask_id; question_id; judgment; rationale; request_id } ->
    event "judged" [ "ask_id", `String ask_id; "question_id", `String question_id;
                     "judgment", Judgment.to_json judgment; "rationale", `String rationale;
                     "request_id", `String request_id ]
  | Grade_failed { ask_id; question_id; request_id; kind; detail } ->
    let detail = match detail with Some detail -> `String detail | None -> `Null in
    event "grade_failed" [ "ask_id", `String ask_id; "question_id", `String question_id;
                           "request_id", `String request_id; "kind", `String (Grade_failure.to_string kind);
                           "detail", detail ]
  | Disputed { ask_id; question_id; note; action_request_id } ->
    event "disputed" [ "ask_id", `String ask_id; "question_id", `String question_id; "note", `String note;
                       "action_request_id", `String action_request_id ]

let to_json = function
  | Session_opened { session_id; action_request_id; questions; grants; language; opened_at } ->
    event "session_opened" [ "session_id", `String session_id; "action_request_id", `String action_request_id;
                             "questions", `Int questions; "grants", `List (List.map Grant.to_json grants);
                             "language", `String language; "opened_at", `Float opened_at ]
  | Material_read { session_id; request_id; digest } ->
    event "material_read" [ "session_id", `String session_id; "request_id", `String request_id;
                            "digest", `String digest ]
  | Exact_requested { session_id; request_id; output; digest } ->
    event "exact_requested" [ "session_id", `String session_id; "request_id", `String request_id;
                              "output", `String (Exact_output.to_string output); "digest", `String digest ]
  | Author_context_recorded { session_id; request_id; history_scope } ->
    event "author_context_recorded" [ "session_id", `String session_id; "request_id", `String request_id;
                                      "history_scope", `String (History_scope.to_string history_scope) ]
  | Posed { session_id; ask_id; question_id; item_id; topic; question; key; sources } ->
    event "posed" [ "session_id", `String session_id; "ask_id", `String ask_id; "question_id", `String question_id;
                    "item_id", `String item_id; "topic", `String topic; "question", `Assoc question;
                    "key", Key.to_json key; "sources", `List (List.map Source.to_json sources) ]
  | Draft_rejected { session_id; request_id; index; reason } ->
    event "draft_rejected" [ "session_id", `String session_id; "request_id", `String request_id;
                             "index", `Int index; "reason", `String reason ]
  | Session_failed { session_id; reason } ->
    event "session_failed" [ "session_id", `String session_id; "reason", Failure.to_json reason ]
  | Answer_received { ask_id; answers; responder; answered_at } ->
    event "answer_received" [ "ask_id", `String ask_id; "answers", `List (List.map Answer.to_json answers);
                              "responder", `Assoc responder; "answered_at", `Float answered_at ]
  | Grading grading -> grading_to_json grading

let equal left right = Yojson.Safe.equal (to_json left) (to_json right)

let an_object value label =
  match value with
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " must be an object")

let an_array value label =
  match value with
  | `List items -> Ok items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> refuse (label ^ " must be an array")

let session_opened fields =
  let get = Field.get fields in
  let* grants = match get "grants" with
    | `List (_ :: _ as grants) -> all Grant.of_json grants
    | `List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
      refuse "session_opened.grants must be a non-empty array" in
  let* () = match Json.repeated (List.map (fun (grant : Grant.t) -> grant.source_id) grants) with
    | Some _ -> refuse "session_opened.grants names a source twice"
    | None -> Ok () in
  let* session_id = Field.text (get "session_id") "session_id" in
  let* action_request_id = Field.text (get "action_request_id") "action_request_id" in
  let* questions = Field.count (get "questions") "questions" in
  let* language = Field.text (get "language") "language" in
  let* opened_at = Field.number (get "opened_at") "opened_at" in
  Ok (Session_opened { session_id; action_request_id; questions; grants; language; opened_at })

let exact_requested fields =
  let get = Field.get fields in
  let* session_id = Field.text (get "session_id") "session_id" in
  let* request_id = Field.text (get "request_id") "request_id" in
  let* name = Field.text (get "output") "output" in
  let* output = match Exact_output.of_string name with
    | Some output -> Ok output
    | None -> refuse (Printf.sprintf "output %s is not an exact output of this package" (Json.repr_string name)) in
  let* digest = Field.text (get "digest") "digest" in
  Ok (Exact_requested { session_id; request_id; output; digest })

let author_context_recorded fields =
  let get = Field.get fields in
  let* history_scope = match get "history_scope" with
    | `String name -> Ok (History_scope.of_string name)
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Ok None in
  let* history_scope = match history_scope with
    | Some scope -> Ok scope
    | None -> refuse "author history_scope must be all or open_debt_only" in
  let* session_id = Field.text (get "session_id") "session_id" in
  let* request_id = Field.text (get "request_id") "request_id" in
  Ok (Author_context_recorded { session_id; request_id; history_scope })

let posed fields =
  let get = Field.get fields in
  let* question = an_object (get "question") "posed.question" in
  let* sources = an_array (get "sources") "posed.sources" in
  let* session_id = Field.text (get "session_id") "session_id" in
  let* ask_id = Field.text (get "ask_id") "ask_id" in
  let* question_id = Field.text (get "question_id") "question_id" in
  let* item_id = Field.text (get "item_id") "item_id" in
  let* topic = Field.text (get "topic") "topic" in
  let* key = Key.of_json (get "key") in
  let* sources = all Source.of_json sources in
  Ok (Posed { session_id; ask_id; question_id; item_id; topic; question; key; sources })

let answer_received fields =
  let get = Field.get fields in
  let* answers = an_array (get "answers") "answer_received.answers" in
  let* responder = an_object (get "responder") "answer_received.responder" in
  let* ask_id = Field.text (get "ask_id") "ask_id" in
  let* answers = all Answer.of_json answers in
  let* answered_at = Field.number (get "answered_at") "answered_at" in
  Ok (Answer_received { ask_id; answers; responder; answered_at })

let grade_failed fields =
  let get = Field.get fields in
  let* name = Field.text (get "kind") "grade_failed.kind" in
  let* kind = match Grade_failure.of_string name with
    | Some kind -> Ok kind
    | None -> refuse (Printf.sprintf "grade_failed.kind %s is not a final grade failure" (Json.repr_string name)) in
  let* detail = match get "detail" with
    | `Null -> Ok None
    | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as detail ->
      let* detail = Field.text detail "grade_failed.detail" in
      Ok (Some detail) in
  let* ask_id = Field.text (get "ask_id") "ask_id" in
  let* question_id = Field.text (get "question_id") "question_id" in
  let* request_id = Field.text (get "request_id") "request_id" in
  Ok (Grading (Grade_failed { ask_id; question_id; request_id; kind; detail }))

let of_json value : (t, Addon_records.Errors.log_error) result =
  let* named = match value with
    | `Assoc fields -> Ok (Field.get fields "event")
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse "an event must be an object" in
  let name = match named with
    | `String name -> Some name
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> None in
  let read label keys decode = let* fields = Field.exact value ("event" :: keys) label in decode fields in
  match name with
  | Some "session_opened" ->
    read "session_opened" [ "session_id"; "action_request_id"; "questions"; "grants"; "language"; "opened_at" ]
      session_opened
  | Some "material_read" ->
    read "material_read" [ "session_id"; "request_id"; "digest" ] (fun fields ->
      let get = Field.get fields in
      let* session_id = Field.text (get "session_id") "session_id" in
      let* request_id = Field.text (get "request_id") "request_id" in
      let* digest = Field.text (get "digest") "digest" in
      Ok (Material_read { session_id; request_id; digest }))
  | Some "exact_requested" -> read "exact_requested" [ "session_id"; "request_id"; "output"; "digest" ] exact_requested
  | Some "author_context_recorded" ->
    read "author_context_recorded" [ "session_id"; "request_id"; "history_scope" ] author_context_recorded
  | Some "posed" ->
    read "posed" [ "session_id"; "ask_id"; "question_id"; "item_id"; "topic"; "question"; "key"; "sources" ] posed
  | Some "draft_rejected" ->
    read "draft_rejected" [ "session_id"; "request_id"; "index"; "reason" ] (fun fields ->
      let get = Field.get fields in
      let* session_id = Field.text (get "session_id") "session_id" in
      let* request_id = Field.text (get "request_id") "request_id" in
      let* index = Field.index (get "index") "index" in
      let* reason = Field.text (get "reason") "reason" in
      Ok (Draft_rejected { session_id; request_id; index; reason }))
  | Some "session_failed" ->
    read "session_failed" [ "session_id"; "reason" ] (fun fields ->
      let* session_id = Field.text (Field.get fields "session_id") "session_id" in
      let* reason = Failure.of_json (Field.get fields "reason") in
      Ok (Session_failed { session_id; reason }))
  | Some "answer_received" -> read "answer_received" [ "ask_id"; "answers"; "responder"; "answered_at" ] answer_received
  | Some "grade_requested" ->
    read "grade_requested" [ "ask_id"; "question_id"; "request_id"; "digest" ] (fun fields ->
      let get = Field.get fields in
      let* ask_id = Field.text (get "ask_id") "ask_id" in
      let* question_id = Field.text (get "question_id") "question_id" in
      let* request_id = Field.text (get "request_id") "request_id" in
      let* digest = Field.text (get "digest") "digest" in
      Ok (Grading (Grade_requested { ask_id; question_id; request_id; digest })))
  | Some "judged" ->
    read "judged" [ "ask_id"; "question_id"; "judgment"; "rationale"; "request_id" ] (fun fields ->
      let get = Field.get fields in
      let* ask_id = Field.text (get "ask_id") "ask_id" in
      let* question_id = Field.text (get "question_id") "question_id" in
      let* judgment = Judgment.of_json (get "judgment") in
      let* rationale = Field.text (get "rationale") "rationale" in
      let* request_id = Field.text (get "request_id") "request_id" in
      Ok (Grading (Judged { ask_id; question_id; judgment; rationale; request_id })))
  | Some "grade_failed" -> read "grade_failed" [ "ask_id"; "question_id"; "request_id"; "kind"; "detail" ] grade_failed
  | Some "disputed" ->
    read "disputed" [ "ask_id"; "question_id"; "note"; "action_request_id" ] (fun fields ->
      let get = Field.get fields in
      let* ask_id = Field.text (get "ask_id") "ask_id" in
      let* question_id = Field.text (get "question_id") "question_id" in
      let* note = Field.text (get "note") "note" in
      let* action_request_id = Field.text (get "action_request_id") "action_request_id" in
      Ok (Grading (Disputed { ask_id; question_id; note; action_request_id })))
  | Some _ | None -> refuse (Printf.sprintf "event %s is not an event of this package" (Json.repr named))
