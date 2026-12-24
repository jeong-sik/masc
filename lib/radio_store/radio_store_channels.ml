module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Json = Addon_records.Json
module Laws = Radio_schedule_laws
module Lineup = Radio_station.Lineup

let ( let* ) = Result.bind

(* A row becomes the table that a person would write for it, so there is one
   reader for both. An empty column is a key that is left out. *)

let text row column = Result.map (fun value -> Some (Otoml.TomlString value)) (Db.text_at row column)
let text_or_null row column = Result.map (Option.map (fun value -> Otoml.TomlString value)) (Db.text_or_null_at row column)
let whole row column = Result.map (fun value -> Some (Otoml.TomlInteger value)) (Db.number_at row column)
let flag row column = Result.map (fun value -> Some (Otoml.TomlBoolean (value <> 0))) (Db.number_at row column)

let names row column =
  let* written = Db.text_at row column in
  let* names = Json.of_string written in
  let not_names = Error "a channel's panel is not a list of names" in
  let name = function
    | `String name -> Ok (Otoml.TomlString name)
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> not_names in
  match names with
  | `List names -> Result.map (fun names -> Some (Otoml.TomlArray names)) (Masc_result_list.map name names)
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ -> not_names

(* The columns of a table, each with its key and how it is read. *)
let selected columns = String.concat ", " (List.map (fun (column, _, _) -> column) columns)

let entry ?(from = 0) columns row =
  let* fields = Masc_result_list.mapi (fun position (_, key, read) ->
    Result.map (Option.map (fun value -> key, value)) (read row (from + position))) columns in
  Ok (Otoml.TomlTable (List.filter_map Fun.id fields))

let pop_up_columns =
  [ "id", "id", text; "name", "name", text; "frequency", "frequency", text; "description", "description", text;
    "host", "host", text_or_null; "title", "title", text; "start_hour", "start_hour", whole;
    "end_hour", "end_hour", whole; "concept", "concept", text; "topic", "topic", text; "sound", "sound", text;
    "panelists_json", "panelists", names; "enabled", "enabled", flag ]

let programme_columns =
  [ "slot_index", "index", whole; "start_hour", "start_hour", whole; "end_hour", "end_hour", whole;
    "title", "title", text; "host", "host", text_or_null; "credit", "credit", text_or_null;
    "concept", "concept", text; "topic", "topic", text; "sound", "sound", text;
    "panelists_json", "panelists", names; "review_music_breaks", "review_music_breaks", flag;
    "music_editor", "music_editor", text_or_null; "review_panel_sources", "review_panel_sources", flag;
    "format", "format", text ]

let written names =
  Result.map (fun text -> Db.text text)
    (Result.map_error Json.describe
       (Json.dumps ~sort_keys:false ~separators:Json.Spaced ~allow_nan:false
          (`List (List.map (fun name -> `String name) names))))

let number_of flag = Db.number (Bool.to_int flag)

let pop_ups db =
  Database.rows db
    (Printf.sprintf "SELECT %s FROM dynamic_channels ORDER BY updated_at, id" (selected pop_up_columns)) []
    (fun row ->
      let* entry = entry pop_up_columns row in
      Lineup.pop_up entry)

let open_pop_up db (channel : Lineup.pop_up) ~at =
  let* panelists = written channel.panelists in
  Result.map ignore
    (Database.change db
       "INSERT INTO dynamic_channels(id, name, frequency, description, host, title, start_hour, end_hour, concept, \
        topic, sound, panelists_json, enabled, updated_at) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) \
        ON CONFLICT(id) DO UPDATE SET name = excluded.name, frequency = excluded.frequency, \
        description = excluded.description, host = excluded.host, title = excluded.title, \
        start_hour = excluded.start_hour, end_hour = excluded.end_hour, concept = excluded.concept, \
        topic = excluded.topic, sound = excluded.sound, panelists_json = excluded.panelists_json, \
        enabled = excluded.enabled, updated_at = excluded.updated_at"
       [ Db.text channel.id; Db.text channel.name; Db.text channel.frequency; Db.text channel.description;
         Db.text_or_null channel.host; Db.text channel.title; Db.number channel.start_hour;
         Db.number channel.end_hour; Db.text channel.concept; Db.text channel.topic; Db.text channel.sound; panelists;
         number_of channel.enabled; Db.real at ])

let clear_timetable db id = Database.change db "DELETE FROM channel_slots WHERE channel_id = ?" [ Db.text id ]

let close_pop_up db id =
  let* (_ : int) = clear_timetable db id in
  Result.map (fun closed -> closed > 0)
    (Database.change db "DELETE FROM dynamic_channels WHERE id = ?" [ Db.text id ])

let timetables db =
  let* programmes =
    Database.rows db
      (Printf.sprintf "SELECT channel_id, %s FROM channel_slots ORDER BY channel_id, start_hour"
         (selected programme_columns)) []
      (fun row ->
        let* id = Db.text_at row 0 in
        let* programme = entry ~from:1 programme_columns row in
        Ok (id, programme)) in
  let ids = List.sort_uniq String.compare (List.map fst programmes) in
  Masc_result_list.map (fun id ->
    let own = List.filter_map (fun (channel, programme) ->
      if String.equal channel id then Some programme else None) programmes in
    let* timetable = Lineup.timetable id own in
    Ok (id, timetable)) ids

let set_timetable db id timetable ~at =
  let* (_ : int) = clear_timetable db id in
  Masc_result_list.iter (fun (show : Config.programme Laws.show) ->
    let about = show.sh_about in
    let* panelists = written show.sh_panel in
    Result.map ignore
      (Database.change db
         "INSERT INTO channel_slots(channel_id, slot_index, start_hour, end_hour, title, host, credit, concept, \
          topic, sound, panelists_json, review_music_breaks, review_panel_sources, updated_at, format, music_editor) \
          VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
         [ Db.text id; Db.number about.index; Db.number show.sh_start; Db.number show.sh_end; Db.text about.title;
           Db.text_or_null show.sh_host; Db.text_or_null about.credit; Db.text about.concept; Db.text about.topic;
           Db.text about.sound; panelists; number_of about.review_music_breaks; number_of about.review_panel_sources;
           Db.real at; Db.text (if show.sh_reads then "reading" else "hosted"); Db.text_or_null about.music_editor ]))
    timetable

let on_air db station =
  let* pop_ups = pop_ups db in
  let* station = Lineup.with_pop_ups station pop_ups in
  let* timetables = timetables db in
  Lineup.with_timetables station timetables
