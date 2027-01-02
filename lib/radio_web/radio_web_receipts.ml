module Requests = Radio_store.Requests
module Voice = Radio_sounds.Voice
open Result.Syntax

let optional f = function None -> `Null | Some value -> f value
let text s = `String s
let seconds t = `Float t

(* A page of 32-digit submission IDs and a channel fits in the 4 KiB POST body. *)
let most_receipts = 100

let requested ~resolve sent =
  let submission = function
    | `String proof -> Requests.submission proof
    | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null ->
      Error "A submission ID must be text" in
  match sent with
  | [ "channel", `String name; "submission_ids", `List ids ]
  | [ "submission_ids", `List ids; "channel", `String name ]
    when name <> "" && ids <> [] && List.compare_length_with ids most_receipts <= 0 ->
    let* channel = resolve name in
    let+ submissions = Masc_result_list.map submission ids in
    channel, submissions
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
  let link (address : Requests.replay) =
    `Assoc [ "programme_id", text address.programme_id; "segment_id", text address.segment_id ] in
  `Assoc
    [ "query", text entry.requested; "created_at", seconds entry.received_at;
      "state", text state; "kind", answer; "started_at", started; "ended_at", ended; "replay", optional link entry.replay ]

let response ~channel rows =
  `Assoc [ "channel", text channel; "items", `List (List.map (optional receipt) rows) ]

(* Missing and unsafe recordings suppress only that link. The replay route
   checks the actual bytes and their publication again before serving them. *)
let available ~folder name =
  match Voice.of_string name with
  | None -> false
  | Some file ->
    match Voice.look ~single_link:true ~folder file with
    | Ok (Some _) -> true
    | Ok None | Error _ -> false

let protocol = `Assoc [ "radio_receipts", `Int 1 ]

let read ~state ~now sent =
  let invalid = `Assoc [ "invalid", `Bool true ] in
  match requested ~resolve:Radio_station.Text.slug sent with
  | Error _ -> invalid
  | Ok (channel, submissions) ->
    let folder = Filename.concat state "audio" in
    (* A station may reopen or replace its file. Only this query owns the
       handle, and a transient opening failure never poisons the protocol. *)
    let module Database = Radio_store.Database in
    match Database.archive ~state with
    | Error _ -> `Assoc [ "unavailable", text "archive_open" ]
    | Ok db ->
      Fun.protect ~finally:(fun () -> Database.close db) (fun () ->
        match Requests.follow_with_replay db ~now ~available:(available ~folder) ~channel submissions with
        | Error _ -> `Assoc [ "unavailable", text "receipt_read" ]
        | Ok rows -> `Assoc [ "ok", response ~channel rows ])
