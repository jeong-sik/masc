let fields body =
  match Yojson.Safe.from_string body with
  | `Assoc fields -> Ok fields
  | _ -> Error "JSON object body required"
  | exception Yojson.Json_error detail -> Error ("invalid json: " ^ detail)

let nonblank_field (fields : (string * Yojson.Safe.t) list) key =
  match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | Some _ | None -> Error (Printf.sprintf "%s (string) is required" key)

let decision_keeper fields =
  let open Result.Syntax in
  let* keeper = nonblank_field fields "name" in
  if String.equal keeper (String.trim keeper) then Ok keeper
  else Error "unexpected whitespace around Keeper name"

let rec unique_json_fields (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    List.length (List.sort_uniq String.compare (List.map fst fields)) = List.length fields
    && List.for_all (fun (_, value) -> unique_json_fields value) fields
  | `List values -> List.for_all unique_json_fields values
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ -> true
;;

let workspace_fields ~config body =
  let open Result.Syntax in
  let* original = fields body in
  match Workspace.validate_expected_workspace ~config (`Assoc original) with
  | Error error -> Error (Workspace.expected_workspace_error_message error)
  | Ok (`Assoc members as json) ->
    if unique_json_fields json
    then Ok (members, List.assoc_opt "expected_workspace" original)
    else Error "duplicate JSON member in request"
  | Ok _ -> Error "JSON object body required"
;;
