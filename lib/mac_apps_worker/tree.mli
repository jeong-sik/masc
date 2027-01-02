(** What is in a window, as its app describes it to a screen reader. *)

open Mac_apps.Mac_port

type mark = Disabled | Enablement_unknown | Focused | Selected
(** A view whose AXEnabled value was missing or not Boolean remains
    visible. Check it directly before using it as an input target. *)

type told = { called : string; name : string; value : string; turns : bool; marks : mark list; row : string }
(** What a list says of an element besides its number and its place: it is
    [called] a ["button"], and its name is ["Save"]. When it [turns], the same
    press turns it on and off again, and its value says which of them is next.
    [row] is the name of the row that it is in, if it is in one. An app uses the
    same button again for another row when it scrolls. *)

type 'element item = {
  element : 'element;
  role : string;  (** Of AXRoleConstants.h. *)
  told : told;
  place : frame option;  (** What of it is in view, on the screen. *)
  hides : bool;  (** It tells how many letters it holds, and not which, as a field for a password does. *)
  depth : int;  (** How many others of the list it is in. *)
}

type cut_short = Too_many | Unanswered  (** The app stopped answering. *)

val why_cut_short : cut_short -> string

type 'element seen = {
  items : 'element item list;  (** An element comes before what is in it. *)
  beyond : int;  (** So many more are there, scrolled out of view. *)
  has_a_page : bool;  (** A web page is among them that has told what is in it, in view or not. *)
  cut : cut_short option;  (** Why these are not all of them. *)
}

val is_field : _ item -> bool
(** What is typed goes into it. *)

val is_the_same : told -> _ item -> bool
(** This is what was told of it, and a press does to it what it would have done.
    An app can use one element for something else, and turn one off. *)

val holds_the_same : told -> _ item -> bool
(** Nor is what it holds another by now, for one without a name. It is known by
    nothing else. *)

val is_a_hint : hint:string -> chosen:(int * int) option -> string -> bool
(** Whether this is no value of a field for a password. An empty one of Safari gives its
    hint, and the caret is at the start then. *)

val cut : frame -> frame -> frame option
(** What of the second one is in the first. *)

val middle : frame -> point
val holds : frame -> point -> bool

val pages : 'element item list -> 'element list
(** The web pages among them. A page can have others in it. *)

val from_the_back : 'element item list -> 'element item list
(** Each of them comes after those that it covers. *)

(** {1 What macOS answers} *)

val menu : string
(** The role of a menu. *)

val web_area : string
(** The role of a web page. *)

val text_area : string
(** The role of a field that has room for several lines. *)

val combo_box : string
(** The role of a field that opens a list. *)

val slider : string

val knob : string
(** The role of what moves along a slider. *)

val number : float -> string

val text : _ value -> string
(** Without the blanks around it, and empty for anything else. *)

val no_answer : string
(** Why there is nothing to tell: the app does not answer. *)

module Make (Mac : S) : sig
  val in_window : ?every:bool -> window -> Mac.element -> (Mac.element seen, string) result
  (** Everything in view in this window. A row, a button and the like is named by
      the text in it, and that text has no line of its own. With [every] there is
      also what says nothing of itself, such as a group without a name. *)

  val whole : pid:int -> Mac.element -> (Mac.element seen, string) result
  (** An element of this app and everything in view in it. *)

  val alone : Mac.element -> (Mac.element item, string) result
  (** The element, and nothing of what is in it. [row] is empty, and whether it has
      the focus is not told. *)

  val focused : int -> Mac.element option
  (** What takes the keys in the app with this pid. *)

  val hides : Mac.element -> bool
  (** Whether it is a field that hides its text, so far as its app says so. *)

  val row_of : Mac.element -> string
  (** The name of the row that it is in, and empty when it is in none. *)

  val named : Mac.element -> Mac.element item option
  (** The element, or when it has no name the nearest one around it that has. *)

  val field_at : Mac.element -> Mac.element option
  (** The field that takes what is typed after a press on this element. *)

  val is_in : Mac.element -> Mac.element -> bool
  (** The first is the second, or not deep in it. *)

  val is_chosen_from : Mac.element -> Mac.element -> bool
  (** The first is a list, a table or the like, and the second is in it. The name
      of a file looks like a field, and what is typed goes to the list. *)

  val page_around : Mac.element -> Mac.element option
  (** The page that this is in. A frame of one is a page of its own. *)

  val is_in_a_page : Mac.element -> bool

  val text_around : Mac.element -> Mac.element option
  (** What somebody writes there, when this is a part of it: a heading, or the cell of a table
      that is a field of its own. *)

  val is_a_part_of : Mac.element -> Mac.element -> bool
  (** The second is the text around the first, or one around that. *)

  val in_the_way_of : Mac.element -> Mac.element -> Mac.element item option
  (** [in_the_way_of element there] is what gets a press that is meant for [element]
      when their app says that [there] is at the place. [None] when one of them is in
      the other, when it is only drawn there, and when the app does not say what they
      are in. *)

  val text_near : Mac.element -> Mac.element option
  (** The first text in this element, or in the nearest one around it that has some,
      up to the page. It goes along when that scrolls, in view or not. *)

  val goes_by_a_point : Mac.element -> (unit -> bool) option
  (** Whether this text has gone from where it is now by about a point and no more,
      each time that it is asked. [None] when its app does not say where a text is. *)

  val is_at : Mac.element -> point -> bool
  (** This place on the screen is in its frame, whatever else is there. *)

  val window_itself : Mac.element -> Mac.element option
  (** The window that this is in, or is itself. A sheet is in one, and the desktop is not. *)

  val is_below_a_sheet : pid:int -> Mac.element -> bool
  (** A sheet of this app has the keyboard, and hangs on the window that the element
      is in. Nothing that is typed gets to the element then. *)

  val deepest : int
  (** So many elements are around another one at most. *)

  val window_around : Mac.element -> int option
  (** Its number. *)

  val belongs : Mac.element -> window:int -> bool
  (** It is in the window with this number, or in a sheet or a popover of it. *)
end
