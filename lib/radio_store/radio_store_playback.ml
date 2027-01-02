module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Piece = Radio_store_piece

open Result.Syntax

type purpose = Transition | Reading_break | Fallback

type station_play = {
  category : string;
  slot : float option;
  purpose : purpose;
}

type t = {
  station_play : station_play option;
  reading_play : bool;
  song_selected : bool;
  reading_intro : bool;
  news : bool;
  is_fill : bool;
}

let purpose = function
  | "transition" -> Ok Transition
  | "reading_break" -> Ok Reading_break
  | "fallback" -> Ok Fallback
  | value -> Error (Printf.sprintf "Unknown station play purpose %S" value)

(* A missing link and a link to another channel are different observations. *)
let linked row at channel =
  let* segment = Db.text_or_null_at row at in
  match segment with
  | None -> Ok false
  | Some _ ->
    let* owner = Db.text_at row (at + 1) in
    if String.equal owner channel then Ok true
    else Error "A play belongs to a different channel than its segment"

let station row at channel =
  let* present = linked row at channel in
  if not present then Ok None
  else
    let* category = Db.text_at row (at + 2) in
    let* slot = Column.real_or_null_at row (at + 3) in
    let* raw = Db.text_at row (at + 4) in
    let+ purpose = purpose raw in
    Some { category; slot; purpose }

(* The reading ledger decodes both enums even when the caller needs only
   the presence of the play. An ended reading still has a recording. *)
let reading row at channel =
  let* present = linked row at channel in
  if not present then Ok false
  else
    let* role = Db.text_at row (at + 2) in
    let* () = match role with
      | "intro" | "resume" | "chapter" | "body" -> Ok ()
      | value -> Error (Printf.sprintf "Unknown reading role %S" value) in
    let* ending = Db.text_or_null_at row (at + 3) in
    match ending with
    | None | Some ("finished" | "skipped" | "cut" | "failed" | "interrupted" | "withdrawn") -> Ok true
    | Some value -> Error (Printf.sprintf "Unknown reading end reason %S" value)

let meta row at =
  let* key = Db.text_or_null_at row at in
  match key with
  | None -> Ok None
  | Some _ -> Result.map Option.some (Db.text_at row (at + 1))

(* reading_song stores the introduction id, the previous segment id and
   a recording id which may itself contain colons. *)
let introduction value = List.nth_opt (String.split_on_char ':' value) 0

let facts (kept : Piece.kept) row =
  let piece = kept.piece in
  let* admitted = Db.number_at row 0 in
  let* channel = Db.text_at row 1 in
  let* kind = Db.text_at row 2 in
  let* panel = Column.flag_at row 3 in
  if admitted <> piece.pc_admitted || not (String.equal channel piece.pc_channel)
     || Piece.sort_of_string kind <> Some piece.pc_sort || panel <> piece.pc_panel
  then Error "The playback row does not match the recorded piece"
  else
    let* station_fill = Column.flag_at row 4 in
    let* standby_fill = Column.flag_at row 5 in
    let* station_play = station row 6 channel in
    let* reading_play = reading row 11 channel in
    let* song = meta row 15 in
    let* intro = meta row 17 in
    let* news = Column.flag_at row 19 in
    let* other_channel = Column.flag_at row 20 in
    if other_channel then Error "A newsroom item belongs to a different channel than its segment"
    else
      let names = Option.exists (String.equal piece.pc_id) in
      let song_selected = names song in
      let reading_intro = names (Option.bind intro introduction) in
      Ok { station_play; reading_play; song_selected; reading_intro; news; is_fill = station_fill || standby_fill }

(* One query works both on an archive and inside the caller's transaction.
   The only newsroom role comes from the very link that segment_news reads.
   A standby offer or its track introduction can only supply a standby role.
   Several stories may share a segment. Their citations do not add plays. *)
let read db (kept : Piece.kept) =
  let piece = kept.piece in
  let* rows = Database.rows db
      "SELECT s.rowid, s.channel, s.kind, s.is_panel, s.station_fill, s.standby_fill, \
              p.segment_id, p.channel, p.category, p.slot, p.purpose, \
              r.segment_id, r.channel, r.role, r.end_reason, \
              song.key, song.value, intro.key, intro.value, \
              EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id AND n.channel=s.channel), \
              EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id AND n.channel IS NOT s.channel) \
       FROM segments s \
       LEFT JOIN station_plays p ON p.segment_id=s.id \
       LEFT JOIN reading_plays r ON r.segment_id=s.id \
       LEFT JOIN meta song ON song.key=?2 \
       LEFT JOIN meta intro ON intro.key=?3 \
       WHERE s.id=?1"
      [ Db.text piece.pc_id; Db.text ("reading_song_segment:" ^ piece.pc_channel);
        Db.text ("reading_song:" ^ piece.pc_channel) ] (facts kept) in
  match rows with
  | [ facts ] -> Ok facts
  | [] -> Error "No segment for the recorded playback"
  | _ :: _ :: _ -> Error "Ambiguous playback records for a single segment"
