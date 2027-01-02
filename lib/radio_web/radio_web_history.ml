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

type song_selection = { most : int; before : float option }

let song_selection query =
  let* most = page_size query 30 in
  let+ before = Query.before (query "before") in
  { most; before }

let song_list ?artwork db ~channel ~now ~warn { most; before } =
  let read db =
    let+ rows = History.playlist db ~channel ~now ~before ~most in
    let ids = List.filter_map (fun (item : History.song) ->
      Option.map (fun _ -> item.piece.piece.pc_id) item.recording) rows in
    let broadcasts = match artwork, ids with
      | None, _ | Some _, [] -> Ok []
      | Some _, _ :: _ -> Cards.airings db ids in
    rows, broadcasts in
  let+ rows, broadcasts = Database.snapshot db read in
  let covers = match artwork with
    | None -> []
    | Some lookup ->
      let images = Result.bind broadcasts (function
        | [] -> Ok []
        | items -> lookup items) in
      cached ~warn ~fallback:[] images in
  let next = List.fold_left (fun _ (item : History.song) -> seconds item.started) `Null rows in
  `Assoc [ "channel", text channel; "items", `List (List.map (song covers) rows); "next_before", next ]

let playlist ?notes db config ~now ~warn (asked : Server.asked) =
  let query = asked.query in
  let artwork = Option.map (fun shelf -> Song_page.covers shelf ~now ~path:Pictures.path) notes in
  Reply.either
    (let* ch = theirs (Pages.channel ~playlist:true config (query "ch")) in
     let* selection = theirs (song_selection query) in
     let+ page = Reply.own ~warn (song_list ?artwork db ~channel:ch.id ~now ~warn selection) in
     Reply.json page)

let public_page (page : Song_page.t) ~cover ~artist : Yojson.Safe.t =
  let show (intro : Song_page.introduction) =
    `Assoc [ "speaker", optional text intro.speaker; "text", text intro.words ] in
  let play (prior : Song_page.play) =
    `Assoc [ "title", text prior.title; "started_at", seconds prior.started ] in
  let aired = page.broadcast in
  let plays = `Assoc [ "count", `Int page.count; "recent", `List (List.map play page.recent) ] in
  `Assoc
    [ "segment", text aired.segment; "title", text aired.name; "performer", text aired.performer;
      "cover", optional text cover; "story", optional show page.introduction;
      "artist", optional Fun.id artist; "plays", plays ]

let video (aired : Cards.airing) = Option.bind aired.current (fun song -> song.video)

let videos aired =
  let entry (item : Cards.airing) =
    Option.map (fun id -> item.segment, text id) (video item) in
  `Assoc (List.filter_map entry aired)

let song_page db ~now ~enabled segment =
  let+ found = Song_page.read db ~now ~enabled segment in
  let for_host (page : Song_page.t) =
    let aired = page.broadcast in
    let code = Option.bind aired.current (fun song -> song.code) in
    `Assoc
      [ "channel", text aired.channel; "video", optional text (video aired);
        "isrc", optional (fun id -> text (Radio_recording.isrc_to_string id)) code;
        "page", public_page page ~cover:None ~artist:None ] in
  Option.map for_host found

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
  match Reply.own ~warn current with
  | Error reply -> reply
  | Ok (None, _) -> Reply.nothing_here
  | Ok (Some page, additions) ->
    let aired = page.broadcast in
    let cover, artist = match additions with
      | Some (original, extra) when original = aired -> extra
      | None | Some _ -> None, None in
    Reply.json (public_page page ~cover ~artist)

(* This receiver has no replay route. It serves the same receipts
   without links, even if an owner has kept a copy of a recording. *)
let request_status db config ~warn sent =
  let resolve name =
    let+ channel = Pages.channel config (Some name) in
    channel.id in
  Reply.either
    (let* channel, submissions = theirs (Radio_web_receipts.requested ~resolve sent) in
     let+ rows = Reply.own ~warn (Requests.follow db ~channel submissions) in
     Reply.json (Radio_web_receipts.response ~channel rows))

let source (item : Story.source) =
  `Assoc
    [ "publisher", text item.credit.cr_publisher; "url", text item.url;
      "published_at", seconds item.published_at; "expires_at", seconds (Instant.instant item.credit.cr_until);
      "verified_at", optional seconds item.verified_at ]

let speaker ~station ~credit (spoken : Piece.kept) =
  match spoken.speaker_name with
  | Some name when name <> "" -> name
  | Some _ | None ->
    match spoken.piece.pc_speaker with
    | None | Some "" -> station
    | Some handle -> credit handle

let script ~station ~credit (item : History.script) =
  let segment = item.spoken and piece = item.spoken.piece in
  let newsroom, standby = match item.role with
    | Regular -> false, false
    | Newsroom -> true, false
    | Relief -> false, true in
  `Assoc
    [ "id", text piece.pc_id; "channel", text piece.pc_channel; "kind", text (Piece.sort_to_string piece.pc_sort);
      "is_panel", `Bool piece.pc_panel; "is_newsroom", `Bool newsroom; "is_standby", `Bool standby;
      "speaker", text (speaker ~station ~credit segment); "title", optional text segment.title;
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

type script_selection = { size : int; name : string; kind : History.kind; cursor : History.cursor }

let script_selection query =
  let* size = page_size query 25 in
  let* name, kind = kind (query "kind") in
  let+ cursor = cursor query in
  { size; name; kind; cursor }

let script_list db ~channel ~station ~credit { size; name; kind; cursor } =
  let+ rows = History.scripts db ~channel ~kind ~cursor ~most:(size + 1) in
  let next = Option.bind (Laws.next_script size (List.length rows)) (List.nth_opt rows) in
  let at, id = match next with
    | None -> `Null, `Null
    | Some item -> seconds item.at, text item.spoken.piece.pc_id in
  let items = List.map (script ~station ~credit) (List.filteri (fun index _ -> index < size) rows) in
  `Assoc [ "channel", text channel; "kind", text name; "items", `List items;
           "next_before", at; "next_before_id", id ]

let scripts db config ~warn (asked : Server.asked) =
  let query = asked.query in
  Reply.either
    (let* ch = theirs (Pages.channel config (query "ch")) in
     let* selection = theirs (script_selection query) in
     let+ page = Reply.own ~warn
         (script_list db ~channel:ch.id ~station:config.name ~credit:(Config.credit config) selection) in
     Reply.json page)
