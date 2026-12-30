module Event = Operator_quiz_event
module Note = Operator_quiz_note
module Json = Addon_records.Json
module Laws = Quiz_question_laws
open Operator_quiz_parts

type mode = Single | Multi | Text
type choice = { choice_id : string; label : string }

type t = {
  note_id : string;
  header : string;
  prompt : string;
  explanation : string;
  mode : mode;
  choices : choice list;
  key : string list;
  rubric : string list;
}

open Result.Syntax

(* -- The author schema's shape. A missing key is named as Python's KeyError
   named it, the key in quotes. -- *)

let member fields key =
  match List.assoc_opt key fields with Some value -> Ok value | None -> Error (Json.repr_string key)

let an_object label = function
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> Error (label ^ " must be an object")

let a_list label = function
  | `List items -> Ok items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> Error (label ^ " must be an array")

let a_string label = function
  | `String text -> Ok text
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Error (label ^ " must be a string")

let text fields key = let* value = member fields key in a_string key value

let texts fields key =
  let* value = member fields key in
  let* items = a_list key value in
  Masc_result_list.map (a_string key) items

let mode_of value =
  let* name = a_string "mode" value in
  match name with
  | "single" -> Ok Single
  | "multi" -> Ok Multi
  | "text" -> Ok Text
  | other -> Error ("mode " ^ Json.repr_string other ^ " is not single, multi or text")

let choice_of value =
  let* fields = an_object "a choice" value in
  let* choice_id = text fields "choice_id" in
  let* label = text fields "label" in
  Ok { choice_id; label }

let of_json value =
  let* fields = Result.map_error (fun (`Log_error detail) -> detail)
      (Addon_records.Field.exact value
         [ "note_id"; "header"; "prompt"; "explanation"; "mode"; "choices"; "key"; "rubric" ] "question") in
  let* note_id = text fields "note_id" in
  let* header = text fields "header" in
  let* prompt = text fields "prompt" in
  let* explanation = text fields "explanation" in
  let* mode = Result.bind (member fields "mode") mode_of in
  let* choices = Result.bind (member fields "choices") (a_list "choices") in
  let* choices = Masc_result_list.map choice_of choices in
  let* key = texts fields "key" in
  let* rubric = texts fields "rubric" in
  Ok { note_id; header; prompt; explanation; mode; choices; key; rubric }

(* -- The check: proofs/quiz_questions/QuizQuestionLaws.v. -- *)

let why_unfit = function
  | Laws.Choices_share_an_id -> "two choices share an id"
  | Laws.Something_is_blank -> "a blank topic, header, prompt, choice id or choice label"
  | Laws.Words_with_choices -> "a text question has no choices and no key"
  | Laws.Words_without_points -> "a text question names the points its answer must state"
  | Laws.Fewer_than_two_choices -> "a choice question offers at least two choices"
  | Laws.Choices_with_points -> "a choice question has a key, not a rubric"
  | Laws.No_key -> "a choice question names its key"
  | Laws.Key_is_not_a_choice -> "a key choice id is not one of its choices"
  | Laws.Key_names_one_twice -> "the key names a choice twice"
  | Laws.One_choice_with_more_keys -> "a single question has exactly one key"
  | Laws.Asks_again_what_is_not_there _ | Blank_quote _ | Not_in_the_record _ | Never_read _ ->
    "the question has no eligible note"

let check draft ~notes ~eligible =
  let* note = match List.find_opt (fun (note : Note.t) -> String.equal draft.note_id note.note_id) notes with
    | None -> Error "the question names no note in this request"
    | Some note when Option.fold ~none:false ~some:(fun id -> not (eligible id)) note.reask ->
      Error "the note's review item is no longer eligible"
    | Some note -> Ok note in
  let choices = List.map (fun choice -> choice.choice_id) draft.choices in
  let words =
    [ note.topic; draft.header; draft.prompt ] @ choices @ List.map (fun choice -> choice.label) draft.choices in
  let way_to_answer = match draft.mode with
    | Single -> Laws.One_choice
    | Multi -> Laws.Some_choices
    | Text -> Laws.In_words in
  (* Evidence was checked with [sources_for] when the note was prepared.
     The writer only controls the wording and answer format. *)
  let question = { Laws.words; way_to_answer; choices; key = draft.key; points = draft.rubric;
                   quotes = note.sources; asks_again = note.reask } in
  if Laws.names_twice String.equal choices then Error (why_unfit Laws.Choices_share_an_id)
  else if List.exists Json.is_blank words then Error (why_unfit Laws.Something_is_blank)
  else match Laws.fault_of_the_way String.equal Json.is_blank question with
    | Some fault -> Error (why_unfit fault)
    | None when Json.is_blank draft.explanation -> Error "the explanation is blank"
    | None -> Ok note

(* -- Posing. -- *)

let item_id ~session_id ~index =
  let hex = Digestif.SHA256.(to_hex (digest_string (Printf.sprintf "%s/%d" session_id index))) in
  "i-" ^ String.sub hex 0 16

let choices_only = `Assoc [ "kind", `String "choices_only" ]
let written = `Assoc [ "kind", `String "allowed"; "hint", `Null ]

let choice_json choice =
  `Assoc [ "choice_id", `String choice.choice_id; "label", `String choice.label; "description", `Null ]

let posed draft ~session_id ~ask_id ~question_id ~item_id (note : Note.t) : Event.Posed.t =
  let common = [ "question_id", `String question_id; "header", `String draft.header; "prompt", `String draft.prompt ] in
  let question, key = match draft.mode with
    | Text ->
      (* An ask has no text mode: a question with no choices that invites
         free text is answered in words. *)
      (common @ [ "mode", `String "single"; "free_text", written; "choices", `List [] ], Key.Rubric draft.rubric)
    | Single | Multi ->
      let mode = match draft.mode with Multi -> "multi" | Single | Text -> "single" in
      ( common @ [ "mode", `String mode; "free_text", choices_only;
                   "choices", `List (List.map choice_json draft.choices) ],
        Key.Choices draft.key ) in
  { session_id; ask_id; question_id; item_id; topic = note.topic; question; key; sources = note.sources;
    study_note = Some note.summary; explanation = Some draft.explanation }
