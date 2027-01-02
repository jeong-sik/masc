module Answers = Radio_search_answers
module Json = Addon_records.Json
module Laws = Radio_searches_laws
module Links = Radio_search_links
module Search = Radio_store.Search
module Services = Radio_search_services
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

type access = Catalog | Online of Services.t

type offer =
  | Known of Tracks.kept
  | Sold of Answers.t
  | Described of Answers.page

type offers = {
  offers : offer list;
  unanswered : (Track.source * string) list;
}

let name = function
  | Known { about; _ } -> about.de_artist, about.de_title
  | Sold { song; _ } -> song.about.de_artist, song.about.de_title
  | Described { artist; title; _ } -> artist, title

let one_name offer = let artist, title = name offer in Search.normal (artist ^ " " ^ title)
let same_name a b = String.equal (one_name a) (one_name b)

let by_words db services ~country ~most ~unanswered text =
  let+ known = Search.songs db text in
  let known = List.map (fun song -> Known song) (List.take most known) in
  let is_full = List.compare_length_with (Laws.distinct same_name known) most >= 0 in
  let sold, unanswered = match services with
    | Catalog -> [], unanswered
    | Online _ when is_full -> [], unanswered
    | Online services ->
      let { Links.songs; silent } = Services.named_on_itunes services ~country ~most text in
      List.map (fun song -> Sold song) songs,
      unanswered @ Option.to_list (Option.map (fun reason -> Radio_catalog_laws.Apple_music, reason) silent) in
  { offers = Laws.listed same_name most known sold; unanswered }

let by_link db services ~country ~most text (place : Track.place) =
  let* known = Tracks.find db place.id in
  match known, services with
  | Some song, _ -> Ok { offers = [ Known song ]; unanswered = [] }
  | None, Catalog when Track.is_a_bare_video place.id text ->
    by_words db Catalog ~country ~most ~unanswered:[] text
  | None, Catalog -> Ok { offers = []; unanswered = [] }
  | None, Online services ->
    match Services.described services ~country place with
    | Ok song -> Ok { offers = [ Sold song ]; unanswered = [] }
    | Error { page; trouble } ->
      let unanswered =
        Option.to_list (Option.map (fun reason -> Track.source place.id, reason) trouble) in
      match page with
      | Some page -> Ok { offers = [ Described page ]; unanswered }
      | None when Track.is_a_bare_video place.id text -> by_words db (Online services) ~country ~most ~unanswered text
      | None -> Ok { offers = []; unanswered }

let offers db services ~country ~most text =
  let text = Json.stripped text in
  match Track.of_link text with
  | Some place -> by_link db services ~country ~most text place
  | None ->
    if String.equal text "" then Ok { offers = []; unanswered = [] }
    else by_words db services ~country ~most ~unanswered:[] text
