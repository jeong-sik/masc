(** What the music services answer to a search. *)

type t = {
  song : Radio_store.Tracks.song;
  upload : string option;  (** The whole title of a video. *)
  youtube_explicit_credit : bool;
}
(** A playable song whose length the service gave. A part of an answer that
    names no playable song is left out: one without an id of its service, an
    artist and a title, a usable length, or with a name that is not one line of
    text. An answer without a list of songs where the service has one is an
    [Error]: it does not say that there are none. *)

type page = {
  place : Radio_station.Track.place;
  artist : string;
  title : string;
  seconds : int option;
  channel : string option;
  album : string option;
  year : int option;
  tags : string list;
  upload : string option;
  youtube_explicit_credit : bool;
}
(** A song page described by oEmbed and optionally measured by yt-dlp. [seconds]
    is [None] when nobody read its length, and may otherwise be outside 45 to
    900 seconds. *)

val playable_song : page -> t option
(** Promotes a described page to a playable song only when its length is within
    45 to 900 seconds. *)

val rounded : float -> int
(** Of two whole seconds that are as near, the even one. *)

(** {1 Apple Music and iTunes}

    A song without a length is left out. *)

val apple_search : Yojson.Safe.t -> (t list, string) result
(** Songs that Apple Music finds. *)

val apple_songs : Yojson.Safe.t -> (t list, string) result
(** Songs that it was asked for by their id or their ISRC. *)

val itunes : Yojson.Safe.t -> (t list, string) result
(** Songs that iTunes finds, or was asked for by their id. *)

(** {1 Spotify} *)

val spotify_search : Yojson.Safe.t -> (t list, string) result
val spotify_song : Yojson.Safe.t -> t option

val spotify_page : Radio_station.Track.place -> Yojson.Safe.t -> page option
(** The song of a link, as Spotify describes it to everybody (oEmbed). It does
    not say who plays the song nor how long it is. *)

val spotify_token : Yojson.Safe.t -> (string * float option) option
(** What Spotify gives for a login, and how many seconds it says that this lasts. *)

(** {1 SoundCloud} *)

val soundcloud_page : ?described:Yojson.Safe.t -> Radio_station.Track.place -> Yojson.Safe.t -> page option
(** As {!spotify_page}, with an optional yt-dlp description for its length. A
    page that is not one song is left out. *)

(** {1 YouTube}

    A video is a song when it lasts 45 seconds to 15 minutes. When YouTube does
    not name its artist and its song, {!Radio_recording.split_upload} reads them
    from its title. *)

val videos : string -> t list
(** Videos that yt-dlp finds: a JSON object on each line, and no video twice. *)

val video : Radio_station.Track.place -> page:Yojson.Safe.t -> described:Yojson.Safe.t option -> page option
(** The video of a link, as YouTube describes it to everybody (oEmbed) and, when
    it was asked, as yt-dlp does. The first of yt-dlp's names and YouTube's that
    are one line of text name the song. *)
