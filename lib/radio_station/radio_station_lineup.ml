module Config = Radio_station_config
module Laws = Radio_schedule_laws
module Table = Radio_station_table
module Text = Radio_station_text

type pop_up = {
  id : string;
  name : string;
  frequency : string;
  description : string;
  host : string option;
  title : string;
  start_hour : int;
  end_hour : int;
  concept : string;
  topic : string;
  sound : string;
  panelists : string list;
  enabled : bool;
}

type timetable = Config.programme Laws.show list

open Result.Syntax
let plain most = Text.plain ~most

let opening_fields =
  [ "name"; "frequency"; "description"; "host"; "title"; "start_hour"; "end_hour"; "concept"; "topic";
    "sound"; "panelists" ]

type opening = Valid of pop_up | Invalid_hours of string

let read_opening ~stored value =
  let* entry = Table.table "channel" value in
  let* () = Table.only ("id" :: "enabled" :: opening_fields) entry in
  (* Previously saved rows contain empty placeholders. An explicit
     operator argument still has to be nonempty. *)
  let optional read key = if stored then Table.filled read entry key else Table.given read entry key in
  let words most key = Result.map (Option.value ~default:"") (optional (plain most) key) in
  let* id = Table.required Text.slug entry "id" in
  let* name = Table.required (plain 80) entry "name" in
  let* frequency = optional (plain 24) "frequency" in
  let* frequency = match frequency with
    | Some frequency -> Ok frequency
    | None -> Result.map_error (fun reason -> "channel.frequency " ^ reason) (plain 24 (String.uppercase_ascii id)) in
  let* description = words 180 "description" in
  let* host = optional Text.handle "host" in
  let* title = words 120 "title" in
  let* start_hour = Table.whole ~most:23 ~default:0 entry "start_hour" in
  let* end_hour = Table.whole ~least:1 ~most:24 ~default:24 entry "end_hour" in
  let* concept = words 160 "concept" in
  let* topic = words 240 "topic" in
  let* sound = words 120 "sound" in
  let* panelists = Table.texts Text.handle entry "panelists" in
  let* enabled = Table.flag ~default:true entry "enabled" in
  if start_hour >= end_hour then Ok (Invalid_hours id)
  else
    Ok (Valid { id; name; frequency; description; host; title; start_hour; end_hour; concept; topic; sound;
                panelists; enabled })

let opening = read_opening ~stored:false

let pop_up value =
  let* found = read_opening ~stored:true value in
  match found with
  | Valid channel -> Ok channel
  | Invalid_hours id -> Table.error "channel %s ends before it starts" id

let whole_day pop_up = pop_up.start_hour = 0 && pop_up.end_hour = 24

let programme pop_up : Config.programme Laws.show option =
  if whole_day pop_up && pop_up.panelists = []
     && List.for_all (String.equal "") [ pop_up.title; pop_up.concept; pop_up.topic; pop_up.sound ]
  then None
  else
    let title = if String.equal pop_up.title "" then pop_up.name else pop_up.title in
    let sh_about : Config.programme =
      { index = 0; title; credit = None; concept = pop_up.concept; topic = pop_up.topic; audience = ""; aim = "";
        direction = ""; sound = pop_up.sound; lens = ""; review_music_breaks = false; review_panel_sources = false;
        music_editor = None } in
    Some { sh_start = pop_up.start_hour; sh_end = pop_up.end_hour; sh_reads = false; sh_host = pop_up.host;
           sh_panel = pop_up.panelists; sh_about }

let channel pop_up : Config.channel =
  { id = pop_up.id; name = pop_up.name; frequency = pop_up.frequency; description = pop_up.description;
    brief_editor = None; pop_up = true; air = Laws.popped_up pop_up.enabled pop_up.host (programme pop_up) }

(* What the station's records keep of a programme. *)
let kept =
  [ "index"; "start_hour"; "end_hour"; "title"; "host"; "credit"; "concept"; "topic"; "sound"; "panelists";
    "review_music_breaks"; "music_editor"; "review_panel_sources"; "format" ]

let timetable id entries =
  let known entry =
    let* entry = Table.table id entry in
    Table.only kept entry in
  let* () = Masc_result_list.iter known entries in
  Config.programmes ~default_host:None id entries

let with_pop_ups (station : Config.t) pop_ups =
  Config.with_channels station (station.channels @ List.map channel pop_ups)

let with_timetables (station : Config.t) timetables =
  let timed (channel : Config.channel) =
    let timetable = Option.value (List.assoc_opt channel.id timetables) ~default:[] in
    { channel with air = Laws.retimed timetable channel.air } in
  Config.with_channels station (List.map timed station.channels)
