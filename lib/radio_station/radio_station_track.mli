(** A song by the id that a service or the station gives it. *)

type t = private
  | Video of string  (** Of YouTube. *)
  | Spotify_song of string
  | Apple_song of string
  | Soundcloud_song of string  (** The first half of a SHA-256 of its address. *)
  | Vault_file of string  (** The SHA-256 of its contents. *)
  | Local_file of string  (** One in the station's music folder. *)

val of_string : string -> (t, string) result
(** As the catalog and the settings write it: the id of a video alone, or
    [spotify:track:], [apple:], [sc:], [vault:] or [local:] with the id of that
    kind. *)

val to_string : t -> string

(** {1 Where it is} *)

type source = Radio_catalog_laws.source

val source : t -> source

val sources : source list
(** All of them. Those of a recording are listed in this order. *)

val source_to_string : source -> string
val source_of_string : string -> source option

(** A song and its public address. A file of the station has none. *)
type place = private { id : t; address : string }

val place : t -> (place, string) result
(** Refuses a SoundCloud song, whose id does not tell its address. *)

val of_link : string -> place option
(** What a person or a service writes for a song: its address on YouTube,
    Spotify, Apple Music or SoundCloud, or its id there. Never a file of the
    station. *)

val is_a_bare_video : t -> string -> bool
(** Whether this text is only the id of that video. Such an id looks like a word, so
    somebody may have searched for the word. *)
