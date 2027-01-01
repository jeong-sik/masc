module Column = Radio_store_column
module Cut = Radio_store_shift_cut
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_aircheck_laws
module Names = Map.Make (String)
module Panel = Radio_panel_laws
module Piece = Radio_store_piece

open Result.Syntax

type event = {
  id : string;
  kind : Panel.sort;
  speaker : string option;
  at : float;
  panel : bool;
  ended : float option;
  voiced : bool;
  category : string option;
  music : float option;
  read_by_host : bool;
  news : string option;
  intro : float option;
}

let event row =
  let* id = Db.text_at row 0 in
  let* kind = Db.text_at row 1 in
  let* kind = Option.to_result ~none:"unknown segment kind in shift report" (Piece.sort_of_string kind) in
  let* speaker = Db.text_or_null_at row 2 in
  let* at = Db.real_at row 3 in
  let* panel = Column.flag_at row 4 in
  let* ended = Column.real_or_null_at row 5 in
  let* voiced = Column.flag_at row 6 in
  let* category = Db.text_or_null_at row 7 in
  let* music = Column.real_or_null_at row 8 in
  let* read_by_host = Column.flag_at row 9 in
  let* news = Db.text_or_null_at row 10 in
  let+ intro = Column.real_or_null_at row 11 in
  { id; kind; speaker; at; panel; ended; voiced; category; music; read_by_host; news; intro }

(* One start can carry a sound across the cut. A start attributed to
   another programme is never moved into this one by its duration. *)
let events db cut =
  Database.rows db
    "SELECT s.id,s.kind,s.speaker,s.started_at,s.is_panel,MIN(s.ends_at,s.started_at+s.duration), \
            NULLIF(TRIM(s.audio_file),'') IS NOT NULL, p.category,m.music_at,h.segment_id IS NOT NULL, \
            (SELECT n.kind FROM newsroom_items n WHERE n.aired_segment_id=s.id \
               AND n.channel=s.channel AND n.status='aired'), intro.started_at \
     FROM segments s \
     LEFT JOIN station_plays p ON p.segment_id=s.id AND p.channel=s.channel \
     LEFT JOIN interludes m ON m.segment_id=s.id \
     LEFT JOIN newsroom_host_reads h ON h.segment_id=s.id \
     LEFT JOIN track_intros i ON i.track_segment_id=s.id \
     LEFT JOIN segments intro ON intro.id=i.intro_segment_id \
       AND intro.channel=s.channel AND intro.speaker=s.speaker AND intro.is_panel=0 \
       AND intro.kind='voice' AND intro.status='finished' AND NULLIF(TRIM(intro.audio_file),'') IS NOT NULL \
       AND intro.programme_key=?4 AND (?7 IS NULL OR intro.started_at>?7) AND (?8=0 OR intro.started_at>=?2) \
       AND (?6 IS NULL OR intro.start_seq<=?6) AND (?5 IS NULL OR intro.started_at<?2 OR intro.start_seq>?5) \
       AND intro.started_at<intro.ends_at AND intro.ends_at<=s.started_at \
     WHERE s.channel=?1 AND s.programme_key=?4 AND s.started_at<?3 \
       AND (?7 IS NULL OR s.started_at>?7) AND (?8=0 OR s.started_at>=?2) \
       AND (?6 IS NULL OR s.start_seq<=?6) AND (?5 IS NULL OR s.started_at<?2 OR s.start_seq>?5) \
       AND NOT EXISTS (SELECT 1 FROM channel_closures c WHERE c.channel=s.channel \
                        AND c.closed_at=s.started_at AND c.segment_id=s.id) \
       AND s.started_at>=COALESCE((SELECT MAX(started_at) FROM segments WHERE channel=?1 \
         AND started_at<?2 AND (?6 IS NULL OR start_seq<=?6)),?2) \
       AND s.status IN ('playing','finished','skipped') ORDER BY s.started_at,s.rowid"
    (Cut.parameters cut) event

type t = {
  coverage : Laws.coverage;
  starts : int;
  presenters : int Names.t;
  lines : (float * string) list Names.t;
  tracks : int;
  announced : int;
  spots : int Names.t;
  originals : int;
  bulletins : int;
}

let count name counters =
  Names.update name (function None -> Some 1 | Some n -> Some (n + 1)) counters

let initial first =
  { coverage = Laws.blank first; starts = 0; presenters = Names.empty; lines = Names.empty;
    tracks = 0; announced = 0; spots = Names.empty; originals = 0; bulletins = 0 }

