(** Finding songs for somebody who presents. [Radio_searches_laws] says whom the
    station asks and which songs are one choice, and {!Radio_search_order} in which
    order they stand. *)

type wanted =
  | All
  | In_catalog  (** Nobody is asked. *)
  | From of Radio_station.Track.source

(** The station at an instant. *)
type station = {
  country : string;
  automatic_first : bool;  (** Songs that a listener without any service hears come first. *)
  access : Radio_store.Recordings.access;
  ready : Radio_store.Recordings.candidate -> bool;  (** Whether a file of the station can be played. *)
  rests : Radio_station.Track.t -> Radio_store.Tracks.details -> bool;
      (** Whether the song may not be played again yet. It is also asked for songs that
          the catalog does not have. *)
}

type found = {
  songs : Radio_store.Tracks.kept list;
  unanswered : (Radio_station.Track.source * string) list;  (** Services that did not answer, and why. *)
  unregistered : Radio_search_answers.page list;
      (** The song of a link that the catalog does not take, because nobody could read its
          length, or it is too short or too long. *)
}

val songs :
  Radio_store.Database.t -> Radio_search_services.t -> by:string option -> now:(unit -> float) ->
  station:(unit -> (station, string) result) -> wanted -> most:int -> string list -> (found list, string) result
(** What each text finds: a link or an id its song, and other words up to [most] of
    1 to 20 songs. All services are asked at the same time. After the last one has
    answered [station] is asked again, and nothing else happens in this domain
    until the songs are chosen, so all of them are chosen from the same catalog. The
    songs of Spotify and Apple Music are written into the catalog. Of a mix only
    those videos are written that are on a page. *)

(** A recording that somebody can play. *)
type choice = {
  song : Radio_store.Tracks.kept;  (** Of its songs the one that was found first. *)
  rests : bool;
  recordings : (Radio_station.Track.source * Radio_station.Track.t) list;  (** One of each service. *)
  isrc : Radio_recording.isrc option;
  album : string option;
  year : int option;
  automatic : Radio_station.Track.source list;  (** Where a listener without any service hears it. *)
}

val choices :
  Radio_store.Database.t -> station -> Radio_station.Track.t list -> (choice list, string) result
(** These songs of the catalog, each recording once. *)
