(** Linking the songs of the catalog while the station goes on. *)

type t

val create : sw:Eio.Switch.t -> Radio_store.Database.t -> Radio_search_services.t -> now:(unit -> float) -> t
(** What is not over yet ends with [sw], and its {!wait} is an [Error]. *)

type search
(** It goes on by itself, whether anybody waits for it or not. *)

val start :
  t -> country:string -> unavailable:Radio_station.Track.t list -> Radio_station.Track.t ->
  (search option, string) result
(** Looks for the other recordings of a song by {!Radio_search_links.link}. When
    the song is being looked for already, it is that search. [None] when
    {!Radio_store.Recordings.due} says that it is not time, or there is nobody to
    ask. An [Error] when it would start one after the end of [sw]. *)

val wait : search -> (Radio_search_links.linked, string) result
(** An exception while looking is an [Error] too. *)

val wait_a_little : _ Eio.Time.clock -> seconds:float -> search list -> unit
(** Until all of them are over, but not longer than this. *)
