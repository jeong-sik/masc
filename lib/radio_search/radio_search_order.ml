module Json = Addon_records.Json
module Laws = Radio_catalog_laws
module Text = Radio_station.Text
module Track = Radio_station.Track

type 'a t = 'a Laws.choice

(* -- Names, as they are compared. -- *)

let label text = String.concat " " (Json.words (Text.folded text))

(* What people write between an artist and a title. *)
let signs = [ " - "; " – "; " — "; " | " ]

let has_both asked =
  let asked = label asked in
  List.exists (fun sign -> Json.contains asked ~sub:sign) signs

let is_typed ~asked (about : _ Laws.details) =
  let asked = label asked and artist = label about.de_artist and title = label about.de_title in
  List.exists (fun between -> String.equal asked (artist ^ between ^ title)) (signs @ [ " " ])

let uploader ~artist channel =
  if String.equal channel (artist ^ " - topic") then Laws.Topic
  else if String.equal channel artist then Laws.Artist
  else Laws.Somebody

let choice ~asked ~played ~automatic id (about : _ Laws.details) song =
  let source = Track.source id in
  let uploader = uploader ~artist:(label about.de_artist) in
  let account = Option.fold about.de_channel ~none:Laws.Somebody ~some:(fun name -> uploader (label name)) in
  { Laws.ch_song = song;
    ch_source = source;
    ch_near = Laws.nearness_of (is_typed ~asked about) source account;
    ch_played = played;
    ch_automatic = automatic }

(* -- What is shown. -- *)

let song (choice : _ Laws.choice) = choice.ch_song

let page ~saved ~most choices =
  List.map song (Laws.shown (fun choice -> saved (song choice)) most (Laws.ranked choices))

let unplayed_first ~most choices = List.take most (List.map song (Laws.unplayed_first choices))

let longest = 40

let shortlist ~ready ~most choices =
  List.map song (Laws.shortlisted (fun choice -> ready (song choice)) (2 * most) longest 0 (Laws.examined choices))
