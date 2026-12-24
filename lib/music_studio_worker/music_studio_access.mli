(** Which songs are shared with which Keepers. *)

type t

val create : beside:string -> t
(** The records lie beside this folder, the one of the songs. *)

val listed : t -> project:string -> keeper:string -> Studio_arrangement_laws.sharing

val set : t -> project:string -> keeper:string -> bool -> (unit, string) result

val songs_of : t -> keeper:string -> offset:int -> (Music_studio_pages.t, string) result
val keepers_of : t -> project:string -> offset:int -> (Music_studio_pages.t, string) result
