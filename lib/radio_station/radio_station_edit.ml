module Config = Radio_station_config
module Json = Addon_records.Json
module Lines = Toml_line_editor
module Table = Radio_station_table

open Result.Syntax

type value = Flag of bool | Number of int | Text of string

(* JavaScript counts exactly up to here. *)
let largest = (1 lsl 53) - 1
let exact number = number >= -largest && number <= largest

let value item = match Table.flag_of item, Table.whole_of item, Table.text_of item with
  | Some flag, _, _ -> Some (Flag flag)
  | None, Some number, _ -> if exact number then Some (Number number) else None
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

let speaker_section text name =
  Lines.has_table text ~path:(Lines.render_path [ "participants"; "speech"; name ])

(* The editor finds how the file writes each table below [participants]. A new
   header beside an inline table would give them two tables, and Otoml takes
   that. *)
let in_participants text = function
  | [] -> Ok text
  | changes ->
    let* document = Otoml_strings.parse text in
    let* document = Table.table Table.whole_file document in
    let table = "participants" in
    let* text =
      if Option.is_some (Table.find document table) then Ok text
      else Result.map_error Lines.refusal_message (Lines.add_table text ~path:table) in
    let edits = List.map (fun (path, value) -> Lines.render_path path, value) changes in
    let* text = Result.map_error Lines.nested_edit_error_message (Lines.edit_fields_in_table text ~table edits) in
    checked text

let speaker text name speech =
  let* station = Config.of_toml text in
  let before = Option.value (List.assoc_opt name station.speech) ~default:nothing_said in
  in_participants text (List.map (fun (key, value) -> [ "speech"; name; key ], value) (fields before speech))

type role = Presenter | Guest | Reporter

let roles = [ Presenter; Guest; Reporter ]
let role_key = function Presenter -> "host" | Guest -> "panel" | Reporter -> "newsroom"

let add_person text name wanted ~credit =
  let* station = Config.of_toml text in
  let list : role -> string * string list = function
    | Presenter -> "hosts", station.hosts
    | Guest -> "panelists", station.panelists
    | Reporter -> "newsroom", station.newsroom in
  let text_value text = Otoml.TomlString text in
  let joined = List.filter_map (fun role ->
    let key, names = list role in
    if List.mem role wanted && not (List.mem name names)
    then Some ([ key ], Some (Otoml.TomlArray (List.map text_value (names @ [ name ]))))
    else None) roles in
  let credited = match credit with
    | Some credit when List.assoc_opt name station.credits <> Some credit -> [ [ "credits"; name ], Some (text_value credit) ]
    | Some _ | None -> [] in
  in_participants text (joined @ credited)

type said =
  | Start of int
  | End of int
  | About of Config.about * string
  | Host of string
  | Panel of string list

let key = function
  | Start _ -> "start_hour"
  | End _ -> "end_hour"
  | About (about, _) -> Config.about_key about
  | Host _ -> "host"
  | Panel _ -> "panelists"

let unsaid = [ Start 0; End 0 ] @ List.map (fun about -> About (about, "")) Config.abouts @ [ Host ""; Panel [] ]

(* An empty text or list stands for a key that the file leaves out. *)
let now entry said =
  let text make = Result.map make (Table.given_or "" Result.ok entry (key said))
  and hour make = Result.map make (Table.whole ~most:24 ~default:0 entry (key said)) in
  match said with
  | Start _ -> hour (fun hour -> Start hour)
  | End _ -> hour (fun hour -> End hour)
  | About (about, _) -> text (fun text -> About (about, text))
  | Host _ -> text (fun text -> Host text)
  | Panel _ -> Result.map (fun names -> Panel names) (Table.texts Result.ok entry (key said))

let in_file : said -> Lines.value = function
  | Start hour | End hour -> Lines.Int hour
  | About (_, text) | Host text -> Lines.String text
  | Panel names -> Lines.String_list names

(* The path of each channel's table and its programmes as the file has them.
   Nothing says yet that the station would load them. *)
let timetables text =
  let* document = Otoml_strings.parse text in
  let* document = Table.table Table.whole_file document in
  let programmes path (table : Table.table) =
    let* shows = Table.items table "shows" in
    let+ programmes = Masc_result_list.mapi (fun position item ->
      Table.table (Printf.sprintf "%s.shows[%d]" table.place position) item) shows in
    path, programmes in
  match Table.find document "channels" with
  | None -> Result.map (fun timetable -> [ timetable ]) (programmes [] document)
  | Some _ ->
    let* items = Table.items document "channels" in
    Masc_result_list.mapi (fun position item ->
      let* table = Table.table (Printf.sprintf "channels[%d]" position) item in
      programmes [ "channels", position ] table) items

let channels text =
  let* station = Config.of_toml text in
  let* timetables = timetables text in
  if List.compare_lengths timetables station.channels <> 0 then
    Table.error "station.toml has other channels than it says"
  else
    Ok (station, List.map2 (fun channel (_, programmes) -> channel, programmes) station.channels timetables)

type edit =
  | Change of { channel : string; start_hour : int; values : said list }
  | Remove of { channel : string; start_hour : int }
  | Add of { channel : string; values : said list }

let in_lines result =
  let* edited = Result.map_error Lines.refusal_message result in
  Option.to_result edited ~none:"write each programme below its own [[channels.shows]] header to edit it here"

let distinct values = match Json.repeated (List.map key values) with
  | Some key -> Table.error "%s is there twice" key
  | None -> Ok ()

