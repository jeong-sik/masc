(** What one Keeper was told of the Mac: the numbers of the elements and how
    large the windows were. A number names one element as long as its app has a
    window, and never another one after that. What a Keeper was told decides
    whether its next step still means what it did. *)

open Mac_apps.Mac_port

module Make (Mac : S) : sig
  type t

  val create : unit -> t

  val number : t -> pid:int -> Mac.element -> int
  (** The number that it has already, or a new one. *)

  val tell : t -> int -> Tree.told -> unit
  (** The Keeper reads this about the element with this number. *)

  val see : t -> int -> Tree.told -> unit
  (** It is so now, and there was no room to tell. *)

  val tell_place : t -> int -> point option -> unit
  (** The Keeper reads that the middle of it is here in its window, or hears that it is
      no longer where it was. *)

  val place : t -> int -> point option
  (** Where the Keeper takes it to be. *)

  val tell_keys : t -> pid:int -> Mac.element -> unit
  (** The Keeper hears that this field gets its next text key by key. *)

  val gets_keys : t -> Mac.element -> bool

  val told : t -> int -> (Mac.element * Tree.told) option
  (** What the Keeper has read of it last. None for a number that it has never
      read. *)

  val find : t -> pid:int -> int -> (Mac.element * Tree.told) option
  (** The same, and none for one of another app. *)

  val is_news : t -> int -> Tree.told -> bool
  (** It was otherwise when it was last told of or seen, or it is new. *)

  val tell_size : t -> window:int -> int * int -> unit
  (** The Keeper gets places in this window as it is, with this width and height. *)

  val size : t -> window:int -> (int * int) option

  val tell_list : t -> window:int -> int list -> unit
  (** The Keeper knows that these are in the window. *)

  val list : t -> window:int -> int list

  val tell_places : t -> window:int -> (View.area * Tree.told) list -> unit
  (** Where everything in this window is. One comes after those that it covers. *)

  val there : t -> window:int -> point -> Tree.told option
  (** What was at this place when the Keeper last got places in the window. *)

  val keep : t -> window list -> unit
  (** These are all the windows there are. Forgets apps and windows that are gone. *)
end
