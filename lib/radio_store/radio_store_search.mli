(** Finding a song of the catalog by its words. *)

val normal : string -> string
(** The letters and digits of a name, in one case. Two names of a song that differ
    in nothing else are one. *)

val songs :
  Radio_store_database.t -> ?source:Radio_station.Track.source -> string ->
  (Radio_store_tracks.kept list, string) result
(** Those that {!Radio_catalog_laws.rank_of} ranks, the best first and the newer
    first of two with the same rank. A query without a letter or a digit finds
    every song, the newest first. *)

val public_link : Radio_store_database.t -> Radio_station.Track.t -> (Radio_store_song.t option, string) result
val public_matches : Radio_store_database.t -> most:int -> string -> (Radio_store_song.t list, string) result
(** Only public catalogue details. A direct link never reads tags. A word
    search can match a tag without reading private files or contributor details. *)
