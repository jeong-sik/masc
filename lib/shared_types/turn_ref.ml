type t = { trace_id : string; absolute_turn : int }
let make ~trace_id ~absolute_turn = { trace_id; absolute_turn }
let to_string t = Printf.sprintf "%s#%d" t.trace_id t.absolute_turn
(* Split on the LAST '#': the absolute_turn suffix is always an int, so a
   trace_id that itself contains '#' still parses unambiguously. *)
let of_string s =
  match String.rindex_opt s '#' with
  | None -> None
  | Some i ->
    let trace = String.sub s 0 i in
    let suffix = String.sub s (i + 1) (String.length s - i - 1) in
    (match int_of_string_opt suffix with
     | Some absolute_turn when trace <> "" ->
       Some { trace_id = trace; absolute_turn }
     | Some _ | None -> None)
let trace_id t = t.trace_id
let absolute_turn t = t.absolute_turn
let equal a b =
  String.equal a.trace_id b.trace_id && a.absolute_turn = b.absolute_turn
let pp fmt t = Format.fprintf fmt "%s" (to_string t)
let to_yojson t = `String (to_string t)
let of_yojson = function
  | `String s -> (
    match of_string s with
    | Some t -> Ok t
    | None -> Error (Printf.sprintf "Invalid Turn_ref (received %S)" s))
  | other ->
    Error
      (Printf.sprintf "Expected string for Turn_ref (received %s)"
         (Json_kind.name other))
