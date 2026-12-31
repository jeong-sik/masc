module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Laws = Radio_panel_laws
module Names = Map.Make (String)
module Piece = Radio_store_piece
module Story = Radio_store_story
module Tracks = Radio_store_tracks
open Result.Syntax

let heard row =
  let* found = Piece.read row 0 in
  let* kept = Option.to_result ~none:"missing broadcast segment" found in
  let+ started = Option.to_result ~none:"broadcast has no start" kept.started_at in
  kept, started

type credit = { performer : string; title : string }

let track_columns = "c.artist, c.title, " ^ Tracks.columns

let track_links =
  " LEFT JOIN track_air_credits c ON c.segment_id = s.id \
    LEFT JOIN tracks t ON t.id = s.track_id AND t.artist = c.artist AND t.title = c.title "

let read_track row first =
  let* performer = Db.text_or_null_at row first in
  let* credit = match performer with
    | None -> Ok None
    | Some performer ->
      let+ title = Db.text_at row (first + 1) in
      Some { performer; title } in
  let at = first + 2 in
  let+ recording = Tracks.for_history (Array.sub row at (Array.length row - at)) in
  credit, recording

type song = {
  piece : Piece.kept;
  credit : credit option;
  recording : Tracks.kept option;
  original : bool;
  started : float;
  duration : float;
}

(* Each ordered stream need only supply as many rows as fit in the
   answer. Join the catalogue after combining them. A change to a song
   never changes the name under which it aired. *)
let playlist_sql =
  Printf.sprintf
    "WITH catalogue AS (\
       SELECT s.rowid AS seq, s.track_id AS tid, NULL AS music, s.started_at AS at_time \
       FROM segments s WHERE s.channel = ?1 AND s.kind = 'track' AND s.started_at < ?2 \
       ORDER BY at_time DESC, tid, seq LIMIT ?3), \
     originals AS (\
       SELECT s.rowid AS seq, s.track_id AS tid, i.music_at AS music, i.music_at AS at_time \
       FROM interludes i CROSS JOIN segments s ON s.id = i.segment_id \
       WHERE s.channel = ?1 AND s.started_at IS NOT NULL AND i.music_at <= ?4 \
         AND i.music_at < ?2 AND i.music_at < s.ends_at \
       ORDER BY at_time DESC, tid, seq LIMIT ?3), \
     played AS (\
       SELECT * FROM catalogue UNION ALL SELECT * FROM originals ORDER BY at_time DESC, tid, seq LIMIT ?3) \
     SELECT %s, p.music, %s FROM played p JOIN segments s ON s.rowid = p.seq %s\
       ORDER BY p.at_time DESC, p.tid, p.seq"
    (Piece.columns "s") track_columns track_links

let playlist db ~channel ~now ~before ~most =
  let* () = if most > 0 then Ok () else Error "playlist size must be positive" in
  let read row =
    let* piece, aired = heard row in
    let* music = Column.real_or_null_at row Piece.width in
    let* credit, recording = read_track row (Piece.width + 1) in
    match music, piece.ends_at with
    | None, _ -> Ok { piece; credit; recording; original = false; started = aired; duration = piece.duration }
    | Some started, Some ends -> Ok { piece; credit; recording; original = true; started; duration = ends -. started }
    | Some _, None -> Error "a station recording has no end" in
  Database.rows db playlist_sql
    [ Db.text channel; Db.real (Option.value before ~default:infinity); Db.number most; Db.real now ] read

(* Who was speaking. A relief booking names just the introduction. Include
   both pieces without changing either of their saved credits. *)
let duties db pieces =
  let* reports = Story.on_pieces db pieces in
  let* ids = Column.texts pieces in
  let* relief =
    Database.rows db
      "WITH wanted(id) AS (SELECT value FROM json_each(?)) \
       SELECT id FROM wanted w WHERE EXISTS (\
         SELECT 1 FROM standby_offers o WHERE o.accepted_segment_id IN \
           (w.id, (SELECT intro_segment_id FROM track_intros WHERE track_segment_id = w.id)))"
      [ ids ] (fun row -> Db.text_at row 0) in
  let news = List.fold_right (fun (id, source) -> Names.add_to_list id source) reports Names.empty in
  let booked = List.fold_left (fun all id -> Names.add id () all) Names.empty relief in
  let duty id =
    let items = Names.find_opt id news in
    Laws.duty_of (Option.is_some items) (Names.mem id booked),
    Option.bind items (List.find_map Fun.id) in
  Ok duty

let duty db id =
  let+ credit = duties db [ id ] in
  fst (credit id)

let standalone db (kept : Piece.kept) =
  let id = kept.piece.pc_id in
  let* role = duty db id in
  let read row =
    let* introduction = Column.flag_at row 0 in
    let* response = Column.flag_at row 1 in
    let+ invitation = Column.flag_at row 2 in
    Laws.standalone kept.piece role introduction response invitation in
  let* rows =
    Database.rows db
      "SELECT EXISTS(SELECT 1 FROM track_intros WHERE intro_segment_id = ?1), \
              EXISTS(SELECT 1 FROM listener_requests WHERE reply_segment_id = ?1), \
              EXISTS(SELECT 1 FROM panel_asks WHERE ask_segment_id = ?1)"
      [ Db.text id ] read in
  Db.only rows

type kind = Words | Voices | Spots
type cursor = Latest | Before of float | Before_piece of float * string

type script = {
  spoken : Piece.kept;
  at : float;
  role : Laws.duty;
  source : Story.source option;
}

let scripts_within reading ~channel ~kind ~cursor ~most =
  let* () = if most > 0 then Ok () else Error "script page size must be positive" in
  let through, after = match cursor with
    | Latest -> "", []
    | Before time -> " AND s.started_at < ?", [ Db.real time ]
    | Before_piece (time, id) -> " AND (s.started_at, s.id) < (?, ?)", [ Db.real time; Db.text id ] in
  let range =
    "SELECT s.id AS id, s.started_at AS at_time FROM segments s \
     WHERE s.channel = ? AND s.kind = ? AND s.started_at IS NOT NULL \
       AND TRIM(COALESCE(s.text, '')) != ''" ^ through in
  let kinds = match kind with
    | Words -> [ Laws.Voice; Laws.Spot ]
    | Voices -> [ Laws.Voice ]
    | Spots -> [ Laws.Spot ] in
  let values sort = Db.text channel :: Db.text (Piece.sort_to_string sort) :: after in
  let sql =
    Printf.sprintf
      "WITH page AS (%s ORDER BY at_time DESC, id DESC LIMIT ?) \
       SELECT %s FROM page JOIN segments s ON s.id = page.id ORDER BY page.at_time DESC, page.id DESC"
      (String.concat " UNION ALL " (List.map (Fun.const range) kinds)) (Piece.columns "s") in
  let* rows = Database.rows reading sql (List.concat_map values kinds @ [ Db.number most ]) heard in
  let id (piece : Piece.kept) = piece.piece.pc_id in
  let+ credit = duties reading (List.map (fun (piece, _) -> id piece) rows) in
  List.map (fun (spoken, at) ->
    let role, source = credit (id spoken) in
    { spoken; at; role; source }) rows

let scripts db ~channel ~kind ~cursor ~most =
  Database.snapshot db (fun reading -> scripts_within reading ~channel ~kind ~cursor ~most)
