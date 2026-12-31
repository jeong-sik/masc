(** Pictures of windows, and whether one of them still moves. *)

open Mac_apps.Mac_port

type glimpse
(** A small grey picture of a window. *)

val changed : glimpse -> glimpse -> View.area option
(** Where the second one shows something else, in pixels of a glimpse. *)

type quiet =
  | Quiet of glimpse  (** Nothing moves in it any more. *)
  | Moving of { last : glimpse; where : frame }
      (** Something still did when the time was over, there in the window. *)
  | Unseen of string  (** macOS gives no picture. *)

module Make (Mac : S) : sig
  type t

  val create : unit -> t

  val sharpness : t -> int -> (float, string) result
  (** Of the window with this number: pixels in a point. *)

  val picture : t -> int -> frame -> width:int -> height:int -> (string, string) result
  (** PNG of a part of the window with this number. *)

  val glimpse : t -> window -> (glimpse, string) result

  val watch : t -> Clock.t -> window -> still:float -> most:float -> quiet
  (** Looks until nothing has moved for so many seconds, or for [most] seconds.
      The caret of a text does not count. *)

  val changes : t -> window -> (unit -> bool) option
  (** Whether the window looks different from now, each time that it is asked. A text
      that has gone on by a point is enough. [None] when macOS gives no picture. *)

  val keep : t -> window list -> unit
  (** These are all the windows there are. *)
end
