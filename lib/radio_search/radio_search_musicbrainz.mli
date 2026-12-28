(** Public catalogue metadata. This reader performs no audio requests. *)

type t
val create : mono:_ Eio.Time.Mono.t -> send:Radio_search_services.send -> t
(** Share a reader for the station. All MusicBrainz requests, including
    retries and album pages, start at least 1.1 seconds apart. Use a
    transport with the station's User-Agent, an eight second timeout
    and no redirects. *)

type wikidata
val item : wikidata -> string
(** Only the unique active Wikidata relation can supply an item. *)

type work = {
  people : (string * string list) list;
  article : wikidata option;
}

type album = Radio_store.Credits.album = { title : string; year : int }

type artist = {
  name : string;
  profile : wikidata option;
  albums : album list;
}

val recording :
  t -> Radio_recording.isrc -> (Radio_store.Credits.recording, Radio_search_metadata.issue) result
(** All stated first artist identifiers must agree. Work identifiers
    are checked separately and require a confirmed artist. *)

val work : t -> Radio_store.Notes.entity -> (work option, Radio_search_metadata.issue) result

val artist : t -> Radio_store.Notes.entity -> (artist option, Radio_search_metadata.issue) result
(** Dated studio albums only, in chronological order. Each release group
    must carry a unique identifier. Omit the entire list if two pages
    overlap, the count changes or the list does not fit. *)
