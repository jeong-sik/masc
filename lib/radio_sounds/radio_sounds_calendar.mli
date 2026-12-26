(** Calendar of the station's own recordings. *)

type rule = {
  channels : string list;
  months : int list;
  first : float option;
  past : float option;
  minute : int option;
}

type t

val create : Radio_station.Config.t -> rule list -> t
(** Also indexes the individual booking minutes when the station has
    no common minutes. The index is tied to one station time zone. *)

val window : t -> now:float -> (int * int) option
(** Half-open station window. The next real minute can close it early. *)

val following : t -> after:float -> int option
(** The first station minute strictly after this instant. *)

val covers :
  t -> rule -> channel:string -> at:float -> seconds:float -> (bool, string) result
(** From the first occupied second through the last. *)

val due :
  t -> rule -> channel:string -> at:float -> seconds:float -> (int option, string) result
(** The actual booked minute that allows this whole recording now. *)

val next :
  t -> rule -> channel:string -> after:float -> until:float -> seconds:float ->
  rested:float option -> served:int option -> (float option, string) result
(** For an individual booking. A rest can end in a window already open. *)
