module Database = Radio_store.Database
module Archive = Radio_store.Replay
module History = Radio_web_history
module Notes = Radio_store.Notes
module Pictures = Radio_web_pictures
module Receipts = Radio_web_receipts
module Replay = Radio_web_replay
module Song_page = Radio_store.Song_page
module Text = Radio_station.Text
open Result.Syntax

let protocol = `Assoc [ "radio_archive", `Int 3 ]

type query =
  | Follow of float * string * Radio_store.Requests.submission list
  | Programmes of float * string
  | Transcript of float * string * string
  | Recording of float * string
  | Song of float * string * string list
  | Bad_query of string
  | Playlist of float * string * History.song_selection
  | Scripts of string * string * (string * string) list * History.script_selection
  | Artwork of float * string list * Radio_recording.isrc option
  | Picture of float * string

let clock = function
  | `Float at -> Ok at
  | `Int at -> Ok (float_of_int at)
  | _ -> Error "Expected the station clock"

let check read = function
  | `String value -> read value
  | _ -> Error "Expected a name"

let notes_clock time =
  let* now = clock time in
  let+ _ = Radio_store.Instant.exact "song notes" now in
  now

let recording = function
  | `Null -> Ok None
  | `String value ->
    (match Radio_recording.isrc_of_string value with
     | Some code when String.equal (Radio_recording.isrc_to_string code) value -> Ok (Some code)
     | Some _ | None -> Error "Invalid recording number")
  | _ -> Error "Expected a recording number or null"

let fields read entries =
  match Addon_records.Json.repeated (List.map fst entries) with
  | Some _ -> Error "Repeated history field"
  | None -> Masc_result_list.map read entries

let parameters allowed entries =
  let read = function
    | name, `String value when List.mem name allowed -> Ok (name, value)
    | _ -> Error "Unknown or non-text history parameter" in
  let+ values = fields read entries in
  fun name -> List.assoc_opt name values

let credit (key, value) =
  let* name = Text.handle key in
  let+ display = check (Text.plain ~most:40) value in
  name, display

