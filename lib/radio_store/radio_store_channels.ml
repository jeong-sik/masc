module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Laws = Radio_schedule_laws
module Lineup = Radio_station.Lineup

open Result.Syntax

(* A row becomes the table that a person would write for it, so there is one
   reader for both. An empty column is a key that is left out. *)

let text row column = Result.map (fun value -> Some (Otoml.TomlString value)) (Db.text_at row column)
let text_or_null row column =
  Result.map (Option.map (fun value -> Otoml.TomlString value)) (Db.text_or_null_at row column)
let whole row column = Result.map (fun value -> Some (Otoml.TomlInteger value)) (Db.number_at row column)
let flag row column = Result.map (fun value -> Some (Otoml.TomlBoolean (value <> 0))) (Db.number_at row column)

let names row column =
  Result.map (fun names -> Some (Otoml.TomlArray (List.map (fun name -> Otoml.TomlString name) names)))
    (Radio_store_column.texts_at row column)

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

let number_of flag = Db.number (Bool.to_int flag)

let pop_up_rows db read =
  Database.rows db
    (Printf.sprintf "SELECT %s FROM dynamic_channels ORDER BY updated_at, id" (selected pop_up_columns)) []
    read

let read_pop_up row =
  let* entry = entry pop_up_columns row in
  Lineup.pop_up entry

let pop_ups db = pop_up_rows db read_pop_up

let open_pop_up db (channel : Lineup.pop_up) ~at =
  let* panelists = Radio_store_column.texts channel.panelists in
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

let timetable_size db id =
  let* counts =
    Database.rows db "SELECT count(*) FROM channel_slots WHERE channel_id = ?" [ Db.text id ]
      (fun row -> Db.number_at row 0) in
  Db.only counts

let programme_rows ?except db read =
  let where, args = match except with
    | None -> "", []
    | Some id -> " WHERE channel_id <> ?", [ Db.text id ] in
  Database.rows db
    (Printf.sprintf "SELECT channel_id, %s FROM channel_slots%s ORDER BY channel_id, start_hour"
       (selected programme_columns) where) args read

let programme_for id row =
  let+ programme = entry ~from:1 programme_columns row in
  id, programme

let read_programme row =
  let* id = Db.text_at row 0 in
  programme_for id row

let timetables_of_programmes programmes =
  let ids = List.sort_uniq String.compare (List.map fst programmes) in
  Masc_result_list.map (fun id ->
    let own = List.filter_map (fun (channel, programme) ->
      if String.equal channel id then Some programme else None) programmes in
    let* timetable = Lineup.timetable id own in
    Ok (id, timetable)) ids

let timetables ?except db =
  let* programmes = programme_rows ?except db read_programme in
  timetables_of_programmes programmes

let set_timetable db id timetable ~at =
  let* (_ : int) = clear_timetable db id in
  Masc_result_list.iter (fun (show : Config.programme Laws.show) ->
    let about = show.sh_about in
    let* panelists = Radio_store_column.texts show.sh_panel in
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

type trouble = Records of string | Incompatible of string

let assemble db station =
  let records result = Result.map_error (fun why -> Records why) result in
  let merge result = Result.map_error (fun why -> Incompatible why) result in
  let* pop_ups = records (pop_ups db) in
  let* station = merge (Lineup.with_pop_ups station pop_ups) in
  let* timetables = records (timetables db) in
  merge (Lineup.with_timetables station timetables)

let on_air db station =
  Result.map_error (function Records why | Incompatible why -> why) (assemble db station)

let for_listener db ~current ~active =
  (* Finish both reads before decoding. A bad row must never hide a later
     SQLite failure, including one in the other group. *)
  let* channels = pop_up_rows db Result.ok in
  let* slots = programme_rows db Result.ok in
  let pop_ups = Masc_result_list.map read_pop_up channels in
  let open_channels station = Result.bind pop_ups (Lineup.with_pop_ups station) in
  let retime (station : Config.t) =
    (* The candidate and the last accepted roster can have different
       channels. Select the slots of this roster before decoding their
       programmes, as the station does when applying its live schedule. *)
    let active_slot row =
      let* id = Db.text_at row 0 in
      if List.exists (fun (channel : Config.channel) -> String.equal channel.id id) station.channels
      then Result.map Option.some (programme_for id row)
      else Ok None in
    let* selected = Masc_result_list.map active_slot slots in
    let* timetables = timetables_of_programmes (List.filter_map Fun.id selected) in
    Lineup.with_timetables station timetables in
  let updated =
    let* base = current in
    let* station = open_channels base in
    retime station in
  match updated with
  | Ok _ -> updated
  | Error _ ->
    let+ base = active () in
    let if_valid apply station =
      match apply station with Ok changed -> changed | Error _ -> station in
    base |> if_valid open_channels |> if_valid retime
