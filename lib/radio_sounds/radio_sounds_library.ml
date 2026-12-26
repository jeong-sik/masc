module Fields = Radio_store.Fields
module Folder = Radio_sounds_folder
module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

type inputs = {
  seed_file : string option;
  music_dir : string option;
  ffprobe : Radio_search.Yt_dlp.run;
}

type t = { seeds : Tracks.song list; files : Tracks.song list; skipped : int }
let seeded t = List.length t.seeds
let local t = List.length t.files
let skipped t = t.skipped

(* The publishing format uses separate fields for three services.
   Distinguish an absent field from a present but broken reference.
   A supplied recording never causes a search. *)
let word fields key =
  match List.assoc_opt key fields with
  | Some (`String input) when not (Json.is_blank input) -> Some (Json.stripped input)
  | _ -> None

let provider fields =
  match List.assoc_opt "source" fields with
  | None | Some `Null -> Ok None
  | Some (`String value) ->
    let+ named = Option.to_result ~none:"unknown music source" (Track.source_of_string value) in
    Some named
  | Some _ -> Error "a music source must be a name"

let for_source source value =
  (* A bare numeric Apple id can have the same shape as an eleven
     character video id. The field declaring Apple disambiguates it. *)
  let place =
    if source = Laws.Apple_music then
      match Track.of_link ("apple:" ^ value) with
      | Some _ as found -> found
      | None -> Track.of_link value
    else Track.of_link value in
  match place with
  | Some at when Laws.same_source source (Track.source at.id) -> Ok at
  | Some _ | None -> Error "the address does not name that source"

let candidate declared value =
  let identifier = Track.of_string value in
  match identifier with
  | Ok (Track.Vault_file _ as id) -> Some (Track.place id)
  | Ok (Track.Local_file _) -> Some (Error "local music belongs to the folder scanner")
  | _ when String.starts_with ~prefix:"vault:" value -> Some (Error "unknown vault item")
  | _ when String.starts_with ~prefix:"apple:" value -> Some (for_source Apple_music value)
  | _ ->
    let apple = if declared = Some Laws.Apple_music then Track.of_link ("apple:" ^ value) else None in
    match apple with
    | Some place -> Some (Ok place)
    | None -> Option.map Result.ok (Track.of_link value)

let place fields =
  let* declared = provider fields in
  let named source key =
    match List.assoc_opt key fields with
    | None | Some `Null -> None
    | Some (`String text) when Json.is_blank text -> None
    | Some (`String text) -> Some (for_source source (Json.stripped text))
    | Some _ -> Some (Error "a song reference must be text") in
  let generic key = Option.bind (word fields key) (candidate declared) in
  let supplied = Laws.seed_reference
      (named Spotify "spotify_uri") (named Apple_music "apple_song") (named Soundcloud "soundcloud_url")
      (generic "id") (generic "url") (named Youtube "video") in
  let* place = Option.value supplied ~default:(Error "no song reference") in
  if Laws.seed_source declared (Track.source place.id) then Ok place
  else Error "the catalogue id and its source disagree"

let song fields =
  if Option.is_some (Json.repeated (List.map fst fields)) then Error "repeated song field"
  else
    let* place = place fields in
    let* de_artist = Fields.need Fields.as_text "artist" fields in
    let* de_title = Fields.need Fields.as_text "title" fields in
    let* de_seconds = Fields.need Fields.as_whole "seconds" fields in
    let* de_channel = Fields.may Fields.as_text "channel" fields in
    let de_tags = match List.assoc_opt "tags" fields with
      | Some (`List values) -> List.filter_map (function `String tag -> Some tag | _ -> None) values
      | _ -> [] in
    Tracks.song place
      { de_artist; de_title; de_seconds; de_channel; de_tags; de_file = None;
        de_album = None; de_year = None; de_isrc = None }

let seeds = function
  | None -> Ok ([], 0)
  | Some path ->
    let* bytes = Radio_station.File.read path ~most:(4 * 1024 * 1024) in
    match bytes with
    | None -> Ok ([], 0)
    | Some bytes ->
      let* json = Json.of_string bytes in
      match json with
      | `List rows ->
        let collect (valid, skipped) row =
          match Fields.as_object song "song" row with
          | Ok track -> track :: valid, skipped
          | Error _ -> valid, skipped + 1 in
        let valid, skipped = List.fold_left collect ([], 0) rows in
        Ok (List.rev valid, skipped)
      | _ -> Error "the station library must be a list"

let files inputs =
  match inputs.music_dir with
  | None -> Ok ([], 0)
  | Some folder ->
    match Fs_compat.exact_path_kind ~follow:false folder with
    | Exact_missing -> Ok ([], 0)
    | Exact_kind Unix.S_DIR ->
      let* found = Folder.scan inputs.ffprobe folder in
      (match List.assoc_opt "" found.left_out with
       | Some why -> Error why
       | None -> Ok (found.songs, List.length found.left_out))
    | Exact_unknown | Exact_kind _ -> Error "the music folder is not a readable directory"

let prepare inputs =
  let* seeds, invalid = seeds inputs.seed_file in
  let+ files, omitted = files inputs in
  { seeds; files; skipped = invalid + omitted }

let install writer t ~at =
  let store by song =
    let+ (_ : Tracks.kept) = Tracks.add writer song ~by:(Some by) ~at in
    () in
  let* () = Masc_result_list.iter (store "seed") t.seeds in
  Masc_result_list.iter (store "local-scan") t.files
