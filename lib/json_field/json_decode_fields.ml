open Result.Syntax

let assoc_member_opt name = function
  | `Assoc fields -> List.assoc_opt name fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let kind_name = Shared_types.Json_kind.name

let member key json =
  match assoc_member_opt key json with
  | Some v -> v
  | None -> `Null

let required_member json key =
  match assoc_member_opt key json with
  | Some value -> Ok value
  | None -> Error (Printf.sprintf "missing required field '%s'" key)

let optional_string json key =
  match member key json with
  | `Null -> Ok None
  | `String s -> Ok (Some s)
  | other ->
      Error
        (Printf.sprintf "field '%s' must be a string (received %s)" key
           (kind_name other))

let required_nullable_int_field json key =
  match assoc_member_opt key json with
  | None -> Error (Printf.sprintf "missing required field '%s'" key)
  | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some (`Intlit s) -> (
      match int_of_string_opt s with
      | Some n -> Ok (Some n)
      | None ->
          Error (Printf.sprintf "field '%s' has non-integer intlit %S" key s))
  | Some other ->
      Error
        (Printf.sprintf "field '%s' must be an int or null (received %s)" key
           (kind_name other))

let required_nullable_float_field json key =
  match assoc_member_opt key json with
  | None -> Error (Printf.sprintf "missing required field '%s'" key)
  | Some `Null -> Ok None
  | Some (`Float value) -> Ok (Some value)
  | Some (`Int value) -> Ok (Some (Float.of_int value))
  | Some other ->
      Error
        (Printf.sprintf "field '%s' must be a float or null (received %s)" key
           (kind_name other))

let required_nullable_string_field json key =
  match assoc_member_opt key json with
  | None -> Error (Printf.sprintf "missing required field '%s'" key)
  | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some other ->
      Error
        (Printf.sprintf "field '%s' must be a string or null (received %s)" key
           (kind_name other))

let required_nullable_bool_field json key =
  match assoc_member_opt key json with
  | None -> Error (Printf.sprintf "missing required field '%s'" key)
  | Some `Null -> Ok None
  | Some (`Bool value) -> Ok (Some value)
  | Some other ->
      Error
        (Printf.sprintf "field '%s' must be a bool or null (received %s)" key
           (kind_name other))

let required_bool_field json key =
  match member key json with
  | `Bool value -> Ok value
  | `Null -> Error (Printf.sprintf "missing required field '%s'" key)
  | bad ->
      Error
        (Printf.sprintf "field '%s' must be a bool (received %s)" key
           (kind_name bad))

let require_string_list json key =
  match member key json with
  | `List items ->
      List.mapi
        (fun idx item ->
          match item with
          | `String value -> Ok value
          | bad ->
              Error
                (Printf.sprintf
                   "field '%s[%d]' must be a string (received %s)" key idx
                   (kind_name bad)))
        items
      |> List.fold_left
           (fun acc item ->
             let* parsed = acc in
             let* value = item in
             Ok (value :: parsed))
           (Ok [])
      |> Result.map List.rev
  | `Null -> Error (Printf.sprintf "missing required field '%s'" key)
  | other ->
      Error
        (Printf.sprintf "field '%s' must be an array (received %s)" key
           (kind_name other))

let missing_field key =
  Error (Printf.sprintf "missing required field '%s'" key)

let field_type_error key expected value =
  Error
    (Printf.sprintf "field '%s' must be %s (received %s)" key expected
       (kind_name value))

let required_string_field json key =
  match member key json with
  | `String value -> Ok value
  | `Null -> missing_field key
  | bad -> field_type_error key "a string" bad

let optional_string_field json key =
  match member key json with
  | `String value -> Ok (Some value)
  | `Null -> Ok None
  | bad -> field_type_error key "a string or null" bad

let required_nullable_nonblank_string_field json key =
  match assoc_member_opt key json with
  | None -> missing_field key
  | Some `Null -> Ok None
  | Some (`String value) when String.trim value <> "" -> Ok (Some value)
  | Some (`String _) -> Error (Printf.sprintf "field '%s' must not be blank" key)
  | Some bad -> field_type_error key "a non-empty string or null" bad

let optional_bool_field json key =
  match member key json with
  | `Bool value -> Ok (Some value)
  | `Null -> Ok None
  | bad -> field_type_error key "a boolean or null" bad

(* Absent reads as [None] here: the exact-lane run summary omits its
   completion fields entirely while a run is still running, rather than
   sending null. *)
let optional_float_field json key =
  match member key json with
  | `Float value -> Ok (Some value)
  | `Int value -> Ok (Some (Float.of_int value))
  | `Null -> Ok None
  | bad -> field_type_error key "a float or null" bad

let required_int_field json key =
  match member key json with
  | `Int value -> Ok value
  | `Intlit raw -> (
      match int_of_string_opt raw with
      | Some value -> Ok value
      | None -> Error (Printf.sprintf "field '%s' has invalid int %S" key raw))
  | `Null -> missing_field key
  | bad -> field_type_error key "an int" bad

