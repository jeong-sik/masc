(* The part of radio-store-driver that addons/tests/test_radio_links_in_ocaml.py
   asks. What the services answer comes with the request. *)

module Answers = Radio_search.Answers
module Links = Radio_search.Links
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

let ( let* ) = Result.bind

let words text = `String text

(* -- The services: a list of [question, answer], where null is no answer. -- *)

type question = { service : string; kind : string; country : string; what : string }

let world answers =
  let asked = ref [] in
  let ask service kind country read what =
    asked := { service; kind; country; what } :: !asked;
    let is_answer = function
      | `List [ `List [ `String s; `String k; `String c; `String w ]; _ ] ->
        s = service && k = kind && c = country && w = what
      | _ -> false in
    match List.find_opt is_answer answers with
    | Some (`List [ _; `Null ]) -> Error "no answer"
    | Some (`List [ _; answer ]) -> read answer
    | _ -> Error "this was not to be asked" in
  let shop service ~named ~coded ~song country : Links.shop =
    { named = ask service "named" country named;
      coded = (fun code -> ask service "coded" country coded (Radio_recording.isrc_to_string code));
      song = (fun id -> ask service "song" country song (Track.to_string id)) } in
  let apple = shop "apple" ~named:Answers.apple_search ~coded:Answers.apple_songs ~song:Answers.apple_songs in
  let spotify =
    shop "spotify" ~named:Answers.spotify_search ~coded:Answers.spotify_search
      ~song:(fun answer -> Ok (Option.to_list (Answers.spotify_song answer))) in
  let lines = function `String output -> Ok (Answers.videos output) | _ -> Error "not the lines of yt-dlp" in
  let services : Links.services =
    { apple = Some apple; spotify = Some (spotify "");
      videos = Some (ask "youtube" "named" "" lines) } in
  let questions () =
    let question { service; kind; country; what } = `List [ words service; words kind; words country; words what ] in
    `List (List.rev_map question !asked) in
  services, questions

(* Only those of the services that the station has a login for. *)
let with_logins logins (services : Links.services) : Links.services =
  let given name service = if List.mem (`String name) logins then service else None in
  { apple = given "apple" services.apple; spotify = given "spotify" services.spotify;
    videos = given "youtube" services.videos }

let shown (found : Answers.t) = `List [ words (Track.to_string found.song.place.id); `Bool found.measured ]

let act db = function
  | `List [ `String "link songs"; `List answers; `List logins; `String country; `List unavailable; `String by;
            `Bool measured; `Float at; `String id ] ->
    let* id = Track.of_string id in
    let* unavailable =
      Masc_result_list.map (function `String id -> Track.of_string id | _ -> Error "not an id") unavailable in
    let services, questions = world answers in
    let* linked =
      Links.link db (with_logins logins services) ~country ~unavailable ~by:(Some by) ~now:(fun () -> at) ~measured
        id in
    Ok (`List [ `List (List.map shown linked.kept); `Bool (linked.trouble <> []); questions () ])
  | `List [ `String "on apple"; `List answers; `String country; `List without; `String id ] ->
    let* id = Track.of_string id in
    let* without =
      Masc_result_list.map (function `String id -> Track.of_string id | _ -> Error "not an id") without in
    let* song = Tracks.find db id in
    (match song, world answers with
     | Some song, ({ apple = Some apple; _ }, questions) ->
       let found, trouble = Links.on_apple apple ~country ~without id song.about in
       let found = Option.fold found ~none:`Null ~some:shown in
       Ok (`List [ found; `Bool (trouble <> []); questions () ])
     | (Some _ | None), _ -> Error "not in the catalog")
  | request -> Radio_find_requests.act db request
