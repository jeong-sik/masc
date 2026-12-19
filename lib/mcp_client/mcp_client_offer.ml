(** See mcp_client_offer.mli. *)

type features = { resources : bool; prompts : bool }

let no_features = { resources = false; prompts = false }

type resource = {
  uri : string;
  name : string;
  title : string option;
  description : string option;
  mime_type : string option;
}

type contents =
  | Text of { uri : string; mime_type : string option; text : string; annotations : Yojson.Safe.t option }
  | Blob of { uri : string; mime_type : string option; base64 : string; annotations : Yojson.Safe.t option }

type prompt_argument = { name : string; description : string option; required : bool }

type prompt = {
  name : string;
  title : string option;
  description : string option;
  arguments : prompt_argument list;
}

type role = User | Assistant
type prompt_message = { role : role; content : Yojson.Safe.t }
type prompt_result = { description : string option; messages : prompt_message list }

module Prompt_arguments = Map.Make (String)

let ( let* ) = Result.bind

(* A member named twice is not an answer to read one way or the other. *)
let member key = function
  | `Assoc fields ->
    (match List.filter_map (fun (name, value) -> if String.equal name key then Some value else None) fields with
     | [] -> Ok None
     | [ value ] -> Ok (Some value)
     | _ :: _ :: _ -> Error (Printf.sprintf "%S appears more than once" key))
  | _ -> Error "not an object"

let required_string key json =
  let* value = member key json in
  match value with
  | Some (`String text) -> Ok text
  | Some _ -> Error (Printf.sprintf "%S is not a string" key)
  | None -> Error (Printf.sprintf "%S is missing" key)

let optional_string key json =
  let* value = member key json in
  match value with
  | None | Some `Null -> Ok None
  | Some (`String text) -> Ok (Some text)
  | Some _ -> Error (Printf.sprintf "%S is not a string" key)

let features_of_result result =
  let declared kind =
    match member "capabilities" result with
    | Ok (Some caps) -> (match member kind caps with Ok (Some (`Assoc _)) -> true | Ok _ | Error _ -> false)
    | Ok None | Error _ -> false
  in
  { resources = declared "resources"; prompts = declared "prompts" }

let resource_of_json json =
  let* uri = required_string "uri" json in
  let* name = required_string "name" json in
  let* title = optional_string "title" json in
  let* description = optional_string "description" json in
  let* mime_type = optional_string "mimeType" json in
  Ok { uri; name; title; description; mime_type }

let contents_of_json json =
  let* uri = required_string "uri" json in
  let* mime_type = optional_string "mimeType" json in
  let* text = optional_string "text" json in
  let* blob = optional_string "blob" json in
  (* Kept as sent. This library does not read an annotation; the projection
     of a document does, and a mark the service put on it (who may read it)
     has to survive the trip. *)
  let* annotations =
    let* value = member "annotations" json in
    match value with
    | None | Some `Null -> Ok None
    | Some (`Assoc _ as annotations) -> Ok (Some annotations)
    | Some _ -> Error "\"annotations\" is not an object"
  in
  match text, blob with
  | Some text, None -> Ok (Text { uri; mime_type; text; annotations })
  | None, Some base64 -> Ok (Blob { uri; mime_type; base64; annotations })
  | Some _, Some _ -> Error "a content entry has both text and blob"
  | None, None -> Error "a content entry has neither text nor blob"

let all read = function
  | `List rows ->
    List.fold_right
      (fun row acc ->
        let* acc = acc in
        let* value = read row in
        Ok (value :: acc))
      rows (Ok [])
  | _ -> Error "not a list"

let prompt_argument_of_json json =
  let* name = required_string "name" json in
  let* description = optional_string "description" json in
  let* required = member "required" json in
  match required with
  | None | Some `Null -> Ok { name; description; required = false }
  | Some (`Bool required) -> Ok { name; description; required }
  | Some _ -> Error "\"required\" is not a boolean"

let prompt_of_json json =
  let* name = required_string "name" json in
  let* title = optional_string "title" json in
  let* description = optional_string "description" json in
  let* arguments = member "arguments" json in
  let* arguments =
    match arguments with
    | None | Some `Null -> Ok []
    | Some rows -> all prompt_argument_of_json rows
  in
  Ok { name; title; description; arguments }

let prompt_message_of_json json =
  let* role = required_string "role" json in
  let* role =
    match role with
    | "user" -> Ok User
    | "assistant" -> Ok Assistant
    | other -> Error (Printf.sprintf "role %S is neither user nor assistant" other)
  in
  let* content = member "content" json in
  match content with
  | Some (`Assoc _ as content) ->
    let* _kind = required_string "type" content in
    Ok { role; content }
  | Some _ | None -> Error "a message has no content object"

let prompt_result_of_json json =
  let* description = optional_string "description" json in
  let* messages = member "messages" json in
  let* messages =
    match messages with
    | Some rows -> all prompt_message_of_json rows
    | None -> Error "\"messages\" is missing"
  in
  Ok { description; messages }
