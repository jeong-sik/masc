module Cards = Radio_store.Cards
module Config = Radio_station.Config
module Database = Radio_store.Database
module History = Radio_store.History
module Instant = Radio_store.Instant
module Json = Addon_records.Json
module Laws = Radio_web_laws
module Pages = Radio_web_pages
module Piece = Radio_store.Piece
module Query = Radio_web_query
module Pictures = Radio_web_pictures
module Reply = Radio_web_reply
module Requests = Radio_store.Requests
module Server = Radio_web_server
module Song = Radio_web_song
module Song_page = Radio_store.Song_page
module Story = Radio_store.Story
open Result.Syntax

let optional show = function Some value -> show value | None -> `Null
let text s = `String s
let seconds t = `Float t
let theirs result = Result.map_error (Reply.problem 400) result

let page_size query usual =
  Option.to_result ~none:"Invalid limit" (Laws.page_size usual 60 (Query.count (query "limit")))

let names (credit : History.credit option) ~fallback =
  match credit with
  | Some issued -> text issued.title, text issued.performer
  | None -> optional text fallback, `Null

let song covers (played : History.song) =
  let segment = played.piece and piece = played.piece.piece in
  let title, performer = names played.credit ~fallback:segment.title in
  let cover = match List.assoc_opt piece.pc_id covers with
    | Some path -> [ "cover", text path ]
    | None -> [] in
  `Assoc
    ([ "id", text piece.pc_id; "channel", text piece.pc_channel;
       "title", title; "performer", performer; "speaker", optional text segment.speaker_name;
       "listen_for", optional text piece.pc_words; "station_original", `Bool played.original;
       "started_at", seconds played.started; "duration", seconds played.duration;
       "track", optional Song.public played.recording ] @ cover)

