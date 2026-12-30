module Answers = Radio_search_answers
module Command = Radio_store.Command
module Database = Radio_store.Database
module Json = Addon_records.Json
module Laws = Radio_searches_laws
module Links = Radio_search_links
module Order = Radio_search_order
module Recordings = Radio_store.Recordings
module Services = Radio_search_services
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

type wanted =
  | All
  | In_catalog
  | From of Track.source

type station = {
  country : string;
  automatic_first : bool;
  access : Recordings.access;
  ready : Recordings.candidate -> bool;
  rests : Track.t -> Tracks.details -> bool;
}

type found = {
  songs : Tracks.kept list;
  unanswered : (Track.source * string) list;
  unregistered : Answers.page list;
}

(* -- Songs in their order. -- *)

type song = { id : Track.t; about : Tracks.details }

let of_catalog (kept : Tracks.kept) = { id = kept.id; about = kept.about }

let placed db station ~asked songs =
  let+ automatic =
    if station.automatic_first then
      Recordings.automatic db station.access ~ordering:true ~ready:station.ready
        (List.map (fun song -> song.id, song.about) songs)
    else Ok (List.map (fun _ -> []) songs) in
  List.map2 (fun song sources ->
    Order.choice ~asked ~played:(station.rests song.id song.about) ~automatic:(sources <> []) song.id song.about song)
    songs automatic

(* Songs of the catalog that a page of [most] is chosen from. *)
let shortlist station wanted ~most songs = match wanted with
  | All ->
    let ready { id; about } = station.ready (Recordings.itself station.access id about) in
    Order.shortlist ~ready ~most songs
  | In_catalog | From _ -> Order.unplayed_first ~most:(2 * most) songs

(* -- What one text finds. Only the songs that a service told are not in the
   catalog yet. -- *)

type hit =
  | Kept of Track.t
  | New of Answers.t
  | Words of { asked : string; known : Track.t list; told : Answers.t list; videos : Answers.t list }

type heard = {
  hit : hit;
  missed : (Track.source * string) list;
  untaken : Answers.page list;
}

let nothing = Words { asked = ""; known = []; told = []; videos = [] }

(* No service gives more songs at once. *)
let most_told = 12

let ask services ~country ~most text : Track.source -> Links.findings = function
  | Spotify -> Services.named_on_spotify services ~country ~most text
  | Apple_music -> Services.named_on_apple services ~country ~most text
  | Youtube -> Services.named_on_youtube services ~most text
  | Soundcloud | Vault | Local -> Links.of_one (Ok [])

let same_source : Track.source -> Track.source -> bool = ( = )

let whom_to_ask services station wanted ~most text shown =
  let known { id; about } =
    { Laws.kn_from = Track.source id; kn_typed = Order.is_typed ~asked:text about;
      kn_rests = station.rests id about } in
  let shown = List.map known shown and services = Services.searched services in
  let asked want = Laws.asked same_source (Order.has_both text) most shown want services in
  match wanted with
  | In_catalog -> []
  | All -> asked Laws.From_all
  | From one -> asked (Laws.From_one one)

let by_words db services station wanted ~most ~missed text =
  let source = match wanted with From source -> Some source | All | In_catalog -> None in
  let* known = Radio_store.Search.songs db ?source text in
  let+ songs = placed db station ~asked:text (List.map of_catalog known) in
  let shown = shortlist station wanted ~most songs in
  let answers =
    Eio.Fiber.List.map (fun source ->
      source, ask services ~country:station.country ~most:(min most most_told) text source)
      (whom_to_ask services station wanted ~most text shown) in
  let songs source =
    Option.fold (List.assoc_opt source answers) ~none:[] ~some:(fun (found : Links.findings) -> found.songs) in
  let missed =
    missed @ List.filter_map (fun (source, (found : Links.findings)) ->
      Option.map (fun reason -> source, reason) found.silent) answers in
  let told = songs Spotify @ songs Apple_music in
  let told, videos = match wanted with
    | All -> told, songs Youtube
    | In_catalog | From _ -> told @ List.take most (songs Youtube), [] in
  let known = List.map (fun (song : Tracks.kept) -> song.id) known in
  { hit = Words { asked = text; known; told; videos }; missed; untaken = [] }

