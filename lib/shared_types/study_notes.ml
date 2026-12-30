type t = {
  question_id : string;
  topic : string;
  summary : string;
  quotes : string list;
}

let section note =
  `Assoc [ "question_id", `String note.question_id; "topic", `String note.topic;
           "summary", `String note.summary; "quotes", `List (List.map (fun quote -> `String quote) note.quotes) ]

let fields = function
  | [] -> []
  | notes -> [ "study_notes", `List (List.map section notes) ]

open Result.Syntax

let validate ~question_ids notes =
  let blank text = String.trim text = "" in
  let incomplete n = blank n.question_id || blank n.topic || blank n.summary || n.quotes = [] || List.exists blank n.quotes in
  if notes = [] then Ok ()
  else if List.exists incomplete notes then Error "a study note requires a question, topic, summary and quotes"
  else if not (List.equal String.equal question_ids (List.map (fun n -> n.question_id) notes)) then
    Error "study_notes must cover the questions in order"
  else Ok ()

let text = function
  | `String value -> Ok value
  | _ -> Error "a study note requires text"

let rec map read acc = function
  | [] -> Ok (List.rev acc)
  | value :: rest ->
    let* item = read value in
    map read (item :: acc) rest

let of_json (value : Yojson.Safe.t) =
  match value with
  | `Assoc fields when List.sort String.compare (List.map fst fields) = [ "question_id"; "quotes"; "summary"; "topic" ] ->
    let* question_id = text (List.assoc "question_id" fields) in
    let* topic = text (List.assoc "topic" fields) in
    let* summary = text (List.assoc "summary" fields) in
    let* quotes = match List.assoc "quotes" fields with
      | `List quotes -> map text [] quotes
      | _ -> Error "study note quotes must be an array" in
    Ok { question_id; topic; summary; quotes }
  | _ -> Error "a study note takes exactly question_id, topic, summary and quotes"

let read ~question_ids (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    (match List.filter (fun (key, _) -> String.equal key "study_notes") fields with
     | [] -> Ok []
     | [ _, `List (_ :: _ as values) ] ->
       let* notes = map of_json [] values in
       let* () = validate ~question_ids notes in
       Ok notes
     | [ _ ] | _ :: _ :: _ -> Error "study_notes requires one nonempty array")
  | _ -> Error "an ask must be an object"
