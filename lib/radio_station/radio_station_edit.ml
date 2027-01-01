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

type said = About of Config.about * string | Host of string | Panel of string list

let key = function About (about, _) -> Config.about_key about | Host _ -> "host" | Panel _ -> "panelists"
let unsaid = List.map (fun about -> About (about, "")) Config.abouts @ [ Host ""; Panel [] ]

(* An empty text or list stands for a key that the file leaves out. *)
let now entry said =
  let text make = Result.map make (Table.given_or "" Result.ok entry (key said)) in
  match said with
  | About (about, _) -> text (fun text -> About (about, text))
  | Host _ -> text (fun text -> Host text)
  | Panel _ -> Result.map (fun names -> Panel names) (Table.texts Result.ok entry (key said))

(* Each channel, with the path of its table and its programmes as the file has them. *)
let channels text =
  let* station = Config.of_toml text in
  let* document = Otoml_strings.parse text in
  let* document = Table.table Table.whole_file document in
  let entry place position item = Table.table (Printf.sprintf "%s.shows[%d]" place position) item in
  let programmes (table : Table.table) =
    let* shows = Table.items table "shows" in
    Masc_result_list.mapi (entry table.place) shows in
  let* tables = match Table.find document "channels" with
    | None -> Ok [ [], document ]
    | Some _ ->
      let* items = Table.items document "channels" in
      Masc_result_list.mapi (fun position item ->
        let+ table = Table.table (Printf.sprintf "channels[%d]" position) item in
        [ "channels", position ], table) items in
  if List.compare_lengths tables station.channels <> 0 then Table.error "station.toml has other channels than it says"
  else
    let+ channels = Masc_result_list.map (fun ((channel : Config.channel), (path, table)) ->
      let+ programmes = programmes table in
      channel, path, programmes) (List.combine station.channels tables) in
    station, channels

let starts_at hour (entry : Table.table) = Option.bind (Table.find entry "start_hour") Table.whole_of = Some hour

let programme text ~channel:id ~start_hour values =
  let* (_ : Config.t), channels = channels text in
  let found = List.find_map (fun ((channel : Config.channel), path, programmes) ->
    if not (String.equal channel.id id) then None
    else
      Option.map (fun (position, entry) -> path @ [ "shows", position ], entry)
        (List.find_opt (fun (_, entry) -> starts_at start_hour entry)
           (List.mapi (fun position entry -> position, entry) programmes))) channels in
  match found, Json.repeated (List.map key values) with
  | None, _ -> Table.error "no programme of %s starts at %d" id start_hour
  | Some _, Some key -> Table.error "%s is there twice" key
  | Some (path, entry), None ->
    let edit said =
      let+ now = now entry said in
      if now = said then None
      else
        let written = match said with
          | About (_, text) | Host text -> Lines.String text
          | Panel names -> Lines.String_list names in
        Some (key said, Some written) in
    let* edits = Masc_result_list.map edit values in
    (match List.filter_map Fun.id edits with
     | [] -> Ok text
     | edits ->
       let* edited = Result.map_error Lines.refusal_message (Lines.edit_entry_at text ~path edits) in
       (match edited with
        | Some text -> checked text
        | None -> Error "write each programme below its own [[channels.shows]] header to edit it here"))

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
