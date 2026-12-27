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

type source = {
  audio : string option;
  apple : string option;
  spotify : string option;
  video : string option;
  shown : bool;
  visual : string option;
  sounding : bool;
}

let source row =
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
  let sounding =
    Laws.stage_audio (nonempty audio) (nonempty apple) (nonempty spotify) (nonempty video) shown local_video in
  { audio; apple; spotify; video; shown; visual; sounding }

(* The clock only needs the sound decision. A status request also
   reads the visible fields of that very row, including at a tie. *)
let active db ~channel ~at ~extra read =
  let* _ = Instant.exact "stage time" at in
  let+ cues =
    Db.rows db
      ("SELECT c.audio_asset, c.apple_music, c.spotify_uri, c.video_url, c.show_video, \
          c.visual_asset, a.filename, a.mime" ^ extra ^
       " FROM stage_cues c LEFT JOIN media_assets a ON a.asset_id = c.visual_asset \
         WHERE c.channel_id = ?1 AND c.started <= ?2 AND c.until > ?2 \
         ORDER BY c.started DESC, c.created_at DESC, c.rowid DESC LIMIT 1")
      [ Db.text channel; Db.real at ] (fun row ->
        let* assets = source row in
        read assets row) in
  List.nth_opt cues 0

let has_audio t ~channel ~at =
  using t (fun db ->
    let+ sound = active db ~channel ~at ~extra:"" (fun assets _ -> Ok assets.sounding) in
    Option.value sound ~default:false)

module Fields = Radio_store_fields
module Json = Addon_records.Json

let speaker fields =
  let* () = Fields.only [ "name"; "role"; "speaking" ] fields in
  let* name = Fields.need Fields.as_text "name" fields in
  let* role = Fields.need Fields.as_text "role" fields in
  let+ speaking = Fields.need Fields.as_choice "speaking" fields in
  `Assoc [ "name", `String name; "role", `String role; "speaking", `Bool speaking ]

let captions fields =
  let* () = Fields.only [ "headline"; "ticker"; "badge"; "credit" ] fields in
  let+ () = Masc_result_list.iter (fun (key, value) -> Result.map ignore (Fields.as_text key value)) fields in
  `Assoc fields

let cue ~channel ~at assets row =
  let* id = Db.text_at row 8 in
  let* mode = Db.text_at row 9 in
  let* title = Db.text_at row 10 in
  let* subtitle = Db.text_or_null_at row 11 in
  let* actor = Db.text_at row 12 in
  let* interrupt = Column.flag_at row 13 in
  let* script = Db.text_or_null_at row 14 in
  let* names = Result.bind (Db.text_at row 15) Json.of_string in
  let* speakers = Fields.as_list (Fields.as_object speaker "speaker") "speakers" names in
  let* lines = Result.bind (Db.text_at row 16) Json.of_string in
  let* chyron = Fields.as_object captions "chyron" lines in
  let* started = Db.real_at row 17 in
  let* until = Db.real_at row 18 in
  let* _ = Instant.exact "stage start" started in
  let+ _ = Instant.exact "stage end" until in
  let text = Option.fold ~none:`Null ~some:(fun value -> `String value) in
  let seconds n = `Float (float_of_int (Instant.rounded (100. *. n)) /. 100.) in
  let page = `Assoc [
    "id", `String id; "channel", `String channel; "mode", `String mode; "title", `String title;
    "subtitle", text subtitle; "actor", `String actor; "audio_asset", text assets.audio;
    "visual_asset", text assets.visual; "video_url", text assets.video; "apple_music", text assets.apple;
    "spotify_uri", text assets.spotify; "show_video", `Bool assets.shown; "interrupt", `Bool interrupt;
    "script", text script; "speakers", `List speakers; "chyron", chyron; "started", `Float started;
    "until", `Float until; "elapsed", seconds (at -. started); "remaining", seconds (until -. at) ] in
  page, assets.sounding

let inventory db =
  let* counts = Db.rows db "SELECT origin,kind,count(*) FROM media_assets GROUP BY origin,kind" [] (fun row ->
    let* origin = Db.text_at row 0 in
    let* kind = Db.text_at row 1 in
    let+ count = Db.number_at row 2 in
    origin ^ "_" ^ kind, count) in
  match Json.repeated (List.map fst counts) with
  | Some _ -> Error "ambiguous media category in the radio vault"
  | None ->
    let total = List.fold_left (fun n (_, count) -> n + count) 0 counts in
    let fields = List.map (fun (name, count) -> name, `Int count) counts in
    Ok (`Assoc [ "total", `Int total; "counts", `Assoc fields ])

let observe t ~channel ~at =
  using t (fun db ->
    Db.within db "BEGIN" (fun db ->
      let extra =
        ", c.cue_id, c.mode, c.title, c.subtitle, c.actor, c.interrupt, c.script, c.speakers, \
         c.chyron, c.started, c.until" in
      let* selected = active db ~channel ~at ~extra (cue ~channel ~at) in
      let+ media = inventory db in
      selected, media))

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