let query line =
  let* request = Addon_records.Json.of_string line in
  match request with
  | `List [ `String "follow"; time; `Assoc body ] ->
    let* now = clock time in
    let+ channel, ids = Receipts.requested ~resolve:Text.slug body in
    Follow (now, channel, ids)
  | `List [ `String "programmes"; time; channel ] ->
    let* now = clock time in
    let+ channel = check Text.slug channel in
    Programmes (now, channel)
  | `List [ `String "transcript"; time; channel; key ] ->
    let* now = clock time in
    let* channel = check Text.slug channel in
    let+ key = check Text.sha256 key in
    Transcript (now, channel, key)
  | `List [ `String "recording"; time; segment ] ->
    let* now = clock time in
    let+ segment = check Text.sha256 segment in
    Recording (now, segment)
  | `List [ `String "song"; time; segment; `List enabled ] ->
    let* now = clock time in
    let* segment = check Text.sha256 segment in
    let+ channels = Masc_result_list.map (check Text.slug) enabled in
    Song (now, segment, channels)
  | `List [ `String "playlist"; time; channel; `Assoc args ] ->
    let* now = clock time in
    let* channel = check Text.slug channel in
    let+ get = parameters [ "limit"; "before" ] args in
    (match History.song_selection get with
     | Error reason -> Bad_query reason
     | Ok selection -> Playlist (now, channel, selection))
  | `List [ `String "scripts"; channel; `Assoc args; station; `Assoc roster ] ->
    let* channel = check Text.slug channel in
    let* station = check (Text.plain ~most:80) station in
    let* credits = fields credit roster in
    let+ get = parameters [ "limit"; "kind"; "before"; "before_id" ] args in
    (match History.script_selection get with
     | Error reason -> Bad_query reason
     | Ok selection -> Scripts (channel, station, credits, selection))
  | `List [ `String "artwork"; time; `List videos; code ] ->
    let* now = notes_clock time in
    let* videos = Masc_result_list.map (check Text.video_id) videos in
    let+ code = recording code in
    Artwork (now, videos, code)
  | `List [ `String "picture"; time; key ] ->
    let* now = notes_clock time in
    let+ key = check Text.sha256 key in
    Picture (now, key)
  | _ -> Error "Unknown archive question"

let unavailable stage = `Assoc [ "unavailable", `String stage ]
let ok data = `Assoc [ "ok", data ]

let with_handle db close stage read =
  Fun.protect ~finally:(fun () -> close db) (fun () ->
    match read db with
    | Error _ -> unavailable stage
    | Ok data -> ok data)

let using ~state open_ close stage read =
  match open_ ~state with
  | Error _ -> unavailable "archive_open"
  | Ok db -> with_handle db close stage read

let with_notes notes stage ~empty read =
  let opened = match notes with
    | None -> Ok None
    | Some directory -> Notes.archive ~directory in
  match opened with
  | Error _ -> unavailable "notes_open"
  | Ok None -> ok empty
  | Ok (Some shelf) -> with_handle shelf Notes.close stage read

let present value = Option.value value ~default:`Null

let covers ~now directory items =
  let* shelf = Notes.archive ~directory in
  match shelf with
  | None -> Ok []
  | Some shelf ->
    Fun.protect ~finally:(fun () -> Notes.close shelf)
      (fun () -> Song_page.covers shelf ~now ~path:Pictures.path items)

let artwork (covers, artist) =
  let entry (video, url) = video, `String url in
  `Assoc [ "covers", `Assoc (List.map entry covers); "artist", present artist ]

let picture ((image : Notes.picture), expires) =
  `Assoc [ "mime", `String image.mime; "body", `String (Base64.encode_string image.data);
           "expires_at", `Float expires ]

let answer ?notes ~state line =
  let archive stage read = using ~state Archive.open_ Archive.close stage read in
  let database stage read = using ~state Database.archive Database.close stage read in
  match query line with
  | Error _ -> `Assoc [ "invalid", `Bool true ]
  | Ok (Follow (now, channel, ids)) ->
    database "receipt_read" (fun db -> Receipts.read db ~state ~now ~channel ids)
  | Ok (Programmes (now, channel)) ->
    archive "programme_read" (fun db -> Replay.listing db ~now ~channel)
  | Ok (Transcript (now, channel, programme)) ->
    archive "transcript_read" (fun db ->
      Result.map present (Replay.transcript db ~now ~channel ~programme))
  | Ok (Recording (now, segment)) ->
    archive "recording_read" (fun db ->
      let+ found = Archive.recording db ~now segment in
      match found with
      | None -> `Null
      | Some take -> `Assoc [ "channel", `String take.channel; "file", `String take.file ])
  | Ok (Song (now, segment, channels)) ->
    let enabled channel = List.exists (String.equal channel) channels in
    database "song_read" (fun db -> Result.map present (History.song_page db ~now ~enabled segment))
  | Ok (Bad_query reason) -> `Assoc [ "bad_query", `String reason ]
  | Ok (Playlist (now, channel, selection)) ->
    let artwork = Option.map (covers ~now) notes in
    let missing = ref false in
    let warn _ = missing := true in
    let page = database "playlist_read" (fun db ->
      History.song_list ?artwork db ~channel ~now ~warn selection) in
    (match page with
     | `Assoc fields when !missing -> `Assoc (("artwork", `String "unavailable") :: fields)
     | _ -> page)
  | Ok (Scripts (channel, station, credits, selection)) ->
    let credit handle = Option.value ~default:handle (List.assoc_opt handle credits) in
    database "scripts_read" (fun db -> History.script_list db ~channel ~station ~credit selection)
  | Ok (Artwork (now, videos, code)) ->
    with_notes notes "artwork_read" ~empty:(artwork ([], None)) (fun shelf ->
      Result.map artwork (Song_page.artwork shelf ~now ~path:Pictures.path ~videos ~code))
  | Ok (Picture (now, key)) ->
    with_notes notes "picture_read" ~empty:`Null (fun shelf ->
      let+ found = Notes.picture shelf ~now key in
      Option.fold ~none:`Null ~some:picture found)
