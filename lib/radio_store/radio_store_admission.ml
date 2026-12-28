module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Piece = Radio_store_piece

open Result.Syntax

type admission = {
  channel : string;
  sort : Radio_panel_laws.sort;
  speaker : string option;
  speaker_name : string option;
  panel : bool;
  words : string option;
  title : string option;
  file : string option;
  track : string option;
  thread : string option;
  programme : string option;
  seconds : float;
}

(* A piece that is over at once would never be seen to play. *)
let duration = Radio_store_recording_window.duration

let admit db ?id (piece : admission) ~at =
  let* id = match id with Some id -> Ok id | None -> Database.fresh_id db in
  let* (_ : int) =
    Database.change db
      "INSERT INTO segments(id, channel, kind, status, speaker, speaker_name, is_panel, text, title, audio_file, \
       track_id, thread_id, duration, created_at, programme_key) \
       VALUES (?, ?, ?, 'queued', ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
      [ Db.text id; Db.text piece.channel; Db.text (Piece.sort_to_string piece.sort); Db.text_or_null piece.speaker;
        Db.text_or_null piece.speaker_name; Column.flag piece.panel; Db.text_or_null piece.words;
        Db.text_or_null piece.title; Db.text_or_null piece.file; Db.text_or_null piece.track;
        Db.text_or_null piece.thread; Db.real (duration piece.seconds); Db.real at;
        Db.text_or_null piece.programme ] in
  Ok id

let introduce db ~song ~words =
  Result.map ignore
    (Database.change db "INSERT INTO track_intros(track_segment_id, intro_segment_id) VALUES (?, ?)"
       [ Db.text song; Db.text words ])
