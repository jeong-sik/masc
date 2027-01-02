module Aired = Radio_store_aired
module Cards = Radio_store_cards
module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module History = Radio_store_history
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_aircheck_laws
module Piece = Radio_store_piece
module Presenters = Radio_store_presenters
module Shifts = Radio_store_shifts
module Text = Radio_station.Text

open Result.Syntax

type t = Database.t
let open_ = Database.archive
let close = Database.close

type discussion = { thread : string; participant : string }

type take = {
  segment : string;
  channel : string;
  programme : string;
  position : int;
  title : string option;
  started : float;
  seconds : float;
  speaker : string option;
  panel : bool;
  discussion : discussion option;
  words : string;
  file : string;
}

type episode = {
  key : string;
  name : string option;
  first : float;
  duration : float;
}

type marker = {
  piece : Radio_store_piece.kept;
  at : float;
  credit : History.credit option;
  song : Radio_store_tracks.kept option;
}

type item = (take, marker) Radio_aircheck_laws.replay_item

let starts_exchange (items : item list) =
  match items with
  | Laws.Speech a :: Speech b :: Speech c :: _ ->
    not a.panel && b.panel && not c.panel &&
    a.position + 1 = b.position && b.position + 1 = c.position &&
    String.equal a.channel b.channel && String.equal b.channel c.channel &&
    String.equal a.programme b.programme && String.equal b.programme c.programme &&
    (match a.discussion, b.discussion, c.discussion with
     | Some x, Some y, Some z ->
       String.equal x.thread y.thread && String.equal y.thread z.thread &&
       String.equal x.participant z.participant && not (String.equal x.participant y.participant)
     | _ -> false)
  | [] | [ Speech _ ] | [ Speech _; Speech _ ]
  | Music _ :: _ | Speech _ :: Music _ :: _ | Speech _ :: Speech _ :: Music _ :: _ -> false

(* Read the planned duration as well as the elapsed time in Piece.
   The assignment can end early without changing 'finished'. *)
let columns =
  Piece.columns "s" ^ ",s.duration, \
   EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id) OR \
   EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id)"

let width = Piece.width + 2

let recording_in ~now ~keep row (kept : Piece.kept) =
  let* planned = Db.real_at row Piece.width in
  let* news = Column.flag_at row (Piece.width + 1) in
  let turn = kept.piece in
  match kept.started_at, kept.ends_at, turn.pc_words, turn.pc_programme, kept.file with
  | Some started, Some ended, Some words, Some programme, Some file ->
    let whole = Aired.in_full ~finished:(turn.pc_status = Radio_panel_laws.Finished)
        ~seconds:planned ~started ~ended in
    let recent = Instant.parts started >= Piece.oldest ~now in
    let recorded = turn.pc_sort = Radio_panel_laws.Voice && turn.pc_recorded && turn.pc_order > 0 in
    let scheduled = Option.is_some turn.pc_programme in
    let replay = Laws.replayable whole recent recorded scheduled (not (Json.is_blank words)) news in
    if keep replay turn then
      let discussion = match turn.pc_thread, turn.pc_speaker with
        | Some thread, Some participant when not (Json.is_blank thread || Json.is_blank participant) ->
          Some { thread; participant }
        | _ -> None in
      let take =
        { segment = turn.pc_id; channel = turn.pc_channel; programme; position = turn.pc_order;
          title = kept.title; started; seconds = ended -. started; speaker = kept.speaker_name;
          panel = turn.pc_panel; discussion; words; file } in
      Ok (Some take)
    else Ok None
  | None, _, _, _, _ | _, None, _, _, _ | _, _, None, _, _
  | _, _, _, None, _ | _, _, _, _, None -> Ok None

let speech ~now ~keep row =
  let* found = Piece.read row 0 in
  match found with
  | None -> Ok None
  | Some kept -> recording_in ~now ~keep row kept

(* A public URL requires two routable ids. The introduction on a
   song page has no such URL and is identified by the station's
   explicit link from the song to the spoken piece. *)
let addressable replay (turn : Radio_panel_laws.piece) =
  replay && Result.is_ok (Text.sha256 turn.pc_id) &&
  Option.fold ~none:false ~some:(fun key -> Result.is_ok (Text.sha256 key)) turn.pc_programme

let one db ~now ~keep from args =
  let* rows = Database.rows db ("SELECT " ^ columns ^ " FROM " ^ from) args (speech ~now ~keep) in
  match rows with [] -> Ok None | _ :: _ -> Db.only rows

let recording db ~now segment =
  let* _ = Instant.exact "replay" now in
  one db ~now ~keep:addressable "segments s WHERE s.id=?" [ Db.text segment ]

