(* The part of radio-store-driver that addons/tests/test_radio_asks_in_ocaml.py
   asks. What the services reply comes with the request. *)

module Answers = Radio_search.Answers
module Links = Radio_search.Links
module Logins = Radio_search.Logins
module Services = Radio_search.Services
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

let origin = "https://radio.example"
let words text = `String text

(* What the services reply to one question after another, and what they were asked. *)
type scene = {
  mutable at : float;
  mutable apple : string;
  mutable spotify : string;
  mutable replies : Yojson.Safe.t list;
  mutable videos : Yojson.Safe.t;
  mutable asked : Yojson.Safe.t list;
}

let send scene ({ url; headers; form } : Services.request) =
  let headers = `Assoc (List.map (fun (name, value) -> name, words value) headers) in
  scene.asked <- `List [ words url; headers; Option.fold form ~none:`Null ~some:words ] :: scene.asked;
  match scene.replies with
  | `List [ `Int status; `String body ] :: rest -> scene.replies <- rest; Ok ({ status; body } : Services.reply)
  | _ :: rest -> scene.replies <- rest; Error "no reply"
  | [] -> Error "this was not to be asked"

let run scene arguments ~seconds:_ =
  scene.asked <- `List (words "yt-dlp" :: List.map words arguments) :: scene.asked;
  match scene.videos with `String output -> Ok output | _ -> Error "yt-dlp failed"

let login read = Option.join (Result.to_option read)

let start () =
  let scene = { at = 0.; apple = ""; spotify = ""; replies = []; videos = `Null; asked = [] } in
  let services =
    Services.create ~send:(send scene) ~yt_dlp:(Some (run scene)) ~now:(fun () -> scene.at)
      ~apple:(fun () -> login (Logins.apple ~file:scene.apple ~origin))
      ~spotify:(fun () -> login (Logins.spotify ~file:scene.spotify)) in
  scene, services

let shown songs =
  `List (List.map (fun (found : Answers.t) -> words (Track.to_string found.song.place.id)) songs)

let one found = shown (Option.to_list found)

(* What is asked for the catalog. The code or the id of an answer is compared by the
   one that asks. *)
let for_catalog services ~service ~kind ~country what =
  let services = Services.for_catalog services ~country in
  let of_shop (shop : Links.shop) = match kind with
    | "named" -> shop.named what
    | "coded" ->
      let* code = Option.to_result ~none:"not a code" (Radio_recording.isrc_of_string what) in
      let has_code (found : Answers.t) = found.song.about.de_isrc = Some code in
      Result.map (List.filter has_code) (shop.coded code)
    | _ -> Result.bind (Track.of_string what) shop.song in
  let answer = match service with
    | "apple_music" -> Option.map (fun apple -> of_shop (apple country)) services.apple
    | "spotify" -> Option.map of_shop services.spotify
    | _ -> Option.map (fun find -> find what) services.videos in
  Option.value answer ~default:(Error "the station has no login")

let answer db services = function
  | `List [ `String "named"; `String service; `String country; `Int most; `String name ] ->
    let* songs = match service with
      | "apple_music" -> Services.named_on_apple services ~country ~most name
      | "spotify" -> Services.named_on_spotify services ~country ~most name
      | _ -> Services.named_on_youtube services ~most name in
    Ok (shown songs)
  | `List [ `String "for the catalog"; `String service; `String kind; `String country; `String what ] ->
    Result.map shown (for_catalog services ~service ~kind ~country what)
  | `List [ `String "linked"; `String country; `String link ] ->
    let* place = Option.to_result ~none:"not a link" (Track.of_link link) in
    (match Services.linked services ~country place with
     | Ok song -> Ok (shown [ song ])
     | Error { trouble = Some reason; _ } -> Error reason
     | Error { trouble = None; _ } -> Ok (shown []))
  | `List [ `String "on apple"; `String country; `List without; `String id ] ->
    let* id = Track.of_string id in
    let* without =
      Masc_result_list.map (function `String id -> Track.of_string id | _ -> Error "not an id") without in
    let* song = Tracks.find db id in
    let* song = Option.to_result ~none:"not in the catalog" song in
    Result.map one (Services.on_apple services ~country ~without id song.about)
  | _ -> Error "not a question"

let step db scene services = function
  | `List [ `Float at; `String apple; `String spotify; question; `List replies; videos ] ->
    scene.at <- at; scene.apple <- apple; scene.spotify <- spotify;
    scene.replies <- replies; scene.videos <- videos; scene.asked <- [];
    let said = match answer db services question with
      | Ok songs -> songs
      | Error reason -> words reason in
    Ok (`List [ said; `List (List.rev scene.asked) ])
  | _ -> Error "not a step"

let read_login login = function
  | Error reason -> `Assoc [ "refused", words reason ]
  | Ok found -> Option.fold found ~none:`Null ~some:login

let act db = function
  | `List [ `String "ask services"; `List steps ] ->
    let scene, services = start () in
    Result.map (fun said -> `List said) (Masc_result_list.map (step db scene services) steps)
  | `List [ `String "logins"; `String apple; `String spotify ] ->
    let of_apple (login : Logins.apple) = `List [ words login.token; words login.origin ] in
    let of_spotify (login : Logins.spotify) = `List [ words login.client; words login.secret ] in
    Ok (`List
          [ read_login of_apple (Logins.apple ~file:apple ~origin);
            read_login of_spotify (Logins.spotify ~file:spotify) ])
  | request -> Radio_link_requests.act db request
