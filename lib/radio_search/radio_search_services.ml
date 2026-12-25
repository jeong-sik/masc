module Answers = Radio_search_answers
module Instant = Radio_store.Instant
module Json = Addon_records.Json
module Laws = Radio_asks_laws
module Links = Radio_search_links
module Logins = Radio_search_logins
module Order = Radio_search_order
module Track = Radio_station.Track
module Yt_dlp = Radio_search_yt_dlp

open Result.Syntax

(* -- Requests. -- *)

type request = {
  url : string;
  headers : (string * string) list;
  form : string option;
}

type reply = { status : int; body : string }
type send = request -> (reply, string) result

type t = {
  send : send;
  yt_dlp : Yt_dlp.run option;
  now : unit -> float;
  apple : unit -> Logins.apple option;
  spotify : unit -> Logins.spotify option;
  mutable token : Logins.spotify Laws.said option;
  mutable sold : Answers.t option Laws.kept list;
  mutable named : Answers.t list Laws.kept list;
}

let create ~send ~yt_dlp ~now ~apple ~spotify =
  { send; yt_dlp; now; apple; spotify; token = None; sold = []; named = [] }

let instant t = Instant.parts (t.now ())

let encoded text = Uri.pct_encode ~component:`Generic text
let query fields = String.concat "&" (List.map (fun (name, value) -> encoded name ^ "=" ^ encoded value) fields)
let get ?(headers = []) address fields =
  { url = (if fields = [] then address else address ^ "?" ^ query fields); headers; form = None }

let ok = 200
let unauthorized = 401

let read service reply =
  if reply.status <> ok then Error (Printf.sprintf "%s answered with status %d" service reply.status)
  else match Json.of_string reply.body with
    | Ok (`Assoc _ as answer) -> Ok answer
    | Ok _ | Error _ -> Error (service ^ " answered with something else than a JSON object")

(* What anybody may ask. *)
let public t service address fields = Result.bind (t.send (get address fields)) (read service)

let bearer token = "Authorization", "Bearer " ^ token

(* -- Apple Music. -- *)

(* So many songs are enough to compare with one that is known. *)
let to_compare = 5

let apple_shop t ~most (login : Logins.apple) country : Links.shop =
  let ask read_songs path fields =
    let address =
      Printf.sprintf "https://api.music.apple.com/v1/catalog/%s/%s" (encoded (String.lowercase_ascii country)) path in
    let* reply = t.send (get ~headers:[ bearer login.token; "Origin", login.origin ] address fields) in
    Result.bind (read "Apple Music" reply) read_songs in
  { named = (fun name ->
      ask Answers.apple_search "search" [ "types", "songs"; "limit", string_of_int most; "term", name ]);
    coded = (fun code -> ask Answers.apple_songs "songs" [ "filter[isrc]", Radio_recording.isrc_to_string code ]);
    song = (function
      | Track.Apple_song id -> ask Answers.apple_songs ("songs/" ^ id) []
      | Video _ | Spotify_song _ | Soundcloud_song _ | Vault_file _ | Local_file _ -> Ok []) }

(* -- iTunes, which anybody may ask. It sells no songs in Korea. -- *)

let itunes t ~country address fields =
  let american = "US" in
  let countries = if country = american || country = "KR" then [ american ] else [ country; american ] in
  Links.first (fun country -> Result.bind (public t "iTunes" address (fields @ [ "country", country ])) Answers.itunes)
    countries

(* -- Spotify. -- *)

let short_wait = Instant.parts 60.
let day = 86_400.

