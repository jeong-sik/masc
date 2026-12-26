module Catalog = Radio_catalog_laws
module Config = Radio_station.Config
module Copy = Radio_store_copy
module Instant = Radio_store_instant
module Laws = Radio_scripts_laws
module Piece = Radio_store_piece
module Recordings = Radio_store_recordings
module Script = Radio_store_script
module Track = Radio_station.Track
module Tracks = Radio_store_tracks

open Result.Syntax

type take = {
  channel : string;
  recording : Copy.recording;
  listen_for : string option;
  heard : float;
  script : string;
  revision : int;
}

type stock = { takes : take list; unreadable : int }

let matches (row : Tracks.kept) (copy : Copy.recording) =
  (* The catalog and the approved revision each check the source
     against the typed id on input. *)
  row.id = copy.track && String.equal row.about.de_artist copy.artist &&
  String.equal row.about.de_title copy.title && Int.equal row.about.de_seconds copy.seconds

let hearing ~before (script : Script.kept) (track : Tracks.kept) (review : Script.review)
    (intro : Piece.kept) (song : Piece.kept) (copy : Copy.song) =
  match intro.started_at, intro.ends_at, song.started_at, song.ends_at with
  | Some introduced, Some spoken, Some heard, Some ended when track.about.de_seconds > 0 ->
    let* decision = Instant.exact "time of approval" review.decided_at in
    let* introduction = Instant.exact "introduction start" introduced in
    let* left = Instant.exact "introduction end" spoken in
    let* first = Instant.exact "song start" heard in
    let* stop = Instant.exact "song end" ended in
    let* length = Instant.duration "catalog length" (float_of_int track.about.de_seconds) in
    if first > max_int - length then Error "the catalog length overflows the station clock"
    else
      let cleared = Laws.reviewed_intro script.script review.by decision introduction in
      let full = Laws.full_hearing introduction left first stop length before in
      let note = Option.equal String.equal song.piece.pc_words copy.listen_for in
      if Laws.reusable cleared full (matches track copy.recording) note then
        Ok (Some { channel = script.channel; recording = copy.recording;
                   listen_for = copy.listen_for; heard; script = script.script.sc_id;
                   revision = script.version.revision })
      else Ok None
  | _ -> Ok None

let approved ~before ((script : Script.kept), (track : Tracks.kept)) =
  match script.version.review, script.voice, script.song, Copy.song script.version.copy with
  | Some review, Some intro, Some song, Some copy when Catalog.reserve_source (Track.source track.id) ->
    hearing ~before script track review intro song copy
  | _ -> Ok None

let candidates db ~channel ~before ?script () =
  let* cutoff = Instant.exact "reserve cutoff" before in
  let+ pairs = Script.aired_pairs db ~channel ~before ?script () in
  let collect stock row =
    match Result.bind row (approved ~before:cutoff) with
    | Ok (Some take) -> { stock with takes = take :: stock.takes }
    | Ok None -> stock
    | Error _ -> { stock with unreadable = stock.unreadable + 1 } in
  let stock = List.fold_left collect { takes = []; unreadable = 0 } pairs in
  { stock with takes = List.rev stock.takes }

let reviewed db ~channel ~before =
  let+ valid = candidates db ~channel ~before () in
  let seen = Hashtbl.create 32 in
  let first take =
    let track = take.recording.track in
    if Hashtbl.mem seen track then false
    else (Hashtbl.add seen track (); true) in
  { valid with takes = List.filter first valid.takes }

let current db ~before take =
  let+ present = candidates db ~channel:take.channel ~before ~script:take.script () in
  match present.takes with
  | [ same ] -> String.equal same.script take.script && Int.equal same.revision take.revision &&
    Float.equal same.heard take.heard && same.recording = take.recording &&
    Option.equal String.equal same.listen_for take.listen_for
  | [] | _ :: _ :: _ -> false

let playable db (station : Config.t) ~current ids =
  let* tracks = Tracks.by_ids db ids in
  let* sources =
    if not station.prefer_auto_sources then Ok (List.map (Fun.const []) tracks)
    else
      let access = Recordings.access station ~current in
      let wanted = List.map (fun (track : Tracks.kept) -> track.id, track.about) tracks in
      Recordings.automatic db access ~ordering:false ~ready:(Fun.const false) wanted in
  let rec permitted kept tracks sources = match tracks, sources with
    | [], [] -> Ok (List.rev kept)
    | (track : Tracks.kept) :: rest, options :: later ->
      let blocked = List.mem (Track.to_string track.id) station.unavailable_youtube_embeds in
      let video = List.exists (Catalog.same_source Youtube) options in
      let admitted = Catalog.may_announce (Track.source track.id) blocked station.prefer_auto_sources video in
      permitted (if admitted then track.id :: kept else kept) rest later
    | [], _ :: _ | _ :: _, [] -> Error "the sources and recordings do not correspond" in
  permitted [] tracks sources
