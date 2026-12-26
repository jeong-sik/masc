module Channels = Radio_store_channels
module Command = Radio_store_command
module Config = Radio_station.Config
module Database = Radio_store_database
module Laws = Radio_schedule_laws
module Lineup = Radio_station.Lineup
module Table = Radio_station.Table
module Text = Radio_station.Text

open Result.Syntax

type change =
  | Open of Lineup.pop_up
  | Set of string * Lineup.timetable
  | Clear of string

type request = Status | Reload | Change of change

let invalid result =
  Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason }) result

let channel_id fields = invalid (Table.required Text.slug fields "channel_id")

let panelists names =
  if List.length names <= 16 then Ok ()
  else Command.refused "invalid_input" "panelists must be a list of at most 16 handles"

let opening (fields : Table.table) id =
  let named (key, _) = List.mem key Lineup.opening_fields in
  let properties = ("id", Otoml.TomlString id) :: List.filter named fields.fields in
  let* candidate = invalid (Lineup.opening (Otoml.TomlTable properties)) in
  match candidate with
  | Invalid_hours _ -> Command.refused "invalid_hours" "start_hour must be < end_hour"
  | Valid channel ->
    let+ () = panelists channel.panelists in
    Open channel

let set fields id =
  let* entries = invalid (Table.items fields "slots") in
  if List.is_empty entries || List.length entries > 24 then
    Command.refused "invalid_input" "set_schedule takes between one and 24 programmes"
  else
    let* shows = invalid (Lineup.timetable id entries) in
    let+ () = Masc_result_list.iter (fun (show : _ Laws.show) -> panelists show.sh_panel) shows in
    Set (id, shows)

let request args =
  let* value = invalid (Table.of_json args) in
  let* fields = invalid (Table.table "radio_configure" value) in
  let* () = invalid (Table.only ("action" :: "channel_id" :: "delivery_id" :: "slots" :: Lineup.opening_fields) fields) in
  let* action = invalid (Table.required Result.ok fields "action") in
  if Option.is_some (Table.find fields "delivery_id") then
    Command.refused "invalid_fields" "Only redispatch_reserve accepts delivery_id"
  else
    match action with
    | "status" -> Ok Status
    | "reload" -> Ok Reload
    | "open_channel" -> let* id = channel_id fields in let+ edit = opening fields id in Change edit
    | "set_schedule" -> let* id = channel_id fields in let+ edit = set fields id in Change edit
    | "clear_schedule" -> let+ id = channel_id fields in Change (Clear id)
    | _ -> Command.refused "invalid_action" "Expected status, reload, open_channel, set_schedule or clear_schedule"

let text s = `String s
let names xs = `List (List.map text xs)

let opened (ch : Lineup.pop_up) at =
  let host = Option.fold ~none:`Null ~some:text ch.host in
  `Assoc [ "opened", `Assoc
    [ "id", text ch.id; "name", text ch.name; "frequency", text ch.frequency; "description", text ch.description;
      "host", host; "title", text ch.title; "start_hour", `Int ch.start_hour; "end_hour", `Int ch.end_hour;
      "concept", text ch.concept; "topic", text ch.topic; "sound", text ch.sound; "panelists", names ch.panelists;
      "enabled", `Bool ch.enabled; "updated_at", `Float at ] ]

(* The operator sees what was saved, including the original indices and
   explicit hosts. A missing host can still inherit the channel's default
   when the timetable is put on air. *)
let slot (show : Config.programme Laws.show) =
  let about = show.sh_about in
  let field key value = if String.equal value "" then [] else [ key, text value ] in
  let given key = Option.fold ~none:[] ~some:(field key) in
  let flag key yes = if yes then [ key, `Bool true ] else [] in
  `Assoc
    ([ "index", `Int about.index; "start_hour", `Int show.sh_start; "end_hour", `Int show.sh_end;
       "title", text about.title; "panelists", names show.sh_panel ]
     @ given "host" show.sh_host @ given "credit" about.credit
     @ field "concept" about.concept @ field "topic" about.topic @ field "sound" about.sound
     @ flag "review_music_breaks" about.review_music_breaks @ given "music_editor" about.music_editor
     @ flag "review_panel_sources" about.review_panel_sources
     @ if show.sh_reads then [ "format", text "reading" ] else [])

let target = function
  | Open ch -> ch.id, Laws.Open_channel
  | Set (id, _) -> id, Laws.Set_schedule
  | Clear id -> id, Laws.Clear_schedule

let find (station : Config.t) id =
  List.find_opt (fun (ch : Config.channel) -> String.equal ch.id id) station.channels

let with_channel request pop_ups =
  match request with
  | Set _ | Clear _ -> pop_ups
  | Open ch ->
    let entries = List.map (fun (known : Lineup.pop_up) -> known.id, known) pop_ups in
    List.map snd (Laws.without_channel ch.id entries) @ [ ch ]

let proposed db base request =
  let id, edit = target request in
  let* pop_ups = Command.failed (Channels.pop_ups db) in
  let* station = invalid (Lineup.with_pop_ups base (with_channel request pop_ups)) in
  (* Do not require the rows being retired to decode. A bad row must
     neither prevent its own repair nor hide problems on other channels. *)
  let* except, before = match request with
    | Open _ -> Ok (None, 0)
    | Set _ -> Ok (Some id, 0)
    | Clear _ ->
      let+ count = Command.failed (Channels.timetable_size db id) in
      Some id, count in
  if not (Laws.target edit (Option.is_some (find station id)) (before > 0))
  then Command.refused "invalid_input" ("there is no channel " ^ id)
  else
    let* tables = Command.failed (Channels.timetables ?except db) in
    let changes = match request with
      | Open _ -> tables
      | Set (_, shows) -> Laws.replacing id (Some shows) tables
      | Clear _ -> Laws.replacing id None tables in
    let* after = invalid (Lineup.with_timetables station changes) in
    let* () = match request, find after id with
      | Set _, Some channel -> invalid (Config.check_editors ~newsroom:after.newsroom channel)
      | Set _, None -> Error (Command.Failed "a channel disappeared while replacing its timetable")
      | (Open _ | Clear _), _ -> Ok () in
    Ok before

let response ~now ~before = function
  | Open ch -> opened ch now
  | Set (id, shows) -> `Assoc [ "channel_id", text id; "slots", `List (List.map slot shows) ]
  | Clear id -> `Assoc [ "channel_id", text id; "cleared_slots", `Int before ]

let save writer ~at ~before = function
  | Open ch -> Channels.open_pop_up writer ch ~at
  | Set (id, shows) -> Channels.set_timetable writer id shows ~at
  | Clear id ->
    let* removed = Channels.clear_timetable writer id in
    if removed = before then Ok () else Error "the timetable changed while it was being cleared"

let invoke db ~load ~now ~fits ~mark_effect request =
  Command.in_one_piece db ~now (fun writer ~now ->
    let* base = Command.failed (load ()) in
    let* before = proposed (Database.reading writer) base request in
    let page = response ~now ~before request in
    if not (fits page) then Command.refused "response_too_large" "The saved schedule would not fit in one reply"
    else (
      mark_effect ();
      let+ () = Command.failed (save writer ~at:now ~before request) in
      page))
