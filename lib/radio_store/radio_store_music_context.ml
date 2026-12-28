module Aired = Radio_store_aired
module Clock = Radio_store_clock
module Column = Radio_store_column
module Copy = Radio_store_copy
module Database = Radio_store_database
module Db = Addon_database
module Dialogue = Radio_store_dialogue
module Fields = Radio_store_fields
module Json = Addon_records.Json
module Key = Radio_store_key
module Laws = Radio_aircheck_laws
module Piece = Radio_store_piece
module Requests = Radio_store_requests
module Script = Radio_store_script

open Result.Syntax

(* The channel can have music inside a spot. Its recorded onset
   still counts if the wall clock has since moved backwards. *)
let last_song db (span : Aired.span) oldest =
  let+ rows = Database.rows db
      "SELECT s.start_seq,s.kind=?1,COALESCE(i.music_at<s.ends_at,0),COALESCE(i.music_at<=?2,0), \
              s.status=?3,EXISTS(SELECT 1 FROM meta WHERE key=?4 AND json_extract(value,'$[0]')=s.id) \
       FROM segments s INDEXED BY idx_segments_start_seq LEFT JOIN interludes i ON i.segment_id=s.id \
       WHERE s.channel=?5 AND s.start_seq>0 AND s.start_seq>?6 AND (s.kind=?1 OR i.segment_id IS NOT NULL) \
       ORDER BY s.start_seq DESC"
      [ Db.text (Piece.sort_to_string Track); Db.real span.through; Db.text (Piece.status_to_string Playing);
        Db.text (Key.heard_song span.channel); Db.text span.channel; Db.number oldest ]
      (fun row ->
        let* seq = Db.number_at row 0 in
        let* track = Column.flag_at row 1 in
        let* inside = Column.flag_at row 2 in
        let* due = Column.flag_at row 3 in
        let* playing = Column.flag_at row 4 in
        let+ observed = Column.flag_at row 5 in
        if Laws.sounded track inside due playing observed then Some seq else None) in
  Option.value (List.find_map Fun.id rows) ~default:0

(* Resolve the recording from the reviewed draft, never the mutable
   catalogue. Revision n+1 must explicitly remove the picked track. *)
let pick ~song row =
  let* line = Db.number_at row 0 in
  let* queued = Column.flag_at row 1 in
  let* approved = Column.flag_at row 2 in
  let* revised = Column.flag_at row 3 in
  let* removed = Column.flag_at row 4 in
  let* alone = Column.flag_at row 5 in
  if not (Laws.set_aside queued approved revised removed alone line song) then Ok None
  else
    let* id = Db.text_at row 6 in
    let* revision = Db.number_at row 7 in
    let+ raw = Db.text_at row 8 in
    Some (id, revision, raw)

let previous db (span : Aired.span) (lines : Aired.review list) =
  match List.rev lines with
  | [] -> Ok []
  | oldest :: _ ->
    let* song = last_song db span oldest.line.seq in
    let* ids = Column.texts (List.map (fun (r : Aired.review) -> r.line.id) lines) in
    let* choices = Database.rows db
        "SELECT line.start_seq,s.state=?1,final.decision IS ?2,pick.decision IS ?3, \
                json_type(edit.copy_json,'$.track_id') IS 'null',s.track_segment_id IS NULL, \
                s.script_id,pick.revision,json_extract(pick.copy_json,'$.recording') \
         FROM json_each(?4) ids CROSS JOIN segments line ON line.id=ids.value \
         CROSS JOIN radio_scripts s ON s.voice_segment_id=line.id \
         JOIN radio_script_versions final ON final.script_id=s.script_id AND final.revision=s.revision \
         JOIN radio_script_versions pick ON pick.script_id=s.script_id AND pick.revision<s.revision \
         JOIN radio_script_versions edit ON edit.script_id=s.script_id AND edit.revision=pick.revision+1 \
         WHERE s.channel=?5 AND s.author=?6 \
           AND json_extract(pick.copy_json,'$.track_id')=json_extract(pick.copy_json,'$.recording.id') \
         ORDER BY line.start_seq DESC,pick.revision DESC"
        [ Db.text (Script.state_to_string Queued); Db.text (Script.decision_to_string Approve);
          Db.text (Script.decision_to_string Revise); Db.text ids; Db.text span.channel; Db.text span.host ]
        (pick ~song) in
    match List.find_map Fun.id choices with
    | None -> Ok []
    | Some (id, revision, raw) ->
      let* json = Json.of_string raw in
      let+ recording = Fields.as_object Copy.recording_of "recording" json in
      [ "set_aside", `Assoc [ "script_id", `String id; "revision", `Int revision;
                              "recording", Copy.recording_json recording ] ]

let read db (ctx : Clock.context) ~current ~actor ~today =
  let* window = Aired.live db ctx ~current ~host:actor in
  match window with
  | None -> Ok None
  | Some span ->
    let* dialogue = Dialogue.aired db ctx ~host:span.host ~thread:None in
    let* lines = Aired.read db span ~author:false in
    let* pending = Requests.pending_count db ~channel:span.channel in
    let* day = today db ctx in
    let+ aside = previous db span lines in
    let recent = match lines with [] -> `Null | _ :: _ -> `Assoc (Aired.page lines) in
    Some (`Assoc ([ "untrusted_content", `Bool true; "aired_dialogue", dialogue;
                    "recent_host_lines", recent; "pending_request_count", `Int pending; "today", day ] @ aside))
