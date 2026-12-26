module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Json = Addon_records.Json
module Material = Addon_records.Material
module Pin = Addon_records.Pin
module Source = Addon_records.Source
module Laws = Quiz_question_laws
open Operator_quiz_parts

type mode = Single | Multi | Text
type choice = { choice_id : string; label : string }
type cited = { kind : string; source_id : string; pin : string; quote : string }

type t = {
  topic : string;
  header : string;
  prompt : string;
  explanation : string;
  mode : mode;
  choices : choice list;
  key : string list;
  rubric : string list;
  sources : cited list;
  reask_of : string option;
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

let cited_of value =
  let* fields = an_object "a source" value in
  let* kind = text fields "kind" in
  let* source_id = text fields "source_id" in
  let* pin = text fields "pin" in
  let* quote = text fields "quote" in
  Ok { kind; source_id; pin; quote }

let of_json value =
  let* fields = an_object "a question" value in
  let* topic = text fields "topic" in
  let* header = text fields "header" in
  let* prompt = text fields "prompt" in
  let* explanation = text fields "explanation" in
  let* mode = Result.bind (member fields "mode") mode_of in
  let* choices = Result.bind (member fields "choices") (a_list "choices") in
  let* choices = Masc_result_list.map choice_of choices in
  let* key = texts fields "key" in
  let* rubric = texts fields "rubric" in
  let* sources = Result.bind (member fields "sources") (a_list "sources") in
  let* sources = Masc_result_list.map cited_of sources in
  let* reask_of = texts fields "reask_of" in
  let* reask_of = match reask_of with
    | [] -> Ok None
    | [ item_id ] -> Ok (Some item_id)
    | _ :: _ :: _ -> Error "reask_of names more than one item" in
  Ok { topic; header; prompt; explanation; mode; choices; key; rubric; sources; reask_of }

(* -- The check: proofs/quiz_questions/QuizQuestionLaws.v. -- *)

type checked = { sources : Source.t list; reask : string option }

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
  | Laws.Asks_again_what_is_not_there item_id ->
    Printf.sprintf "reask_of names %s, which is not an item that can be asked again" item_id
  | Laws.Blank_quote cited -> Printf.sprintf "the quote cited from %s is only whitespace" cited.pin
  | Laws.Not_in_the_record cited -> Printf.sprintf "the quote is not in %s" cited.pin
  | Laws.Never_read cited -> Printf.sprintf "%s is not a record this session read" cited.pin

let same_cite (cited : cited) (source : Source.t) =
  String.equal (Pin.Kind.to_string (Source.kind source)) cited.kind
  && String.equal source.source_id cited.source_id
  && String.equal (Pin.to_text source.pin) cited.pin
  && String.equal source.quote cited.quote

let check draft ~material ~known =
  let choices = List.map (fun choice -> choice.choice_id) draft.choices in
  let words =
    [ draft.topic; draft.header; draft.prompt ] @ choices @ List.map (fun choice -> choice.label) draft.choices in
  let way_to_answer = match draft.mode with
    | Single -> Laws.One_choice
    | Multi -> Laws.Some_choices
    | Text -> Laws.In_words in
  let quotes_nothing (cited : cited) = Json.is_blank cited.quote in
  let record_of (cited : cited) =
    Material.cited_record ~kind:cited.kind ~source_id:cited.source_id ~pin:cited.pin material in
  let holds record (cited : cited) = Material.holds_quote record cited.quote in
  let taken_from (record : Material.t) (cited : cited) =
    { Source.source_id = record.source_id; pin = record.pin; quote = cited.quote; sha256 = record.sha256 } in
  let sources_of item_id = Option.map (fun (item : Grading.item) -> item.sources) (known item_id) in
  match Laws.check String.equal Json.is_blank quotes_nothing record_of holds taken_from same_cite sources_of
          { Laws.words; way_to_answer; choices; key = draft.key; points = draft.rubric; quotes = draft.sources;
            asks_again = draft.reask_of } with
  | Laws.Fit _ when Json.is_blank draft.explanation -> Error "the explanation is blank"
  | Laws.Fit [] -> Error "a question must cite at least one source"
  | Laws.Fit sources -> Ok { sources; reask = draft.reask_of }
  | Laws.Unfit fault -> Error (why_unfit fault)

(* -- Posing. -- *)

let item_id ~session_id ~index =
  let hex = Digestif.SHA256.(to_hex (digest_string (Printf.sprintf "%s/%d" session_id index))) in
  "i-" ^ String.sub hex 0 16

let choices_only = `Assoc [ "kind", `String "choices_only" ]
let written = `Assoc [ "kind", `String "allowed"; "hint", `Null ]

let choice_json choice =
  `Assoc [ "choice_id", `String choice.choice_id; "label", `String choice.label; "description", `Null ]

let posed draft ~session_id ~ask_id ~question_id ~item_id sources : Event.Posed.t =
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
  { session_id; ask_id; question_id; item_id; topic = draft.topic; question; key; sources;
    explanation = Some draft.explanation }
