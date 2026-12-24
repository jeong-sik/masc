(* JSON canonicalization shared by the action envelope and the lane add-on
   store. It lives apart from [Lane_addon_action] because the store sits below
   the packet module that the action module reads, so the store cannot name
   [Lane_addon_action] without a dependency cycle. *)
open Result.Syntax
let unique fields =
  let names = List.map fst fields in
  if List.length names = List.length (List.sort_uniq String.compare names) then Ok ()
  else Error "duplicate object member"
let traverse = Masc_result_list.map
(* Retained requests are already canonical. Strict key order proves both
   uniqueness and the final order without allocating names or sorting twice.
   Unordered input keeps the original duplicate check and child-error order. *)
let rec strictly_ordered_members = function
  | [] | [_] -> true
  | (left, _) :: (((right, _) :: _) as tail) ->
      String.compare left right < 0 && strictly_ordered_members tail
let rec canonical = function
  | `Assoc fields ->
      let ordered = strictly_ordered_members fields in
      let* () = if ordered then Ok () else unique fields in
      let* fields = traverse (fun (key, value) -> let* value = canonical value in Ok (key, value)) fields in
      Ok (`Assoc (if ordered then fields else List.sort (fun (a, _) (b, _) -> String.compare a b) fields))
  | `List values -> traverse canonical values |> Result.map (fun values -> `List values)
  | `Float value when not (Float.is_finite value) -> Error "non-finite JSON number"
  | `Float value when Float.is_integer value ->
      (* JSON encodings 1 and 1.0 identify the same normalized request. The
         decimal serializer also handles values beyond native integer range. *)
      let encoded = Printf.sprintf "%.0f" value in
      (try Ok (Yojson.Safe.from_string encoded) with Yojson.Json_error message -> Error message)
  | `Intlit value ->
      (try match Yojson.Safe.from_string value with
        | (`Int _ | `Intlit _) as value -> Ok value
        | _ -> Error "invalid JSON integer"
       with Yojson.Json_error message -> Error message)
  | (`Null | `Bool _ | `Int _ | `Float _ | `String _) as value -> Ok value

let text fields key = match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok value
  | _ -> Error (key ^ " requires a non-blank string")
let object_ = function `Assoc fields -> Ok fields | _ -> Error "expected an object"
