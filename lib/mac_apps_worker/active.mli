(** Apps in the back that take themselves for the one in front.

    An app that is behind another one leaves undone what a person expects of a
    click. The first press in its window only takes the window to the keyboard, a
    button of a tool bar finds nobody to do its work, and so does a menu item that
    is for the window with the keyboard. The app decides that and not macOS. So a
    run tells the app that it is in front, and what is on the screen stays as it
    is. *)

open Mac_apps.Mac_port

type t
(** Which apps were told so. *)

val create : unit -> t

val while_ : float
(** An app stays so for as many seconds after the last run in it. What it shows
    only in front, such as a popover, is still there when the Keeper goes on. *)

val unused : t -> Clock.t -> int list
(** The pids of the apps that have been so for that long since. *)

module Make (Mac : S) : sig
  val says_so : int -> bool
  (** The app with this pid takes itself for the one in front. *)

  val focused_window : int -> int option
  (** The number of the window that has the keyboard, by what the app with this pid
      says. *)

  val give_keyboard : Ending.t -> window -> unit
  (** This window has it from now on, if its app takes itself for the one in front. *)

  val go_to : t -> Clock.t -> Ending.t -> window -> bool
  (** From now on the app takes what comes to this window as if the app were in
      front and the window had the keyboard. False when the app does not say that it
      does, and for a window that is not on the screen. An open menu stays open. *)

  val rest : t -> Clock.t -> int -> unit
  (** A run in the app with this pid is over. *)

  val leave : t -> int -> bool
  (** The app with this pid hears that it is not in front any more. False when there
      is no need: it was not told that it is, or somebody has gone there. *)

  val leave_all : t -> unit
end
