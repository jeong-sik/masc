let string key fields =
  match List.assoc_opt key fields with
  | Some (`String s) -> Ok s
  | _ -> Error (key ^ " must be a string")

let string_or_null key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`String s) -> Ok (Some s)
  | Some _ -> Error (key ^ " must be a string or null")

let int key fields =
  match List.assoc_opt key fields with
  | Some (`Int n) -> Ok n
  | _ -> Error (key ^ " must be an integer")

let int_or_null key fields =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some (`Int n) -> Ok (Some n)
  | Some _ -> Error (key ^ " must be an integer or null")
