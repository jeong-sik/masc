(** Asking the music services: which requests are made, with which login, and
    what is remembered between them. A value is for the fibers of one domain. *)

(** {1 Requests} *)

val max_reply_bytes : int
(** Upper bound on one catalogue or song metadata reply. *)

type request = {
  url : string;
  headers : (string * string) list;  (** They hold the station's logins, so they are never logged. *)
  form : string option;  (** Sent with POST. Without one the request is a GET. *)
}

val get : ?headers:(string * string) list -> string -> (string * string) list -> request
(** Assemble a GET request with the service's public address and
    percent-encoded query parameters. Does not contact the service. *)

type reply = { status : int; body : string }

type send = request -> (reply, string) result
(** Must follow no redirect, because the headers would go along, and end by
    itself. [Error] when there was no whole reply. *)

(** {1 The services} *)

type t

(** A link that leads to no song for the catalog. *)
type unknown = {
  page : Radio_search_answers.page option;
      (** What its page says. Nobody could read how long the song is, or it is too
          short or too long. *)
  trouble : string option;  (** Why a service that was asked did not answer. *)
}

val create :
  send:send -> yt_dlp:Radio_search_yt_dlp.run option -> now:(unit -> float) ->
  apple:(unit -> Radio_search_logins.apple option) -> spotify:(unit -> Radio_search_logins.spotify option) -> t
(** The logins are read again for each search, so another file is used at once.
    [now] counts seconds and is not set back. *)

val apple_chart : t -> Radio_station.Config.t -> (Yojson.Safe.t, string) result
(** A separate request for public chart metadata. No login is read.
    Call outside station transactions only when the chart is requested. *)

val searched : t -> Radio_station.Track.source list
(** Where a person's search can look: on Spotify with a login, on Apple Music or
    iTunes, and on YouTube with yt-dlp. *)

val forget_spotify : t -> unit
(** After a successful reload. Wait for any pending sign-in, then forget
    both a cached token and a previous refusal. Makes no request. *)

val can_ask : t -> bool
(** Whether {!for_catalog} has anybody at all. *)

val for_catalog : t -> country:string -> Radio_search_links.services
(** Those that the station has a login or a program for. *)

(** {1 For one listener} *)

val on_apple :
  t -> country:string -> without:Radio_station.Track.t list -> Radio_station.Track.t -> Radio_store.Tracks.details ->
  (Radio_search_answers.t option, string) result
(** {!Radio_search_links.on_apple}, remembered for an hour, or for 15 minutes when
    the shop has no such song. [Error] when none was found and something went
    wrong: this is not remembered. *)

(** {1 For a person who searches}

    Songs that were found are remembered for ten minutes, unless somebody who was
    asked did not answer. [most] is 1 to 12. *)

val named_on_apple : t -> country:string -> most:int -> string -> Radio_search_links.findings
(** In Apple Music, or in iTunes when Apple Music cannot be asked. *)

val named_on_spotify : t -> country:string -> most:int -> string -> Radio_search_links.findings
val named_on_youtube : t -> most:int -> string -> Radio_search_links.findings

val linked : t -> country:string -> Radio_station.Track.place -> (Radio_search_answers.t, unknown) result
(** The song of a link. A file of the station is on no service. *)

(** {1 For a listener}

    A listener starts no program. *)

val named_on_itunes : t -> country:string -> most:int -> string -> Radio_search_links.findings
(** Songs that everybody can find, remembered as the others are. *)

val described : t -> country:string -> Radio_station.Track.place -> (Radio_search_answers.t, unknown) result
(** {!linked}, but nobody measures a video or a song of SoundCloud. Remembered for
    five minutes, unless a service did not answer. *)
