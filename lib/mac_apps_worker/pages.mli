(** Apps that are web pages inside: those built with Electron, and Chrome. They tell
    of nothing in a page before somebody has asked them to.

    Chromium puts a page to rest when macOS tells it that nothing of its window shows.
    Until some of it shows again, the page draws nothing and does not scroll. It tells
    of what has changed in it only when it is asked for something, and its app does not
    get the shortcuts that the page makes no use of. One that is at rest when its app is
    asked for the first time tells of nothing at all before it has shown.

    macOS tells that to nobody else. It goes by what is opaque in the windows above, so
    a page under a window of about its own size can go on all the same. *)

open Mac_apps.Mac_port

type t
(** Which apps were asked. *)

val create : unit -> t

val keep : t -> window list -> unit
(** Forgets the apps that have none of these windows. *)

val at_rest : string
(** What a Keeper hears of a page that may be at rest. *)

module Make (Mac : S) : sig
  val ask : t -> Clock.t -> window -> unit
  (** The app of this window, once: asking again would put it off. *)

  val may_come : t -> Clock.t -> int -> bool
  (** The app was asked a moment ago, and its pages can still be on their way. *)

  val has_some : t -> int -> bool
  (** The app with this pid is one of them. *)

  val has_to_show : t -> int -> unit
  (** Its page has told of nothing in all that time, so it is at rest. It {!may_come}
      again from the next {!ask} on that finds some of the window in sight. *)

  val may_rest : t -> window -> bool
  (** The app is one of them, and nothing of this window shows. *)

  val place_of : window -> Mac.element -> point
  (** Its middle, and that of the window when its app does not say where it is. *)

  val wake : window -> point -> unit
  (** Asks for what is at this place, each time. The page that is there tells what has
      changed in it first, a moment later. *)

  val catch_up : t -> Clock.t -> window -> Mac.element list -> unit
  (** Lets the page in this window tell what has changed in it, and the pages that
      these elements are in, if it may be at rest. *)

  val is_of_chromium : Mac.element -> bool

  val is_of_webkit : Mac.element -> bool
  (** Only what is in a page: Safari's own fields are like those of any app. *)

  val is_in_a_text_of_webkit : Mac.element -> bool
  (** As the cell of a table that is a field of its own. The text around it has the caret,
      and gets what is put in as a whole. *)

  val view_around : Mac.element -> Mac.element option
  (** What the app has around a page of WebKit, for something in that page. *)
end
