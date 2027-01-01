module Answers = Radio_search_answers
module Command = Radio_store.Command
module Fields = Radio_store.Fields
module Find = Radio_search_find
module Laws = Radio_searches_laws
module Presenters = Radio_store.Presenters
module Requests = Radio_store.Requests
module Song = Radio_store.Song
module Table = Radio_station.Table
module Text = Radio_station.Text
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

type subject = Terms of string * string option | Written of string

type request = {
  subject : subject;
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
  let* () = Table.only [ "query"; "request_id"; "compare_with"; "source"; "channel"; "queue_revision"; "limit" ] fields in
  let query_text = Text.plain ~most:1024 in
  let* query = Table.given query_text fields "query" in
  let* compare_with = Table.given query_text fields "compare_with" in
  let* asked = Table.given Text.sha256 fields "request_id" in
  let* subject = match query, compare_with, asked with
    | Some text, other, None -> Ok (Terms (text, other))
    | None, None, Some id -> Ok (Written id)
    | None, _, None | None, Some _, Some _ | Some _, _, Some _ ->
      Error "Supply query with optional compare_with, or only request_id" in
  let* channel = Table.given Text.slug fields "channel" in
  let* revision = Table.given token fields "queue_revision" in
  let* source = Table.given_or Find.All source fields "source" in
  let+ most = Table.whole ~least:1 ~most:Find.page_limit ~default:8 fields "limit" in
  { subject; channel; revision; source; most }

let request args =
  Result.bind (Table.of_json args) parse
  |> Result.map_error (fun reason -> Command.Refused { code = "invalid_input"; reason })

let channel request = request.channel
let comparing request = match request.subject with
  | Terms (_, other) -> Option.is_some other
  | Written _ -> false

let check request ~revision =
  let same = Option.equal String.equal request.revision (Some revision) in
  if Laws.same_queue (Option.is_some request.revision) same then Ok ()
  else Command.refused "queue_changed" "Read radio_status again and review the queue before resubmitting."

let listener db ~by ~(context : Radio_store.Clock.context option) ~channel id =
  match context, by with
  | Some ctx, Some presenter ->
    let ch = ctx.place.channel in
    let* () = Presenters.require_participant ctx.station ~by in
    let* () = Presenters.require_authority db ctx.station ch ~by ~at:ctx.at in
    (match ctx.programme with
     | Some programme when Option.fold channel ~none:true ~some:(String.equal ch.id) ->
       Requests.lookup db ~channel:ch.id ~presenter ~programme id
     | Some _ | None -> Command.refused "invalid_input" "The request needs its current channel and programme")
  | None, _ | Some _, None -> Command.refused "not_authorized" "A presenter is required for a request search"

type origin = Ordinary | Listener of string * Requests.lookup
type batch = { first_query : string; comparison : string option; source : origin; pending : Find.batch }

let collect ?context db services ~by (station : Find.station) (form : request) =
  let* first_query, comparison, source = match form.subject with
    | Terms (query, compare) -> Ok (query, compare, Ordinary)
    | Written id ->
      let+ asked = Command.read db (fun db -> listener db ~by ~context ~channel:form.channel id)
        |> Result.map_error (function Command.Refused { reason; _ } | Failed reason -> reason) in
      Requests.query asked, None, Listener (id, asked) in
  let queries = first_query :: Option.to_list comparison in
  let+ pending = Find.collect db services ~by station form.source ~most:form.most queries in
  { first_query; comparison; source; pending }

type page = { query : string; found : Find.found }
type t = { origin : Find.batch; first : page; second : page option; lookup : origin }

let publish batch ~now ~authorize =
  let* pages = Find.publish batch.pending ~now ~authorize in
  let first found = { query = batch.first_query; found } in
  match batch.comparison, pages with
  | None, [ found ] -> Ok { origin = batch.pending; first = first found; second = None; lookup = batch.source }
  | Some query, [ left; right ] ->
    Ok { origin = batch.pending; first = first left; second = Some { query; found = right }; lookup = Ordinary }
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
      String.equal old.address fresh.address && Laws.unchanged (old.id = fresh.id)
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

let describe airplay ~offer (item : Find.choice) =
  let* airplay = airplay item.song.id in
  let* choice = offer item.song in
  let selection = match choice with
    | None -> []
    | Some result -> [ "request_choice_id", text (Requests.choice_id result) ] in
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
  Ok (`Assoc (Song.keeper_fields song ~tags:item.song.about.de_tags @ album @ isrc @ fields @ selection), choice)

type reply = { fields : Fields.fields; notes : Track.t list; delivered : unit -> unit }

let read ?context db ~by station pages ~airplay =
  let* () = Find.verify pages.origin db ~by station in
  let* () = confirm db pages in
  let* airplay = Command.failed (airplay (ids pages)) in
  let offer song = match pages.lookup with
    | Ordinary -> Ok None
    | Listener _ -> Result.map Option.some (Requests.offer db song) in
  let render page =
    let* choices = Find.choices db station (names page.found.songs) in
    let+ shown = Masc_result_list.map (describe airplay ~offer) choices in
    let rows, selections = List.split shown in
    let fields =
      [ "query", text page.query; "count", `Int (List.length rows); "tracks", `List rows ] @ gaps page.found in
    fields, List.map (fun (item : Find.choice) -> item.song.id) choices, List.filter_map Fun.id selections in
  let* first, left, choices = Command.failed (render pages.first) in
  match pages.second with
  | None ->
    (match pages.lookup with
     | Ordinary -> Ok { fields = first; notes = left; delivered = Fun.id }
     | Listener (id, asked) ->
       let* current = listener db ~by ~context ~channel:None id in
       if current <> asked then Command.refused "request_changed" "Read this listener request again"
       else
         let+ delivered = Requests.after_search db asked choices in
         { fields = ("request_id", text id) :: ("untrusted_listener_data", `Bool true) :: first;
           notes = left; delivered })
  | Some page ->
    let+ second, right, _ = Command.failed (render page) in
    { fields = first @ [ "comparison", `Assoc second ];
      notes = Laws.alternating left right; delivered = Fun.id }
