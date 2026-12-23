open Result.Syntax

type fields = (string * Yojson.Safe.t) list

let members ~context (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields -> Ok fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s: expected JSON object" context)

let member ~context fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "%s: missing required field %S" context key)

let string ~context fields key =
  let* v = member ~context fields key in
  match (v : Yojson.Safe.t) with
  | `String s -> Ok s
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    Error (Printf.sprintf "%s.%s: expected JSON string" context key)

let non_blank_string ~context fields key =
  let* s = string ~context fields key in
  let* () = String_util.require_non_blank ~field:(Printf.sprintf "%s.%s" context key) s in
  Ok s

let nullable_non_blank_string ~context fields key =
  let* v = member ~context fields key in
  match (v : Yojson.Safe.t) with
  | `Null -> Ok None
  | `String s ->
    let* () = String_util.require_non_blank ~field:(Printf.sprintf "%s.%s" context key) s in
    Ok (Some s)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ ->
    Error (Printf.sprintf "%s.%s: expected JSON string or null" context key)

let int ~context fields key =
  let* v = member ~context fields key in
  match (v : Yojson.Safe.t) with
  | `Int n -> Ok n
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected JSON integer" context key)

let unix_time ~context fields key =
  let* v = member ~context fields key in
  match (v : Yojson.Safe.t) with
  | `Float t when Float.is_finite t -> Ok t
  | `Int n -> Ok (float_of_int n)
  | `Float _ | `Assoc _ | `Bool _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected Unix seconds" context key)

let list ~context fields key =
  let* v = member ~context fields key in
  match (v : Yojson.Safe.t) with
  | `List xs -> Ok xs
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected JSON array" context key)
