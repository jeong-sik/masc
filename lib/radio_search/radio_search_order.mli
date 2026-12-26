(** In which order the songs that were found are shown. *)

val label : string -> string
(** A name without the difference between capital and small letters, and with
    one blank wherever it has some. *)

val has_both : string -> bool
(** Whether somebody typed one of the signs that stand between an artist and a
    title. *)

val is_typed : asked:string -> 'i Radio_catalog_laws.details -> bool
(** Whether [asked] is just the artist and the title of this song, with such a sign
    or a blank between them. *)

type 'a t = 'a Radio_catalog_laws.choice
(** A found song, and what the order depends on. *)

val choice :
  asked:string -> played:bool -> automatic:bool -> Radio_station.Track.t -> 'i Radio_catalog_laws.details -> 'a ->
  'a t
(** [asked] is what somebody typed. [played] says that the song may not be
    played again yet, and [automatic] that a listener without any service hears
    it. *)

val page : saved:('a -> bool) -> most:int -> 'a t list -> 'a list
(** What a person sees, by {!Radio_catalog_laws.ranked}. The [saved] songs always
    stay: the search has just written them into the catalog. The first of the
    others fill the page. *)

val unplayed_first : most:int -> 'a t list -> 'a list
(** The first of them, after those that may be played have moved up. *)

val shortlist : ready:('a -> bool) -> most:int -> 'a t list -> 'a list
(** The songs of the catalog that a page of [most] songs is chosen from, by
    {!Radio_catalog_laws.shortlisted}: twice as many, or more when more of them
    are exactly what was typed, and never more than 40. [ready] looks whether a
    file of the station can be played. It is asked only for a file, when its turn
    comes. *)
