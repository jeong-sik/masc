(* The part of radio-store-driver that addons/tests/test_radio_searches_in_ocaml.py
   asks. What the services reply comes with the request, by the address that is
   asked, because they are asked at the same time. *)

module Answers = Radio_search.Answers
module Config = Radio_station.Config
module Find = Radio_search.Find
module Linker = Radio_search.Linker
module Links = Radio_search.Links
module Logins = Radio_search.Logins
module Public = Radio_search.Public
module Recordings = Radio_store.Recordings
module Services = Radio_search.Services
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

let origin = "https://radio.example"
let presenter = "keeper-a"

let words text : Yojson.Safe.t = `String text
let or_null write value : Yojson.Safe.t = Option.fold value ~none:`Null ~some:write
let number value : Yojson.Safe.t = `Int value
let id track = words (Track.to_string track)
let source name = words (Track.source_to_string name)

(* -- The services of one request. -- *)

type scene = {
  replies : (Yojson.Safe.t * Yojson.Safe.t) list;
  videos : string option;
  mutable asked : Yojson.Safe.t list;
}

(* An address without the order of its fields and the way it writes them. *)
let address url : Yojson.Safe.t =
  let uri = Uri.of_string url in
  let place = Uri.to_string (Uri.with_query uri []) in
  let fields = List.map (fun (name, values) -> name, String.concat "," values) (Uri.query uri) in
  `List [ words place; `List (List.map (fun (name, value) -> `List [ words name; words value ])
                                (List.sort compare fields)) ]

let send scene ({ url; headers = _; form = _ } : Services.request) =
  let address = address url in
  scene.asked <- address :: scene.asked;
  match List.assoc_opt address scene.replies with
  | Some (`List [ `Int status; `String body ]) -> Ok ({ status; body } : Services.reply)
  | Some _ -> Error "no reply"
  | None -> Error "this was not to be asked"

let run scene arguments ~seconds:_ =
  scene.asked <- `List (words "yt-dlp" :: List.map words arguments) :: scene.asked;
  Option.to_result ~none:"yt-dlp failed" scene.videos

let scene replies videos =
  let reply : Yojson.Safe.t -> _ = function
    | `List [ address; reply ] -> Ok (address, reply)
    | _ -> Error "not a reply" in
  let+ replies = Masc_result_list.map reply replies in
  { replies; videos = (match videos with `String output -> Some output | _ -> None); asked = [] }

let login read = Option.join (Result.to_option read)

let services scene ~apple ~spotify ~at =
  Services.create ~send:(send scene) ~yt_dlp:(Some (run scene)) ~now:(fun () -> at)
    ~apple:(fun () -> login (Logins.apple ~file:apple ~origin))
    ~spotify:(fun () -> login (Logins.spotify ~file:spotify))

let asked scene : Yojson.Safe.t = `List (List.rev scene.asked)

(* -- The station at an instant. The songs [resting] may not be played again yet,
   and [files] are those that can be played. -- *)

let station ~country : Yojson.Safe.t -> (Find.station, string) result = function
  | `List [ `String file; `Bool automatic_first; `List resting; `List files ] ->
    let+ settings = Config.load file in
    let ready (song : Recordings.candidate) =
      List.mem (`List [ id song.id; or_null words song.file; or_null words song.pin ]) files in
    let rests song (_ : Tracks.details) = List.mem (id song) resting in
    { Find.country; automatic_first; access = Recordings.access settings ~current:true; ready; rests }
  | _ -> Error "not a station"

let wanted = function
  | "all" -> Ok Find.All
  | "catalog" -> Ok Find.In_catalog
  | name ->
    Option.to_result (Track.source_of_string name) ~none:(name ^ " is no source")
    |> Result.map (fun source -> Find.From source)

let missed unanswered : Yojson.Safe.t = `List (List.map (fun (from, _) -> source from) unanswered)

let page (page : Answers.page) : Yojson.Safe.t =
  `List
    [ source (Track.source page.place.id); words page.artist; words page.title; words page.place.address;
      or_null number page.seconds ]

let found (found : Find.found) : Yojson.Safe.t =
  `List
    [ `List (List.map (fun (song : Tracks.kept) -> id song.id) found.songs); missed found.unanswered;
      `List (List.map page found.unregistered) ]

let choice (choice : Find.choice) : Yojson.Safe.t =
  `Assoc
    [ "id", id choice.song.id; "rests", `Bool choice.rests;
      "recordings", `Assoc (List.map (fun (from, song) -> Track.source_to_string from, id song) choice.recordings);
      "isrc", or_null (fun code -> words (Radio_recording.isrc_to_string code)) choice.isrc;
      "album", or_null words choice.album; "year", or_null number choice.year;
      "automatic", `List (List.map source choice.automatic) ]

