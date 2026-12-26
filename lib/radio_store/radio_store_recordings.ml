module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Laws = Radio_catalog_laws
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Result.Syntax
let named id = Db.text (Track.to_string id)

(* -- What the station found by itself. -- *)

type key = By_isrc of Radio_recording.isrc | By_track of Track.t

let key_to_string = function
  | By_isrc isrc -> "isrc:" ^ Radio_recording.isrc_to_string isrc
  | By_track id -> "track:" ^ Track.to_string id

let key_of_string text =
  let after prefix read = Option.bind (Text.after prefix text) read in
  let isrc code = Option.map (fun isrc -> By_isrc isrc) (Radio_recording.isrc_of_string code) in
  let track id = Option.map (fun id -> By_track id) (Result.to_option (Track.of_string id)) in
  match after "isrc:" isrc, after "track:" track with
  | Some key, _ | None, Some key -> Ok key
  | None, None -> Error (Printf.sprintf "%S names no recording" text)

let link db key ids ~at =
  let isrc = match key with
    | By_isrc isrc -> Some (Radio_recording.isrc_to_string isrc)
    | By_track _ -> None in
  let linked id =
    Database.change db
      "INSERT INTO recording_links(recording_key, track_id, isrc, resolved_at) \
       SELECT ?, id, ?, ? FROM tracks WHERE id = ? \
       ON CONFLICT(track_id) DO UPDATE SET recording_key = excluded.recording_key, \
       isrc = COALESCE(excluded.isrc, recording_links.isrc), resolved_at = excluded.resolved_at"
      [ Db.text (key_to_string key); Db.text_or_null isrc; Db.real at; Db.text id ] in
  let ids = List.sort_uniq String.compare (List.map Track.to_string ids) in
  Result.map (List.fold_left ( + ) 0) (Masc_result_list.map linked ids)

let recording db id =
  let* found =
    Database.rows db "SELECT recording_key FROM recording_links WHERE track_id = ?" [ named id ]
      (fun row -> Result.bind (Db.text_at row 0) key_of_string) in
  Ok (List.nth_opt found 0)

let in_order =
  let place at source = Printf.sprintf "WHEN '%s' THEN %d" (Track.source_to_string source) at in
  Printf.sprintf "CASE t.source %s END, t.id" (String.concat " " (List.mapi place Track.sources))

let siblings db id =
  Database.rows db
    (Printf.sprintf
       "SELECT %s FROM recording_links own JOIN recording_links other ON other.recording_key = own.recording_key \
        JOIN tracks t ON t.id = other.track_id WHERE own.track_id = ? ORDER BY %s" Tracks.columns in_order)
    [ named id ] Tracks.read

let outcome_to_string = function
  | Laws.Linked -> "resolved"
  | Laws.Alone -> "single_source"
  | Laws.Unanswered -> "error"

let outcome_of_string status =
  List.find_opt (fun outcome -> String.equal (outcome_to_string outcome) status)
    [ Laws.Linked; Laws.Alone; Laws.Unanswered ]

let asked db id outcome ~at =
  Result.map ignore
    (Database.change db
       "INSERT INTO recording_resolutions(track_id, checked_at, status) SELECT id, ?, ? FROM tracks WHERE id = ? \
        ON CONFLICT(track_id) DO UPDATE SET checked_at = excluded.checked_at, status = excluded.status"
       [ Db.real at; Db.text (outcome_to_string outcome); named id ])

let quarter_ms = 15 * 60 * 1000

let due db id ~now =
  let* found =
    Database.rows db "SELECT checked_at, status FROM recording_resolutions WHERE track_id = ?" [ named id ]
      (fun row ->
        let* at = Db.real_at row 0 in
        let* status = Db.text_at row 1 in
        match outcome_of_string status with
        | Some outcome -> Ok (at, outcome)
        | None -> Error (Printf.sprintf "%S is no answer of the other services" status)) in
  match found with
  | [] -> Ok true
  | (at, outcome) :: _ -> Ok (Laws.ask_again quarter_ms outcome (max 0 (int_of_float ((now -. at) *. 1000.))))

(* -- What may be played. -- *)

type access = {
  declared : Config.recording list;
  pins : (string * string) list;
  gone : string list;
  linked : bool;
}

let access (station : Config.t) ~current =
  let pins (recording : Config.recording) =
    List.map (fun (id, pin) -> Track.to_string id, pin) recording.local_sha256 in
  { declared = (if current then station.recordings else []); pins = List.concat_map pins station.recordings;
    gone = station.unavailable_youtube_embeds; linked = current }

type candidate = { id : Track.t; file : string option; pin : string option }

let itself access id (about : Tracks.details) =
  { id; file = about.de_file; pin = List.assoc_opt (Track.to_string id) access.pins }

let take access id (about : Tracks.details) =
  let name = Track.to_string id in
  { Laws.tk_id = name; tk_source = Track.source id; tk_seconds = about.de_seconds;
    tk_pin = List.assoc_opt name access.pins }

let taken access (kept : Tracks.kept) = take access kept.id kept.about

(* What was declared of these songs, as the catalog has it. *)
let groups db access names =
  let about_them (recording : Config.recording) =
    List.exists (fun id -> List.mem (Track.to_string id) names) recording.tracks in
  Masc_result_list.map (fun (recording : Config.recording) -> Tracks.by_ids db recording.tracks)
    (List.filter about_them access.declared)

let linked db access id = if access.linked then siblings db id else Ok []

(* The laws give back some of the takes they were given, so each has its song. *)
let candidate songs (take : Laws.take) =
  Option.map (fun (id, file) -> { id; file; pin = take.tk_pin }) (List.assoc_opt take.tk_id songs)

let song (kept : Tracks.kept) = Track.to_string kept.id, (kept.id, kept.about.de_file)

let others db access id ~seconds =
  let name = Track.to_string id in
  let* groups = groups db access [ name ] in
  let* siblings = linked db access id in
  let wanted = { Laws.tk_id = name; tk_source = Track.source id; tk_seconds = seconds; tk_pin = None } in
  let takes = List.map (taken access) in
  let songs = List.map song (List.concat groups @ siblings) in
  Ok (List.filter_map (candidate songs)
        (Laws.others access.gone wanted (List.map takes groups) (takes siblings)))

let automatic db access ~ordering ~ready asked =
  let wanted = List.map (fun (id, about) -> take access id about) asked in
  let* groups = groups db access (List.map (fun (take : Laws.take) -> take.tk_id) wanted) in
  let own (id, (about : Tracks.details)) = Track.to_string id, (id, about.de_file) in
  let songs = List.map own asked @ List.map song (List.concat groups) in
  let ready take = Option.fold ~none:false ~some:ready (candidate songs take) in
  let groups = Laws.settled wanted (List.map (List.map (taken access)) groups) in
  Masc_result_list.map (fun (id, about) ->
    let* siblings = linked db access id in
    Ok (Laws.automatic ordering access.gone ready (take access id about) groups
          (List.map (taken access) siblings))) asked
