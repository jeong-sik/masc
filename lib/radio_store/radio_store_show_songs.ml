module Briefs = Radio_store_briefs
module Command = Radio_store_command
module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Json = Addon_records.Json
module Laws = Radio_briefs_laws
module Shows = Radio_store_shows
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Result.Syntax

type song = { id : string; reason : string }
type request = { channel : string; start : int; revision : string; songs : song list }

let song fields =
  let* () = Fields.only [ "track_id"; "reason" ] fields in
  let plain key most = Result.bind (Fields.need Fields.as_text key fields) (Text.plain ~most) in
  let* id = plain "track_id" 128 in
  let+ reason = plain "reason" 160 in
  { id; reason }

let songs key = function
  | `List entries when List.compare_length_with entries 20 <= 0 ->
    let* songs = Masc_result_list.map (Fields.as_object song key) entries in
    (match Json.repeated (List.map (fun song -> song.id) songs) with
     | Some _ -> Error "Name each song once"
     | None -> Ok songs)
  | `List _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null | `String _ | `Assoc _ ->
    Error "Send songs as a list of at most 20"

let fields args =
  let* () = Fields.only [ "action"; "channel"; "slot_start"; "brief_revision"; "songs" ] args in
  let* action = Fields.need Fields.as_text "action" args in
  let* () = if String.equal action "choose_songs" then Ok () else Error "Expected choose_songs" in
  let* channel = Result.bind (Fields.need Fields.as_text "channel" args) Text.slug in
  let* start = Fields.need Fields.as_whole "slot_start" args in
  (* Leave room for the last local midnight the station can represent. *)
  let* () = if start >= 0 && start <= 253402128000 then Ok () else Error "Invalid slot_start" in
  let* revision = Fields.need Fields.as_text "brief_revision" args in
  let* () =
    if Json.is_blank revision || String.contains revision '\000' || List.compare_length_with (Text.scalars revision) 64 > 0
    then Error "Invalid brief_revision" else Ok () in
  let+ songs = Fields.need songs "songs" args in
  { channel; start; revision; songs }

let request args =
  Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason })
    (Fields.as_object fields "choose_songs" args)

type choice = { song : song; artist : string; title : string; author : string }

let listed db ~channel ~start (also, value) columns read =
  Database.rows db
    ("SELECT " ^ columns ^ " FROM show_songs c JOIN tracks t ON t.id = c.track_id \
      WHERE c.channel = ? AND c.slot_start = ? AND " ^ also ^ " = ? ORDER BY c.position")
    [ Db.text channel; Db.number start; value ] read

let of_show db (slot : Briefs.slot) =
  listed db ~channel:slot.channel ~start:slot.start ("c.programme", Db.text slot.name)

let wanted db slot = of_show db slot "c.track_id" (fun row -> Db.text_at row 0)

type ready = Database.t -> Config.t -> channel:string -> now:float -> (Track.t list, string) result

let song_fields { song; artist; title; author } =
  [ "track_id", `String song.id; "artist", `String artist; "title", `String title;
    "reason", `String song.reason; "chosen_by", `String author ]

let describe db station ~channel ~(ready : ready) ~now choices =
  let+ free = if List.is_empty choices then Ok [] else ready db station ~channel ~now in
  let free = List.map Track.to_string free in
  List.map (fun choice ->
    `Assoc (song_fields choice @ [ "plays_without_a_presenter", `Bool (List.mem choice.song.id free) ])) choices

let choice row =
  let* id = Db.text_at row 0 in
  let* artist = Db.text_at row 1 in
  let* title = Db.text_at row 2 in
  let* reason = Db.text_at row 3 in
  let+ author = Db.text_at row 4 in
  { song = { id; reason }; artist; title; author }

let choice_columns = "c.track_id, t.artist, t.title, c.reason, c.chosen_by"
let selection db slot = of_show db slot choice_columns choice
let shown choices = List.map (fun choice -> `Assoc (song_fields choice)) choices
let for_show db slot = Result.map shown (selection db slot)

let for_hours db ~channel ~start ~past =
  Result.map shown (listed db ~channel ~start ("c.slot_end", Db.number past) choice_columns choice)

let for_editor db station (slot : Briefs.slot) ~ready ~now =
  let* choices = selection db slot in
  describe db station ~channel:slot.channel ~ready ~now choices

let choices db ~author songs =
  let ids = List.map (fun song -> song.id) songs in
  let parsed = List.filter_map (fun id -> Result.to_option (Track.of_string id)) ids in
  let* tracks = Command.failed (Tracks.by_ids db parsed) in
  let usable (track : Tracks.kept) =
    if Radio_catalog_laws.reserve_source (Track.source track.id)
    then Some (Track.to_string track.id, track.about) else None in
  let catalog = List.filter_map usable tracks in
  match Laws.unavailable (fun id -> List.mem_assoc id catalog) ids with
  | _ :: _ as missing ->
    Command.refused "unavailable_recording" ("radio_search did not return " ^ String.concat ", " missing)
  | [] ->
    Masc_result_list.map (fun song ->
      let+ details = Option.to_result (List.assoc_opt song.id catalog)
          ~none:(Command.Failed "the recording disappeared from the catalogue") in
      { song; artist = details.de_artist; title = details.de_title; author }) songs

let same_choice left right =
  String.equal left.song.id right.song.id
  && String.equal left.song.reason right.song.reason
  && String.equal left.author right.author

let replace writer (slot : Briefs.slot) ~at choices =
  let* (_ : int) =
    Database.change writer "DELETE FROM show_songs WHERE channel = ? AND slot_start = ?"
      [ Db.text slot.channel; Db.number slot.start ] in
  let insert position { song; author; _ } =
    let+ (_ : int) = Database.change writer
      "INSERT INTO show_songs(channel, slot_start, position, slot_end, programme, track_id, reason, chosen_by, chosen_at) \
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)"
      [ Db.text slot.channel; Db.number slot.start; Db.number position; Db.number slot.past; Db.text slot.name;
        Db.text song.id; Db.text song.reason; Db.text author; Db.real at ] in
    () in
  Result.map ignore (Masc_result_list.mapi insert choices)

let invoke db ~load ~outputs ~ready ~actor ~now ~fits ~mark_effect request =
  Command.in_one_piece db ~now (fun writer ~now ->
    let db = Database.reading writer in
    let* base = Command.failed (load ()) in
    let* station = Command.failed (Radio_store_channels.on_air db base) in
    let channel = request.channel in
    let* work = Shows.open_to_edit db station ~channel ~start:request.start ~outputs ~actor ~now in
    if not (String.equal work.revision request.revision) then
      Command.refused "stale_brief" "Read the current brief and its song list before editing"
    else
      let* chosen = choices db ~author:(Option.value actor ~default:"operator") request.songs in
      let* previous = Command.failed (selection db work.show.slot) in
      let* rows = Command.failed (describe db station ~channel ~ready ~now chosen) in
      let page = `Assoc [ "channel", `String channel; "slot_start", `Int request.start;
                          "programme", `String work.show.programme.sh_about.title;
                          "song_list", `List rows ] in
      if not (fits page) then Command.refused "response_too_large" "The song list would not fit in one reply"
      else if List.equal same_choice previous chosen then Ok page
      else begin
        mark_effect ();
        let+ () = Command.failed (replace writer work.show.slot ~at:now chosen) in
        page
      end)
