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

val targets : rule -> string -> bool
val in_month : rule -> supplied:bool -> channel:string -> month:int -> first:int -> past:int -> bool
(** Can this recording be listed for the month?
    A programme must still fit it for it to count as stock. *)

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

val times : t -> minute:int -> first:int -> past:int -> (int list, string) result
(** All actual occurrences in the half-open interval, in order. *)

val first_play :
  t -> rule -> channel:string -> first:int -> past:int -> seconds:float -> (float option, string) result
(** Earliest start covered by this campaign in the given interval,
    including its first instant. Check the programme end separately. *)
