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

val glance : float
(** Somebody can go to such an app at any time. It gives them the keyboard in the
    window where a run has left it, which need not be the one that they see. So
    somebody has to look for that after so many seconds, again and again. *)

val told : t -> int list
(** The pids of these apps. *)

val until_told : t -> unit
(** Returns as soon as there is one. *)

val is_unused : t -> Clock.t -> int -> bool
(** No run has been in the app with this pid for {!while_}. *)

val has_taken : t -> int -> bool
(** A run has taken the keyboard in the app with this pid since this was asked last. *)

module Make (Mac : S) : sig
  val says_so : int -> bool
  (** The app with this pid takes itself for the one in front. *)

  val window_in_use : int -> (int * Mac.element) option
  (** The window that has the keyboard, by what the app with this pid says: its
      number, and the window itself. That goes on to serve when somebody has left the
      space of the window, and macOS does not list it any more. *)

  val focused_window : int -> int option
  (** Its number. *)

  val shows_in_another_space : window -> bool
  (** Whether this one shows as soon as somebody goes to its space. It does not from
      the Dock, nor if its app is hidden. *)

  val shows_a_menu : int -> bool
  (** The app with this pid has one open. Any press beside it would close it. *)

  val press_nowhere : window -> unit
  (** This window has the keyboard from now on, if its app takes itself for the one in
      front. *)

  val give_keyboard : Ending.t -> window -> unit
  (** The same as a movement, which the end of the worker waits for.
      @raise Ending.Over when it has come. *)

  val go_to : t -> Clock.t -> Ending.t -> part_of:window -> window -> bool
  (** From now on the app takes what comes to this window as if the app were in
      front and the window had the keyboard. A popover is a part of another window,
      and any other one is its own part. False when the app does not say that it
      does, and for a window in the Dock or of a hidden app. An open menu stays
      open. *)

  val rest : t -> Clock.t -> int -> unit
  (** A run in the app with this pid is over. *)

  val leave : t -> int -> bool
  (** The app with this pid hears that it is not in front any more. False when there
      is no need: it was not told that it is, or somebody has gone there. *)

  val leave_all : t -> unit
end
