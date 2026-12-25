module Config = Radio_station_config
module Json = Addon_records.Json
module Lines = Toml_line_editor
module Table = Radio_station_table

let ( let* ) = Result.bind

type value = Flag of bool | Number of int | Text of string

(* JavaScript counts exactly up to here. *)
let largest = (1 lsl 53) - 1

let value item = match Table.flag_of item, Table.whole_of item, Table.text_of item with
  | Some flag, _, _ -> Some (Flag flag)
  | None, Some number, _ -> if number >= -largest && number <= largest then Some (Number number) else None
  | None, None, Some text -> Some (Text text)
  | None, None, None -> None

let settings text =
  let* document = Otoml_strings.parse text in
  let* document = Table.table Table.whole_file document in
  let* station = Table.inside document "station" in
  Ok (List.filter_map (fun (key, item) -> Option.map (fun value -> key, value) (value item)) station.fields)

let checked text = Result.map (fun (_ : Config.t) -> text) (Config.of_toml text)

let written = function Flag flag -> Lines.Bool flag | Number number -> Lines.Int number | Text text -> Lines.String text

let change text values =
  let* now = settings text in
  let edit (key, value) = match List.assoc_opt key now, value with
    | Some (Flag _), Flag _ | Some (Number _), Number _ | Some (Text _), Text _ ->
      Ok ([ "station" ], key, Some (written value))
    | Some (Flag _), (Number _ | Text _) -> Table.error "station.%s must be true or false" key
    | Some (Number _), (Flag _ | Text _) -> Table.error "station.%s must be a whole number" key
    | Some (Text _), (Flag _ | Number _) -> Table.error "station.%s must be a text" key
    | None, (Flag _ | Number _ | Text _) -> Table.error "station.%s cannot be changed here" key in
  match Json.repeated (List.map fst values) with
  | Some key -> Table.error "station.%s is there twice" key
  | None ->
    let* edits = Masc_result_list.map edit values in
    let* text = Result.map_error Lines.nested_edit_error_message (Lines.edit_nested_values text edits) in
    checked text

let route (route : Config.route) =
  let voice = match route with
    | Runtime -> None
    | Eleven_flash voice | Eleven_turbo voice | Supertonic voice -> voice
    | Local { voice; _ } -> Some voice in
  let field name text = name, Otoml.TomlString text in
  Otoml.TomlInlineTable (field "model" (Config.route_name route) :: Option.to_list (Option.map (field "voice") voice))

(* [supertonic_voice] is another way to write the voice of a model. *)
let fields (speech : Config.speech) =
  let text = Option.map (fun text -> Otoml.TomlString text) in
  let list routes = if routes = [] then None else Some (Otoml.TomlArray (List.map route routes)) in
  [ "dialect", text speech.dialect; "direction", text speech.direction; "models", list speech.models;
    "backchannel_models", list speech.backchannel_models; "supertonic_voice", None ]

let nothing_said : Config.speech = { dialect = None; direction = None; models = []; backchannel_models = [] }

let speaker text name speech =
  let* station = Config.of_toml text in
  let now = List.assoc_opt name station.speech in
  if Option.value now ~default:nothing_said = speech then Ok text
  else
    let* document = Otoml_strings.parse text in
    let* document = Table.table Table.whole_file document in
    let table = "participants" in
    let* text =
      if Option.is_some (Table.find document table) then Ok text
      else Result.map_error Lines.refusal_message (Lines.add_table text ~path:table) in
    (* The editor finds how the file writes [speech]. A header for the speaker
       beside an inline table would give them two tables, and Otoml takes that. *)
    let edits = List.map (fun (key, value) -> Lines.render_path [ "speech"; name; key ], value) (fields speech) in
    let* text = Result.map_error Lines.nested_edit_error_message (Lines.edit_fields_in_table text ~table edits) in
    checked text

let save writes path ~was text =
  if String.equal was text then Ok ()
  else
    let* now = Radio_station_file.read path ~most:Config.most_bytes in
    if now <> Some was then Table.error "%s was changed meanwhile" path
    else
      Addon_records.Writes.perform writes (fun ~fsync ->
        Addon_records.Disk.replace ~fsync ~temporary:(path ^ ".new") path text)
      |> Result.map_error (fun (`Io_error reason) -> reason)
