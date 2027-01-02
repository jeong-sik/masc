(** Finding a song of the catalog by its words. *)

val normal : string -> string
(** The letters and digits of a name, in one case. Two names of a song that differ
    in nothing else are one. *)

val rank_line_bytes : int
(** Maximum bytes for one search term or one catalogue entry on the private pipe. *)

val validate_matching : string -> (unit, string) result
(** Check an edition of catalogue-search.toml without replacing the active rules. *)

val positions : query:string -> string list -> int list
(** Positions in the supplied list, in search order. Equal ranks keep
    their order in this snapshot. Empty text keeps every entry. *)

val songs :
  Radio_store_database.t -> ?source:Radio_station.Track.source -> string ->
  (Radio_store_tracks.kept list, string) result
(** Those that {!Radio_catalog_laws.rank_of} ranks, the best first and the newer
    first of two with the same rank. A query without a letter or a digit finds
    every song, the newest first. *)

type 'a selection = { selected : 'a; unreadable : int }
(** [unreadable] counts unusable catalogue rows seen during this read,
    before filtering by text or page size. A missing link is not a damaged row. *)

val public_link : Radio_store_database.t -> Radio_station.Track.t -> (Radio_store_song.t option selection, string) result
val public_matches : Radio_store_database.t -> most:int -> string -> (Radio_store_song.t list selection, string) result
(** Only public catalogue details. A direct link never reads tags. A word
    search can match a tag without reading private files or contributor details. *)