let starts_at hour (entry : Table.table) = Option.bind (Table.find entry "start_hour") Table.whole_of = Some hour

(* A guest is booked by this number, so it cannot be another programme's. *)
let unused_index original programmes =
  let indices = List.mapi (fun position (entry : Table.table) ->
    Option.value ~default:position (Option.bind (Table.find entry "index") Table.whole_of)) in
  let used = indices original @ indices programmes in
  let rec first index = if List.mem index used then first (index + 1) else index in
  first 0

let programmes text edits =
  let* station, _ = channels text in
  let* before = timetables text in
  let channel id =
    match List.find_index (fun (channel : Config.channel) -> String.equal channel.id id) station.channels with
    | Some number -> Ok number
    | None -> Table.error "the station has no channel %s" id in
  (* Every start hour is the one in the file, whatever the others become. *)
  let place id start_hour =
    let* number = channel id in
    let path, programmes = List.nth before number in
    match List.find_index (starts_at start_hour) programmes with
    | Some position -> Ok ((number, position), path @ [ "shows", position ], List.nth programmes position)
    | None -> Table.error "no programme of %s starts at %d" id start_hour in
  let named = List.filter_map (function
    | Change { channel; start_hour; _ } | Remove { channel; start_hour } -> Some (channel, start_hour)
    | Add _ -> None) edits in
  let* () =
    if List.length (List.sort_uniq compare named) = List.length named then Ok ()
    else Error "a programme is there twice" in
  let change text = function
    | Remove _ | Add _ -> Ok text
    | Change { channel; start_hour; values } ->
      let* () = distinct values in
      let* _, path, entry = place channel start_hour in
      let* fields = Masc_result_list.map (fun said ->
        let+ now = now entry said in
        if now = said then None else Some (key said, Some (in_file said))) values in
      (match List.filter_map Fun.id fields with
       | [] -> Ok text
       | fields -> in_lines (Lines.edit_entry_at text ~path fields)) in
  let* removed = Masc_result_list.map (function
    | Change _ | Add _ -> Ok None
    | Remove { channel; start_hour } ->
      let+ position, path, _ = place channel start_hour in
      Some (position, path)) edits in
  (* The last first, so that the others keep their place. *)
  let removed = List.sort (fun (a, _) (b, _) -> compare b a) (List.filter_map Fun.id removed) in
  (* Make implicit booking numbers explicit before the removal shifts the
     positions in this channel. Leave other channels untouched. *)
  let numbered = List.mapi (fun number (path, entries) ->
    let deleted = List.filter_map (fun ((at, position), _) ->
      if at = number then Some position else None) removed in
    if deleted = [] then [] else
      List.mapi (fun position entry ->
        if List.mem position deleted || Option.is_some (Table.find entry "index") then None
        else Some (path @ [ "shows", position ], position)) entries
      |> List.filter_map Fun.id) before |> List.concat in
  let number_entry text (path, index) =
    in_lines (Lines.edit_entry_at text ~path [ "index", Some (Lines.Int index) ]) in
  let add text = function
    | Change _ | Remove _ -> Ok text
    | Add { channel = id; values } ->
      let* () = distinct values in
      let* number = channel id in
      let* now = timetables text in
      let path, programmes = List.nth now number in
      let fields = List.filter_map (fun said ->
        match said with
        | About (_, "") | Host "" | Panel [] -> None
        | Start _ | End _ | About _ | Host _ | Panel _ -> Some (key said, in_file said)) values in
      let index = unused_index (snd (List.nth before number)) programmes in
      in_lines (Lines.add_entry_at text ~path ~key:"shows" (("index", Lines.Int index) :: fields)) in
  let all step text items =
    List.fold_left (fun text item -> Result.bind text (fun text -> step text item)) (Ok text) items in
  let* text = all change text edits in
  let* text = all number_entry text numbered in
  let* text = all (fun text (_, path) -> in_lines (Lines.remove_entry_at text ~path)) text removed in
  let* text = all add text edits in
  checked text

type problem = Invalid of string | Private of string

(* Both operator desks edit station.toml. The directory, unlike the file
   replaced by rename, has a stable identity for their shared flock. *)
let with_writer path save =
  let directory = Filename.dirname path in
  try
    let fd = Fs_compat_internal.Directory_descriptor.open_root directory in
    Fun.protect ~finally:(fun () -> Unix.close fd) (fun () ->
      let* () =
        try Ok (Fs_compat_internal.Stage_flock.lock_exclusive_fd fd ~path:directory)
        with Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) ->
          Error (Invalid "Another station edit is in progress") in
      let held = Unix.fstat fd in
      let current expected =
        let* now = Radio_station_file.read path ~most:Config.most_bytes in
        let parent = Unix.lstat directory in
        if now = Some expected && parent.st_kind = Unix.S_DIR &&
           held.st_dev = parent.st_dev && held.st_ino = parent.st_ino
        then Ok () else Table.error "%s was changed meanwhile" path in
      save (fun expected -> Result.map_error (fun why -> Private why) (current expected)))
  with Unix.Unix_error (error, _, _) -> Error (Private (Unix.error_message error))

let save ?(guard = fun () -> Ok ()) writes path ~was text =
  with_writer path (fun current ->
    let* () = current was in
    if String.equal was text then guard ()
    else
      let matches expected () =
        let check = let* () = current expected in guard () in
        Result.map_error (fun why -> `Changed why) check in
      Addon_records.Disk.publish_checked writes ~check:(matches was) ~verify:(matches text) path text
      |> Result.map_error (function `Io_error why -> Private why | `Changed problem -> problem))