let voice result event until =
  let bulletins =
    if event.voiced && not event.panel && event.news = Some "bulletin"
    then result.bulletins + 1 else result.bulletins in
  let result = { result with bulletins } in
  let named = Option.fold ~none:false ~some:(fun name -> name <> "" && name <> "station") event.speaker in
  let host = Laws.presenter_start event.voiced event.panel named (Option.is_some event.news) event.read_by_host in
  match event.speaker with
  | Some name when host ->
    let add turns = Some ((event.at, event.id) :: Option.value turns ~default:[]) in
    let lines = if until > Instant.parts event.at then Names.update name add result.lines else result.lines in
    { result with presenters = count name result.presenters; lines }
  | Some _ | None -> result

let tally cut ~first ~past result event =
  let start = Instant.parts event.at in
  let recorded = Option.fold ~none:start ~some:Instant.parts event.ended in
  let until = Laws.finish_at past recorded (Cut.next_change cut event.at) in
  let coverage = Laws.advance result.coverage start until in
  let originals = match event.music with
    | Some onset when Laws.music_during first start (Instant.parts onset) until -> result.originals + 1
    | None | Some _ -> result.originals in
  let result = { result with coverage; originals } in
  if start < first then result
  else
    let result = { result with starts = result.starts + 1 } in
    match event.kind with
    | Panel.Track ->
      let introduced = Option.fold ~none:false ~some:(fun at -> Cut.continuous cut at event.at) event.intro in
      { result with tracks = result.tracks + 1; announced = result.announced + Bool.to_int introduced }
    | Spot ->
      let category = match event.category with None | Some "" -> "unclassified" | Some value -> value in
      { result with spots = count category result.spots }
    | Voice -> voice result event until

let read db (cut : Cut.t) =
  let* first = Instant.exact "start of report" (float_of_int cut.slot.sh_start) in
  let* past = Instant.exact "end of report" (float_of_int cut.slot.sh_end) in
  let+ events = events db cut in
  let result = List.fold_left (tally cut ~first ~past) (initial first) events in
  { result with coverage = Laws.advance result.coverage past past; lines = Names.map List.rev result.lines }

let has_line t host = Names.mem host t.lines

let returned t ~host ~after ~question =
  match Names.find_opt host t.lines with
  | None -> None
  | Some turns -> List.find_opt (fun (at, id) -> at >= after && not (String.equal id question)) turns

let song row =
  let* at = Db.real_at row 0 in
  let* status = Db.text_at row 1 in
  let* seconds = Column.real_or_null_at row 2 in
  let* track = Db.text_or_null_at row 3 in
  let* artist = Db.text_or_null_at row 4 in
  let* title = Db.text_or_null_at row 5 in
  let+ speaker = Db.text_or_null_at row 6 in
  let text = Option.fold ~none:`Null ~some:(fun value -> `String value) in
  `Assoc [ "started_at", `Float at; "status", `String status;
           "seconds", Option.fold ~none:`Null ~some:(fun value -> `Float value) seconds;
           "track_id", text track; "artist", text artist; "title", text title; "played_by", text speaker ]

let songs db ~channel ~start ~past =
  Database.rows db
    "SELECT s.started_at, s.status, \
            CASE WHEN s.status!='playing' THEN MIN(s.ends_at,s.started_at+s.duration)-s.started_at END, \
            s.track_id, COALESCE(c.artist,t.artist), COALESCE(c.title,t.title), s.speaker \
     FROM segments s \
     LEFT JOIN track_air_credits c ON c.segment_id=s.id \
     LEFT JOIN tracks t ON t.id=s.track_id \
     WHERE s.channel=? AND s.kind='track' AND s.started_at>=? AND s.started_at<? \
       AND s.ends_at>s.started_at AND s.status IN ('playing','finished','skipped') \
     ORDER BY s.started_at,s.rowid"
    [ Db.text channel; Db.number start; Db.number past ] song

let fields t ~observed =
  let counts table = `Assoc (List.map (fun (name, n) -> name, `Int n) (Names.bindings table)) in
  let c = t.coverage in
  let gap =
    if c.longest = 0 then `Null
    else `Assoc [ "start", `Float (Instant.instant c.gap_start);
                  "end", `Float (Instant.instant (c.gap_start + c.longest));
                  "seconds", `Float (Instant.instant c.longest) ] in
  [ "clock", `Assoc [ "starts", `Int t.starts; "unlogged_seconds", `Float (Instant.instant c.unlogged);
                      "longest_gap", gap; "identity_source", `String (if observed then "airtime" else "booking") ];
    "presenter_starts", counts t.presenters; "tracks_started", `Int t.tracks;
    "tracks_with_intro", `Int t.announced; "station_breaks", counts t.spots;
    "originals_started", `Int t.originals; "bulletins_started", `Int t.bulletins ]
