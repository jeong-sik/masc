module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Text = Radio_station_text

type t =
  | Video of string
  | Spotify_song of string
  | Apple_song of string
  | Soundcloud_song of string
  | Vault_file of string
  | Local_file of string

(* -- Ids. -- *)

let apple_digits = 20

let is_apple id =
  let digit = function '0' .. '9' -> true | _ -> false in
  id <> "" && String.length id <= apple_digits && not (Char.equal id.[0] '0') && String.for_all digit id

let is_video id = Result.is_ok (Text.video_id id)
let is_spotify = Text.exactly 22 Text.letter_or_digit
let is_sha256 id = Result.is_ok (Text.sha256 id)

let of_string value =
  let after prefix holds make = match Text.after prefix value with
    | Some id when holds id -> Some (make id)
    | Some _ | None -> None in
  let found = List.find_map Fun.id
      [ (if is_video value then Some (Video value) else None);
        after "spotify:track:" is_spotify (fun id -> Spotify_song id);
        after "apple:" is_apple (fun id -> Apple_song id);
        after "sc:" (Text.exactly 32 Text.hexadecimal) (fun id -> Soundcloud_song id);
        after "vault:" is_sha256 (fun id -> Vault_file id);
        after "local:" is_sha256 (fun id -> Local_file id) ] in
  Option.to_result found ~none:"must be a track ID from the station catalog"

let to_string = function
  | Video id -> id
  | Spotify_song id -> "spotify:track:" ^ id
  | Apple_song id -> "apple:" ^ id
  | Soundcloud_song id -> "sc:" ^ id
  | Vault_file id -> "vault:" ^ id
  | Local_file id -> "local:" ^ id

(* -- Sources. -- *)

type source = Laws.source

let source = function
  | Video _ -> Laws.Youtube
  | Spotify_song _ -> Laws.Spotify
  | Apple_song _ -> Laws.Apple_music
  | Soundcloud_song _ -> Laws.Soundcloud
  | Vault_file _ -> Laws.Vault
  | Local_file _ -> Laws.Local

let sources = [ Laws.Apple_music; Laws.Spotify; Laws.Youtube; Laws.Soundcloud; Laws.Vault; Laws.Local ]

let source_to_string = function
  | Laws.Apple_music -> "apple_music"
  | Laws.Spotify -> "spotify"
  | Laws.Youtube -> "youtube"
  | Laws.Soundcloud -> "soundcloud"
  | Laws.Vault -> "vault"
  | Laws.Local -> "local"

let source_of_string name = List.find_opt (fun source -> String.equal (source_to_string source) name) sources

(* -- Addresses. -- *)

type place = { id : t; address : string }

let place id = match id with
  | Video video -> Ok { id; address = "https://www.youtube.com/watch?v=" ^ video }
  | Spotify_song song -> Ok { id; address = "https://open.spotify.com/track/" ^ song }
  | Apple_song song -> Ok { id; address = "https://music.apple.com/us/song/" ^ song }
  | Soundcloud_song _ -> Error "a SoundCloud song is named by its address"
  | Vault_file _ | Local_file _ -> Ok { id; address = "" }

type link = { host : string; path : string list; query : string }

let longest_link = 2048

let cut mark text = match String.index_opt text mark with
  | Some at -> String.sub text 0 at, String.sub text (at + 1) (String.length text - at - 1)
  | None -> text, ""

let link value =
  let scheme = "https://" in
  let length = String.length scheme in
  if String.length value > longest_link || not (String.starts_with ~prefix:scheme (String.lowercase_ascii value))
  then None
  else
    let address, _ = cut '#' (String.sub value length (String.length value - length)) in
    let address, query = cut '?' address in
    match String.split_on_char '/' address with
    | host :: path -> Some { host = String.lowercase_ascii host; path; query }
    | [] -> None

(* A name or a value of a query, where [+] is a blank and [%41] an [A]. *)
let unquoted text =
  let hexadecimal = function '0' .. '9' | 'a' .. 'f' | 'A' .. 'F' -> true | _ -> false in
  let kept = Buffer.create (String.length text) in
  let rec from at =
    if at < String.length text then
      match text.[at] with
      | '%' when at + 2 < String.length text && hexadecimal text.[at + 1] && hexadecimal text.[at + 2] ->
        Buffer.add_char kept (Char.chr (int_of_string ("0x" ^ String.sub text (at + 1) 2)));
        from (at + 3)
      | '+' -> Buffer.add_char kept ' '; from (at + 1)
      | other -> Buffer.add_char kept other; from (at + 1) in
  from 0;
  Buffer.contents kept