let by_link db services station wanted ~most text (place : Track.place) =
  let* known = Tracks.find db place.id in
  match known with
  | Some song -> Ok { hit = Kept song.id; missed = []; untaken = [] }
  | None ->
    match Services.linked services ~country:station.country place with
    | Ok song -> Ok { hit = New song; missed = []; untaken = [] }
    | Error { page; trouble } ->
      let missed =
        Option.to_list (Option.map (fun reason -> Track.source place.id, reason) trouble) in
      match page with
      | None when Track.is_a_bare_video place.id text -> by_words db services station wanted ~most ~missed text
      | Some _ | None -> Ok { hit = nothing; missed; untaken = Option.to_list page }

let hear db services station wanted ~most text =
  let text = Json.stripped text in
  let takes source = match wanted with
    | All -> true
    | In_catalog -> false
    | From one -> same_source one source in
  match Track.of_link text with
  | Some place when takes (Track.source place.id) -> by_link db services station wanted ~most text place
  | Some _ | None ->
    if String.equal text "" then Ok { hit = nothing; missed = []; untaken = [] }
    else by_words db services station wanted ~most ~missed:[] text

(* -- The page of a text. -- *)

let track (found : Answers.t) = found.song.place.id
let one_song a b = a.id = b.id

(* Videos that the catalog may get. A song that is queued somewhere stays as it is. *)
let previews db videos =
  let+ details = Tracks.preview db (List.map (fun (video : Answers.t) -> video.song) videos) in
  List.map2 (fun video about -> { id = track video; about }) videos details

let page db station wanted ~most ~asked ~known ~others ~saved =
  let* known = Tracks.by_ids db known in
  let* known = placed db station ~asked (List.map of_catalog known) in
  let now song = Option.value (List.find_opt (one_song song) others) ~default:song in
  let all = Laws.distinct one_song (List.map now (shortlist station wanted ~most known) @ others) in
  let+ all = placed db station ~asked all in
  match wanted with
  | All -> Order.page ~saved:(fun song -> List.mem song.id saved) ~most all
  | In_catalog | From _ -> Order.unplayed_first ~most all

let kept db ids =
  let+ songs = Tracks.by_ids db ids in
  List.map of_catalog songs

(* The videos that would be on the page, in its order. *)
let wanted_videos db station wanted ~most = function
  | Kept _ | New _ | Words { videos = []; _ } -> Ok []
  | Words { asked; known; told; videos } ->
    let* others = kept db (List.map track told) in
    let* previews = previews db videos in
    let+ page = page db station wanted ~most ~asked ~known ~others:(others @ previews) ~saved:[] in
    List.filter_map (fun song -> List.find_opt (fun video -> track video = song.id) videos) page

let final db station wanted ~most hit saved = match hit with
  | Kept id -> Ok [ id ]
  | New song -> Ok [ track song ]
  | Words { asked; known; told; videos } ->
    let saved = List.map track saved in
    let videos = List.filter (fun video -> List.mem video saved) (List.map track videos) in
    let* others = kept db (List.map track told @ videos) in
    let+ page = page db station wanted ~most ~asked ~known ~others ~saved in
    List.map (fun song -> song.id) page

