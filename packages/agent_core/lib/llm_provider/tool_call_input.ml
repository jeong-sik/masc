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

(* Where the first number JSON cannot write sits, and how it reads. *)
let rec non_finite_number = function
  | `Float value when Float.is_finite value -> None
  | `Float value ->
    Some ("", if Float.is_nan value then "NaN" else if value > 0. then "Infinity" else "-Infinity")
  | `Assoc fields ->
    List.find_map (fun (name, value) -> under ("." ^ name) value) fields
  | `List values ->
    List.find_map Fun.id (List.mapi (fun index -> under (Printf.sprintf "[%d]" index)) values)
  | `String _ | `Int _ | `Intlit _ | `Bool _ | `Null -> None

and under segment value =
  Option.map (fun (path, number) -> segment ^ path, number) (non_finite_number value)
;;

(* Yojson reads [NaN], [Infinity] and a number too large for a float, and
   refuses to write any of them. Let through, such an argument ended the run:
   the execution journal refused the response, or without a journal the tool
   ran and the next request could not be written. Refused here, the call is
   still one the model can be told about. *)
let parse_object raw =
  match Json_util.from_string_bounded_exn raw with
  | exception Yojson.Json_error message -> Error (Invalid_json message)
  | json ->
    Result.bind (validate_object json) (fun (input, dropped) ->
      match non_finite_number input with
      | None -> Ok (input, dropped)
      | Some (path, number) ->
        Error
          (Invalid_json (Printf.sprintf "$%s is %s, not a finite JSON number" path number)))
;;