let asked name link =
  List.filter_map (fun field ->
    let key, value = cut '=' field in
    if String.equal (unquoted key) name then Some (unquoted value) else None)
    (String.split_on_char '&' link.query)

let written part = part <> ""

let video link = match link.host, link.path with
  | "youtu.be", path -> List.find_opt written path
  | ("www.youtube.com" | "music.youtube.com" | "youtube.com" | "m.youtube.com"), [ "watch" ] ->
    (match asked "v" link with [ id ] -> Some id | [] | _ :: _ :: _ -> None)
  | _, _ -> None

(* [intl-ko], or with a script or a country behind it. *)
let is_language part =
  let sized least most holds text =
    let length = String.length text in
    least <= length && length <= most && String.for_all holds text in
  match String.split_on_char '-' part with
  | "intl" :: language :: others ->
    sized 2 3 (function 'a' .. 'z' -> true | _ -> false) language
    && List.for_all (sized 2 8 Text.letter_or_digit) others
  | _ -> false

let spotify link = match link.host, link.path with
  | "open.spotify.com", [ "track"; id ] -> Some id
  | "open.spotify.com", [ language; "track"; id ] when is_language language -> Some id
  | _, _ -> None

let apple link = match link.host, asked "i" link with
  | "music.apple.com", [ id ] when is_apple id -> Some id
  | "music.apple.com", ([] | [ _ ]) ->
    (match List.rev (List.filter written link.path) with
     | id :: before when List.mem "song" before -> Some id
     | _ -> None)
  | _, _ -> None

(* Pages of SoundCloud itself, and those that every user has. *)
let of_soundcloud =
  [ "discover"; "stream"; "search"; "upload"; "you"; "settings"; "charts"; "pages"; "terms-of-use"; "imprint";
    "jobs"; "pro"; "go"; "stations"; "popular"; "tags"; "people"; "messages"; "notifications" ]
let of_a_user =
  [ "sets"; "likes"; "tracks"; "albums"; "reposts"; "popular-tracks"; "following"; "followers"; "comments" ]

let is_segment part =
  String.length part <= 100 && Text.letter_or_digit part.[0] && String.for_all Text.key_character part

let soundcloud link = match link.host, List.filter written link.path with
  | ("soundcloud.com" | "www.soundcloud.com" | "m.soundcloud.com"), [ user; song ]
    when is_segment user && is_segment song ->
    let user = String.lowercase_ascii user and song = String.lowercase_ascii song in
    if List.mem user of_soundcloud || List.mem song of_a_user then None
    else Some (Printf.sprintf "https://soundcloud.com/%s/%s" user song)
  | _, _ -> None

let soundcloud_place address =
  match Json.digest (`List [ `String "radio-sc-v1"; `String address ]) with
  | Ok digest -> Some { id = Soundcloud_song (String.sub digest 0 32); address }
  | Error (Json.Not_finite _ | Json.Not_utf8 | Json.Repeated_key _) -> None

let of_link value =
  let value = Json.stripped value in
  let at id = Result.to_option (place id) in
  match of_string value with
  | Ok (Video _ | Spotify_song _ | Apple_song _ as id) -> at id
  | Ok (Soundcloud_song _ | Vault_file _ | Local_file _) -> None
  | Error _ ->
    Option.bind (link value) (fun link ->
      let one holds make id = Option.bind id (fun id -> if holds id then at (make id) else None) in
      List.find_map Fun.id
        [ one is_video (fun id -> Video id) (video link);
          one is_spotify (fun id -> Spotify_song id) (spotify link);
          one is_apple (fun id -> Apple_song id) (apple link);
          Option.bind (soundcloud link) soundcloud_place ])

let is_a_bare_video id text = match id with
  | Video video -> String.equal video text
  | Spotify_song _ | Apple_song _ | Soundcloud_song _ | Vault_file _ | Local_file _ -> false
