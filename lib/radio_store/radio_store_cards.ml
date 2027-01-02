module Column = Radio_store_column
module Credits = Radio_store_credits
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Laws = Radio_notes_laws
module Notes = Radio_store_notes
module Text = Radio_station.Text
module Track = Radio_station.Track

open Result.Syntax

type song = {
  video : string option;
  code : Radio_recording.isrc option;
}

let song ~video ~code =
  let+ video = match video with
    | None -> Ok None
    | Some id -> Result.map Option.some (Text.video_id id) in
  { video; code }

type track = {
  id : Track.t;
  artist : string;
  title : string;
  song : song;
}

(* A link can give a recording number to an upload without one.
   Prefer the actual video being played to another of the same work. *)
let columns =
  "t.id,t.artist,t.title,COALESCE(l.isrc,t.isrc), \
   CASE WHEN t.source='youtube' THEN t.id ELSE \
     (SELECT MIN(o.track_id) FROM recording_links o JOIN tracks y ON y.id=o.track_id \
      WHERE o.recording_key=l.recording_key AND y.source='youtube') END"

let links = " LEFT JOIN recording_links l ON l.track_id=t.id "

let track row =
  let* id = Result.bind (Db.text_at row 0) Track.of_string in
  let* artist = Db.text_at row 1 in
  let* title = Db.text_at row 2 in
  let* number = Db.text_or_null_at row 3 in
  let* video = Db.text_or_null_at row 4 in
  let code = Option.bind number Radio_recording.isrc_of_string in
  let+ song = song ~video ~code in
  { id; artist; title; song }

let tracks db ids =
  let* ids = Column.texts (List.map Track.to_string ids) in
  Database.rows db
    ("SELECT " ^ columns ^ " FROM json_each(?) ids CROSS JOIN tracks t ON t.id=ids.value" ^ links ^
     "ORDER BY ids.key")
    [ ids ] track

let scheduled db ~now =
  let songs from condition values =
    Database.rows db
      ("SELECT " ^ columns ^ " FROM " ^ from ^ " JOIN tracks t ON t.id=s.track_id" ^ links ^ condition)
      values (fun row -> Result.map (fun track -> track.song) (track row)) in
  let* playing = songs "segments s"
      "WHERE s.status IN ('queued','playing') AND s.kind='track' \
       ORDER BY s.status='playing' DESC,s.created_at,s.rowid" [] in
  let+ listed = songs "show_songs s"
      "WHERE s.slot_end>? ORDER BY s.slot_start,s.position,s.channel" [ Db.real now ] in
  playing @ listed

let name : Laws.state -> string = function
  | Ready -> "ready"
  | No_notes -> "none"
  | No_number -> "no_number"
  | Looking_up -> "looking_up"
  | Not_looked_up -> "not_looked_up"
  | Unreadable -> "unreadable"

type card = { state : Laws.state; material : Fields.fields }

let card shelf ~now ~activity ~whole song =
  let empty seen = { state = Laws.state_of seen; material = [] } in
  match song.code with
  | None -> empty Unnumbered
  | Some code ->
    (* An unreadable cache must not prevent speech or script review.
       A station query failure, on the other hand, is not a cache miss. *)
    match Notes.read shelf ~now (Credits.read ~whole code) with
    | Error _ -> empty Broken
    | Ok (missing, material) ->
      let seen =
        if missing then Laws.Partial (activity song)
        else Laws.Complete (not (List.is_empty material)) in
      { state = Laws.state_of seen; material }

let fields { state; material } =
  let contents = match material with
    | [] -> []
    | _ :: _ -> ("untrusted_content", `Bool true) :: material in
  ("state", `String (name state)) :: contents

let lookup shelf db ~now ~activity ~whole id =
  let+ found = tracks db [ id ] in
  match found with
  | [] -> None
  | item :: _ ->
    let details = fields (card shelf ~now ~activity ~whole item.song) in
    Some (item, details)

let may_use (item : track) ~artist ~title ~available =
  let same value credit = Option.equal String.equal (Some value) credit in
  Laws.may_quote (same item.artist artist) (same item.title title) available

let recent shelf db ~channel ~now ~activity =
  (* A missing catalogue entry leaves the start in place with a null
     track_id. Choose the starts before either join can discard a song. *)
  let* rows = Database.rows db
      ("WITH recent AS (\
          SELECT id,track_id,started_at,start_seq FROM segments \
          WHERE channel=? AND kind='track' AND status IN ('finished','playing') \
            AND started_at BETWEEN ? AND ? AND start_seq>0 \
          ORDER BY start_seq DESC LIMIT 2) \
        SELECT " ^ columns ^ ",s.started_at,c.artist,c.title \
        FROM recent s JOIN tracks t ON t.id=s.track_id " ^ links ^
       "LEFT JOIN track_air_credits c ON c.segment_id=s.id \
        ORDER BY s.start_seq DESC")
      [ Db.text channel; Db.real (now -. 3600.); Db.real now ] (fun row ->
        let* item = track row in
        let* started = Db.real_at row 5 in
        let* artist = Db.text_or_null_at row 6 in
        let+ title = Db.text_or_null_at row 7 in
        item, started, artist, title) in
  let describe (item, started, artist, title) =
    let heard = card shelf ~now ~activity ~whole:false item.song in
    if may_use item ~artist ~title ~available:(not (List.is_empty heard.material)) then
      let label =
        [ "track_id", `String (Track.to_string item.id); "started_at", `Float started;
          "artist", `String item.artist; "title", `String item.title ] in
      Some (`Assoc (label @ fields heard))
    else None in
  Ok (List.filter_map describe rows)

type airing = {
  segment : string;
  channel : string;
  sequence : int;
  started : float;
  performer : string;
  name : string;
  current : song option;
}

(* The station's credit is part of the broadcast. A current entry
   may supply more material but cannot change that credit. *)
let airings db segments =
  let* ids = Column.texts segments in
  let read row =
    let* segment = Db.text_at row 5 in
    let* channel = Db.text_at row 6 in
    let* sequence = Db.number_at row 7 in
    let* started = Db.real_at row 8 in
    let* performer = Db.text_at row 9 in
    let* name = Db.text_at row 10 in
    let+ found = Db.text_or_null_at row 0 in
    let current = match found with
      | None -> None
      | Some _ ->
        (* A retired catalogue identity cannot supply a link or
           recording, but its original credit is still on the air log. *)
        match track row with
        | Error _ -> None
        | Ok item ->
          let available = Option.is_some item.song.code || Option.is_some item.song.video in
          if may_use item ~artist:(Some performer) ~title:(Some name) ~available
          then Some item.song else None in
    { segment; channel; sequence; started; performer; name; current } in
  Database.rows db
    ("SELECT " ^ columns ^ ",s.id,s.channel,s.start_seq,s.started_at,c.artist,c.title \
      FROM json_each(?) ids CROSS JOIN segments s ON s.id=ids.value \
      JOIN track_air_credits c ON c.segment_id=s.id \
      LEFT JOIN tracks t ON t.id=s.track_id" ^ links ^
     "WHERE s.kind='track' AND s.status IN ('playing','finished') \
      AND s.start_seq>0 AND s.started_at IS NOT NULL ORDER BY ids.key")
    [ ids ] read
