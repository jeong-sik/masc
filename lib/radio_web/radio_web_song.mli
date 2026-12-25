(** Songs, as the station's page reads them. *)

val offer : Radio_search.Public.offer -> Yojson.Safe.t
(** A song to ask for: its name, its length and where it can be heard. The path
    of a file is never told, only the page of the station that plays it.
    [provider] says who has the song, [store] says so in words, and [ref] names
    it there. *)
