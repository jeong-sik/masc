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

type batch

val page_limit : int

val collect :
  Radio_store.Database.t -> Radio_search_services.t -> by:string option -> station -> wanted ->
  most:int -> string list -> (batch, string) result
(** Contact the stores outside a transaction. No catalogue entry is written here.
    Keep the batch with the station and request that started the search. *)

val verify :
  batch -> Radio_store.Database.t -> by:string option -> station ->
  (unit, Radio_store.Command.trouble) result
(** Keep the same open catalogue handle, caller and market through
    registration and the final read after linking. *)

val publish :
  batch -> now:(unit -> float) ->
  authorize:(Radio_store.Database.t -> by:string option -> at:float -> (station, Radio_store.Command.trouble) result) ->
  (found list, Radio_store.Command.trouble) result
(** Take the original database's writer and sample the clock before
    calling [authorize] for the current actor, channel and any queue
    revision. Recheck the country before the first write. An error
    during selection or registration rolls back all pages together.
    Use the supplied connection. The callbacks must not start another
    transaction or wait on network services. *)

val songs :
  Radio_store.Database.t -> Radio_search_services.t -> by:string option -> now:(unit -> float) ->
  station:(unit -> (station, string) result) -> wanted -> most:int -> string list -> (found list, string) result
(** What each text finds: a link or an id its song, and other words up to [most] of
    1 to 20 songs. All services are asked at the same time. After the last one has
    answered [station] is asked again under the writer. It must not
    start a transaction or wait for a network service. Registration and selection of
    every page then share one transaction and one timestamp. The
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
