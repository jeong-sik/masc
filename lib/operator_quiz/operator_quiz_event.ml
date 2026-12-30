module Grant = Addon_records.Grant
module Source = Addon_records.Source
open Operator_quiz_parts

type fields = (string * Yojson.Safe.t) list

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
  type t = {
    session_id : string;
    request_id : string;
    output : Exact_output.t;
    digest : string;
    phase : Author_phase.t option;
  }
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
    study_note : string option;
    question : fields;
    key : Key.t;
    explanation : string option;
    sources : Source.t list;
  }

  let explanation_fields posed = match posed.explanation with
    | Some reason -> [ "explanation", `String reason ]
    | None -> []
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
  | Study_requested of Session_opened.t * Study.t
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
  | Study_requested _ -> "StudyRequested"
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

let opening (session : Session_opened.t) =
  [ "session_id", `String session.session_id; "action_request_id", `String session.action_request_id;
    "questions", `Int session.questions; "grants", `List (List.map Grant.to_json session.grants);
    "language", `String session.language; "opened_at", `Float session.opened_at ]

let to_json = function
  | Session_opened session -> event "session_opened" (opening session)
  | Study_requested (session, study) ->
    event "study_requested" (opening session @ [ "study", Study.to_json study ])
  | Material_read { session_id; request_id; digest } ->
    event "material_read" [ "session_id", `String session_id; "request_id", `String request_id;
                            "digest", `String digest ]
  | Exact_requested { session_id; request_id; output; digest; phase } ->
    event "exact_requested" ([ "session_id", `String session_id; "request_id", `String request_id;
                               "output", `String (Exact_output.to_string output); "digest", `String digest ]
      @ Option.fold ~none:[] ~some:(fun p -> [ "phase", `String (Author_phase.to_string p) ]) phase)
  | Author_context_recorded { session_id; request_id; history_scope } ->
    event "author_context_recorded" [ "session_id", `String session_id; "request_id", `String request_id;
                                      "history_scope", `String (History_scope.to_string history_scope) ]
  | Posed ({ session_id; ask_id; question_id; item_id; topic; question; key; sources; _ } as posed) ->
    event "posed" ([ "session_id", `String session_id; "ask_id", `String ask_id; "question_id", `String question_id;
                     "item_id", `String item_id; "topic", `String topic; "question", `Assoc question;
                     "key", Key.to_json key; "sources", `List (List.map Source.to_json sources) ]
                   @ Posed.explanation_fields posed
                   @ Option.fold ~none:[] ~some:(fun note -> [ "study_note", `String note ]) posed.study_note)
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
