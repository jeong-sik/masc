(** Pictures of windows, and whether one of them still moves. *)

open Mac_apps.Mac_port

type glimpse
(** A small grey picture of a window. *)

val differ : glimpse -> glimpse -> bool

module Squares : Set.S with type elt = int * int
(** Parts of a window, of 32 points each way. *)

type rest = { since : float; looks : glimpse }
(** Nothing has moved in a window from then on, and it looked like this. *)

type quiet =
  | Quiet of { rest : rest; last : glimpse }
  | Moving of {
      last : glimpse;
      where : View.area;  (** All that still moved, in pixels of a glimpse. *)
      restless : Squares.t;  (** What did so all the time, unless that is most of the window. *)
    }
  | Unseen of string  (** macOS gives no picture. *)

val in_points : View.area -> frame
(** This part of a glimpse in the window, which begins at 0,0. *)

module Make (Mac : S) : sig
  type t

  val create : unit -> t

  val sharpness : t -> int -> (float, string) result
  (** Of the window with this number: pixels in a point. *)

  val picture : t -> int -> frame -> width:int -> height:int -> (string, string) result
  (** PNG of a part of the window with this number. *)

  val glimpse : t -> window -> (glimpse, string) result

  val watch : t -> Clock.t -> ?rest:rest -> ?besides:Squares.t -> window -> still:float -> most:float -> quiet
  (** Looks until nothing has moved for so many seconds, or for [most] seconds. The
      time counts from [rest] on, if somebody has watched the window until now. The
      caret of a text does not count. When only [besides] still moves, that is
      [Moving], and nobody waits for it. *)

  val changes : t -> window -> (unit -> bool) option
  (** Whether the window looks different from now, each time that it is asked. A text
      that has gone on by a point is enough. [None] when macOS gives no picture. *)

  val keep : t -> window list -> unit
  (** These are all the windows there are. *)
end
