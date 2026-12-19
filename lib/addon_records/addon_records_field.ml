type fields = (string * Yojson.Safe.t) list

let ( let* ) = Result.bind
let refuse text = Error (`Log_error text)

let exact value keys label =
  match value with
  | `Assoc fields ->
    let names = List.map fst fields in
    (match Addon_records_json.repeated names with
     | Some key -> refuse (label ^ " names " ^ key ^ " twice")
     | None ->
       let extra = List.sort String.compare (List.filter (fun name -> not (List.mem name keys)) names) in
       let missing = List.sort String.compare (List.filter (fun key -> not (List.mem key names)) keys) in
       (match extra, missing with
        | key :: _, _ -> refuse (label ^ " has unknown field " ^ key)
        | [], key :: _ -> refuse (label ^ " is missing " ^ key)
        | [], [] -> Ok fields))
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refuse (label ^ " must be an object")

let get fields key = Option.value (List.assoc_opt key fields) ~default:`Null

let text value label =
  match value with
  | `String text when not (Addon_records_json.is_blank text) -> Ok text
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    refuse (label ^ " must be a non-blank string")

let count value label =
  match value with
  | `Int n when n >= 1 -> Ok n
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    refuse (label ^ " must be a positive integer")

let index value label =
  match value with
  | `Int n when n >= 0 -> Ok n
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    refuse (label ^ " must be a non-negative integer")

let number value label =
  let problem = label ^ " must be a number" in
  match value with
  | `Int n -> Ok (Float.of_int n)
  | `Float x when not (Float.is_nan x) -> Ok x
  | `Intlit digits ->
    (match float_of_string_opt digits with
     | Some x when Float.is_finite x -> Ok x
     | Some _ | None -> refuse problem)
  | `Assoc _ | `Bool _ | `Float _ | `List _ | `Null | `String _ -> refuse problem

let texts value label =
  match value with
  | `List items ->
    let rec go read = function
      | [] -> Ok (List.rev read)
      | item :: rest -> let* item = text item label in go (item :: read) rest in
    go [] items
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> refuse (label ^ " must be an array")
