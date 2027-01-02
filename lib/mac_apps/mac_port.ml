(** What the mac-apps worker asks of macOS. {!Mac_native} asks the real one, and
    the tests play one.

    Everything is in points. A place on the screen counts from the top left of
    the main display, and a place in a window from the top left of the window. *)

type point = { x : float; y : float }
type size = { width : float; height : float }
type frame = { left : float; top : float; wide : float; high : float }

type window = {
  number : int;
  pid : int;
  layer : int;  (** 0 for the windows of a document; panels and menus are above. *)
  on_screen : bool;  (** False for one that is minimized, hidden or in another space. *)
  app : string;
  title : string;  (** Empty for a window without one. *)
  frame : frame;
}

type program = { bundle : string; path : string }
(** What runs under a pid. Either is empty when macOS does not say. *)

type installed = { shown_as : string; file_name : string; path : string }

(** Why the app did not do what it was asked through the accessibility API. *)
type trouble =
  | Gone  (** The element is no longer there. *)
  | Not_offered  (** It has no such attribute or action. *)
  | No_answer  (** The app was busy. It may do what it was asked later. *)
  | Code of int  (** Another answer of macOS, by its number. *)

type 'element value =
  | Nothing
  | Unread  (** Of a kind that this reads no further. *)
  | Text of string
  | Number of float
  | Flag of bool
  | Element of 'element
  | Many of 'element value array
  | Place of point
  | Extent of size
  | Span of int * int  (** From this character, so many. *)

type screen = Awake | Asleep | Locked

type hands = { mouse : float; keys : float; from_afar : float }
(** So many seconds ago somebody at this Mac last did something with them, and a press or a
    key last came from another program. One that shows this Mac on another computer sends so
    what somebody does there. *)

type button = Left | Right | Middle
type motion = Down of button | Up of button | Move | Drag of button

type modifier = Command | Shift | Option | Control

type writes = { alone : string; with_command : string }
(** What a key writes by itself, and with Command held down. A keyboard of
    another script has Latin letters there, and menus go by those. *)

(** Where input goes. *)
type towards =
  | In_the_back of { pid : int; window : int }
      (** To this window alone. The cursor stays where it is. *)
  | In_front  (** As if by hand: the cursor moves, and what is in front gets it. *)

