(** The songs that an operator gives the catalog in [library.json]. *)

type batch

val read : string option -> (batch, string) result
(** Read and validate the optional file outside a transaction. An absent
    file supplies no songs. The worker accepts at most four MiB. *)

val count : batch -> int
val skipped : batch -> int
val install : Radio_store_database.writing -> batch -> at:float -> (unit, string) result
(** Register exactly the songs counted in the response. *)

val add : Radio_store_database.writing -> Yojson.Safe.t -> at:float -> (int, string) result
(** Adds each song of the list as the Keeper [seed] and says how many there
    were. An entry that names no song, or another kind of song than its
    [source], is left out. *)
