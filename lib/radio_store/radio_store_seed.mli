(** The songs that an operator gives the catalog in [library.json]. *)

val add : Radio_store_database.writing -> Yojson.Safe.t -> at:float -> (int, string) result
(** Adds each song of the list as the Keeper [seed] and says how many there
    were. An entry that names no song, or another kind of song than its
    [source], is left out. *)
