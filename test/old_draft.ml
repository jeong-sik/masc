[@@@warning "-a"]
module Operator_quiz_event = Operator_quiz.Event
module Operator_quiz_parts = Operator_quiz.Parts
module Operator_quiz_grading = Operator_quiz.Grading
module Event = Operator_quiz_event
module Grading = Operator_quiz_grading
module Json = Addon_records.Json
module Material = Addon_records.Material
module Pin = Addon_records.Pin
module Source = Addon_records.Source
open Operator_quiz_parts

type mode = Single | Multi | Text
type choice = { choice_id : string; label : string }
type cited = { kind : string; source_id : string; pin : string; quote : string }

type t = {
  topic : string;
  header : string;
  prompt : string;
  mode : mode;
  choices : choice list;
  key : string list;
  rubric : string list;
  sources : cited list;
  reask_of : string option;
}

let ( let* ) = Result.bind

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

let of_json (value : Yojson.Safe.t) =
  let* fields = an_object "a question" value in
  let* topic = text fields "topic" in
  let* header = text fields "header" in
  let* prompt = text fields "prompt" in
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
  Ok { topic; header; prompt; mode; choices; key; rubric; sources; reask_of }

(* -- The check, in the 0.6.x Python worker's order. -- *)

type checked = { sources : Source.t list; reask : string option }

let refusef format = Printf.ksprintf (fun text -> Error text) format

let check_mode draft ids =
  let blank = Json.is_blank in
  match draft.mode with
  | Text ->
    (* Answered in words: no choices to show, and the points a correct
       answer must state in place of a key (§6.2). *)
    if draft.choices <> [] || draft.key <> [] then Error "a text question has no choices and no key"
    else if draft.rubric = [] || List.exists blank draft.rubric then
      Error "a text question names the points its answer must state"
    else Ok ()
  | Single | Multi ->
    let single = match draft.mode with Single -> true | Multi | Text -> false in
    if List.length draft.choices < 2 then Error "a choice question offers at least two choices"
    else if draft.rubric <> [] then Error "a choice question has a key, not a rubric"
    else if draft.key = [] then Error "a choice question names its key"
    else if not (List.for_all (fun choice_id -> List.mem choice_id ids) draft.key) then
      Error "a key choice id is not one of its choices"
    else if Option.is_some (Json.repeated draft.key) then Error "the key names a choice twice"
    else if single && List.length draft.key <> 1 then Error "a single question has exactly one key"
    else Ok ()

let same_cite (cited : cited) (source : Source.t) =
  String.equal (Pin.Kind.to_string (Source.kind source)) cited.kind
  && String.equal source.source_id cited.source_id
  && String.equal (Pin.to_text source.pin) cited.pin
  && String.equal source.quote cited.quote

let source_of ~material ~earlier (cited : cited) =
  if Json.is_blank cited.quote then refusef "the quote cited from %s is only whitespace" cited.pin
  else
    match Material.cited_record ~kind:cited.kind ~source_id:cited.source_id ~pin:cited.pin material with
    | Some (record : Material.t) ->
      if Material.holds_quote record cited.quote then
        Ok { Source.source_id = record.source_id; pin = record.pin; quote = cited.quote; sha256 = record.sha256 }
      else refusef "the quote is not in %s" cited.pin
    | None ->
      (match List.find_opt (same_cite cited) earlier with
       | Some prior -> Ok prior
       | None -> refusef "%s is not a record this session read" cited.pin)

let check draft ~material ~known =
  let ids = List.map (fun choice -> choice.choice_id) draft.choices in
  let words = [ draft.topic; draft.header; draft.prompt ] @ ids @ List.map (fun choice -> choice.label) draft.choices in
  if Option.is_some (Json.repeated ids) then Error "two choices share an id"
  else if List.exists Json.is_blank words then Error "a blank topic, header, prompt, choice id or choice label"
  else
    let* () = check_mode draft ids in
    let* earlier = match draft.reask_of with
      | None -> Ok []
      | Some item_id ->
        (match known item_id with
         | Some (item : Grading.item) -> Ok item.sources
         | None -> refusef "reask_of names %s, which is not an item" item_id) in
    let* sources = Masc_result_list.map (source_of ~material ~earlier) draft.sources in
    Ok { sources; reask = draft.reask_of }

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
  { session_id; ask_id; question_id; item_id; topic = draft.topic; question; key; sources }
