(** Which windows are open, and which of them are only a part of another one. *)

open Mac_apps.Mac_port

val has_closed : int -> string

val closed : int -> string
(** Why nothing more can be done in the window with this number. *)

type mine = {
  own : window list;
      (** The one in front of the others is first, and those that are not on the screen are last. *)
  parts : window list;
      (** Sheets and popovers on the screen. macOS shows each as a window of its own, and its app lists it inside another
          one. *)
}

module Make (Mac : S) : sig
  val elements : pid:int -> ((int * Mac.element) list, trouble) result
  (** The windows that an app lists, by their numbers. It lists none that is a
      part of another, and macOS leaves out those in another space. *)

  val find : int -> window option
  (** The open window with this number. An app keeps windows that it has closed,
      and those of the tabs behind the one that shows. They are not open. *)

  val on_the_screen : unit -> window list
  (** Of every app, from the front to the back. *)

  val is_out_of_sight : window -> bool
  (** Nothing of it shows: it is not on the screen, others lie over all of it, or the
      screen is locked or asleep. macOS does not say of a window whether it lets see
      through it, so each is taken not to. *)

  type all
  (** What there is at one moment. *)

  val read : unit -> all

  val apps : all -> window list
  (** One window of each app that has some, the app in front first. *)

  val of_app : ?all:all -> int -> mine
  (** Of this pid. *)
end
