type fields = (string * Yojson.Safe.t) list

let refused key what = Error (Printf.sprintf "%s is not %s" key what)

let need read key (fields : fields) =
  match List.assoc_opt key fields with
  | None -> refused key "there"
  | Some value -> read key value

let may read key (fields : fields) =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok None
  | Some value -> Result.map Option.some (read key value)

let only keys (fields : fields) =
  let names = List.map fst fields in
  match List.find_opt (fun name -> not (List.mem name keys)) names, Addon_records.Json.repeated names with
  | None, None -> Ok ()
  | Some name, _ -> refused name "known"
  | None, Some name -> refused name "there once"

let as_text key : Yojson.Safe.t -> (string, string) result = function
  | `String value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> refused key "a text"

let as_token key value =
  Result.bind (as_text key value) (fun text ->
    Result.map_error (fun _ -> "Invalid " ^ key) (Radio_station.Text.sha256 text))

let as_whole key : Yojson.Safe.t -> (int, string) result = function
  | `Int value -> Ok value
  | `Assoc _ | `Bool _ | `Float _ | `Intlit _ | `List _ | `Null | `String _ -> refused key "a whole number"

let as_real key : Yojson.Safe.t -> (float, string) result = function
  | `Float value -> Ok value
  | `Int value -> Ok (float_of_int value)
  | `Assoc _ | `Bool _ | `Intlit _ | `List _ | `Null | `String _ -> refused key "a number"

let as_choice key : Yojson.Safe.t -> (bool, string) result = function
  | `Bool value -> Ok value
  | `Assoc _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refused key "yes or no"

let as_list read key : Yojson.Safe.t -> ('a list, string) result = function
  | `List values -> Masc_result_list.map (read key) values
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> refused key "a list"

let as_object read key : Yojson.Safe.t -> ('a, string) result = function
  | `Assoc fields -> read fields
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ -> refused key "an object"

let station_outputs value =
  let open Result.Syntax in
  let port name value =
    let* text = as_text name value in
    if Addon_records.Json.is_blank text then Error "A station port needs a name" else Ok text in
  let* outputs = as_list port "station_outputs" value in
  match Addon_records.Json.repeated outputs with
  | Some _ -> Error "The station reports a port twice"
  | None -> Ok outputs
