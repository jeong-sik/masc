module Field = Addon_records.Field
module Json = Addon_records.Json
module Material = Addon_records.Material
module Pin = Addon_records.Pin
module Source = Addon_records.Source
module Laws = Quiz_question_laws
open Result.Syntax

type t = {
  note_id : string;
  topic : string;
  summary : string;
  sources : Source.t list;
  reask : string option;
}

type citation = { kind : string; source_id : string; pin : string; quote : string }

let citation value =
  let* fields = Field.exact value [ "kind"; "source_id"; "pin"; "quote" ] "citation" in
  let text key = Field.text (Field.get fields key) ("citation." ^ key) in
  let* kind = text "kind" in
  let* source_id = text "source_id" in
  let* pin = text "pin" in
  let* quote = text "quote" in
  Ok { kind; source_id; pin; quote }

let read ~extra ~source value =
  let* fields = Field.exact value (extra @ [ "topic"; "summary"; "sources"; "reask_of" ]) "note" in
  let get = Field.get fields in
  let* topic = Field.text (get "topic") "note.topic" in
  let* summary = Field.text (get "summary") "note.summary" in
  let* ids = Field.texts (get "reask_of") "note.reask_of" in
  let* reask = match ids with
    | [] -> Ok None
    | [ id ] -> Ok (Some id)
    | _ :: _ :: _ -> Error (`Log_error "a note cannot revisit multiple items") in
  let* sources = match get "sources" with
    | `List (_ :: _ as sources) -> Masc_result_list.map source sources
    | `List [] | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
      Error (`Log_error "a note must cite at least one source") in
  Ok (fields, topic, summary, sources, reask)

let same_cite cited (source : Source.t) =
  String.equal (Pin.Kind.to_string (Source.kind source)) cited.kind
  && String.equal source.source_id cited.source_id
  && String.equal (Pin.to_text source.pin) cited.pin
  && String.equal source.quote cited.quote

let prepare ~material ~known index value =
  let* _, topic, summary, citations, reask =
    Result.map_error (fun (`Log_error text) -> text) (read ~extra:[] ~source:citation value) in
  let* earlier = match reask with
    | None -> Ok []
    | Some id ->
      (match known id with
       | Some sources -> Ok sources
       | None -> Error ("reask_of names " ^ id ^ ", which is not an item that can be asked again")) in
  let record_of cited = Material.cited_record ~kind:cited.kind ~source_id:cited.source_id ~pin:cited.pin material in
  let holds record cited = Material.holds_quote record cited.quote in
  let taken_from (record : Material.t) cited =
    { Source.source_id = record.source_id; pin = record.pin; quote = cited.quote; sha256 = record.sha256 } in
  match Laws.sources_for (fun cited -> Json.is_blank cited.quote) record_of holds taken_from same_cite earlier citations with
  | Laws.Inl sources -> Ok { note_id = Printf.sprintf "n%d" (index + 1); topic; summary; sources; reask }
  | Laws.Inr (Blank_quote cited) -> Error ("the quote cited from " ^ cited.pin ^ " is only whitespace")
  | Laws.Inr (Not_in_the_record cited) -> Error ("the quote is not in " ^ cited.pin)
  | Laws.Inr (Never_read cited) -> Error (cited.pin ^ " is not a record this session read")
  | Laws.Inr (Choices_share_an_id | Something_is_blank | Words_with_choices | Words_without_points
             | Fewer_than_two_choices | Choices_with_points | No_key | Key_is_not_a_choice
             | Key_names_one_twice | One_choice_with_more_keys | Asks_again_what_is_not_there _) ->
    Error "invalid note evidence"

let to_json note =
  `Assoc [ "note_id", `String note.note_id; "topic", `String note.topic; "summary", `String note.summary;
           "sources", `List (List.map Source.to_json note.sources);
           "reask_of", `List (List.map (fun id -> `String id) (Option.to_list note.reask)) ]

let of_json value =
  let* fields, topic, summary, sources, reask = read ~extra:[ "note_id" ] ~source:Source.of_json value in
  let* note_id = Field.text (Field.get fields "note_id") "note.note_id" in
  Ok { note_id; topic; summary; sources; reask }
