(** Finding a song for a listener who wants to ask for one. Nothing is written into
    the catalog. *)

type access = Catalog | Online of Radio_search_services.t
(** A [Catalog] lookup cannot contact a service or consult a cached service reply. *)

type offer =
  | Known of Radio_store.Song.t
  | Sold of Radio_search_answers.t  (** On iTunes, or what a link leads to. *)
  | Described of Radio_search_answers.page  (** The page of a link, without a length that a song has. *)

type offers = {
  offers : offer list;
  unanswered : (Radio_station.Track.source * string) list;  (** Services that did not answer, and why. *)
  unreadable : int;  (** Unreadable records in the final catalogue read. Never shown to the listener. *)
}

val offers :
  Radio_store.Database.t -> access -> country:string -> most:int -> string ->
  (offers, string) result
(** A link or an id finds its song. For other words the best [most] songs of the
    catalog come first, and iTunes fills the rest, with [most] from 1 to 12. Two
    songs with the same artist and title are one. *)
