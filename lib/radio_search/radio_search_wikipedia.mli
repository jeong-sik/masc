(** Sourced reference material for one exact MusicBrainz work or artist. *)

type thumbnail
val url : thumbnail -> string
(** An HTTPS thumbnail on Wikimedia's image servers with no user
    name or alternate port. The fetcher must not follow redirects. *)

type illustrate = thumbnail -> (string option, Radio_search_metadata.issue) result
(** Return the stored picture key, or no key when the picture is missing. *)

val work :
  send:Radio_search_services.send -> language:string -> Radio_search_musicbrainz.work ->
  (Yojson.Safe.t, Radio_search_metadata.issue) result

val artist :
  send:Radio_search_services.send -> language:string -> illustrate:illustrate ->
  Radio_search_musicbrainz.artist -> (Yojson.Safe.t, Radio_search_metadata.issue) result
(** Use the first linked language for the introduction. Choose the
    longer article for the detailed notes, preferring the station's
    language on a tie. Store a photo only with its source and credit. *)
