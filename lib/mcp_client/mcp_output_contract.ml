type t = {
  schema : Yojson.Safe.t option;
  app_resource : string option;
}

let empty = { schema = None; app_resource = None }
let ( let* ) = Option.bind

let unique key fields =
  match String_assoc.find key fields with
  | Missing -> Some None
  | One value -> Some (Some value)
  | Duplicate -> None

let object_field key fields =
  let* value = unique key fields in
  match value with
  | None -> Some []
  | Some (`Assoc obj) -> Some obj
  | Some _ -> None

let visible = function
  | None -> true
  | Some (`List values) ->
      List.mem (`String "model") values
      && List.for_all (function `String ("app" | "model") -> true | _ -> false) values
  | Some _ -> false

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
      if not (visible visibility) then None
      else
        let app_resource = match nested, flat with
          | Some left, Some right when left <> right -> None
          | Some _, _ -> resource nested
          | None, value -> resource value in
        (match schema with
         | Some (`Assoc _ as value) when Mcp_client_schema.unambiguous value ->
           Some { schema; app_resource }
         | Some (`Bool _) | None -> Some { schema; app_resource }
         | Some _ -> None)
  | _ -> None

let fields {schema; app_resource} =
  let output = match schema with None -> [] | Some value -> ["outputSchema", value] in
  match app_resource with
  | None -> output
  | Some uri -> ("_meta", `Assoc ["ui", `Assoc ["resourceUri", `String uri]]) :: output
