(* ------------------------------------------------------------------------- *)
(* Shared JSON decoding helpers (strict, zero wildcard catch-alls)           *)
(* ------------------------------------------------------------------------- *)

let assoc_member key = function
  | `Assoc fields -> List.assoc_opt key fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      None

let req_string key json =
  match assoc_member key json with
  | Some (`String s) -> Ok s
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected string field %S" key)

let opt_string key json =
  match assoc_member key json with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some (`Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _) ->
      Error (Printf.sprintf "expected nullable string field %S" key)

let req_int key json =
  match assoc_member key json with
  | Some (`Int n) -> Ok n
  | Some (`Null | `Bool _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected int field %S" key)

let req_float key json =
  match assoc_member key json with
  | Some (`Float f) -> Ok f
  | Some (`Int n) -> Ok (float_of_int n)
  | Some (`Null | `Bool _ | `Intlit _ | `String _ | `List _ | `Assoc _) | None ->
      Error (Printf.sprintf "expected float field %S" key)

let opt_float key json =
  match assoc_member key json with
  | None | Some `Null -> Ok None
  | Some (`Float f) -> Ok (Some f)
  | Some (`Int n) -> Ok (Some (float_of_int n))
  | Some (`Bool _ | `Intlit _ | `String _ | `List _ | `Assoc _) ->
      Error (Printf.sprintf "expected nullable float field %S" key)

let req_bool key json =
  match assoc_member key json with
  | Some (`Bool b) -> Ok b
  | Some (`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected bool field %S" key)

let opt_bool key json =
  match assoc_member key json with
  | None | Some `Null -> Ok None
  | Some (`Bool b) -> Ok (Some b)
  | Some (`Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _) ->
      Error (Printf.sprintf "expected nullable bool field %S" key)

let req_list key json =
  match assoc_member key json with
  | Some (`List xs) -> Ok xs
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `Assoc _)
  | None ->
      Error (Printf.sprintf "expected list field %S" key)
