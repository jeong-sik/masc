module Config = Radio_station_config
module Json = Addon_records.Json
module Lines = Toml_line_editor
module Table = Radio_station_table

open Result.Syntax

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
    let different (key, value) = List.assoc_opt key now <> Some value in
    let* edits = Masc_result_list.map edit (List.filter different values) in
    let* text = Result.map_error Lines.nested_edit_error_message (Lines.edit_nested_values text edits) in
    checked text

let route (route : Config.route) =
  let field name text = name, Otoml.TomlString text in
  let voice = Option.map (field "voice") (Config.route_voice route) in
  Otoml.TomlInlineTable (field "model" (Config.route_name route) :: Option.to_list voice)

(* [supertonic_voice] is another way to write the voice of a model. *)
let fields (before : Config.speech) (speech : Config.speech) =
  let text = Option.map (fun text -> Otoml.TomlString text) in
  let list routes = if routes = [] then None else Some (Otoml.TomlArray (List.map route routes)) in
  let change key render was now = if was = now then [] else [ key, render now ] in
  let models =
    if before.models = speech.models then []
    else [ "models", list speech.models; "supertonic_voice", None ] in
  change "dialect" text before.dialect speech.dialect
  @ change "direction" text before.direction speech.direction
  @ models
  @ change "backchannel_models" list before.backchannel_models speech.backchannel_models

let nothing_said : Config.speech = { dialect = None; direction = None; models = []; backchannel_models = [] }

let speaker text name speech =
  let* station = Config.of_toml text in
  let before = Option.value (List.assoc_opt name station.speech) ~default:nothing_said in
  let changes = fields before speech in
  if changes = [] then Ok text
  else
    let* document = Otoml_strings.parse text in
    let* document = Table.table Table.whole_file document in
    let table = "participants" in
    let* text =
      if Option.is_some (Table.find document table) then Ok text
      else Result.map_error Lines.refusal_message (Lines.add_table text ~path:table) in
    (* The editor finds how the file writes [speech]. A header for the speaker
       beside an inline table would give them two tables, and Otoml takes that. *)
    let edits = List.map (fun (key, value) -> Lines.render_path [ "speech"; name; key ], value) changes in
    let* text = Result.map_error Lines.nested_edit_error_message (Lines.edit_fields_in_table text ~table edits) in
    checked text

let save writes path ~was text =
  let current () =
    let* now = Radio_station_file.read path ~most:Config.most_bytes in
    if now = Some was then Ok () else Table.error "%s was changed meanwhile" path in
  let* () = current () in
  if String.equal was text then Ok ()
  else
    let check () = Result.map_error (fun why -> `Changed why) (current ()) in
    Addon_records.Writes.perform writes (fun ~fsync ->
      Addon_records.Disk.replace_checked ~fsync ~check path text)
    |> Result.map_error (function `Io_error why | `Changed why -> why)