(* A token is given up a little before its end. Spotify's last an hour. *)
let used_for told =
  let told = Float.max 0. (Float.min (Option.value told ~default:3600.) day) in
  Laws.used_for (Instant.parts 30.) short_wait (Instant.parts 3500.) (Instant.parts told)

let sign_in t (login : Logins.spotify) =
  let basic = Base64.encode_string (login.client ^ ":" ^ login.secret) in
  let* reply =
    t.send
      { url = "https://accounts.spotify.com/api/token";
        headers = [ "Authorization", "Basic " ^ basic; "Content-Type", "application/x-www-form-urlencoded" ];
        form = Some "grant_type=client_credentials" } in
  let* answer = read "Spotify" reply in
  match Answers.spotify_token answer with
  | Some (token, told) when Logins.is_visible token -> Ok (token, used_for told)
  | Some _ | None -> Error "Spotify gave no token"

let token t login =
  let step () = Laws.next Logins.same (instant t) login t.token in
  match step () with
  | Laws.Use token -> Ok token
  | Laws.Wait -> Error "Spotify gave no token a moment ago"
  | Laws.Ask ->
    let asked = instant t in
    match sign_in t login with
    | Ok (token, time) -> t.token <- Some (Laws.Gave (login, token, asked + time)); Ok token
    | Error reason ->
      (* Another fiber may have got one while this one was waiting. *)
      match step () with
      | Laws.Use token -> Ok token
      | Laws.Ask | Laws.Wait -> t.token <- Some (Laws.Turned_away (login, asked + short_wait)); Error reason

let spotify_shop t ~country ~most login : Links.shop =
  let ask read_songs path fields =
    let* token = token t login in
    let* reply = t.send (get ~headers:[ bearer token ] ("https://api.spotify.com/v1/" ^ path) fields) in
    if reply.status = unauthorized then t.token <- Laws.without_token token t.token;
    Result.bind (read "Spotify" reply) read_songs in
  let search ~most words =
    ask Answers.spotify_search "search"
      [ "q", words; "type", "track"; "limit", string_of_int most; "market", country ] in
  { named = search ~most;
    coded = (fun code -> search ~most:3 ("isrc:" ^ Radio_recording.isrc_to_string code));
    song = (function
      | Track.Spotify_song id ->
        ask (fun answer -> Ok (Option.to_list (Answers.spotify_song answer))) ("tracks/" ^ id) []
      | Video _ | Apple_song _ | Soundcloud_song _ | Vault_file _ | Local_file _ -> Ok []) }

(* -- All of them. -- *)

let for_catalog t ~country : Links.services =
  { apple = Option.map (apple_shop t ~most:to_compare) (t.apple ());
    spotify = Option.map (spotify_shop t ~country ~most:to_compare) (t.spotify ());
    videos = Option.map (fun run -> Yt_dlp.search run ~most:to_compare) t.yt_dlp }

(* -- What is remembered. A blank separates the parts of a question, so only the
   last of them may have one. -- *)

let hour = Instant.parts 3600.
let quarter = Instant.parts 900.
let most_sold = 256

let on_apple t ~country ~without id about =
  let left_out = List.sort_uniq String.compare (List.map Track.to_string without) in
  let question = String.concat " " (country :: Track.to_string id :: left_out) in
  match t.apple (), Laws.recalled (instant t) question t.sold with
  | None, _ -> Error "the station has no login for Apple Music"
  | Some _, Some found -> Ok found
  | Some login, None ->
    match Links.on_apple (apple_shop t ~most:to_compare login) ~country ~without id about with
    | None, (_ :: _ as trouble) -> Error (String.concat "; " trouble)
    | found, _ ->
      let now = instant t in
      let time = if Option.is_some found then hour else quarter in
      t.sold <- Laws.with_answer most_sold now question found (now + time) t.sold;
      Ok found

let ten_minutes = Instant.parts 600.
let most_named = 384

let remembered t question ask =
  let now = instant t in
  match Laws.recalled now question t.named with
  | Some songs -> Ok songs
  | None ->
    let answer = ask () in
    (match answer with
     | Ok (_ :: _ as songs) ->
       t.named <- Laws.with_answer most_named now question songs (now + ten_minutes) t.named
     | Ok [] | Error _ -> ());
    answer

(* -- For a person who searches. -- *)

let question parts name = String.concat " " (parts @ [ Order.label name ])

let named_on_apple t ~country ~most name =
  remembered t (question [ "apple"; country; string_of_int most ] name) (fun () ->
    let in_catalog login =
      Links.anywhere (apple_shop t ~most login) ~country (fun (shop : Links.shop) -> shop.named name) in
    match Option.map in_catalog (t.apple ()) with
    | Some (Ok _ as answer) -> answer
    | Some (Error _) | None ->
      itunes t ~country "https://itunes.apple.com/search"
        [ "term", name; "media", "music"; "entity", "song"; "limit", string_of_int most ])

let named_on_spotify t ~country ~most name =
  remembered t (question [ "spotify"; country; string_of_int most ] name) (fun () ->
    match t.spotify () with
    | None -> Error "the station has no login for Spotify"
    | Some login -> (spotify_shop t ~country ~most login).named name)

let named_on_youtube t ~most name =
  remembered t (question [ "youtube"; string_of_int most ] name) (fun () ->
    match t.yt_dlp with
    | None -> Error "the station has no yt-dlp"
    | Some run -> Yt_dlp.search run ~most name)

(* YouTube and SoundCloud describe a link in XML unless they are told otherwise. *)
let in_json = [ "format", "json" ]

let linked t ~country (place : Track.place) =
  let itself (shop : Links.shop) = Links.only place.id (shop.song place.id) in
  let described service address fields = public t service address (("url", place.address) :: fields) in
  let ways = match place.id with
    | Track.Apple_song song ->
      let in_catalog login () = Links.anywhere (apple_shop t ~most:to_compare login) ~country itself in
      let in_itunes () =
        Links.only place.id
          (itunes t ~country "https://itunes.apple.com/lookup" [ "id", song; "entity", "song" ]) in
      Option.to_list (Option.map in_catalog (t.apple ())) @ [ in_itunes ]
    | Track.Spotify_song _ ->
      let by_login login () = itself (spotify_shop t ~country ~most:to_compare login) in
      let by_page () =
        let* page = described "Spotify" "https://open.spotify.com/oembed" [] in
        Ok (Option.to_list (Option.bind (Answers.spotify_page place page) Answers.playable_song)) in
      Option.to_list (Option.map by_login (t.spotify ())) @ [ by_page ]
    | Track.Soundcloud_song _ ->
      [ (fun () ->
          let* page = described "SoundCloud" "https://soundcloud.com/oembed" in_json in
          match Answers.soundcloud_page place page with
          | None -> Ok []
          | Some _ ->
            let measured = Option.bind t.yt_dlp (fun run -> Result.to_option (Yt_dlp.describe run place)) in
            Ok (Option.to_list (Option.bind (Answers.soundcloud_page ?described:measured place page) Answers.playable_song))) ]
    | Track.Video _ ->
      [ (fun () ->
          let* page = described "YouTube" "https://www.youtube.com/oembed" in_json in
          let measured = Option.bind t.yt_dlp (fun run -> Result.to_option (Yt_dlp.describe run place)) in
          Ok (Option.to_list (Option.bind (Answers.video place ~page ~described:measured) Answers.playable_song))) ]
    | Track.Vault_file _ | Track.Local_file _ -> [ (fun () -> Ok []) ] in
  Result.map (fun songs -> List.nth_opt songs 0) (Links.first (fun way -> way ()) ways)
