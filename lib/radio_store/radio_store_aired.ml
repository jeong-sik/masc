module Clock = Radio_store_clock
module Column = Radio_store_column
module Command = Radio_store_command
module Copy = Radio_store_copy
module Database = Radio_store_database
module Db = Addon_database
module Fields = Radio_store_fields
module Json = Addon_records.Json
module Key = Radio_store_key
module Laws = Radio_aircheck_laws
module Presenters = Radio_store_presenters

open Result.Syntax

type span = {
  channel : string;
  host : string;
  programme : string;
  first : float;
  past : float;
  through : float;
  floor : int;
  ceiling : int option;
  archived : bool;
}

type line = { id : string; text : string; ended : float; seconds : float; seq : int }
type review = { line : line; details : Fields.fields }

let citation line : Fields.fields =
  [ "voice_segment_id", `String line.id; "aired_text", `String line.text; "ended_at", `Float line.ended ]

let page reviews : Fields.fields =
  let describe { line; details } =
    `Assoc (citation line @ [ "seconds", `Float line.seconds ] @ details) in
  [ "untrusted_content", `Bool true; "lines", `List (List.map describe reviews) ]

let extent ~seconds ~started ~ended = seconds > 0., ended >= started +. seconds

let in_full ~finished ~seconds ~started ~ended =
  let positive, whole = extent ~seconds ~started ~ended in
  Laws.in_full finished positive whole

let complete ~finished ~seconds ~started ~ended ~through =
  let positive, whole = extent ~seconds ~started ~ended in
  Laws.complete finished positive whole (ended <= through)

(* [Piece.read] reports elapsed time after playout. For a cut take we
   also need the original duration, which is still on the segment. *)
let candidate span row =
  let* seq = Db.number_at row 0 in
  let* id = Db.text_at row 1 in
  let* words = Db.text_or_null_at row 2 in
  let* seconds = Db.real_at row 3 in
  let* started = Db.real_at row 4 in
  let* ended = Column.real_or_null_at row 5 in
  let* finished = Column.flag_at row 6 in
  let* panel = Column.flag_at row 7 in
  let* fill = Column.flag_at row 8 in
  let* newsroom = Column.flag_at row 9 in
  let* recorded = Column.flag_at row 10 in
  let spoken = Option.fold ~none:false ~some:(String.exists (fun c -> c <> ' ')) words in
  let line = match words, ended with
    | Some text, Some ended when
        Laws.inside span.floor span.ceiling seq &&
        Laws.own_voice panel fill newsroom recorded spoken &&
        complete ~finished ~seconds ~started ~ended ~through:span.through ->
      Some { id; text; ended; seconds; seq }
    | (Some _ | None), _ -> None in
  Ok (seq, line)

(* Seek by the last start, never by wall time. A page of station or
   interrupted speech must not hide the preceding microphone turns. *)
type selection =
  | Reference of string option
  | Before_cover of int
  | Earlier_cover of int * string * int

let candidates db span selection =
  let reference, clause, extra, count = match selection with
    | Reference id -> id, "", [], Laws.window
    | Before_cover admitted -> None, " AND s.rowid>?11", [ Db.number admitted ], 1
    | Earlier_cover (admitted, primary, slot) ->
      None,
      " AND s.rowid>?11 AND EXISTS ( \
         SELECT 1 FROM standby_offers o INDEXED BY idx_standby_seg \
          WHERE o.accepted_segment_id=s.id AND o.channel=s.channel AND o.programme_key=s.programme_key \
            AND o.relief_host=s.speaker AND o.primary_host=?12 AND o.slot_start=?13 AND o.state='accepted')",
      [ Db.number admitted; Db.text primary; Db.number slot ], 1 in
  let batch = 32 in
  let rec read before remaining acc =
    let* rows = Database.rows db
        ("SELECT s.start_seq,s.id,s.text,s.duration,s.started_at,s.ends_at,s.status='finished', \
                s.is_panel,s.station_fill,EXISTS(SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id), \
                NULLIF(TRIM(s.audio_file),'') IS NOT NULL \
           FROM segments s WHERE s.channel=?1 AND s.kind='voice' AND s.speaker=?2 AND s.programme_key=?3 \
            AND s.started_at>=?4 AND s.started_at<?5 AND s.start_seq>?6 \
            AND (?7 IS NULL OR s.start_seq<=?7) AND (?8 IS NULL OR s.id=?8) \
            AND (?9 IS NULL OR s.start_seq<?9)" ^ clause ^ " ORDER BY s.start_seq DESC LIMIT ?10")
        ([ Db.text span.channel; Db.text span.host; Db.text span.programme;
          Db.real span.first; Db.real span.past; Db.number span.floor; Db.number_or_null span.ceiling;
          Db.text_or_null reference; Db.number_or_null before; Db.number batch ] @ extra)
        (candidate span) in
    let rec keep last remaining acc = function
      | [] ->
        (match last with
         | Some seq when List.length rows = batch -> read (Some seq) remaining acc
         | None | Some _ -> Ok (List.rev acc))
      | (seq, None) :: rest -> keep (Some seq) remaining acc rest
      | (seq, Some line) :: rest ->
        if remaining = 1 then Ok (List.rev (line :: acc))
        else keep (Some seq) (remaining - 1) (line :: acc) rest in
    keep None remaining acc rows in
  read None count []

let since_interruption db span lines =
  match List.rev lines with
  | [] -> Ok []
  | oldest :: _ ->
    let* interruption =
      if span.archived then Ok 0
      else
        let* values = Database.rows db
            "SELECT COALESCE(MAX(s.start_seq),0) FROM segments s INDEXED BY idx_segments_start_seq \
              WHERE s.start_seq>=?1 AND s.start_seq>0 AND s.channel=?2 \
                AND (s.programme_key IS NOT ?3 OR EXISTS \
                     (SELECT 1 FROM channel_closures c WHERE c.segment_id=s.id AND c.channel=?2))"
            [ Db.number oldest.seq; Db.text span.channel; Db.text span.programme ] (fun row -> Db.number_at row 0) in
        Db.only values in
    Ok (List.filter (fun line -> Laws.retained span.archived interruption line.seq) lines)

let lines db span reference =
  let* lines = candidates db span (Reference reference) in
  since_interruption db span lines

let song db span line =
  let* songs = Database.rows db
      "SELECT t.start_seq,c.artist,c.title FROM track_intros i \
       JOIN segments t ON i.track_segment_id=t.id JOIN track_air_credits c ON c.segment_id=t.id \
       WHERE i.intro_segment_id=?1 AND t.channel=?2 AND t.programme_key=?3 AND t.speaker=?4 AND t.kind='track' \
         AND t.started_at>=?5 AND t.started_at<?6 AND t.started_at<=?7 AND t.started_at<t.ends_at \
         AND (?8 IS NULL OR t.start_seq<=?8) AND t.status IN ('playing','finished','skipped') LIMIT 2"
      [ Db.text line.id; Db.text span.channel; Db.text span.programme; Db.text span.host;
        Db.real span.first; Db.real span.past; Db.real span.through; Db.number_or_null span.ceiling ]
      (fun row ->
        let* order = Db.number_at row 0 in
        let* artist = Db.text_at row 1 in
        let+ title = Db.text_at row 2 in
        order, `Assoc [ "artist", `String artist; "title", `String title ]) in
  match songs with
  | (_, credit) :: _ when Laws.linked line.seq (List.map fst songs) -> Ok [ "song_started", credit ]
  | [] | _ :: _ -> Ok []

let review db span ~author line =
  let* rows = Database.rows db
      "SELECT json_extract(v.copy_json,'$.self_review'),v.feedback FROM radio_scripts r \
       JOIN radio_script_versions v ON v.script_id=r.script_id AND v.revision=r.revision \
       WHERE r.voice_segment_id=? AND r.channel=? AND r.author=? AND r.state='queued' AND v.decision='approve'"
      [ Db.text line.id; Db.text span.channel; Db.text span.host ]
      (fun row ->
        let* note = Db.text_or_null_at row 0 in
        let+ feedback = Db.text_or_null_at row 1 in
        note, feedback) in
  let* notes = match rows with
    | [] -> Ok []
    | _ :: _ ->
      let* note, feedback = Db.only rows in
      let* own = match note with
        | None -> Ok []
        | Some written ->
          let* json = Json.of_string written in
          let+ note = Fields.as_object Copy.reflection_of "self_review" json in
          [ "self_review", Copy.reflection_json note ] in
      (match feedback with
       | Some text when text <> "" && Laws.feedback author true (Option.is_some note) ->
         Ok (("self_review_feedback", `String text) :: own)
       | None | Some _ -> Ok own) in
  let+ song = song db span line in
  { line; details = notes @ song }

let read db span ~author =
  let* played = lines db span None in
  Masc_result_list.map (review db span ~author) played

let live_floor db channel =
  let* known = Database.meta db (Key.closed_lines channel) in
  match known with
  | None -> Ok 0
  | Some raw ->
    match int_of_string_opt raw with
    | Some n when n >= 0 -> Ok n
    | Some _ | None -> Error "invalid last closed microphone sequence"

(* Both starts and admissions matter. A pre-recorded piece can have
   entered the queue before the stop even when it started afterwards. *)
let for_cover db (ctx : Clock.context) (offer : Radio_store_standby.kept) =
  let channel = offer.channel in
  match offer.programme with
  | None -> Ok (None, None)
  | Some programme ->
    let* floor = live_floor db channel in
    let* barrier = Radio_store_talk.closure db ~channel ~now:ctx.at in
    let admitted = Int.max barrier.stopped barrier.closed in
    let recent host role =
      let span = { host; channel; programme; first = float_of_int offer.slot_start;
                   past = ctx.at; through = ctx.at; floor; ceiling = None; archived = false } in
      let* lines = candidates db span role in
      let+ turns = since_interruption db span lines in
      List.nth_opt turns 0 in
    let* primary = recent offer.primary (Before_cover admitted) in
    let+ relief = recent offer.relief (Earlier_cover (admitted, offer.primary, offer.slot_start)) in
    primary, relief

let live db (ctx : Clock.context) ~current ~host =
  let place = ctx.place in
  match place.on_air.show, place.presenter, ctx.programme with
  | Some _, Some presenter, Some programme when current && String.equal presenter host ->
    (match Presenters.require_authority db ctx.station place.channel ~by:(Some host) ~at:ctx.at with
     | Error (Command.Refused _) -> Ok None
     | Error (Failed why) -> Error why
     | Ok () ->
       let channel = place.channel.id in
       let+ floor = live_floor db channel in
       Some { channel; host; programme; first = float_of_int place.on_air.starts;
              past = float_of_int place.on_air.ends; through = ctx.at;
              floor; ceiling = None; archived = false })
  | (None | Some _), _, _ -> Ok None
