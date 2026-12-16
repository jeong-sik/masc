(* Strict JSON readers shared by the walk receipt and answer codecs. A reader
   refuses a duplicate key, a key it does not know and a value of the wrong
   kind, so a file someone else changed is an error and not a guess. Errors
   are plain text here; the file boundary wraps them as
   [Patch_walk_store_error.Corrupt]. *)

let ( let* ) = Result.bind

let is_blank s = String.equal (String.trim s) ""

let fields ~context ~allowed (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields ->
    let rec check seen = function
      | [] -> Ok fields
      | (key, _) :: rest ->
        if List.mem key seen
        then Error (Printf.sprintf "%s: duplicate key %S" context key)
        else if not (List.mem key allowed)
        then Error (Printf.sprintf "%s: unexpected key %S" context key)
        else check (key :: seen) rest
    in
    check [] fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s: expected a JSON object" context)

let field ~context fields key =
  match List.assoc_opt key fields with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s: missing field %S" context key)

let string ~context key (value : Yojson.Safe.t) =
  match value with
  | `String s -> Ok s
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
    Error (Printf.sprintf "%s.%s: expected a string" context key)

let non_blank ~context key s =
  if is_blank s
  then Error (Printf.sprintf "%s.%s: must not be blank" context key)
  else Ok s

let req_string ~context fields key =
  let* value = field ~context fields key in
  string ~context key value

let req_non_blank ~context fields key =
  let* s = req_string ~context fields key in
  non_blank ~context key s

(* [null] or a non-blank string. The field itself must be present. *)
let req_non_blank_option ~context fields key =
  let* value = field ~context fields key in
  match value with
  | `Null -> Ok None
  | `String s ->
    let* s = non_blank ~context key s in
    Ok (Some s)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ ->
    Error (Printf.sprintf "%s.%s: expected a string or null" context key)

let req_int ~context fields key =
  let* value = field ~context fields key in
  match value with
  | `Int n -> Ok n
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected an integer" context key)

let req_time ~context fields key =
  let* value = field ~context fields key in
  match value with
  | `Float t when Float.is_finite t -> Ok t
  | `Int n -> Ok (float_of_int n)
  | `Float _ | `Assoc _ | `Bool _ | `Intlit _ | `List _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected Unix seconds" context key)

let req_list ~context fields key =
  let* value = field ~context fields key in
  match value with
  | `List items -> Ok items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ ->
    Error (Printf.sprintf "%s.%s: expected a list" context key)

let rec map_result f = function
  | [] -> Ok []
  | x :: rest ->
    let* y = f x in
    let* ys = map_result f rest in
    Ok (y :: ys)

let check_schema ~context ~expected fields =
  let* version = req_int ~context fields "schema_version" in
  if version = expected
  then Ok ()
  else
    Error
      (Printf.sprintf "%s: schema_version %d, expected %d" context version
         expected)

let parse ~context raw =
  try Ok (Yojson.Safe.from_string raw) with
  | Yojson.Json_error detail ->
    Error (Printf.sprintf "%s: not JSON: %s" context detail)

(* A law value read back by its stored name (see [Patch_walk_names]). *)
let named ~context ~what read name =
  match read name with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "%s: unknown %s %S" context what name)

(* Law stages and steps as error messages name them. *)

module L = Patch_walk_laws

let receipt_to_string = function
  | L.Receipt_absent -> "absent"
  | L.Receipt_claimed -> "claimed"
  | L.Receipt_settled -> "settled"
  | L.Receipt_emitted -> "emitted"

let step_to_string = function
  | L.Step_claim -> "claim"
  | L.Step_settle -> "settle"
  | L.Step_emit statuses ->
    Printf.sprintf "emit [%s]"
      (String.concat ", " (List.map Patch_walk_names.recipient_status_name statuses))
