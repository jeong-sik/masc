module Database = Radio_store.Database
module Archive = Radio_store.Replay
module History = Radio_web_history
module Receipts = Radio_web_receipts
module Replay = Radio_web_replay
module Text = Radio_station.Text
open Result.Syntax

let protocol = `Assoc [ "radio_archive", `Int 1 ]

type query =
  | Follow of float * string * Radio_store.Requests.submission list
  | Programmes of float * string
  | Transcript of float * string * string
  | Recording of float * string
  | Song of float * string * string list
  | Identifiers of string list

let clock = function
  | `Float at -> Ok at
  | `Int at -> Ok (float_of_int at)
  | _ -> Error "Expected the station clock"

let check read = function
  | `String value -> read value
  | _ -> Error "Expected a name"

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
  | `List [ `String "identifiers"; `List segments ] ->
    let+ ids = Masc_result_list.map (check Text.sha256) segments in
    Identifiers ids
  | _ -> Error "Unknown archive question"

let unavailable stage = `Assoc [ "unavailable", `String stage ]

let using ~state open_ close stage read =
  match open_ ~state with
  | Error _ -> unavailable "archive_open"
  | Ok db ->
    Fun.protect ~finally:(fun () -> close db) (fun () ->
      match read db with
      | Error _ -> unavailable stage
      | Ok data -> `Assoc [ "ok", data ])

let present value = Option.value value ~default:`Null

let answer ~state line =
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
  | Ok (Identifiers segments) ->
    database "identifiers_read" (fun db -> History.identifiers db segments)
