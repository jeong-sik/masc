module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_panel_laws

open Result.Syntax

type kept = {
  piece : Laws.piece;
  speaker_name : string option;
  title : string option;
  file : string option;
  track : string option;
  duration : float;
  created_at : float;
  started_at : float option;
  ends_at : float option;
}

let sort_to_string = function
  | Laws.Voice -> "voice"
  | Laws.Track -> "track"
  | Laws.Spot -> "spot"

let status_to_string = function
  | Laws.Queued -> "queued"
  | Laws.Playing -> "playing"
  | Laws.Finished -> "finished"
  | Laws.Skipped -> "skipped"
  | Laws.Failed -> "failed"
  | Laws.Cancelled -> "cancelled"

let sort_of_string text =
  List.find_opt (fun sort -> String.equal (sort_to_string sort) text) Laws.[ Voice; Track; Spot ]

let status_of_string text =
  List.find_opt (fun status -> String.equal (status_to_string status) text)
    Laws.[ Queued; Playing; Finished; Skipped; Failed; Cancelled ]

let sound_is_kept = 7. *. 86400.
let oldest ~now = Instant.parts (now -. sound_is_kept)
let expired = "queue_expired"

(* -- Rows. -- *)

let names =
  [ "id"; "channel"; "kind"; "status"; "is_panel"; "speaker"; "speaker_name"; "thread_id"; "programme_key"; "text";
    "title"; "audio_file"; "track_id"; "rowid"; "duration"; "created_at"; "started_at"; "ends_at"; "start_seq" ]

let width = List.length names
let columns table = String.concat ", " (List.map (fun name -> table ^ "." ^ name) names)

let one_of kinds what row column =
  let* text = Db.text_at row column in
  Option.to_result (kinds text) ~none:(Printf.sprintf "%S is no %s of a piece" text what)

let blank text = String.for_all (Char.equal ' ') text

let there row at pc_id =
  let* pc_channel = Db.text_at row (at + 1) in
  let* pc_sort = one_of sort_of_string "kind" row (at + 2) in
  let* pc_status = one_of status_of_string "status" row (at + 3) in
  let* pc_panel = Column.flag_at row (at + 4) in
  let* pc_speaker = Db.text_or_null_at row (at + 5) in
  let* speaker_name = Db.text_or_null_at row (at + 6) in
  let* pc_thread = Db.text_or_null_at row (at + 7) in
  let* pc_programme = Db.text_or_null_at row (at + 8) in
  let* pc_words = Db.text_or_null_at row (at + 9) in
  let* title = Db.text_or_null_at row (at + 10) in
  let* file = Db.text_or_null_at row (at + 11) in
  let* track = Db.text_or_null_at row (at + 12) in
  let* pc_admitted = Db.number_at row (at + 13) in
  let* planned = Db.real_at row (at + 14) in
  let* created_at = Db.real_at row (at + 15) in
  let* started_at = Column.real_or_null_at row (at + 16) in
  let* ends_at = Column.real_or_null_at row (at + 17) in
  let* pc_order = Db.number_at row (at + 18) in
  let duration = match started_at, ends_at with
    | Some started, Some ends -> Float.max 0. (ends -. started)
    | None, _ | _, None -> planned in
  Ok { piece =
         { pc_id; pc_channel; pc_sort; pc_status; pc_panel; pc_speaker; pc_thread; pc_programme; pc_words;
           pc_recorded = Option.fold ~none:false ~some:(fun file -> not (blank file)) file;
           pc_song = Option.is_some track; pc_admitted; pc_created = Instant.parts created_at;
           pc_started = Option.map Instant.parts started_at; pc_ends = Option.map Instant.parts ends_at; pc_order };
       speaker_name; title; file; track; duration; created_at; started_at; ends_at }

let read row at =
  let* id = Db.text_or_null_at row at in
  match id with
  | None -> Ok None
  | Some id -> Result.map Option.some (there row at id)

(* -- Questions. -- *)

let found db where values =
  let* rows =
    Database.rows db (Printf.sprintf "SELECT %s FROM segments s %s" (columns "s") where) values
      (fun row -> read row 0) in
  Ok (List.filter_map Fun.id rows)

let find db id = Result.map (fun pieces -> List.nth_opt pieces 0) (found db "WHERE s.id = ?" [ Db.text id ])

let playing db ~channel =
  let* there = found db "WHERE s.channel = ? AND s.status = 'playing'" [ Db.text channel ] in
  match there with [] -> Ok None | _ :: _ -> Result.map Option.some (Db.only there)

let playout =
  String.concat "\n" [ Radio_store_ddl.queue_songs; ","; Radio_store_ddl.playout_tail;
                       "SELECT " ^ columns "s"; Radio_store_ddl.queue_order ]

let ordered db ~channel query =
  let all_ids = Db.text_or_null None in
  Database.rows db query [ Db.text channel; all_ids ] (fun row ->
    let* id = Db.text_at row 0 in
    there row 0 id)

let waiting db ~channel = ordered db ~channel playout

let first db ~channel =
  let+ rows = ordered db ~channel (playout ^ "\nLIMIT 1") in
  List.nth_opt rows 0

let last_id =
  "WITH " ^ Radio_store_ddl.playout_tail ^
  "\nSELECT id FROM segments WHERE channel = ?1 AND id = (SELECT id FROM playout_tail) \
   AND status = 'finished' AND started_at <= ?2"

let last_finished db ~channel ~at =
  let+ rows = Database.rows db last_id [ Db.text channel; Db.real at ] (fun row -> Db.text_at row 0) in
  List.nth_opt rows 0

let heard_in db ~channel ~thread ~words_only ~most =
  let* latest_first =
    found db
      "INDEXED BY idx_segments_thread WHERE s.thread_id = ? AND s.channel = ? AND s.started_at IS NOT NULL \
       AND s.status IN ('playing', 'finished') AND (? = 0 OR s.kind = 'voice') \
       ORDER BY s.start_seq DESC, s.started_at DESC, s.rowid DESC LIMIT ?"
      [ Db.text thread; Db.text channel; Column.flag words_only; Db.number most ] in
  Ok (List.rev latest_first)
