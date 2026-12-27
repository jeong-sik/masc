module Aired = Radio_store_aired
module Clock = Radio_store_clock
module Column = Radio_store_column
module Database = Radio_store_database
module Date = Radio_store_date
module Db = Addon_database
module Instant = Radio_store_instant
module Laws = Radio_news_laws
module Schedule = Radio_station.Schedule
module Story = Radio_store_story

open Result.Syntax

type day = { channel : string; first : int; now : float }

(* Visit only this broadcast day's candidates, newest first. The last
   two keys distinguish simultaneous starts and even two items attached
   to the same piece. Never replace a failed check by a shorter page. *)
let latest db day ~columns ~join ~where ~args ~tie read =
  let key = "s.started_at, s.rowid, " ^ tie in
  let seek = " AND (" ^ key ^ ") < (?, ?, ?)" in
  let limit = 32 in
  let select after =
    "SELECT " ^ key ^ ", s.status = 'finished', s.duration, s.ends_at, " ^ columns ^
    " FROM segments s " ^ join ^ " WHERE s.channel = ? AND s.started_at >= ? AND s.started_at <= ? AND " ^
    where ^ after ^ " ORDER BY s.started_at DESC, s.rowid DESC, " ^ tie ^ " DESC LIMIT ?" in
  let values = [ Db.text day.channel; Db.real (float_of_int day.first); Db.real day.now ] @ args in
  let row fields =
    let* start = Db.real_at fields 0 in
    let* piece = Db.number_at fields 1 in
    let* linked = Db.number_at fields 2 in
    let* finished = Column.flag_at fields 3 in
    let* seconds = Db.real_at fields 4 in
    let* ended = Column.real_or_null_at fields 5 in
    let whole = Option.fold ~none:false
        ~some:(fun ended -> Aired.complete ~finished ~seconds ~started:start ~ended ~through:day.now) ended in
    let+ item = read fields ~start ~whole in
    (start, piece, linked), item in
  let rec page after cursor =
    let* rows = Database.rows db (select after) (values @ cursor @ [ Db.number limit ]) row in
    match List.find_map snd rows with
    | Some _ as answer -> Ok answer
    | None when List.length rows < limit -> Ok None
    | None ->
      match List.rev rows with
      | [] -> Ok None
      | ((start, piece, linked), _) :: _ ->
        page seek [ Db.real start; Db.number piece; Db.number linked ] in
  page "" []

let song db day =
  latest db day ~columns:"t.artist, t.title"
    ~join:"JOIN track_air_credits t ON t.segment_id = s.id" ~tie:"t.rowid"
    ~where:"s.kind = 'track'" ~args:[] (fun row ~start ~whole ->
      if not whole then Ok None else
        let* artist = Db.text_at row 6 in
        let+ title = Db.text_at row 7 in
        Some (`Assoc [ "aired_at", `Float start; "artist", `String artist; "title", `String title ]))

let notice db day category url =
  latest db day ~columns:"s.text, p.valid_until"
    ~join:"JOIN station_plays p ON p.segment_id = s.id AND p.channel = s.channel" ~tie:"p.rowid"
    ~where:"s.kind = 'spot' AND p.category = ? AND s.text IS NOT NULL" ~args:[ Db.text category ]
    (fun row ~start ~whole ->
      let* until = Column.real_or_null_at row 7 in
      match until with
      | Some until when Laws.current_notice whole (until > day.now) ->
        let+ words = Db.text_at row 6 in
        Some (`Assoc [ "aired_at", `Float start; "aired_text", `String words;
                       "valid_until", `Float until; "url", `String url ])
      | None | Some _ -> Ok None)

let bulletin db day feeds =
  match Story.feeds_of feeds day.channel with
  | None | Some [] -> Ok None
  | Some names ->
    latest db day ~columns:("s.text, c.item_id IS NOT NULL, " ^ Story.source_columns "w")
      ~join:"JOIN newsroom_items n ON n.aired_segment_id = s.id AND n.channel = s.channel \
             JOIN news_sources w ON w.item_id = n.id AND w.channel = s.channel \
             LEFT JOIN news_air_corrections c ON c.item_id = n.id"
      ~tie:"n.rowid" ~where:"n.status = 'aired' AND s.text IS NOT NULL" ~args:[]
      (fun row ~start ~whole ->
        let* corrected = Column.flag_at row 7 in
        let* source = Story.source_at row 8 in
        match source with
        | Some { credit; verified_at = Some checked; published_at; url } ->
          let timely = published_at <= checked && checked <= start in
          if Laws.as_aired names (Instant.parts day.now) whole timely corrected credit then
            let+ words = Db.text_at row 6 in
            Some (`Assoc [ "aired_at", `Float start; "aired_text", `String words;
                           "publisher", `String credit.cr_publisher; "url", `String url;
                           "published_at", `Float published_at; "verified_at", `Float checked;
                           "expires_at", `Float (Instant.instant credit.cr_until) ])
          else Ok None
        | None | Some { verified_at = None; _ } -> Ok None)

let field name = function None -> [] | Some value -> [ name, value ]

let read db (ctx : Clock.context) ~feeds ~weather ~traffic =
  let zone = ctx.station.zone and now = ctx.at in
  let* local = Date.stamp zone (Float.floor now) in
  let first, _ = Schedule.broadcast_day zone (Instant.second now) in
  let day = { channel = ctx.place.channel.id; first; now } in
  let* last = song db day in
  let* weather = notice db day "weather" weather in
  let* traffic = notice db day "traffic" traffic in
  let+ news = bulletin db day feeds in
  `Assoc
    ([ "local_time", `String local; "untrusted_content", `Bool true ]
     @ field "last_song" last @ field "weather" weather @ field "traffic" traffic @ field "bulletin" news)
