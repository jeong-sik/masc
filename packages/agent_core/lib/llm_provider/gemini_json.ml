(* See gemini_json.mli for module rationale. *)

open Result.Syntax

type fields = (string * Yojson.Safe.t) list
type 'a reader = path:string -> Yojson.Safe.t -> ('a, string) result

let wrong_type ~path expected value =
  Error (Printf.sprintf "%s:%s(got %s)" path expected (Json_util.json_type_name value))
;;

let text ~path = function
  | `String text -> Ok text
  | value -> wrong_type ~path "not_string" value
;;

let filled_text ~path value =
  let* text = text ~path value in
  if Api_common.string_is_blank text then Error (path ^ ":blank") else Ok text
;;

let boolean ~path = function
  | `Bool value -> Ok value
  | value -> wrong_type ~path "not_boolean" value
;;

let object_ ~path = function
  | `Assoc fields -> Ok fields
  | value -> wrong_type ~path "not_object" value
;;

let list ~path = function
  | `List values -> Ok values
  | value -> wrong_type ~path "not_array" value
;;

let integer ~path = function
  | `Int value -> Ok value
  | `Intlit raw -> Option.to_result (int_of_string_opt raw) ~none:(path ^ ":not_integer")
  | value -> wrong_type ~path "not_integer" value
;;

let clamped_count ~path value =
  let+ count = integer ~path value in
  Json_util.clamp_non_negative count
;;

let natural ~path value =
  let* count = integer ~path value in
  if count >= 0 then Ok count else Error (Printf.sprintf "%s:negative(%d)" path count)
;;

let at path key = path ^ "." ^ key

let optional read ~path key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some value ->
    let+ value = read ~path:(at path key) value in
    Some value
;;

let required read ~path key fields =
  match List.assoc_opt key fields with
  | None -> Error (at path key ^ ":missing")
  | Some value -> read ~path:(at path key) value
;;

let only keys ~path fields =
  match List.find_opt (fun (key, _) -> not (List.mem key keys)) fields with
  | None -> Ok ()
  | Some (key, _) -> Error (at path key ^ ":unsupported_field")
;;
