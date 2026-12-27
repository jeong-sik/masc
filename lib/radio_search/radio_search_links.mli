(** The same recording on another service, by {!Radio_recording}. *)

(** {1 What the services are asked} *)

type answer = (Radio_search_answers.t list, string) result
(** [Error] when the service did not answer, which is not the same as having no
    such song. *)

(** What several places know together. *)
type findings = {
  songs : Radio_search_answers.t list;
  silent : string option;
      (** Why one of them did not answer. It may have the song that was meant, even
          if another one had songs. *)
}

val of_one : answer -> findings
(** Of a service that is asked in one place only. *)

val certain : findings -> answer
(** For the song of an id or a code: once one place has it, it does not matter who
    was silent. *)

(** What one service sells in one country. *)
type shop = {
  named : string -> answer;  (** A search for a few words. *)
  coded : Radio_recording.isrc -> answer;
  song : Radio_station.Track.t -> answer;  (** One song by its id. *)
}

(** Those that the station can ask. *)
type services = {
  apple : (string -> shop) option;  (** By the two capital letters of a country. *)
  spotify : shop option;
  videos : (string -> answer) option;  (** A search on YouTube. *)
}

val only : Radio_station.Track.t -> answer -> answer
(** Only that song of the answer. A service may also give one that it takes for
    the same. *)

val first : ('place -> answer) -> 'place list -> findings
(** The songs of the first place that has any. The places after it are not asked. *)

val anywhere : (string -> shop) -> country:string -> (shop -> answer) -> findings
(** {!first} in this country, in Korea and in America. *)

(** {1 For one listener} *)

val on_apple :
  (string -> shop) -> country:string -> without:Radio_station.Track.t list -> Radio_station.Track.t ->
  Radio_store.Tracks.details -> Radio_search_answers.t option * string list
(** The song that Apple Music sells in the listener's country for this one, whose
    length was measured, and what went wrong. Nothing is written. That no song
    was found is certain only when nothing went wrong. A code that only another
    recording of the song has is to be put into the details first. *)

(** {1 For the catalog} *)

type linked = {
  kept : Radio_search_answers.t list;  (** Songs that were written into the catalog. *)
  trouble : string list;  (** Why the search has to be done again soon. *)
}

val link :
  Radio_store.Database.t -> services -> country:string -> unavailable:Radio_station.Track.t list -> by:string option ->
  now:(unit -> float) -> Radio_station.Track.t -> (linked, string) result
(** Looks for a song of the catalog on the services that it is not linked with yet,
    and links what is the same recording. {!Radio_store.Recordings.due} says when
    to do it again. No [unavailable] video is taken. What the song's own service
    says of it is written before the others are asked. Not to be called while the
    station may ask nobody: the song would count as one that no other service
    has. *)
