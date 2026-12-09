let ( let* ) = Result.bind
let ( let+ ) x f = Result.map f x

type fields = (string * Yojson.Safe.t) list

let json_kind : Yojson.Safe.t -> string = function
  | `Null -> "null"
  | `Bool _ -> "bool"
  | `Int _ -> "int"
  | `Intlit _ -> "intlit"
  | `Float _ -> "float"
  | `String _ -> "string"
  | `Assoc _ -> "object"
  | `List _ -> "array"

let expect_assoc ~ctx : Yojson.Safe.t -> (fields, string) result = function
  | `Assoc fields -> Ok fields
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as v
    ->
      Error (Printf.sprintf "%s: expected object, got %s" ctx (json_kind v))

let expect_list ~ctx : Yojson.Safe.t -> (Yojson.Safe.t list, string) result =
  function
  | `List items -> Ok items
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _) as
    v ->
      Error (Printf.sprintf "%s: expected array, got %s" ctx (json_kind v))

let expect_string ~ctx : Yojson.Safe.t -> (string, string) result = function
  | `String s -> Ok s
  | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as v
    ->
      Error (Printf.sprintf "%s: expected string, got %s" ctx (json_kind v))

let expect_string_opt ~ctx : Yojson.Safe.t -> (string option, string) result =
  function
  | `Null -> Ok None
  | `String s -> Ok (Some s)
  | (`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as v ->
      Error
        (Printf.sprintf "%s: expected string or null, got %s" ctx (json_kind v))

let expect_int ~ctx : Yojson.Safe.t -> (int, string) result = function
  | `Int n -> Ok n
  | (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) as
    v ->
      Error (Printf.sprintf "%s: expected int, got %s" ctx (json_kind v))

let expect_bool ~ctx : Yojson.Safe.t -> (bool, string) result = function
  | `Bool b -> Ok b
  | (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _) as
    v ->
      Error (Printf.sprintf "%s: expected bool, got %s" ctx (json_kind v))

let expect_float_opt ~ctx : Yojson.Safe.t -> (float option, string) result =
  function
  | `Null -> Ok None
  | `Float f ->
      if Float.is_finite f then
        Ok (Some f)
      else
        Error (Printf.sprintf "%s: float must be finite" ctx)
  | `Int n -> Ok (Some (float_of_int n))
  | (`Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _) as v ->
      Error
        (Printf.sprintf "%s: expected number or null, got %s" ctx (json_kind v))

let check_allowed_fields ~ctx ~allowed fields =
  let rec loop seen = function
    | [] -> Ok ()
    | (k, _) :: rest ->
        if List.exists (String.equal k) seen then
          Error (Printf.sprintf "%s: duplicate field '%s'" ctx k)
        else if not (List.exists (String.equal k) allowed) then
          Error (Printf.sprintf "%s: unknown field '%s'" ctx k)
        else
          loop (k :: seen) rest
  in
  loop [] fields

let require_field ~ctx fields key =
  match List.assoc_opt key fields with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "%s: missing required field '%s'" ctx key)

let is_blank s = String.equal (String.trim s) ""

let require_string ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_string ~ctx:(ctx ^ "." ^ key) v

let require_non_blank_string ~ctx fields key =
  let* s = require_string ~ctx fields key in
  if is_blank s then
    Error (Printf.sprintf "%s.%s: must not be blank" ctx key)
  else
    Ok s

let require_non_blank_string_opt ~ctx fields key =
  let* v = require_field ~ctx fields key in
  let* opt = expect_string_opt ~ctx:(ctx ^ "." ^ key) v in
  match opt with
  | None -> Ok None
  | Some s ->
      if is_blank s then
        Error (Printf.sprintf "%s.%s: must not be blank when non-null" ctx key)
      else
        Ok (Some s)

let require_int ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_int ~ctx:(ctx ^ "." ^ key) v

let require_bool ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_bool ~ctx:(ctx ^ "." ^ key) v

let require_float_opt ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_float_opt ~ctx:(ctx ^ "." ^ key) v

let require_list ~ctx fields key =
  let* v = require_field ~ctx fields key in
  expect_list ~ctx:(ctx ^ "." ^ key) v

let require_patch_id ~ctx fields key =
  let* raw = require_string ~ctx fields key in
  match Patchbay_toml.validate_patch_id raw with
  | Ok id -> Ok id
  | Error msg -> Error (Printf.sprintf "%s.%s: %s" ctx key msg)

let require_slug ~ctx fields key =
  let* raw = require_string ~ctx fields key in
  match Patchbay_first_class.validate_slug raw with
  | Ok slug -> Ok slug
  | Error msg -> Error (Printf.sprintf "%s.%s: %s" ctx key msg)

let sha256_hex_length = 64

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let require_sha256_hex ~ctx fields key =
  let* s = require_string ~ctx fields key in
  if String.length s = sha256_hex_length && String.for_all is_lower_hex s then
    Ok s
  else
    Error
      (Printf.sprintf "%s.%s: expected %d lowercase hex characters" ctx key
         sha256_hex_length)

let map_result_indexed fn items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | x :: xs ->
        let* v = fn idx x in
        loop (idx + 1) (v :: acc) xs
  in
  loop 0 [] items
