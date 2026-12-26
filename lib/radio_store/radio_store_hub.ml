module Column = Radio_store_column
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_clock_laws
module Text = Radio_station.Text

open Result.Syntax

type t = { sql : Db.db; serial : Cross_context_mutex.t }

let open_ ~state =
  let+ sql = Radio_store_files.broadcast ~state in
  { sql; serial = Cross_context_mutex.create () }

let close t = Cross_context_mutex.with_lock t.serial (fun () -> ignore (Sqlite3.db_close t.sql : bool))

(* The hub never calls back to the station with its lock held. *)
let using t work =
  Cross_context_mutex.with_lock t.serial (fun () -> Db.caught (fun () -> work t.sql))

let nonempty = Option.fold ~none:false ~some:(fun text -> not (String.equal text ""))

let sound row =
  let* audio = Db.text_or_null_at row 0 in
  let* apple = Db.text_or_null_at row 1 in
  let* spotify = Db.text_or_null_at row 2 in
  let* video = Db.text_or_null_at row 3 in
  let* shown = Column.flag_at row 4 in
  let* visual = Db.text_or_null_at row 5 in
  let* filename = Db.text_or_null_at row 6 in
  let+ mime = Db.text_or_null_at row 7 in
  let local_video =
    Option.fold ~none:false ~some:(fun id -> Result.is_ok (Text.sha256 id)) visual
    && nonempty filename && Option.fold ~none:false ~some:(String.starts_with ~prefix:"video/") mime in
  Laws.stage_audio (nonempty audio) (nonempty apple) (nonempty spotify) (nonempty video) shown local_video

let has_audio t ~channel ~at =
  using t (fun db ->
    let* _ = Instant.exact "stage time" at in
    let+ cues =
      Db.rows db
        "SELECT c.audio_asset, c.apple_music, c.spotify_uri, c.video_url, c.show_video, \
         c.visual_asset, a.filename, a.mime FROM stage_cues c \
         LEFT JOIN media_assets a ON a.asset_id = c.visual_asset \
         WHERE c.channel_id = ?1 AND c.started <= ?2 AND c.until > ?2 \
         ORDER BY c.started DESC, c.created_at DESC, c.rowid DESC LIMIT 1"
        [ Db.text channel; Db.real at ] sound in
    Option.value (List.nth_opt cues 0) ~default:false)

let remaining t ~channel ~at =
  using t (fun db ->
    Db.rows db "SELECT cue_id FROM stage_cues WHERE channel_id = ? AND until > ?"
      [ Db.text channel; Db.real at ] (fun row -> Result.bind (Db.text_at row 0) Text.sha256))

type stop = { id : string; channel : string; at : float }

let finish db stop =
  let values = [ Db.real stop.at; Db.text stop.id; Db.text stop.channel ] in
  let* (_ : int) =
    Db.change db
      "UPDATE stage_cues SET until = ?1 WHERE cue_id = ?2 AND channel_id = ?3 AND until > ?1" values in
  (* A restart may find the cue stopped but the acknowledgement missing.
     Check the actual end, even if the write affected no rows. *)
  let* done_ =
    Db.rows db
      "SELECT 1 FROM stage_cues WHERE cue_id = ?2 AND channel_id = ?3 AND until <= ?1"
      values (fun _ -> Ok ()) in
  match done_ with
  | [ () ] -> Ok ()
  | _ -> Error "the stage did not confirm the end of a cue"

let end_cues t stops =
  using t (fun db -> Db.within db "BEGIN IMMEDIATE" (fun db ->
    Masc_result_list.iter (finish db) stops))
