module Answers = Radio_search_answers
module Database = Radio_store.Database
module Laws = Radio_catalog_laws
module Order = Radio_search_order
module Recording = Radio_recording
module Recordings = Radio_store.Recordings
module Track = Radio_station.Track
module Tracks = Radio_store.Tracks

open Result.Syntax

(* -- Asking the services. -- *)

type answer = (Answers.t list, string) result

type findings = { songs : Answers.t list; silent : string option }

let of_one = function
  | Ok songs -> { songs; silent = None }
  | Error reason -> { songs = []; silent = Some reason }

let certain = function
  | { songs = []; silent = Some reason } -> Error reason
  | { songs; silent = _ } -> Ok songs

type shop = {
  named : string -> answer;
  coded : Recording.isrc -> answer;
  song : Track.t -> answer;
}

type services = {
  apple : (string -> shop) option;
  spotify : shop option;
  videos : (string -> answer) option;
}

let track (found : Answers.t) = found.song.place.id
let isrc (found : Answers.t) = found.song.about.de_isrc

(* The songs of an answer. What went wrong is added to [trouble]. *)
let heard trouble = function
  | Ok songs -> songs
  | Error reason -> trouble := reason :: !trouble; []

(* A service may also give songs that it takes for the one that was asked for. *)
let coded code shop = Result.map (List.filter (fun found -> isrc found = Some code)) (shop.coded code)
let only id answer = Result.map (List.filter (fun found -> track found = id)) answer
let itself id shop = only id (shop.song id)

let american = "US"

let first ask places =
  let rec from silent = function
    | [] -> { songs = []; silent }
    | place :: others ->
      match ask place with
      | Ok (_ :: _ as songs) -> { songs; silent }
      | Ok [] -> from silent others
      | Error reason -> from (Some reason) others in
  from None places

(* The Korean and the American shop have songs that others lack. *)
let anywhere apple ~country ask =
  first (fun country -> ask (apple country))
    (country :: List.filter (fun other -> other <> country) [ "KR"; american ])

(* The song as its own service has it now. *)
let own trouble ~apple ~spotify ~country id =
  let answer = match Track.source id with
    | Laws.Apple_music -> Option.map (fun apple -> certain (anywhere apple ~country (itself id))) apple
    | Laws.Spotify -> Option.map (itself id) spotify
    | Laws.Youtube | Laws.Soundcloud | Laws.Vault | Laws.Local -> None in
  Option.bind answer (fun answer -> List.nth_opt (heard trouble answer) 0)

(* -- Comparing. -- *)

let kind : Track.source -> Recording.source_kind = function
  | Laws.Apple_music -> Apple_music
  | Laws.Spotify -> Spotify
  | Laws.Youtube -> Youtube
  | Laws.Soundcloud -> Soundcloud
  | Laws.Vault -> Vault
  | Laws.Local -> Local

let as_reference id (about : Tracks.details) : Recording.reference_track =
  { source = kind (Track.source id); artist = about.de_artist; title = about.de_title; channel = about.de_channel;
    duration_s = about.de_seconds; isrc = about.de_isrc }

let candidate (found : Answers.t) : Recording.candidate_track =
  let about = found.song.about in
  { id = Track.to_string (track found); artist = about.de_artist; title = about.de_title; raw_title = found.upload;
    channel = about.de_channel; duration_s = about.de_seconds; isrc = about.de_isrc; playable = true }

let judged ~without ~preferred reference songs =
  let result =
    Recording.select_best reference ~excluded_ids:(List.map Track.to_string without) ~preferred_isrc:preferred
      (List.map candidate songs) in
  Option.bind result.winner (fun (winner : Recording.match_record) ->
    let is_winner found = String.equal (Track.to_string (track found)) winner.candidate_id in
    Option.map (fun found -> found, winner.tier) (List.find_opt is_winner songs))

(* The song that is the reference's recording. Of two that are as good the one
   with the [preferred] code is taken. *)
let same ?(without = []) ?preferred reference songs = Option.map fst (judged ~without ~preferred reference songs)

(* The same, unless only the core of a name or a swapped credit speaks for it. *)
let surely_same ~without ~preferred reference songs = match judged ~without ~preferred reference songs with
  | Some (found, (Tier_isrc | Tier_1)) -> Some found
  | Some (_, (Tier_swapped | Tier_2)) | None -> None

(* A search under one name after another, until a song surely is the recording.
   When none is, the best of all songs that were found has to do. *)
type hunt = {
  ask : string -> answer;
  seen : Answers.t list;
  sure : Answers.t option;
}

let hunt ask = { ask; seen = []; sure = None }