module type S = sig
  type element
  (** Of the accessibility tree of an app. It stays the same element while the
      app keeps it. *)

  type lens
  (** What takes pictures of one window. *)

  val same : element -> element -> bool
  val hash : element -> int

  val start : unit -> bool
  (** Once, before anything else. False where there is no macOS. *)

  val may_record : unit -> bool
  (** macOS lets this process take pictures of the screen. *)

  val may_control : unit -> bool
  (** macOS lets this process read and use other apps. *)

  val holder : unit -> string option
  (** The app that macOS asks about for this process: the one it was started in. *)

  val screen : unit -> screen

  val displays : unit -> frame list
  (** Where each of them is that shows something. *)

  val windows : on_screen_only:bool -> window list
  (** Those on the screen from the front to the back. All of them have some that
      their apps have closed and keep. *)

  val numbered : int -> window option

  val spaces_of : int -> int list option
  (** The spaces that the window with this number is in, shown or not. One that its
      app has closed and keeps is in none, nor is that of a tab behind another.
      [None] when macOS does not say. *)

  val spaces_shown : unit -> int list
  (** One for each display, and none when macOS does not say. A display on its way to
      another space has the one that it comes from until it is there, and what a hand
      does meanwhile gets lost. *)

  val app_in_front : unit -> int option
  (** Its pid. It need not have a window. *)

  val hides_what_is_typed : unit -> bool
  (** Whether a field for a password has the keyboard of an app, also of one in the back
      that takes itself for the one in front. A terminal can hide all that is typed in
      it, too. While the app in front does so, macOS lets it go by when another one asks
      for the front itself, as ["AXFrontmost"] has it do. *)

  val go_to_app : int -> (unit, trouble) result
  (** Brings the app with this pid to the front as if somebody had chosen it. *)

  val last_used : unit -> hands
  (** Of the mouse its left button counts, and a swipe to another space, and of the keys
      each one. macOS tells of it at the end of the half second that it was in, and gives
      the time at which that began. What {!mouse}, {!wheel} and {!key} send does not
      count. macOS keeps only the last press and the last key of all that programs send, so
      one of this program hides what has come [from_afar] before it. What is done at this
      Mac can count there, too. *)

  val holds_a_shortcut : unit -> bool
  (** Whether somebody at this Mac holds Command, Option or Control down. macOS tells
      that at once, and nothing of it afterwards. *)

  val brings_up_what_is_pressed : unit -> bool
  (** Whether a window that gets the keyboard by what {!mouse} presses in it can come up
      over all others, also when its app is in the back. It does so on macOS 26, though
      not every time. *)

  val program : int -> program option

  val installed : unit -> installed list
  val with_bundle : string -> string option
  (** The path of the app with this bundle id. *)

  val real_path : string -> string option
  (** The same place with no link on the way, if there is anything. All paths that
      macOS tells here are such. *)

  val launch : app:string -> file:string option -> (int, string) result
  (** The path of the app, and a file for it to open. Its pid when it is up. It
      stays behind what is in front. *)

  val lens : int -> (lens, string) result
  (** For the display that the window is on now. It serves no longer when the
      window has gone to another one. *)

  val sharpness : lens -> (float, string) result
  (** Pixels in a point, where the window is. *)

  val picture : lens -> frame -> width:int -> height:int -> (string, string) result
  (** PNG of this part of the window, with what hangs on it, such as a sheet. *)

  val glimpse : lens -> frame -> width:int -> height:int -> (string, string) result
  (** The same as a byte of grey for each pixel. *)

  val app : int -> element
  val read : element -> string list -> (element value list, trouble) result
  (** One for each attribute, in their order. Safari has [Nothing] for ["AXFocusedUIElement"] beside others. *)

  val text_in : element -> from:int -> length:int -> (string, trouble) result

  val place_of_text : element -> from:int -> length:int -> (frame, trouble) result
  (** Where this part of a text is, on the screen or beyond it. Chromium has every
      element that is scrolled out of view at the edge, and still says this of its
      text. *)

  val actions : element -> (string list, trouble) result
  val perform : element -> string -> (unit, trouble) result
  val may_write : element -> string -> bool
  val write : element -> string -> element value -> (unit, trouble) result
  val under : element -> point -> (element, trouble) result
  (** What of this app is at this place on the screen. *)

  val taker : point -> int option
  (** The pid of the app that a click at this place on the screen goes to. *)

  val window_of : element -> int option
  (** The number of the window that an element is in. *)

  val tell_active : pid:int -> window:int -> bool -> unit
  (** Tells an app that it is the one in front now, or no longer, as macOS does when
      somebody goes to it or away from it. Only the app hears of it, and what is in
      front stays there. *)

  val mouse :
    towards -> motion -> on_screen:point -> in_window:point -> clicks:int -> modifier list -> bool
  (** False when this macOS cannot address a window in the back. *)

  val wheel : towards -> on_screen:point -> in_window:point -> right:int -> down:int -> modifier list -> bool
  (** Shows what is this much further right and down. *)

  val keyboard : unit -> writes list
  (** The keys that write something, from the one with the number 0 on, as the
      keyboard has them that this Mac has now. None when macOS does not say. *)

  val key : towards -> code:int -> text:string -> pressed:bool -> modifier list -> bool
  (** [code] says which key it is, and [text] what it writes. With an empty text
      macOS says that itself, and a menu takes a shortcut only then. False when macOS
      makes no such event. *)

  val cursor : unit -> point
  val place_cursor : point -> unit
end
