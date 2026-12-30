module Field = Addon_records.Field
module Json = Addon_records.Json
open Operator_quiz_parts
open Operator_quiz_event

open Result.Syntax
let refuse text = Error (`Log_error text)

let rec each check = function
  | [] -> Ok ()
  | value :: rest -> let* () = check value in each check rest

(* Python's json.loads keeps the last of two equal keys, so a kept object
   holding one would read as another value than the line wrote, and could
   not be written back. Refused at every depth. *)
let rec distinct_keys label value =
  match value with
  | `Assoc fields ->
    (match Json.repeated (List.map fst fields) with
     | Some key -> refuse (label ^ " names " ^ key ^ " twice")
     | None -> each (distinct_keys label) (List.map snd fields))
  | `List values -> each (distinct_keys label) values
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Ok ()

let kept_object value label =
  match value with
  | `Assoc fields -> let* () = distinct_keys label value in Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " must be an object")

let an_array value label =
  match value with
  | `List items -> Ok items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> refuse (label ^ " must be an array")

let session_opened fields =
  let get = Field.get fields in
  let* grants = match get "grants" with
    | `List (_ :: _ as grants) -> Masc_result_list.map Grant.of_json grants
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
  Ok { Session_opened.session_id; action_request_id; questions; grants; language; opened_at }

let exact_requested fields =
  let get = Field.get fields in
  let* session_id = Field.text (get "session_id") "session_id" in
  let* request_id = Field.text (get "request_id") "request_id" in
  let* name = Field.text (get "output") "output" in
  let* output = match Exact_output.of_string name with
    | Some output -> Ok output
    | None -> refuse (Printf.sprintf "output %s is not an exact output of this package" (Json.repr_string name)) in
  let* digest = Field.text (get "digest") "digest" in
  let* phase = match List.assoc_opt "phase" fields, output with
    | None, _ -> Ok None
    | Some (`String name), Exact_output.Author ->
      (match Author_phase.of_string name with
       | Some phase -> Ok (Some phase)
       | None -> refuse "unknown author phase")
    | Some _, (Exact_output.Author | Grade) -> refuse "invalid phase for this output" in
  Ok (Exact_requested { session_id; request_id; output; digest; phase })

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
  let* question = kept_object (get "question") "posed.question" in
  let* sources = an_array (get "sources") "posed.sources" in
  let* session_id = Field.text (get "session_id") "session_id" in
  let* ask_id = Field.text (get "ask_id") "ask_id" in
  let* question_id = Field.text (get "question_id") "question_id" in
  let* item_id = Field.text (get "item_id") "item_id" in
  let* topic = Field.text (get "topic") "topic" in
  let* key = Key.of_json (get "key") in
  let optional key = match List.assoc_opt key fields with
    | None -> Ok None
    | Some value -> Result.map Option.some (Field.text value ("posed." ^ key)) in
  let* explanation = optional "explanation" in
  let* study_note = optional "study_note" in
  let* sources = Masc_result_list.map Source.of_json sources in
  if Option.is_some study_note && sources = [] then refuse "a study note requires evidence"
  else Ok (Posed { session_id; ask_id; question_id; item_id; topic; study_note; question; key; explanation; sources })

let answer_received fields =
  let get = Field.get fields in
  let* answers = an_array (get "answers") "answer_received.answers" in
  let* responder = kept_object (get "responder") "answer_received.responder" in
  let* ask_id = Field.text (get "ask_id") "ask_id" in
  let* answers = Masc_result_list.map Answer.of_json answers in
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
  let optional keys = match value with
    | `Assoc fields -> List.filter (fun key -> List.mem_assoc key fields) keys
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> [] in
  let opening = [ "session_id"; "action_request_id"; "questions"; "grants"; "language"; "opened_at" ] in
  match name with
  | Some "session_opened" ->
    read "session_opened" opening (fun fields ->
      let* session = session_opened fields in
      Ok (Session_opened session))
  | Some "study_requested" ->
    read "study_requested" ("study" :: opening) (fun fields ->
      let* session = session_opened fields in
      let* study = Study.of_json ~grants:session.grants (Field.get fields "study") in
      Ok (Study_requested (session, study)))
  | Some "material_read" ->
    read "material_read" [ "session_id"; "request_id"; "digest" ] (fun fields ->
      let get = Field.get fields in
      let* session_id = Field.text (get "session_id") "session_id" in
      let* request_id = Field.text (get "request_id") "request_id" in
      let* digest = Field.text (get "digest") "digest" in
      Ok (Material_read { session_id; request_id; digest }))
  | Some "exact_requested" ->
    read "exact_requested" ([ "session_id"; "request_id"; "output"; "digest" ] @ optional [ "phase" ]) exact_requested
  | Some "author_context_recorded" ->
    read "author_context_recorded" [ "session_id"; "request_id"; "history_scope" ] author_context_recorded
  | Some "posed" ->
    read "posed" ([ "session_id"; "ask_id"; "question_id"; "item_id"; "topic"; "question"; "key"; "sources" ]
                  @ optional [ "explanation"; "study_note" ]) posed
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
