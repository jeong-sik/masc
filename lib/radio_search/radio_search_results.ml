module Answers = Radio_search_answers
module Command = Radio_store.Command
module Fields = Radio_store.Fields
module Find = Radio_search_find
module Laws = Radio_searches_laws
module Song = Radio_store.Song
module Table = Radio_station.Table
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

type request = {
  query : string;
  compare_with : string option;
  channel : string option;
  revision : string option;
  source : Find.wanted;
  most : int;
}

let source = function
  | "all" -> Ok Find.All
  | "catalog" -> Ok Find.In_catalog
  | name ->
    match Track.source_of_string name with
    | Some provider -> Ok (Find.From provider)
    | None -> Error "Unknown music service"

(* This is the exact opaque token the caller saw on radio_status. *)
let token value =
  if Addon_records.Json.is_blank value || String.contains value '\000' then Error "must be a non-empty string"
  else Ok value

let parse args =
  let* fields = Table.table "radio_search" args in
  let* () = Table.only [ "query"; "compare_with"; "source"; "channel"; "queue_revision"; "limit" ] fields in
  let query_text = Text.plain ~most:1024 in
  let* query = Table.required query_text fields "query" in
  let* compare_with = Table.given query_text fields "compare_with" in
  let* channel = Table.given Text.slug fields "channel" in
  let* revision = Table.given token fields "queue_revision" in
  let* source = Table.given_or Find.All source fields "source" in
  let+ most = Table.whole ~least:1 ~most:Find.page_limit ~default:8 fields "limit" in
  { query; compare_with; channel; revision; source; most }

let request args =
  Result.bind (Table.of_json args) parse
  |> Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason })

let channel request = request.channel
let comparing request = Option.is_some request.compare_with

let check request ~revision =
  let same = Option.equal String.equal request.revision (Some revision) in
  if Laws.same_queue (Option.is_some request.revision) same then Ok ()
  else Command.refused "queue_changed" "Read radio_status again and review the queue before resubmitting."

type batch = { form : request; pending : Find.batch }

let collect db services ~by (station : Find.station) form =
  let queries = form.query :: Option.to_list form.compare_with in
  let+ pending = Find.collect db services ~by station form.source ~most:form.most queries in
  { form; pending }

type page = { query : string; found : Find.found }
type t = { origin : Find.batch; first : page; second : page option }

let publish batch ~now ~authorize =
  let* pages = Find.publish batch.pending ~now ~authorize in
  let first found = { query = batch.form.query; found } in
  match batch.form.compare_with, pages with
  | None, [ found ] -> Ok { origin = batch.pending; first = first found; second = None }
  | Some query, [ left; right ] ->
    Ok { origin = batch.pending; first = first left; second = Some { query; found = right } }
  | (None | Some _), _ -> Error (Command.Failed "The catalogue did not return one page per query")

let all pages =
  pages.first.found.songs @ Option.fold ~none:[] ~some:(fun page -> page.found.songs) pages.second

let names songs = List.map (fun (song : Tracks.kept) -> song.id) songs
let ids pages = names (all pages)

let candidates pages =
  Laws.candidates (Option.is_some pages.second) (ids pages)

(* Link resolution can add an album or a sibling. If it replaced a
   recording the presenter selected, the result must be requested anew. *)
let confirm db pages =
  let expected = all pages in
  let* actual = Command.failed (Tracks.by_ids db (names expected)) in
  let rec unchanged expected actual =
    match expected, actual with
    | [], [] -> true
    | (old : Tracks.kept) :: xs, (fresh : Tracks.kept) :: ys ->
      let before = old.about and now = fresh.about in
      Laws.unchanged (old.id = fresh.id)
        (String.equal before.de_artist now.de_artist) (String.equal before.de_title now.de_title)
        (Int.equal before.de_seconds now.de_seconds) (Option.equal String.equal before.de_file now.de_file)
      && unchanged xs ys
    | [], _ :: _ | _ :: _, [] -> false in
  if unchanged expected actual then Ok ()
  else Command.refused "recording_changed" "A recording changed during comparison. Search again."

let text value = `String value

let unregistered (page : Answers.page) =
  `Assoc [ "source", text (Track.source_to_string (Track.source page.place.id));
           "artist", text page.artist; "title", text page.title; "url", text page.place.address;
           "seconds", Option.fold page.seconds ~none:`Null ~some:(fun seconds -> `Int seconds) ]

let gaps (page : Find.found) =
  let names = List.map (fun (service, _reason) -> Track.source_to_string service) page.unanswered in
  let missed = match List.sort_uniq String.compare names with
    | [] -> []
    | services -> [ "unanswered", `List (List.map text services) ] in
  let rejected = match page.unregistered with
    | [] -> []
    | songs -> [ "unregistered", `List (List.map unregistered songs) ] in
  missed @ rejected

let describe airplay (item : Find.choice) =
  let* airplay = airplay item.song.id in
  let original = Song.from_catalog item.song in
  let song = { original with album = item.album; year = item.year; isrc = item.isrc } in
  (* The search response always names both fields. A missing album is
     the empty string on the wire. A missing recording number is null. *)
  let album = match item.album with None -> [ "album", text "" ] | Some _ -> [] in
  let isrc = match item.isrc with None -> [ "isrc", `Null ] | Some _ -> [] in
  let sources =
    List.map (fun (provider, track) -> Track.source_to_string provider, text (Track.to_string track))
      item.recordings
    |> List.sort (fun (left, _) (right, _) -> String.compare left right) in
  let fields =
    [ "providers", `List (List.map (fun (source, _) -> text source) sources);
      "recordings", `Assoc sources; "recently_played", `Bool item.rests;
      "auto_sources", `List (List.map (fun service -> text (Track.source_to_string service)) item.automatic);
      "airplay", airplay ] in
  Ok (`Assoc (Song.keeper_fields song ~tags:item.song.about.de_tags @ album @ isrc @ fields))

type reply = { fields : Fields.fields; notes : Track.t list }

let read db ~by station pages ~airplay =
  let* () = Find.verify pages.origin db ~by station in
  let* () = confirm db pages in
  let* airplay = Command.failed (airplay (ids pages)) in
  let render page =
    let* choices = Find.choices db station (names page.found.songs) in
    let+ rows = Masc_result_list.map (describe airplay) choices in
    let fields =
      [ "query", text page.query; "count", `Int (List.length rows); "tracks", `List rows ] @ gaps page.found in
    fields, List.map (fun (item : Find.choice) -> item.song.id) choices in
  let* first, left = Command.failed (render pages.first) in
  match pages.second with
  | None -> Ok { fields = first; notes = left }
  | Some page ->
    let+ second, right = Command.failed (render page) in
    { fields = first @ [ "comparison", `Assoc second ]; notes = Laws.alternating left right }
