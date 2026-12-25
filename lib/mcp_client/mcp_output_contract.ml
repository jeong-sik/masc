type t = {
  schema : Yojson.Safe.t option;
  app_resource : string option;
}

type refusal = App_only | Unreadable of string

let empty = { schema = None; app_resource = None }
open Result.Syntax

let unique key fields =
  match String_assoc.find key fields with
  | Missing -> Ok None
  | One value -> Ok (Some value)
  | Duplicate -> Error (Unreadable (Printf.sprintf "it gives %s more than once" key))

let object_field key fields =
  let* value = unique key fields in
  match value with
  | None -> Ok []
  | Some (`Assoc obj) -> Ok obj
  | Some _ -> Error (Unreadable (Printf.sprintf "its %s is not an object" key))

let shown_to_model = function
  | None -> Ok ()
  | Some (`List values) when not (List.mem (`String "model") values) -> Error App_only
  | Some (`List values)
    when List.for_all (function `String ("app" | "model") -> true | _ -> false) values -> Ok ()
  | Some _ -> Error (Unreadable "its visibility is not a list of model and app")

(* Keep a displayable reference, without credentials, query or fragment.
   Unrecognized URI forms do not make an otherwise usable tool disappear. *)
let resource = function
  | Some (`String uri) when String.starts_with ~prefix:"ui://" uri
      && String.length uri > 5 && uri.[5] <> '/'
      && String.for_all (function
        | 'a'..'z' | 'A'..'Z' | '0'..'9' | '.' | '-' | '_' | '~' | '/' | ':' -> true
        | _ -> false) uri
      && String.equal (Secret_patterns.redact_text uri) uri ->
      Some uri
  | None | Some _ -> None

let of_tool = function
  | `Assoc fields ->
      let* schema = unique "outputSchema" fields in
      let* meta = object_field "_meta" fields in
      let* ui = object_field "ui" meta in
      let* visibility = unique "visibility" ui in
      let* nested = unique "resourceUri" ui in
      let* flat = unique "ui/resourceUri" meta in
      let* () = shown_to_model visibility in
      let app_resource = match nested, flat with
        | Some left, Some right when left <> right -> None
        | Some _, _ -> resource nested
        | None, value -> resource value in
      (match schema with
       | Some (`Assoc _ as value) when Mcp_client_schema.unambiguous value ->
         Ok { schema; app_resource }
       | Some (`Bool _) | None -> Ok { schema; app_resource }
       | Some (`Assoc _) ->
         Error (Unreadable "its output schema repeats a key or holds a number that is not finite")
       | Some _ -> Error (Unreadable "its output schema is neither an object nor a boolean"))
  | _ -> Error (Unreadable "it is not an object")

let fields {schema; app_resource} =
  let output = match schema with None -> [] | Some value -> ["outputSchema", value] in
  match app_resource with
  | None -> output
  | Some uri -> ("_meta", `Assoc ["ui", `Assoc ["resourceUri", `String uri]]) :: output
