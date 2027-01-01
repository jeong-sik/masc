module Config = Radio_station.Config
module Database = Radio_store_database
module Db = Addon_database
module Schedule = Radio_station.Schedule
open Result.Syntax

type t = { host : string option; details : Radio_store_fields.fields }

let text value : Yojson.Safe.t = Option.fold ~none:`Null ~some:(fun value -> `String value) value

let first db sql values read =
  let+ rows = Database.rows db sql values read in
  List.nth_opt rows 0

(* A scheduled reading inserts its songs as they start. That sequence
   survives a clock correction. A presenter's queue can be written well
   before it plays, so use the actual start instead. In either case an
   excerpt counts only once its music started before the cut. *)
let last_song db channel ~since ~before ~reading =
  let order = if reading then "seq DESC" else "aired DESC, status, created_at, id" in
  let sql = Printf.sprintf
    "WITH tracks AS (\
       SELECT title, started_at AS aired, status, created_at, id, rowid AS seq FROM segments \
       WHERE channel = ?1 AND kind = 'track' AND started_at >= ?2 AND started_at < ?3 \
         AND ((?4 AND started_at < ends_at) OR (NOT ?4 AND status IN ('finished', 'playing'))) \
       ORDER BY %s LIMIT 1), \
     originals AS (\
       SELECT s.title, i.music_at AS aired, s.status, s.created_at, s.id, s.rowid AS seq \
       FROM interludes i CROSS JOIN segments s ON s.id = i.segment_id \
       WHERE s.channel = ?1 AND i.music_at >= ?2 AND i.music_at < ?3 \
         AND s.started_at IS NOT NULL AND i.music_at < s.ends_at \
       ORDER BY %s LIMIT 1) \
     SELECT * FROM tracks UNION ALL SELECT * FROM originals ORDER BY %s LIMIT 1"
    order order order in
  let+ title = first db sql
    [ Db.text channel; Db.real since; Db.number before; Radio_store_column.flag reading ]
    (fun row -> Db.text_or_null_at row 0) in
  Option.join title

let presenter db channel ~since ~before =
  (* A cut can finish a partial recording. Keep that speaker, but never
     substitute an older line for words the station did not finish. *)
  let* voice =
    first db
      "SELECT speaker, speaker_name, \
              CASE WHEN status = 'finished' AND duration > 0 AND ends_at >= started_at + duration \
                        AND ends_at <= ?2 THEN substr(text, -240) END \
       FROM segments \
       WHERE channel = ?1 AND kind = 'voice' AND started_at >= ?3 AND started_at < ?2 \
         AND is_panel = 0 AND audio_file IS NOT NULL AND speaker <> 'station' \
         AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id = segments.id) \
           OR EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id = segments.id)) \
       ORDER BY started_at DESC, status, created_at, id LIMIT 1"
      [ Db.text channel; Db.number before; Db.real since ]
      (fun row ->
        let* speaker = Db.text_at row 0 in
        let* name = Db.text_or_null_at row 1 in
        let+ words = Db.text_or_null_at row 2 in
        Some speaker, name, words) in
  let+ song = last_song db channel ~since ~before ~reading:false in
  if Option.is_none voice && Option.is_none song then None
  else
    let host, name, words = Option.value voice ~default:(None, None, None) in
    Some { host; details = [ "previous_host", text host; "previous_host_name", text name;
             "closing_words", text words; "last_track", text song ] }

let reading db channel ~since ~before =
  let* book =
    first db
      "SELECT s.title FROM segments s CROSS JOIN reading_plays r ON r.segment_id = s.id \
       WHERE s.channel = ? AND s.kind = 'spot' AND s.started_at >= ? AND s.started_at < ? \
         AND r.role = 'body' ORDER BY r.rowid DESC LIMIT 1"
      [ Db.text channel; Db.number since; Db.number before ] (fun row -> Db.text_or_null_at row 0) in
  let+ song = last_song db channel ~since:(float_of_int since) ~before ~reading:true in
  if Option.is_none book && Option.is_none song then None
  else
    Some { host = None; details = [ "previous_host", `Null; "previous_host_name", `Null; "closing_words", `Null;
             "last_reading", text (Option.join book); "last_track", text song ] }

let read db zone (channel : Config.channel) cut =
  let prior = Schedule.previous zone channel ~before:cut in
  let hours = Option.map (fun (show : Schedule.occurrence) -> show.programme.sh_reads, show.first) prior in
  match Radio_shifts_laws.after_reading hours, hours with
  | Some since, _ -> reading db channel.id ~since ~before:cut
  | None, Some (_, start) -> presenter db channel.id ~since:(float_of_int start) ~before:cut
  | None, None when List.is_empty channel.air.ch_shows ->
    presenter db channel.id ~since:neg_infinity ~before:cut
  | None, None -> Ok None

let before db zone channel cut =
  let+ inherited = read db zone channel cut in
  Option.fold ~none:`Null ~some:(fun item -> `Assoc item.details) inherited
