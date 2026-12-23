open Result.Syntax

type fields = (string * Yojson.Safe.t) list

let member name fields =
  match List.assoc_opt name fields with
  | Some value -> Ok value
  | None -> Error ("missing field: " ^ name)
;;

let string name fields =
  let* value = member name fields in
  match value with
  | `String value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    Error (name ^ " must be a string")
;;

let trimmed_string name fields =
  let* value = string name fields in
  if value = "" || not (String.equal value (String.trim value))
  then Error (name ^ " must be non-empty and trimmed")
  else Ok value
;;
