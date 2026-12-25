open Result.Syntax
let error form = Printf.ksprintf Result.error form

(* What a TOML value is. *)

let text_of = function
  | Otoml.TomlString value -> Some value
  | Otoml.(TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let whole_of = function
  | Otoml.TomlInteger value -> Some value
  | Otoml.(TomlString _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let number_of = function
  | Otoml.TomlInteger value -> Some (Float.of_int value)
  | Otoml.TomlFloat value -> Some value
  | Otoml.(TomlString _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let flag_of = function
  | Otoml.TomlBoolean value -> Some value
  | Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlOffsetDateTime _ | TomlLocalDateTime _ | TomlLocalDate _
          | TomlLocalTime _ | TomlArray _ | TomlTable _ | TomlInlineTable _ | TomlTableArray _) -> None

let items_of = function
  | Otoml.(TomlArray values | TomlTableArray values) -> Some values
  | Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _
          | TomlLocalDate _ | TomlLocalTime _ | TomlTable _ | TomlInlineTable _) -> None

let fields_of = function
  | Otoml.(TomlTable fields | TomlInlineTable fields) -> Some fields
  | Otoml.(TomlString _ | TomlInteger _ | TomlFloat _ | TomlBoolean _ | TomlOffsetDateTime _ | TomlLocalDateTime _
          | TomlLocalDate _ | TomlLocalTime _ | TomlArray _ | TomlTableArray _) -> None

(* Tables. [place] names one in an error. *)

type table = { place : string; fields : (string * Otoml.t) list }

let whole_file = "station.toml"

let table place value = match fields_of value with
  | Some fields -> Ok { place; fields }
  | None -> error "%s must be a table" place

let rec of_json : Yojson.Safe.t -> (Otoml.t, string) result = function
  | `Bool value -> Ok (Otoml.TomlBoolean value)
  | `Int value -> Ok (Otoml.TomlInteger value)
  | `Float value -> Ok (Otoml.TomlFloat value)
  | `String value -> Ok (Otoml.TomlString value)
  | `List values -> Result.map (fun values -> Otoml.TomlArray values) (Masc_result_list.map of_json values)
  | `Assoc fields ->
    (match Addon_records.Json.repeated (List.map fst fields) with
     | Some key -> error "%s is there twice" key
     | None ->
       Result.map (fun fields -> Otoml.TomlTable fields)
         (Masc_result_list.map (fun (key, value) -> Result.map (fun value -> key, value) (of_json value)) fields))
  | `Null -> Error "null is no value here"
  | `Intlit digits -> error "%s is too large" digits

let find table key = List.assoc_opt key table.fields

(* A table inside another; one that is left out has nothing in it. *)
let inside outer key =
  let place = if String.equal outer.place whole_file then key else outer.place ^ "." ^ key in
  match find outer key with
  | None -> Ok { place; fields = [] }
  | Some value -> table place value

let only allowed table =
  match List.filter (fun (key, _) -> not (List.mem key allowed)) table.fields with
  | [] -> Ok ()
  | unknown ->
    error "%s does not know %s" table.place (String.concat ", " (List.sort String.compare (List.map fst unknown)))

let whole ?(least = 0) ~most ~default table key = match Option.map whole_of (find table key) with
  | None -> Ok default
  | Some (Some value) when least <= value && value <= most -> Ok value
  | Some (Some _ | None) -> error "%s.%s must be an integer between %d and %d" table.place key least most

let flag ?(default = false) table key = match Option.map flag_of (find table key) with
  | None -> Ok default
  | Some (Some value) -> Ok value
  | Some None -> error "%s.%s must be true or false" table.place key

let read_text place read value = match text_of value with
  | Some value -> Result.map_error (fun reason -> place ^ " " ^ reason) (read value)
  | None -> error "%s must be text" place

let required read table key = match find table key with
  | Some value -> read_text (table.place ^ "." ^ key) read value
  | None -> error "%s has no %s" table.place key

let given read table key = match find table key with
  | Some value -> Result.map Option.some (read_text (table.place ^ "." ^ key) read value)
  | None -> Ok None

(* An empty text counts as left out. *)
let filled read table key = match Option.map text_of (find table key) with
  | None | Some (Some "") -> Ok None
  | Some (Some _ | None) -> given read table key

let filled_or default read table key = Result.map (Option.value ~default) (filled read table key)
let given_or default read table key = Result.map (Option.value ~default) (given read table key)

let items table key = match Option.map items_of (find table key) with
  | None -> Ok []
  | Some (Some values) -> Ok values
  | Some None -> error "%s.%s must be a list" table.place key

let texts read table key =
  let* values = items table key in
  Masc_result_list.map (read_text (table.place ^ "." ^ key) read) values

(* The entries of a table whose keys are names. *)
let entries read_key read_value table =
  Masc_result_list.map (fun (key, value) ->
    let place = table.place ^ "." ^ key in
    let* name = Result.map_error (fun reason -> place ^ " " ^ reason) (read_key key) in
    let* value = read_value place value in
    Ok (name, value)) table.fields
