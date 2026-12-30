module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Note = Operator_quiz_note
module Session = Operator_quiz_session
module Json = Addon_records.Json
module Material = Addon_records.Material
module Pin = Addon_records.Pin
module Source = Addon_records.Source
open Operator_quiz_parts

type prompts = { notes : string; author : string; grade : string }

open Result.Syntax
let refusef format = Printf.ksprintf (fun text -> Error (`Log_error text)) format

let sha256_hex text = Digestif.SHA256.(to_hex (digest_string text))
let session_id_of action_request_id = "s-" ^ String.sub (sha256_hex action_request_id) 0 16

(* json.dumps(payload, ensure_ascii=False, sort_keys=True): the default
   separators, and NaN allowed as Python allows it there. *)
let message_text payload =
  match Json.dumps ~sort_keys:true ~separators:Json.Spaced ~allow_nan:true payload with
  | Ok text -> Ok text
  | Error problem -> refusef "a request that cannot be written: %s" (Json.describe problem)

let exact_body ~request_id ~output ~system text =
  `Assoc [ "kind", `String "exact_output"; "request_id", `String request_id;
           "output", `String (Exact_output.to_string output); "system", `String system;
           "messages", `List [ `Assoc [ "role", `String "user"; "text", `String text ] ] ]

let verdict_json verdict = `String (Grading.verdict_name verdict)

let item_json (item : Grading.item) =
  `Assoc [ "item_id", `String item.item_id; "topic", `String item.topic;
           "latest", (match Grading.latest item with Some verdict -> verdict_json verdict | None -> `Null);
           "correct_streak", `Int (Grading.correct_streak item);
           "attempts", `List (List.map (fun (attempt : Grading.attempt) ->
               `Assoc [ "answered_at", `Float attempt.answered_at; "verdict", verdict_json attempt.verdict ])
               item.attempts);
           "sources", `List (List.map Source.to_json item.sources) ]

let author_request_id (session : Session.t) =
  Printf.sprintf "%s-%s-%d" session.session_id (Exact_output.to_string Exact_output.Author)
    (List.length session.requests)

type author_request = { phase : Author_phase.t; body : Yojson.Safe.t }

let author_body ~prompt ~phase (session : Session.t) ~scope input =
  let* mode = match session.study with
    | Some { mode = (Study.Read _ as mode); _ } -> Ok (Study.name mode)
    | Some { mode = Study.Review _; _ } | None ->
      refusef "session %s has no authoring plan" session.session_id in
  let payload =
    `Assoc ([ "language", `String session.language; "questions", `Int session.questions;
              "mode", `String mode; "as_of", `Float session.opened_at;
              "history_scope", `String (History_scope.to_string scope);
              "phase", `String (Author_phase.to_string phase) ] @ input) in
  let* text = message_text payload in
  Ok { phase; body = exact_body ~request_id:(author_request_id session) ~output:Exact_output.Author ~system:prompt text }

let notes_body ~prompt session ~history ~scope records =
  let history = Quiz_course_laws.told Grading.open_debt scope history in
  author_body ~prompt ~phase:Author_phase.Prepare_notes session ~scope
    [ "material", `List (List.map Material.to_json records);
      "items", `List (List.map item_json history) ]

let questions_body ~prompt session ~scope notes =
  author_body ~prompt ~phase:Author_phase.Write_questions session ~scope
    [ "notes", `List (List.map Note.to_json notes) ]

type input =
  | Records of { material : Material.t list; items : (string * Source.t list) list }
  | Notes of Note.t list

type author_payload = { history_scope : History_scope.t; input : input }

let unkept = refusef "a kept author request does not carry its payload: %s"

let author_payload ~phase body =
  let* phase = match phase with
    | Some phase -> Ok phase
    | None -> unkept "no recorded author phase. Start a new round to prepare study notes" in
  let message = match body with
    | `Assoc fields ->
      (match List.assoc_opt "messages" fields with
       | Some (`List [`Assoc first]) when List.assoc_opt "role" first = Some (`String "user") ->
         List.assoc_opt "text" first
       | Some (`List _)
       | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None -> None)
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> None in
  let* text = match message with
    | Some (`String text) -> Ok text
    | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None -> unkept "no user text" in
  let* payload = match Json.of_string text with
    | Ok (`Assoc fields) -> Ok fields
    | Ok (`Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _) -> unkept "not an object"
    | Error problem -> unkept problem in
  let* history_scope = match List.assoc_opt "history_scope" payload with
    | Some (`String name) ->
      (match History_scope.of_string name with Some scope -> Ok scope | None -> unkept "an unknown history scope")
    | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None -> unkept "no history scope" in
  let list fields key read = match List.assoc_opt key fields with
    | Some (`List values) -> Masc_result_list.map read values
    | Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _) | None -> unkept ("no " ^ key) in
  let item = function
    | `Assoc fields ->
      let* id = Addon_records.Field.text (Addon_records.Field.get fields "item_id") "item_id" in
      let* sources = list fields "sources" Source.of_json in
      Ok (id, sources)
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> unkept "not an item" in
  let exact keys = Addon_records.Field.exact (`Assoc payload)
      ("phase" :: "language" :: "questions" :: "mode" :: "as_of" :: "history_scope" :: keys) "author input" in
  let* () = match List.assoc_opt "phase" payload with
    | Some (`String name) when Author_phase.of_string name = Some phase -> Ok ()
    | Some _ | None -> unkept "the author phase does not match the request" in
  let* input = match phase with
    | Author_phase.Prepare_notes ->
      let* fields = exact [ "material"; "items" ] in
      let* material = list fields "material" Material.of_json in
      let* items = list fields "items" item in
      Ok (Records { material; items })
    | Author_phase.Write_questions ->
      let* fields = exact [ "notes" ] in
      let* notes = list fields "notes" Note.of_json in
      (match notes with
       | [] -> unkept "no checked notes"
       | _ :: _ -> Ok (Notes notes)) in
  Ok { history_scope; input }

type dispute = { note : string; prior : Grading.verdict; records : Material.t list }

let same_record (record : Material.t) (source : Source.t) =
  Pin.Kind.to_string (Material.kind record) = Pin.Kind.to_string (Source.kind source)
  && String.equal record.source_id source.source_id
  && String.equal (Pin.to_text record.pin) (Pin.to_text source.pin)

let record_text (record : Material.t) =
  `Assoc [ "kind", `String (Pin.Kind.to_string (Material.kind record)); "source_id", `String record.source_id;
           "pin", `String (Pin.to_text record.pin); "sha256", `String record.sha256; "title", `String record.title;
           "text", `String record.text ]

(* {choice_id: label} of the question as asked. A later choice of the same
   id wins, as in the Python dict, so the list is kept newest first. *)
let labels (posed : Event.Posed.t) choices =
  let read labels = function
    | `Assoc fields ->
      (match List.assoc_opt "choice_id" fields, List.assoc_opt "label" fields with
       | Some (`String choice_id), Some label -> Ok ((choice_id, label) :: labels)
       | Some (`String _), None
       | (Some (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null) | None), _ ->
         refusef "a choice of %s/%s has no choice_id and label" posed.ask_id posed.question_id)
    | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
      refusef "a choice of %s/%s is not an object" posed.ask_id posed.question_id in
  match choices with
  | `List items -> List.fold_left (fun labels item -> Result.bind labels (fun labels -> read labels item)) (Ok []) items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    refusef "the choices of %s/%s are not an array" posed.ask_id posed.question_id

let expected (posed : Event.Posed.t) choices =
  match posed.key with
  | Key.Choices choice_ids ->
    let* labels = labels posed choices in
    let* named = Masc_result_list.map (fun choice_id -> match List.assoc_opt choice_id labels with
        | Some label -> Ok label
        | None -> refusef "the key of %s/%s names %s, which is not a choice" posed.ask_id posed.question_id choice_id)
        choice_ids in
    Ok (`Assoc [ "kind", `String "choices"; "labels", `List named ])
  | Key.Rubric points -> Ok (`Assoc [ "kind", `String "rubric"; "points", `List (List.map (fun p -> `String p) points) ])

let grade_request_id (session : Session.t) (posed : Event.Posed.t) =
  let asked = List.length (List.filter (function
    | Event.Grade_requested _ -> true
    | Event.Judged _ | Event.Grade_failed _ | Event.Disputed _ -> false) (Session.grading_of session posed.question_id)) in
  Printf.sprintf "%s-%s-%s-%d" posed.ask_id (Exact_output.to_string Exact_output.Grade) posed.question_id asked

let grade_body ~prompt (session : Session.t) (posed : Event.Posed.t) response ~dispute =
  let field key = match List.assoc_opt key posed.question with
    | Some value -> Ok value
    | None -> refusef "the posed question %s/%s has no %s" posed.ask_id posed.question_id key in
  let* header = field "header" in
  let* question_prompt = field "prompt" in
  let* mode = field "mode" in
  let* choices = field "choices" in
  let* expected = expected posed choices in
  let judgments = List.map (fun (judged : Event.Judged.t) ->
      `Assoc [ "judgment", Judgment.to_json judged.judgment; "rationale", `String judged.rationale ])
      (Session.judgments_of session posed.question_id) in
  let dispute = match dispute with
    | None -> `Null
    | Some { note; prior; records } ->
      let missing = List.filter (fun source ->
          not (List.exists (fun record -> same_record record source) records)) posed.sources in
      let missing_records = match missing with
        | [] -> []
        | _ :: _ -> [ "missing_records", `List (List.map Source.to_json missing) ] in
      `Assoc ([ "note", `String note; "prior_verdict", verdict_json prior;
                "records", `List (List.map record_text records) ] @ missing_records) in
  let payload =
    `Assoc [ "language", `String session.language;
             "question", `Assoc [ "header", header; "prompt", question_prompt; "mode", mode; "choices", choices ];
             "expected", expected; "sources", `List (List.map Source.to_json posed.sources);
             "answer", Response.to_json response; "judgments", `List judgments; "dispute", dispute ] in
  let* text = message_text payload in
  Ok (exact_body ~request_id:(grade_request_id session posed) ~output:Exact_output.Grade ~system:prompt text)

let ask ~ask_id posed =
  let note (p : Event.Posed.t) =
    Option.map (fun summary ->
        { Shared_types.Study_notes.question_id = p.question_id; topic = p.topic; summary;
          quotes = List.map (fun (source : Source.t) -> source.quote) p.sources }) p.study_note in
  `Assoc ([ "kind", `String "ask"; "request_id", `String ask_id;
            "questions", `List (List.map (fun (p : Event.Posed.t) -> `Assoc p.question) posed) ]
          @ Shared_types.Study_notes.fields (List.filter_map note posed))
