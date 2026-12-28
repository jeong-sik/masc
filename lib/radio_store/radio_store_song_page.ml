module Aired = Radio_store_aired
module Cards = Radio_store_cards
module Credits = Radio_store_credits
module Column = Radio_store_column
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Json = Addon_records.Json
module Laws = Radio_aircheck_laws
module Notes = Radio_store_notes
module Piece = Radio_store_piece

open Result.Syntax

type introduction = { speaker : string option; words : string }
type play = { title : string; started : float }
type t = {
  broadcast : Cards.airing;
  introduction : introduction option;
  count : int;
  recent : play list;
}

let introduction db ~now (song : Cards.airing) =
  let read row =
    let* found = Piece.read row 0 in
    let* planned = Db.real_at row Piece.width in
    let* news = Column.flag_at row (Piece.width + 1) in
    match found with
    | None -> Ok None
    | Some kept ->
      let turn = kept.piece in
      match kept.started_at, kept.ends_at, turn.pc_words with
      | Some started, Some ended, Some words ->
        let whole = Aired.in_full ~finished:(turn.pc_status = Radio_panel_laws.Finished)
            ~seconds:planned ~started ~ended in
        let recent = Instant.parts started >= Piece.oldest ~now in
        let recorded = turn.pc_sort = Radio_panel_laws.Voice && turn.pc_recorded in
        let replay = Laws.replayable whole recent recorded (Option.is_some turn.pc_programme)
            (not (Json.is_blank words)) news in
        let presenter = match turn.pc_speaker with
          | None | Some "" | Some "station" -> false
          | Some _ -> true in
        let before = turn.pc_order > 0 && turn.pc_order < song.sequence in
        if Laws.introduces replay presenter (String.equal turn.pc_channel song.channel) before
        then Ok (Some { speaker = kept.speaker_name; words }) else Ok None
      | None, _, _ | Some _, None, _ | Some _, Some _, None -> Ok None in
  let* rows = Database.rows db
      ("SELECT " ^ Piece.columns "s" ^ ",s.duration, \
         EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id) OR \
         EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id) \
       FROM track_intros i JOIN segments s ON s.id=i.intro_segment_id \
       WHERE i.track_segment_id=?") [ Db.text song.segment ] read in
  match rows with [] -> Ok None | _ :: _ -> Db.only rows

let previous db (song : Cards.airing) =
  let recent_plays = 5 in
  let* rows = Database.rows db
      "SELECT COUNT(*) OVER (),c.title,s.started_at \
       FROM segments s JOIN track_air_credits c ON c.segment_id=s.id \
       WHERE s.channel=? AND s.kind='track' AND s.status='finished' \
         AND s.start_seq>0 AND s.start_seq<? AND s.started_at IS NOT NULL AND c.artist=? \
       ORDER BY s.start_seq DESC LIMIT ?"
      [ Db.text song.channel; Db.number song.sequence; Db.text song.performer; Db.number recent_plays ]
      (fun row ->
        let* total = Db.number_at row 0 in
        let* title = Db.text_at row 1 in
        let+ started = Db.real_at row 2 in
        total, { title; started }) in
  match rows with
  | [] -> Ok (0, [])
  | (count, _) :: _ -> Ok (count, List.map snd rows)

let airing db ~now ~enabled id =
  let* _ = Instant.exact "song history" now in
  let* songs = Cards.airings db [ id ] in
  match songs with
  | [] -> Ok None
  | _ :: _ ->
    let* broadcast = Db.only songs in
    let start = Instant.parts broadcast.started in
    (* A positive start sequence establishes that it aired, even if
       the wall clock moved behind that start. Only expiry uses now. *)
    if start < Piece.oldest ~now || not (enabled broadcast.channel) then Ok None
    else Ok (Some broadcast)

let read db ~now ~enabled id =
  Database.snapshot db (fun db ->
    let* found = airing db ~now ~enabled id in
    match found with
    | None -> Ok None
    | Some broadcast ->
      let* introduction = introduction db ~now broadcast in
      let+ count, recent = previous db broadcast in
      Some { broadcast; introduction; count; recent })

type path = string -> (string, string) result

let address present path key =
  let* here = present key in
  if here then Result.map Option.some (path key) else Ok None

let cover ask url (item : Cards.airing) =
  match Option.bind item.current (fun song -> song.video) with
  | None -> Ok None
  | Some video ->
    let* reply = Notes.cover ask video in
    match reply with
    | None -> Ok None
    | Some key -> url key

let additions shelf ~now ~path (item : Cards.airing) =
  Notes.read_assets shelf ~now (fun ask ~present ->
    let path = address present path in
    let* image = cover ask path item in
    let+ artist = match Option.bind item.current (fun song -> song.code) with
      | None -> Ok None
      | Some code -> Credits.biography ask ~path code in
    image, artist)

let covers shelf ~now ~path items =
  Notes.read_assets shelf ~now (fun ask ~present ->
    let per_song item =
      let+ image = cover ask (address present path) item in
      Option.map (fun url -> item.Cards.segment, url) image in
    let+ pairs = Masc_result_list.map per_song items in
    List.filter_map Fun.id pairs)