let step trouble ?(without = []) ~preferred reference hunt name = match hunt.sure with
  | Some _ -> hunt
  | None ->
    let songs = heard trouble (hunt.ask name) in
    { hunt with seen = hunt.seen @ songs; sure = surely_same ~without ~preferred reference songs }

let caught ?without ?preferred reference hunt = match hunt.sure with
  | Some _ as sure -> sure
  | None -> same ?without ?preferred reference hunt.seen

let with_code code (reference : Recording.reference_track) = { reference with isrc = code }

(* A shop may sell a song under another code than the American one does. *)
let by_way_of_america trouble apple ~country ?without ?preferred reference (plan : Recording.search_plan) =
  match plan.us_bridge_query with
  | Some name when country <> american ->
    let there = same ?preferred reference (heard trouble ((apple american).named name)) in
    Option.bind (Option.bind there isrc) (fun code ->
      same ?without (with_code (Some code) reference) (heard trouble (coded code (apple country))))
  | Some _ | None -> None

(* -- A song in a listener's own shop. -- *)

let on_apple apple ~country ~without id (about : Tracks.details) =
  let trouble = ref [] in
  let shop = apple country in
  let code = match about.de_isrc with
    | Some _ as code -> code
    | None -> Option.bind (own trouble ~apple:(Some apple) ~spotify:None ~country:american id) isrc in
  let by_name reference = match Recording.derive_search_plan reference with
    | Error _ -> None
    | Ok plan ->
      let hunt = List.fold_left (step trouble ~without ~preferred:code reference) (hunt shop.named) plan.queries in
      match caught ~without ?preferred:code reference hunt with
      | Some _ as found -> found
      | None -> by_way_of_america trouble apple ~country ~without ?preferred:code reference plan in
  let reference = with_code code (as_reference id about) in
  let found = match Option.map (fun code -> coded code shop) code with
    | None -> by_name reference
    | Some (Error reason) -> trouble := reason :: !trouble; by_name reference
    | Some (Ok songs) ->
      (* The code is of a catalogue song, whatever plays it here. *)
      match same ~without { reference with source = Apple_music; channel = None } songs with
      | Some _ as found -> found
      (* The shop does not sell this code, but maybe the recording under another one. *)
      | None -> by_name (with_code None reference) in
  found, List.rev !trouble

(* -- The other recordings of a song in the catalog. -- *)

(* What another service calls it, looked for under the names that [found] has. *)
let like trouble shop ~asked (reference : Recording.reference_track) (found : Answers.t) =
  let about = found.song.about in
  let by_code = Option.bind about.de_isrc (fun code ->
    same (with_code (Some code) reference) (heard trouble (coded code shop))) in
  let name = about.de_artist ^ " " ^ about.de_title in
  match by_code with
  | Some _ -> by_code
  | None when List.mem (Order.label name) asked -> None
  | None ->
    (* The search by its code is over, so the code only settles between two. *)
    let named : Recording.reference_track =
      { source = kind (Track.source (track found)); artist = about.de_artist; title = about.de_title; channel = None;
        duration_s = reference.duration_s; isrc = None } in
    same ?preferred:about.de_isrc named (heard trouble (shop.named name))

let of_a_video trouble ~apple ~spotify ~country (reference : Recording.reference_track) (plan : Recording.search_plan) =
  let code = reference.isrc in
  let preferred = function Some found -> isrc found | None -> code in
  let nothing _ = Ok [] in
  let both (on_apple, on_spotify) name =
    let on_apple = step trouble ~preferred:code reference on_apple name in
    on_apple, step trouble ~preferred:(preferred on_apple.sure) reference on_spotify name in
  let on_apple, on_spotify =
    List.fold_left both
      (hunt (Option.fold apple ~none:nothing ~some:(fun apple -> (apple country).named)),
       hunt (Option.fold spotify ~none:nothing ~some:(fun shop -> shop.named))) plan.queries in
  let on_apple = caught ?preferred:code reference on_apple in
  let on_spotify = caught ?preferred:(preferred on_apple) reference on_spotify in
  let asked = List.map Order.label plan.queries in
  let on_apple, on_spotify = match on_apple, apple, on_spotify, spotify with
    | Some found, _, None, Some spotify -> on_apple, like trouble spotify ~asked reference found
    | None, Some apple, Some found, _ -> like trouble (apple country) ~asked reference found, on_spotify
    | _, _, _, _ -> on_apple, on_spotify in
  let on_apple = match on_apple, apple with
    | None, Some apple -> by_way_of_america trouble apple ~country ?preferred:code reference plan
    | Some _, _ | None, None -> on_apple in
  match on_apple, on_spotify with
  | Some apple, Some spotify ->
    (match Recording.settle_pair ~duration_s:reference.duration_s (candidate apple) (candidate spotify) with
     | PC_both -> [ apple; spotify ]
     | PC_first -> [ apple ]
     | PC_second -> [ spotify ])
  | Some one, None | None, Some one -> [ one ]
  | None, None -> []

let of_a_song trouble ~apple ~spotify ~videos ~country ~unavailable (reference : Recording.reference_track) =
  let by_code = match reference.isrc with
    | None -> []
    | Some code ->
      let on_apple = Option.map (fun apple -> certain (anywhere apple ~country (coded code))) apple in
      let on_spotify = Option.map (coded code) spotify in
      List.filter_map (fun answer -> same reference (heard trouble answer))
        (Option.to_list on_apple @ Option.to_list on_spotify) in
  let video = Option.bind videos (fun find ->
    let name = String.concat " " [ reference.artist; reference.title; "Topic" ] in
    (* Uploads have no code, and another live take can share the core of a name. *)
    surely_same ~without:unavailable ~preferred:None reference (heard trouble (find name))) in
  by_code @ Option.to_list video

type linked = {
  kept : Answers.t list;
  trouble : string list;
}

(* Writes what was found and how the search ended, all at once. *)
let keep db trouble ~by ~at ~code id (known : Track.t list) others =
  let ids = List.sort_uniq compare ((id :: known) @ List.map track others) in
  let has_others = List.compare_length_with ids 1 > 0 in
  let code = match code with Some _ -> code | None -> List.find_map isrc others in
  let key = Option.fold code ~none:(Recordings.By_track id) ~some:(fun code -> Recordings.By_isrc code) in
  (* A search that failed anywhere is not over, whatever it found. *)
  let outcome = match trouble, has_others with
    | _ :: _, _ -> Laws.Unanswered
    | [], true -> Laws.Linked
    | [], false -> Laws.Alone in
  Database.transaction db (fun db ->
    let* () = Masc_result_list.iter (fun (found : Answers.t) ->
      Tracks.add ~youtube_explicit_credit:found.youtube_explicit_credit db found.song ~by ~at) others in
    let* () = if has_others then Result.map ignore (Recordings.link db key ids ~at) else Ok () in
    Masc_result_list.iter (fun id -> Recordings.asked db id outcome ~at) ids)

let alone db id ~at = Database.transaction db (fun db -> Recordings.asked db id Laws.Alone ~at)

let link_known db services ~country ~unavailable ~by ~now (song : Tracks.kept) (known : Tracks.kept list) =
  let trouble = ref [] in
  let songs = song :: known in
  let lacking source service =
    if List.exists (fun (one : Tracks.kept) -> Track.source one.id = source) songs then None else service in
  let apple = lacking Laws.Apple_music services.apple in
  let spotify = lacking Laws.Spotify services.spotify in
  let videos = lacking Laws.Youtube services.videos in
  let code = List.find_map (fun (one : Tracks.kept) -> one.about.de_isrc) songs in
  let kept ~code songs others =
    let known = List.map (fun (one : Tracks.kept) -> one.id) known in
    let trouble = List.rev !trouble in
    let* () = keep db trouble ~by ~at:(now ()) ~code song.id known others in
    Ok { kept = songs @ others; trouble } in
  let not_kept () = Result.map (fun () -> { kept = []; trouble = [] }) (alone db song.id ~at:(now ())) in
  match Track.source song.id with
  | Laws.Soundcloud | Laws.Vault | Laws.Local -> not_kept ()
  | Laws.Youtube ->
    let reference = with_code code (as_reference song.id song.about) in
    (match Recording.derive_search_plan reference with
     | Ok plan -> kept ~code [] (of_a_video trouble ~apple ~spotify ~country reference plan)
     | Error _ -> not_kept ())
  | Laws.Apple_music | Laws.Spotify ->
    let own = match code with
      | Some _ -> None
      | None -> own trouble ~apple:services.apple ~spotify:services.spotify ~country song.id in
    let* about, code = match own with
      | None -> Ok (song.about, code)
      | Some own ->
        let* song = Database.transaction db (fun db ->
          Tracks.add ~youtube_explicit_credit:own.youtube_explicit_credit db own.song ~by ~at:(now ())) in
        Ok (song.about, isrc own) in
    let others =
      of_a_song trouble ~apple ~spotify ~videos ~country ~unavailable (with_code code (as_reference song.id about)) in
    kept ~code (Option.to_list own) others

let link db services ~country ~unavailable ~by ~now id =
  let* song = Tracks.find db id in
  match song with
  | None -> Ok { kept = []; trouble = [] }
  | Some song ->
    let* known = Recordings.siblings db id in
    link_known db services ~country ~unavailable ~by ~now song known
