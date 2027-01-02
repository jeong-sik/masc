module Cards = Radio_store_cards
module Credits = Radio_store_credits
module Database = Radio_store_database
module Db = Addon_database
module Instant = Radio_store_instant
module Notes = Radio_store_notes
module Piece = Radio_store_piece
module Replay = Radio_store_replay

open Result.Syntax

type introduction = { speaker : string option; words : string }
type play = { title : string; started : float }
type t = {
  broadcast : Cards.airing;
  introduction : introduction option;
  count : int;
  recent : play list;
}

let introduction db ~now song =
  let+ found = Replay.introduction db ~now song in
  Option.map (fun (take : Replay.take) -> { speaker = take.speaker; words = take.words }) found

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

(* The receiver indexes covers by video, the station's pages by segment.
   Both use the same snapshot for the references and the retained pictures. *)
let assets shelf ~now ~path ~code videos =
  Notes.read_assets shelf ~now (fun ask ~present ->
    let path = address present path in
    let cover (id, video) =
      let* reply = Notes.cover ask video in
      match reply with
      | None -> Ok None
      | Some key ->
        let+ url = path key in
        Option.map (fun url -> id, url) url in
    let* images = Masc_result_list.map cover videos in
    let+ artist = match code with
      | None -> Ok None
      | Some code -> Credits.biography ask ~path code in
    List.filter_map Fun.id images, artist)

let artwork shelf ~now ~path ~videos ~code =
  let distinct = List.sort_uniq String.compare videos in
  assets shelf ~now ~path ~code (List.map (fun video -> video, video) distinct)

let aired_video (item : Cards.airing) =
  let video = Option.bind item.current (fun song -> song.video) in
  Option.map (fun id -> item.segment, id) video

let additions shelf ~now ~path (item : Cards.airing) =
  let code = Option.bind item.current (fun song -> song.code) in
  let+ images, artist = assets shelf ~now ~path ~code (Option.to_list (aired_video item)) in
  List.assoc_opt item.segment images, artist

let covers shelf ~now ~path items =
  let+ images, _ = assets shelf ~now ~path ~code:None (List.filter_map aired_video items) in
  images
