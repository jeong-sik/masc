type parse_error =
  | Invalid_json of string
  | Not_object
[@@deriving show, yojson]

(* A provider can bind the same key twice inside one tool-argument object. The
   rule for resolving that lives in [Json_object_keys] because the payload a
   tool sends back needs the same answer; see there for why the first binding
   wins. Applying it here means the value the tool receives is the value the
   checkpoint encoder can store, instead of one it refuses after the tool has
   already run (#31677). *)
let validate_object = function
  | `Assoc _ as input -> Ok (Json_object_keys.deduplicate input)
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null ->
    Error Not_object
;;

let parse_object raw =
  match Json_util.from_string_bounded_exn raw with
  | input -> validate_object input
  | exception Yojson.Json_error message -> Error (Invalid_json message)
;;
