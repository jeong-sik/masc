type t = (string * Yojson.Safe.t) list

(* The writer's order is common. Check the whole sequence in that case
   without copying or sorting the keys. Other orders still use the same
   multiset comparison and report the original names on failure. *)
let rec in_order names fields =
  match names, fields with
  | [], [] -> true
  | name :: names, (key, _) :: fields -> String.equal name key && in_order names fields
  | [], _ :: _ | _ :: _, [] -> false
;;

let exact ~what expected (fields : t) =
  if in_order expected fields then Ok ()
  else
    let names = List.map fst fields in
    let sorted = List.sort String.compare names in
    if List.equal String.equal sorted (List.sort String.compare expected)
    then Ok ()
    else
      Error
        (Printf.sprintf "%s fields are [%s], expected [%s]" what (String.concat "," names)
           (String.concat "," expected))
;;

let string ~what (fields : t) name =
  match List.assoc_opt name fields with
  | Some (`String value) -> Ok value
  | Some _ | None -> Error (Printf.sprintf "%s.%s must be a string" what name)
;;

let integer ~what (fields : t) name =
  match List.assoc_opt name fields with
  | Some (`Int value) -> Ok value
  | Some _ | None -> Error (Printf.sprintf "%s.%s must be an integer" what name)
;;

let list ~what (fields : t) name =
  match List.assoc_opt name fields with
  | Some (`List values) -> Ok values
  | Some _ | None -> Error (Printf.sprintf "%s.%s must be an array" what name)
;;

let digest_of_hex text =
  match Agent_core_sha256.of_hex text with
  | Ok (_ : Agent_core_sha256.t) -> Ok text
  | Error (_ : Agent_core_sha256.hex_error) ->
    Error (Printf.sprintf "not 64 lowercase hex characters: %S" text)
;;
