(** Which windows are open, and which of them are only a part of another one. *)

open Mac_apps.Mac_port

val has_closed : int -> string

val closed : int -> string
(** Why nothing more can be done in the window with this number. *)

val is_big_enough : window -> bool
(** For somebody to read something in it. Most items of the menu bar are not. *)

type mine = {
  own : window list;
      (** The one in front of the others is first, and those that are not on the screen are last. *)
  parts : window list;
      (** Sheets and popovers. macOS shows each as a window of its own, and its app lists it inside another one. *)
}

module Make (Mac : S) : sig
  val elements : pid:int -> ((int * Mac.element) list, trouble) result
  (** The windows that an app lists, by their numbers. It lists none that is a
      part of another, and of those in another space only the one that it uses
      there. *)

  val listed_and_in_use : pid:int -> (int list * int option, trouble) result
  (** The numbers of the windows of an app in the space that shows, and of the one with
      the keyboard, which can be a part of another. The app is asked once for both. *)

  val is_in_a_space : window -> bool
  (** Of this display or that one, shown or not. *)

  val find : int -> window option
  (** The open window with this number. An app keeps windows that it has closed,
      and those of the tabs behind the one that shows. They are not open. *)

  val on_the_screen : unit -> window list
  (** Of every app, from the front to the back. *)

  val in_every_space : unit -> window list
  (** And those that come up when somebody goes to another space. *)

  val all_of : int -> window list
  (** All that this app has open in every space, also what is only a part of a window. *)

  val in_the_space_of : window -> window list
  (** All that its app has in the same space, and the window itself while it is open. *)

  val has_arrived : window -> bool
  (** It is on the screen, and so is the space that it is in: what a hand does in it
      does not get lost on the way there. *)

  val state_of_the_screen : unit -> string option
  (** Why it shows nothing. *)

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