let introduction db ~now (song : Cards.airing) =
  let keep replay (turn : Radio_panel_laws.piece) =
    let presenter = match turn.pc_speaker with
      | None | Some "" | Some "station" -> false
      | Some _ -> true in
    let same = String.equal turn.pc_channel song.channel in
    Laws.introduces replay presenter same (turn.pc_order < song.sequence) in
  one db ~now ~keep
    "track_intros i JOIN segments s ON s.id=i.intro_segment_id WHERE i.track_segment_id=?"
    [ Db.text song.segment ]

let since now = Instant.instant (Piece.oldest ~now)

module Keys = Map.Make (String)

(* Hours alone cannot distinguish bookings made for the same slot.
   A changed booking must never rename the former presenter's work. *)
let titles db channel ~now ~through =
  let* shifts = Shifts.retained db ~channel ~since:(since now) ~through in
  let name (kept : Shifts.kept) =
    let+ key = Presenters.booking_key kept in
    key, kept.shift.sh_title in
  let+ pairs = Masc_result_list.map name shifts in
  List.fold_left (fun index (key, title) -> Keys.add key title index) Keys.empty pairs

(* Discard scripts and file names as each row is read. Only the
   programme, start order and the time heard enter the index. *)
let programmes db ~now ~channel =
  let* _ = Instant.exact "replay list" now in
  Database.snapshot db (fun db ->
    let read row =
      let+ take = speech ~now ~keep:addressable row in
      Option.map (fun t -> t.programme, t.position, t.started, t.seconds) take in
    let* heard = Database.rows db
        ("SELECT " ^ columns ^ " FROM segments s \
          WHERE s.channel=? AND s.kind='voice' AND s.status='finished' \
            AND s.started_at>=? AND s.start_seq>0 \
          ORDER BY s.start_seq")
        [ Db.text channel; Db.real (since now) ] read in
    (* On a backwards clock step an observed broadcast may be later
       than the current wall time. Include its original booking too. *)
    let through = List.fold_left (fun last -> function
      | None -> last
      | Some (_, _, started, _) -> Float.max last started) now heard in
    let* names = titles db channel ~now ~through in
    let add all = function
      | None -> all
      | Some (key, position, first, seconds) ->
        let add_time = function
          | None -> Some (position, { key; name = Keys.find_opt key names; first; duration = seconds })
          | Some (start, prior) -> Some (start, { prior with duration = prior.duration +. seconds }) in
        Keys.update key add_time all in
    let entries = Keys.bindings (List.fold_left add Keys.empty heard) in
    Ok (List.map snd entries
        |> List.sort (fun (a, _) (b, _) -> Int.compare b a)
        |> List.map snd))

let item ~now row =
  let* found = Piece.read row 0 in
  match found with
  | None -> Ok None
  | Some piece ->
    match piece.piece.pc_sort, piece.started_at with
    | Radio_panel_laws.Track, Some at ->
      let+ credit, song = History.read_track row width in
      Some (Laws.Music { piece; at; credit; song })
    | Radio_panel_laws.Voice, Some _ ->
      let+ heard = recording_in ~now ~keep:addressable row piece in
      Option.map (fun take -> Laws.Speech take) heard
    | (Radio_panel_laws.Track | Voice), None | Spot, _ -> Ok None

let lines db ~now ~channel ~programme =
  let* _ = Instant.exact "programme replay" now in
  Database.snapshot db (fun db ->
    let* rows = Database.rows db
        ("SELECT " ^ columns ^ "," ^ History.track_columns ^ " FROM segments s" ^ History.track_links ^
         "WHERE s.channel=? AND s.programme_key=? AND s.started_at>=? \
            AND s.start_seq>0 AND s.kind IN ('voice','track') AND s.status IN ('finished','playing') \
          ORDER BY s.start_seq")
        [ Db.text channel; Db.text programme; Db.real (since now) ] (item ~now) in
    let items = Laws.episode (List.filter_map Fun.id rows) in
    let songs = List.filter_map (function
      | Laws.Speech _ -> None
      | Laws.Music marker -> Option.map (fun _ -> marker.piece.piece.pc_id) marker.song) items in
    let+ covers = match songs with
      | [] -> Ok []
      | _ :: _ -> Cards.airings db songs in
    items, covers)

(* A read can spend time behind other requests or in the cover
   store. Apply the very same horizon again to the response. *)
let retained ~now items =
  let* _ = Instant.exact "replay response" now in
  let oldest = Piece.oldest ~now in
  let keep : item -> bool = function
    | Laws.Speech take -> Instant.parts take.started >= oldest
    | Laws.Music marker -> Instant.parts marker.at >= oldest in
  Ok (Laws.episode (List.filter keep items))