let int_field_or json key ~default =
  match member key json with
  | `Null -> Ok default
  | _ -> required_int_field json key

let required_list_field json key =
  match member key json with
  | `List items -> Ok items
  | `Null -> missing_field key
  | bad -> field_type_error key "an array" bad

let optional_list_field json key =
  match member key json with
  | `List items -> Ok items
  | `Null -> Ok []
  | bad -> field_type_error key "an array" bad

let required_object_field json key =
  match member key json with
  | `Assoc _ as obj -> Ok obj
  | `Null -> missing_field key
  | bad -> field_type_error key "an object" bad

let optional_object_field json key =
  match member key json with
  | `Assoc _ as obj -> Ok (Some obj)
  | `Null -> Ok None
  | bad -> field_type_error key "an object" bad

let decode_list label decode items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest -> (
        match decode item with
        | Ok decoded -> loop (idx + 1) (decoded :: acc) rest
        | Error err -> Error (Printf.sprintf "%s[%d]: %s" label idx err))
  in
  loop 0 [] items

let required_nonnegative_int_field json key =
  let* value = required_int_field json key in
  if value < 0
  then Error (Printf.sprintf "field '%s' must be non-negative" key)
  else Ok value

let optional_int_field json key =
  match assoc_member_opt key json with
  | None | Some `Null -> Ok None
  | Some (`Int value) -> Ok (Some value)
  | Some other ->
    Error
      (Printf.sprintf
         "field '%s' must be an integer or null (received %s)"
         key
         (kind_name other))

let decode_bool_field_or json key ~default =
  match member key json with
  | `Bool value -> Ok value
  | `Null -> Ok default
  | bad -> field_type_error key "a bool or null" bad

let required_nonempty_string_field json key =
  let* value = required_string_field json key in
  if String.equal value ""
  then Error (Printf.sprintf "field '%s' must be a non-empty string" key)
  else Ok value

type decode_error =
  | Invalid_json_syntax of { detail : string }
  | Expected_object of { context : string option; actual : string }
  | Missing_field of { field : string }
  | Object_mismatch of
      { context : string
      ; unknown : string list
      ; repeated : string list
      ; missing : string list
      }
  | Field_type_mismatch of { field : string; expected : string; actual : string }
  | Invalid_field_value of { field : string; reason : string }
  | Element_error of { context : string; index : int; cause : decode_error }

(* The names come from the text being refused, so a sentence shows a bounded
   part of them, and none of their control characters. *)
let shown_name_bytes = 80
let shown_names = 8

let shown_name name =
  let rec plain i =
    i >= String.length name
    ||
    match name.[i] with
    | '\000' .. '\031' | '\127' -> false
    | '\xC2' when i + 1 < String.length name && name.[i + 1] < '\xA0' -> false
    | _ -> plain (i + 1)
  in
  let text = if plain 0 then name else String.escaped name in
  let prefix = String_util.utf8_prefix ~max_bytes:shown_name_bytes text in
  if String.length prefix < String.length text then prefix ^ "..." else text

let names_to_string names =
  let shown = String.concat ", " (List.map shown_name (List.take shown_names names)) in
  match List.length names - shown_names with
  | more when more > 0 -> Printf.sprintf "%s and %d more" shown more
  | _ -> shown

let rec decode_error_to_string = function
  | Invalid_json_syntax { detail } ->
      Printf.sprintf "invalid JSON: %s" detail
  | Expected_object { context = Some context; actual } ->
      Printf.sprintf "%s must be an object (received %s)" context actual
  | Expected_object { context = None; actual } ->
      Printf.sprintf "expected JSON object (received %s)" actual
  | Missing_field { field } ->
      Printf.sprintf "missing required field '%s'" field
  | Object_mismatch { context; unknown; repeated; missing } ->
      (* Empty groups are left out: this message goes on a terminal row, where
         the surface cuts it. *)
      let group label = function
        | [] -> None
        | names -> Some (Printf.sprintf "%s=[%s]" label (names_to_string names))
      in
      let groups =
        List.filter_map Fun.id
          [ group "missing" missing
          ; group "unknown" unknown
          ; group "repeated" repeated
          ]
      in
      Printf.sprintf "%s fields mismatch (%s)" context (String.concat ", " groups)
  | Field_type_mismatch { field; expected; actual } ->
      Printf.sprintf "field '%s' must be %s (received %s)" field expected actual
  | Invalid_field_value { field; reason } ->
      Printf.sprintf "field '%s' %s" field reason
  | Element_error { context; index; cause } ->
      Printf.sprintf "%s[%d]: %s" context index (decode_error_to_string cause)

module Typed = struct
  let parse_json_string raw =
    match Yojson.Safe.from_string raw with
    | json -> Ok json
    | exception Yojson.Json_error detail ->
        Error (Invalid_json_syntax { detail })

  let require_assoc = function
    | `Assoc fields -> Ok fields
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as
        actual ->
        Error (Expected_object { context = None; actual = kind_name actual })

  let object_members ~context ~required ?(optional = []) members =
    match
      Object_fields_laws.check String.equal required optional
        (List.map fst members)
    with
    | Object_fields_laws.Exact -> Ok ()
    | Object_fields_laws.Mismatch (unknown, repeated, missing) ->
        Error (Object_mismatch { context; unknown; repeated; missing })

  let object_fields ~context ~required ?optional = function
    | `Assoc members ->
        let+ () = object_members ~context ~required ?optional members in
        members
    | (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) as
        actual ->
        Error
          (Expected_object { context = Some context; actual = kind_name actual })

  let required_member json key =
    let* fields = require_assoc json in
    match List.assoc_opt key fields with
    | Some value -> Ok value
    | None -> Error (Missing_field { field = key })

  let required_string_field json key =
    let* fields = require_assoc json in
    match List.assoc_opt key fields with
    | None -> Error (Missing_field { field = key })
    | Some (`String value) -> Ok value
    | Some
        ((`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _)
         as actual) ->
        Error
          (Field_type_mismatch
             { field = key; expected = "a string"; actual = kind_name actual })

  let optional_string_field json key =
    let* fields = require_assoc json in
    match List.assoc_opt key fields with
    | None | Some `Null -> Ok None
    | Some (`String value) -> Ok (Some value)
    | Some
        ((`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as
         actual) ->
        Error
          (Field_type_mismatch
             {
               field = key;
               expected = "a string or null";
               actual = kind_name actual;
             })

  let optional_nonblank_utf8_field json key =
    let* fields = require_assoc json in
    match List.assoc_opt key fields with
    | None | Some `Null -> Ok None
    | Some (`String value) ->
        if not (String.is_valid_utf_8 value) then
          Error
            (Invalid_field_value { field = key; reason = "must be valid UTF-8" })
        else if String.equal (String.trim value) "" then
          Error
            (Invalid_field_value { field = key; reason = "must not be blank" })
        else Ok (Some value)
    | Some
        ((`Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _) as
         actual) ->
        Error
          (Field_type_mismatch
             {
               field = key;
               expected = "a string or null";
               actual = kind_name actual;
             })

  let parse_intlit ~field raw =
    match int_of_string_opt raw with
    | Some value -> Ok value
    | None ->
        Error
          (Invalid_field_value
             { field; reason = Printf.sprintf "has invalid int %S" raw })

  let required_int_field json key =
    let* fields = require_assoc json in
    match List.assoc_opt key fields with
    | None -> Error (Missing_field { field = key })
    | Some (`Int value) -> Ok value
    | Some (`Intlit raw) -> parse_intlit ~field:key raw
    | Some
        ((`Null | `Bool _ | `Float _ | `String _ | `Assoc _ | `List _) as actual)
      ->
        Error
          (Field_type_mismatch
             { field = key; expected = "an int"; actual = kind_name actual })

  let check_int_range ~field ~min ~max value =
    if value < min || value > max then
      Error
        (Invalid_field_value
           {
             field;
             reason =
               Printf.sprintf "must be between %d and %d (received %d)" min max
                 value;
           })
    else Ok value

  let required_int_range_field json key ~min ~max =
    let* value = required_int_field json key in
    check_int_range ~field:key ~min ~max value

  let optional_int_range_field json key ~min ~max =
    let* fields = require_assoc json in
    match List.assoc_opt key fields with
    | None | Some `Null -> Ok None
    | Some (`Int value) ->
        let* value = check_int_range ~field:key ~min ~max value in
        Ok (Some value)
    | Some (`Intlit raw) ->
        let* value = parse_intlit ~field:key raw in
        let* value = check_int_range ~field:key ~min ~max value in
        Ok (Some value)
    | Some ((`Bool _ | `Float _ | `String _ | `Assoc _ | `List _) as actual) ->
        Error
          (Field_type_mismatch
             {
               field = key;
               expected = "an int or null";
               actual = kind_name actual;
             })

  let required_bool_field json key =
    let* fields = require_assoc json in
    match List.assoc_opt key fields with
    | None -> Error (Missing_field { field = key })
    | Some (`Bool value) -> Ok value
    | Some
        ((`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _ | `List _)
         as actual) ->
        Error
          (Field_type_mismatch
             { field = key; expected = "a bool"; actual = kind_name actual })

  let decode_list ~context decode items =
    let rec loop idx acc = function
      | [] -> Ok (List.rev acc)
      | item :: rest -> (
          match decode item with
          | Ok decoded -> loop (idx + 1) (decoded :: acc) rest
          | Error cause -> Error (Element_error { context; index = idx; cause }))
    in
    loop 0 [] items
end

let object_fields ~context ~required ?optional json =
  Typed.object_fields ~context ~required ?optional json
  |> Result.map_error decode_error_to_string

let object_members ~context ~required ?optional members =
  Typed.object_members ~context ~required ?optional members
  |> Result.map_error decode_error_to_string
