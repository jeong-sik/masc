module Aired = Radio_store_aired
module Cards = Radio_store_cards
module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_aircheck_laws
module Piece = Radio_store_piece
module Presenters = Radio_store_presenters
module Shifts = Radio_store_shifts
module Text = Radio_station.Text
module Tracks = Radio_store_tracks

open Result.Syntax

type t = Database.t
let open_ = Database.archive
let close = Database.close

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
  song : Radio_store_tracks.kept option;
}

type item = (take, marker) Radio_aircheck_laws.replay_item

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
    let recorded = turn.pc_sort = Radio_panel_laws.Voice && turn.pc_recorded &&
                   turn.pc_order > 0 && Result.is_ok (Text.sha256 turn.pc_id) in
    let named = Result.is_ok (Text.sha256 programme) in
    let replay = Laws.replayable whole recent recorded named (not (Json.is_blank words)) news in
    if keep replay turn then
      let take =
        { segment = turn.pc_id; channel = turn.pc_channel; programme; position = turn.pc_order;
          title = kept.title; started; seconds = ended -. started; speaker = kept.speaker_name;
          panel = turn.pc_panel; words; file } in
      Ok (Some take)
    else Ok None
  | None, _, _, _, _ | _, None, _, _, _ | _, _, None, _, _
  | _, _, _, None, _ | _, _, _, _, None -> Ok None

let speech ~now ~keep row =
  let* found = Piece.read row 0 in
  match found with
  | None -> Ok None
  | Some kept -> recording_in ~now ~keep row kept

let unchanged replay _ = replay

let one db ~now ~keep from args =
  let* rows = Database.rows db ("SELECT " ^ columns ^ " FROM " ^ from) args (speech ~now ~keep) in
  match rows with [] -> Ok None | _ :: _ -> Db.only rows

let recording db ~now segment =
  let* _ = Instant.exact "replay" now in
  one db ~now ~keep:unchanged "segments s WHERE s.id=?" [ Db.text segment ]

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
      let+ take = speech ~now ~keep:unchanged row in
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
      let+ song = Tracks.for_history (Array.sub row width (Array.length row - width)) in
      Some (Laws.Music { piece; at; song })
    | Radio_panel_laws.Voice, Some _ ->
      let+ heard = recording_in ~now ~keep:unchanged row piece in
      Option.map (fun take -> Laws.Speech take) heard
    | (Radio_panel_laws.Track | Voice), None | Spot, _ -> Ok None

let lines db ~now ~channel ~programme =
  let* _ = Instant.exact "programme replay" now in
  Database.snapshot db (fun db ->
    let* rows = Database.rows db
        ("SELECT " ^ columns ^ "," ^ Tracks.columns ^ " FROM segments s \
          LEFT JOIN track_air_credits c ON c.segment_id=s.id \
          LEFT JOIN tracks t ON t.id=s.track_id AND t.artist=c.artist AND t.title=c.title \
          WHERE s.channel=? AND s.programme_key=? AND s.started_at>=? \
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
