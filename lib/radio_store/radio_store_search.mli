(** Finding a song of the catalog by its words. *)

val songs :
  Radio_store_database.t -> ?source:Radio_station.Track.source -> string ->
  (Radio_store_tracks.kept list, string) result
(** Those that {!Radio_catalog_laws.rank_of} ranks, the best first and the newer
    first of two with the same rank. A query without a letter or a digit finds
    every song, the newest first. *)