(* A failed optional lookup may hide a picture. It must not hide
   the station's playlist or words that were already broadcast. *)
let cached ~warn ~fallback = function
  | Ok value -> value
  | Error why -> warn why; fallback

let playlist ?notes db config ~now ~warn (asked : Server.asked) =
  let query = asked.query in
  Reply.either
    (let* ch = theirs (Pages.channel ~playlist:true config (query "ch")) in
     let* most = theirs (page_size query 30) in
     let* before = theirs (Query.before (query "before")) in
     let read db =
       let+ rows = History.playlist db ~channel:ch.id ~now ~before ~most in
       let ids = List.filter_map (fun (item : History.song) ->
         Option.map (fun _ -> item.piece.piece.pc_id) item.recording) rows in
       let broadcasts = match notes, ids with
         | None, _ | Some _, [] -> Ok []
         | Some _, _ :: _ -> Cards.airings db ids in
       rows, broadcasts in
     let+ rows, broadcasts = Reply.own ~warn (Database.snapshot db read) in
     let covers = match notes with
       | None -> []
       | Some shelf ->
         let images = Result.bind broadcasts (function
           | [] -> Ok []
           | items -> Song_page.covers shelf ~now ~path:Pictures.path items) in
         cached ~warn ~fallback:[] images in
     let next = List.fold_left (fun _ (item : History.song) -> seconds item.started) `Null rows in
     Reply.json (`Assoc [ "channel", text ch.id; "items", `List (List.map (song covers) rows); "next_before", next ]))

let notes ?shelf db config ~now ~warn segment =
  let enabled id = match Pages.channel (config ()) (Some id) with
    | Ok channel -> String.equal channel.id id
    | Error _ -> false in
  let first = now () in
  let additions = match shelf with
    | None -> Ok None
    | Some shelf ->
      let+ found = Song_page.airing db ~now:first ~enabled segment in
      Option.map (fun aired ->
        let extra = Song_page.additions shelf ~now:first ~path:Pictures.path aired in
        aired, cached ~warn ~fallback:(None, None) extra) found in
  (* The shelf and station use different databases. Read speech only
     after shelf I/O, even when the optional pictures could not be read. *)
  let current =
    let* additions = additions in
    let at = match shelf with None -> first | Some _ -> Float.max first (now ()) in
    let+ page = Song_page.read db ~now:at ~enabled segment in
    page, additions in
  let show (intro : Song_page.introduction) =
    `Assoc [ "speaker", optional text intro.speaker; "text", text intro.words ] in
  let play (prior : Song_page.play) =
    `Assoc [ "title", text prior.title; "started_at", seconds prior.started ] in
  match Reply.own ~warn current with
  | Error reply -> reply
  | Ok (None, _) -> Reply.nothing_here
  | Ok (Some page, additions) ->
    let aired = page.broadcast in
    let cover, artist = match additions with
      | Some (original, extra) when original = aired -> extra
      | None | Some _ -> None, None in
    let plays = `Assoc [ "count", `Int page.count; "recent", `List (List.map play page.recent) ] in
    Reply.json (`Assoc
      [ "segment", text aired.segment; "title", text aired.name; "performer", text aired.performer;
        "cover", optional text cover; "story", optional show page.introduction;
        "artist", optional Fun.id artist; "plays", plays ])

(* A page of 32-digit submission IDs and a channel fits in the 4 KiB POST body. *)
let most_receipts = 100

let requested config sent =
  let submission = function
    | `String proof -> Requests.submission proof
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
      Error "A submission ID must be text" in
  match sent with
  | [ "channel", `String name; "submission_ids", `List ids ]
  | [ "submission_ids", `List ids; "channel", `String name ]
    when name <> "" && ids <> [] && List.compare_length_with ids most_receipts <= 0 ->
    let* channel = Pages.channel config (Some name) in
    let+ submissions = Masc_result_list.map submission ids in
    channel.id, submissions
  | _ -> Error "Expected a channel and a list of submission IDs"

let receipt (entry : Requests.receipt) =
  let kind = function Requests.Song -> text "track" | Speech -> text "voice" in
  let alone state = state, `Null, `Null, `Null in
  let state, answer, started, ended = match entry.progress with
    | Received -> alone "received"
    | Declined -> alone "dismissed"
    | Answered -> alone "replied"
    | Unknown -> alone "unknown"
    | Waiting what -> "queued", kind what, `Null, `Null
    | On_air (what, at) -> "playing", kind what, seconds at, `Null
    | Completed (what, at, until) -> "finished", kind what, seconds at, seconds until
    | Interrupted (what, at, until) -> "interrupted", kind what, seconds at, seconds until in
  (* This receiver has no replay route. Never advertise an unplayable recording. *)
  `Assoc
    [ "query", text entry.requested; "created_at", seconds entry.received_at;
      "state", text state; "kind", answer; "started_at", started; "ended_at", ended; "replay", `Null ]

let request_status db config ~warn sent =
  Reply.either
    (let* channel, submissions = theirs (requested config sent) in
     let+ rows = Reply.own ~warn (Requests.follow db ~channel submissions) in
     Reply.json (`Assoc [ "channel", text channel; "items", `List (List.map (optional receipt) rows) ]))

let source (item : Story.source) =
  `Assoc
    [ "publisher", text item.credit.cr_publisher; "url", text item.url;
      "published_at", seconds item.published_at; "expires_at", seconds (Instant.instant item.credit.cr_until);
      "verified_at", optional seconds item.verified_at ]

let speaker (config : Config.t) (spoken : Piece.kept) =
  match spoken.speaker_name with
  | Some name when name <> "" -> name
  | Some _ | None ->
    match spoken.piece.pc_speaker with
    | None | Some "" -> config.name
    | Some handle -> Config.credit config handle

let script config (item : History.script) =
  let segment = item.spoken and piece = item.spoken.piece in
  let newsroom, standby = match item.role with
    | Regular -> false, false
    | Newsroom -> true, false
    | Relief -> false, true in
  `Assoc
    [ "id", text piece.pc_id; "channel", text piece.pc_channel; "kind", text (Piece.sort_to_string piece.pc_sort);
      "is_panel", `Bool piece.pc_panel; "is_newsroom", `Bool newsroom; "is_standby", `Bool standby;
      "speaker", text (speaker config segment); "title", optional text segment.title;
      "text", optional text piece.pc_words; "started_at", seconds item.at; "duration", seconds segment.duration;
      "thread_id", optional text piece.pc_thread; "source", optional source item.source ]

let kind value =
  let name = Option.value value ~default:"all" |> Json.stripped |> String.lowercase_ascii in
  match name with
  | "all" -> Ok (name, History.Words)
  | "voice" -> Ok (name, History.Voices)
  | "spot" -> Ok (name, History.Spots)
  | _ -> Error "kind must be 'all', 'voice', or 'spot'"

let cursor query =
  let* at = Query.before (query "before") in
  match at, query "before_id" with
  | None, None -> Ok History.Latest
  | Some at, None -> Ok (History.Before at)
  | None, Some _ | Some _, Some "" -> Error "before_id requires a timestamp and a non-empty segment ID"
  | Some at, Some id -> Ok (History.Before_piece (at, id))

let scripts db config ~warn (asked : Server.asked) =
  let query = asked.query in
  Reply.either
    (let* ch = theirs (Pages.channel config (query "ch")) in
     let* size = theirs (page_size query 25) in
     let* name, kind = theirs (kind (query "kind")) in
     let* cursor = theirs (cursor query) in
     let+ rows = Reply.own ~warn (History.scripts db ~channel:ch.id ~kind ~cursor ~most:(size + 1)) in
     let next = Option.bind (Laws.next_script size (List.length rows)) (List.nth_opt rows) in
     let at, id = match next with
       | None -> `Null, `Null
       | Some item -> seconds item.at, text item.spoken.piece.pc_id in
     let items = List.map (script config) (List.filteri (fun index _ -> index < size) rows) in
     Reply.json
       (`Assoc [ "channel", text ch.id; "kind", text name; "items", `List items;
                 "next_before", at; "next_before_id", id ]))