(* -- What a listener is shown. -- *)

let shown song artist title seconds channel address : Yojson.Safe.t =
  `List
    [ id song; words artist; words title; or_null number seconds; words (Option.value channel ~default:"");
      words address ]

let song id address (about : Tracks.details) =
  shown id about.de_artist about.de_title (Some about.de_seconds) about.de_channel address

let offer : Public.offer -> Yojson.Safe.t = function
  | Known entry -> shown entry.id entry.artist entry.title entry.seconds entry.channel entry.address
  | Sold { song = { place; about }; _ } -> song place.id place.address about
  | Described page -> shown page.place.id page.artist page.title page.seconds page.channel page.place.address

(* -- Songs that are linked while the station goes on. Nobody replies before the
   station has waited in vain, and nobody replies to the last question at all. -- *)

let linked = function
  | Ok (linked : Links.linked) -> `List (List.map (fun (found : Answers.t) -> id found.song.place.id) linked.kept)
  | Error reason -> words reason

let while_it_plays clock sw db scene ~apple ~spotify ~country ~at song other =
  let silence () = Eio.Promise.create () in
  let gate, open_gate = silence () in
  let now = ref gate and waiting = ref 0 in
  let held ask = incr waiting; Eio.Promise.await !now; decr waiting; ask () in
  let send request = held (fun () -> send scene request) in
  let run arguments ~seconds = held (fun () -> run scene arguments ~seconds) in
  let services =
    Services.create ~send ~yt_dlp:(Some run) ~now:(fun () -> at)
      ~apple:(fun () -> login (Logins.apple ~file:apple ~origin))
      ~spotify:(fun () -> login (Logins.spotify ~file:spotify)) in
  let linker = Linker.create ~sw db services ~now:(fun () -> at) in
  let start song = Linker.start linker ~country ~unavailable:[] song in
  let* first = start song in
  let* second = start song in
  let searches = Option.to_list first in
  Linker.wait_a_little clock ~seconds:0.05 searches;
  let unanswered = !waiting in
  Eio.Promise.resolve open_gate ();
  let kept = List.map (fun search -> linked (Linker.wait search)) searches in
  let* third = start song in
  now := fst (silence ());
  let+ last = start other in
  let same = match first, second with Some a, Some b -> a == b | Some _, None | None, Some _ | None, None -> false in
  `List
    [ `Bool same; number unanswered; `List kept; `Bool (Option.is_some third); `Bool (Option.is_some last);
      asked scene ]

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List
      [ `String "find songs"; `List [ `String apple; `String spotify ]; `String country; `List [ before; later ];
        `Float at; `String name; `Int most; `List texts; `List replies; videos ] ->
    let* scene = scene replies videos in
    let* wanted = wanted name in
    let* texts = Masc_result_list.map (function `String text -> Ok text | _ -> Error "not a text") texts in
    (* The station changes while the first service is asked. *)
    let station () = station ~country (if scene.asked = [] then before else later) in
    let services = services scene ~apple ~spotify ~at in
    let now () = at in
    let+ pages =
      Eio_main.run (fun _ -> Find.songs db services ~by:(Some presenter) ~now ~station wanted ~most texts) in
    `List [ `List (List.map found pages); asked scene ]
  | `List [ `String "choices"; at_that_time; `List songs ] ->
    let* station = station ~country:"KR" at_that_time in
    let* songs = Masc_result_list.map (function `String id -> Track.of_string id | _ -> Error "not an id") songs in
    let+ choices = Find.choices db station songs in
    `List (List.map choice choices)
  | `List
      [ `String "for a listener"; `List [ `String apple; `String spotify ]; `String country; `Float at; `Int most;
        `String text; `List replies ] ->
    let* scene = scene replies `Null in
    let+ { offers; unanswered; _ } =
      Eio_main.run (fun _ -> Public.offers db (Online (services scene ~apple ~spotify ~at)) ~country ~most text) in
    `List [ `List (List.map offer offers); missed unanswered; asked scene ]
  | `List
      [ `String "while it plays"; `List [ `String apple; `String spotify ]; `String country; `Float at; `String song;
        `String other; `List replies; videos ] ->
    let* scene = scene replies videos in
    let* song = Track.of_string song in
    let* other = Track.of_string other in
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        while_it_plays (Eio.Stdenv.clock env) sw db scene ~apple ~spotify ~country ~at song other))
  | request -> Radio_theme_requests.act db request