(* A batch contains observations only. The caller may wait for external
   stores here, without holding the catalogue's writer. *)
type batch = {
  origin : Database.t;
  by : string option;
  market : string;
  wanted : wanted;
  most : int;
  pages : heard list;
}

let page_limit = 20

let collect db services ~by (station : station) wanted ~most texts =
  if most < 1 || most > page_limit then Error (Printf.sprintf "Choose from one to %d songs" page_limit)
  else
    let+ pages =
      Masc_result_list.map Fun.id (Eio.Fiber.List.map (hear db services station wanted ~most) texts) in
    { origin = db; by; market = station.country; wanted; most; pages }

let write writer ~by ~at songs =
  Masc_result_list.iter (fun (found : Answers.t) ->
    Tracks.add ~youtube_explicit_credit:found.youtube_explicit_credit writer found.song ~by ~at) songs

(* Every page sees the same catalogue, including the first writes of
   this transaction. If preview, selection or a later write fails,
   [publish] rolls all of them back. No service is contacted in this part. *)
let register writer ~by ~at (station : station) batch =
  let db = Database.reading writer in
  let wanted = batch.wanted and most = batch.most in
  let told { hit; _ } = match hit with
    | Kept _ -> []
    | New song -> [song]
    | Words { told; _ } -> told in
  let* () = write writer ~by ~at (List.concat_map told batch.pages) in
  let* saved = Masc_result_list.map
      (fun { hit; _ } -> wanted_videos db station wanted ~most hit) batch.pages in
  let* () = write writer ~by ~at (List.concat saved) in
  (* A saved video may give a listener without a service another way to hear a song. *)
  Masc_result_list.map (fun ({ hit; missed; untaken }, saved) ->
    let* page = final db station wanted ~most hit saved in
    let+ songs = Tracks.by_ids db page in
    { songs; unanswered = missed; unregistered = untaken }) (List.combine batch.pages saved)

let verify batch db ~by (station : station) =
  if db != batch.origin || not (Option.equal String.equal batch.by by) then
    Error (Command.Failed "Search results belong to their original catalogue and caller")
  else if not (String.equal batch.market station.country) then
    Command.refused "station_changed" "The station's country changed during search"
  else Ok ()

let publish batch ~now ~authorize =
  Command.in_one_piece batch.origin ~now (fun writer ~now:at ->
    let db = Database.reading writer in
    let* station = authorize db ~by:batch.by ~at in
    let* () = verify batch db ~by:batch.by station in
    (* An authorization refusal precedes all writes. A later failure
       must abort the transaction, including the first page. *)
    Command.failed (register writer ~by:batch.by ~at station batch))

let songs db services ~by ~now ~station wanted ~most texts =
  let* before = station () in
  let* batch = collect db services ~by before wanted ~most texts in
  let authorize _ ~by:_ ~at:_ = Command.failed (station ()) in
  Result.map_error (function Command.Refused { reason; _ } | Failed reason -> reason)
    (publish batch ~now ~authorize)

(* -- Recordings. -- *)

type choice = {
  song : Tracks.kept;
  rests : bool;
  recordings : (Track.source * Track.t) list;
  isrc : Radio_recording.isrc option;
  album : string option;
  year : int option;
  automatic : Track.source list;
}

let same_recording : Recordings.key -> Recordings.key -> bool = ( = )

let choice db (station : station) (song : Tracks.kept) others =
  let* siblings = Recordings.siblings db song.id in
  let same (a : Tracks.kept) (b : Tracks.kept) = a.id = b.id in
  let all = Laws.distinct same (song :: others @ siblings) in
  let+ automatic =
    Recordings.automatic db station.access ~ordering:false ~ready:station.ready
      (List.map (fun (one : Tracks.kept) -> one.id, one.about) all) in
  let of_one_source (a, _) (b, _) = same_source a b in
  let first read = Laws.first_known (fun (one : Tracks.kept) -> read one.about) all in
  { song; rests = station.rests song.id song.about;
    recordings =
      Laws.distinct of_one_source (List.map (fun (one : Tracks.kept) -> Track.source one.id, one.id) all);
    isrc = first (fun about -> about.de_isrc);
    album = first (fun about -> about.de_album);
    year = first (fun about -> about.de_year);
    automatic = Laws.distinct same_source (List.concat automatic) }

let choices db station ids =
  let* songs = Tracks.by_ids db ids in
  let* found =
    Masc_result_list.map (fun (song : Tracks.kept) ->
      let+ recording = Recordings.recording db song.id in
      { Laws.fo_song = song; fo_recording = recording }) songs in
  let of_one = function
    | [] -> Ok None
    | first :: others ->
      Result.map Option.some
        (choice db station first.Laws.fo_song (List.map (fun one -> one.Laws.fo_song) others)) in
  Result.map (List.filter_map Fun.id) (Masc_result_list.map of_one (Laws.choices same_recording found))
